import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import assert from 'node:assert/strict';

const root = path.resolve(import.meta.dirname, '../..');
const read = (relativePath) =>
  fs.readFileSync(path.join(root, relativePath), 'utf8');

const indexTs = read('functions/src/index.ts');
const entry = read('functions/src/entry.ts');
const pastConnections = read('functions/src/past_connections.ts');
const fields = read('functions/src/past_connection_fields.ts');
const safety = read('functions/src/safety.ts');
const rules = read('firestore.rules');
const indexes = JSON.parse(read('firestore.indexes.json'));
const service = read('lib/services/past_connections_service.dart');

const NEW_CALLABLES = [
  'listMyPastConnections',
  'returnPassedProfile',
  'dismissPassedProfile',
  'requestReconnect',
  'respondToReconnect',
  'dismissEndedConnection',
];

test('entry.ts exports the six Past Connections callables', () => {
  for (const name of NEW_CALLABLES) {
    assert.match(
      entry,
      new RegExp(`${name},?\\s*`),
      `entry.ts must export ${name}`,
    );
    assert.match(
      pastConnections,
      new RegExp(`export const ${name} = onCall`),
      `${name} must be an onCall export`,
    );
    assert.match(
      service,
      new RegExp(`callFunction\\(\\s*'${name}'[,\\)]`),
      `the Dart service must call ${name} by its literal name`,
    );
  }
  assert.match(entry, /from '.\/past_connections'/);
});

test('every Past Connections callable is App-Check protected and member-gated', () => {
  const sections = pastConnections.split('export const ').slice(1);
  assert.equal(sections.length, NEW_CALLABLES.length);
  for (const section of sections) {
    assert.match(section, /enforceAppCheck:\s*true/);
    assert.match(section, /requireUid\(request\.auth\)/);
    assert.match(section, /assertActive\(uid\)/);
    assert.match(section, /enforceRateLimit\(uid,/);
  }
});

test('listMyPastConnections derives identity ONLY from request.auth', () => {
  const section =
    pastConnections.match(
      /export const listMyPastConnections[\s\S]*?export const returnPassedProfile/,
    )?.[0] ?? '';
  assert.match(section, /const uid = requireUid\(request\.auth\)/);
  // No target-uid parameter may project another member's list.
  assert.doesNotMatch(section, /request\.data/);
  assert.doesNotMatch(section, /requireTargetUid/);
  // Ended rows derive from the caller's own inactive unmatched matches.
  assert.match(section, /\.where\('userAUid', '==', uid\)/);
  assert.match(section, /\.where\('userBUid', '==', uid\)/);
  assert.match(section, /\.where\('active', '==', false\)/);
  assert.match(section, /endedReason'\) !== 'unmatched'/);
  // Blocked / ever-blocked pairs never appear (§5b.6).
  assert.match(section, /pair_block_history/);
  assert.match(section, /pairClosed\(pair\)/);
  assert.match(section, /pairClosed\(candidate\.pair\)/);
});

test('the pair block gate uses one generic refusal that cannot leak a block', () => {
  assert.match(pastConnections, /const NOT_AVAILABLE = 'This is not available\.'/);
  assert.match(pastConnections, /'permission-denied', NOT_AVAILABLE/);
  const gateCount =
    pastConnections.match(/history\.exists\) \{\s*throw notAvailable\(\)/g) ??
    [];
  assert.ok(
    gateCount.length >= 3,
    'request/respond/forget must all gate on block-or-history first',
  );
});

test('endConnection validates the farewell note BEFORE ending', () => {
  const section =
    safety.match(/export const endConnection[\s\S]*$/)?.[0] ?? '';
  const validateIndex = section.indexOf('normalizeFarewellNote');
  const transactionIndex = section.indexOf('db.runTransaction');
  assert.ok(validateIndex >= 0, 'endConnection must validate the note');
  assert.ok(
    transactionIndex > validateIndex,
    'note validation must precede the ending transaction',
  );
  assert.match(section, /HttpsError\('invalid-argument', message\)/);
  // The overlay is created only on the active -> inactive transition:
  // the create sits after the already-inactive early return.
  const earlyReturnIndex = section.indexOf(
    "if (match.get('active') !== true) return;",
  );
  const createIndex = section.indexOf('tx.create(endedConnectionRef');
  assert.ok(earlyReturnIndex >= 0 && createIndex > earlyReturnIndex);
  assert.match(section, /tx\.create\(endedConnectionRef, overlayPayload\)/);
  assert.match(section, /farewellNote\s*\n?\s*\? \{text: farewellNote, fromUid: uid, atMs: endedNowMs\}/);
});

test('blockUser writes pair_block_history and purges overlay and passes', () => {
  const section =
    safety.match(/export const blockUser[\s\S]*?export const unblockUser/)?.[0] ??
    '';
  assert.match(section, /collection\('pair_block_history'\)\.doc\(pair\)/);
  assert.match(section, /tx\.create\(blockHistoryRef, \{/);
  assert.match(section, /firstBlockedAtMs: blockNowMs/);
  assert.match(section, /blockCount: Number\(blockHistory\.get\('blockCount'\) \?\? 0\) \+ 1/);
  assert.match(section, /tx\.delete\(endedConnectionRef\)/);
  assert.match(section, /tx\.delete\(outgoingPassRef\)/);
  assert.match(section, /tx\.delete\(incomingPassRef\)/);
  // The permanence rationale is recorded at the write site.
  assert.match(section, /unblockUser does not touch/);
});

test('unblockUser never deletes pair_block_history', () => {
  const section =
    safety.match(/export const unblockUser[\s\S]*?export const listMyBlocks/)?.[0] ??
    '';
  assert.doesNotMatch(section, /pair_block_history/);
  assert.doesNotMatch(section, /ended_connections/);
});

test('rules deny all client access to both new collections', () => {
  assert.match(
    rules,
    /match \/ended_connections\/\{pairId\} \{\s*allow read, write: if false;\s*\}/,
  );
  assert.match(
    rules,
    /match \/pair_block_history\/\{pairId\} \{\s*allow read, write: if false;\s*\}/,
  );
});

test('the profile_passes composite index exists', () => {
  const found = indexes.indexes.some(
    (index) =>
      index.collectionGroup === 'profile_passes' &&
      index.fields.length === 2 &&
      index.fields[0].fieldPath === 'fromUid' &&
      index.fields[0].order === 'ASCENDING' &&
      index.fields[1].fieldPath === 'createdAt' &&
      index.fields[1].order === 'DESCENDING',
  );
  assert.ok(found, 'profile_passes (fromUid ASC, createdAt DESC) index required');
});

test('the decline branch writes nothing outside the overlay document', () => {
  const decline =
    pastConnections.match(
      /BEGIN DECLINE BRANCH[\s\S]*?END DECLINE BRANCH/,
    )?.[0] ?? '';
  assert.ok(decline.length > 0, 'decline branch markers must exist');
  assert.match(decline, /applyDecline\(overlay, otherUid, nowMs\)/);
  assert.match(decline, /tx\.set\(overlayRef/);
  // Exactly one transactional write in the branch, to the overlay doc:
  // no notification, no message, no event of any kind (§5b.5).
  const writes = decline.match(/tx\.(set|create|update|delete)\(/g) ?? [];
  assert.equal(writes.length, 1);
  assert.doesNotMatch(decline, /collection\('messages'\)/);
  assert.doesNotMatch(decline, /\.doc\(\)\.set\(/);
});

test('accept restores the match, restarts the conversation, deletes the overlay', () => {
  assert.match(pastConnections, /endedReason: FieldValue\.delete\(\)/);
  assert.match(pastConnections, /sessionStartedAt: FieldValue\.serverTimestamp\(\)/);
  assert.match(pastConnections, /lastMessageId: FieldValue\.delete\(\)/);
  assert.match(pastConnections, /tx\.delete\(overlayRef\)/);
  // The one system line that opens the new session.
  assert.match(pastConnections, /senderUid: 'system'/);
  assert.match(pastConnections, /text: 'You reconnected\.'/);
  assert.match(pastConnections, /messageType: 'system'/);
});

test('the farewell-note vocabulary lives in past_connection_fields.ts only', () => {
  assert.match(fields, /FAREWELL_NOTE_MAX_LENGTH = 120/);
  assert.match(fields, /FAREWELL_NOTE_PROFANITY_WORDS/);
  assert.match(fields, /FAREWELL_NOTE_ABUSE_PHRASES/);
  assert.match(fields, /'you suck'/);
  assert.match(fields, /RECONNECT_REQUEST_TTL_MS = 90 \*/);
  assert.match(fields, /RECONNECT_COOLDOWN_MS = 183 \*/);
  assert.match(fields, /MAX_PENDING_OUTGOING_REQUESTS = 5/);
  assert.match(fields, /PASSED_RETENTION_LIMIT = 200/);
  // The callable module consumes the vocabulary; it does not redefine it.
  assert.doesNotMatch(pastConnections, /FAREWELL_NOTE_PROFANITY_WORDS\s*=/);
  assert.doesNotMatch(safety, /FAREWELL_NOTE_PROFANITY_WORDS/);
});

test('requestReconnect enforces the pair state and the outgoing cap', () => {
  const section =
    pastConnections.match(
      /export const requestReconnect[\s\S]*?export const respondToReconnect/,
    )?.[0] ?? '';
  assert.match(section, /countPendingOutgoing/);
  assert.match(section, /MAX_PENDING_OUTGOING_REQUESTS/);
  assert.match(section, /canSendRequest\(overlay, uid, nowMs\)/);
  assert.match(section, /assertEndedMatch\(match, uid\)/);
  // Item 8: the cap is re-counted INSIDE the transaction (tx.get on the
  // same query), not only before it. That closes the common cross-pair
  // case (both overlays already exist); a query read does not lock
  // against phantom inserts, so a brand-new overlay created
  // concurrently can still slip past — see the comment in the source.
  assert.match(section, /tx\.get\(outgoingQuery\)/);
  assert.match(section, /outgoingTxCount >= MAX_PENDING_OUTGOING_REQUESTS/);
});

test('respondToReconnect rejects when either participant has forgotten', () => {
  const section =
    pastConnections.match(
      /export const respondToReconnect[\s\S]*?export const dismissEndedConnection/,
    )?.[0] ?? '';
  // Both branches (decline and accept) gate on the shared verdict,
  // which refuses when either participant has forgotten.
  const verdictUses = section.match(/canRespondToReconnect\(overlay, otherUid, nowMs\)/g) ?? [];
  assert.ok(verdictUses.length >= 2, 'decline and accept must both check forgottenBy via canRespondToReconnect');
  assert.match(fields, /eitherParticipantForgotten/);
  assert.match(fields, /canRespondToReconnect/);
});

test('dismissEndedConnection clears the pending request via applyForget', () => {
  const section =
    pastConnections.match(
      /export const dismissEndedConnection[\s\S]*$/,
    )?.[0] ?? '';
  assert.match(section, /applyForget\(overlay, uid\)/);
  assert.match(fields, /applyForget/);
});

test('account deletion sweeps ended_connections overlays for the user', () => {
  const deletion =
    indexTs.match(/export const deleteMyAccount[\s\S]*?export \{blockUser/)?.[0] ?? '';
  assert.ok(deletion.length > 0, 'deleteMyAccount section must be found');
  assert.match(
    deletion,
    /collection\('ended_connections'\)\.where\('participantUids', 'array-contains', uid\)/,
  );
  assert.match(deletion, /deleteDocs\(endedConnections\.docs\)/);
});

test('returnPassedProfile deletes the caller pass and stays silent on blocks', () => {
  const section =
    pastConnections.match(
      /export const returnPassedProfile[\s\S]*?export const dismissPassedProfile/,
    )?.[0] ?? '';
  assert.match(section, /collection\('profile_passes'\)\.doc\(`\$\{uid\}_\$\{toUid\}`\)\.delete\(\)/);
  assert.match(section, /return \{returned: true\}/);
});

test('dismissPassedProfile marks the pass dismissed without deleting it', () => {
  const section =
    pastConnections.match(
      /export const dismissPassedProfile[\s\S]*?export const requestReconnect/,
    )?.[0] ?? '';
  assert.match(section, /set\(\{dismissed: true\}, \{merge: true\}\)/);
});
