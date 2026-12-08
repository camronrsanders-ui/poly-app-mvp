const assert = require('node:assert/strict');
const test = require('node:test');

const {
  consumeDiscoverDecision,
  parseDiscoverDecisionRequestId,
} = require('../lib/entitlement_limits');

// Behavioral tests for the in-transaction Discover decision charge.
//
// The fake below models exactly the Firestore surfaces the charge
// touches: db.collection(name).doc(id) mints a ref, and the open
// transaction reads and writes documents through those refs. The
// charge is invoked precisely as the decision transactions invoke it
// — with their transaction — so these tests pin the fairness
// contract of the 2026-12-08 fix: one debit per recorded decision,
// no write at all on a refusal, and no counting for unlimited tiers.
// (The decision transactions themselves — validation first, charge
// second, decision write last, all in one transaction — are pinned
// structurally by tests/contracts/discover_decision_fairness_contract
// .test.mjs, the same division of labor the codebase uses elsewhere.)

const NOW = Date.now();
const MINUTE = 60_000;
const HOUR = 60 * MINUTE;

function verifiedPaid(tier, overrides = {}) {
  return {
    tier,
    status: 'active',
    source: 'app_store',
    storeVerified: true,
    accessUntilMs: NOW + HOUR,
    ...overrides,
  };
}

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

function recentTimestamps(count) {
  return Array.from({length: count}, (_, i) => NOW - (i + 1) * MINUTE);
}

test('charges a free caller once, as a write in the open transaction', async () => {
  const {db, tx, writes} = makeHarness();
  await consumeDiscoverDecision(tx, db, 'alice');
  assert.equal(writes.length, 1);
  assert.equal(writes[0].path, '_discover_decisions/alice');
  assert.equal(writes[0].data.uid, 'alice');
  assert.equal(writes[0].data.timestampsMs.length, 1);
  assert.ok(writes[0].data.timestampsMs[0] >= NOW - MINUTE);
});

test('the 50th decision fits; the 51st is refused and writes nothing', async () => {
  const {db, tx, writes} = makeHarness({
    '_discover_decisions/alice': {
      uid: 'alice',
      timestampsMs: recentTimestamps(49),
    },
  });
  await consumeDiscoverDecision(tx, db, 'alice');
  assert.equal(writes.length, 1);
  assert.equal(writes[0].data.timestampsMs.length, 50);

  const writesBefore = writes.length;
  await assert.rejects(
    consumeDiscoverDecision(tx, db, 'alice'),
    (error) => {
      assert.equal(error.code, 'failed-precondition');
      assert.equal(error.details.reason, 'discover-decision-limit');
      assert.equal(error.details.limit, 50);
      assert.equal(error.details.tier, 'free');
      return true;
    },
  );
  assert.equal(
    writes.length,
    writesBefore,
    'a refused decision must not write the counter',
  );
});

test('a full window of day-old decisions no longer counts', async () => {
  const stale = Array.from({length: 50}, (_, i) => NOW - 25 * HOUR - i * MINUTE);
  const {db, tx, writes} = makeHarness({
    '_discover_decisions/alice': {uid: 'alice', timestampsMs: stale},
  });
  await consumeDiscoverDecision(tx, db, 'alice');
  assert.equal(writes.length, 1);
  assert.equal(writes[0].data.timestampsMs.length, 1);
});

test('missing billing state resolves to the free limit of 50', async () => {
  const {db, tx, writes} = makeHarness({
    '_discover_decisions/alice': {
      uid: 'alice',
      timestampsMs: recentTimestamps(50),
    },
  });
  await assert.rejects(
    consumeDiscoverDecision(tx, db, 'alice'),
    (error) => error.code === 'failed-precondition'
      && error.details.reason === 'discover-decision-limit',
  );
  assert.equal(writes.length, 0);
});

test('a verified Plus caller is allowed past the free limit', async () => {
  const {db, tx, writes} = makeHarness({
    '_billing_entitlements/alice': verifiedPaid('plus'),
    '_discover_decisions/alice': {
      uid: 'alice',
      timestampsMs: recentTimestamps(50),
    },
  });
  await consumeDiscoverDecision(tx, db, 'alice');
  assert.equal(writes.length, 1);
  assert.equal(writes[0].data.timestampsMs.length, 51);
});

test('unlimited tiers are never counted and never refused', async () => {
  const {db, tx, writes} = makeHarness({
    '_billing_entitlements/alice': verifiedPaid('premium'),
    '_discover_decisions/alice': {
      uid: 'alice',
      timestampsMs: recentTimestamps(50),
    },
  });
  await consumeDiscoverDecision(tx, db, 'alice');
  assert.equal(writes.length, 0, 'unlimited tiers write no counter');
});

test('request IDs are optional, validated, and returned unchanged', () => {
  assert.equal(parseDiscoverDecisionRequestId(undefined), null);
  assert.equal(parseDiscoverDecisionRequestId(null), null);
  const uuid = '123e4567-e89b-42d3-a456-426614174000';
  assert.equal(parseDiscoverDecisionRequestId(uuid), uuid);
  assert.equal(parseDiscoverDecisionRequestId('abcdefgh'), 'abcdefgh');
});

test('malformed request IDs are refused as invalid arguments', () => {
  const malformed = [
    'short',
    'has spaces in it',
    'bad_chars!',
    'x'.repeat(129),
    42,
    {id: 'abc'},
    ['abc'],
  ];
  for (const raw of malformed) {
    assert.throws(
      () => parseDiscoverDecisionRequestId(raw),
      (error) => error.code === 'invalid-argument',
      `expected invalid-argument for ${JSON.stringify(raw)}`,
    );
  }
});
