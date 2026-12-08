// Shooting Stars — pure state, quota, and vocabulary (checklist D8/D9).
//
// A shooting star is Poly Circle's like / super-like: one member sends a
// star to someone they want to connect with; the recipient reviews the
// sender's profile and chooses Connect or Pass. This module holds the
// pure logic only — the callables live in shooting_stars.ts and consume
// these helpers; nothing here touches Firestore.
//
// A star is NOT a relationship claim (§2D): it never appears on planets
// or in the orbit, and nothing about it is projected to third parties.

// How long a sent star counts against the sender's quota. The quota is
// charged on SEND and is never refunded — not by a decline, not by an
// expiry, not by a block. Only time returns a star.
export const SHOOTING_STAR_QUOTA_WINDOW_MS = 7 * 24 * 60 * 60_000;

// How long a pending star waits for an answer before it expires.
export const SHOOTING_STAR_TTL_MS = 30 * 24 * 60 * 60_000;

// listMyShootingStars scans the recipient's stored-pending stars in
// pages of this size (newest first) so answered stars can never crowd
// a still-pending star out of the inbox, and keeps scanning past pages
// whose rows all filter out (expired, blocked, hidden sender). The
// scan is bounded: at most PAGE_SIZE * SCAN_PAGES stored rows are
// examined per call.
export const SHOOTING_STAR_INBOX_PAGE_SIZE = 50;
export const SHOOTING_STAR_INBOX_SCAN_PAGES = 5;

export interface ShootingStarAllowance {
  limit: number;
  windowMs: number;
}

// THE adapter between the tier-limits table and the star callables.
// The quota NUMBER itself lives in exactly one place: the tier table
// behind resolveTierLimits in monetization_entitlements.ts (X6) —
// free tier: shootingStarsPerWeek = 1, plus = 5, premium = unlimited.
// This function only translates that per-week count into the
// allowance shape the star callables consume, over the rolling quota
// window above; a null count (unlimited tier) stays unlimited. No
// tier number is hard-coded here, so the table stays single-source.
export function resolveShootingStarAllowance(limits: {
  shootingStarsPerWeek: number | null;
}): ShootingStarAllowance {
  return {
    limit: limits.shootingStarsPerWeek ?? Number.POSITIVE_INFINITY,
    windowMs: SHOOTING_STAR_QUOTA_WINDOW_MS,
  };
}

export type ShootingStarStatus = 'pending' | 'accepted' | 'declined';

export type ShootingStarEffectiveState =
  | 'pending'
  | 'accepted'
  | 'declined'
  | 'expired';

export interface ShootingStarData {
  fromUid: string;
  toUid: string;
  status: ShootingStarStatus;
  createdAtMs: number;
  expiresAtMs: number;
  respondedAtMs: number | null;
}

// The state everyone reads: a stored 'pending' whose deadline has
// passed IS expired, whether or not any writer has marked it so.
export function effectiveShootingStarState(
  star: Pick<ShootingStarData, 'status' | 'expiresAtMs'>,
  nowMs: number,
): ShootingStarEffectiveState {
  if (star.status !== 'pending') return star.status;
  return nowMs >= star.expiresAtMs ? 'expired' : 'pending';
}

// Keeps only the sends still inside the rolling quota window, oldest
// first. A send exactly one window old no longer counts.
export function pruneSentAtMs(
  sentAtMs: readonly number[],
  windowMs: number,
  nowMs: number,
): number[] {
  return sentAtMs
    .filter((value) => Number.isFinite(value) && nowMs - value < windowMs)
    .sort((a, b) => a - b);
}

export interface ShootingStarQuotaVerdict {
  allowed: boolean;
  sentInWindow: number;
  // When the next star returns: the moment the oldest in-window send
  // ages out. Null when a star is available right now.
  nextFreeStarAtMs: number | null;
}

export function shootingStarQuotaVerdict(
  sentAtMs: readonly number[],
  allowance: ShootingStarAllowance,
  nowMs: number,
): ShootingStarQuotaVerdict {
  const inWindow = pruneSentAtMs(sentAtMs, allowance.windowMs, nowMs);
  if (inWindow.length < allowance.limit) {
    return {allowed: true, sentInWindow: inWindow.length, nextFreeStarAtMs: null};
  }
  return {
    allowed: false,
    sentInWindow: inWindow.length,
    nextFreeStarAtMs: inWindow[0] + allowance.windowMs,
  };
}
