const test = require('node:test');
const assert = require('node:assert/strict');
const {
  DEFAULT_NOTIFICATION_SETTINGS,
  MAX_PUSH_TOKENS_PER_USER,
  PUSH_CATEGORIES,
  buildCircleInvitePayload,
  buildDirectMessagePayload,
  buildGroupInvitePayload,
  buildReconnectRequestPayload,
  buildShootingStarReceivedPayload,
  evaluatePushSend,
  isCategoryEnabled,
  isPrunableTokenError,
  isPushCategory,
  normalizeDevicePlatform,
  normalizeNotificationSettings,
  normalizeNotificationSettingsPatch,
  normalizePushTokenRecords,
  normalizePushTokenValue,
  partitionTokensByOwnership,
  pushTokenOwnerDocId,
  removePushToken,
  upsertPushToken,
} = require('../lib/push_notification_fields.js');

// ---------------------------------------------------------------------------
// Preferences: vocabulary, defaults, normalization, patch validation
// ---------------------------------------------------------------------------

test('the category vocabulary is exactly the four pinned categories', () => {
  assert.deepEqual([...PUSH_CATEGORIES], [
    'shootingStars',
    'invitations',
    'directMessages',
    'groupMessages',
  ]);
  assert.equal(isPushCategory('invitations'), true);
  assert.equal(isPushCategory('marketing'), false);
  assert.equal(isPushCategory(''), false);
  assert.equal(isPushCategory(null), false);
});

test('founder-pinned defaults: stars, invitations, and DMs on; group messages off', () => {
  assert.deepEqual(DEFAULT_NOTIFICATION_SETTINGS, {
    shootingStars: true,
    invitations: true,
    directMessages: true,
    groupMessages: false,
  });
});

test('missing or malformed stored settings normalize to the defaults', () => {
  for (const raw of [null, undefined, 42, 'x', [], true]) {
    assert.deepEqual(normalizeNotificationSettings(raw), {
      shootingStars: true,
      invitations: true,
      directMessages: true,
      groupMessages: false,
    });
  }
});

test('stored settings keep explicit choices and fill the rest from defaults', () => {
  assert.deepEqual(
    normalizeNotificationSettings({shootingStars: false, groupMessages: true}),
    {
      shootingStars: false,
      invitations: true,
      directMessages: true,
      groupMessages: true,
    },
  );
  // Non-boolean stored values never flip a category: they fall back.
  assert.equal(
    normalizeNotificationSettings({directMessages: 'off'}).directMessages,
    true,
  );
  assert.equal(
    normalizeNotificationSettings({groupMessages: 1}).groupMessages,
    false,
  );
});

test('a settings patch accepts only known categories with boolean values', () => {
  assert.deepEqual(
    normalizeNotificationSettingsPatch({groupMessages: true}),
    {groupMessages: true},
  );
  assert.deepEqual(
    normalizeNotificationSettingsPatch({
      shootingStars: false,
      directMessages: false,
    }),
    {shootingStars: false, directMessages: false},
  );
  assert.throws(
    () => normalizeNotificationSettingsPatch({marketing: true}),
    /Unknown notification setting/,
  );
  assert.throws(
    () => normalizeNotificationSettingsPatch({invitations: 'yes'}),
    /Invalid value/,
  );
  assert.throws(
    () => normalizeNotificationSettingsPatch({}),
    /No notification settings/,
  );
  assert.throws(
    () => normalizeNotificationSettingsPatch(null),
    /must be an object/,
  );
});

test('isCategoryEnabled reads the normalized settings', () => {
  const settings = normalizeNotificationSettings({invitations: false});
  assert.equal(isCategoryEnabled(settings, 'invitations'), false);
  assert.equal(isCategoryEnabled(settings, 'shootingStars'), true);
  assert.equal(isCategoryEnabled(settings, 'groupMessages'), false);
});

// ---------------------------------------------------------------------------
// Device tokens
// ---------------------------------------------------------------------------

const TOKEN_A = 'fcm-token-aaaaaaaaaa';
const TOKEN_B = 'fcm-token-bbbbbbbbbb';

test('token values accept plausible FCM shapes and reject the rest', () => {
  assert.equal(normalizePushTokenValue(`  ${TOKEN_A}  `), TOKEN_A);
  assert.equal(normalizePushTokenValue('short'), null);
  assert.equal(normalizePushTokenValue('has whitespace init'), null);
  assert.equal(normalizePushTokenValue('bad\u0007control'), null);
  assert.equal(normalizePushTokenValue('x'.repeat(513)), null);
  assert.equal(normalizePushTokenValue(42), null);
  assert.equal(normalizePushTokenValue(null), null);
});

test('platforms are ios, android, or web only', () => {
  assert.equal(normalizeDevicePlatform('ios'), 'ios');
  assert.equal(normalizeDevicePlatform('android'), 'android');
  assert.equal(normalizeDevicePlatform('web'), 'web');
  assert.equal(normalizeDevicePlatform('windows'), null);
  assert.equal(normalizeDevicePlatform(undefined), null);
});

test('token records normalize, dedupe by token, and drop junk', () => {
  const records = normalizePushTokenRecords([
    {token: TOKEN_A, platform: 'ios', updatedAtMs: 100},
    {token: TOKEN_A, platform: 'android', updatedAtMs: 200},
    {token: 'bad token', platform: 'ios', updatedAtMs: 300},
    {token: TOKEN_B, platform: 'carrier-pigeon', updatedAtMs: 400},
    'junk',
    null,
  ]);
  assert.deepEqual(records, [
    {token: TOKEN_A, platform: 'android', updatedAtMs: 200},
  ]);
  assert.deepEqual(normalizePushTokenRecords(null), []);
  assert.deepEqual(normalizePushTokenRecords({}), []);
});

test('upsert refreshes an existing token instead of duplicating the device', () => {
  let records = upsertPushToken([], TOKEN_A, 'ios', 100);
  records = upsertPushToken(records, TOKEN_B, 'android', 200);
  records = upsertPushToken(records, TOKEN_A, 'ios', 300);
  assert.deepEqual(records, [
    {token: TOKEN_B, platform: 'android', updatedAtMs: 200},
    {token: TOKEN_A, platform: 'ios', updatedAtMs: 300},
  ]);
});

test('token records are capped: the oldest registrations fall off first', () => {
  let records = [];
  for (let i = 0; i < MAX_PUSH_TOKENS_PER_USER + 3; i += 1) {
    records = upsertPushToken(records, `fcm-token-${i}xxxxxxxxx`, 'ios', i);
  }
  assert.equal(records.length, MAX_PUSH_TOKENS_PER_USER);
  assert.equal(records[0].token, 'fcm-token-3xxxxxxxxx');
});

test('removePushToken removes exactly the named token', () => {
  const records = [
    {token: TOKEN_A, platform: 'ios', updatedAtMs: 1},
    {token: TOKEN_B, platform: 'android', updatedAtMs: 2},
  ];
  assert.deepEqual(removePushToken(records, TOKEN_A), [records[1]]);
  assert.deepEqual(removePushToken(records, 'fcm-token-zzzzzzzzzz'), records);
});

test('only permanent token errors are prunable', () => {
  assert.equal(
    isPrunableTokenError('messaging/registration-token-not-registered'),
    true,
  );
  assert.equal(
    isPrunableTokenError('messaging/invalid-registration-token'),
    true,
  );
  // Transient or our-fault errors must NOT prune a live device.
  assert.equal(isPrunableTokenError('messaging/internal-error'), false);
  assert.equal(isPrunableTokenError('messaging/quota-exceeded'), false);
  assert.equal(isPrunableTokenError('messaging/invalid-argument'), false);
  assert.equal(isPrunableTokenError(undefined), false);
  assert.equal(isPrunableTokenError(null), false);
});

// ---------------------------------------------------------------------------
// The send-time gate (evaluatePushSend)
// ---------------------------------------------------------------------------

const ALL_CLEAR = {
  emulatorMode: false,
  recipientIsActiveCompliantMember: true,
  categoryEnabled: true,
  blockedEitherWay: false,
  tokenCount: 1,
};

test('gate: a fully clear send goes through', () => {
  assert.deepEqual(evaluatePushSend(ALL_CLEAR), {send: true});
  assert.deepEqual(evaluatePushSend({...ALL_CLEAR, tokenCount: 3}), {
    send: true,
  });
});

test('gate: emulator mode skips every send, ahead of all other facts', () => {
  assert.deepEqual(evaluatePushSend({...ALL_CLEAR, emulatorMode: true}), {
    send: false,
    reason: 'emulator',
  });
  // Even a send that would fail every other gate reports the emulator
  // reason first — the rig must be able to see WHY nothing fired.
  assert.deepEqual(
    evaluatePushSend({
      emulatorMode: true,
      recipientIsActiveCompliantMember: false,
      categoryEnabled: false,
      blockedEitherWay: true,
      tokenCount: 0,
    }),
    {send: false, reason: 'emulator'},
  );
});

test('gate: a recipient who is not an active compliant member is never notified', () => {
  assert.deepEqual(
    evaluatePushSend({...ALL_CLEAR, recipientIsActiveCompliantMember: false}),
    {send: false, reason: 'recipient_unavailable'},
  );
});

test('gate (preference): a category the recipient turned off never sends', () => {
  assert.deepEqual(evaluatePushSend({...ALL_CLEAR, categoryEnabled: false}), {
    send: false,
    reason: 'category_off',
  });
});

test('gate (block): a block in either direction at send time stops the send', () => {
  // The event may predate the block; the gate reads the CURRENT pair
  // state, so an event created before the block must not notify
  // after it. blockedEitherWay is that live fact.
  assert.deepEqual(evaluatePushSend({...ALL_CLEAR, blockedEitherWay: true}), {
    send: false,
    reason: 'blocked',
  });
});

test('gate: a member with no registered devices is a silent no-op', () => {
  assert.deepEqual(evaluatePushSend({...ALL_CLEAR, tokenCount: 0}), {
    send: false,
    reason: 'no_tokens',
  });
});

// ---------------------------------------------------------------------------
// Payload construction — FULLY GENERIC previews (founder-ratified
// 2026-12-08). These tests were RE-PINNED on independent review: the
// original build put the sender's name (and Circle/group names) in
// notification bodies; the review showed member-authored names are
// user-generated text that can itself disclose something personal on
// a locked phone, so the payload tests now require the ABSENCE of
// every personal name, and the builders no longer accept names at
// all.
// ---------------------------------------------------------------------------

test('shooting star payload: fully generic text, routing ids only', () => {
  const payload = buildShootingStarReceivedPayload({
    starId: 'uidA_uidB',
    fromUid: 'uidA',
  });
  assert.deepEqual(payload, {
    title: 'Shooting Star',
    body: 'You have a new Shooting Star',
    data: {type: 'shooting_star', starId: 'uidA_uidB', fromUid: 'uidA'},
  });
});

test('circle invite payload: generic — no inviter name, no Circle name', () => {
  const payload = buildCircleInvitePayload({
    circleId: 'circle1',
    inviteId: 'circle1_uidB',
  });
  assert.deepEqual(payload, {
    title: 'Invitation',
    body: 'You have a new invitation',
    data: {type: 'circle_invite', circleId: 'circle1', inviteId: 'circle1_uidB'},
  });
});

test('group invite payload: generic — no inviter name, no group name', () => {
  const payload = buildGroupInvitePayload({
    groupId: 'group1',
    inviteId: 'group1_uidB',
  });
  assert.deepEqual(payload, {
    title: 'Invitation',
    body: 'You have a new invitation',
    data: {type: 'group_invite', groupId: 'group1', inviteId: 'group1_uidB'},
  });
});

test('reconnect payload: generic event text and the requester id only', () => {
  const payload = buildReconnectRequestPayload({fromUid: 'uidA'});
  assert.deepEqual(payload, {
    title: 'Reconnection request',
    body: 'You have a new reconnection request',
    data: {type: 'reconnect_request', fromUid: 'uidA'},
  });
});

test('direct message payload: generic — never the sender name, never content', () => {
  const payload = buildDirectMessagePayload({
    conversationId: 'conv1',
    fromUid: 'uidA',
  });
  assert.deepEqual(payload, {
    title: 'New message',
    body: 'You have a new message',
    data: {
      type: 'direct_message',
      conversationId: 'conv1',
      otherUid: 'uidA',
    },
  });
  const serialized = JSON.stringify(payload);
  assert.equal(serialized.includes('"text"'), false);
  assert.equal(serialized.includes('otherDisplayName'), false);
  assert.deepEqual(Object.keys(payload).sort(), ['body', 'data', 'title']);
});

test('personal fixture names never enter the transport payload', () => {
  // The observer's test: whatever names exist in the world (a member
  // called Maya, a Circle called "Friday Circle", a group called
  // "Weekend Plans"), none of them can appear in any payload this
  // module builds — the builders take routing ids only.
  const personalFixtures = ['Maya', 'Friday Circle', 'Weekend Plans'];
  const payloads = [
    buildShootingStarReceivedPayload({starId: 's1', fromUid: 'u1'}),
    buildCircleInvitePayload({circleId: 'c1', inviteId: 'i1'}),
    buildGroupInvitePayload({groupId: 'g1', inviteId: 'i2'}),
    buildReconnectRequestPayload({fromUid: 'u1'}),
    buildDirectMessagePayload({conversationId: 'conv1', fromUid: 'u1'}),
  ];
  for (const payload of payloads) {
    const serialized = JSON.stringify(payload);
    for (const fixture of personalFixtures) {
      assert.equal(
        serialized.includes(fixture),
        false,
        `payload for ${payload.data.type} leaked "${fixture}"`,
      );
    }
  }
});

// ---------------------------------------------------------------------------
// Exclusive token ownership
// ---------------------------------------------------------------------------

test('owner doc ids are stable token hashes, distinct per token', () => {
  const a = pushTokenOwnerDocId(TOKEN_A);
  assert.equal(a, pushTokenOwnerDocId(TOKEN_A));
  assert.match(a, /^[0-9a-f]{64}$/);
  assert.notEqual(a, pushTokenOwnerDocId(TOKEN_B));
  // The raw token never appears in its own index id.
  assert.equal(a.includes(TOKEN_A), false);
});

test('ownership partition: tokens bound to the recipient are usable', () => {
  const records = [
    {token: TOKEN_A, platform: 'ios', updatedAtMs: 1},
    {token: TOKEN_B, platform: 'android', updatedAtMs: 2},
  ];
  const owners = new Map([
    [TOKEN_A, 'uidB'],
    [TOKEN_B, 'uidB'],
  ]);
  const partition = partitionTokensByOwnership(
    records,
    (token) => owners.get(token),
    'uidB',
  );
  assert.deepEqual(partition.usable, records);
  assert.deepEqual(partition.stale, []);
});

test('ownership partition: a token rebound to another account is stale', () => {
  // The account-switch scenario: A's record still lists the device
  // token (A's sign-out cleanup never reached the server), but the
  // binding now names B, who signed in on the same device. A's sends
  // must exclude — and prune — that token.
  const records = [
    {token: TOKEN_A, platform: 'ios', updatedAtMs: 1},
    {token: TOKEN_B, platform: 'android', updatedAtMs: 2},
  ];
  const owners = new Map([
    [TOKEN_A, 'uidB'],
    [TOKEN_B, 'uidA'],
  ]);
  const partition = partitionTokensByOwnership(
    records,
    (token) => owners.get(token),
    'uidA',
  );
  assert.deepEqual(partition.usable, [records[1]]);
  assert.deepEqual(partition.stale, [records[0]]);
});

test('ownership partition: a token with no binding on record stays usable', () => {
  const records = [{token: TOKEN_A, platform: 'ios', updatedAtMs: 1}];
  const partition = partitionTokensByOwnership(records, () => null, 'uidA');
  assert.deepEqual(partition.usable, records);
  assert.deepEqual(partition.stale, []);
  const undef = partitionTokensByOwnership(records, () => undefined, 'uidA');
  assert.deepEqual(undef.usable, records);
});
