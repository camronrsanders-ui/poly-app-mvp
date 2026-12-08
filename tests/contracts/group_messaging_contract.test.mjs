import fs from 'node:fs';
import path from 'node:path';
import {test} from 'node:test';
import assert from 'node:assert/strict';

const root = path.resolve(import.meta.dirname, '../..');
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8');

const rules = read('firestore.rules');
const entry = read('functions/src/entry.ts');
const groupMessaging = read('functions/src/group_messaging.ts');
const groupFields = read('functions/src/group_messaging_fields.ts');
const service = read('lib/services/group_messaging_service.dart');
const circleScreen = read('lib/screens/messages/circle_conversation_screen.dart');
const threadWidgets = read('lib/screens/messages/group_thread_widgets.dart');
const messagesScreen = read('lib/screens/messages/messages_screen.dart');
const myCircleScreen = read('lib/screens/circle/my_circle_screen.dart');
const indexes = read('firestore.indexes.json');
const functionsIndex = read('functions/src/index.ts');
const circleCleanup = read('functions/src/circle_account_cleanup.ts');

test('group messaging collections are backend-only in the rules', () => {
  for (const collection of [
    'group_messages',
    'circle_conversations',
    'group_chats',
    'group_chat_invites',
  ]) {
    const pattern = new RegExp(
      `match /${collection}/\\{[^}]+\\} \\{ allow read, write: if false; \\}`,
    );
    assert.match(rules, pattern, `${collection} must deny all client access`);
  }
});

test('entry exports the three group messaging callables', () => {
  for (const name of [
    'listMyGroupConversations',
    'listCircleConversationMessages',
    'sendCircleConversationMessage',
  ]) {
    assert.match(entry, new RegExp(`\\b${name}\\b`));
    assert.match(
      groupMessaging,
      new RegExp(`export const ${name} = onCall\\(`),
    );
  }
  assert.match(entry, /from '\.\/group_messaging'/);
});

test('group callables enforce App Check, compliance, and membership', () => {
  assert.match(groupMessaging, /enforceAppCheck: true/);
  assert.match(groupMessaging, /assertActiveCompliantMember/);
  // Membership is the source of truth for every Circle conversation
  // callable: the send path and the message-list path both load the
  // membership-governed context, and listMyGroupConversations reads
  // the caller's own memberships.
  assert.match(groupMessaging, /loadCircleConversationContext\(uid, circleId\)/);
  assert.match(groupMessaging, /collection\('circle_memberships'\)/);
  assert.match(
    groupMessaging,
    /membershipSnap\.get\('status'\) !== 'active'/,
  );
  assert.match(groupMessaging, /circleSnap\.get\('status'\) !== 'active'/);
});

test('group screens and service contain no check-in references', () => {
  for (const [label, source] of [
    ['circle_conversation_screen.dart', circleScreen],
    ['group_thread_widgets.dart', threadWidgets],
    ['group_messaging_service.dart', service],
  ]) {
    assert.doesNotMatch(source, /check_?in/i, `${label} must not reference check-ins`);
  }
});

test('group screens and service never claim delivery state', () => {
  for (const [label, source] of [
    ['circle_conversation_screen.dart', circleScreen],
    ['group_thread_widgets.dart', threadWidgets],
    ['group_messaging_service.dart', service],
  ]) {
    assert.doesNotMatch(source, /Delivered/, `${label} must not say Delivered`);
  }
  assert.doesNotMatch(groupMessaging, /readBy/);
  assert.doesNotMatch(groupFields, /readBy/);
});

test('the group messaging service uses callables only, never Firestore', () => {
  assert.doesNotMatch(service, /cloud_firestore/);
  assert.doesNotMatch(service, /FirebaseFirestore/);
  for (const name of [
    'listMyGroupConversations',
    'listCircleConversationMessages',
    'sendCircleConversationMessage',
  ]) {
    assert.match(service, new RegExp(`httpsCallable\\('${name}'\\)`));
  }
});

test('server-side text policy mirrors the rules patterns', () => {
  assert.match(groupFields, /\(i will\|i am going to\) \+\(kill\|rape\|hurt\) \+\(you\|u\)/);
  assert.match(groupFields, /kill \+yourself/);
  assert.match(groupFields, /minor\|underage\|child\|kid/);
  assert.match(groupMessaging, /normalizeGroupMessageText/);
  assert.match(service, /UgcTextPolicy\.ensureAllowed/);
  assert.match(circleScreen, /UgcTextPolicy\.ensureAllowed/);
});

test('the members sheet reuses the chat report flow and SafetyService block', () => {
  assert.match(circleScreen, /showChatReportFlow/);
  assert.match(circleScreen, /blockUser/);
  assert.match(circleScreen, /Circle members/);
});

test('messages list merges Circle rows with a plain-word Circle label', () => {
  assert.match(messagesScreen, /loadGroupConversations/);
  assert.match(messagesScreen, /kindLabel: 'Circle'/);
  assert.match(messagesScreen, /CircleConversationScreen\(/);
});

test('my circle exposes a labeled Circle conversation action', () => {
  assert.match(myCircleScreen, /Text\('Circle conversation'\)/);
  assert.match(myCircleScreen, /CircleConversationScreen\(/);
  assert.match(myCircleScreen, /openCircleConversationAction/);
});

test('the message-list path applies join-forward then blocked-author filtering', () => {
  // Mutation pin: removing either filter call from
  // listCircleConversationMessages must fail this contract.
  assert.match(
    groupMessaging,
    /filterBlockedMessages\(\s*filterMessagesFromJoinForward\(views, context\.joinedAtMs\),\s*context\.blockedUids,\s*\)/,
  );
});

test('the block set is loaded independently of Circle membership', () => {
  // The viewer's complete bilateral block set comes from the two
  // blocks queries (viewer as blocker, viewer as blocked), never
  // from per-member block doc lookups: a departed author's messages
  // must stay filtered after they leave the Circle.
  assert.match(
    groupMessaging,
    /collection\('blocks'\)\.where\('blockerUid', '==', uid\)/,
  );
  assert.match(
    groupMessaging,
    /collection\('blocks'\)\.where\('blockedUid', '==', uid\)/,
  );
  assert.match(groupMessaging, /loadViewerBlockedUids\(db, uid\)/);
  assert.doesNotMatch(groupMessaging, /collection\('blocks'\)\.doc\(`/);
});

test('conversation list previews are derived per viewer, never read from shared metadata', () => {
  const section =
    groupMessaging.match(
      /export const listMyGroupConversations[\s\S]*?export const listCircleConversationMessages/,
    )?.[0] ?? '';
  assert.ok(section.length > 0, 'listMyGroupConversations section must be found');
  // Mutation pin: the list path must derive each preview through the
  // visibility-filtered helper (join-forward + blocked set).
  assert.match(section, /selectVisibleConversationPreview\(/);
  // The derivation must receive the viewer's OWN join cutoff and block
  // set as its arguments — passing an empty or shared set would silently
  // reintroduce the blocked-author preview leak with every other check
  // green (mutation-verified 2026-12-07).
  assert.match(
    section,
    /selectVisibleConversationPreview\([\s\S]*?joinedAtMs,\s*blockedUids,?\s*\)/,
  );
  assert.match(section, /loadViewerBlockedUids\(db, uid\)/);
  assert.match(section, /membershipJoinedAtMs\(doc\.data\(\)\)/);
  // The shared metadata doc is not read by the list path at all.
  assert.doesNotMatch(section, /circle_conversations/);
  assert.doesNotMatch(section, /metadata/);
});

test('the send path stores no message text in shared conversation metadata', () => {
  const section =
    groupMessaging.match(
      /export const sendCircleConversationMessage[\s\S]*$/,
    )?.[0] ?? '';
  assert.ok(section.length > 0, 'sendCircleConversationMessage section must be found');
  assert.doesNotMatch(section, /lastMessagePreview: groupMessagePreview/);
  // Legacy preview-bearing fields are scrubbed on write instead.
  assert.match(section, /lastMessagePreview: FieldValue\.delete\(\)/);
  assert.match(section, /lastMessageSenderUid: uid/);
});

test('account deletion sweeps group_messages by senderUid in both flows', () => {
  const deletion =
    functionsIndex.match(
      /export const deleteMyAccount[\s\S]*?export \{blockUser/,
    )?.[0] ?? '';
  assert.ok(deletion.length > 0, 'deleteMyAccount section must be found');
  assert.match(
    deletion,
    /collection\('group_messages'\)\.where\('senderUid', '==', uid\)/,
  );
  assert.match(deletion, /deleteDocs\(sentGroupMessages\.docs\)/);
  assert.match(
    circleCleanup,
    /collection\('group_messages'\)\.where\('senderUid', '==', uid\)/,
  );
});

test('group_messages has the composite indexes its queries need', () => {
  const parsed = JSON.parse(indexes);
  const shapes = parsed.indexes
    .filter((index) => index.collectionGroup === 'group_messages')
    .map((index) =>
      index.fields.map((field) => `${field.fieldPath}:${field.order}`).join(','),
    );
  assert.ok(shapes.includes('conversationId:ASCENDING,createdAt:ASCENDING'));
  assert.ok(shapes.includes('conversationId:ASCENDING,createdAt:DESCENDING'));
});
