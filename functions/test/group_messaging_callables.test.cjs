// Callable-level tests for the group/Circle messaging send dedupe
// and list cursor derivation.
//
// The pure rules are covered by group_messaging_fields.test.cjs and
// the wiring by contract tests, but until now only an external QA
// harness drove the COMPILED send/list callables end to end. These
// tests pin, in the shipped suite:
//  - send idempotency: a send carrying a clientMessageId runs in a
//    transaction; an exact retry is a no-op success returning the
//    STORED creation time, and any mismatch under the same id is an
//    `already-exists` conflict, never an overwrite.
//  - list cursor derivation: the response cursor names the last RAW
//    document of the page (before blocked/join filtering), so a
//    page whose tail — or entirety — filters out still advances
//    paging and the older visible history arrives exactly once.
//
// The fake Firestore below follows the interception precedent of
// group_account_cleanup_trigger.test.cjs (Module._load) and the
// honest query engine of the QA130 harness: orderBy compares stored
// Timestamps at full (seconds, nanoseconds) precision with the
// document id as tie-break, and startAfter resumes strictly after
// the exact sort-key tuple. FieldValue.serverTimestamp() resolves
// to a real Timestamp at write time against a settable fake clock,
// so a deduped retry can be proven to return the stored time rather
// than a fresh one.
const test = require('node:test');
const assert = require('node:assert/strict');
const Module = require('node:module');
const path = require('node:path');

const treeRequire = Module.createRequire(
  path.join(__dirname, '..', 'package.json'),
);
const realFirestore = treeRequire('firebase-admin/firestore');
const Timestamp = realFirestore.Timestamp;
const realHttps = treeRequire('firebase-functions/v2/https');
const HttpsError = realHttps.HttpsError;

// ---- Deterministic clock + FieldValue sentinels ----
let fakeNowMs = 1700000000000;
const SERVER_TIMESTAMP = Symbol('serverTimestamp');
const DELETE_FIELD = Symbol('deleteField');
const fakeFieldValue = {
  serverTimestamp: () => SERVER_TIMESTAMP,
  delete: () => DELETE_FIELD,
  arrayUnion: (...values) => ({__arrayUnion: values}),
  arrayRemove: (...values) => ({__arrayRemove: values}),
};

function resolveValue(value) {
  if (value === SERVER_TIMESTAMP) return Timestamp.fromMillis(fakeNowMs);
  return value;
}
// Applies one write payload to the stored doc. Handles merge,
// dotted update keys, serverTimestamp resolution and FieldValue
// deletes.
function applyWrite(existing, data, merge) {
  const out = merge && existing ? {...existing} : {};
  for (const [key, rawValue] of Object.entries(data)) {
    const value = resolveValue(rawValue);
    const parts = key.split('.');
    if (parts.length > 1) {
      let target = out;
      for (const part of parts.slice(0, -1)) {
        target[part] = {...(target[part] ?? {})};
        target = target[part];
      }
      const leaf = parts[parts.length - 1];
      if (value === DELETE_FIELD) delete target[leaf];
      else target[leaf] = value;
      continue;
    }
    if (value === DELETE_FIELD) {
      delete out[key];
    } else if (
      value &&
      typeof value === 'object' &&
      Array.isArray(value.__arrayUnion)
    ) {
      const current = Array.isArray(out[key]) ? out[key] : [];
      out[key] = [...new Set([...current, ...value.__arrayUnion])];
    } else {
      out[key] = value;
    }
  }
  return out;
}

// ---- Fake Firestore ----
function cmpVal(a, b) {
  if (a instanceof Timestamp && b instanceof Timestamp) {
    if (a.seconds !== b.seconds) return a.seconds < b.seconds ? -1 : 1;
    if (a.nanoseconds !== b.nanoseconds) {
      return a.nanoseconds < b.nanoseconds ? -1 : 1;
    }
    return 0;
  }
  if (typeof a === 'number' && typeof b === 'number') {
    return a < b ? -1 : a > b ? 1 : 0;
  }
  const sa = String(a);
  const sb = String(b);
  return sa < sb ? -1 : sa > sb ? 1 : 0;
}
function fieldOf(row, field) {
  return field === '__name__' ? row.id : row.data[field];
}

class DocSnap {
  constructor(id, data) {
    this.id = id;
    this._data = data;
    this.exists = data !== undefined;
  }
  get(f) {
    return this._data ? this._data[f] : undefined;
  }
  data() {
    return this._data;
  }
}
class DocRef {
  constructor(db, coll, id) {
    this._db = db;
    this._coll = coll;
    this.id = id;
  }
  async get() {
    return new DocSnap(this.id, this._db._get(this._coll, this.id));
  }
  _set(data, opts) {
    this._db._set(this._coll, this.id, data, opts);
  }
  async set(data, opts) {
    this._set(data, opts);
  }
  async update(data) {
    const existing = this._db._get(this._coll, this.id);
    if (existing === undefined) {
      throw new Error(`update on missing doc ${this._coll}/${this.id}`);
    }
    this._db._set(this._coll, this.id, data, {merge: true});
  }
}
class Query {
  constructor(db, coll, wheres, orders, startAfterVals, limitN) {
    this._db = db;
    this._coll = coll;
    this._wheres = wheres || [];
    this._orders = orders || [];
    this._sa = startAfterVals || null;
    this._limit = limitN || null;
  }
  where(field, op, value) {
    return new Query(
      this._db,
      this._coll,
      [...this._wheres, {field, op, value}],
      this._orders,
      this._sa,
      this._limit,
    );
  }
  orderBy(field, dir) {
    const f =
      field && typeof field === 'object' ? '__name__' : String(field);
    return new Query(
      this._db,
      this._coll,
      this._wheres,
      [...this._orders, {field: f, dir: dir || 'asc'}],
      this._sa,
      this._limit,
    );
  }
  startAfter(...vals) {
    return new Query(
      this._db,
      this._coll,
      this._wheres,
      this._orders,
      vals,
      this._limit,
    );
  }
  limit(n) {
    return new Query(
      this._db,
      this._coll,
      this._wheres,
      this._orders,
      this._sa,
      n,
    );
  }
  async get() {
    let rows = this._db._all(this._coll);
    for (const w of this._wheres) {
      rows = rows.filter((r) => {
        const v = r.data[w.field];
        if (w.op === '==') return v === w.value;
        if (w.op === 'in') {
          return Array.isArray(w.value) && w.value.includes(v);
        }
        if (w.op === 'array-contains') {
          return Array.isArray(v) && v.includes(w.value);
        }
        if (w.op === '<') return cmpVal(v, w.value) < 0;
        if (w.op === '<=') return cmpVal(v, w.value) <= 0;
        if (w.op === '>') return cmpVal(v, w.value) > 0;
        if (w.op === '>=') return cmpVal(v, w.value) >= 0;
        throw new Error('unsupported op ' + w.op);
      });
    }
    const orders = this._orders;
    if (orders.length) {
      rows.sort((a, b) => {
        for (const o of orders) {
          const c = cmpVal(fieldOf(a, o.field), fieldOf(b, o.field));
          if (c !== 0) return o.dir === 'desc' ? -c : c;
        }
        return 0;
      });
    }
    if (this._sa) {
      const sa = this._sa;
      rows = rows.filter((r) => {
        for (let i = 0; i < orders.length; i++) {
          const c = cmpVal(fieldOf(r, orders[i].field), sa[i]);
          if (c !== 0) return orders[i].dir === 'desc' ? c < 0 : c > 0;
        }
        return false;
      });
    }
    if (this._limit !== null) rows = rows.slice(0, this._limit);
    const docs = rows.map((r) => new DocSnap(r.id, r.data));
    return {docs, empty: docs.length === 0, size: docs.length};
  }
}
class CollectionRef extends Query {
  constructor(db, coll) {
    super(db, coll);
    this._collName = coll;
  }
  doc(id) {
    return new DocRef(
      this._db,
      this._collName,
      id || 'auto' + Math.random().toString(36).slice(2),
    );
  }
}
class FakeDb {
  constructor() {
    this.store = new Map();
  }
  _coll(name) {
    if (!this.store.has(name)) this.store.set(name, new Map());
    return this.store.get(name);
  }
  _get(coll, id) {
    const m = this._coll(coll);
    return m.has(id) ? m.get(id) : undefined;
  }
  _set(coll, id, data, opts) {
    const m = this._coll(coll);
    const existing = m.has(id) ? m.get(id) : undefined;
    m.set(id, applyWrite(existing, data, !!(opts && opts.merge)));
  }
  _all(coll) {
    return [...this._coll(coll).entries()].map(([id, data]) => ({
      id,
      data,
    }));
  }
  collection(name) {
    return new CollectionRef(this, name);
  }
  async getAll(...refs) {
    return Promise.all(refs.map((r) => r.get()));
  }
  async runTransaction(fn) {
    const tx = {
      get: (ref) => ref.get(),
      set: (ref, data, opts) => ref._set(data, opts),
      update: async (ref, data) => ref.update(data),
    };
    return fn(tx);
  }
  batch() {
    const ops = [];
    return {
      set: (ref, data, opts) => ops.push(['set', ref, data, opts]),
      update: (ref, data) => ops.push(['update', ref, data, undefined]),
      commit: async () => {
        for (const [kind, ref, data, opts] of ops) {
          if (kind === 'update') await ref.update(data);
          else ref._set(data, opts);
        }
      },
    };
  }
}

// ---- Module interception ----
let currentDb = null;
const origLoad = Module._load;
Module._load = function (request, ...rest) {
  if (request === 'firebase-admin/firestore') {
    return {
      Timestamp,
      FieldValue: fakeFieldValue,
      FieldPath: realFirestore.FieldPath,
      getFirestore: () => currentDb,
    };
  }
  if (request === 'firebase-functions/v2/https') {
    return {HttpsError, onCall: (_opts, handler) => handler};
  }
  return origLoad.call(this, request, ...rest);
};
const gm = require(path.join(__dirname, '../lib/group_messaging.js'));
Module._load = origLoad;
assert.equal(typeof gm.sendCircleConversationMessage, 'function');
assert.equal(typeof gm.sendGroupChatMessage, 'function');
assert.equal(typeof gm.listCircleConversationMessages, 'function');
assert.equal(typeof gm.listGroupChatMessages, 'function');

// ---- Seeding (the QA130 harness's proven shapes) ----
const VIEWER = 'viewer1';
const ALICE = 'alice1';
const BOB = 'bobBlocked';
const SEC = 1700000100;
function seedBase(db) {
  for (const u of [VIEWER, ALICE, BOB]) {
    db._set('users', u, {
      accountStatus: 'active',
      adultAccessApproved: true,
      termsAcceptedVersion: '2026-08-alpha-v1',
      communityGuidelinesAcceptedVersion: '2026-08-v1',
    });
    db._set('profiles', u, {displayName: 'Name ' + u});
  }
}
function seedCircle(db) {
  db._set('circles', 'circle1', {
    status: 'active',
    name: 'Circle One',
    memberCount: 3,
  });
  for (const u of [VIEWER, ALICE, BOB]) {
    db._set('circle_memberships', `circle1_${u}`, {
      status: 'active',
      circleId: 'circle1',
      uid: u,
      role: 'member',
      joinedAt: new Timestamp(SEC - 1000, 0),
    });
  }
}
function seedGroup(db) {
  db._set('group_chats', 'group1', {
    active: true,
    name: 'Group One',
    creatorUid: VIEWER,
    memberUids: [VIEWER, ALICE, BOB],
    memberJoinedAtMs: {
      [VIEWER]: (SEC - 1000) * 1000,
      [ALICE]: (SEC - 1000) * 1000,
      [BOB]: (SEC - 1000) * 1000,
    },
  });
}
function seedBlock(db) {
  db._set('blocks', `${VIEWER}_${BOB}`, {
    blockerUid: VIEWER,
    blockedUid: BOB,
  });
}
function msg(db, convId, id, sender, sec, nanos) {
  db._set('group_messages', id, {
    conversationId: convId,
    conversationKind: convId === 'circle1' ? 'circle' : 'group',
    senderUid: sender,
    text: 'text of ' + id,
    createdAt: new Timestamp(sec, nanos),
    isDeleted: false,
    messageType: 'text',
  });
}
function freshDb(kind) {
  const db = new FakeDb();
  currentDb = db;
  fakeNowMs = 1700000000000;
  seedBase(db);
  if (kind === 'circle') seedCircle(db);
  else seedGroup(db);
  return db;
}
function messageDocs(db) {
  return db._all('group_messages');
}

// ---- Gap 1: send dedupe, both paths ----
const SEND_PATHS = [
  {
    kind: 'circle',
    handler: () => gm.sendCircleConversationMessage,
    data: (text, clientMessageId) => ({
      circleId: 'circle1',
      text,
      clientMessageId,
    }),
  },
  {
    kind: 'group',
    handler: () => gm.sendGroupChatMessage,
    data: (text, clientMessageId) => ({
      groupId: 'group1',
      text,
      clientMessageId,
    }),
  },
];
for (const pathCase of SEND_PATHS) {
  const {kind} = pathCase;
  const CM_ID = 'cm_testdedup1';

  test(`${kind} send: first send with a clientMessageId writes exactly one doc named by that id`, async () => {
    const db = freshDb(kind);
    const res = await pathCase.handler()({
      auth: {uid: VIEWER},
      data: pathCase.data('hello there', CM_ID),
    });
    assert.equal(res.messageId, CM_ID);
    const docs = messageDocs(db);
    assert.equal(docs.length, 1);
    assert.equal(docs[0].id, CM_ID);
    assert.equal(docs[0].data.text, 'hello there');
    assert.equal(docs[0].data.senderUid, VIEWER);
    // serverTimestamp resolved to a real Timestamp at write time.
    assert.ok(docs[0].data.createdAt instanceof Timestamp);
    assert.equal(docs[0].data.createdAt.toMillis(), fakeNowMs);
  });

  test(`${kind} send: exact retry is a no-op returning the STORED createdAtMs`, async () => {
    const db = freshDb(kind);
    const first = await pathCase.handler()({
      auth: {uid: VIEWER},
      data: pathCase.data('hello there', CM_ID),
    });
    const storedMs = messageDocs(db)[0].data.createdAt.toMillis();
    assert.ok(first.messageId);
    // The stored doc carries the (fake) server timestamp; the first
    // send's own return value is the handler's Date.now() and is
    // not what this pin is about.
    assert.equal(storedMs, 1700000000000);
    // Move the clock: a deduped retry must NOT report a fresh time.
    fakeNowMs += 60000;
    const retry = await pathCase.handler()({
      auth: {uid: VIEWER},
      data: pathCase.data('hello there', CM_ID),
    });
    assert.equal(retry.messageId, CM_ID);
    assert.equal(retry.createdAtMs, storedMs);
    assert.notEqual(retry.createdAtMs, fakeNowMs);
    assert.equal(messageDocs(db).length, 1);
  });

  test(`${kind} send: same id with different text conflicts with already-exists and keeps the original`, async () => {
    const db = freshDb(kind);
    await pathCase.handler()({
      auth: {uid: VIEWER},
      data: pathCase.data('hello there', CM_ID),
    });
    await assert.rejects(
      () =>
        pathCase.handler()({
          auth: {uid: VIEWER},
          data: pathCase.data('different text', CM_ID),
        }),
      (err) => err instanceof HttpsError && err.code === 'already-exists',
    );
    const docs = messageDocs(db);
    assert.equal(docs.length, 1);
    assert.equal(docs[0].data.text, 'hello there');
  });

  test(`${kind} send: same id from a different sender conflicts with already-exists`, async () => {
    const db = freshDb(kind);
    await pathCase.handler()({
      auth: {uid: VIEWER},
      data: pathCase.data('hello there', CM_ID),
    });
    await assert.rejects(
      () =>
        pathCase.handler()({
          auth: {uid: ALICE},
          data: pathCase.data('hello there', CM_ID),
        }),
      (err) => err instanceof HttpsError && err.code === 'already-exists',
    );
    const docs = messageDocs(db);
    assert.equal(docs.length, 1);
    assert.equal(docs[0].data.senderUid, VIEWER);
  });
}

// ---- Gap 2: list cursor derives from the last RAW document ----
const LIST_PATHS = [
  {
    kind: 'circle',
    conv: 'circle1',
    handler: () => gm.listCircleConversationMessages,
    data: (extra) => ({circleId: 'circle1', ...extra}),
  },
  {
    kind: 'group',
    conv: 'group1',
    handler: () => gm.listGroupChatMessages,
    data: (extra) => ({groupId: 'group1', ...extra}),
  },
];
function cursorData(res) {
  return {
    beforeMs: res.nextBeforeMs,
    beforeSec: res.nextBeforeSec,
    beforeNanos: res.nextBeforeNanos,
    beforeId: res.nextBeforeId,
  };
}
for (const pathCase of LIST_PATHS) {
  const {kind, conv} = pathCase;

  test(`${kind} list: cursor names the blocked raw tail of the page, then paging yields the older visible messages exactly once`, async () => {
    const db = freshDb(kind);
    seedBlock(db);
    // Newest raw page (limit 3): two visible, then a blocked tail.
    msg(db, conv, 'v3', ALICE, SEC + 30, 0);
    msg(db, conv, 'v2', ALICE, SEC + 20, 0);
    msg(db, conv, 'x1', BOB, SEC + 10, 500000000);
    // Older visible history behind the blocked tail.
    msg(db, conv, 'v1', ALICE, SEC + 5, 0);
    msg(db, conv, 'v0', ALICE, SEC + 1, 0);

    const page1 = await pathCase.handler()({
      auth: {uid: VIEWER},
      data: pathCase.data({limit: 3}),
    });
    assert.deepEqual(
      page1.messages.map((m) => m.messageId).sort(),
      ['v2', 'v3'],
    );
    // The cursor must name the RAW tail (the blocked doc), not the
    // last visible message v2.
    assert.equal(page1.nextBeforeId, 'x1');
    assert.equal(page1.nextBeforeSec, SEC + 10);
    assert.equal(page1.nextBeforeNanos, 500000000);
    assert.equal(page1.hasMore, true);

    const page2 = await pathCase.handler()({
      auth: {uid: VIEWER},
      data: pathCase.data({limit: 3, ...cursorData(page1)}),
    });
    const seen = [
      ...page1.messages.map((m) => m.messageId),
      ...page2.messages.map((m) => m.messageId),
    ];
    assert.deepEqual([...seen].sort(), ['v0', 'v1', 'v2', 'v3']);
    assert.equal(new Set(seen).size, seen.length, 'no repeats');
    assert.equal(page2.hasMore, false);
  });

  test(`${kind} list: a wholly-filtered page returns no messages but advances the cursor and keeps hasMore`, async () => {
    const db = freshDb(kind);
    seedBlock(db);
    msg(db, conv, 'v2', ALICE, SEC + 30, 0);
    msg(db, conv, 'v1', ALICE, SEC + 20, 0);
    // An entire raw page of blocked-sender messages.
    msg(db, conv, 'x2', BOB, SEC + 10, 500000000);
    msg(db, conv, 'x1', BOB, SEC + 10, 400000000);
    // Older visible history behind the filtered page.
    msg(db, conv, 'v0', ALICE, SEC + 1, 0);

    const page1 = await pathCase.handler()({
      auth: {uid: VIEWER},
      data: pathCase.data({limit: 2}),
    });
    assert.deepEqual(
      page1.messages.map((m) => m.messageId).sort(),
      ['v1', 'v2'],
    );

    const page2 = await pathCase.handler()({
      auth: {uid: VIEWER},
      data: pathCase.data({limit: 2, ...cursorData(page1)}),
    });
    assert.deepEqual(page2.messages, []);
    assert.equal(page2.hasMore, true);
    // Cursor advanced to the filtered page's raw tail.
    assert.equal(page2.nextBeforeId, 'x1');
    assert.equal(page2.nextBeforeSec, SEC + 10);
    assert.equal(page2.nextBeforeNanos, 400000000);

    const page3 = await pathCase.handler()({
      auth: {uid: VIEWER},
      data: pathCase.data({limit: 2, ...cursorData(page2)}),
    });
    assert.deepEqual(
      page3.messages.map((m) => m.messageId),
      ['v0'],
    );
    assert.equal(page3.hasMore, false);
  });
}
