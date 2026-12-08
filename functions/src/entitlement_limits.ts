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
 * Charges one Discover decision (a Pass or an interest) against the
 * caller's rolling-24-hour tier limit, or throws the refusal when the
 * window is full. Clients key the limit state off
 * details.reason === 'discover-decision-limit'.
 *
 * The charge runs INSIDE the caller's decision transaction — the same
 * transaction that validates and records the Pass or interest — after
 * every validation has passed and only when the decision is not
 * already recorded, so the debit commits atomically with the decision
 * it pays for. A decision that fails validation, targets a
 * stale/removed profile, or duplicates the recorded decision spends
 * NOTHING. Because both decision transactions now read and write the
 * caller's counter document, simultaneous decisions contend on it:
 * Firestore retries the loser against the winner's committed debit,
 * so the last slot in the window can be won exactly once.
 *
 * PR #120 originally charged the allowance in its own transaction
 * BEFORE the decision transaction ran (a disclosed anti-probing
 * interpretation). The independent observer audit of 2026-12-08
 * reversed that — don't charge for what didn't happen. The per-action
 * anti-abuse budgets in `_rate_limits` are a separate mechanism and
 * still run first, unchanged, outside the transaction.
 *
 * The counter lives in the backend-only `_discover_decisions/{uid}`
 * document as the raw decision timestamps inside the window, so the
 * window genuinely rolls: decisions unlock one by one as earlier ones
 * age out. Unlimited tiers are never counted and never refused.
 * Browsing (getDiscoverCandidates) is never charged — only recording
 * a decision is.
 *
 * The caller must invoke this after the transaction's validation
 * reads and before its decision writes: Firestore requires every
 * read in a transaction to precede every write, and this helper
 * reads the caller's billing and counter documents.
 */
export async function consumeDiscoverDecision(
  tx: FirebaseFirestore.Transaction,
  db: FirebaseFirestore.Firestore,
  uid: string,
): Promise<void> {
  const billingSnap = await tx.get(
    db.collection('_billing_entitlements').doc(uid),
  );
  const {tier, limits} = resolveTierLimits(billingSnap.data());
  const limit = limits.discoverDecisionsPer24h;
  if (limit === null) return;

  const ref = db.collection('_discover_decisions').doc(uid);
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
}

/**
 * Parses the client-supplied idempotency key for a Discover decision.
 * The client generates one ID per decision action, and the server
 * records it on the decision document the action creates, so every
 * recorded decision carries the key of the request that created it.
 * The no-double-charge guarantee itself does not depend on the key:
 * the callers skip the charge whenever the decision document already
 * exists, so a retry after an ambiguous failure (the commit landed
 * but the response was lost) is answered from the recorded decision
 * and never charged again, whatever key the retry carries. The ID
 * is optional (older clients send none and keep that protection);
 * a present-but-malformed ID is a caller bug and is refused as an
 * invalid argument. The ID names only the caller's own request, so
 * refusing a malformed one reveals nothing about any target profile.
 */
export function parseDiscoverDecisionRequestId(
  raw: unknown,
): string | null {
  if (raw === undefined || raw === null) return null;
  if (
    typeof raw !== 'string'
    || raw.length < 8
    || raw.length > 128
    || !/^[A-Za-z0-9-]+$/.test(raw)
  ) {
    throw new HttpsError('invalid-argument', 'Invalid request ID.');
  }
  return raw;
}
