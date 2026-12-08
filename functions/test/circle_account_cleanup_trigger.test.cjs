// Trigger-level tests for cleanupCircleDataForDeletingAccount.
//
// These tests drive the COMPILED trigger handler against an
// in-memory fake Firestore whose BulkWriter reproduces the real
// client's failure semantics (locked @google-cloud/firestore):
// close() resolves when the writer drains and NEVER rejects — a
// write that fails permanently rejects only the promise returned by
// that individual write. A handler that trusts close() alone loses
// those failures; these tests pin that this one does not, and that
// the owned Circle documents (the rediscovery anchor for the whole
// Circle-scoped sweep) are deleted only after the sweep commits.
const test = require('node:test');
const assert = require('node:assert/strict');
const Module = require('node:module');
const path = require('node:path');

let store;
let permanentFailures; // Set<string> of document paths
function reset() {
  store = new Map();
  permanentFailures = new Set();
}
function coll(name) {
  if (!store.has(name)) store.set(name, new Map());
  return store.get(name);
}
function clone(o) {
  return o === undefined ? undefined : JSON.parse(JSON.stringify(o));
}

class DocRef {
  constructor(c, id) {
    this._c = c;
    this.id = id;
  }
  get path() {
    return `${this._c}/${this.id}`;
  }
}
class Snap {
  constructor(ref) {
    this.ref = ref;
    this.id = ref.id;
    const d = coll(ref._c).get(ref.id);
    this.exists = d !== undefined;
    this._d = d;
  }
  data() {
    return clone(this._d);
  }
  get(f) {
    return this._d ? clone(this._d[f]) : undefined;
  }
}
function matches(data, filters) {
  return filters.every(([f, op, v]) => {
    if (op === '==') return data[f] === v;
    if (op === 'in') return Array.isArray(v) && v.includes(data[f]);
    if (op === 'array-contains') {
      return Array.isArray(data[f]) && data[f].includes(v);
    }
    throw new Error('unsupported op ' + op);
  });
}
class Query {
  constructor(c, filters = []) {
    this._c = c;
    this._f = filters;
  }
  where(f, op, v) {
    return new Query(this._c, [...this._f, [f, op, v]]);
  }
  doc(id) {
    return new DocRef(this._c, id);
  }
  async get() {
    const docs = [];
    for (const [id, data] of coll(this._c)) {
      if (matches(data, this._f)) {
        docs.push(new Snap(new DocRef(this._c, id)));
      }
    }
    return {docs, empty: docs.length === 0};
  }
}
function applyUpdate(cur, data) {
  const merged = {...cur};
  for (const [k, v] of Object.entries(data)) {
    if (v && v.__sv === 'ts') merged[k] = 999999;
    else if (v && v.__sv === 'inc') {
      merged[k] = (typeof cur[k] === 'number' ? cur[k] : 0) + v.n;
    } else merged[k] = clone(v);
  }
  return merged;
}
function applySet(ref, data, merge) {
  const cur = coll(ref._c).get(ref.id);
  const base = merge && cur ? clone(cur) : {};
  for (const [k, v] of Object.entries(data)) {
    if (v && v.__sv === 'del') delete base[k];
    else base[k] = clone(v);
  }
  coll(ref._c).set(ref.id, base);
}
const fakeDb = {
  collection: (name) => new Query(name),
  async runTransaction(fn) {
    const tx = {
      get: async (ref) => new Snap(ref),
      update: (ref, data) => {
        const cur = coll(ref._c).get(ref.id);
        if (!cur) throw new Error('update missing doc');
        coll(ref._c).set(ref.id, applyUpdate(cur, data));
      },
      delete: (ref) => {
        coll(ref._c).delete(ref.id);
      },
      set: (ref, data) => {
        coll(ref._c).set(ref.id, clone(data));
      },
    };
    return fn(tx);
  },
  bulkWriter() {
    const pending = [];
    return {
      // Real semantics: the returned promise rejects for a write
      // that fails permanently; successful writes commit by the
      // time close() resolves; close() itself never rejects.
      delete: (ref) => {
        if (permanentFailures.has(ref.path)) {
          return Promise.reject(
            new Error(`permanent write failure: ${ref.path}`),
          );
        }
        pending.push(['delete', ref]);
        return Promise.resolve({});
      },
      set: (ref, data, opts) => {
        if (permanentFailures.has(ref.path)) {
          return Promise.reject(
            new Error(`permanent write failure: ${ref.path}`),
          );
        }
        pending.push(['set', ref, data, opts]);
        return Promise.resolve({});
      },
      async close() {
        for (const item of pending) {
          if (item[0] === 'delete') {
            coll(item[1]._c).delete(item[1].id);
          } else {
            applySet(item[1], item[2], item[3] && item[3].merge);
          }
        }
      },
    };
  },
};

let captured = null;
const origLoad = Module._load;
Module._load = function (request, ...rest) {
  if (request === 'firebase-admin/firestore') {
    return {
      getFirestore: () => fakeDb,
      FieldValue: {
        serverTimestamp: () => ({__sv: 'ts'}),
        delete: () => ({__sv: 'del'}),
        increment: (n) => ({__sv: 'inc', n}),
      },
    };
  }
  if (request === 'firebase-functions/v2/firestore') {
    return {
      onDocumentUpdated: (opts, handler) => {
        captured = {opts, handler};
        return handler;
      },
    };
  }
  return origLoad.call(this, request, ...rest);
};
require(path.join(__dirname, '../lib/circle_account_cleanup.js'));
Module._load = origLoad;
assert.ok(captured, 'trigger handler captured');
const handler = captured.handler;

function seed(c, id, data) {
  coll(c).set(id, clone(data));
}
function getDoc(c, id) {
  const d = coll(c).get(id);
  return d === undefined ? undefined : clone(d);
}
function allIds(c) {
  return [...coll(c).keys()].sort();
}
function userEvent(uid, userData) {
  const data = userData ?? {
    accountStatus: 'paused',
    deletionRequestedAt: 12345,
  };
  const snap = {exists: true, get: (f) => data[f]};
  return {params: {uid}, data: {after: snap, before: snap}};
}

// Alice owns cOwn (with Carol as a member) and is an active member
// of Bob's surviving circle cSurv.
function seedWorld() {
  seed('circles', 'cOwn', {ownerUid: 'alice', memberCount: 2});
  seed('circles', 'cSurv', {ownerUid: 'bob', memberCount: 3});
  seed('circle_memberships', 'mOwnAlice', {
    circleId: 'cOwn',
    uid: 'alice',
    status: 'active',
    role: 'owner',
  });
  seed('circle_memberships', 'mOwnCarol', {
    circleId: 'cOwn',
    uid: 'carol',
    status: 'active',
    role: 'member',
  });
  seed('circle_memberships', 'mSurvAlice', {
    circleId: 'cSurv',
    uid: 'alice',
    status: 'active',
    role: 'member',
  });
  seed('circle_memberships', 'mSurvBob', {
    circleId: 'cSurv',
    uid: 'bob',
    status: 'active',
    role: 'owner',
  });
  // A third-party invitation scoped to the owned Circle: neither
  // the inviter nor the invitee is the deleting account, so only
  // the circleId discovery path can ever find it — and that path
  // starts from the owned Circle document.
  seed('circle_invites', 'iThird', {
    circleId: 'cOwn',
    inviterUid: 'carol',
    inviteeUid: 'dave',
    status: 'pending',
  });
  seed('circle_invites', 'iIn', {
    circleId: 'cSurv',
    inviterUid: 'bob',
    inviteeUid: 'alice',
    status: 'pending',
  });
  seed('circle_invites', 'iOut', {
    circleId: 'cSurv',
    inviterUid: 'alice',
    inviteeUid: 'erin',
    status: 'pending',
  });
  seed('group_messages', 'gmAlice', {
    senderUid: 'alice',
    conversationId: 'cSurv',
    text: 'alice msg',
  });
  seed('group_messages', 'gmBob', {
    senderUid: 'bob',
    conversationId: 'cSurv',
    text: 'bob msg',
  });
  seed('circle_conversations', 'cOwn', {
    lastMessageSenderUid: 'carol',
    lastMessagePreview: 'carol text',
    lastMessageId: 'x1',
  });
  seed('circle_conversations', 'cSurv', {
    lastMessageSenderUid: 'alice',
    lastMessagePreview: 'alice secret',
    lastMessageId: 'gmAlice',
  });
  seed('_rate_limits', 'circle_create_alice', {});
  seed('_rate_limits', 'circle_invite_alice', {});
}

function assertHealthyEndState() {
  assert.equal(getDoc('circles', 'cOwn'), undefined);
  const surv = getDoc('circles', 'cSurv');
  assert.ok(surv, 'the surviving Circle remains');
  assert.equal(surv.ownerUid, 'bob');
  assert.equal(
    surv.memberCount,
    2,
    'exactly one decrement for the removed active membership',
  );
  assert.deepEqual(allIds('circle_memberships'), ['mSurvBob']);
  assert.deepEqual(allIds('circle_invites'), []);
  assert.deepEqual(allIds('group_messages'), ['gmBob']);
  assert.equal(getDoc('circle_conversations', 'cOwn'), undefined);
  const meta = getDoc('circle_conversations', 'cSurv');
  assert.ok(meta, 'the surviving Circle metadata remains');
  assert.equal(meta.lastMessagePreview, undefined);
  assert.equal(meta.lastMessageId, undefined);
  assert.equal(meta.lastMessageSenderUid, undefined);
  assert.deepEqual(allIds('_rate_limits'), []);
}

test('trigger requests platform retries for failed events', () => {
  assert.equal(captured.opts.document, 'users/{uid}');
  assert.equal(captured.opts.retry, true);
});

test('a user who is not deletion-pending is left untouched', async () => {
  reset();
  seedWorld();
  await handler(
    userEvent('alice', {accountStatus: 'active', deletionRequestedAt: null}),
  );
  assert.ok(getDoc('circles', 'cOwn'));
  assert.deepEqual(allIds('circle_memberships'), [
    'mOwnAlice',
    'mOwnCarol',
    'mSurvAlice',
    'mSurvBob',
  ]);
});

test('healthy deletion completes in one invocation', async () => {
  reset();
  seedWorld();
  await handler(userEvent('alice'));
  assertHealthyEndState();
});

test('a permanently failed sweep write keeps the owned Circle documents, fails the invocation, and a replay finishes the cleanup', async () => {
  reset();
  seedWorld();
  // One sweep write fails permanently while the writer drain
  // (close) still resolves — the failure shape BulkWriter actually
  // produces. The targeted document is the third-party invitation
  // scoped to the owned Circle: discoverable only through the
  // Circle document, so it is exactly the orphan this two-phase
  // ordering exists to prevent.
  permanentFailures.add('circle_invites/iThird');

  await assert.rejects(() => handler(userEvent('alice')));

  assert.ok(
    getDoc('circles', 'cOwn'),
    'the owned Circle document must remain present',
  );
  assert.ok(
    getDoc('circle_conversations', 'cOwn'),
    'the owned Circle metadata must remain present',
  );
  assert.ok(
    getDoc('circle_invites', 'iThird'),
    'the failed write target survives for the replay',
  );
  // The atomic membership removal already committed in this
  // invocation; the replay must not decrement the count a second
  // time.
  assert.equal(getDoc('circles', 'cSurv').memberCount, 2);

  permanentFailures.clear();
  await handler(userEvent('alice'));
  assertHealthyEndState();
});

test('a permanently failed preview scrub fails the invocation before the final phase and a replay completes it', async () => {
  reset();
  seedWorld();
  permanentFailures.add('circle_conversations/cSurv');

  await assert.rejects(() => handler(userEvent('alice')));

  assert.ok(
    getDoc('circles', 'cOwn'),
    'the final phase must not run after a sweep failure',
  );
  const meta = getDoc('circle_conversations', 'cSurv');
  assert.equal(
    meta.lastMessagePreview,
    'alice secret',
    'the failed scrub leaves the preview for the replay',
  );

  permanentFailures.clear();
  await handler(userEvent('alice'));
  assertHealthyEndState();
});

test('a permanently failed Circle document deletion fails the invocation and a replay finishes it', async () => {
  reset();
  seedWorld();
  permanentFailures.add('circles/cOwn');

  await assert.rejects(() => handler(userEvent('alice')));

  // The sweep and the metadata phase committed before the Circle
  // phase ran.
  assert.deepEqual(allIds('circle_invites'), []);
  assert.deepEqual(allIds('circle_memberships'), ['mSurvBob']);
  assert.deepEqual(allIds('group_messages'), ['gmBob']);
  assert.equal(getDoc('circle_conversations', 'cOwn'), undefined);
  // The Circle document — the rediscovery anchor — survives, so
  // the replay can re-derive and finish the Circle phase (the
  // metadata deletion is re-attempted harmlessly on the replay).
  assert.ok(getDoc('circles', 'cOwn'), 'Circle document remains');

  permanentFailures.clear();
  await handler(userEvent('alice'));
  assertHealthyEndState();
});

test('a permanently failed metadata deletion keeps the Circle anchor, fails the invocation, and a replay finishes it', async () => {
  reset();
  seedWorld();
  // The metadata document's last sender is Carol, not the deleting
  // account: the lastMessageSenderUid discovery path can never
  // find it. Only the Circle document anchors its rediscovery, so
  // the metadata deletion must fail while the Circle still exists —
  // if the Circle were deleted in the same phase and committed
  // first, this document would survive permanently while a replay
  // reported success.
  permanentFailures.add('circle_conversations/cOwn');

  await assert.rejects(() => handler(userEvent('alice')));

  assert.ok(
    getDoc('circles', 'cOwn'),
    'the Circle anchor must survive a metadata failure',
  );
  assert.ok(
    getDoc('circle_conversations', 'cOwn'),
    'the failed metadata deletion leaves the document for the replay',
  );
  // The sweep committed before the metadata phase ran.
  assert.deepEqual(allIds('circle_invites'), []);
  assert.deepEqual(allIds('circle_memberships'), ['mSurvBob']);

  permanentFailures.clear();
  await handler(userEvent('alice'));
  assertHealthyEndState();
});
