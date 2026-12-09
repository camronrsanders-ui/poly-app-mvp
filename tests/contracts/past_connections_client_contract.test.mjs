import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import assert from 'node:assert/strict';

const root = path.resolve(import.meta.dirname, '../..');
const read = (relativePath) =>
  fs.readFileSync(path.join(root, relativePath), 'utf8');

const fieldsTs = read('functions/src/past_connection_fields.ts');
const policyDart = read('lib/services/farewell_note_policy.dart');
const pastService = read('lib/services/past_connections_service.dart');
const connectionService = read('lib/services/connection_service.dart');
const profileDetail = read('lib/screens/profile/profile_detail_screen.dart');
const pastScreen = read('lib/screens/profile/past_connections_screen.dart');
const selfProfile = read('lib/screens/profile/self_profile_screen.dart');
const discover = read('lib/screens/discover/discover_screen.dart');
const messagingService = read('lib/services/messaging_service.dart');
const chatScreen = read('lib/screens/messages/chat_screen.dart');

// Extracts the single-quoted string entries of a TS/Dart array literal
// assigned to [marker] in [source].
function stringArrayAfter(source, marker) {
  const start = source.indexOf(marker);
  assert.notEqual(start, -1, `marker not found: ${marker}`);
  // The array opening bracket is the first '[' followed by a quote —
  // this skips type annotations like `string[]`.
  let open = source.indexOf('[', start);
  while (open !== -1 && !/^\s*'/.test(source.slice(open + 1, open + 8))) {
    open = source.indexOf('[', open + 1);
  }
  assert.notEqual(open, -1, `array not found after: ${marker}`);
  const close = source.indexOf(']', open);
  // Strip line comments first: the TS array's comments quote vocabulary
  // words ("fuck", "suck") that are not entries.
  const body = source.slice(open, close).replace(/\/\/[^\n]*/g, '');
  return [
    ...body.matchAll(/'((?:[^'\\]|\\.)*)'|"((?:[^"\\]|\\.)*)"/g),
  ].map((m) => (m[1] ?? m[2]).replace(/\\'/g, "'"));
}

test('Dart farewell-note vocabulary matches the TS module word for word', () => {
  const tsWords = stringArrayAfter(
    fieldsTs,
    'FAREWELL_NOTE_PROFANITY_WORDS',
  ).filter((w) => w.length > 0);
  const dartWords = stringArrayAfter(policyDart, 'profanityWords');
  assert.deepEqual(dartWords, tsWords);

  const tsPhrases = stringArrayAfter(
    fieldsTs,
    'FAREWELL_NOTE_ABUSE_PHRASES',
  );
  const dartPhrases = stringArrayAfter(policyDart, 'abusePhrases');
  assert.deepEqual(dartPhrases, tsPhrases);
});

test('Dart policy carries the exact bound and refusal copy', () => {
  assert.match(fieldsTs, /FAREWELL_NOTE_MAX_LENGTH = 120/);
  assert.match(policyDart, /maxLength = 120/);
  assert.match(
    policyDart,
    /That note can't be sent — it contains language that isn't allowed\./,
  );
  assert.match(
    policyDart,
    /You can reword it or end the connection without a note\./,
  );
  assert.match(fieldsTs, /You can reword it or end the connection without a note\./);
});

test('Dart policy mirrors the TS NFKD normalization via the generated fold table', () => {
  // The TS module normalizes with NFKD + \p{M} stripping + lowercase
  // before folding. Dart has neither, so the client carries a
  // generated per-code-point table for that pipeline; dropping it
  // reopens the evasion classes (mathematical letters, modifier
  // letters, dot-below letters, non-Latin combining marks) that the
  // differential parity harness caught. Pin its presence and a few
  // representative entries: U+1D41F MATHEMATICAL BOLD SMALL F -> f,
  // U+00B5 MICRO SIGN -> Greek mu (then the confusable fold -> u),
  // U+1E04 LATIN CAPITAL LETTER B WITH DOT BELOW -> b.
  assert.match(policyDart, /_nfkdFoldData/);
  assert.match(policyDart, /1d41f=f/);
  assert.match(policyDart, /b5=μ/);
  assert.match(policyDart, /1e04=b/);
  assert.match(policyDart, /_parseNfkdFold/);
});

test('Dart policy runs UgcTextPolicy first and does not widen it', () => {
  const ugc = read('lib/services/ugc_text_policy.dart');
  assert.match(policyDart, /UgcTextPolicy\.ensureAllowed/);
  // The note-scoped wordlist lives only in the farewell-note policy.
  assert.doesNotMatch(ugc, /profanityWords|you suck/);
});

test('PastConnectionsService calls the six callables with PR 1 params', () => {
  for (const name of [
    'listMyPastConnections',
    'returnPassedProfile',
    'dismissPassedProfile',
    'requestReconnect',
    'respondToReconnect',
    'dismissEndedConnection',
  ]) {
    assert.match(
      pastService,
      new RegExp(`callFunction\\(\\s*'${name}'[,\\)]`),
      `missing callable ${name}`,
    );
  }
  assert.match(pastService, /'toUid': _requiredOtherUid\(toUid\)/);
  assert.match(pastService, /'otherUid': _requiredOtherUid\(otherUid\)/);
  assert.match(pastService, /'accept': accept/);
  assert.match(pastService, /respondToReconnect\(String otherUid, bool accept\)/);
});

test('endConnection sends farewellNote only when non-empty', () => {
  assert.match(connectionService, /String\? farewellNote/);
  assert.match(
    connectionService,
    /if \(trimmedNote\.isNotEmpty\) 'farewellNote': trimmedNote/,
  );
});

test('end-connection dialog carries the note field and inline refusal', () => {
  assert.match(profileDetail, /Leave a note for \$name\? — optional/);
  assert.match(profileDetail, /FarewellNotePolicy\.refusalFor/);
  assert.match(profileDetail, /maxLength: FarewellNotePolicy\.maxLength/);
  assert.match(
    profileDetail,
    /ProfileEndConnectionAction = Future<void> Function\(\s*String otherUid, \{\s*String\? farewellNote,\s*\}\);/,
  );
});

test('Past Connections screen carries the spec states and copy', () => {
  for (const needle of [
    'Return to my Discover',
    "Passes older than 12 months can't be brought back",
    'Request to reconnect',
    'wants to reconnect',
    'Declined · you can ask again after',
    'Connected to you · ended',
    'You left a note: ',
    'left a note: ',
    'pending_outgoing',
    'pending_incoming',
    'declined_cooldown',
    'route_closed',
  ]) {
    assert.ok(pastScreen.includes(needle), `screen missing: ${needle}`);
  }
});

test('Profile entry carries the waiting-count badge', () => {
  assert.match(selfProfile, /title: const Text\('Past Connections'\)/);
  assert.match(selfProfile, /pendingIncomingCount/);
  assert.match(selfProfile, /PastConnectionsScreen/);
});

test('Discover Pass Undo calls returnPassedProfile', () => {
  assert.match(discover, /returnPassedProfile/);
  assert.match(discover, /label: 'Undo'/);
  assert.match(discover, /Back in your Discover/);
});

test('chat session: system stream, sessionStartedAt filter, system line', () => {
  assert.match(messagingService, /watchSystemMessages/);
  assert.match(messagingService, /'messageType', isEqualTo: 'system'/);
  assert.match(messagingService, /loadSessionStartedAt/);
  assert.match(messagingService, /\['sessionStartedAt'\]/);
  assert.match(chatScreen, /filterChatDocsToSession/);
  assert.match(chatScreen, /isSystemMessageData/);
  assert.match(chatScreen, /ChatSystemLine/);
  assert.match(chatScreen, /data\['messageType'\] == 'system'/);
});
