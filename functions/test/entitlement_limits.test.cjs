const assert = require('node:assert/strict');
const test = require('node:test');

const {
  DISCOVER_DECISION_WINDOW_MS,
  INTERIM_FREE_DISCOVER_DECISIONS_PER_24H,
  canCreateOwnedCircle,
  evaluateDiscoverDecision,
  limitsForTier,
  pruneDiscoverDecisionTimestamps,
  resolveTierLimits,
} = require('../lib/monetization_entitlements');

const NOW = 1_800_000_000_000;

function verifiedPaid(tier, overrides = {}) {
  return {
    tier,
    status: 'active',
    source: 'app_store',
    storeVerified: true,
    accessUntilMs: NOW + 60_000,
    ...overrides,
  };
}

test('missing billing state resolves to the free tier and its limits', () => {
  const resolved = resolveTierLimits(undefined, NOW);
  assert.equal(resolved.tier, 'free');
  assert.deepEqual(resolved.limits, {
    shootingStarsPerWeek: 1,
    maxOwnedCircles: 2,
    discoverDecisionsPer24h: INTERIM_FREE_DISCOVER_DECISIONS_PER_24H,
  });
});

test('the interim free Discover decision limit is one named constant', () => {
  assert.equal(INTERIM_FREE_DISCOVER_DECISIONS_PER_24H, 50);
  assert.equal(
    limitsForTier('free').discoverDecisionsPer24h,
    INTERIM_FREE_DISCOVER_DECISIONS_PER_24H,
  );
  assert.equal(DISCOVER_DECISION_WINDOW_MS, 24 * 60 * 60_000);
});

test('unverified paid-looking state still resolves to free limits', () => {
  const resolved = resolveTierLimits(
    verifiedPaid('premium', {storeVerified: false}),
    NOW,
  );
  assert.equal(resolved.tier, 'free');
  assert.equal(resolved.limits.maxOwnedCircles, 2);
});

test('an unapproved billing source cannot raise the limits', () => {
  const resolved = resolveTierLimits(
    verifiedPaid('plus', {source: 'manual_client_claim'}),
    NOW,
  );
  assert.equal(resolved.tier, 'free');
});

test('an expired paid window falls back to free limits', () => {
  const resolved = resolveTierLimits(
    verifiedPaid('plus', {accessUntilMs: NOW}),
    NOW,
  );
  assert.equal(resolved.tier, 'free');
  assert.equal(resolved.limits.discoverDecisionsPer24h, 50);
});

test('verified active Plus resolves to the defined Plus limits', () => {
  const resolved = resolveTierLimits(verifiedPaid('plus'), NOW);
  assert.equal(resolved.tier, 'plus');
  assert.deepEqual(resolved.limits, {
    shootingStarsPerWeek: 5,
    maxOwnedCircles: 10,
    discoverDecisionsPer24h: 250,
  });
});

test('verified Premium in grace period resolves to unlimited limits', () => {
  const resolved = resolveTierLimits(
    verifiedPaid('premium', {status: 'grace_period', source: 'google_play'}),
    NOW,
  );
  assert.equal(resolved.tier, 'premium');
  assert.deepEqual(resolved.limits, {
    shootingStarsPerWeek: null,
    maxOwnedCircles: null,
    discoverDecisionsPer24h: null,
  });
});

test('paid tiers raise every free limit (defined but unreachable)', () => {
  const free = limitsForTier('free');
  const plus = limitsForTier('plus');
  assert.ok(plus.shootingStarsPerWeek > free.shootingStarsPerWeek);
  assert.ok(plus.maxOwnedCircles > free.maxOwnedCircles);
  assert.ok(plus.discoverDecisionsPer24h > free.discoverDecisionsPer24h);
});

test('Circle cap: two owned Circles are allowed, the third is refused', () => {
  assert.equal(canCreateOwnedCircle(0, 2), true);
  assert.equal(canCreateOwnedCircle(1, 2), true);
  assert.equal(canCreateOwnedCircle(2, 2), false);
});

test('Circle cap: owning above the cap blocks new creation only', () => {
  // Grandfathered owners keep their Circles; the predicate governs
  // creation alone, so it simply keeps answering "no" above the cap.
  assert.equal(canCreateOwnedCircle(5, 2), false);
  assert.equal(canCreateOwnedCircle(5, null), true);
});

test('decision window: the 50th decision fits, the 51st is refused', () => {
  const recent = Array.from({length: 49}, (_, i) => NOW - (i + 1) * 60_000);
  const fiftieth = evaluateDiscoverDecision(recent, 50, NOW);
  assert.equal(fiftieth.allowed, true);
  assert.equal(fiftieth.timestampsMs.length, 50);

  const fifty = [...recent, NOW - 30_000];
  const fiftyFirst = evaluateDiscoverDecision(fifty, 50, NOW);
  assert.equal(fiftyFirst.allowed, false);
  assert.equal(fiftyFirst.timestampsMs.length, 50);
  assert.ok(!fiftyFirst.timestampsMs.includes(NOW));
});

test('decision window: decisions unlock as the window rolls past them', () => {
  const stale = Array.from(
    {length: 50},
    (_, i) => NOW - DISCOVER_DECISION_WINDOW_MS - (i + 1) * 60_000,
  );
  const result = evaluateDiscoverDecision(stale, 50, NOW);
  assert.equal(result.allowed, true);
  assert.deepEqual(result.timestampsMs, [NOW]);
});

test('decision window: a timestamp exactly one window old has aged out', () => {
  const boundary = NOW - DISCOVER_DECISION_WINDOW_MS;
  assert.deepEqual(pruneDiscoverDecisionTimestamps([boundary], NOW), []);
  const mixed = pruneDiscoverDecisionTimestamps(
    [boundary, NOW - 1_000, Number.NaN],
    NOW,
  );
  assert.deepEqual(mixed, [NOW - 1_000]);
});

test('decision window: an unlimited tier is never refused', () => {
  const many = Array.from({length: 500}, () => NOW - 1_000);
  const result = evaluateDiscoverDecision(many, null, NOW);
  assert.equal(result.allowed, true);
});
