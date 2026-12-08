import {FieldValue} from 'firebase-admin/firestore';
import {HttpsError} from 'firebase-functions/v2/https';
import {
  canCreateOwnedCircle,
  evaluateDiscoverDecision,
  resolveTierLimits,
  type SubscriptionTier,
  type TierLimits,
} from './monetization_entitlements';

export type CallerTierLimits = {
  tier: SubscriptionTier;
  limits: TierLimits;
};

/**
 * Firestore-facing enforcement for the tier limits defined in
 * monetization_entitlements.ts. That module is the single source for tier
 * resolution and every limit number; this file only applies them.
 *
 * Tier state lives in the backend-only `_billing_entitlements/{uid}`
 * document — the same trusted state behind getMyEntitlements. There is no
 * client-writable path and no self-upgrade path: while billing is locked,
 * no production writer exists, so every caller resolves to the free tier
 * unless an ops process writes verified state.
 */
export async function loadCallerTierLimits(
  db: FirebaseFirestore.Firestore,
  uid: string,
): Promise<CallerTierLimits> {
  const snapshot = await db.collection('_billing_entitlements').doc(uid).get();
  return resolveTierLimits(snapshot.data());
}

/**
 * The Circle-creation refusal. Clients key the limit state off
 * details.reason === 'circle-creation-limit' and render the plain limit
 * copy — there is no purchase path to offer instead.
 */
export function circleCreationLimitError(
  tier: SubscriptionTier,
  limit: number,
): HttpsError {
  const message = tier === 'free'
    ? `Free profiles can create ${limit} Circles.`
    : `Your plan can create ${limit} Circles.`;
  return new HttpsError('failed-precondition', message, {
    reason: 'circle-creation-limit',
    tier,
    limit,
  });
}

/**
 * Throws the Circle-creation refusal when a caller who already owns
 * `ownedCircleCount` Circles is at their tier cap. The cap governs
 * creation only: owning more than the cap (grandfathered Circles) is
 * never itself an error anywhere else.
 */
export function assertOwnedCircleCountWithinLimit(
  ownedCircleCount: number,
  caller: CallerTierLimits,
): void {
  const limit = caller.limits.maxOwnedCircles;
  if (limit === null) return;
  if (!canCreateOwnedCircle(ownedCircleCount, limit)) {
    throw circleCreationLimitError(caller.tier, limit);
  }
}

/**
 * Records one Discover decision (a Pass or an interest) against the
 * caller's rolling-24-hour tier limit, or throws the refusal when the
 * window is full. Clients key the limit state off
 * details.reason === 'discover-decision-limit'.
 *
 * The counter lives in the backend-only `_discover_decisions/{uid}`
 * document as the raw decision timestamps inside the window, so the
 * window genuinely rolls: decisions unlock one by one as earlier ones
 * age out. Unlimited tiers are never counted and never refused.
 *
 * This is a product limit, distinct from the per-action anti-abuse rate
 * budgets in `_rate_limits`: those stay in place, unchanged, in front of
 * it. Browsing (getDiscoverCandidates) is never charged — only recording
 * a decision is.
 */
export async function consumeDiscoverDecision(
  db: FirebaseFirestore.Firestore,
  uid: string,
): Promise<void> {
  const ref = db.collection('_discover_decisions').doc(uid);
  await db.runTransaction(async (tx) => {
    const billingSnap = await tx.get(
      db.collection('_billing_entitlements').doc(uid),
    );
    const {tier, limits} = resolveTierLimits(billingSnap.data());
    const limit = limits.discoverDecisionsPer24h;
    if (limit === null) return;

    const snap = await tx.get(ref);
    const raw = snap.get('timestampsMs');
    const timestamps = Array.isArray(raw)
      ? raw.filter(
          (value): value is number => typeof value === 'number',
        )
      : [];
    const result = evaluateDiscoverDecision(timestamps, limit, Date.now());
    if (!result.allowed) {
      throw new HttpsError(
        'failed-precondition',
        tier === 'free'
          ? `You've reached the free limit of ${limit} Discover decisions in 24 hours.`
          : `You've reached your plan's limit of ${limit} Discover decisions in 24 hours.`,
        {reason: 'discover-decision-limit', tier, limit},
      );
    }
    tx.set(ref, {
      uid,
      timestampsMs: result.timestampsMs,
      updatedAt: FieldValue.serverTimestamp(),
    }, {merge: false});
  });
}
