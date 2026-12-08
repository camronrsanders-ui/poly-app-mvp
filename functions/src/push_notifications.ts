import {FieldValue, getFirestore} from 'firebase-admin/firestore';
import {getMessaging} from 'firebase-admin/messaging';
import {HttpsError, onCall} from 'firebase-functions/v2/https';
import {onDocumentCreated} from 'firebase-functions/v2/firestore';
import {
  assertActiveCompliantMember,
  isActiveCompliantMember,
} from './account_compliance';
import {
  NotificationSettings,
  PushCategory,
  PushTokenRecord,
  buildCircleInvitePayload,
  buildDirectMessagePayload,
  buildGroupInvitePayload,
  buildReconnectRequestPayload,
  buildShootingStarReceivedPayload,
  evaluatePushSend,
  isCategoryEnabled,
  isPrunableTokenError,
  normalizeDevicePlatform,
  normalizeNotificationSettings,
  normalizeNotificationSettingsPatch,
  normalizePushTokenRecords,
  normalizePushTokenValue,
  removePushToken,
  upsertPushToken,
} from './push_notification_fields';

// Push notifications (checklist X7, founder direction 2026-12-08).
//
// Data layout (both collections are functions-only in Firestore
// rules; no client can read or write either directly):
//   push_notification_settings/{uid} — the member's own per-category
//                                     preferences.
//   push_tokens/{uid}                — the member's device token
//                                     records (token, platform,
//                                     updatedAtMs), capped per member.
//
// Every send in the app flows through sendPushToUser below, which
// applies the send-time gates from push_notification_fields.ts:
// emulator mode (never send), the recipient's current member
// standing, their category preference, live blocks in either
// direction, and the existence of any registered device. The wired
// event call sites (Shooting Stars, Circle invites, group invites,
// reconnection requests) call the notify* wrappers after their own
// transaction commits; 1:1 messages are client-written under rules,
// so they are wired through the notifyNewDirectMessage Firestore
// trigger instead. A push failure NEVER fails the user action that
// caused the event: every wrapper swallows its own errors.
//
// Emulator safety is mandatory and lives in exactly one place: the
// send helper checks FUNCTIONS_EMULATOR before anything else, so no
// wired path can attempt a real FCM send from the founder's home
// rig, where the whole backend runs in the emulator.

const SETTINGS_COLLECTION = 'push_notification_settings';
const TOKENS_COLLECTION = 'push_tokens';

function requireUid(auth: {uid: string} | undefined): string {
  if (!auth?.uid) throw new HttpsError('unauthenticated', 'Sign in required.');
  return auth.uid;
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
): Promise<NotificationSettings> {
  const snap = await db.collection(SETTINGS_COLLECTION).doc(uid).get();
  return normalizeNotificationSettings(snap.exists ? snap.data() : null);
}

async function readTokenRecords(
  db: FirebaseFirestore.Firestore,
  uid: string,
): Promise<PushTokenRecord[]> {
  const snap = await db.collection(TOKENS_COLLECTION).doc(uid).get();
  if (!snap.exists) return [];
  return normalizePushTokenRecords(snap.get('tokens'));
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

// ---------------------------------------------------------------------------
// Token registration callables
// ---------------------------------------------------------------------------

// Registers (or refreshes) one device token for the caller. Called by
// the client after the OS notification permission is granted — the
// callable itself never prompts anyone for anything.
export const registerPushToken = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    await assertActiveCompliantMember(db, uid);
    await enforceRateLimit(uid, 'push_token_register', 60, 60 * 60_000);

    const token = normalizePushTokenValue(request.data?.token);
    const platform = normalizeDevicePlatform(request.data?.platform);
    if (!token || !platform) {
      throw new HttpsError('invalid-argument', 'Invalid device token.');
    }

    const ref = db.collection(TOKENS_COLLECTION).doc(uid);
    const nowMs = Date.now();
    await db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      const current = normalizePushTokenRecords(
        snap.exists ? snap.get('tokens') : null,
      );
      const next = upsertPushToken(current, token, platform, nowMs);
      tx.set(ref, {
        uid,
        tokens: next,
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: false});
    });
    return {registered: true};
  },
);

// Removes one device token for the caller (sign-out). Removal is
// deliberately NOT gated on member standing: a member whose account
// state changed must still be able to stop notifications to their
// device. The callable can only ever touch the caller's own record.
export const unregisterPushToken = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    await enforceRateLimit(uid, 'push_token_unregister', 60, 60 * 60_000);

    const token = normalizePushTokenValue(request.data?.token);
    if (!token) return {removed: false};

    const ref = db.collection(TOKENS_COLLECTION).doc(uid);
    let removed = false;
    await db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      if (!snap.exists) return;
      const current = normalizePushTokenRecords(snap.get('tokens'));
      const next = removePushToken(current, token);
      removed = next.length !== current.length;
      if (next.length === 0) {
        tx.delete(ref);
      } else if (removed) {
        tx.set(ref, {
          uid,
          tokens: next,
          updatedAt: FieldValue.serverTimestamp(),
        }, {merge: false});
      }
    });
    return {removed};
  },
);

// ---------------------------------------------------------------------------
// Preference callables
// ---------------------------------------------------------------------------

export const getMyNotificationSettings = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    await assertActiveCompliantMember(db, uid);
    await enforceRateLimit(uid, 'push_settings_get', 120, 60 * 60_000);
    const settings = await readSettings(db, uid);
    return {...settings};
  },
);

export const updateMyNotificationSettings = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    await assertActiveCompliantMember(db, uid);
    await enforceRateLimit(uid, 'push_settings_update', 60, 60 * 60_000);

    let patch;
    try {
      patch = normalizeNotificationSettingsPatch(request.data ?? {});
    } catch (error) {
      throw new HttpsError(
        'invalid-argument',
        error instanceof Error ? error.message : 'Invalid settings.',
      );
    }

    const ref = db.collection(SETTINGS_COLLECTION).doc(uid);
    await ref.set(
      {...patch, updatedAt: FieldValue.serverTimestamp()},
      {merge: true},
    );
    const settings = await readSettings(db, uid);
    return {...settings};
  },
);

// ---------------------------------------------------------------------------
// The send helper — the ONLY path that talks to FCM
// ---------------------------------------------------------------------------

export interface PushSendOutcome {
  sent: number;
  skipped?: string;
}

async function sendPushToUser(
  db: FirebaseFirestore.Firestore,
  input: {
    recipientUid: string;
    category: PushCategory;
    senderUid?: string;
    title: string;
    body: string;
    data: Record<string, string>;
  },
): Promise<PushSendOutcome> {
  try {
    const recipientSnap = await db
      .collection('users')
      .doc(input.recipientUid)
      .get();
    const settings = await readSettings(db, input.recipientUid);
    const records = await readTokenRecords(db, input.recipientUid);
    const blocked = input.senderUid
      ? await blockedEitherWay(db, input.senderUid, input.recipientUid)
      : false;

    const verdict = evaluatePushSend({
      // EMULATOR SAFETY: this is the first gate the pure function
      // applies, and it is evaluated before any FCM call can exist.
      // The founder's rig runs the backend in the emulator; a wired
      // callable firing real pushes from fixture events would notify
      // real devices. In the emulator the send is logged and skipped.
      emulatorMode: process.env.FUNCTIONS_EMULATOR === 'true',
      recipientIsActiveCompliantMember: isActiveCompliantMember(recipientSnap),
      categoryEnabled: isCategoryEnabled(settings, input.category),
      blockedEitherWay: blocked,
      tokenCount: records.length,
    });
    if (!verdict.send) {
      if (verdict.reason === 'emulator') {
        console.log(
          `[push] emulator mode: skipped ${input.category} notification `
          + `to ${input.recipientUid} (${input.title})`,
        );
      }
      return {sent: 0, skipped: verdict.reason};
    }

    const tokens = records.map((record) => record.token);
    const response = await getMessaging().sendEachForMulticast({
      tokens,
      notification: {title: input.title, body: input.body},
      data: input.data,
      android: {priority: 'high'},
      apns: {payload: {aps: {sound: 'default'}}},
    });

    // Prune permanently dead tokens so later sends never fan out to
    // them again. Transient errors leave the token in place.
    const deadTokens: string[] = [];
    response.responses.forEach((result, index) => {
      if (!result.success && isPrunableTokenError(result.error?.code)) {
        deadTokens.push(tokens[index]);
      }
    });
    if (deadTokens.length > 0) {
      const ref = db.collection(TOKENS_COLLECTION).doc(input.recipientUid);
      await db.runTransaction(async (tx) => {
        const snap = await tx.get(ref);
        if (!snap.exists) return;
        let next = normalizePushTokenRecords(snap.get('tokens'));
        for (const dead of deadTokens) next = removePushToken(next, dead);
        if (next.length === 0) {
          tx.delete(ref);
        } else {
          tx.set(ref, {
            uid: input.recipientUid,
            tokens: next,
            updatedAt: FieldValue.serverTimestamp(),
          }, {merge: false});
        }
      });
    }
    return {sent: response.successCount};
  } catch (error) {
    // A push failure must never fail the user action that caused the
    // event. Log and report zero sent.
    console.error(
      `[push] send failed for ${input.category} to ${input.recipientUid}:`,
      error,
    );
    return {sent: 0, skipped: 'error'};
  }
}

async function loadSenderDisplayName(
  db: FirebaseFirestore.Firestore,
  uid: string,
): Promise<unknown> {
  const snap = await db.collection('profiles').doc(uid).get();
  return snap.exists ? snap.get('displayName') : null;
}

// ---------------------------------------------------------------------------
// Wired events. Each wrapper builds its payload through the fields
// module and delegates every gate to sendPushToUser. None of them
// throws: the event that caused the notification has already
// committed by the time these run.
// ---------------------------------------------------------------------------

export async function notifyShootingStarReceived(
  db: FirebaseFirestore.Firestore,
  input: {fromUid: string; toUid: string; starId: string},
): Promise<void> {
  try {
    const payload = buildShootingStarReceivedPayload({
      senderName: await loadSenderDisplayName(db, input.fromUid),
      starId: input.starId,
      fromUid: input.fromUid,
    });
    await sendPushToUser(db, {
      recipientUid: input.toUid,
      category: 'shootingStars',
      senderUid: input.fromUid,
      ...payload,
    });
  } catch (error) {
    console.error('[push] shooting star notification failed:', error);
  }
}

export async function notifyCircleInvite(
  db: FirebaseFirestore.Firestore,
  input: {
    inviterUid: string;
    inviteeUid: string;
    circleId: string;
    inviteId: string;
    circleName: unknown;
  },
): Promise<void> {
  try {
    const payload = buildCircleInvitePayload({
      inviterName: await loadSenderDisplayName(db, input.inviterUid),
      circleName: input.circleName,
      circleId: input.circleId,
      inviteId: input.inviteId,
    });
    await sendPushToUser(db, {
      recipientUid: input.inviteeUid,
      category: 'invitations',
      senderUid: input.inviterUid,
      ...payload,
    });
  } catch (error) {
    console.error('[push] circle invite notification failed:', error);
  }
}

export async function notifyGroupInvite(
  db: FirebaseFirestore.Firestore,
  input: {
    inviterUid: string;
    inviteeUid: string;
    groupId: string;
    inviteId: string;
    groupName: unknown;
  },
): Promise<void> {
  try {
    const payload = buildGroupInvitePayload({
      inviterName: await loadSenderDisplayName(db, input.inviterUid),
      groupName: input.groupName,
      groupId: input.groupId,
      inviteId: input.inviteId,
    });
    await sendPushToUser(db, {
      recipientUid: input.inviteeUid,
      category: 'invitations',
      senderUid: input.inviterUid,
      ...payload,
    });
  } catch (error) {
    console.error('[push] group invite notification failed:', error);
  }
}

export async function notifyReconnectRequest(
  db: FirebaseFirestore.Firestore,
  input: {fromUid: string; toUid: string},
): Promise<void> {
  try {
    const payload = buildReconnectRequestPayload({
      requesterName: await loadSenderDisplayName(db, input.fromUid),
      fromUid: input.fromUid,
    });
    await sendPushToUser(db, {
      recipientUid: input.toUid,
      category: 'invitations',
      senderUid: input.fromUid,
      ...payload,
    });
  } catch (error) {
    console.error('[push] reconnect request notification failed:', error);
  }
}

export async function notifyDirectMessage(
  db: FirebaseFirestore.Firestore,
  input: {fromUid: string; toUid: string; conversationId: string},
): Promise<void> {
  try {
    const payload = buildDirectMessagePayload({
      senderName: await loadSenderDisplayName(db, input.fromUid),
      conversationId: input.conversationId,
      fromUid: input.fromUid,
    });
    await sendPushToUser(db, {
      recipientUid: input.toUid,
      category: 'directMessages',
      senderUid: input.fromUid,
      ...payload,
    });
  } catch (error) {
    console.error('[push] direct message notification failed:', error);
  }
}

// ---------------------------------------------------------------------------
// 1:1 message trigger
// ---------------------------------------------------------------------------

// 1:1 messages are written by clients directly under Firestore rules
// (there is no send callable to hook), so new-message notifications
// ride a Firestore trigger on the messages collection. The trigger
// stays deliberately narrow: only genuine text messages from a real
// member of an active two-person conversation can notify. System
// lines (messageType 'system', senderUid 'system'), shared moments
// and plans (their own messageTypes), and unsent messages never
// notify. All send-time gates — including live blocks, which matter
// most on this asynchronous path — are applied by sendPushToUser at
// send time, not by anything recorded when the message was written.
export const notifyNewDirectMessage = onDocumentCreated(
  'messages/{messageId}',
  async (event) => {
    const snap = event.data;
    if (!snap) return;
    const data = snap.data();
    if (data.messageType !== 'text') return;
    if (data.isDeleted === true) return;
    const senderUid = String(data.senderUid ?? '');
    const conversationId = String(data.conversationId ?? '');
    if (!senderUid || senderUid === 'system' || !conversationId) return;

    const db = getFirestore();
    const conversation = await db
      .collection('conversations')
      .doc(conversationId)
      .get();
    if (!conversation.exists) return;
    if (conversation.get('active') !== true) return;
    const participantUids = conversation.get('participantUids');
    if (!Array.isArray(participantUids) || participantUids.length !== 2) {
      return;
    }
    const participants = participantUids.map((uid) => String(uid ?? ''));
    if (!participants.includes(senderUid)) return;
    const recipientUid = participants.find((uid) => uid !== senderUid) ?? '';
    if (!recipientUid) return;

    await notifyDirectMessage(db, {
      fromUid: senderUid,
      toUid: recipientUid,
      conversationId,
    });
  },
);
