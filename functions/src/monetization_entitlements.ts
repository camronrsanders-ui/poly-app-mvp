export type SubscriptionTier = 'free' | 'plus' | 'premium';
export type SubscriptionStatus = 'none' | 'active' | 'grace_period' | 'expired';
export type SubscriptionSource = 'none' | 'app_store' | 'google_play';

export type PublicEntitlement = {
  tier: SubscriptionTier;
  status: SubscriptionStatus;
  source: SubscriptionSource;
  accessUntilMs: number | null;
  capabilities: string[];
  adsSuppressed: boolean;
};

const tierCapabilities: Record<SubscriptionTier, string[]> = {
  free: [],
  plus: [
    'advanced_discovery',
    'more_likes',
    'rewind',
    'incognito',
    'ad_free',
  ],
  premium: [
    'advanced_discovery',
    'more_likes',
    'rewind',
    'incognito',
    'ad_free',
    'advanced_circle',
  ],
};

function freeEntitlement(
  status: SubscriptionStatus = 'none',
  source: SubscriptionSource = 'none',
): PublicEntitlement {
  return {
    tier: 'free',
    status,
    source,
    accessUntilMs: null,
    capabilities: [],
    adsSuppressed: false,
  };
}

function paidTier(value: unknown): SubscriptionTier | null {
  return value === 'plus' || value === 'premium' ? value : null;
}

function paidSource(value: unknown): SubscriptionSource | null {
  return value === 'app_store' || value === 'google_play' ? value : null;
}

function paidStatus(value: unknown): SubscriptionStatus | null {
  return value === 'active' || value === 'grace_period' ? value : null;
}

/**
 * INTERIM free-tier Discover decision limit: the maximum number of Discover
 * decisions (Passes + interests) a free profile may record in a rolling
 * 24 hours. The founder directed a free swipe limit on 2026-12-08 but has
 * not chosen the number yet — 50 is an interim value, settable by changing
 * this one constant and nothing else.
 */
export const INTERIM_FREE_DISCOVER_DECISIONS_PER_24H = 50;

/** Rolling window for the Discover decision limit (D10). */
export const DISCOVER_DECISION_WINDOW_MS = 24 * 60 * 60_000;

/**
 * Per-tier product limits. A null limit means "no limit".
 *
 * This table is the SINGLE source for tier limits: every enforcement point
 * (Circle creation, Discover decisions, and the Shooting Stars quota when
 * that lands) resolves limits here rather than hard-coding its own numbers.
 *
 * Billing is LOCKED: the paid tiers below are DEFINED but UNREACHABLE. No
 * payment code, purchase UI, or self-upgrade path exists anywhere in the
 * product — a profile's tier changes only when a trusted backend (ops)
 * process writes its `_billing_entitlements` document, and even then only
 * the store-verified state validated below is honored. Every existing and
 * new profile therefore resolves to `free` in practice.
 *
 * Safety is never tier-gated and deliberately has no row here: blocking,
 * reporting, the Safety Center, and account deletion stay unlimited on
 * every tier, including free.
 */
export type TierLimits = {
  shootingStarsPerWeek: number | null;
  maxOwnedCircles: number | null;
  discoverDecisionsPer24h: number | null;
};

const tierLimits: Record<SubscriptionTier, TierLimits> = {
  free: {
    shootingStarsPerWeek: 1,
    maxOwnedCircles: 2,
    discoverDecisionsPer24h: INTERIM_FREE_DISCOVER_DECISIONS_PER_24H,
  },
  plus: {
    shootingStarsPerWeek: 5,
    maxOwnedCircles: 10,
    discoverDecisionsPer24h: 250,
  },
  premium: {
    shootingStarsPerWeek: null,
    maxOwnedCircles: null,
    discoverDecisionsPer24h: null,
  },
};

export function limitsForTier(tier: SubscriptionTier): TierLimits {
  return tierLimits[tier];
}

/**
 * The tier a billing-state document actually grants, applying exactly the
 * same trust rules as resolvePublicEntitlement: a paid tier counts only
 * with storeVerified=true, an approved store source, an active or
 * grace-period status, and an access window that has not expired. Anything
 * else — including a missing document — is `free`.
 */
function grantedTier(
  data: Record<string, unknown> | undefined,
  nowMs: number,
): SubscriptionTier {
  if (!data) return 'free';

  const tier = paidTier(data.tier);
  const source = paidSource(data.source);
  const status = paidStatus(data.status);
  const accessUntilMs = typeof data.accessUntilMs === 'number'
    && Number.isFinite(data.accessUntilMs)
    ? Math.trunc(data.accessUntilMs)
    : null;

  if (!tier || !source || !status || data.storeVerified !== true) {
    return 'free';
  }
  if (accessUntilMs === null || accessUntilMs <= nowMs) return 'free';
  return tier;
}

/**
 * Resolves a profile's tier AND its product limits from the same trusted
 * billing state used by resolvePublicEntitlement. This is the one resolver
 * enforcement points must use.
 */
export function resolveTierLimits(
  data: Record<string, unknown> | undefined,
  nowMs = Date.now(),
): {tier: SubscriptionTier; limits: TierLimits} {
  const tier = grantedTier(data, nowMs);
  return {tier, limits: limitsForTier(tier)};
}

/**
 * Keeps only the decision timestamps still inside the rolling window.
 * A timestamp exactly one window old has aged out.
 */
export function pruneDiscoverDecisionTimestamps(
  timestampsMs: readonly number[],
  nowMs: number,
  windowMs: number = DISCOVER_DECISION_WINDOW_MS,
): number[] {
  return timestampsMs.filter(
    (timestamp) => Number.isFinite(timestamp) && nowMs - timestamp < windowMs,
  );
}

/**
 * Decides whether one more Discover decision fits the rolling-window
 * limit, and returns the timestamp list to store: pruned, plus the new
 * decision when allowed; pruned and unchanged when refused. A null limit
 * always allows and stores nothing extra (callers skip counting entirely
 * for unlimited tiers).
 */
export function evaluateDiscoverDecision(
  timestampsMs: readonly number[],
  limit: number | null,
  nowMs: number,
): {allowed: boolean; timestampsMs: number[]} {
  const kept = pruneDiscoverDecisionTimestamps(timestampsMs, nowMs);
  if (limit === null) return {allowed: true, timestampsMs: kept};
  if (kept.length >= limit) return {allowed: false, timestampsMs: kept};
  return {allowed: true, timestampsMs: [...kept, nowMs]};
}

/**
 * Whether a profile that already owns `ownedCircleCount` Circles may
 * create one more under `limit`. The cap governs CREATION only: profiles
 * already above it keep every Circle they own (grandfathered) — nothing
 * here deletes, locks, or hides an existing Circle.
 */
export function canCreateOwnedCircle(
  ownedCircleCount: number,
  limit: number | null,
): boolean {
  return limit === null || ownedCircleCount < limit;
}

/**
 * Converts backend-only billing state into the minimum safe entitlement view
 * needed by the app.
 *
 * Paid access is granted only when a trusted store-verification writer has set
 * storeVerified=true, the source is an approved app store, the state is active
 * or grace-period, and the backend access window has not expired. Raw receipts,
 * purchase tokens, transaction identifiers, prices, and billing history are
 * deliberately never returned to the client.
 */
export function resolvePublicEntitlement(
  data: Record<string, unknown> | undefined,
  nowMs = Date.now(),
): PublicEntitlement {
  if (!data) return freeEntitlement();

  const tier = paidTier(data.tier);
  const source = paidSource(data.source);
  const status = paidStatus(data.status);
  const accessUntilMs = typeof data.accessUntilMs === 'number'
    && Number.isFinite(data.accessUntilMs)
    ? Math.trunc(data.accessUntilMs)
    : null;

  if (!tier || !source || !status || data.storeVerified !== true) {
    return freeEntitlement(
      data.status === 'expired' ? 'expired' : 'none',
      source ?? 'none',
    );
  }

  if (accessUntilMs === null || accessUntilMs <= nowMs) {
    return freeEntitlement('expired', source);
  }

  const capabilities = [...tierCapabilities[tier]];
  return {
    tier,
    status,
    source,
    accessUntilMs,
    capabilities,
    adsSuppressed: capabilities.includes('ad_free'),
  };
}
