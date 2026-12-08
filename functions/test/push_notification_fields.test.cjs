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
  removePushToken,
  sanitizeNameForPush,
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
// Payload construction and the payload discipline
// ---------------------------------------------------------------------------

test('shooting star payload: name + event, routing ids only', () => {
  const payload = buildShootingStarReceivedPayload({
    senderName: 'Maya',
    starId: 'uidA_uidB',
    fromUid: 'uidA',
  });
  assert.equal(payload.title, 'Shooting Star');
  assert.equal(payload.body, 'Maya sent you a Shooting Star');
  assert.deepEqual(payload.data, {
    type: 'shooting_star',
    starId: 'uidA_uidB',
    fromUid: 'uidA',
  });
});

test('circle invite payload names the inviter and the Circle', () => {
  const payload = buildCircleInvitePayload({
    inviterName: 'Maya',
    circleName: 'Friday Circle',
    circleId: 'circle1',
    inviteId: 'circle1_uidB',
  });
  assert.equal(payload.title, 'Circle invitation');
  assert.equal(payload.body, 'Maya invited you to Friday Circle');
  assert.deepEqual(payload.data, {
    type: 'circle_invite',
    circleId: 'circle1',
    inviteId: 'circle1_uidB',
  });
});

test('group invite payload names the inviter and the group', () => {
  const payload = buildGroupInvitePayload({
    inviterName: 'Maya',
    groupName: 'Weekend Plans',
    groupId: 'group1',
    inviteId: 'group1_uidB',
  });
  assert.equal(payload.title, 'Group invitation');
  assert.equal(payload.body, 'Maya invited you to Weekend Plans');
  assert.deepEqual(payload.data, {
    type: 'group_invite',
    groupId: 'group1',
    inviteId: 'group1_uidB',
  });
});

test('reconnect payload names the requester and nothing else', () => {
  const payload = buildReconnectRequestPayload({
    requesterName: 'Maya',
    fromUid: 'uidA',
  });
  assert.equal(payload.title, 'Reconnection request');
  assert.equal(payload.body, 'Maya asked to reconnect with you');
  assert.deepEqual(payload.data, {
    type: 'reconnect_request',
    fromUid: 'uidA',
  });
});

test('direct message payload NEVER carries message content', () => {
  const payload = buildDirectMessagePayload({
    senderName: 'Maya',
    conversationId: 'conv1',
    fromUid: 'uidA',
  });
  assert.equal(payload.title, 'New message');
  assert.equal(payload.body, 'New message from Maya');
  assert.deepEqual(payload.data, {
    type: 'direct_message',
    conversationId: 'conv1',
    otherUid: 'uidA',
    otherDisplayName: 'Maya',
  });
  // No text-shaped field exists anywhere in the payload: the builder
  // has no parameter that could carry one.
  const serialized = JSON.stringify(payload);
  assert.equal(serialized.includes('"text"'), false);
  assert.equal(serialized.includes('messageBody'), false);
  assert.deepEqual(Object.keys(payload).sort(), ['body', 'data', 'title']);
});

test('names are sanitized for the lock screen with a neutral fallback', () => {
  assert.equal(sanitizeNameForPush('  Maya\nR. ', 'A member'), 'Maya R.');
  assert.equal(sanitizeNameForPush('', 'A member'), 'A member');
  assert.equal(sanitizeNameForPush('   ', 'A member'), 'A member');
  assert.equal(sanitizeNameForPush(null, 'A member'), 'A member');
  assert.equal(sanitizeNameForPush(42, 'a Circle'), 'a Circle');
  assert.equal(sanitizeNameForPush('x'.repeat(120), 'A member').length, 60);
  // A missing sender name still produces a grammatical notification.
  const payload = buildShootingStarReceivedPayload({
    senderName: null,
    starId: 'uidA_uidB',
    fromUid: 'uidA',
  });
  assert.equal(payload.body, 'A member sent you a Shooting Star');
});
