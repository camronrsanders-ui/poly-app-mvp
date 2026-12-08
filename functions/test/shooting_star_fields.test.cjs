const test = require('node:test');
const assert = require('node:assert/strict');
const {
  FREE_SHOOTING_STAR_ALLOWANCE,
  SHOOTING_STAR_FREE_LIMIT,
  SHOOTING_STAR_INBOX_PAGE_SIZE,
  SHOOTING_STAR_INBOX_SCAN_PAGES,
  SHOOTING_STAR_QUOTA_WINDOW_MS,
  SHOOTING_STAR_TTL_MS,
  effectiveShootingStarState,
  pruneSentAtMs,
  resolveShootingStarAllowance,
  shootingStarQuotaVerdict,
} = require('../lib/shooting_star_fields.js');

const NOW = 1_760_000_000_000;
const DAY = 24 * 60 * 60_000;

test('the named constants carry the founder numbers', () => {
  assert.equal(SHOOTING_STAR_FREE_LIMIT, 1);
  assert.equal(SHOOTING_STAR_QUOTA_WINDOW_MS, 7 * DAY);
  assert.equal(SHOOTING_STAR_TTL_MS, 30 * DAY);
  assert.deepEqual(FREE_SHOOTING_STAR_ALLOWANCE, {
    limit: 1,
    windowMs: 7 * DAY,
  });
});

test('the inbox scan is bounded and can look past a full filtered page', () => {
  assert.ok(Number.isInteger(SHOOTING_STAR_INBOX_PAGE_SIZE));
  assert.ok(SHOOTING_STAR_INBOX_PAGE_SIZE >= 1);
  assert.ok(Number.isInteger(SHOOTING_STAR_INBOX_SCAN_PAGES));
  // More than one page: a waiting star behind a page of filtered-out
  // rows (expired, blocked, hidden sender) must still be reachable.
  assert.ok(SHOOTING_STAR_INBOX_SCAN_PAGES >= 2);
});

test('the quota resolves in one place to the free allowance', () => {
  // Billing is locked, so until the entitlements build plugs paid tiers
  // into resolveShootingStarAllowance, every member gets the free one.
  assert.deepEqual(resolveShootingStarAllowance(), FREE_SHOOTING_STAR_ALLOWANCE);
});

test('a first send inside the window is allowed', () => {
  const verdict = shootingStarQuotaVerdict([], FREE_SHOOTING_STAR_ALLOWANCE, NOW);
  assert.equal(verdict.allowed, true);
  assert.equal(verdict.sentInWindow, 0);
  assert.equal(verdict.nextFreeStarAtMs, null);
});

test('a second send inside 7 days is refused, with the return time', () => {
  const sentAt = NOW - 3 * DAY;
  const verdict = shootingStarQuotaVerdict(
    [sentAt],
    FREE_SHOOTING_STAR_ALLOWANCE,
    NOW,
  );
  assert.equal(verdict.allowed, false);
  assert.equal(verdict.sentInWindow, 1);
  assert.equal(verdict.nextFreeStarAtMs, sentAt + 7 * DAY);
});

test('a send exactly one window old no longer counts', () => {
  const verdict = shootingStarQuotaVerdict(
    [NOW - 7 * DAY],
    FREE_SHOOTING_STAR_ALLOWANCE,
    NOW,
  );
  assert.equal(verdict.allowed, true);
  assert.equal(verdict.sentInWindow, 0);
  assert.equal(verdict.nextFreeStarAtMs, null);
});

test('a send after the window is allowed again', () => {
  const verdict = shootingStarQuotaVerdict(
    [NOW - 8 * DAY],
    FREE_SHOOTING_STAR_ALLOWANCE,
    NOW,
  );
  assert.equal(verdict.allowed, true);
  assert.equal(verdict.sentInWindow, 0);
});

test('the verdict counts sends, never outcomes: a declined or expired send still spends the star', () => {
  // The verdict input is the raw send history — there is no parameter
  // for outcomes, so no decline/expiry path can refund a star.
  const recent = NOW - 60_000;
  const verdict = shootingStarQuotaVerdict(
    [recent],
    FREE_SHOOTING_STAR_ALLOWANCE,
    NOW,
  );
  assert.equal(verdict.allowed, false);
  assert.equal(verdict.nextFreeStarAtMs, recent + 7 * DAY);
});

test('prune keeps only in-window sends, oldest first', () => {
  const pruned = pruneSentAtMs(
    [NOW - 1000, NOW - 9 * DAY, NOW - 5000, Number.NaN],
    SHOOTING_STAR_QUOTA_WINDOW_MS,
    NOW,
  );
  assert.deepEqual(pruned, [NOW - 5000, NOW - 1000]);
});

test('a pending star is pending before its deadline and expired at it', () => {
  const star = {status: 'pending', expiresAtMs: NOW + SHOOTING_STAR_TTL_MS};
  assert.equal(effectiveShootingStarState(star, NOW), 'pending');
  assert.equal(
    effectiveShootingStarState(star, NOW + SHOOTING_STAR_TTL_MS - 1),
    'pending',
  );
  assert.equal(
    effectiveShootingStarState(star, NOW + SHOOTING_STAR_TTL_MS),
    'expired',
  );
});

test('answered stars keep their recorded state forever', () => {
  const accepted = {status: 'accepted', expiresAtMs: NOW - 1000};
  const declined = {status: 'declined', expiresAtMs: NOW - 1000};
  assert.equal(effectiveShootingStarState(accepted, NOW), 'accepted');
  assert.equal(effectiveShootingStarState(declined, NOW), 'declined');
});
