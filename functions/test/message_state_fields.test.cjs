const test = require('node:test');
const assert = require('node:assert/strict');
const {
  PRESENCE_ACTIVE_WINDOW_MS,
  DEFAULT_MESSAGING_SETTINGS,
  normalizeMessagingSettings,
  normalizeMessagingSettingsPatch,
  projectPresence,
  isPresenceEntitledAndActive,
  normalizeConversationReceipt,
  applyReceiptAck,
  projectLatestSentState,
  normalizeUidList,
} = require('../lib/message_state_fields.js');

const NOW = 1_760_000_000_000;
const FRESH = NOW - 60_000; // one minute ago: inside the window
const STALE = NOW - PRESENCE_ACTIVE_WINDOW_MS - 1; // just outside

const SETTINGS_NOBODY = {presenceSharing: 'nobody', readReceiptsEnabled: false};
const SETTINGS_CONNECTIONS = {
  presenceSharing: 'connections',
  readReceiptsEnabled: false,
};

// ---------------------------------------------------------------------------
// Settings defaults (§4.1 Nobody / §4.3 OFF — absent means the default)
// ---------------------------------------------------------------------------

test('settings defaults: absent stored settings are Nobody + receipts off', () => {
  for (const raw of [null, undefined, {}, 'junk', 42, []]) {
    assert.deepEqual(normalizeMessagingSettings(raw), {
      presenceSharing: 'nobody',
      readReceiptsEnabled: false,
    });
  }
  assert.deepEqual(DEFAULT_MESSAGING_SETTINGS, {
    presenceSharing: 'nobody',
    readReceiptsEnabled: false,
  });
});

test('settings normalization keeps only the two sanctioned values', () => {
  assert.deepEqual(
    normalizeMessagingSettings({
      presenceSharing: 'connections',
      readReceiptsEnabled: true,
    }),
    {presenceSharing: 'connections', readReceiptsEnabled: true},
  );
  // There is no "everyone" option; an unknown value fails closed to Nobody.
  assert.equal(
    normalizeMessagingSettings({presenceSharing: 'everyone'}).presenceSharing,
    'nobody',
  );
  assert.equal(
    normalizeMessagingSettings({readReceiptsEnabled: 'yes'}).readReceiptsEnabled,
    false,
  );
});

test('settings patch validation accepts the two fields and rejects the rest', () => {
  assert.deepEqual(normalizeMessagingSettingsPatch({presenceSharing: 'connections'}), {
    presenceSharing: 'connections',
  });
  assert.deepEqual(normalizeMessagingSettingsPatch({readReceiptsEnabled: true}), {
    readReceiptsEnabled: true,
  });
  assert.throws(() => normalizeMessagingSettingsPatch({presenceSharing: 'everyone'}));
  assert.throws(() => normalizeMessagingSettingsPatch({readReceiptsEnabled: 1}));
  assert.throws(() => normalizeMessagingSettingsPatch({lastSeenVisible: true}));
  assert.throws(() => normalizeMessagingSettingsPatch({}));
  assert.throws(() => normalizeMessagingSettingsPatch(null));
});

// ---------------------------------------------------------------------------
// §4.1 presence matrix — every cell
// ---------------------------------------------------------------------------

function presence(overrides) {
  return projectPresence({
    viewerIsConfirmedConnection: true,
    blockedEitherWay: false,
    subjectSettings: SETTINGS_CONNECTIONS,
    subjectLastForegroundMs: FRESH,
    nowMs: NOW,
    ...overrides,
  });
}

test('presence matrix: connection + My connections + active + no block → visible', () => {
  assert.deepEqual(presence({}), {activeNow: true});
  assert.equal(
    isPresenceEntitledAndActive({
      viewerIsConfirmedConnection: true,
      blockedEitherWay: false,
      subjectSettings: SETTINGS_CONNECTIONS,
      subjectLastForegroundMs: FRESH,
      nowMs: NOW,
    }),
    true,
  );
});

test('presence matrix: subject setting Nobody → nothing, even for connections', () => {
  assert.deepEqual(presence({subjectSettings: SETTINGS_NOBODY}), {});
});

test('presence matrix: co-member / Discover candidate / anyone else → nothing', () => {
  // A non-connection viewer is a non-connection viewer, whatever else is true.
  assert.deepEqual(presence({viewerIsConfirmedConnection: false}), {});
  assert.deepEqual(
    presence({
      viewerIsConfirmedConnection: false,
      subjectSettings: SETTINGS_CONNECTIONS,
    }),
    {},
  );
});

test('presence matrix: a block in either direction removes the pair entirely', () => {
  assert.deepEqual(presence({blockedEitherWay: true}), {});
  assert.deepEqual(
    presence({blockedEitherWay: true, subjectSettings: SETTINGS_NOBODY}),
    {},
  );
});

test('presence matrix: not active → nothing (absence of signal, never a negative)', () => {
  assert.deepEqual(presence({subjectLastForegroundMs: STALE}), {});
  assert.deepEqual(presence({subjectLastForegroundMs: null}), {});
});

test('presence window is a named constant of at most five minutes', () => {
  assert.ok(PRESENCE_ACTIVE_WINDOW_MS > 0);
  assert.ok(PRESENCE_ACTIVE_WINDOW_MS <= 5 * 60_000);
  // Boundary: exactly at the window edge still counts; one ms past does not.
  assert.deepEqual(
    presence({subjectLastForegroundMs: NOW - PRESENCE_ACTIVE_WINDOW_MS}),
    {activeNow: true},
  );
  assert.deepEqual(
    presence({subjectLastForegroundMs: NOW - PRESENCE_ACTIVE_WINDOW_MS - 1}),
    {},
  );
  // A heartbeat "from the future" (clock skew) is not evidence of activity.
  assert.deepEqual(presence({subjectLastForegroundMs: NOW + 60_000}), {});
});

test('presence projection for a non-entitled viewer contains no field at all', () => {
  for (const result of [
    presence({viewerIsConfirmedConnection: false}),
    presence({subjectSettings: SETTINGS_NOBODY}),
    presence({blockedEitherWay: true}),
    presence({subjectLastForegroundMs: null}),
  ]) {
    assert.deepEqual(Object.keys(result), []);
    assert.equal('activeNow' in result, false);
    assert.equal(JSON.stringify(result), '{}');
  }
});

// ---------------------------------------------------------------------------
// Receipt records: normalization + monotonic acks
// ---------------------------------------------------------------------------

test('receipt normalization fails closed on junk', () => {
  const empty = {
    deliveredMessageId: null,
    deliveredMessageCreatedAtMs: null,
    readMessageId: null,
    readMessageCreatedAtMs: null,
  };
  assert.deepEqual(normalizeConversationReceipt(null), empty);
  assert.deepEqual(normalizeConversationReceipt({deliveredMessageId: 7}), empty);
  assert.deepEqual(
    normalizeConversationReceipt({
      deliveredMessageId: 'm1',
      deliveredMessageCreatedAtMs: 100,
    }),
    {...empty, deliveredMessageId: 'm1', deliveredMessageCreatedAtMs: 100},
  );
});

test('receipt acks are monotonic and a read ack also records delivery', () => {
  let receipt = normalizeConversationReceipt(null);
  receipt = applyReceiptAck(receipt, 'delivered', 'm1', 100);
  assert.equal(receipt.deliveredMessageId, 'm1');
  assert.equal(receipt.readMessageId, null);

  // An older ack never moves a marker backwards.
  receipt = applyReceiptAck(receipt, 'delivered', 'm0', 50);
  assert.equal(receipt.deliveredMessageId, 'm1');

  receipt = applyReceiptAck(receipt, 'read', 'm2', 200);
  assert.equal(receipt.readMessageId, 'm2');
  assert.equal(receipt.deliveredMessageId, 'm2');
  assert.equal(receipt.deliveredMessageCreatedAtMs, 200);
});

// ---------------------------------------------------------------------------
// §4.2 honesty + §4.3 reciprocity — the latest-sent-state matrix
// ---------------------------------------------------------------------------

const LATEST = {latestMessageId: 'm2', latestMessageCreatedAtMs: 200};
const NO_RECEIPT = normalizeConversationReceipt(null);
const DELIVERED_RECEIPT = applyReceiptAck(NO_RECEIPT, 'delivered', 'm2', 200);
const READ_RECEIPT = applyReceiptAck(NO_RECEIPT, 'read', 'm2', 200);
const OLD_RECEIPT = applyReceiptAck(NO_RECEIPT, 'read', 'm1', 100);

function sentState(overrides) {
  return projectLatestSentState({
    ...LATEST,
    receipt: NO_RECEIPT,
    senderReadReceiptsEnabled: true,
    recipientReadReceiptsEnabled: true,
    ...overrides,
  });
}

test('honesty: with no delivery verification the state is Sent and never Delivered', () => {
  assert.equal(sentState({}), 'sent');
  assert.equal(
    sentState({senderReadReceiptsEnabled: false, recipientReadReceiptsEnabled: false}),
    'sent',
  );
});

test('delivered requires a recipient-side confirmation at or past the message', () => {
  assert.equal(sentState({receipt: DELIVERED_RECEIPT}), 'delivered');
  // A confirmation for an OLDER message does not deliver the latest one.
  assert.equal(sentState({receipt: OLD_RECEIPT}), 'sent');
});

test('honesty tie: a same-millisecond marker for a DIFFERENT message does not cover the latest', () => {
  // Two messages stamped in the same millisecond: a marker naming the
  // other one is not evidence about this one, in either direction.
  const tieReceipt = {
    deliveredMessageId: 'm-other',
    deliveredMessageCreatedAtMs: 200,
    readMessageId: 'm-other',
    readMessageCreatedAtMs: 200,
  };
  assert.equal(sentState({receipt: tieReceipt}), 'sent');
});

test('honesty tie: a same-millisecond marker naming the latest message covers it', () => {
  // DELIVERED_RECEIPT and READ_RECEIPT both name m2 at 200 — exactly
  // LATEST (m2 at 200) — so the id match claims despite the tie.
  assert.equal(sentState({receipt: DELIVERED_RECEIPT}), 'delivered');
  assert.equal(sentState({receipt: READ_RECEIPT}), 'read');
});

test('a marker timestamped strictly after the latest covers it, even with a different id', () => {
  // The recipient confirmed a newer message (m3 at 300), so the latest
  // (m2 at 200) necessarily reached them first.
  const newerReceipt = applyReceiptAck(NO_RECEIPT, 'delivered', 'm3', 300);
  assert.equal(sentState({receipt: newerReceipt}), 'delivered');
});

test('read matrix: both on → Read; either off → never Read (no one-way mirrors)', () => {
  assert.equal(sentState({receipt: READ_RECEIPT}), 'read');
  assert.equal(
    sentState({receipt: READ_RECEIPT, recipientReadReceiptsEnabled: false}),
    'delivered',
  );
  assert.equal(
    sentState({receipt: READ_RECEIPT, senderReadReceiptsEnabled: false}),
    'delivered',
  );
  assert.equal(
    sentState({
      receipt: READ_RECEIPT,
      senderReadReceiptsEnabled: false,
      recipientReadReceiptsEnabled: false,
    }),
    'delivered',
  );
});

test('a read confirmation is proof of delivery even when read state is hidden', () => {
  // The reader read it, so it reached them; the matrix hides "Read", not
  // the delivery fact the read itself proves.
  assert.equal(
    sentState({receipt: READ_RECEIPT, recipientReadReceiptsEnabled: false}),
    'delivered',
  );
});

// ---------------------------------------------------------------------------
// uid list normalization for getActiveNowPeers
// ---------------------------------------------------------------------------

test('uid list normalization trims, dedupes, and caps', () => {
  assert.deepEqual(normalizeUidList([' a ', 'a', 'b', '', 7, null], 50), ['a', 'b']);
  assert.equal(normalizeUidList(['a', 'b', 'c'], 2).length, 2);
  assert.throws(() => normalizeUidList('alice', 50));
});
