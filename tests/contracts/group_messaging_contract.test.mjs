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
