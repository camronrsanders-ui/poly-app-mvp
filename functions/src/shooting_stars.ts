import {FieldValue, getFirestore} from 'firebase-admin/firestore';
import {HttpsError, onCall} from 'firebase-functions/v2/https';
import {
  assertActiveCompliantMember,
  isActiveCompliantMember,
} from './account_compliance';
import {assertCanReceiveNewConnection} from './connection_eligibility';
import {loadCallerTierLimits} from './entitlement_limits';
import {resolveTierLimits} from './monetization_entitlements';
import {pairIdFor} from './past_connection_fields';
import {canViewOwnerProfile} from './profile_access';
import {notifyShootingStarReceived} from './push_notifications';
import {toProfileView} from './profile_view_fields';
import {
  SHOOTING_STAR_INBOX_PAGE_SIZE,
  SHOOTING_STAR_INBOX_SCAN_PAGES,
  SHOOTING_STAR_TTL_MS,
  ShootingStarData,
  effectiveShootingStarState,
  pruneSentAtMs,
  resolveShootingStarAllowance,
  shootingStarQuotaVerdict,
} from './shooting_star_fields';

// Shooting Stars callables (checklist D8/D9).
//
// A shooting star is the app's like / super-like: the sender spends
// their star (the quota NUMBER resolves in ONE place — the tier-limits
// table behind resolveTierLimits in monetization_entitlements.ts,
// adapted by resolveShootingStarAllowance in shooting_star_fields.ts),
// the recipient reviews the sender's
// profile and chooses Connect or Pass. Accept forms the connection
// through the EXISTING match machinery: the same like documents and the
// same match document likeProfile creates, plus the conversation in the
// fresh-session shape respondToReconnect (§5b) established. There is no
// parallel connection path.
//
// Every callable that touches a pair FIRST checks the block surface: a
// current block in either direction OR any pair_block_history record
// closes every star route for the pair forever (§5b.6). Refusals on that
// surface use one generic copy so nothing reveals whether a block
// exists. A star is not a relationship claim (§2D): it never appears on
// planets or in the orbit and is visible only to its two parties.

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

function starFromData(
  data: FirebaseFirestore.DocumentData | undefined,
): ShootingStarData | null {
  if (!data) return null;
  const fromUid = String(data.fromUid ?? '');
  const toUid = String(data.toUid ?? '');
  if (!fromUid || !toUid || fromUid === toUid) return null;
  const status = data.status;
  if (status !== 'pending' && status !== 'accepted' && status !== 'declined') {
    return null;
  }
  return {
    fromUid,
    toUid,
    status,
    createdAtMs:
      Number(data.createdAtMs ?? 0) || timestampMillis(data.createdAt) || 0,
    expiresAtMs: Number(data.expiresAtMs ?? 0),
    respondedAtMs:
      data.respondedAtMs == null ? null : Number(data.respondedAtMs),
  };
}

function starFromSnap(
  snap: FirebaseFirestore.DocumentSnapshot,
): ShootingStarData | null {
  return snap.exists ? starFromData(snap.data()) : null;
}

export const sendShootingStar = onCall(
  {enforceAppCheck: true, maxInstances: 25},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    const toUid = requireTargetUid(request.data?.toUid, uid);
    await Promise.all([
      assertActive(uid),
      enforceRateLimit(uid, 'shooting_star_send'),
    ]);
    const nowMs = Date.now();
    const pair = pairId(uid, toUid);

    const callerUserRef = db.collection('users').doc(uid);
    const targetUserRef = db.collection('users').doc(toUid);
    const targetProfileRef = db.collection('profiles').doc(toUid);
    const blockForwardRef = db.collection('blocks').doc(`${uid}_${toUid}`);
    const blockReverseRef = db.collection('blocks').doc(`${toUid}_${uid}`);
    const historyRef = db.collection('pair_block_history').doc(pair);
    const matchRef = db.collection('matches').doc(pair);
    const starRef = db.collection('shooting_stars').doc(pair);
    const quotaRef = db.collection('shooting_star_senders').doc(uid);
    const billingRef = db.collection('_billing_entitlements').doc(uid);
    const ownPassRef = db.collection('profile_passes').doc(`${uid}_${toUid}`);
    const reversePassRef = db
      .collection('profile_passes')
      .doc(`${toUid}_${uid}`);

    const outcome = await db.runTransaction(async (tx) => {
      const [
        callerUser,
        targetUser,
        targetProfile,
        blockForward,
        blockReverse,
        history,
        match,
        starSnap,
        quotaSnap,
        billingSnap,
        ownPass,
        reversePass,
      ] = await Promise.all([
        tx.get(callerUserRef),
        tx.get(targetUserRef),
        tx.get(targetProfileRef),
        tx.get(blockForwardRef),
        tx.get(blockReverseRef),
        tx.get(historyRef),
        tx.get(matchRef),
        tx.get(starRef),
        tx.get(quotaRef),
        tx.get(billingRef),
        tx.get(ownPassRef),
        tx.get(reversePassRef),
      ]);

      // The star quota resolves through the ONE tier-limits source
      // (resolveTierLimits, X6): the free tier's shootingStarsPerWeek
      // is 1. A star send is governed by this weekly quota alone — it
      // never consumes a Discover decision; that counter is charged
      // by passes and interests only.
      const allowance = resolveShootingStarAllowance(
        resolveTierLimits(billingSnap.data(), nowMs).limits,
      );

      // The block surface closes the pair first, with one generic
      // refusal. A past pass by the target closes it the same way: a
      // star must never reach someone who has passed the sender, and
      // the refusal must not reveal that either.
      if (blockForward.exists || blockReverse.exists || history.exists) {
        throw notAvailable();
      }
      if (reversePass.exists) {
        throw notAvailable();
      }
      if (!isActiveCompliantMember(callerUser)) {
        throw new HttpsError(
          'permission-denied',
          'Complete adult access before connecting.',
        );
      }
      if (!isActiveCompliantMember(targetUser)) {
        throw new HttpsError('permission-denied', 'Interaction unavailable.');
      }
      // Hidden profiles cannot be starred: the same gate likeProfile
      // applies to new connections (public + open to connections).
      assertCanReceiveNewConnection(targetProfile);

      if (match.exists) {
        if (match.get('active') === true) {
          throw new HttpsError(
            'failed-precondition',
            'You are already connected with this person.',
          );
        }
        // An ended connection is Past Connections' route (§5b), never a
        // star's — a star must not bypass a decline or a cooldown.
        throw notAvailable();
      }

      const existingStar = starFromSnap(starSnap);
      if (existingStar) {
        const state = effectiveShootingStarState(existingStar, nowMs);
        if (state === 'pending') {
          throw new HttpsError(
            'failed-precondition',
            'A shooting star is already on its way to this person.',
          );
        }
        if (state === 'accepted') {
          throw new HttpsError(
            'failed-precondition',
            'You are already connected with this person.',
          );
        }
        // A declined or expired star may be replaced by a fresh send;
        // the quota below is still charged for it.
      }

      // The quota counts SENDS inside the rolling window and is never
      // refunded — not by a decline, not by an expiry. The sender
      // document is read and written inside this transaction, so
      // concurrent sends cannot both slip past the limit.
      const sentAtMs = quotaSnap.exists
        ? (quotaSnap.get('sentAtMs') as unknown)
        : null;
      const sentList = Array.isArray(sentAtMs)
        ? sentAtMs.map((value: unknown) => Number(value))
        : [];
      const verdict = shootingStarQuotaVerdict(sentList, allowance, nowMs);
      if (!verdict.allowed) {
        throw new HttpsError(
          'resource-exhausted',
          'You have already sent your free shooting star for now.',
          {nextFreeStarAtMs: verdict.nextFreeStarAtMs},
        );
      }

      // Sending interest supersedes the sender's own earlier pass on
      // this profile, mirroring likeProfile.
      if (ownPass.exists) tx.delete(ownPassRef);

      const expiresAtMs = nowMs + SHOOTING_STAR_TTL_MS;
      tx.set(
        starRef,
        {
          starId: pair,
          fromUid: uid,
          toUid,
          participantUids: [uid, toUid].sort(),
          status: 'pending',
          createdAt: FieldValue.serverTimestamp(),
          createdAtMs: nowMs,
          expiresAtMs,
          respondedAtMs: null,
        },
        {merge: false},
      );
      const nextSentList = [
        ...pruneSentAtMs(sentList, allowance.windowMs, nowMs),
        nowMs,
      ];
      tx.set(
        quotaRef,
        {
          uid,
          sentAtMs: nextSentList,
          updatedAt: FieldValue.serverTimestamp(),
        },
        {merge: false},
      );
      const after = shootingStarQuotaVerdict(nextSentList, allowance, nowMs);
      return {expiresAtMs, nextFreeStarAtMs: after.nextFreeStarAtMs};
    });

    // The star has committed; tell the recipient (X7). The notify
    // wrapper applies every send-time gate itself and never throws,
    // so a push failure cannot fail the send that already succeeded.
    await notifyShootingStarReceived(db, {fromUid: uid, toUid, starId: pair});

    return {
      sent: true,
      expiresAtMs: outcome.expiresAtMs,
      nextFreeStarAtMs: outcome.nextFreeStarAtMs,
    };
  },
);

export const respondToShootingStar = onCall(
  {enforceAppCheck: true, maxInstances: 25},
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
      enforceRateLimit(uid, 'shooting_star_respond'),
    ]);
    const nowMs = Date.now();
    const pair = pairId(uid, otherUid);
    const starRef = db.collection('shooting_stars').doc(pair);
    const matchRef = db.collection('matches').doc(pair);
    const conversationRef = db.collection('conversations').doc(pair);
    const blockForwardRef = db.collection('blocks').doc(`${uid}_${otherUid}`);
    const blockReverseRef = db.collection('blocks').doc(`${otherUid}_${uid}`);
    const historyRef = db.collection('pair_block_history').doc(pair);

    if (!accept) {
      // BEGIN DECLINE BRANCH — silent by design (the §5b.5 rule): a
      // decline writes ONLY the star document. No notification, no
      // message, no event of any kind; the sender learns only from
      // their own sent-star state on their next list call.
      await db.runTransaction(async (tx) => {
        const [starSnap, blockForward, blockReverse, history] =
          await Promise.all([
            tx.get(starRef),
            tx.get(blockForwardRef),
            tx.get(blockReverseRef),
            tx.get(historyRef),
          ]);
        if (blockForward.exists || blockReverse.exists || history.exists) {
          throw notAvailable();
        }
        const star = starFromSnap(starSnap);
        if (
          !star ||
          star.toUid !== uid ||
          star.fromUid !== otherUid ||
          effectiveShootingStarState(star, nowMs) !== 'pending'
        ) {
          throw new HttpsError(
            'failed-precondition',
            'There is no waiting shooting star from this person.',
          );
        }
        tx.set(
          starRef,
          {status: 'declined', respondedAtMs: nowMs},
          {merge: true},
        );
      });
      return {responded: true, accepted: false, connected: false};
      // END DECLINE BRANCH
    }

    await db.runTransaction(async (tx) => {
      const [
        starSnap,
        match,
        conversation,
        blockForward,
        blockReverse,
        history,
        otherUser,
      ] = await Promise.all([
        tx.get(starRef),
        tx.get(matchRef),
        tx.get(conversationRef),
        tx.get(blockForwardRef),
        tx.get(blockReverseRef),
        tx.get(historyRef),
        tx.get(db.collection('users').doc(otherUid)),
      ]);
      if (blockForward.exists || blockReverse.exists || history.exists) {
        throw notAvailable();
      }
      const star = starFromSnap(starSnap);

      // Idempotent accept: the connection already exists (a duplicate
      // response, or the pair connected through mutual likes while the
      // star was in flight). Exactly one connection and one
      // conversation already stand; the star simply records the answer.
      if (match.exists && match.get('active') === true) {
        if (star && star.fromUid === otherUid && star.toUid === uid) {
          tx.set(
            starRef,
            {status: 'accepted', respondedAtMs: nowMs},
            {merge: true},
          );
        }
        return;
      }
      if (match.exists) {
        // An ended connection is Past Connections' route (§5b).
        throw notAvailable();
      }
      if (
        !star ||
        star.toUid !== uid ||
        star.fromUid !== otherUid ||
        effectiveShootingStarState(star, nowMs) !== 'pending'
      ) {
        throw new HttpsError(
          'failed-precondition',
          'There is no waiting shooting star from this person.',
        );
      }
      if (!isActiveCompliantMember(otherUser)) {
        throw new HttpsError('permission-denied', 'Interaction unavailable.');
      }

      // The connection forms through the existing match machinery: the
      // same like documents and match document likeProfile creates.
      // The star stands as the sender's expressed interest; accepting
      // writes the recipient's like back, and the mutual pair matches.
      const senderLikeRef = db.collection('likes').doc(`${otherUid}_${uid}`);
      const recipientLikeRef = db.collection('likes').doc(`${uid}_${otherUid}`);
      tx.set(
        senderLikeRef,
        {
          likeId: senderLikeRef.id,
          fromUid: otherUid,
          toUid: uid,
          createdAt: FieldValue.serverTimestamp(),
        },
        {merge: false},
      );
      tx.set(
        recipientLikeRef,
        {
          likeId: recipientLikeRef.id,
          fromUid: uid,
          toUid: otherUid,
          createdAt: FieldValue.serverTimestamp(),
        },
        {merge: false},
      );
      // A pass by either party on the other is superseded by the
      // connection, mirroring likeProfile's pass cleanup.
      tx.delete(db.collection('profile_passes').doc(`${otherUid}_${uid}`));
      tx.delete(db.collection('profile_passes').doc(`${uid}_${otherUid}`));

      const [userAUid, userBUid] = [uid, otherUid].sort();
      tx.create(matchRef, {
        matchId: pair,
        userAUid,
        userBUid,
        createdAt: FieldValue.serverTimestamp(),
        active: true,
      });

      // The conversation opens as a fresh, empty session — the shape
      // respondToReconnect (§5b) established: sessionStartedAt is what
      // makes it present as new, and the client renders only messages
      // at/after it. A first connection writes no system line (the
      // likeProfile path has none).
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

      tx.set(
        starRef,
        {status: 'accepted', respondedAtMs: nowMs},
        {merge: true},
      );
    });

    return {responded: true, accepted: true, connected: true};
  },
);

export const listMyShootingStars = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    await Promise.all([
      assertActive(uid),
      enforceRateLimit(uid, 'shooting_stars_list', 60, 60_000),
    ]);
    const nowMs = Date.now();
    const callerTier = await loadCallerTierLimits(db, uid);
    const allowance = resolveShootingStarAllowance(callerTier.limits);

    const [sentSnapshot, quotaSnap] = await Promise.all([
      db
        .collection('shooting_stars')
        .where('fromUid', '==', uid)
        .orderBy('createdAt', 'desc')
        .limit(50)
        .get(),
      db.collection('shooting_star_senders').doc(uid).get(),
    ]);

    interface StarRow {
      pair: string;
      otherUid: string;
      star: ShootingStarData;
    }
    // Received inbox: scan stored-pending stars in pages so answered
    // stars can never crowd a still-pending star out of the result,
    // and keep scanning past pages whose rows all filter out below
    // (expired, pair-closed, hidden sender). Bounded by the named
    // page size and page count in shooting_star_fields.
    const receivedRows: StarRow[] = [];
    let inboxCursor: FirebaseFirestore.QueryDocumentSnapshot | undefined;
    for (let page = 0; page < SHOOTING_STAR_INBOX_SCAN_PAGES; page += 1) {
      let receivedQuery = db
        .collection('shooting_stars')
        .where('toUid', '==', uid)
        .where('status', '==', 'pending')
        .orderBy('createdAt', 'desc')
        .limit(SHOOTING_STAR_INBOX_PAGE_SIZE);
      if (inboxCursor) {
        receivedQuery = receivedQuery.startAfter(inboxCursor);
      }
      const pageSnap = await receivedQuery.get();
      if (pageSnap.empty) break;
      inboxCursor = pageSnap.docs[pageSnap.docs.length - 1];
      for (const doc of pageSnap.docs) {
        const star = starFromData(doc.data());
        if (!star || star.toUid !== uid) continue;
        if (effectiveShootingStarState(star, nowMs) !== 'pending') continue;
        receivedRows.push({pair: doc.id, otherUid: star.fromUid, star});
      }
      if (pageSnap.size < SHOOTING_STAR_INBOX_PAGE_SIZE) break;
    }
    const sentRows: StarRow[] = [];
    for (const doc of sentSnapshot.docs) {
      const star = starFromData(doc.data());
      if (!star || star.fromUid !== uid) continue;
      sentRows.push({pair: doc.id, otherUid: star.toUid, star});
    }

    const allRows = [...receivedRows, ...sentRows];
    const allOtherUids = [...new Set(allRows.map((row) => row.otherUid))];
    const allPairs = [...new Set(allRows.map((row) => row.pair))];
    const [users, profiles, blockSnaps, historySnaps, matchSnaps, myPassSnaps] =
      await Promise.all([
        allOtherUids.length
          ? db.getAll(
              ...allOtherUids.map((otherUid) =>
                db.collection('users').doc(otherUid),
              ),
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
        allPairs.length
          ? db.getAll(
              ...allPairs.map((pair) => db.collection('matches').doc(pair)),
            )
          : Promise.resolve([] as FirebaseFirestore.DocumentSnapshot[]),
        receivedRows.length
          ? db.getAll(
              ...receivedRows.map((row) =>
                db.collection('profile_passes').doc(`${uid}_${row.otherUid}`),
              ),
            )
          : Promise.resolve([] as FirebaseFirestore.DocumentSnapshot[]),
      ]);

    const userById = new Map(users.map((snap) => [snap.id, snap]));
    const profileById = new Map(profiles.map((snap) => [snap.id, snap]));
    const historyPairs = new Set(
      historySnaps.filter((snap) => snap.exists).map((snap) => snap.id),
    );
    const blockedPairs = new Set<string>();
    for (const snap of blockSnaps) {
      if (!snap.exists) continue;
      const blockerUid = String(snap.get('blockerUid') ?? '');
      const blockedUid = String(snap.get('blockedUid') ?? '');
      if (blockerUid && blockedUid) {
        blockedPairs.add(pairId(blockerUid, blockedUid));
      }
    }
    const pairClosed = (pair: string): boolean =>
      blockedPairs.has(pair) || historyPairs.has(pair);
    const matchByPair = new Map(matchSnaps.map((snap) => [snap.id, snap]));
    const passedByMe = new Set(
      myPassSnaps.filter((snap) => snap.exists).map((snap) => snap.id),
    );

    const received: Array<Record<string, unknown>> = [];
    for (const row of receivedRows) {
      if (pairClosed(row.pair)) continue;
      // A star from someone I have passed never surfaces to me.
      if (passedByMe.has(`${uid}_${row.otherUid}`)) continue;
      const senderUser = userById.get(row.otherUid);
      if (!senderUser || !isActiveCompliantMember(senderUser)) continue;
      const match = matchByPair.get(row.pair);
      if (match?.exists && match.get('active') === true) continue;
      const profile = profileById.get(row.otherUid);
      if (!profile?.exists) continue;
      // The sender's CURRENT visibility authorizes this projection:
      // a sender who has hidden their profile (or gone matches_only
      // without a match) since sending must not surface here, exactly
      // as profile_access rules every other profile read. The star
      // itself is untouched — it resurfaces if they go public again.
      let senderViewable = false;
      try {
        senderViewable = await canViewOwnerProfile(db, uid, row.otherUid);
      } catch {
        senderViewable = false;
      }
      if (!senderViewable) continue;
      received.push({
        fromUid: row.otherUid,
        displayName: displayNameFromProfile(profile),
        createdAtMs: row.star.createdAtMs,
        expiresAtMs: row.star.expiresAtMs,
        profile: toProfileView(row.otherUid, profile.data()!),
      });
    }
    received.sort(
      (a, b) => Number(b.createdAtMs ?? 0) - Number(a.createdAtMs ?? 0),
    );

    const sent: Array<Record<string, unknown>> = [];
    for (const row of sentRows) {
      if (pairClosed(row.pair)) continue;
      const match = matchByPair.get(row.pair);
      const connected = match?.exists && match.get('active') === true;
      sent.push({
        toUid: row.otherUid,
        displayName: displayNameFromProfile(profileById.get(row.otherUid)),
        state: connected
          ? 'connected'
          : effectiveShootingStarState(row.star, nowMs),
        createdAtMs: row.star.createdAtMs,
        expiresAtMs: row.star.expiresAtMs,
      });
    }
    sent.sort((a, b) => Number(b.createdAtMs ?? 0) - Number(a.createdAtMs ?? 0));

    const sentAtMsRaw = quotaSnap.exists ? quotaSnap.get('sentAtMs') : null;
    const sentList = Array.isArray(sentAtMsRaw)
      ? sentAtMsRaw.map((value: unknown) => Number(value))
      : [];
    const verdict = shootingStarQuotaVerdict(sentList, allowance, nowMs);

    return {
      received,
      sent,
      quota: {
        limit: allowance.limit,
        windowMs: allowance.windowMs,
        sentInWindow: verdict.sentInWindow,
        nextFreeStarAtMs: verdict.nextFreeStarAtMs,
      },
    };
  },
);
