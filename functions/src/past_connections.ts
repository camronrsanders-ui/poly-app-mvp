import {FieldValue, getFirestore} from 'firebase-admin/firestore';
import {HttpsError, onCall} from 'firebase-functions/v2/https';
import {
  assertActiveCompliantMember,
  isActiveCompliantMember,
} from './account_compliance';
import {
  DeclineRecord,
  EndedConnectionData,
  FarewellNoteData,
  MAX_PENDING_OUTGOING_REQUESTS,
  PASSED_RETENTION_LIMIT,
  applyDecline,
  applyForget,
  applySendRequest,
  canRespondToReconnect,
  canSendRequest,
  countPendingOutgoing,
  effectivePendingRequest,
  emptyEndedConnection,
  isWithinPassedRetention,
  pairIdFor,
  requestStateFor,
} from './past_connection_fields';
import {notifyReconnectRequest} from './push_notifications';

// Past Connections callables (spec §5b, checklist P5/P9/S4).
//
// Every callable that touches a pair FIRST checks the block surface: a
// current block in either direction OR any pair_block_history record
// closes every §5b route for the pair forever (§5b.6). Nothing in any
// response reveals whether a block exists — refusals use one generic
// copy, and list rows for blocked pairs are simply absent.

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

function pairId(a: string, b: string): string {
  return pairIdFor(a, b);
}

function timestampMillis(value: unknown): number | null {
  const candidate = value as {toMillis?: () => number} | null | undefined;
  return candidate?.toMillis?.() ?? null;
}

async function assertActive(uid: string): Promise<void> {
  await assertActiveCompliantMember(getFirestore(), uid);
}

async function enforceRateLimit(
  uid: string,
  action: string,
  max = 20,
  windowMs = 60_000,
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
      throw new HttpsError(
        'resource-exhausted',
        'Please wait a moment and try again.',
      );
    }
    tx.update(ref, {
      count: count + 1,
      updatedAt: FieldValue.serverTimestamp(),
    });
  });
}

const NOT_AVAILABLE = 'This is not available.';

function notAvailable(): HttpsError {
  return new HttpsError('permission-denied', NOT_AVAILABLE);
}

function displayNameFromProfile(
  profile: FirebaseFirestore.DocumentSnapshot | undefined,
): string {
  const raw = profile?.exists ? profile.get('displayName') : null;
  return typeof raw === 'string' && raw.trim()
    ? raw.trim().slice(0, 80)
    : 'Member';
}

function overlayFromData(
  data: FirebaseFirestore.DocumentData | undefined,
): EndedConnectionData | null {
  if (!data) return null;
  const participantUids = Array.isArray(data.participantUids)
    ? data.participantUids.map((value: unknown) => String(value))
    : [];
  if (participantUids.length !== 2) return null;
  const rawNote = data.note;
  let note: FarewellNoteData | null = null;
  if (rawNote && typeof rawNote === 'object' && !Array.isArray(rawNote)) {
    note = {
      text: String(rawNote.text ?? ''),
      fromUid: String(rawNote.fromUid ?? ''),
      atMs: Number(rawNote.atMs ?? 0),
    };
  }
  const rawPending = data.pendingRequest;
  let pendingRequest = null;
  if (
    rawPending &&
    typeof rawPending === 'object' &&
    !Array.isArray(rawPending)
  ) {
    pendingRequest = {
      fromUid: String(rawPending.fromUid ?? ''),
      createdAtMs: Number(rawPending.createdAtMs ?? 0),
      expiresAtMs: Number(rawPending.expiresAtMs ?? 0),
    };
  }
  const declines: Record<string, DeclineRecord> = {};
  const rawDeclines = data.declines;
  if (rawDeclines && typeof rawDeclines === 'object' && !Array.isArray(rawDeclines)) {
    for (const [declineUid, rawRecord] of Object.entries(
      rawDeclines as Record<string, unknown>,
    )) {
      if (!rawRecord || typeof rawRecord !== 'object' || Array.isArray(rawRecord)) {
        continue;
      }
      const record = rawRecord as Record<string, unknown>;
      declines[declineUid] = {
        count: Number(record.count ?? 0),
        lastAtMs: Number(record.lastAtMs ?? 0),
        cooldownUntilMs: Number(record.cooldownUntilMs ?? 0),
      };
    }
  }
  const forgottenBy: Record<string, boolean> = {};
  const rawForgotten = data.forgottenBy;
  if (rawForgotten && typeof rawForgotten === 'object' && !Array.isArray(rawForgotten)) {
    for (const [forgotUid, value] of Object.entries(
      rawForgotten as Record<string, unknown>,
    )) {
      if (value === true) forgottenBy[forgotUid] = true;
    }
  }
  return {
    participantUids,
    endedAtMs: Number(data.endedAtMs ?? 0),
    endedByUid: String(data.endedByUid ?? ''),
    note,
    pendingRequest,
    declines,
    routeClosed: data.routeClosed === true,
    forgottenBy,
  };
}

function overlayFromSnap(
  snap: FirebaseFirestore.DocumentSnapshot,
): EndedConnectionData | null {
  return snap.exists ? overlayFromData(snap.data()) : null;
}

// Derives a fresh overlay from the match document for pairs that ended
// before this feature existed (the overlay is created lazily on first
// mutation; reads derive the same shape without writing).
function overlayDerivedFromMatch(
  match: FirebaseFirestore.DocumentSnapshot,
  pair: string,
): EndedConnectionData {
  const participants = pair.split('_');
  const derived = emptyEndedConnection(
    participants,
    timestampMillis(match.get('endedAt')) ?? 0,
    String(match.get('endedByUid') ?? ''),
  );
  return derived;
}

function assertEndedMatch(
  match: FirebaseFirestore.DocumentSnapshot,
  uid: string,
): void {
  if (
    !match.exists ||
    (match.get('userAUid') !== uid && match.get('userBUid') !== uid)
  ) {
    throw new HttpsError('not-found', 'Connection not found.');
  }
  if (match.get('active') === true || match.get('endedReason') !== 'unmatched') {
    throw new HttpsError(
      'failed-precondition',
      'This connection has not ended.',
    );
  }
}

export const listMyPastConnections = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    await Promise.all([
      assertActive(uid),
      enforceRateLimit(uid, 'past_connections_list', 60, 60_000),
    ]);
    const nowMs = Date.now();

    // --- Passed ------------------------------------------------------------
    const passSnapshot = await db
      .collection('profile_passes')
      .where('fromUid', '==', uid)
      .orderBy('createdAt', 'desc')
      .limit(PASSED_RETENTION_LIMIT)
      .get();

    interface PassCandidate {
      toUid: string;
      passedAtMs: number | null;
    }
    const passCandidates: PassCandidate[] = [];
    for (const doc of passSnapshot.docs) {
      if (doc.get('dismissed') === true) continue;
      const toUid = String(doc.get('toUid') ?? '').trim();
      if (!toUid || toUid === uid) continue;
      const passedAtMs = timestampMillis(doc.get('createdAt'));
      if (!isWithinPassedRetention(passedAtMs, nowMs)) continue;
      passCandidates.push({toUid, passedAtMs});
    }

    // --- Ended -------------------------------------------------------------
    const [asA, asB] = await Promise.all([
      db
        .collection('matches')
        .where('userAUid', '==', uid)
        .where('active', '==', false)
        .limit(100)
        .get(),
      db
        .collection('matches')
        .where('userBUid', '==', uid)
        .where('active', '==', false)
        .limit(100)
        .get(),
    ]);
    interface EndedCandidate {
      pair: string;
      otherUid: string;
      match: FirebaseFirestore.QueryDocumentSnapshot;
    }
    const endedCandidates: EndedCandidate[] = [];
    const seenPairs = new Set<string>();
    for (const match of [...asA.docs, ...asB.docs]) {
      if (match.get('active') === true) continue;
      if (match.get('endedReason') !== 'unmatched') continue;
      const data = match.data();
      const otherUid =
        data.userAUid === uid
          ? String(data.userBUid ?? '')
          : String(data.userAUid ?? '');
      if (!otherUid || otherUid === uid || seenPairs.has(match.id)) continue;
      seenPairs.add(match.id);
      endedCandidates.push({pair: match.id, otherUid, match});
    }

    // --- Batched pair surface reads ---------------------------------------
    const allOtherUids = [
      ...new Set([
        ...passCandidates.map((candidate) => candidate.toUid),
        ...endedCandidates.map((candidate) => candidate.otherUid),
      ]),
    ];
    const allPairs = [
      ...new Set([
        ...passCandidates.map((candidate) => pairId(uid, candidate.toUid)),
        ...endedCandidates.map((candidate) => candidate.pair),
      ]),
    ];
    const [users, profiles, overlays, blockSnaps, historySnaps, pairMatches] =
      await Promise.all([
        allOtherUids.length
          ? db.getAll(
              ...allOtherUids.map((otherUid) => db.collection('users').doc(otherUid)),
            )
          : Promise.resolve([] as FirebaseFirestore.DocumentSnapshot[]),
        allOtherUids.length
          ? db.getAll(
              ...allOtherUids.map((otherUid) =>
                db.collection('profiles').doc(otherUid),
              ),
            )
          : Promise.resolve([] as FirebaseFirestore.DocumentSnapshot[]),
        allPairs.length
          ? db.getAll(
              ...allPairs.map((pair) =>
                db.collection('ended_connections').doc(pair),
              ),
            )
          : Promise.resolve([] as FirebaseFirestore.DocumentSnapshot[]),
        allPairs.length
          ? db.getAll(
              ...allPairs.flatMap((pair) => {
                const [first, second] = pair.split('_');
                return [
                  db.collection('blocks').doc(`${first}_${second}`),
                  db.collection('blocks').doc(`${second}_${first}`),
                ];
              }),
            )
          : Promise.resolve([] as FirebaseFirestore.DocumentSnapshot[]),
        allPairs.length
          ? db.getAll(
              ...allPairs.map((pair) =>
                db.collection('pair_block_history').doc(pair),
              ),
            )
          : Promise.resolve([] as FirebaseFirestore.DocumentSnapshot[]),
        passCandidates.length
          ? db.getAll(
              ...passCandidates.map((candidate) =>
                db.collection('matches').doc(pairId(uid, candidate.toUid)),
              ),
            )
          : Promise.resolve([] as FirebaseFirestore.DocumentSnapshot[]),
      ]);

    const userById = new Map(users.map((snap) => [snap.id, snap]));
    const profileById = new Map(profiles.map((snap) => [snap.id, snap]));
    const overlayByPair = new Map(
      overlays.map((snap) => [snap.id, overlayFromSnap(snap)]),
    );
    const historyPairs = new Set(
      historySnaps.filter((snap) => snap.exists).map((snap) => snap.id),
    );
    const blockedPairs = new Set<string>();
    for (const snap of blockSnaps) {
      if (!snap.exists) continue;
      const blockerUid = String(snap.get('blockerUid') ?? '');
      const blockedUid = String(snap.get('blockedUid') ?? '');
      if (blockerUid && blockedUid) blockedPairs.add(pairId(blockerUid, blockedUid));
    }
    const pairClosed = (pair: string): boolean =>
      blockedPairs.has(pair) || historyPairs.has(pair);
    const matchByPair = new Map(pairMatches.map((snap) => [snap.id, snap]));

    const passed: Array<{uid: string; displayName: string; passedAtMs: number}> =
      [];
    for (const candidate of passCandidates) {
      const pair = pairId(uid, candidate.toUid);
      if (pairClosed(pair)) continue;
      const user = userById.get(candidate.toUid);
      if (!user || !isActiveCompliantMember(user)) continue;
      const match = matchByPair.get(pair);
      if (match?.exists && match.get('active') === true) continue;
      passed.push({
        uid: candidate.toUid,
        displayName: displayNameFromProfile(profileById.get(candidate.toUid)),
        passedAtMs: candidate.passedAtMs ?? 0,
      });
    }
    passed.sort((a, b) => b.passedAtMs - a.passedAtMs);

    const ended: Array<Record<string, unknown>> = [];
    let pendingIncomingCount = 0;
    for (const candidate of endedCandidates) {
      if (pairClosed(candidate.pair)) continue;
      const user = userById.get(candidate.otherUid);
      if (!user || !isActiveCompliantMember(user)) continue;
      const overlay =
        overlayByPair.get(candidate.pair) ??
        overlayDerivedFromMatch(candidate.match, candidate.pair);
      // My own forget removes my row. The other party's forget does NOT
      // remove my row — it only blocks sending (mapped below without
      // leaking their forget).
      if (overlay.forgottenBy[uid]) continue;
      const pending = effectivePendingRequest(overlay, nowMs);
      if (pending && pending.fromUid !== uid) pendingIncomingCount += 1;
      const otherForgot = overlay.forgottenBy[candidate.otherUid] === true;
      const verdict = canSendRequest(overlay, uid, nowMs);
      const canRequest = verdict.ok && !otherForgot;
      let requestState = requestStateFor(overlay, uid, nowMs);
      if (otherForgot && requestState !== 'pending_incoming') {
        requestState = 'none';
      }
      const decline = overlay.declines[uid];
      const cooldownUntilMs =
        decline && decline.cooldownUntilMs > nowMs
          ? decline.cooldownUntilMs
          : null;
      ended.push({
        uid: candidate.otherUid,
        displayName: displayNameFromProfile(
          profileById.get(candidate.otherUid),
        ),
        endedAtMs: overlay.endedAtMs,
        endedByMe: overlay.endedByUid === uid,
        note: overlay.note
          ? {
              text: overlay.note.text,
              fromUid: overlay.note.fromUid,
              mine: overlay.note.fromUid === uid,
            }
          : null,
        requestState,
        cooldownUntilMs,
        canRequest,
      });
    }
    ended.sort(
      (a, b) => Number(b.endedAtMs ?? 0) - Number(a.endedAtMs ?? 0),
    );

    return {passed, ended, pendingIncomingCount};
  },
);

export const returnPassedProfile = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    const toUid = requireTargetUid(request.data?.toUid, uid);
    await Promise.all([
      assertActive(uid),
      enforceRateLimit(uid, 'past_pass_return'),
    ]);
    // Returning a pass deletes the caller's own pass document. This is
    // deliberately NOT gated on the pair's block surface: if they have
    // passed/blocked/deleted in the meantime the normal rules apply and
    // the row simply resolves silently (spec §5b.4) — the delete is the
    // cleanup either way.
    await db.collection('profile_passes').doc(`${uid}_${toUid}`).delete();
    return {returned: true};
  },
);

export const dismissPassedProfile = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    const toUid = requireTargetUid(request.data?.toUid, uid);
    await Promise.all([
      assertActive(uid),
      enforceRateLimit(uid, 'past_pass_dismiss'),
    ]);
    const passRef = db.collection('profile_passes').doc(`${uid}_${toUid}`);
    const pass = await passRef.get();
    if (pass.exists) {
      await passRef.set({dismissed: true}, {merge: true});
    }
    return {dismissed: true};
  },
);

export const requestReconnect = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    const otherUid = requireTargetUid(request.data?.otherUid, uid);
    await Promise.all([
      assertActive(uid),
      enforceRateLimit(uid, 'past_reconnect_request'),
    ]);
    const nowMs = Date.now();
    const pair = pairId(uid, otherUid);

    // The 5-pending-outgoing cap spans all of the caller's pairs. It is
    // counted once here as a fast fail, and RE-counted inside the
    // per-pair transaction below (all reads before the write). The
    // in-transaction re-count closes the common case — when both
    // pairs' overlays already exist, a concurrent send's write
    // conflicts and the loser's retry re-reads the winner's pending
    // request and is refused at the cap. It is NOT a hard guarantee:
    // a query read inside a Firestore transaction does not lock
    // against phantom inserts, so a brand-new overlay created
    // concurrently (a pair with no overlay document yet) can still
    // slip past the cap. Closing that last hole would need a
    // per-caller counter document; the cap logic here is unchanged.
    const outgoingQuery = db
      .collection('ended_connections')
      .where('participantUids', 'array-contains', uid)
      .limit(200);
    const capError = () =>
      new HttpsError(
        'failed-precondition',
        'You already have 5 reconnection requests waiting. ' +
          'Wait for an answer or for one to expire before sending another.',
      );
    const outgoingSnapshot = await outgoingQuery.get();
    const outgoingCount = countPendingOutgoing(
      outgoingSnapshot.docs.map((doc) => overlayFromData(doc.data())),
      uid,
      nowMs,
    );
    if (outgoingCount >= MAX_PENDING_OUTGOING_REQUESTS) {
      throw capError();
    }

    const matchRef = db.collection('matches').doc(pair);
    const overlayRef = db.collection('ended_connections').doc(pair);
    const blockForwardRef = db.collection('blocks').doc(`${uid}_${otherUid}`);
    const blockReverseRef = db.collection('blocks').doc(`${otherUid}_${uid}`);
    const historyRef = db.collection('pair_block_history').doc(pair);

    await db.runTransaction(async (tx) => {
      const outgoingTxSnapshot = await tx.get(outgoingQuery);
      const outgoingTxCount = countPendingOutgoing(
        outgoingTxSnapshot.docs.map((doc) => overlayFromData(doc.data())),
        uid,
        nowMs,
      );
      if (outgoingTxCount >= MAX_PENDING_OUTGOING_REQUESTS) {
        throw capError();
      }
      const [match, overlaySnap, blockForward, blockReverse, history] =
        await Promise.all([
          tx.get(matchRef),
          tx.get(overlayRef),
          tx.get(blockForwardRef),
          tx.get(blockReverseRef),
          tx.get(historyRef),
        ]);
      if (blockForward.exists || blockReverse.exists || history.exists) {
        throw notAvailable();
      }
      assertEndedMatch(match, uid);
      const overlay =
        overlayFromSnap(overlaySnap) ??
        overlayDerivedFromMatch(match, pair);
      const verdict = canSendRequest(overlay, uid, nowMs);
      if (!verdict.ok) {
        if (verdict.reason === 'route_closed') {
          throw new HttpsError(
            'failed-precondition',
            'This reconnection route is closed.',
          );
        }
        if (verdict.reason === 'cooldown') {
          throw new HttpsError(
            'failed-precondition',
            'You can send another request after the cooldown date shown ' +
              'on this connection.',
          );
        }
        if (verdict.reason === 'pending_exists') {
          throw new HttpsError(
            'failed-precondition',
            'A reconnection request is already waiting for this connection.',
          );
        }
        throw new HttpsError(
          'failed-precondition',
          'Reconnecting is not available for this connection.',
        );
      }
      const updated = applySendRequest(overlay, uid, nowMs);
      tx.set(overlayRef, {...updated});
    });

    // The request has committed; tell the other person (X7). The
    // notify wrapper applies every send-time gate itself and never
    // throws, so a push failure cannot fail the request. (A DECLINE
    // stays silent, per §5b: respondToReconnect never notifies.)
    await notifyReconnectRequest(db, {fromUid: uid, toUid: otherUid});

    return {requested: true};
  },
);

export const respondToReconnect = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    const otherUid = requireTargetUid(request.data?.otherUid, uid);
    const accept = request.data?.accept;
    if (typeof accept !== 'boolean') {
      throw new HttpsError('invalid-argument', 'Invalid response.');
    }
    await Promise.all([
      assertActive(uid),
      enforceRateLimit(uid, 'past_reconnect_respond'),
    ]);
    const nowMs = Date.now();
    const pair = pairId(uid, otherUid);
    const matchRef = db.collection('matches').doc(pair);
    const overlayRef = db.collection('ended_connections').doc(pair);
    const conversationRef = db.collection('conversations').doc(pair);
    const blockForwardRef = db.collection('blocks').doc(`${uid}_${otherUid}`);
    const blockReverseRef = db.collection('blocks').doc(`${otherUid}_${uid}`);
    const historyRef = db.collection('pair_block_history').doc(pair);

    if (!accept) {
      // BEGIN DECLINE BRANCH — quiet by design (spec §5b.5): a decline
      // writes ONLY the overlay document. Nothing else is written
      // anywhere; the sender learns only from their own next list call.
      await db.runTransaction(async (tx) => {
        const [overlaySnap, blockForward, blockReverse, history] =
          await Promise.all([
            tx.get(overlayRef),
            tx.get(blockForwardRef),
            tx.get(blockReverseRef),
            tx.get(historyRef),
          ]);
        if (blockForward.exists || blockReverse.exists || history.exists) {
          throw notAvailable();
        }
        const overlay = overlayFromSnap(overlaySnap);
        // A forget by either participant defeats the response (the
        // same generic error as a missing request, so the forget
        // itself never leaks to the sender).
        if (!overlay || !canRespondToReconnect(overlay, otherUid, nowMs).ok) {
          throw new HttpsError(
            'failed-precondition',
            'There is no waiting request for this connection.',
          );
        }
        const updated = applyDecline(overlay, otherUid, nowMs);
        tx.set(overlayRef, {...updated});
      });
      return {responded: true, accepted: false};
      // END DECLINE BRANCH
    }

    await db.runTransaction(async (tx) => {
      const [match, overlaySnap, conversation, blockForward, blockReverse, history] =
        await Promise.all([
          tx.get(matchRef),
          tx.get(overlayRef),
          tx.get(conversationRef),
          tx.get(blockForwardRef),
          tx.get(blockReverseRef),
          tx.get(historyRef),
        ]);
      if (blockForward.exists || blockReverse.exists || history.exists) {
        throw notAvailable();
      }
      const overlay = overlayFromSnap(overlaySnap);
      // A forget by either participant defeats acceptance: the
      // sender's forget withdrew the request, and the recipient's
      // own forget closed this connection for them. No match
      // reactivation may happen past a forget. The error is the
      // same generic one as a missing request, so nothing leaks.
      if (!canRespondToReconnect(overlay, otherUid, nowMs).ok) {
        throw new HttpsError(
          'failed-precondition',
          'There is no waiting request for this connection.',
        );
      }
      assertEndedMatch(match, uid);

      tx.set(
        matchRef,
        {
          active: true,
          endedAt: FieldValue.delete(),
          endedByUid: FieldValue.delete(),
          endedReason: FieldValue.delete(),
        },
        {merge: true},
      );

      const participantUids = [uid, otherUid].sort();
      if (!conversation.exists) {
        tx.create(conversationRef, {
          conversationId: pair,
          participantUids,
          createdAt: FieldValue.serverTimestamp(),
          lastMessageAt: FieldValue.serverTimestamp(),
          sessionStartedAt: FieldValue.serverTimestamp(),
          active: true,
        });
      } else {
        tx.set(
          conversationRef,
          {
            active: true,
            participantUids,
            createdAt: FieldValue.serverTimestamp(),
            lastMessageAt: FieldValue.serverTimestamp(),
            sessionStartedAt: FieldValue.serverTimestamp(),
            lastMessageId: FieldValue.delete(),
            lastMessageText: FieldValue.delete(),
            endedAt: FieldValue.delete(),
            endedReason: FieldValue.delete(),
          },
          {merge: true},
        );
      }

      // Fresh start: the overlay is deleted on acceptance, so if the
      // pair ends again it begins with a clean §5b state.
      tx.delete(overlayRef);
    });

    // One system line opens the new session. Old messages are NOT
    // deleted (moderation integrity); the conversation's new
    // sessionStartedAt is what makes it present as new and empty —
    // the client renders only messages at/after sessionStartedAt, and
    // this system message is the first of them.
    const systemMessageRef = db.collection('messages').doc();
    await systemMessageRef.set({
      conversationId: pair,
      senderUid: 'system',
      text: 'You reconnected.',
      messageType: 'system',
      createdAt: FieldValue.serverTimestamp(),
      readBy: [],
      isDeleted: false,
    });

    return {responded: true, accepted: true};
  },
);

export const dismissEndedConnection = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    const otherUid = requireTargetUid(request.data?.otherUid, uid);
    await Promise.all([
      assertActive(uid),
      enforceRateLimit(uid, 'past_ended_dismiss'),
    ]);
    const pair = pairId(uid, otherUid);
    const matchRef = db.collection('matches').doc(pair);
    const overlayRef = db.collection('ended_connections').doc(pair);
    const blockForwardRef = db.collection('blocks').doc(`${uid}_${otherUid}`);
    const blockReverseRef = db.collection('blocks').doc(`${otherUid}_${uid}`);
    const historyRef = db.collection('pair_block_history').doc(pair);

    await db.runTransaction(async (tx) => {
      const [match, overlaySnap, blockForward, blockReverse, history] =
        await Promise.all([
          tx.get(matchRef),
          tx.get(overlayRef),
          tx.get(blockForwardRef),
          tx.get(blockReverseRef),
          tx.get(historyRef),
        ]);
      if (blockForward.exists || blockReverse.exists || history.exists) {
        throw notAvailable();
      }
      assertEndedMatch(match, uid);
      const overlay =
        overlayFromSnap(overlaySnap) ??
        overlayDerivedFromMatch(match, pair);
      // Forgetting also clears any pending request the forgetter is
      // involved in (as sender or recipient), so it can no longer be
      // accepted and reactivate the match.
      tx.set(overlayRef, {...applyForget(overlay, uid)});
    });

    return {forgotten: true};
  },
);
