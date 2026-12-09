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
  groupMessagePageCursor,
  groupMessageRawKey,
  groupMessageRawKeyFromMs,
  visibleKnownSenderUids,
  groupMessagePreview,
  groupTextAllowed,
  hasAnyBlockedPair,
  membershipJoinedAtMs,
  normalizeGroupMessageText,
  normalizeGroupName,
  selectVisibleConversationPreview,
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

test('preview derivation ignores pre-join messages and picks the latest visible one', () => {
  const messages = [
    {messageId: 'm1', senderUid: BOB, text: 'before you joined', createdAtMs: 50},
    {messageId: 'm2', senderUid: CAROL, text: 'first visible', createdAtMs: 150},
    {messageId: 'm3', senderUid: BOB, text: 'latest overall', createdAtMs: 300},
  ];
  // Viewer joined at 100: m1 is outside the window; the preview is
  // the latest message inside it, not the shared latest.
  assert.deepEqual(selectVisibleConversationPreview(messages, 100, new Set()), {
    lastMessageAtMs: 300,
    lastMessagePreview: 'latest overall',
  });
  // A viewer who joined at 250 sees only m3.
  assert.deepEqual(selectVisibleConversationPreview(messages, 250, new Set()), {
    lastMessageAtMs: 300,
    lastMessagePreview: 'latest overall',
  });
  // A viewer who joined at 100 but in a thread whose only in-window
  // message predates the newest overall still gets the in-window one:
  const inWindowOnly = [
    {messageId: 'm1', senderUid: BOB, text: 'before you joined', createdAtMs: 50},
    {messageId: 'm2', senderUid: CAROL, text: 'first visible', createdAtMs: 150},
  ];
  assert.deepEqual(
    selectVisibleConversationPreview(inWindowOnly, 100, new Set()),
    {lastMessageAtMs: 150, lastMessagePreview: 'first visible'},
  );
});

test('preview derivation skips a blocked author\'s latest message', () => {
  const messages = [
    {messageId: 'm1', senderUid: CAROL, text: 'visible one', createdAtMs: 150},
    {messageId: 'm2', senderUid: BOB, text: 'blocked latest', createdAtMs: 300},
  ];
  assert.deepEqual(
    selectVisibleConversationPreview(messages, 100, new Set([BOB])),
    {lastMessageAtMs: 150, lastMessagePreview: 'visible one'},
  );
});

test('preview derivation is empty when no message is visible to the viewer', () => {
  const messages = [
    {messageId: 'm1', senderUid: BOB, text: 'pre-join', createdAtMs: 50},
    {messageId: 'm2', senderUid: BOB, text: 'blocked', createdAtMs: 300},
  ];
  assert.deepEqual(
    selectVisibleConversationPreview(messages, 100, new Set([BOB])),
    {lastMessageAtMs: 0, lastMessagePreview: ''},
  );
  assert.deepEqual(selectVisibleConversationPreview([], 0, new Set()), {
    lastMessageAtMs: 0,
    lastMessagePreview: '',
  });
});

test('a departed author in the block set is filtered from messages and previews', () => {
  // Dave has left the Circle, so he is not in the current member set;
  // the viewer's complete block set still contains him, and his past
  // messages must stay hidden.
  const currentMemberUids = [ALICE, CAROL];
  const blocked = blockedUidsForViewer(ALICE, [
    {blockerUid: ALICE, blockedUid: 'dave'},
    {blockerUid: 'erin', blockedUid: ALICE},
  ]);
  assert.ok(blocked.has('dave'));
  assert.ok(!currentMemberUids.includes('dave'));
  const messages = [
    {messageId: 'm1', senderUid: CAROL, text: 'still here', createdAtMs: 120},
    {messageId: 'm2', senderUid: 'dave', text: 'departed words', createdAtMs: 400},
    {messageId: 'm3', senderUid: 'erin', text: 'blocked the viewer', createdAtMs: 500},
  ];
  assert.deepEqual(
    filterBlockedMessages(messages, blocked).map((m) => m.text),
    ['still here'],
  );
  assert.deepEqual(selectVisibleConversationPreview(messages, 100, blocked), {
    lastMessageAtMs: 120,
    lastMessagePreview: 'still here',
  });
});

test('blockedUidsForViewer shapes the full bilateral set from both query directions', () => {
  // The callable loads every blocks doc where the viewer is blocker
  // (outgoing query) plus every doc where the viewer is blocked
  // (incoming query); the shaped set must cover both directions and
  // ignore pairs that do not involve the viewer.
  const outgoing = [{blockerUid: ALICE, blockedUid: BOB}];
  const incoming = [{blockerUid: CAROL, blockedUid: ALICE}];
  const unrelated = [{blockerUid: BOB, blockedUid: CAROL}];
  const blocked = blockedUidsForViewer(ALICE, [
    ...outgoing,
    ...incoming,
    ...unrelated,
  ]);
  assert.deepEqual([...blocked].sort(), [BOB, CAROL]);
});

test('page cap constant matches the design contract', () => {
  assert.equal(GROUP_MESSAGES_MAX_PAGE, 100);
});

// --- C4-11 free-form group chats -------------------------------------------

const {
  GROUP_CHAT_MAX_INVITEES,
  applyLeaveGroup,
  buildGroupChatDoc,
  buildGroupChatInviteDoc,
  filterGroupInvitesForViewer,
  groupInviteId,
  groupMemberJoinedAtMs,
  normalizeInviteeUids,
  toGroupChatInviteView,
  toGroupConversationListItem,
  toPendingGroupInviteView,
} = require('../lib/group_messaging_fields.js');

const DAVE = 'dave';

test('create shaping: the group starts with the creator as its only member', () => {
  const doc = buildGroupChatDoc('Weekend Crew', ALICE, 1234);
  assert.deepEqual(doc, {
    name: 'Weekend Crew',
    creatorUid: ALICE,
    memberUids: [ALICE],
    memberJoinedAtMs: {[ALICE]: 1234},
    active: true,
  });
  // Invitees are NOT members at creation: membership comes only
  // from accepting an invite.
  assert.ok(!doc.memberUids.includes(BOB));
  assert.ok(!doc.memberUids.includes(CAROL));
});

test('create shaping: every invite doc starts pending', () => {
  assert.deepEqual(buildGroupChatInviteDoc('g1', ALICE, BOB), {
    groupId: 'g1',
    inviterUid: ALICE,
    inviteeUid: BOB,
    status: 'pending',
  });
  assert.equal(groupInviteId('g1', BOB), 'g1_bob');
});

test('normalizeInviteeUids dedupes, bounds the list, and rejects the creator', () => {
  assert.deepEqual(
    normalizeInviteeUids([BOB, BOB, ' carol ', ''], ALICE),
    [BOB, CAROL],
  );
  assert.throws(() => normalizeInviteeUids([], ALICE), /between 1 and/);
  assert.throws(() => normalizeInviteeUids('bob', ALICE), /list/);
  assert.throws(
    () =>
      normalizeInviteeUids(
        Array.from({length: GROUP_CHAT_MAX_INVITEES + 1}, (_, i) => `u${i}`),
        ALICE,
      ),
    /between 1 and/,
  );
  assert.throws(() => normalizeInviteeUids([ALICE, BOB], ALICE), /own invitee/);
});

test('all-pairs block check catches creator-invitee and invitee-invitee pairs', () => {
  // Creator blocked an invitee (either direction counts).
  const creatorPair = blockPairSet([{blockerUid: BOB, blockedUid: ALICE}]);
  assert.equal(hasAnyBlockedPair([ALICE, BOB, CAROL], creatorPair), true);
  // Two invitees blocked each other; the creator is clean with both.
  const inviteePair = blockPairSet([{blockerUid: CAROL, blockedUid: DAVE}]);
  assert.equal(hasAnyBlockedPair([ALICE, CAROL, DAVE], inviteePair), true);
  assert.equal(hasAnyBlockedPair([ALICE, CAROL], inviteePair), false);
  // Accept-time shape: the invitee against every current member.
  const acceptPair = blockPairSet([{blockerUid: DAVE, blockedUid: CAROL}]);
  assert.equal(hasAnyBlockedPair([DAVE, ALICE, CAROL], acceptPair), true);
  assert.equal(hasAnyBlockedPair([DAVE, ALICE], acceptPair), false);
});

test('groupMemberJoinedAtMs reads the per-member join map and fails closed', () => {
  const group = {memberJoinedAtMs: {[ALICE]: 100, [BOB]: {toMillis: () => 250}}};
  assert.equal(groupMemberJoinedAtMs(group, ALICE), 100);
  assert.equal(groupMemberJoinedAtMs(group, BOB), 250);
  assert.equal(groupMemberJoinedAtMs(group, CAROL), 0);
  assert.equal(groupMemberJoinedAtMs(null, ALICE), 0);
  assert.equal(groupMemberJoinedAtMs({}, ALICE), 0);
});

test('applyLeaveGroup removes the member and closes an emptied group', () => {
  const before = {
    memberUids: [ALICE, BOB, CAROL],
    memberJoinedAtMs: {[ALICE]: 1, [BOB]: 2, [CAROL]: 3},
  };
  const afterBob = applyLeaveGroup(before.memberUids, before.memberJoinedAtMs, BOB);
  assert.deepEqual(afterBob, {
    memberUids: [ALICE, CAROL],
    memberJoinedAtMs: {[ALICE]: 1, [CAROL]: 3},
    active: true,
  });
  const solo = applyLeaveGroup([ALICE], {[ALICE]: 1}, ALICE);
  assert.deepEqual(solo, {memberUids: [], memberJoinedAtMs: {}, active: false});
});

test('group conversation list items keep an empty preview empty', () => {
  assert.deepEqual(
    toGroupConversationListItem({
      groupId: 'g1',
      groupName: 'Weekend Crew',
      memberCount: 2,
      lastMessageAtMs: 0,
      lastMessagePreview: '',
    }),
    {
      kind: 'group',
      conversationId: 'g1',
      groupId: 'g1',
      title: 'Weekend Crew',
      memberCount: 2,
      lastMessageAtMs: 0,
      lastMessagePreview: '',
    },
  );
  // The group preview derivation reuses the Circle path: a member
  // who joined late with a blocked latest author sees nothing.
  const messages = [
    {messageId: 'm1', senderUid: BOB, text: 'pre-join', createdAtMs: 50},
    {messageId: 'm2', senderUid: CAROL, text: 'blocked latest', createdAtMs: 300},
  ];
  assert.deepEqual(
    selectVisibleConversationPreview(messages, 100, new Set([CAROL])),
    {lastMessageAtMs: 0, lastMessagePreview: ''},
  );
});

test('invite view shaping covers member-visible and invitee-facing shapes', () => {
  assert.deepEqual(
    toGroupChatInviteView('g1_bob', {
      groupId: 'g1',
      inviterUid: ALICE,
      inviteeUid: BOB,
      status: 'declined',
      createdAt: {toMillis: () => 42},
    }),
    {
      inviteId: 'g1_bob',
      groupId: 'g1',
      inviterUid: ALICE,
      inviteeUid: BOB,
      status: 'declined',
      createdAtMs: 42,
    },
  );
  assert.deepEqual(
    toPendingGroupInviteView({
      inviteId: 'g1_bob',
      groupId: 'g1',
      groupName: ' Weekend Crew ',
      inviterDisplayName: ' Alice ',
      createdAtMs: 99,
    }),
    {
      inviteId: 'g1_bob',
      groupId: 'g1',
      groupName: 'Weekend Crew',
      inviterDisplayName: 'Alice',
      createdAtMs: 99,
    },
  );
});

test('filterGroupInvitesForViewer omits invites from inviters blocked with the viewer', () => {
  const invites = [
    {inviteId: 'g1_bob', inviterUid: BOB},
    {inviteId: 'g2_carol', inviterUid: CAROL},
    {inviteId: 'g3_dave', inviterUid: DAVE},
  ];
  // Viewer blocked the inviter: the bilateral set built from the
  // outgoing blocks doc contains the inviter, so the invite is
  // omitted — group name and inviter name never surface.
  const viewerBlockedInviter = blockedUidsForViewer(ALICE, [
    {blockerUid: ALICE, blockedUid: BOB},
  ]);
  assert.deepEqual(
    filterGroupInvitesForViewer(invites, viewerBlockedInviter).map(
      (invite) => invite.inviteId,
    ),
    ['g2_carol', 'g3_dave'],
  );
  // Inviter blocked the viewer: the incoming blocks doc lands the
  // inviter in the same bilateral set, so the invite is omitted too.
  const inviterBlockedViewer = blockedUidsForViewer(ALICE, [
    {blockerUid: CAROL, blockedUid: ALICE},
  ]);
  assert.deepEqual(
    filterGroupInvitesForViewer(invites, inviterBlockedViewer).map(
      (invite) => invite.inviteId,
    ),
    ['g1_bob', 'g3_dave'],
  );
  // Unrelated invites are kept, in order, when the set is empty or
  // names someone who is not an inviter here.
  assert.deepEqual(filterGroupInvitesForViewer(invites, new Set()), invites);
  assert.deepEqual(
    filterGroupInvitesForViewer(invites, new Set(['someone-else'])),
    invites,
  );
});

test('raw key extraction preserves full timestamp precision', () => {
  // A stored Firestore Timestamp keeps seconds + nanoseconds: the
  // key must carry both, or a resume cursor rebuilt from the
  // truncated millisecond sorts differently from the stored
  // document and silently skips rows sharing the millisecond.
  assert.deepEqual(
    groupMessageRawKey('m1', {
      createdAt: {seconds: 1700000000, nanoseconds: 123600000},
    }),
    {sec: 1700000000, nanos: 123600000, messageId: 'm1'},
  );
  // Four rows inside one millisecond (the observer's reproduced
  // skip scenario: .123900 / .123600 / .123100 / .122900), differing
  // only in nanoseconds, keep four distinct keys in stored order.
  const keys = [123900000, 123600000, 123100000, 122900000].map(
    (nanos, i) =>
      groupMessageRawKey('m' + i, {
        createdAt: {seconds: 1700000000, nanoseconds: nanos},
      }),
  );
  assert.deepEqual(
    keys.map((k) => k.nanos),
    [123900000, 123600000, 123100000, 122900000],
  );
  // A legacy document with only a numeric createdAtMs is exact to
  // the millisecond by construction.
  assert.deepEqual(groupMessageRawKey('m2', {createdAtMs: 1700000000123}), {
    sec: 1700000000,
    nanos: 123000000,
    messageId: 'm2',
  });
  assert.deepEqual(groupMessageRawKeyFromMs('m3', 1700000000123), {
    sec: 1700000000,
    nanos: 123000000,
    messageId: 'm3',
  });
  // No usable timestamp: no key.
  assert.equal(groupMessageRawKey('m4', {}), null);
  assert.equal(groupMessageRawKeyFromMs('m5', undefined), null);
});

test('visible known senders: the server revalidates retained history', () => {
  const blocked = new Set(['mallory']);
  // A sender in the viewer's blocked set (either direction — the
  // set is direction-agnostic by construction) drops out; everyone
  // else the client already holds stays visible.
  assert.deepEqual(
    visibleKnownSenderUids(['alice', 'mallory', 'bailey'], blocked),
    ['alice', 'bailey'],
  );
  // Duplicates, empties, and non-strings are dropped.
  assert.deepEqual(
    visibleKnownSenderUids(['alice', 'alice', '', 42, null], blocked),
    ['alice'],
  );
  // Nothing blocked: the full retained set remains visible.
  assert.deepEqual(visibleKnownSenderUids(['a', 'b'], new Set()), ['a', 'b']);
  // The check is capped at 200 unique senders.
  const many = Array.from({length: 250}, (_, i) => 'u' + i);
  assert.equal(visibleKnownSenderUids(many, new Set()).length, 200);
});

test('page cursor v2 comes from the last RAW document of the page', () => {
  // Empty page: no cursor.
  assert.deepEqual(groupMessagePageCursor(null, null), {
    nextBeforeMs: null,
    nextBeforeSec: null,
    nextBeforeNanos: null,
    nextBeforeId: null,
  });
  // Ordinary page: the tail document's full-precision key, with
  // the display millisecond kept alongside for the legacy path.
  assert.deepEqual(
    groupMessagePageCursor(
      {sec: 1700000000, nanos: 123100000, messageId: 'm1'},
      1700000000123,
    ),
    {
      nextBeforeMs: 1700000000123,
      nextBeforeSec: 1700000000,
      nextBeforeNanos: 123100000,
      nextBeforeId: 'm1',
    },
  );
  // A tail that every visibility filter would drop (here: older
  // than a 1500 join time, so join-forward filtering removes it)
  // still anchors the cursor — the cursor is computed from the raw
  // page precisely so filtered tails advance it.
  const rawPage = [
    {messageId: 'm9', senderUid: 'alice', text: 'x', createdAtMs: 9000},
    {messageId: 'm8', senderUid: 'alice', text: 'x', createdAtMs: 1200},
  ];
  const visible = filterMessagesFromJoinForward(rawPage, 1500);
  assert.deepEqual(visible.map((m) => m.messageId), ['m9']);
  assert.deepEqual(
    groupMessagePageCursor(
      groupMessageRawKey('m8', {
        createdAt: {seconds: 1, nanoseconds: 200000000},
      }),
      1200,
    ),
    {
      nextBeforeMs: 1200,
      nextBeforeSec: 1,
      nextBeforeNanos: 200000000,
      nextBeforeId: 'm8',
    },
  );
  // Identical full timestamps: the id half of the cursor is what
  // lets the next page resume inside the shared timestamp.
  assert.deepEqual(
    groupMessagePageCursor(
      {sec: 5, nanos: 0, messageId: 'ma'},
      5000,
    ),
    {
      nextBeforeMs: 5000,
      nextBeforeSec: 5,
      nextBeforeNanos: 0,
      nextBeforeId: 'ma',
    },
  );
});
