import {
  FieldValue,
  getFirestore,
} from 'firebase-admin/firestore';
import {HttpsError, onCall} from 'firebase-functions/v2/https';
import {
  assertActiveCompliantMember,
  isActiveCompliantMember,
} from './account_compliance';
import {
  ConversationReceiptData,
  LatestSentState,
  MessagingSettings,
  applyReceiptAck,
  isPresenceEntitledAndActive,
  normalizeConversationReceipt,
  normalizeMessagingSettings,
  normalizeMessagingSettingsPatch,
  normalizeUidList,
  projectLatestSentState,
} from './message_state_fields';

// Cycle 4 §4 — presence + sent/delivered/read, behind trusted callables.
//
// Data layout (all three collections are functions-only in Firestore
// rules; no client can read or write any of them directly):
//   messaging_settings/{uid}        — the member's own §4 settings.
//   presence_heartbeats/{uid}       — the member's last foreground stamp.
//   conversation_receipts/{convId}  — per-recipient delivery/read markers,
//                                     keyed by recipient uid.
//
// Nothing in this module ever returns a raw heartbeat, a raw receipt
// marker, or another member's settings. Responses contain only the
// projections from message_state_fields.ts: for presence, the entitled
// uids and nothing else; for message state, one of 'sent' | 'delivered' |
// 'read' for the caller's own latest message.

const MAX_PRESENCE_PEERS_PER_REQUEST = 50;

function requireUid(auth: {uid: string} | undefined): string {
  if (!auth?.uid) throw new HttpsError('unauthenticated', 'Sign in required.');
  return auth.uid;
}

function requireReference(raw: unknown, label: string): string {
  const value = String(raw ?? '').trim();
  if (!value || value.length > 128 || !/^[A-Za-z0-9:_-]+$/.test(value)) {
    throw new HttpsError('invalid-argument', `Invalid ${label}.`);
  }
  return value;
}

function pairId(a: string, b: string): string {
  return [a, b].sort().join('_');
}

function timestampMillis(value: unknown): number | null {
  const candidate = value as {toMillis?: () => number} | null | undefined;
  return candidate?.toMillis?.() ?? null;
}

async function enforceRateLimit(
  uid: string,
  action: string,
  max: number,
  windowMs: number,
): Promise<void> {
  const db = getFirestore();
  const ref = db.collection('_rate_limits').doc(`${action}_${uid}`);
  const now = Date.now();
  await db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    const start = snap.get('windowStart')?.toMillis?.() ?? 0;
    const count = Number(snap.get('count') ?? 0);
    if (!snap.exists || now - start >= windowMs) {
      tx.set(ref, {
        uid,
        action,
        count: 1,
        windowStart: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
      return;
    }
    if (count >= max) {
      throw new HttpsError('resource-exhausted', 'Please wait a moment and try again.');
    }
    tx.update(ref, {count: count + 1, updatedAt: FieldValue.serverTimestamp()});
  });
}

async function readSettings(
  db: FirebaseFirestore.Firestore,
  uid: string,
): Promise<MessagingSettings> {
  const snap = await db.collection('messaging_settings').doc(uid).get();
  return normalizeMessagingSettings(snap.exists ? snap.data() : null);
}

async function readHeartbeatMs(
  db: FirebaseFirestore.Firestore,
  uid: string,
): Promise<number | null> {
  const snap = await db.collection('presence_heartbeats').doc(uid).get();
  if (!snap.exists) return null;
  return timestampMillis(snap.get('lastForegroundAt'));
}

async function blockedEitherWay(
  db: FirebaseFirestore.Firestore,
  a: string,
  b: string,
): Promise<boolean> {
  const [forward, reverse] = await db.getAll(
    db.collection('blocks').doc(`${a}_${b}`),
    db.collection('blocks').doc(`${b}_${a}`),
  );
  return forward.exists || reverse.exists;
}

async function isConfirmedConnection(
  db: FirebaseFirestore.Firestore,
  a: string,
  b: string,
): Promise<boolean> {
  const match = await db.collection('matches').doc(pairId(a, b)).get();
  return match.exists && match.get('active') === true;
}

// The full §4.1 entitlement check for one viewer/subject pair. Returns true
// only when every cell of the matrix grants visibility.
async function presenceVisible(
  db: FirebaseFirestore.Firestore,
  viewerUid: string,
  subjectUid: string,
  nowMs: number,
): Promise<boolean> {
  if (viewerUid === subjectUid) return false;
  const [connected, blocked, settings, heartbeatMs, subjectUser] =
    await Promise.all([
      isConfirmedConnection(db, viewerUid, subjectUid),
      blockedEitherWay(db, viewerUid, subjectUid),
      readSettings(db, subjectUid),
      readHeartbeatMs(db, subjectUid),
      db.collection('users').doc(subjectUid).get(),
    ]);
  if (!isActiveCompliantMember(subjectUser)) return false;
  return isPresenceEntitledAndActive({
    viewerIsConfirmedConnection: connected,
    blockedEitherWay: blocked,
    subjectSettings: settings,
    subjectLastForegroundMs: heartbeatMs,
    nowMs,
  });
}

export const getMyMessagingSettings = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    await assertActiveCompliantMember(db, uid);
    await enforceRateLimit(uid, 'message_settings_get', 120, 60 * 60_000);
    const settings = await readSettings(db, uid);
    return {
      presenceSharing: settings.presenceSharing,
      readReceiptsEnabled: settings.readReceiptsEnabled,
    };
  },
);

export const updateMyMessagingSettings = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    await assertActiveCompliantMember(db, uid);
    await enforceRateLimit(uid, 'message_settings_update', 60, 60 * 60_000);

    let patch;
    try {
      patch = normalizeMessagingSettingsPatch(request.data ?? {});
    } catch (error) {
      throw new HttpsError(
        'invalid-argument',
        error instanceof Error ? error.message : 'Invalid settings.',
      );
    }

    const ref = db.collection('messaging_settings').doc(uid);
    await ref.set(
      {...patch, updatedAt: FieldValue.serverTimestamp()},
      {merge: true},
    );
    const settings = await readSettings(db, uid);
    return {
      presenceSharing: settings.presenceSharing,
      readReceiptsEnabled: settings.readReceiptsEnabled,
    };
  },
);

// Records that the caller's app is in the foreground right now. The stamp
// is server time and is never returned to any client; projections only
// ever answer "entitled and within the window" per viewer.
export const touchPresence = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    await assertActiveCompliantMember(db, uid);
    // The client heartbeats at most once a minute while foregrounded; the
    // limit leaves generous headroom without letting a modified client
    // write unboundedly.
    await enforceRateLimit(uid, 'presence_touch', 240, 60 * 60_000);
    await db.collection('presence_heartbeats').doc(uid).set({
      lastForegroundAt: FieldValue.serverTimestamp(),
    });
    return {touched: true};
  },
);

// Presence for the Messages conversation list. The response lists ONLY
// the requested uids the caller is entitled to see as active right now;
// every other uid is simply absent — no per-person field, no false, no
// timestamp (§4.1/§4.4).
export const getActiveNowPeers = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    await assertActiveCompliantMember(db, uid);
    await enforceRateLimit(uid, 'presence_peers', 120, 60 * 60_000);

    let uids: string[];
    try {
      uids = normalizeUidList(request.data?.uids, MAX_PRESENCE_PEERS_PER_REQUEST);
    } catch (error) {
      throw new HttpsError(
        'invalid-argument',
        error instanceof Error ? error.message : 'Invalid user list.',
      );
    }

    const nowMs = Date.now();
    const activeNowUids: string[] = [];
    for (const otherUid of uids) {
      if (await presenceVisible(db, uid, otherUid, nowMs)) {
        activeNowUids.push(otherUid);
      }
    }
    return {activeNowUids};
  },
);

async function conversationForMember(
  db: FirebaseFirestore.Firestore,
  conversationId: string,
  uid: string,
): Promise<{otherUid: string}> {
  const conversation = await db.collection('conversations').doc(conversationId).get();
  if (!conversation.exists) {
    throw new HttpsError('not-found', 'Conversation not found.');
  }
  const participantUids = conversation.get('participantUids');
  if (!Array.isArray(participantUids)
      || participantUids.length !== 2
      || !participantUids.includes(uid)) {
    throw new HttpsError(
      'permission-denied',
      'Message state is available only to conversation participants.',
    );
  }
  if (conversation.get('active') !== true) {
    throw new HttpsError('failed-precondition', 'This conversation is no longer active.');
  }
  const otherUid = String(
    participantUids.find((participant: unknown) => participant !== uid) ?? '',
  );
  if (!otherUid) {
    throw new HttpsError('internal', 'Conversation integrity check failed.');
  }
  await Promise.all(
    participantUids.map((participantUid) =>
      assertActiveCompliantMember(db, String(participantUid))),
  );
  if (await blockedEitherWay(db, uid, otherUid)) {
    // §4.4: no read/presence data is served across a block, including for
    // pre-existing conversations.
    throw new HttpsError('permission-denied', 'This conversation is unavailable.');
  }
  return {otherUid};
}

// Per-conversation projection for the chat screen: the peer's presence
// (field present ONLY when entitled and active) and the state of the
// caller's own latest sent message (§4.2/§4.3). Read state is computed
// here, server-side, from the functions-only receipt record and BOTH
// parties' settings — a caller whose matrix cell is "no" receives
// 'delivered' at most, and the raw markers never leave the backend.
export const getConversationPeerState = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    await assertActiveCompliantMember(db, uid);
    await enforceRateLimit(uid, 'message_peer_state', 600, 60 * 60_000);
    const conversationId = requireReference(
      request.data?.conversationId,
      'conversation reference',
    );
    const {otherUid} = await conversationForMember(db, conversationId, uid);

    const nowMs = Date.now();
    const [peerActive, mySettings, peerSettings, receiptSnap, latestSnap] =
      await Promise.all([
        presenceVisible(db, uid, otherUid, nowMs),
        readSettings(db, uid),
        readSettings(db, otherUid),
        db.collection('conversation_receipts').doc(conversationId).get(),
        db.collection('messages')
          .where('conversationId', '==', conversationId)
          .where('senderUid', '==', uid)
          .where('messageType', '==', 'text')
          .orderBy('createdAt', 'desc')
          .limit(1)
          .get(),
      ]);

    const result: {
      peerActiveNow?: true;
      latestSentMessageId?: string;
      latestSentState?: LatestSentState;
    } = {};
    if (peerActive) result.peerActiveNow = true;

    const latest = latestSnap.docs[0];
    if (latest) {
      const latestCreatedAtMs = timestampMillis(latest.get('createdAt'));
      const receiptRaw = receiptSnap.exists
        ? (receiptSnap.data()?.byRecipient as Record<string, unknown> | undefined)
          ?.[otherUid]
        : undefined;
      const receipt: ConversationReceiptData =
        normalizeConversationReceipt(receiptRaw);
      result.latestSentMessageId = latest.id;
      result.latestSentState = projectLatestSentState({
        latestMessageId: latest.id,
        latestMessageCreatedAtMs: latestCreatedAtMs ?? 0,
        receipt,
        senderReadReceiptsEnabled: mySettings.readReceiptsEnabled,
        recipientReadReceiptsEnabled: peerSettings.readReceiptsEnabled,
      });
    }
    return result;
  },
);

// The recipient's client confirms receipt of a message that actually
// reached its device (delivered) or that the recipient actually viewed in
// the open conversation (read). This ack is the ONLY source of delivery
// and read markers; the sender's projections derive from it server-side,
// so "Delivered" is never claimed without this confirmation (§4.2).
export const ackConversationReceipt = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    await assertActiveCompliantMember(db, uid);
    await enforceRateLimit(uid, 'message_receipt_ack', 600, 60 * 60_000);
    const conversationId = requireReference(
      request.data?.conversationId,
      'conversation reference',
    );
    const messageId = requireReference(request.data?.messageId, 'message reference');
    const kind = String(request.data?.kind ?? '');
    if (kind !== 'delivered' && kind !== 'read') {
      throw new HttpsError('invalid-argument', 'Invalid receipt kind.');
    }
    const {otherUid} = await conversationForMember(db, conversationId, uid);

    const message = await db.collection('messages').doc(messageId).get();
    if (!message.exists
        || message.get('conversationId') !== conversationId
        || message.get('messageType') !== 'text') {
      throw new HttpsError('not-found', 'Message not found.');
    }
    if (message.get('senderUid') !== otherUid) {
      // A member can only ack the OTHER participant's messages; acking
      // your own message would let a sender forge delivery/read state.
      throw new HttpsError(
        'permission-denied',
        'Receipts can only be recorded for the other participant\'s messages.',
      );
    }
    const messageCreatedAtMs = timestampMillis(message.get('createdAt'));
    if (messageCreatedAtMs === null) {
      throw new HttpsError('internal', 'Message timestamp is unavailable.');
    }

    const ref = db.collection('conversation_receipts').doc(conversationId);
    await db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      const byRecipient = (snap.get('byRecipient') ?? {}) as Record<string, unknown>;
      const current = normalizeConversationReceipt(byRecipient[uid]);
      const next = applyReceiptAck(current, kind, messageId, messageCreatedAtMs);
      tx.set(ref, {
        conversationId,
        byRecipient: {...byRecipient, [uid]: next},
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
    });
    return {acked: true};
  },
);
