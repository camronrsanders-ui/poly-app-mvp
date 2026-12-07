const test = require('node:test');
const assert = require('node:assert/strict');
const {
  GROUP_MESSAGE_MAX_LENGTH,
  GROUP_MESSAGES_MAX_PAGE,
  GROUP_NAME_MAX_LENGTH,
  blockPairKey,
  blockPairSet,
  blockedUidsForViewer,
  filterBlockedMembers,
  filterBlockedMessages,
  filterMessagesFromJoinForward,
  groupMessagePreview,
  groupTextAllowed,
  hasAnyBlockedPair,
  membershipJoinedAtMs,
  normalizeGroupMessageText,
  normalizeGroupName,
  timestampToMs,
  toCircleConversationListItem,
  toGroupMemberView,
  toGroupMessageView,
} = require('../lib/group_messaging_fields.js');

const ALICE = 'alice';
const BOB = 'bob';
const CAROL = 'carol';

test('group text policy allows ordinary conversation', () => {
  assert.equal(groupTextAllowed('Hello everyone, welcome!'), true);
  assert.equal(groupTextAllowed('We are meeting the kids at the park.'), true);
  assert.equal(groupTextAllowed(''), true);
});

test('group text policy mirrors the rules threat pattern', () => {
  assert.equal(groupTextAllowed('I will kill you'), false);
  assert.equal(groupTextAllowed('i am going to hurt u'), false);
  assert.equal(groupTextAllowed('I WILL RAPE YOU'), false);
  assert.equal(groupTextAllowed('just kill yourself already'), false);
});

test('group text policy mirrors the rules minor-solicitation patterns', () => {
  assert.equal(groupTextAllowed('looking for a minor to chat'), false);
  assert.equal(groupTextAllowed('dm me if you are an underage kid'), false);
  assert.equal(groupTextAllowed('send sex with a child'), false);
  assert.equal(groupTextAllowed('nudes from a minor'), false);
  assert.equal(groupTextAllowed('that kid sent explicit stuff'), false);
});

test('normalizeGroupMessageText trims and enforces length and policy', () => {
  assert.equal(normalizeGroupMessageText('  hi there  '), 'hi there');
  assert.throws(() => normalizeGroupMessageText('   '), /between 1 and/);
  assert.throws(
    () => normalizeGroupMessageText('x'.repeat(GROUP_MESSAGE_MAX_LENGTH + 1)),
    /between 1 and/,
  );
  assert.equal(
    normalizeGroupMessageText('x'.repeat(GROUP_MESSAGE_MAX_LENGTH)).length,
    GROUP_MESSAGE_MAX_LENGTH,
  );
  assert.throws(
    () => normalizeGroupMessageText('I will kill you'),
    /prohibited/,
  );
});

test('normalizeGroupName trims, collapses whitespace, and enforces policy', () => {
  assert.equal(normalizeGroupName('  Weekend   Crew '), 'Weekend Crew');
  assert.throws(() => normalizeGroupName(''), /between 1 and/);
  assert.throws(
    () => normalizeGroupName('x'.repeat(GROUP_NAME_MAX_LENGTH + 1)),
    /between 1 and/,
  );
  assert.throws(() => normalizeGroupName('kill yourself club'), /prohibited/);
});

test('timestampToMs handles millis, Dates, and Firestore-shaped values', () => {
  assert.equal(timestampToMs(1234), 1234);
  assert.equal(timestampToMs(new Date(5000)), 5000);
  assert.equal(timestampToMs({toMillis: () => 777}), 777);
  assert.equal(timestampToMs({_seconds: 3}), 3000);
  assert.equal(timestampToMs(null), 0);
  assert.equal(timestampToMs('nope'), 0);
});

test('membershipJoinedAtMs prefers rejoinedAt over joinedAt', () => {
  assert.equal(
    membershipJoinedAtMs({joinedAt: 100, rejoinedAt: 900}),
    900,
  );
  assert.equal(membershipJoinedAtMs({joinedAt: 100}), 100);
  assert.equal(membershipJoinedAtMs({joinedAt: {toMillis: () => 42}}), 42);
  assert.equal(membershipJoinedAtMs(null), 0);
  assert.equal(membershipJoinedAtMs({}), 0);
});

test('blockedUidsForViewer collects both block directions', () => {
  const blocked = blockedUidsForViewer(ALICE, [
    {blockerUid: ALICE, blockedUid: BOB},
    {blockerUid: CAROL, blockedUid: ALICE},
    {blockerUid: BOB, blockedUid: CAROL},
    null,
    {},
  ]);
  assert.deepEqual([...blocked].sort(), [BOB, CAROL]);
});

test('filterBlockedMessages drops blocked senders and keeps the rest', () => {
  const messages = [
    {senderUid: ALICE, createdAtMs: 1, text: 'a'},
    {senderUid: BOB, createdAtMs: 2, text: 'b'},
    {senderUid: CAROL, createdAtMs: 3, text: 'c'},
  ];
  const visible = filterBlockedMessages(messages, new Set([BOB]));
  assert.deepEqual(
    visible.map((message) => message.text),
    ['a', 'c'],
  );
});

test('filterBlockedMembers drops blocked members but always keeps the viewer', () => {
  const members = [{uid: ALICE}, {uid: BOB}, {uid: CAROL}];
  const visible = filterBlockedMembers(
    members,
    ALICE,
    new Set([ALICE, BOB]),
  );
  assert.deepEqual(
    visible.map((member) => member.uid),
    [ALICE, CAROL],
  );
});

test('filterMessagesFromJoinForward keeps only messages at or after the join', () => {
  const messages = [
    {senderUid: BOB, createdAtMs: 99},
    {senderUid: BOB, createdAtMs: 100},
    {senderUid: BOB, createdAtMs: 101},
  ];
  assert.deepEqual(
    filterMessagesFromJoinForward(messages, 100).map((m) => m.createdAtMs),
    [100, 101],
  );
  // The rejoinedAt case: a member who left and rejoined sees nothing
  // from before the rejoin, including their own earlier messages.
  const rejoined = membershipJoinedAtMs({joinedAt: 10, rejoinedAt: 100});
  assert.equal(filterMessagesFromJoinForward(messages, rejoined).length, 2);
});

test('block pair keys are unordered and the set builder skips junk', () => {
  assert.equal(blockPairKey(BOB, ALICE), blockPairKey(ALICE, BOB));
  const pairs = blockPairSet([
    {blockerUid: ALICE, blockedUid: BOB},
    {blockerUid: ALICE, blockedUid: ALICE},
    {blockerUid: '', blockedUid: BOB},
    null,
  ]);
  assert.deepEqual([...pairs], [blockPairKey(ALICE, BOB)]);
});

test('hasAnyBlockedPair checks every pair in both directions', () => {
  const pairs = blockPairSet([{blockerUid: CAROL, blockedUid: BOB}]);
  assert.equal(hasAnyBlockedPair([ALICE, BOB, CAROL], pairs), true);
  assert.equal(hasAnyBlockedPair([ALICE, BOB], pairs), false);
  assert.equal(hasAnyBlockedPair([ALICE], pairs), false);
  assert.equal(hasAnyBlockedPair([], pairs), false);
  assert.equal(hasAnyBlockedPair([ALICE, ALICE, BOB], new Set()), false);
});

test('view shaping produces the client message and member shapes', () => {
  assert.deepEqual(
    toGroupMessageView('m1', {
      senderUid: BOB,
      text: 'hello',
      createdAt: {toMillis: () => 55},
    }),
    {messageId: 'm1', senderUid: BOB, text: 'hello', createdAtMs: 55},
  );
  assert.deepEqual(
    toGroupMemberView(BOB, {displayName: '  Bob  '}, 'member'),
    {uid: BOB, displayName: 'Bob', role: 'member'},
  );
  assert.deepEqual(toGroupMemberView(BOB, null, undefined), {
    uid: BOB,
    role: 'member',
  });
});

test('circle conversation list items default the preview honestly', () => {
  assert.deepEqual(
    toCircleConversationListItem({
      circleId: 'circle-1',
      circleName: 'House',
      memberCount: 3,
      lastMessageAtMs: 0,
      lastMessagePreview: '',
    }),
    {
      kind: 'circle',
      conversationId: 'circle-1',
      circleId: 'circle-1',
      title: 'House',
      memberCount: 3,
      lastMessageAtMs: 0,
      lastMessagePreview: 'No messages yet',
    },
  );
});

test('groupMessagePreview collapses whitespace and truncates', () => {
  assert.equal(groupMessagePreview('  hi\n\nthere  '), 'hi there');
  assert.equal(groupMessagePreview('x'.repeat(500)).length, 140);
});

test('page cap constant matches the design contract', () => {
  assert.equal(GROUP_MESSAGES_MAX_PAGE, 100);
});
