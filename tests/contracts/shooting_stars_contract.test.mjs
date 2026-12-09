import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import assert from 'node:assert/strict';

const root = path.resolve(import.meta.dirname, '../..');
const read = (relativePath) =>
  fs.readFileSync(path.join(root, relativePath), 'utf8');

const indexTs = read('functions/src/index.ts');
const entry = read('functions/src/entry.ts');
const stars = read('functions/src/shooting_stars.ts');
const fields = read('functions/src/shooting_star_fields.ts');
const rules = read('firestore.rules');
const indexes = JSON.parse(read('firestore.indexes.json'));
const service = read('lib/services/shooting_star_service.dart');

const NEW_CALLABLES = [
  'sendShootingStar',
  'respondToShootingStar',
  'listMyShootingStars',
];

test('entry.ts exports the three Shooting Stars callables', () => {
  for (const name of NEW_CALLABLES) {
    assert.match(entry, new RegExp(`${name},?\\s*`), `entry.ts must export ${name}`);
    assert.match(
      stars,
      new RegExp(`export const ${name} = onCall`),
      `${name} must be an onCall export`,
    );
    assert.match(
      service,
      new RegExp(`callFunction\\(\\s*'${name}'[,\\)]`),
      `the Dart service must call ${name} by its literal name`,
    );
  }
  assert.match(entry, /from '.\/shooting_stars'/);
});

test('every Shooting Stars callable is App-Check protected and member-gated', () => {
  const sections = stars.split('export const ').slice(1);
  assert.equal(sections.length, NEW_CALLABLES.length);
  for (const section of sections) {
    assert.match(section, /enforceAppCheck:\s*true/);
    assert.match(section, /requireUid\(request\.auth\)/);
    assert.match(section, /assertActive\(uid\)/);
    assert.match(section, /enforceRateLimit\(uid,/);
  }
});

test('the quota number resolves through the ONE tier-limits source (X6)', () => {
  // The window and TTL are the star feature's own constants.
  assert.match(fields, /SHOOTING_STAR_QUOTA_WINDOW_MS = 7 \* 24 \* 60 \* 60_000/);
  assert.match(fields, /SHOOTING_STAR_TTL_MS = 30 \* 24 \* 60 \* 60_000/);
  // The fields module carries NO tier number of its own: it adapts
  // the tier table's shootingStarsPerWeek count.
  assert.match(fields, /export function resolveShootingStarAllowance/);
  assert.match(fields, /shootingStarsPerWeek/);
  assert.doesNotMatch(fields, /SHOOTING_STAR_FREE_LIMIT/);
  assert.doesNotMatch(fields, /FREE_SHOOTING_STAR_ALLOWANCE/);
  // Both quota consumers resolve through resolveTierLimits: the send
  // path reads the caller's billing state inside its transaction, the
  // list path through the shared loader.
  assert.match(
    stars,
    /resolveShootingStarAllowance\(\s*resolveTierLimits\(billingSnap\.data\(\), nowMs\)\.limits,?\s*\)/,
  );
  assert.match(stars, /loadCallerTierLimits\(db, uid\)/);
  assert.match(stars, /resolveShootingStarAllowance\(callerTier\.limits\)/);
  // Ruling: a star send is governed by its weekly quota alone — it
  // never consumes a Discover decision (passes/interests only).
  assert.doesNotMatch(stars, /consumeDiscoverDecision/);
});

test('send counts the quota on SEND inside the transaction and never refunds it', () => {
  const section =
    stars.match(/export const sendShootingStar[\s\S]*?export const respondToShootingStar/)?.[0] ?? '';
  assert.match(section, /shootingStarQuotaVerdict\(sentList, allowance, nowMs\)/);
  assert.match(section, /collection\('shooting_star_senders'\)\.doc\(uid\)/);
  assert.match(section, /nextFreeStarAtMs: verdict\.nextFreeStarAtMs/);
  assert.match(section, /'resource-exhausted'/);
  // No path anywhere in the module deletes or rewrites a sender quota
  // document to hand a star back after a decline or an expiry.
  assert.doesNotMatch(stars, /tx\.delete\(quotaRef\)/);
  assert.doesNotMatch(stars, /sentAtMs: \[\]/);
});

test('send checks the block surface FIRST with one generic refusal', () => {
  const section =
    stars.match(/export const sendShootingStar[\s\S]*?export const respondToShootingStar/)?.[0] ?? '';
  assert.match(stars, /const NOT_AVAILABLE = 'This is not available\.'/);
  assert.match(stars, /'permission-denied', NOT_AVAILABLE/);
  const gateIndex = section.indexOf('history.exists');
  const quotaIndex = section.indexOf('shootingStarQuotaVerdict');
  assert.ok(gateIndex >= 0 && quotaIndex > gateIndex,
    'the tombstone/block gate must precede the quota write path');
  assert.match(section, /blockForward\.exists \|\| blockReverse\.exists \|\| history\.exists/);
  assert.match(section, /collection\('pair_block_history'\)\.doc\(pair\)/);
});

test('send refuses hidden targets, existing connections, and ended pairs', () => {
  const section =
    stars.match(/export const sendShootingStar[\s\S]*?export const respondToShootingStar/)?.[0] ?? '';
  // Hidden / not-open profiles cannot be starred (the likeProfile gate).
  assert.match(section, /assertCanReceiveNewConnection\(targetProfile\)/);
  assert.match(section, /You are already connected with this person\./);
  // A pending star to the same person cannot be duplicated.
  assert.match(section, /A shooting star is already on its way to this person\./);
  assert.match(section, /effectiveShootingStarState\(existingStar, nowMs\)/);
});

test('the decline branch is silent: exactly one write, to the star document', () => {
  const decline =
    stars.match(/BEGIN DECLINE BRANCH[\s\S]*?END DECLINE BRANCH/)?.[0] ?? '';
  assert.ok(decline.length > 0, 'decline branch markers must exist');
  const writes = decline.match(/tx\.(set|create|update|delete)\(/g) ?? [];
  assert.equal(writes.length, 1);
  assert.match(decline, /tx\.set\(\s*starRef,/);
  assert.match(decline, /status: 'declined'/);
  assert.doesNotMatch(decline, /collection\('messages'\)/);
  assert.doesNotMatch(decline, /collection\('notifications'\)/);
});

test('accept forms the connection through the existing match machinery', () => {
  const section =
    stars.match(/export const respondToShootingStar[\s\S]*?export const listMyShootingStars/)?.[0] ?? '';
  // The same like documents likeProfile writes, both directions.
  assert.match(section, /collection\('likes'\)\.doc\(`\$\{otherUid\}_\$\{uid\}`\)/);
  assert.match(section, /collection\('likes'\)\.doc\(`\$\{uid\}_\$\{otherUid\}`\)/);
  // The same match document shape (created exactly once).
  assert.match(section, /tx\.create\(matchRef, \{\s*matchId: pair,\s*userAUid,\s*userBUid,/);
  // The fresh-session conversation shape §5b established.
  assert.match(section, /sessionStartedAt: FieldValue\.serverTimestamp\(\)/);
  // No system line for a first connection (the likeProfile path has none).
  assert.doesNotMatch(section, /senderUid: 'system'/);
});

test('accept is idempotent when the connection already exists', () => {
  const section =
    stars.match(/export const respondToShootingStar[\s\S]*?export const listMyShootingStars/)?.[0] ?? '';
  const idempotentIndex = section.indexOf("match.get('active') === true");
  const createIndex = section.indexOf('tx.create(matchRef');
  assert.ok(idempotentIndex >= 0 && createIndex > idempotentIndex,
    'the already-connected early path must precede the match create');
});

test('list derives identity ONLY from request.auth and hides closed pairs', () => {
  const section =
    stars.match(/export const listMyShootingStars[\s\S]*$/)?.[0] ?? '';
  assert.match(section, /const uid = requireUid\(request\.auth\)/);
  assert.doesNotMatch(section, /requireTargetUid/);
  assert.match(section, /\.where\('toUid', '==', uid\)/);
  assert.match(section, /\.where\('fromUid', '==', uid\)/);
  assert.match(section, /pair_block_history/);
  assert.match(section, /pairClosed\(row\.pair\)/);
  // Received stars show the sender through the shared public projection.
  assert.match(section, /toProfileView\(row\.otherUid, profile\.data\(\)!\)/);
  // A star from someone the recipient has passed never surfaces.
  assert.match(section, /passedByMe\.has\(`\$\{uid\}_\$\{row\.otherUid\}`\)/);
  // Sent state is honest: a live match reads as connected.
  assert.match(section, /state: connected\s*\? 'connected'/);
  // The inbox scans stored-pending stars in bounded pages with a
  // cursor, so answered stars can never crowd a waiting star out.
  assert.match(section, /\.where\('status', '==', 'pending'\)/);
  assert.match(section, /SHOOTING_STAR_INBOX_SCAN_PAGES/);
  assert.match(section, /SHOOTING_STAR_INBOX_PAGE_SIZE/);
  assert.match(section, /\.startAfter\(inboxCursor\)/);
  // The sender's CURRENT visibility authorizes the inbox projection
  // through the shared profile_access rule: a sender who hid their
  // profile after sending does not surface.
  assert.match(section, /canViewOwnerProfile\(db, uid, row\.otherUid\)/);
});

test('rules deny all client access to both star collections', () => {
  assert.match(
    rules,
    /match \/shooting_stars\/\{starId\} \{\s*allow read, write: if false;\s*\}/,
  );
  assert.match(
    rules,
    /match \/shooting_star_senders\/\{uid\} \{\s*allow read, write: if false;\s*\}/,
  );
});

test('the shooting_stars composite indexes exist', () => {
  // Sent list: (fromUid ASC, createdAt DESC).
  const sentFound = indexes.indexes.some(
    (index) =>
      index.collectionGroup === 'shooting_stars' &&
      index.fields.length === 2 &&
      index.fields[0].fieldPath === 'fromUid' &&
      index.fields[0].order === 'ASCENDING' &&
      index.fields[1].fieldPath === 'createdAt' &&
      index.fields[1].order === 'DESCENDING',
  );
  assert.ok(sentFound, 'shooting_stars (fromUid ASC, createdAt DESC) index required');
  // Received inbox scan: (toUid ASC, status ASC, createdAt DESC) — the
  // status leg is what lets the query ask for stored-pending only.
  const receivedFound = indexes.indexes.some(
    (index) =>
      index.collectionGroup === 'shooting_stars' &&
      index.fields.length === 3 &&
      index.fields[0].fieldPath === 'toUid' &&
      index.fields[0].order === 'ASCENDING' &&
      index.fields[1].fieldPath === 'status' &&
      index.fields[1].order === 'ASCENDING' &&
      index.fields[2].fieldPath === 'createdAt' &&
      index.fields[2].order === 'DESCENDING',
  );
  assert.ok(
    receivedFound,
    'shooting_stars (toUid ASC, status ASC, createdAt DESC) index required',
  );
});

test('account deletion sweeps shooting stars and the quota document', () => {
  const deletion =
    indexTs.match(/export const deleteMyAccount[\s\S]*?export \{blockUser/)?.[0] ?? '';
  assert.ok(deletion.length > 0, 'deleteMyAccount section must be found');
  assert.match(
    deletion,
    /collection\('shooting_stars'\)\.where\('participantUids', 'array-contains', uid\)/,
  );
  assert.match(deletion, /deleteDocs\(shootingStars\.docs\)/);
  assert.match(deletion, /writer\.delete\(db\.collection\('shooting_star_senders'\)\.doc\(uid\)\)/);
  for (const action of [
    'shooting_star_send',
    'shooting_star_respond',
    'shooting_stars_list',
  ]) {
    assert.match(
      deletion,
      new RegExp(`'${action}'`),
      `deleteMyAccount must sweep the ${action} rate-limit doc`,
    );
  }
});

test('stars never touch the orbit: no star state is written to circle projections', () => {
  assert.doesNotMatch(stars, /collection\('circles'\)/);
  assert.doesNotMatch(stars, /collection\('circle_memberships'\)/);
  assert.doesNotMatch(fields, /collection\(/);
});
