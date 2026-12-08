import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';

// Discover decision allowance fairness (observer audit, 2026-12-08).
//
// PR #120 charged the rolling-24-hour member allowance in its own
// transaction BEFORE the Pass/interest transaction validated and
// recorded the decision, so a decision that failed validation, hit a
// stale/removed profile, or was retried could spend allowance with
// nothing recorded. The fix charges the allowance inside the decision
// transaction itself — after validation, only when the decision is
// not already recorded — so debit and decision commit atomically.
//
// These pins are structural on purpose, matching how this suite pins
// the other ordering invariants (e.g. the anti-abuse budget running
// before target lookup): moving the debit back outside the decision
// transaction, or dropping the already-recorded guard, fails here.

const read = (filePath) => fs.readFileSync(filePath, 'utf8');

const actions = read('functions/src/discovery_actions.ts');
const index = read('functions/src/index.ts');
const enforcement = read('functions/src/entitlement_limits.ts');
const connectionService = read('lib/services/connection_service.dart');

const passSection =
  actions.match(/export const passProfile[\s\S]*/)?.[0] ?? '';
const likeSection =
  index.match(
    /export const likeProfile[\s\S]*?export const createConversation/,
  )?.[0] ?? '';

test('the allowance is charged exactly once per decision callable', () => {
  for (const [name, source] of [
    ['discovery_actions.ts', actions],
    ['index.ts', index],
  ]) {
    const calls = source.match(/consumeDiscoverDecision\(/g) ?? [];
    assert.equal(
      calls.length,
      1,
      `${name} must contain exactly one allowance charge call site`,
    );
  }
});

test('the charge runs inside the decision transaction, after the anti-abuse budget', () => {
  const cases = [
    ['passProfile', passSection, 'consumeRateLimit(db, uid)'],
    ['likeProfile', likeSection, "consumeRateLimit(uid, 'like'"],
  ];
  for (const [name, section, rateCall] of cases) {
    const chargeIndex = section.indexOf('consumeDiscoverDecision(tx, db, uid)');
    assert.ok(chargeIndex >= 0, `${name} must charge through its transaction`);
    assert.ok(
      section.indexOf('runTransaction') >= 0
        && section.indexOf('runTransaction') < chargeIndex,
      `${name} must charge after its decision transaction opens`,
    );
    assert.ok(
      section.indexOf(rateCall) >= 0
        && section.indexOf(rateCall) < chargeIndex,
      `${name} must keep the anti-abuse budget in front of the allowance`,
    );
  }
});

test('validation precedes the charge, so failures spend nothing', () => {
  const passCharge = passSection.indexOf('consumeDiscoverDecision(tx, db, uid)');
  assert.ok(
    passSection.indexOf("'Complete adult access before using Discover.'")
      < passCharge,
  );
  assert.ok(passSection.indexOf("'Profile is unavailable.'") < passCharge);
  assert.ok(passSection.indexOf('existingMatch.exists') < passCharge);

  const likeCharge = likeSection.indexOf('consumeDiscoverDecision(tx, db, uid)');
  assert.ok(
    likeSection.indexOf("'Complete adult access before connecting.'")
      < likeCharge,
  );
  assert.ok(likeSection.indexOf("'Interaction unavailable.'") < likeCharge);
  assert.ok(
    likeSection.indexOf('assertCanReceiveNewConnection(targetProfile)')
      < likeCharge,
  );
  assert.ok(
    likeSection.indexOf('previous connection cannot be restarted')
      < likeCharge,
  );
});

test('the charge is gated on the decision not already being recorded', () => {
  assert.match(
    passSection,
    /if \(!existingPass\.exists\) \{\s*await consumeDiscoverDecision\(tx, db, uid\);\s*\}/,
    'Pass must charge only when no Pass is already recorded',
  );
  assert.match(
    likeSection,
    /if \(!existingLike\.exists\) \{\s*await consumeDiscoverDecision\(tx, db, uid\);\s*\}/,
    'interest must charge only when no interest is already recorded',
  );
});

test('the allowance helper joins the caller transaction and opens none of its own', () => {
  assert.match(
    enforcement,
    /export async function consumeDiscoverDecision\(\s*tx: FirebaseFirestore\.Transaction,/,
  );
  assert.doesNotMatch(
    enforcement,
    /runTransaction/,
    'the allowance charge must not run in a separate transaction',
  );
});

test('decision request IDs are parsed, recorded, and sent by the client', () => {
  assert.match(
    passSection,
    /parseDiscoverDecisionRequestId\(\s*request\.data\?\.requestId,?\s*\)/,
  );
  assert.match(
    likeSection,
    /parseDiscoverDecisionRequestId\(\s*request\.data\?\.requestId,?\s*\)/,
  );
  // The created decision documents carry the key that created them.
  assert.match(passSection, /requestId !== null \? \{requestId\} : \{\}/);
  assert.match(likeSection, /requestId !== null \? \{requestId\} : \{\}/);
  // Both client decision actions send a fresh key with the request.
  const sent =
    connectionService.match(/'requestId': _newDecisionRequestId\(\)/g) ?? [];
  assert.equal(sent.length, 2);
});

// Request receipts (Codex review on PR #125, 2026-12-08).
//
// The existence guard above answers a retry only while the decision
// document still stands. A decision can be undone or reversed
// afterwards — an undone Pass deletes its document, and a Pass
// deletes the interest it replaces (and vice versa) — after which a
// delayed retry of the original request would be charged again and
// would resurrect the reversed decision over the member's later
// explicit action. The callers therefore also record a request
// receipt on the counter document, independently of the Like/Pass
// documents, and answer a replay whose decision has since vanished
// from that receipt, writing nothing. These pins keep the receipt
// check in front of the charge and the decision writes, and keep
// the charge's counter rewrite from wiping the receipts.

test('both callables look up the request receipt before charging', () => {
  for (const [name, section] of [
    ['passProfile', passSection],
    ['likeProfile', likeSection],
  ]) {
    const lookup = section.indexOf('findDiscoverDecisionReceipt(');
    assert.ok(lookup >= 0, `${name} must look up the request receipt`);
    assert.ok(
      lookup < section.indexOf('consumeDiscoverDecision(tx, db, uid)'),
      `${name} must check the receipt before the allowance charge`,
    );
  }
});

test('a replayed request whose decision was reversed writes nothing', () => {
  assert.match(
    passSection,
    /receipt\.action === 'pass'\s*&& receipt\.toUid === toUid\s*&& !existingPass\.exists/,
    'Pass must answer a replayed request from its receipt when the Pass is gone',
  );
  assert.match(
    likeSection,
    /receipt\.action === 'interest'\s*&& receipt\.toUid === toUid\s*&& !existingLike\.exists/,
    'interest must answer a replayed request from its receipt when the interest is gone',
  );
});

test('both callables record the request receipt with the outcome', () => {
  for (const [name, section] of [
    ['passProfile', passSection],
    ['likeProfile', likeSection],
  ]) {
    assert.match(
      section,
      /writeDiscoverDecisionReceipt\(tx, db, uid, buildDiscoverDecisionReceipts\(/,
      `${name} must record the request receipt inside its transaction`,
    );
  }
});

test('the charge rewrite carries the receipts forward, pruned', () => {
  assert.match(
    enforcement,
    /requestReceipts: pruneDiscoverDecisionReceipts\(/,
    'the allowance charge must not wipe the receipts when it rewrites the counter',
  );
});
