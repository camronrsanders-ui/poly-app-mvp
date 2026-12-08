import {FieldValue, getFirestore} from 'firebase-admin/firestore';
import {HttpsError, onCall} from 'firebase-functions/v2/https';
import {assertActiveCompliantMember} from './account_compliance';
import {checkInDocIdForConversation} from './connection_check_in_fields';
import {normalizeFarewellNote} from './past_connection_fields';

const allowedReportReasons = new Set([
  'harassment',
  'threats_violence',
  'child_safety',
  'sexual_content',
  'fake_profile',
  'hate_speech',
  'misrepresentation',
  'spam',
  'nonconsensual_content',
  'other',
]);
const allowedReportContentTypes = new Set(['account', 'profile', 'message']);

function requireUid(auth: {uid: string} | undefined): string {
  if (!auth?.uid) throw new HttpsError('unauthenticated', 'Sign in required.');
  return auth.uid;
}

function requireTargetUid(raw: unknown, currentUid: string): string {
  const uid = String(raw ?? '').trim();
  if (!uid || uid.length > 128 || uid === currentUid) {
    throw new HttpsError('invalid-argument', 'Invalid target user.');
  }
  return uid;
}

function requireOptionalReference(raw: unknown, label: string): string {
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

async function assertActive(uid: string): Promise<void> {
  await assertActiveCompliantMember(getFirestore(), uid);
}

async function enforceRateLimit(uid: string, action: string, max = 20, windowMs = 60_000): Promise<void> {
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

async function revokePrivateAccessBetween(a: string, b: string, reason: string): Promise<void> {
  const db = getFirestore();
  const [grantsAB, grantsBA, requestsAB, requestsBA] = await Promise.all([
    db.collection('private_media_grants').where('ownerUid', '==', a).where('recipientUid', '==', b).get(),
    db.collection('private_media_grants').where('ownerUid', '==', b).where('recipientUid', '==', a).get(),
    db.collection('private_media_requests').where('requesterUid', '==', a).where('recipientUid', '==', b).get(),
    db.collection('private_media_requests').where('requesterUid', '==', b).where('recipientUid', '==', a).get(),
  ]);

  const writer = db.bulkWriter();
  for (const doc of [...grantsAB.docs, ...grantsBA.docs]) {
    writer.set(doc.ref, {
      active: false,
      revokedAt: FieldValue.serverTimestamp(),
      revokedReason: reason,
    }, {merge: true});
  }
  for (const doc of [...requestsAB.docs, ...requestsBA.docs]) {
    writer.set(doc.ref, {
      status: 'cancelled',
      cancelledAt: FieldValue.serverTimestamp(),
      cancelledReason: reason,
    }, {merge: true});
  }
  await writer.close();
}

async function validateReportedContent(
  db: FirebaseFirestore.Firestore,
  reporterUid: string,
  reportedUid: string,
  contentType: string,
  rawContentId: unknown,
  rawConversationId: unknown,
): Promise<{contentId?: string; conversationId?: string}> {
  if (contentType === 'account') return {};

  if (contentType === 'profile') {
    const contentId = rawContentId == null
      ? reportedUid
      : requireOptionalReference(rawContentId, 'profile reference');
    if (contentId !== reportedUid) {
      throw new HttpsError('invalid-argument', 'Profile report does not match the reported account.');
    }
    const profile = await db.collection('profiles').doc(reportedUid).get();
    if (!profile.exists) throw new HttpsError('not-found', 'Reported profile was not found.');
    return {contentId};
  }

  const contentId = requireOptionalReference(rawContentId, 'message reference');
  const conversationId = requireOptionalReference(rawConversationId, 'conversation reference');
  const [message, conversation] = await Promise.all([
    db.collection('messages').doc(contentId).get(),
    db.collection('conversations').doc(conversationId).get(),
  ]);
  if (!message.exists || !conversation.exists) {
    throw new HttpsError('not-found', 'Reported message was not found.');
  }
  if (String(message.get('conversationId') ?? '') !== conversationId) {
    throw new HttpsError('permission-denied', 'Reported message context is invalid.');
  }
  if (String(message.get('senderUid') ?? '') !== reportedUid) {
    throw new HttpsError('permission-denied', 'Reported message was not sent by that account.');
  }
  const participants = conversation.get('participantUids');
  if (!Array.isArray(participants)
      || !participants.includes(reporterUid)
      || !participants.includes(reportedUid)) {
    throw new HttpsError('permission-denied', 'You cannot report this message.');
  }

  return {contentId, conversationId};
}

export const submitReport = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const reporterUid = requireUid(request.auth);
    const reportedUid = requireTargetUid(request.data?.reportedUid, reporterUid);
    const reason = String(request.data?.reason ?? '').trim();
    const details = String(request.data?.details ?? '').trim();
    const contentType = String(request.data?.contentType ?? 'account').trim();

    if (!allowedReportReasons.has(reason)) {
      throw new HttpsError('invalid-argument', 'Invalid report reason.');
    }
    if (!allowedReportContentTypes.has(contentType)) {
      throw new HttpsError('invalid-argument', 'Invalid report content type.');
    }
    if (details.length > 2000) {
      throw new HttpsError('invalid-argument', 'Report details are too long.');
    }

    await Promise.all([
      assertActive(reporterUid),
      enforceRateLimit(reporterUid, 'report', 8, 60 * 60_000),
    ]);

    const target = await db.collection('users').doc(reportedUid).get();
    if (!target.exists) throw new HttpsError('not-found', 'Reported account was not found.');

    const content = await validateReportedContent(
      db,
      reporterUid,
      reportedUid,
      contentType,
      request.data?.contentId,
      request.data?.conversationId,
    );

    const ref = db.collection('reports').doc();
    await ref.set({
      reportId: ref.id,
      reporterUid,
      reportedUid,
      reason,
      details,
      contentType,
      ...(content.contentId ? {contentId: content.contentId} : {}),
      ...(content.conversationId ? {conversationId: content.conversationId} : {}),
      createdAt: FieldValue.serverTimestamp(),
      status: 'open',
    });

    return {submitted: true, reportId: ref.id};
  },
);

export const blockUser = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const blockerUid = requireUid(request.auth);
    const blockedUid = requireTargetUid(request.data?.blockedUid, blockerUid);
    await Promise.all([assertActive(blockerUid), enforceRateLimit(blockerUid, 'block')]);

    const blockRef = db.collection('blocks').doc(`${blockerUid}_${blockedUid}`);
    const pair = pairId(blockerUid, blockedUid);
    const matchRef = db.collection('matches').doc(pair);
    const conversationRef = db.collection('conversations').doc(pair);
    const checkInRef = db.collection('connection_check_ins')
      .doc(checkInDocIdForConversation(pair));
    const outgoingLikeRef = db.collection('likes').doc(`${blockerUid}_${blockedUid}`);
    const incomingLikeRef = db.collection('likes').doc(`${blockedUid}_${blockerUid}`);
    const blockHistoryRef = db.collection('pair_block_history').doc(pair);
    const endedConnectionRef = db.collection('ended_connections').doc(pair);
    const outgoingPassRef = db.collection('profile_passes')
      .doc(`${blockerUid}_${blockedUid}`);
    const incomingPassRef = db.collection('profile_passes')
      .doc(`${blockedUid}_${blockerUid}`);

    await db.runTransaction(async (tx) => {
      const [block, match, conversation, blockHistory] = await Promise.all([
        tx.get(blockRef),
        tx.get(matchRef),
        tx.get(conversationRef),
        tx.get(blockHistoryRef),
      ]);

      if (!block.exists) {
        tx.create(blockRef, {
          blockerUid,
          blockedUid,
          createdAt: FieldValue.serverTimestamp(),
        });
      }

      // §5b.6: a block that exists OR HAS EVER EXISTED closes every §5b
      // route for the pair forever. The history record is written here
      // and is intentionally NEVER deleted — unblockUser does not touch
      // it, so unblocking restores neutrality only, never a §5b route.
      const blockNowMs = Date.now();
      if (!blockHistory.exists) {
        tx.create(blockHistoryRef, {
          participantUids: [blockerUid, blockedUid].sort(),
          firstBlockedAtMs: blockNowMs,
          lastBlockedAtMs: blockNowMs,
          blockCount: 1,
        });
      } else {
        tx.set(blockHistoryRef, {
          lastBlockedAtMs: blockNowMs,
          blockCount: Number(blockHistory.get('blockCount') ?? 0) + 1,
        }, {merge: true});
      }
      // A block purges the pair's Past Connections rows (§5b.6): the
      // overlay (with any farewell note and pending request) and both
      // directions of Pass state are deleted in this transaction.
      tx.delete(endedConnectionRef);
      tx.delete(outgoingPassRef);
      tx.delete(incomingPassRef);

      tx.delete(outgoingLikeRef);
      tx.delete(incomingLikeRef);
      // A check-in is present-tense only (Phase 2 spec §3.3): a block
      // deletes the pair's check-in doc in the same transaction that
      // closes the conversation, rather than leaving it guard-refused.
      tx.delete(checkInRef);

      if (match.exists && match.get('active') === true) {
        tx.set(matchRef, {
          active: false,
          endedAt: FieldValue.serverTimestamp(),
          endedReason: 'blocked',
        }, {merge: true});
      }

      if (conversation.exists && conversation.get('active') === true) {
        tx.set(conversationRef, {
          active: false,
          endedAt: FieldValue.serverTimestamp(),
          endedReason: 'blocked',
        }, {merge: true});
      }
    });

    await revokePrivateAccessBetween(blockerUid, blockedUid, 'blocked');
    return {blocked: true};
  },
);

export const unblockUser = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const blockerUid = requireUid(request.auth);
    const blockedUid = requireTargetUid(request.data?.blockedUid, blockerUid);
    await Promise.all([assertActive(blockerUid), enforceRateLimit(blockerUid, 'unblock')]);

    const blockRef = db.collection('blocks').doc(`${blockerUid}_${blockedUid}`);
    const block = await blockRef.get();
    if (!block.exists || block.get('blockerUid') !== blockerUid || block.get('blockedUid') !== blockedUid) {
      throw new HttpsError('not-found', 'Block not found.');
    }

    // A previous block may have persisted while its secondary private-access
    // cleanup failed. Revoke again before removing the block so an unblock can
    // never make a stale grant usable without fresh consent.
    await revokePrivateAccessBetween(blockerUid, blockedUid, 'unblocked_after_block');
    await blockRef.delete();
    return {blocked: false};
  },
);

export const listMyBlocks = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    await Promise.all([
      assertActive(uid),
      enforceRateLimit(uid, 'block_list', 60, 60_000),
    ]);

    const snapshot = await db.collection('blocks')
      .where('blockerUid', '==', uid)
      .limit(200)
      .get();
    if (snapshot.empty) return {blocks: []};

    const blockedUids = snapshot.docs
      .map((doc) => String(doc.get('blockedUid') ?? '').trim())
      .filter((blockedUid) => blockedUid.length > 0 && blockedUid !== uid);
    const uniqueUids = [...new Set(blockedUids)].slice(0, 200);
    const profileRefs = uniqueUids.map((blockedUid) => db.collection('profiles').doc(blockedUid));
    const profiles = profileRefs.length ? await db.getAll(...profileRefs) : [];
    const names = new Map(profiles.map((profile) => {
      const raw = profile.exists ? profile.get('displayName') : null;
      const displayName = typeof raw === 'string' && raw.trim()
        ? raw.trim().slice(0, 80)
        : 'Blocked member';
      return [profile.id, displayName];
    }));

    const blocks = snapshot.docs
      .map((doc) => {
        const blockedUid = String(doc.get('blockedUid') ?? '').trim();
        if (!blockedUid || blockedUid === uid) return null;
        return {
          blockedUid,
          displayName: names.get(blockedUid) ?? 'Blocked member',
          createdAtMs: timestampMillis(doc.get('createdAt')),
        };
      })
      .filter((block): block is NonNullable<typeof block> => block !== null);
    blocks.sort((a, b) => (b.createdAtMs ?? 0) - (a.createdAtMs ?? 0));
    return {blocks};
  },
);

export const endConnection = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    const otherUid = requireTargetUid(request.data?.otherUid, uid);
    // The optional farewell note is validated BEFORE the ending
    // transaction: a refused note refuses the whole end — the
    // connection must NOT end when the note cannot be sent (P9).
    let farewellNote = '';
    try {
      farewellNote = normalizeFarewellNote(request.data?.farewellNote);
    } catch (error) {
      const message = error instanceof Error
        ? error.message
        : 'Invalid farewell note.';
      throw new HttpsError('invalid-argument', message);
    }
    await Promise.all([assertActive(uid), enforceRateLimit(uid, 'unmatch')]);

    const pair = pairId(uid, otherUid);
    const matchRef = db.collection('matches').doc(pair);
    const conversationRef = db.collection('conversations').doc(pair);
    const checkInRef = db.collection('connection_check_ins')
      .doc(checkInDocIdForConversation(pair));
    const outgoingLikeRef = db.collection('likes').doc(`${uid}_${otherUid}`);
    const incomingLikeRef = db.collection('likes').doc(`${otherUid}_${uid}`);
    const endedConnectionRef = db.collection('ended_connections').doc(pair);

    await db.runTransaction(async (tx) => {
      const [match, conversation, existingOverlay] = await Promise.all([
        tx.get(matchRef),
        tx.get(conversationRef),
        tx.get(endedConnectionRef),
      ]);

      if (!match.exists || (match.get('userAUid') !== uid && match.get('userBUid') !== uid)) {
        throw new HttpsError('not-found', 'Connection not found.');
      }

      // Always clear stale reciprocal interest, but preserve the original end
      // metadata when the connection was already closed by an earlier action.
      tx.delete(outgoingLikeRef);
      tx.delete(incomingLikeRef);
      // Present-tense only (Phase 2 spec §3.3): ending the connection
      // deletes its check-in doc even when the match was already closed.
      tx.delete(checkInRef);
      if (match.get('active') !== true) return;

      tx.set(matchRef, {
        active: false,
        endedAt: FieldValue.serverTimestamp(),
        endedByUid: uid,
        endedReason: 'unmatched',
      }, {merge: true});

      // Only the call that actually transitions the match creates the
      // §5b overlay (fresh state, with the validated farewell note if
      // one was given). An already-inactive match ignores the note and
      // creates nothing, preserving the original end metadata above.
      const endedNowMs = Date.now();
      const overlayPayload = {
        participantUids: [uid, otherUid].sort(),
        endedAtMs: endedNowMs,
        endedByUid: uid,
        note: farewellNote
          ? {text: farewellNote, fromUid: uid, atMs: endedNowMs}
          : null,
        pendingRequest: null,
        declines: {},
        routeClosed: false,
        forgottenBy: {},
      };
      if (existingOverlay.exists) {
        tx.set(endedConnectionRef, overlayPayload);
      } else {
        tx.create(endedConnectionRef, overlayPayload);
      }

      if (conversation.exists && conversation.get('active') === true) {
        tx.set(conversationRef, {
          active: false,
          endedAt: FieldValue.serverTimestamp(),
          endedReason: 'unmatched',
        }, {merge: true});
      }
    });

    await revokePrivateAccessBetween(uid, otherUid, 'unmatched');
    return {ended: true};
  },
);
