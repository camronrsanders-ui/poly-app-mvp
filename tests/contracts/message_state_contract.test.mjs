import fs from 'node:fs';
import path from 'node:path';
import {test} from 'node:test';
import assert from 'node:assert/strict';

// Cycle 4 §4 (C4-6) — presence + sent/delivered/read contract pins.
//
// These pins guard the privacy shape of the feature, not its pixels:
// raw heartbeats and receipt markers live only in functions-only
// collections; everything a user sees is a server projection; presence
// renders in Messages surfaces only; and the client never writes or
// reads raw read markers on message documents.

const root = path.resolve(import.meta.dirname, '../..');
const read = (relativePath) =>
  fs.readFileSync(path.join(root, relativePath), 'utf8');

const indexConfig = JSON.parse(read('firestore.indexes.json'));

function messagesIndex(fieldSequence) {
  return indexConfig.indexes.find((entry) => {
    if (entry.collectionGroup !== 'messages') return false;
    if (entry.fields.length !== fieldSequence.length) return false;
    return entry.fields.every((field, i) =>
      field.fieldPath === fieldSequence[i][0] && field.order === fieldSequence[i][1]);
  });
}

const rules = read('firestore.rules');
const fields = read('functions/src/message_state_fields.ts');
const callables = read('functions/src/message_state.ts');
const entry = read('functions/src/entry.ts');
const messagingService = read('lib/services/messaging_service.dart');
const messageStateService = read('lib/services/message_state_service.dart');
const chat = read('lib/screens/messages/chat_screen.dart');
const messagesList = read('lib/screens/messages/messages_screen.dart');
const header = read('lib/widgets/conversation_space_header.dart');
const profile = read('lib/screens/profile/profile_screen.dart');

test('§4 collections are functions-only in the rules', () => {
  for (const collection of [
    'messaging_settings',
    'presence_heartbeats',
    'conversation_receipts',
  ]) {
    const pattern = new RegExp(
      `match /${collection}/\\{[^}]+\\} \\{ allow read, write: if false; \\}`,
    );
    assert.match(rules, pattern, `${collection} must deny all client access`);
  }
});

test('the six message-state callables are exported from the entry point', () => {
  for (const name of [
    'getMyMessagingSettings',
    'updateMyMessagingSettings',
    'touchPresence',
    'getActiveNowPeers',
    'getConversationPeerState',
    'ackConversationReceipt',
  ]) {
    assert.match(entry, new RegExp(`\\b${name}\\b`), `${name} exported`);
    assert.match(callables, new RegExp(`export const ${name} = onCall`), `${name} is a callable`);
  }
});

test('presence window is a named constant of at most five minutes', () => {
  assert.match(fields, /PRESENCE_ACTIVE_WINDOW_MS = 5 \* 60_000/);
  assert.match(fields, /export function projectPresence/);
});

test('settings vocabulary has no everyone option and defaults fail closed', () => {
  assert.match(fields, /PRESENCE_SHARING_NOBODY: PresenceSharing = 'nobody'/);
  assert.match(fields, /presenceSharing: PRESENCE_SHARING_NOBODY/);
  assert.match(fields, /readReceiptsEnabled: false/);
  assert.doesNotMatch(fields, /'everyone'/);
  // Unknown patch fields are rejected, so no client can smuggle extra
  // state (e.g. a last-seen flag) into the settings document.
  assert.match(fields, /Unknown messaging setting/);
});

test('presence projection omits the field entirely for non-entitled viewers', () => {
  // The empty-object return is the contract: no active:false, no
  // timestamp, no last seen — for co-members, blocked pairs, and
  // Nobody-setting subjects alike.
  assert.match(fields, /if \(input\.blockedEitherWay\) return \{\};/);
  assert.match(fields, /if \(!input\.viewerIsConfirmedConnection\) return \{\};/);
  assert.doesNotMatch(fields, /lastSeen/);
  assert.doesNotMatch(callables, /lastSeen/);
  assert.doesNotMatch(messageStateService, /lastSeen/);
});

test('callables never return raw heartbeats, markers, or peer settings', () => {
  // The heartbeat field is written and read server-side only; no
  // response object in the callable module carries it (or any receipt
  // marker field) back to a client.
  assert.doesNotMatch(callables, /return \{[^}]*lastForegroundAt/);
  assert.doesNotMatch(callables, /deliveredMessageId/);
  assert.doesNotMatch(callables, /readMessageId/);
  assert.match(callables, /return \{touched: true\}/);
  assert.match(callables, /return \{acked: true\}/);
  // Presence answers are lists of entitled uids only.
  assert.match(callables, /return \{activeNowUids\}/);
  // Peer state includes peerActiveNow only when entitled and active.
  assert.match(callables, /if \(peerActive\) result\.peerActiveNow = true;/);
});

test('blocks cut off peer state and acks inside pre-existing conversations', () => {
  assert.match(callables, /no read\/presence data is served across a block/);
  assert.match(callables, /blockedEitherWay\(db, uid, otherUid\)/);
});

test('a member can only ack the other participant\'s messages', () => {
  assert.match(callables, /message\.get\('senderUid'\) !== otherUid/);
  assert.match(callables, /Receipts can only be recorded for the other participant/);
});

test('the latest-sent projection implements the honesty rule and the receipt matrix', () => {
  assert.match(fields, /export function projectLatestSentState/);
  // Read requires BOTH settings on.
  assert.match(fields, /input\.senderReadReceiptsEnabled\s*&&\s*input\.recipientReadReceiptsEnabled/);
  // Without a covering confirmation the state stays 'sent'.
  assert.match(fields, /return 'sent';/);
});

test('client message writes carry no read markers', () => {
  assert.doesNotMatch(messagingService, /'readBy'/);
  assert.doesNotMatch(messagingService, /markRead/);
  assert.doesNotMatch(chat, /readBy/);
  // The old per-bubble check treatment is gone: one status line under
  // the latest sent message only.
  assert.doesNotMatch(chat, /done_all_rounded/);
  assert.match(chat, /latest-sent-message-status/);
  assert.match(chat, /_latestSentStatusLabel\(doc\.id\)/);
});

test('client status words come only from the server projection', () => {
  // The label helper maps the projected state; the client floor is Sent
  // and the client never invents Delivered/Read on its own.
  assert.match(chat, /'delivered' => 'Delivered'/);
  assert.match(chat, /'read' => 'Read'/);
  assert.match(chat, /_ => 'Sent'/);
  assert.match(messageStateService, /callFunction\('getConversationPeerState'[,\)]/);
  assert.match(messageStateService, /callFunction\('ackConversationReceipt'[,\)]/);
  assert.match(messageStateService, /callFunction\('getActiveNowPeers'[,\)]/);
  assert.match(messageStateService, /callFunction\('touchPresence'[,\)]/);
});

test('presence renders ONLY in the conversation list and the conversation header', () => {
  assert.match(messagesList, /'Active now'/);
  assert.match(header, /'Active now'/);
  // Rendering confinement sweep: no other person-rendering surface may
  // mention presence at all — not the orbit, not the roster, not
  // Discover, not profiles.
  const forbiddenSurfaces = [
    'lib/screens/circle/my_circle_screen.dart',
    'lib/screens/discover/discover_screen.dart',
    'lib/screens/profile/profile_detail_screen.dart',
    'lib/screens/profile/self_profile_screen.dart',
    'lib/widgets/polycircle_spatial_orbit.dart',
  ];
  for (const surface of forbiddenSurfaces) {
    let source = '';
    try {
      source = read(surface);
    } catch {
      continue; // surface renamed/removed: nothing to confine
    }
    assert.doesNotMatch(source, /Active now/, `${surface} must not render presence`);
  }
  // Presence never appears as "Online" anywhere in the client.
  for (const source of [chat, messagesList, header, messageStateService]) {
    assert.doesNotMatch(source, /'Online'|"Online"/);
  }
});

test('presence in the list and header is words, never color alone', () => {
  assert.match(messagesList, /Text\(\s*'Active now'/);
  assert.match(header, /Text\(\s*'Active now'/);
  assert.match(header, /conversation-presence-dot/);
});

test('read state never renders in the conversation list', () => {
  assert.doesNotMatch(messagesList, /'Read'|'Delivered'/);
  assert.doesNotMatch(messagesList, /latestSentState/);
});

test('settings screen carries the plain-word options and the exact explainer', () => {
  assert.match(profile, /Share when I'm active/);
  assert.match(profile, /child: Text\('Nobody'\)/);
  assert.match(profile, /child: Text\('My connections'\)/);
  assert.match(profile, /Send read receipts/);
  assert.match(
    profile,
    /people you message can see when you've read[\s\S]{0,120}It's always both ways\./,
  );
  // Defaults on screen are the privacy defaults.
  assert.match(profile, /String _presenceSharing = 'nobody'/);
  assert.match(profile, /bool _readReceiptsEnabled = false/);
});

test('Firestore indexes include the latest-sent lookup composite', () => {
  // The latest-sent query in getConversationPeerState filters on
  // conversationId, senderUid and messageType and orders by createdAt
  // descending. Neither the emulator nor unit tests can detect a
  // missing index (production throws FAILED_PRECONDITION and the whole
  // peer-state projection fails), so this pin is the CI-level guard.
  assert.match(
    callables,
    /\.where\('conversationId', '==', conversationId\)\s*\.where\('senderUid', '==', uid\)\s*\.where\('messageType', '==', 'text'\)\s*\.orderBy\('createdAt', 'desc'\)/,
  );
  assert.ok(
    messagesIndex([
      ['conversationId', 'ASCENDING'],
      ['senderUid', 'ASCENDING'],
      ['messageType', 'ASCENDING'],
      ['createdAt', 'DESCENDING'],
    ]),
    'Missing composite index for the latest-sent query ' +
      '(conversationId, senderUid, messageType, createdAt desc)',
  );
});

test('heartbeat lives in the shell and is foreground-only', () => {
  const shell = read('lib/screens/main_shell.dart');
  assert.match(shell, /Timer\.periodic\(const Duration\(minutes: 1\)/);
  assert.match(shell, /if \(_appForegrounded\) _touchPresence\(\)/);
  assert.match(shell, /touchPresence\(\)/);
});
