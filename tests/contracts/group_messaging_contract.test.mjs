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
    assert.match(service, new RegExp(`callFunction\\('${name}'[,\\)]`));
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

// --- C4-11 free-form group chats -------------------------------------------

const groupChatScreen = read('lib/screens/messages/group_chat_screen.dart');
const createGroupScreen = read('lib/screens/messages/create_group_screen.dart');

const GROUP_CALLABLES = [
  'createGroupChat',
  'respondToGroupChatInvite',
  'inviteToGroupChat',
  'listGroupChatMessages',
  'sendGroupChatMessage',
  'listGroupChatInvites',
  'leaveGroupChat',
];

function callableSection(name, nextNames) {
  const pattern = new RegExp(
    `export const ${name} = onCall\\([\\s\\S]*?(?=export const (?:${nextNames.join('|')}) = onCall|$)`,
  );
  return groupMessaging.match(pattern)?.[0] ?? '';
}

test('entry exports the seven C4-11 group chat callables', () => {
  for (const name of GROUP_CALLABLES) {
    assert.match(entry, new RegExp(`\\b${name}\\b`), `${name} in entry`);
    assert.match(
      groupMessaging,
      new RegExp(`export const ${name} = onCall\\(`),
      `${name} is an onCall export`,
    );
    assert.match(
      service,
      new RegExp(`callFunction\\('${name}'[,\\)]`),
      `${name} has a Dart callable literal`,
    );
  }
});

test('createGroupChat creates invites rather than adding members', () => {
  const section = callableSection('createGroupChat', [
    'respondToGroupChatInvite',
  ]);
  assert.ok(section.length > 0, 'createGroupChat section must be found');
  // The group doc is built by the pure helper whose memberUids is
  // the creator ONLY; invitees get pending invite docs instead.
  assert.match(section, /buildGroupChatDoc\(name, uid, Date\.now\(\)\)/);
  assert.match(groupFields, /memberUids: \[creatorUid\]/);
  assert.match(section, /buildGroupChatInviteDoc\(groupId, uid, inviteeUid\)/);
  assert.match(groupFields, /status: 'pending'/);
  assert.match(section, /collection\('group_chat_invites'\)\.doc\(inviteId\)/);
  // No silent adds: the create path never array-unions invitees in.
  assert.doesNotMatch(section, /arrayUnion/);
});

test('createGroupChat wires the connection check and all-pairs block check with arguments', () => {
  const section = callableSection('createGroupChat', [
    'respondToGroupChatInvite',
  ]);
  assert.match(section, /isConfirmedConnection\(db, uid, inviteeUid\)/);
  assert.match(
    section,
    /loadBlockPairSetForUids\(db, \[\s*uid,\s*\.\.\.inviteeUids,\s*\]\)/,
  );
  assert.match(
    section,
    /hasAnyBlockedPair\(\[uid, \.\.\.inviteeUids\], blockedPairs\)/,
  );
  assert.match(section, /assertActiveCompliantMember\(db, inviteeUid\)/);
  assert.match(section, /normalizeGroupName\(data\['name'\]\)/);
  assert.match(section, /normalizeInviteeUids\(data\['inviteeUids'\], uid\)/);
});

test('inviteToGroupChat wires caller-connection and all-members block checks with arguments', () => {
  const section = callableSection('inviteToGroupChat', [
    'listGroupChatMessages',
  ]);
  assert.ok(section.length > 0, 'inviteToGroupChat section must be found');
  assert.match(section, /loadGroupChatContext\(uid, groupId\)/);
  assert.match(section, /isConfirmedConnection\(db, uid, inviteeUid\)/);
  assert.match(
    section,
    /hasAnyBlockedPair\(\[inviteeUid, \.\.\.context\.memberUids\], blockedPairs\)/,
  );
  assert.match(section, /context\.memberUids\.includes\(inviteeUid\)/);
  assert.match(section, /existing\.get\('status'\) === 'pending'/);
});

test('respondToGroupChatInvite accept re-checks blocks against all current members', () => {
  const section = callableSection('respondToGroupChatInvite', [
    'inviteToGroupChat',
  ]);
  assert.ok(section.length > 0, 'respond section must be found');
  assert.match(section, /inviteSnap\.get\('inviteeUid'\) !== uid/);
  assert.match(section, /inviteSnap\.get\('status'\) !== 'pending'/);
  assert.match(section, /groupSnap\.get\('active'\) !== true/);
  assert.match(
    section,
    /hasAnyBlockedPair\(\[uid, \.\.\.memberUids\], blockedPairs\)/,
  );
  assert.match(section, /memberUids: FieldValue\.arrayUnion\(uid\)/);
  assert.match(section, /status: 'declined'/);
  assert.match(section, /status: 'accepted'/);
});

test('every group chat callable re-checks membership server-side', () => {
  for (const name of [
    'inviteToGroupChat',
    'listGroupChatMessages',
    'sendGroupChatMessage',
    'listGroupChatInvites',
  ]) {
    const section = callableSection(name, [
      ...GROUP_CALLABLES,
      'listMyGroupConversations',
      'listCircleConversationMessages',
      'sendCircleConversationMessage',
    ]);
    assert.ok(section.length > 0, `${name} section must be found`);
    assert.match(
      section,
      /loadGroupChatContext\(uid, groupId\)/,
      `${name} must load the membership-governed group context`,
    );
  }
  const leave = callableSection('leaveGroupChat', GROUP_CALLABLES);
  assert.match(leave, /memberUids\.includes\(uid\)/);
  assert.match(leave, /applyLeaveGroup\(memberUids, joinedNumbers, uid\)/);
  assert.match(leave, /active: after\.active/);
  // The shared context itself refuses non-members and closed groups.
  assert.match(
    groupMessaging,
    /Only current group members can use this group chat\./,
  );
  assert.match(groupMessaging, /groupSnap\.get\('active'\) !== true/);
});

test('listGroupChatMessages composes join-forward then blocked-author filtering', () => {
  const section = callableSection('listGroupChatMessages', [
    'sendGroupChatMessage',
  ]);
  assert.match(
    section,
    /filterBlockedMessages\(\s*filterMessagesFromJoinForward\(views, context\.joinedAtMs\),\s*context\.blockedUids,\s*\)/,
  );
  assert.match(section, /conversationKind: 'group'|collection\('group_messages'\)/);
});

test('sendGroupChatMessage stores no preview text on the shared group doc', () => {
  const section = callableSection('sendGroupChatMessage', [
    'listGroupChatInvites',
  ]);
  assert.match(section, /conversationKind: 'group'/);
  assert.match(section, /normalizeGroupMessageText\(data\['text'\]\)/);
  assert.doesNotMatch(section, /lastMessagePreview/);
  assert.doesNotMatch(section, /lastMessageText/);
});

test('listMyGroupConversations merges group rows and pending invites per viewer', () => {
  const section =
    groupMessaging.match(
      /export const listMyGroupConversations[\s\S]*?export const listCircleConversationMessages/,
    )?.[0] ?? '';
  assert.match(section, /collection\('group_chats'\)/);
  assert.match(section, /'memberUids', 'array-contains', uid/);
  assert.match(section, /toGroupConversationListItem\(\{/);
  assert.match(section, /groupMemberJoinedAtMs\(doc\.data\(\), uid\)/);
  assert.match(section, /collection\('group_chat_invites'\)/);
  assert.match(section, /doc\.get\('status'\) === 'pending'/);
  assert.match(section, /toPendingGroupInviteView\(\{/);
  assert.doesNotMatch(section, /groupInvites: \[\]/);
});

test('the GROUP preview derivation receives joinedAtMs and the viewer block set (group-slice pin)', () => {
  const section =
    groupMessaging.match(
      /export const listMyGroupConversations[\s\S]*?export const listCircleConversationMessages/,
    )?.[0] ?? '';
  assert.ok(section.length > 0, 'listMyGroupConversations section must be found');
  // Slice from the GROUP branch only: the earlier Circle preview
  // call in the same section must not be able to satisfy this pin
  // (the whole-section pin above was mutation-verified to survive
  // an empty-set mutation at the group call site, 2026-12-07).
  const groupStart = section.indexOf("collection('group_chats')");
  assert.ok(groupStart > 0, 'group branch must be found in the section');
  const groupSlice = section.slice(groupStart);
  // Anchor: this slice is the group branch (per-member join map).
  assert.match(groupSlice, /groupMemberJoinedAtMs\(doc\.data\(\), uid\)/);
  assert.match(
    groupSlice,
    /selectVisibleConversationPreview\([\s\S]*?joinedAtMs,\s*blockedUids,?\s*\)/,
  );
});

test('pending group invites are block-filtered for the viewer before shaping', () => {
  const section =
    groupMessaging.match(
      /export const listMyGroupConversations[\s\S]*?export const listCircleConversationMessages/,
    )?.[0] ?? '';
  assert.match(
    section,
    /filterGroupInvitesForViewer\([\s\S]*?blockedUids,?\s*\)/,
  );
  assert.match(groupFields, /export function filterGroupInvitesForViewer/);
});

test('respondToGroupChatInvite accept is transactional over invite and group docs', () => {
  const section = callableSection('respondToGroupChatInvite', [
    'inviteToGroupChat',
  ]);
  assert.ok(section.length > 0, 'respond section must be found');
  // Mutation pin: reverting the accept path to a non-transactional
  // batch over a stale roster read must fail this contract.
  assert.match(section, /runTransaction\(/);
  assert.match(section, /tx\.get\(inviteRef\)/);
  assert.match(section, /tx\.get\(groupRef\)/);
  // The roster-dependent group write happens inside the transaction,
  // after the transactional re-reads.
  assert.match(
    section,
    /runTransaction\([\s\S]*tx\.get\(groupRef\)[\s\S]*memberUids: FieldValue\.arrayUnion\(uid\)/,
  );
  assert.match(
    section,
    /runTransaction\([\s\S]*hasAnyBlockedPair\(\[uid, \.\.\.memberUids\], blockedPairs\)/,
  );
});

test('leaveGroupChat recomputes the roster inside a transaction', () => {
  const section = callableSection('leaveGroupChat', GROUP_CALLABLES);
  assert.ok(section.length > 0, 'leave section must be found');
  // Mutation pin: reverting leave to a get-then-overwrite outside a
  // transaction must fail this contract.
  assert.match(section, /runTransaction\(/);
  assert.match(section, /tx\.get\(groupRef\)/);
  assert.match(
    section,
    /runTransaction\([\s\S]*applyLeaveGroup\(memberUids, joinedNumbers, uid\)/,
  );
  assert.match(section, /runTransaction\([\s\S]*tx\.update\(groupRef,/);
});

test('group chat screens contain no check-in references and never claim delivery', () => {
  for (const [label, source] of [
    ['group_chat_screen.dart', groupChatScreen],
    ['create_group_screen.dart', createGroupScreen],
  ]) {
    assert.doesNotMatch(source, /check_?in/i, `${label} must not reference check-ins`);
    assert.doesNotMatch(source, /Delivered/, `${label} must not say Delivered`);
  }
});

test('messages list renders Group rows, a New group action, and pending invites', () => {
  assert.match(messagesScreen, /kindLabel: 'Group'/);
  assert.match(messagesScreen, /GroupChatScreen\(/);
  assert.match(messagesScreen, /Text\('New group'\)/);
  assert.match(messagesScreen, /CreateGroupScreen\(/);
  assert.match(messagesScreen, /respondToGroupChatInvite/);
  assert.match(messagesScreen, /Text\('Accept'\)/);
  assert.match(messagesScreen, /Text\('Decline'\)/);
});

test('create group screen multi-selects confirmed connections only', () => {
  assert.match(createGroupScreen, /loadConnections/);
  assert.match(createGroupScreen, /messageableConnections/);
  assert.match(createGroupScreen, /UgcTextPolicy/);
  assert.match(createGroupScreen, /createGroupChat/);
});
