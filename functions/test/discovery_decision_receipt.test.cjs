const assert = require('node:assert/strict');
const test = require('node:test');

const {
  buildDiscoverDecisionReceipts,
  consumeDiscoverDecision,
  findDiscoverDecisionReceipt,
  writeDiscoverDecisionReceipt,
} = require('../lib/entitlement_limits');

// Behavioral tests for the Discover decision request receipts
// (Codex review on PR #125, 2026-12-08).
//
// The receipts live on the caller's counter document, independently
// of the mutable Like/Pass documents, so a delayed retry of an
// already-answered request is answered from its recorded outcome
// even after the decision itself was undone (an undone Pass deletes
// its document) or reversed (a Pass deletes the interest it
// replaces, and vice versa). These tests pin the helper behavior
// the callers rely on: lookup, retention pruning, the merge-only
// receipt write that can never clobber the allowance window, and
// the charge's duty to carry receipts forward when it rewrites the
// counter document. The caller-side wiring (receipt checked before
// the charge and the decision writes; replay writes nothing) is
// pinned structurally by
// tests/contracts/discover_decision_fairness_contract.test.mjs.

const NOW = Date.now();
const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;

const PASS_RECEIPT = {
  action: 'pass',
  toUid: 'bob',
  matched: false,
  recordedAtMs: NOW - MINUTE,
};

function makeHarness(seed = {}) {
  const docs = new Map(Object.entries(seed));
  const writes = [];
  const db = {
    collection(name) {
      return {
        doc(id) {
          return {path: `${name}/${id}`};
        },
      };
    },
  };
  const tx = {
    async get(ref) {
      const data = docs.get(ref.path);
      return {
        exists: data !== undefined,
        get: (field) => (data === undefined ? undefined : data[field]),
        data: () => data,
      };
    },
    set(ref, data, options) {
      writes.push({path: ref.path, data, options});
      docs.set(ref.path, data);
    },
  };
  return {db, tx, docs, writes};
}

test('a recorded receipt is found by its request ID', () => {
  const receipts = {reqPass01: PASS_RECEIPT};
  assert.deepEqual(
    findDiscoverDecisionReceipt(receipts, 'reqPass01'),
    PASS_RECEIPT,
  );
});

test('lookup misses return null, never an error', () => {
  assert.equal(findDiscoverDecisionReceipt({reqPass01: PASS_RECEIPT}, 'reqOther99'), null);
  assert.equal(findDiscoverDecisionReceipt({reqPass01: PASS_RECEIPT}, null), null);
  assert.equal(findDiscoverDecisionReceipt(undefined, 'reqPass01'), null);
  assert.equal(findDiscoverDecisionReceipt(null, 'reqPass01'), null);
  assert.equal(findDiscoverDecisionReceipt('a string', 'reqPass01'), null);
  assert.equal(findDiscoverDecisionReceipt([PASS_RECEIPT], 'reqPass01'), null);
});

test('malformed stored entries are treated as absent', () => {
  const receipts = {
    noAction: {toUid: 'bob', matched: false, recordedAtMs: NOW},
    badAction: {action: 'poke', toUid: 'bob', matched: false, recordedAtMs: NOW},
    noTarget: {action: 'pass', matched: false, recordedAtMs: NOW},
    noTime: {action: 'pass', toUid: 'bob', matched: false},
    notAnObject: 'receipt',
  };
  for (const id of Object.keys(receipts)) {
    assert.equal(
      findDiscoverDecisionReceipt(receipts, id),
      null,
      `entry ${id} must not be honored`,
    );
  }
});

test('building the receipt map records the new receipt', () => {
  const built = buildDiscoverDecisionReceipts(
    {},
    'reqPass01',
    PASS_RECEIPT,
    NOW,
  );
  assert.deepEqual(built, {reqPass01: PASS_RECEIPT});
});

test('building prunes receipts older than the decision window', () => {
  const stale = {...PASS_RECEIPT, recordedAtMs: NOW - DAY - MINUTE};
  const fresh = {...PASS_RECEIPT, recordedAtMs: NOW - HOUR};
  const built = buildDiscoverDecisionReceipts(
    {reqStale01: stale, reqFresh01: fresh},
    'reqNew0001',
    {...PASS_RECEIPT, recordedAtMs: NOW},
    NOW,
  );
  assert.deepEqual(
    Object.keys(built).sort(),
    ['reqFresh01', 'reqNew0001'],
  );
});

test('building replaces the entry a reused ID carried before', () => {
  const interest = {
    action: 'interest',
    toUid: 'carol',
    matched: true,
    recordedAtMs: NOW,
  };
  const built = buildDiscoverDecisionReceipts(
    {reqReuse01: PASS_RECEIPT},
    'reqReuse01',
    interest,
    NOW,
  );
  assert.deepEqual(built.reqReuse01, interest);
});

test('the receipt write merges and never carries the timestamp window', () => {
  const {db, tx, writes} = makeHarness();
  const receipts = {reqPass01: PASS_RECEIPT};
  writeDiscoverDecisionReceipt(tx, db, 'alice', receipts);
  assert.equal(writes.length, 1);
  assert.equal(writes[0].path, '_discover_decisions/alice');
  assert.deepEqual(writes[0].options, {merge: true});
  assert.deepEqual(writes[0].data.requestReceipts, receipts);
  assert.ok(
    !('timestampsMs' in writes[0].data),
    'the receipt write must not touch the allowance window',
  );
});

test('the charge carries fresh receipts forward when it rewrites the counter', async () => {
  const {db, tx, writes} = makeHarness({
    '_discover_decisions/alice': {
      uid: 'alice',
      timestampsMs: [NOW - MINUTE],
      requestReceipts: {reqPass01: PASS_RECEIPT},
    },
  });
  await consumeDiscoverDecision(tx, db, 'alice');
  assert.equal(writes.length, 1);
  assert.equal(writes[0].data.timestampsMs.length, 2);
  assert.deepEqual(writes[0].data.requestReceipts, {reqPass01: PASS_RECEIPT});
});

test('the charge prunes receipts that aged out of the window', async () => {
  const stale = {...PASS_RECEIPT, recordedAtMs: NOW - DAY - MINUTE};
  const {db, tx, writes} = makeHarness({
    '_discover_decisions/alice': {
      uid: 'alice',
      timestampsMs: [NOW - MINUTE],
      requestReceipts: {reqStale01: stale},
    },
  });
  await consumeDiscoverDecision(tx, db, 'alice');
  assert.equal(writes.length, 1);
  assert.deepEqual(writes[0].data.requestReceipts, {});
});
