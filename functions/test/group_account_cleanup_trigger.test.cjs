// Trigger-level tests for cleanupGroupDataForDeletingAccount.
//
// The pure removal rule is covered by group_account_cleanup.test.cjs.
// These tests drive the COMPILED trigger handler against an
// in-memory fake Firestore whose BulkWriter reproduces the real
// client's failure semantics (locked @google-cloud/firestore):
// close() resolves when the writer drains and NEVER rejects — a
// write that fails permanently rejects only the promise returned by
// that individual write. A handler that trusts close() alone loses
// those failures; these tests pin that this one does not.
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
const fakeDb = {
  collection: (name) => new Query(name),
  async runTransaction(fn) {
    const tx = {
      get: async (ref) => new Snap(ref),
      update: (ref, data) => {
        const cur = coll(ref._c).get(ref.id);
        if (!cur) throw new Error('update missing doc');
        const merged = {...cur};
        for (const [k, v] of Object.entries(data)) {
          merged[k] = v && v.__sv === 'ts' ? 999999 : v;
        }
        coll(ref._c).set(ref.id, merged);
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
        pending.push(ref);
        return Promise.resolve({});
      },
      set: (ref, data) => {
        if (permanentFailures.has(ref.path)) {
          return Promise.reject(
            new Error(`permanent write failure: ${ref.path}`),
          );
        }
        pending.push([ref, data]);
        return Promise.resolve({});
      },
      async close() {
        for (const item of pending) {
          if (Array.isArray(item)) {
            coll(item[0]._c).set(item[0].id, clone(item[1]));
          } else {
            coll(item._c).delete(item.id);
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
require(path.join(__dirname, '../lib/group_account_cleanup.js'));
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
function userEvent(uid) {
  const userData = {accountStatus: 'paused', deletionRequestedAt: 12345};
  const snap = {exists: true, get: (f) => userData[f]};
  return {params: {uid}, data: {after: snap, before: snap}};
}
function seedDisband() {
  seed('group_chats', 'gB', {
    creatorUid: 'alice',
    memberUids: ['alice'],
    memberJoinedAtMs: {alice: 100},
    active: true,
    name: 'B',
  });
  seed('group_chat_invites', 'iB1', {
    groupId: 'gB',
    inviterUid: 'alice',
    inviteeUid: 'eve',
    status: 'pending',
  });
  seed('group_messages', 'mB1', {
    conversationId: 'gB',
    senderUid: 'alice',
    text: 'mine',
  });
  seed('group_messages', 'mB2', {
    conversationId: 'gB',
    senderUid: 'frank',
    text: 'former member msg',
  });
}

test('trigger requests platform retries for failed events', () => {
  assert.equal(captured.opts.document, 'users/{uid}');
  assert.equal(captured.opts.retry, true);
});

test('healthy sole-creator disband completes in one invocation', async () => {
  reset();
  seedDisband();
  await handler(userEvent('alice'));
  assert.equal(getDoc('group_chats', 'gB'), undefined);
  assert.deepEqual(allIds('group_chat_invites'), []);
  assert.deepEqual(allIds('group_messages'), []);
});

test('a permanently failed sweep write keeps the marked group doc, fails the invocation, and a replay finishes the disband', async () => {
  reset();
  seedDisband();
  // One sweep write fails permanently while the writer drain
  // (close) still resolves — the failure shape BulkWriter actually
  // produces. The targeted document is a former member's message:
  // exactly the orphan this cleanup exists to prevent.
  permanentFailures.add('group_messages/mB2');

  await assert.rejects(() => handler(userEvent('alice')));

  const group = getDoc('group_chats', 'gB');
  assert.ok(group, 'group document must remain present');
  assert.equal(group.active, false, 'group document must be inactive');
  assert.equal(
    group.disbandPending,
    true,
    'the durable disband marker must survive',
  );
  assert.ok(
    getDoc('group_messages', 'mB2'),
    'the failed write target survives for the replay',
  );

  permanentFailures.clear();
  await handler(userEvent('alice'));
  assert.equal(getDoc('group_chats', 'gB'), undefined);
  assert.deepEqual(allIds('group_chat_invites'), []);
  assert.deepEqual(allIds('group_messages'), []);
});

test('a permanently failed group-document deletion fails the invocation and a replay finishes it', async () => {
  reset();
  seedDisband();
  permanentFailures.add('group_chats/gB');

  await assert.rejects(() => handler(userEvent('alice')));
  assert.deepEqual(allIds('group_messages'), [], 'sweep committed');
  assert.deepEqual(allIds('group_chat_invites'), [], 'sweep committed');
  const group = getDoc('group_chats', 'gB');
  assert.ok(group, 'group document remains for the replay');
  assert.equal(group.disbandPending, true);

  permanentFailures.clear();
  await handler(userEvent('alice'));
  assert.equal(getDoc('group_chats', 'gB'), undefined);
});

test('ownership transfer is unaffected by the write-outcome checks', async () => {
  reset();
  seed('group_chats', 'gA', {
    creatorUid: 'alice',
    memberUids: ['alice', 'bob', 'carol'],
    memberJoinedAtMs: {alice: 100, bob: 300, carol: 200},
    active: true,
    name: 'A',
  });
  await handler(userEvent('alice'));
  const group = getDoc('group_chats', 'gA');
  assert.equal(group.creatorUid, 'carol');
  assert.deepEqual(group.memberUids, ['bob', 'carol']);
  assert.equal(group.active, true);
});

test('a group already marked disbandPending finishes disbanding on replay even with a member back on the roster', async () => {
  reset();
  // A first invocation marked this group disbandPending and emptied
  // its roster; before the replay, a member is back on the roster
  // (e.g. an invite accept that raced the marking transaction and
  // committed after it). Judged on the current roster alone, the
  // pure removal rule would now transfer ownership to Bob and keep
  // the group alive — resurrecting a group that was mid-disband and
  // stranding its scoped documents. The sticky marker, not the
  // roster, decides: the replay finishes the disband.
  seed('group_chats', 'gS', {
    creatorUid: 'alice',
    memberUids: ['bob'],
    memberJoinedAtMs: {bob: 50},
    active: false,
    disbandPending: true,
    name: 'S',
  });
  seed('group_chat_invites', 'iS1', {
    groupId: 'gS',
    inviterUid: 'bob',
    inviteeUid: 'eve',
    status: 'pending',
  });
  seed('group_messages', 'mS1', {
    conversationId: 'gS',
    senderUid: 'bob',
    text: 're-added member msg',
  });

  await handler(userEvent('alice'));

  assert.equal(getDoc('group_chats', 'gS'), undefined);
  assert.deepEqual(allIds('group_chat_invites'), []);
  assert.deepEqual(allIds('group_messages'), []);
});
