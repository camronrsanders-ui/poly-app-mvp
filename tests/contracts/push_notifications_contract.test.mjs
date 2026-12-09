import fs from 'node:fs';
import path from 'node:path';
import {test} from 'node:test';
import assert from 'node:assert/strict';

// Push notifications (checklist X7) contract pins.
//
// These pins guard the safety shape of the feature, not its pixels:
// every send flows through one helper whose FIRST gate is the
// emulator check; the four wired call-site files call the notify
// wrappers with the pinned categories; the 1:1 message path is a
// narrow trigger that can never carry message text into a payload;
// tokens and preferences live in functions-only collections; and
// account deletion sweeps the new state. The founder's rig runs the
// backend in the emulator, so the emulator pin is load-bearing: if
// it ever moves after the FCM call, these tests fail first.

const root = path.resolve(import.meta.dirname, '../..');
const read = (relativePath) =>
  fs.readFileSync(path.join(root, relativePath), 'utf8');

const rules = read('firestore.rules');
const fields = read('functions/src/push_notification_fields.ts');
const plumbing = read('functions/src/push_notifications.ts');
const entry = read('functions/src/entry.ts');
const index = read('functions/src/index.ts');
const shootingStars = read('functions/src/shooting_stars.ts');
const circleMembership = read('functions/src/circle_membership.ts');
const groupMessaging = read('functions/src/group_messaging.ts');
const pastConnections = read('functions/src/past_connections.ts');
const pubspec = read('pubspec.yaml');
const pubspecLock = read('pubspec.lock');
const entitlements = read('ios/Runner/Runner.entitlements');
const infoPlist = read('ios/Runner/Info.plist');
const router = read('lib/services/push_notification_router.dart');
const pushService = read('lib/services/push_notification_service.dart');
const settingsScreen = read(
  'lib/screens/profile/notification_settings_screen.dart',
);

test('X7 collections are functions-only in the rules', () => {
  for (const collection of [
    'push_tokens',
    'push_notification_settings',
    'push_token_owners',
  ]) {
    const pattern = new RegExp(
      `match /${collection}/\\{[^}]+\\} \\{ allow read, write: if false; \\}`,
    );
    assert.match(rules, pattern, `${collection} must deny all client access`);
  }
});

test('the four push callables and the message trigger are exported from the entry point', () => {
  for (const name of [
    'registerPushToken',
    'unregisterPushToken',
    'getMyNotificationSettings',
    'updateMyNotificationSettings',
    'notifyNewDirectMessage',
  ]) {
    assert.match(entry, new RegExp(`\\b${name}\\b`), `${name} must be exported`);
  }
  assert.match(entry, /from '\.\/push_notifications'/);
});

test('EMULATOR SAFETY: the emulator check is evaluated before any FCM send exists', () => {
  const emulatorCheck = plumbing.indexOf(
    "process.env.FUNCTIONS_EMULATOR === 'true'",
  );
  const sendCall = plumbing.indexOf('sendEachForMulticast');
  assert.ok(emulatorCheck >= 0, 'the send helper must check FUNCTIONS_EMULATOR');
  assert.ok(sendCall >= 0, 'the send helper must send via sendEachForMulticast');
  assert.ok(
    emulatorCheck < sendCall,
    'the emulator gate must precede the FCM call in the helper',
  );
  // The gate itself is the pure function's first verdict.
  const gateBody = fields.slice(fields.indexOf('export function evaluatePushSend'));
  assert.ok(
    gateBody.indexOf('emulatorMode') < gateBody.indexOf('categoryEnabled'),
    'evaluatePushSend must check emulator mode before the preference',
  );
  assert.ok(
    gateBody.indexOf('categoryEnabled') < gateBody.indexOf('blockedEitherWay'),
    'evaluatePushSend must check the preference before the block gate',
  );
});

test('every wired event calls its notify wrapper after committing', () => {
  assert.match(shootingStars, /await notifyShootingStarReceived\(db, /);
  assert.match(circleMembership, /await notifyCircleInvite\(db, /);
  // Group invitations are created in TWO places: createGroupChat and
  // inviteToGroupChat. Both must notify.
  const groupNotifySites = groupMessaging.match(/await notifyGroupInvite\(db, /g);
  assert.equal(groupNotifySites?.length, 2, 'both group invite sites notify');
  assert.match(pastConnections, /await notifyReconnectRequest\(db, /);
});

test('each wired event invokes the helper with its pinned category', () => {
  assert.match(plumbing, /category: 'shootingStars'/);
  assert.match(plumbing, /category: 'directMessages'/);
  const invitationSends = plumbing.match(/category: 'invitations'/g);
  assert.equal(
    invitationSends?.length,
    3,
    'circle invites, group invites, and reconnect requests share invitations',
  );
  // Group MESSAGES are not wired in this build: the groupMessages
  // category exists as a preference only, so no send may use it yet.
  assert.doesNotMatch(plumbing, /category: 'groupMessages'/);
});

test('the message trigger is narrow and can never carry message text', () => {
  assert.match(plumbing, /onDocumentCreated\(\s*'messages\/\{messageId\}'/);
  assert.match(plumbing, /data\.messageType !== 'text'/);
  assert.match(plumbing, /senderUid === 'system'/);
  assert.match(plumbing, /conversation\.get\('active'\) !== true/);
  // The trigger reads routing fields only — never the message text.
  assert.doesNotMatch(plumbing, /data\.text\b/);
  assert.doesNotMatch(plumbing, /\.get\('text'\)/);
  // And the payload builder itself has no parameter that could carry
  // a message body.
  const builder = fields.slice(
    fields.indexOf('export function buildDirectMessagePayload'),
  );
  assert.doesNotMatch(builder, /messageText|messageBody|text:/);
});

test('dead tokens are pruned on permanent FCM errors only', () => {
  assert.match(plumbing, /isPrunableTokenError\(result\.error\?\.code\)/);
  assert.match(fields, /messaging\/registration-token-not-registered/);
  assert.match(fields, /messaging\/invalid-registration-token/);
});

test('account deletion sweeps the push collections and their rate limits', () => {
  assert.match(index, /collection\('push_tokens'\)\.doc\(uid\)/);
  assert.match(index, /collection\('push_notification_settings'\)\.doc\(uid\)/);
  assert.match(index, /collection\('push_token_owners'\)/);
  for (const action of [
    'push_token_register',
    'push_token_unregister',
    'push_settings_get',
    'push_settings_update',
  ]) {
    assert.match(index, new RegExp(`'${action}'`), `${action} must be swept`);
  }
});

test('founder-pinned defaults live in the fields module', () => {
  assert.match(fields, /shootingStars: true/);
  assert.match(fields, /invitations: true/);
  assert.match(fields, /directMessages: true/);
  assert.match(fields, /groupMessages: false/);
});

test('the client pins firebase_messaging in pubspec and the lockfile', () => {
  assert.match(pubspec, /firebase_messaging: \^16\.5\.0/);
  assert.match(pubspecLock, /firebase_messaging:\n\s+dependency: "direct main"/);
  assert.match(pubspecLock, /firebase_messaging_platform_interface:/);
  assert.match(pubspecLock, /firebase_messaging_web:/);
});

test('the committed iOS project is configured for remote notifications', () => {
  assert.match(entitlements, /<key>aps-environment<\/key>/);
  assert.match(entitlements, /<string>development<\/string>/);
  assert.match(infoPlist, /<key>UIBackgroundModes<\/key>/);
  assert.match(infoPlist, /<string>remote-notification<\/string>/);
});

test('the client routing table covers exactly the five wired types', () => {
  for (const type of [
    'shooting_star',
    'circle_invite',
    'group_invite',
    'reconnect_request',
    'direct_message',
  ]) {
    assert.match(router, new RegExp(`'${type}'`), `${type} must route`);
  }
  // §2D: routing data never carries relationship structure.
  assert.doesNotMatch(router, /linkedUid|relationshipStructure/);
  // Fully generic previews (founder-ratified): no personal name —
  // including the peer display name the first build carried for the
  // chat header — exists anywhere in the routing surface. A message
  // tap lands on the Messages tab; the name loads behind the
  // authenticated open, from app data.
  assert.doesNotMatch(router, /otherDisplayName|displayName/);
});

test('previews are fully generic: no personal name can enter a payload', () => {
  // RE-PINNED 2026-12-08 on independent review, founder-ratified:
  // the first build's payloads carried the sender's name and
  // Circle/group names; member-authored names are user-generated
  // text that can disclose something personal on a locked phone, so
  // the builders now take routing ids only and every body is fixed
  // generic event text.
  for (const body of [
    'You have a new Shooting Star',
    'You have a new invitation',
    'You have a new reconnection request',
    'You have a new message',
  ]) {
    assert.match(fields, new RegExp(body.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')));
  }
  assert.doesNotMatch(fields, /senderName|inviterName|requesterName/);
  assert.doesNotMatch(fields, /circleName|groupName/);
  assert.doesNotMatch(fields, /otherDisplayName/);
  assert.doesNotMatch(fields, /sent you a Shooting Star/);
  assert.doesNotMatch(fields, /invited you to/);
  assert.doesNotMatch(fields, /New message from/);
  // The send path never loads a profile to build a payload.
  assert.doesNotMatch(plumbing, /loadSenderDisplayName/);
  assert.doesNotMatch(plumbing, /collection\('profiles'\)/);
});

test('token ownership is exclusive and re-verified at send time', () => {  // Registration writes the binding and rebinds away from any
  // previous account in the same transaction.
  assert.match(plumbing, /push_token_owners/);
  assert.match(plumbing, /pushTokenOwnerDocId\(token\)/);
  assert.match(plumbing, /previousOwner !== uid/);
  // The send helper partitions the recipient's tokens by their live
  // binding before anything is sent.
  assert.match(plumbing, /partitionTokensByOwnership/);
  // Unregister releases the binding only when it still names the
  // caller (the device may already belong to a newer account).
  assert.match(plumbing, /ownerSnap\.get\('uid'\)/);
});

test('permission is requested from the settings screen, never at service init', () => {
  // The service exposes an explicit request method...
  assert.match(pushService, /requestPermissionAndSync/);
  // ...and the settings screen is what invokes the enable flow.
  assert.match(settingsScreen, /onEnableNotifications/);
  assert.match(settingsScreen, /requestPermissionAndSync/);
});

test('a Shooting Star push requires the inbox visibility authorization', () => {
  // listMyShootingStars withholds senders the recipient may not
  // view; the push wrapper must apply the same recipient-to-sender
  // authorization before sending, so a push never announces a star
  // the inbox will not show (Codex P1, PR #123).
  assert.match(
    plumbing,
    /canViewOwnerProfile\(db, input\.toUid, input\.fromUid\)/,
  );
});

test('the denied permission state keeps the request action (Android 13+)', () => {
  // Android 13+ reports denied for the never-asked state too; the
  // settings screen must retain its Enable action in that state or
  // a fresh Android install can never be prompted (Codex P1,
  // PR #123). The denied branch and the not-determined branch both
  // render the Enable button.
  const enableButtons = settingsScreen.match(/Enable notifications/g);
  assert.ok(
    enableButtons && enableButtons.length >= 2,
    'both permission-card branches must offer the request action',
  );
});
