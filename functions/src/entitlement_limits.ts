import {FieldValue} from 'firebase-admin/firestore';
import {HttpsError} from 'firebase-functions/v2/https';
import {
  canCreateOwnedCircle,
  DISCOVER_DECISION_WINDOW_MS,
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
    // The charge rewrites the whole counter document, so the request
    // receipts stored on it (see below) are carried forward — pruned
    // to the decision window — rather than wiped by the rewrite.
    requestReceipts: pruneDiscoverDecisionReceipts(
      snap.get('requestReceipts'),
      Date.now(),
    ),
    updatedAt: FieldValue.serverTimestamp(),
  }, {merge: false});
}

/**
 * Parses the client-supplied idempotency key for a Discover decision.
 * The client generates one ID per decision action, and the server
 * records it on the decision document the action creates, so every
 * recorded decision carries the key of the request that created it.
 * The no-double-charge guarantee itself does not depend on the key:
 * it rests on the server-side guards — the callers skip the charge
 * whenever the decision is already recorded, and a transactionally
 * recorded request receipt (below) survives the decision document
 * itself, so a retry after an ambiguous failure (the commit landed
 * but the response was lost) is answered from the recorded outcome
 * and never charged again, whatever key the retry carries — even if
 * the decision was undone or reversed in between. The ID is optional
 * (older clients send none and keep the existence-guard protection);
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

/**
 * A request receipt: the recorded outcome of one Discover decision
 * request, stored on the caller's counter document
 * (`_discover_decisions/{uid}`, field `requestReceipts`, keyed by
 * request ID) — INDEPENDENTLY of the mutable Like/Pass documents.
 *
 * Why the receipt exists: the existence guard alone answers a retry
 * only while the decision document still stands. A decision can be
 * undone or reversed afterwards — an undone Pass deletes the Pass
 * document (Past Connections), and a Pass deletes the interest it
 * replaces (and vice versa). Without the receipt, a delayed retry
 * of the original request would then be treated as a brand-new
 * decision: charged a second time, and worse, it would silently
 * resurrect the reversed decision over the member's later explicit
 * action. With the receipt, the callers answer such a replay from
 * the recorded outcome and write nothing at all.
 *
 * Retention: receipts are pruned to the same rolling window as the
 * decision timestamps whenever the counter document is written. A
 * request ID is generated per decision action and never persisted
 * by the client, so a same-ID replay can only be a retry of that
 * in-flight action — one window outlives any plausible replay, and
 * the map stays bounded by the caller's decision volume. A receipt
 * still present in the map is honored regardless of its age; the
 * pruning bounds storage, it does not expire the guarantee early.
 */
export type DiscoverDecisionReceipt = {
  action: 'pass' | 'interest';
  toUid: string;
  matched: boolean;
  recordedAtMs: number;
};

function parseDiscoverDecisionReceipt(
  raw: unknown,
): DiscoverDecisionReceipt | null {
  if (raw === null || typeof raw !== 'object') return null;
  const entry = raw as Record<string, unknown>;
  if (entry.action !== 'pass' && entry.action !== 'interest') return null;
  if (typeof entry.toUid !== 'string' || entry.toUid.length === 0) {
    return null;
  }
  if (typeof entry.recordedAtMs !== 'number'
    || !Number.isFinite(entry.recordedAtMs)) {
    return null;
  }
  return {
    action: entry.action,
    toUid: entry.toUid,
    matched: entry.matched === true,
    recordedAtMs: entry.recordedAtMs,
  };
}

/**
 * Parses the counter document's raw `requestReceipts` field into a
 * clean map, dropping malformed entries. Anything unexpected reads
 * as "no receipts", never as an error: a damaged receipt field must
 * not take down the decision path itself.
 */
export function parseDiscoverDecisionReceipts(
  raw: unknown,
): Record<string, DiscoverDecisionReceipt> {
  if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
    return {};
  }
  const receipts: Record<string, DiscoverDecisionReceipt> = {};
  for (const [requestId, entry] of Object.entries(raw)) {
    const receipt = parseDiscoverDecisionReceipt(entry);
    if (receipt !== null) receipts[requestId] = receipt;
  }
  return receipts;
}

/**
 * Returns the pruned receipt map: entries recorded inside the
 * decision window survive; older ones are dropped. Mirrors
 * pruneDiscoverDecisionTimestamps for the timestamp list.
 */
export function pruneDiscoverDecisionReceipts(
  raw: unknown,
  nowMs: number,
): Record<string, DiscoverDecisionReceipt> {
  const receipts = parseDiscoverDecisionReceipts(raw);
  for (const requestId of Object.keys(receipts)) {
    if (nowMs - receipts[requestId].recordedAtMs
      >= DISCOVER_DECISION_WINDOW_MS) {
      delete receipts[requestId];
    }
  }
  return receipts;
}

/**
 * Looks up the receipt for `requestId` in the counter document's raw
 * `requestReceipts` field. Returns null when the request carried no
 * ID or no receipt was recorded for it.
 */
export function findDiscoverDecisionReceipt(
  rawReceipts: unknown,
  requestId: string | null,
): DiscoverDecisionReceipt | null {
  if (requestId === null) return null;
  return parseDiscoverDecisionReceipts(rawReceipts)[requestId] ?? null;
}

/**
 * Builds the receipt map to store after a decision call completes:
 * the existing receipts, pruned to the window, with this request's
 * receipt recorded (replacing any entry the same ID carried before —
 * an ID reused for a different action names that action's outcome
 * from then on).
 */
export function buildDiscoverDecisionReceipts(
  rawReceipts: unknown,
  requestId: string,
  receipt: DiscoverDecisionReceipt,
  nowMs: number,
): Record<string, DiscoverDecisionReceipt> {
  const receipts = pruneDiscoverDecisionReceipts(rawReceipts, nowMs);
  receipts[requestId] = receipt;
  return receipts;
}

/**
 * Writes the receipt map onto the caller's counter document inside
 * the caller's open decision transaction. The write merges at the
 * top level and carries no `timestampsMs`, so it can never clobber
 * the allowance window the charge maintains; it creates the counter
 * document when none exists yet (a decision recorded while the
 * caller was on an unlimited tier is never charged, but its receipt
 * is still recorded). Callers invoke this after the charge and the
 * decision writes, so the transaction's reads all precede it.
 */
export function writeDiscoverDecisionReceipt(
  tx: FirebaseFirestore.Transaction,
  db: FirebaseFirestore.Firestore,
  uid: string,
  receipts: Record<string, DiscoverDecisionReceipt>,
): void {
  const ref = db.collection('_discover_decisions').doc(uid);
  tx.set(ref, {
    uid,
    requestReceipts: receipts,
    updatedAt: FieldValue.serverTimestamp(),
  }, {merge: true});
}
