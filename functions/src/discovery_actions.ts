import {FieldValue, getFirestore} from 'firebase-admin/firestore';
import {HttpsError, onCall} from 'firebase-functions/v2/https';
import {
  assertActiveCompliantMember,
  isActiveCompliantMember,
} from './account_compliance';
import {
  buildDiscoverDecisionReceipts,
  consumeDiscoverDecision,
  findDiscoverDecisionReceipt,
  parseDiscoverDecisionRequestId,
  writeDiscoverDecisionReceipt,
} from './entitlement_limits';

function requireUid(auth: {uid: string} | undefined): string {
  if (!auth?.uid) throw new HttpsError('unauthenticated', 'Sign in required.');
  return auth.uid;
}

function requireTargetUid(raw: unknown, currentUid: string): string {
  const uid = String(raw ?? '').trim();
  if (!uid || uid === currentUid || uid.length > 128 || !/^[A-Za-z0-9:_-]+$/.test(uid)) {
    throw new HttpsError('invalid-argument', 'Invalid profile.');
  }
  return uid;
}

function pairId(a: string, b: string): string {
  return [a, b].sort().join('_');
}

async function consumeRateLimit(
  db: FirebaseFirestore.Firestore,
  uid: string,
): Promise<void> {
  const action = 'pass';
  const ref = db.collection('_rate_limits').doc(`${action}_${uid}`);
  const now = Date.now();
  await db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    const start = Number(snap.get('windowStartMs') ?? 0);
    const count = Number(snap.get('count') ?? 0);
    if (!snap.exists || now - start >= 60 * 60_000) {
      tx.set(ref, {
        uid,
        action,
        windowStartMs: now,
        count: 1,
        updatedAt: FieldValue.serverTimestamp(),
      });
      return;
    }
    if (count >= 300) {
      throw new HttpsError('resource-exhausted', 'Too many Pass actions. Try again later.');
    }
    tx.set(ref, {count: count + 1, updatedAt: FieldValue.serverTimestamp()}, {merge: true});
  });
}

export const passProfile = onCall(
  {enforceAppCheck: true, maxInstances: 25},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    const toUid = requireTargetUid(request.data?.toUid, uid);
    const requestId = parseDiscoverDecisionRequestId(
      request.data?.requestId,
    );

    await assertActiveCompliantMember(db, uid);
    // Charge the caller's anti-abuse budget before inspecting the target
    // so arbitrary UID probing cannot bypass it. The product allowance
    // (D10) is NOT charged here: it is charged inside the decision
    // transaction below, atomically with the recorded Pass.
    await consumeRateLimit(db, uid);

    const callerUserRef = db.collection('users').doc(uid);
    const targetUserRef = db.collection('users').doc(toUid);
    const passRef = db.collection('profile_passes').doc(`${uid}_${toUid}`);
    const likeRef = db.collection('likes').doc(`${uid}_${toUid}`);
    const matchRef = db.collection('matches').doc(pairId(uid, toUid));
    const decisionsRef = db.collection('_discover_decisions').doc(uid);

    await db.runTransaction(async (tx) => {
      const [callerUser, targetUser, existingLike, existingPass, existingMatch, decisionsSnap] = await Promise.all([
        tx.get(callerUserRef),
        tx.get(targetUserRef),
        tx.get(likeRef),
        tx.get(passRef),
        tx.get(matchRef),
        tx.get(decisionsRef),
      ]);

      if (!isActiveCompliantMember(callerUser)) {
        throw new HttpsError('permission-denied', 'Complete adult access before using Discover.');
      }
      if (!isActiveCompliantMember(targetUser)) {
        throw new HttpsError('permission-denied', 'Profile is unavailable.');
      }
      // Passing is a discovery action, not a connection-ending action. Direct
      // calls cannot create Pass state for a current or former connection.
      if (existingMatch.exists) {
        throw new HttpsError('failed-precondition', 'This profile is not available in discovery.');
      }

      // A receipt for this exact request exists but the Pass it
      // recorded is gone — the member undid the Pass in Past
      // Connections, deleting its document. This call is a delayed
      // retry of that already-answered request, not a new decision:
      // answer from the recorded outcome and write nothing, so the
      // retry neither spends the allowance a second time nor
      // resurrects the undone Pass over whatever the member did
      // next (for example an interest recorded after the undo).
      const receipt = findDiscoverDecisionReceipt(
        decisionsSnap.get('requestReceipts'),
        requestId,
      );
      if (
        receipt !== null
        && receipt.action === 'pass'
        && receipt.toUid === toUid
        && !existingPass.exists
      ) {
        return;
      }

      // The member allowance is charged HERE — inside the decision
      // transaction, after every validation above has passed and only
      // when this Pass is not already recorded — so the debit commits
      // atomically with the decision it pays for. A Pass that fails
      // validation, targets an unavailable profile, or duplicates the
      // recorded Pass spends nothing. (PR #120 charged the allowance
      // before this transaction ran; the 2026-12-08 observer audit
      // reversed that — don't charge for what didn't happen.)
      if (!existingPass.exists) {
        await consumeDiscoverDecision(tx, db, uid);
      }

      // Like and Pass both read the opposing state before writing. Firestore
      // transaction retries therefore make concurrent explicit actions resolve
      // without leaving both documents behind; the last successful action wins.
      if (existingLike.exists) tx.delete(likeRef);
      // An already-recorded Pass is left exactly as it stands: a repeat
      // or retried Pass (same requestId, or the same decision sent
      // again) neither re-charges nor refreshes the original record.
      if (!existingPass.exists) {
        tx.set(passRef, {
          passId: passRef.id,
          fromUid: uid,
          toUid,
          createdAt: FieldValue.serverTimestamp(),
          ...(requestId !== null ? {requestId} : {}),
        }, {merge: false});
      }

      // Record this request's receipt on the counter document,
      // independently of the Pass document, so a later retry of this
      // same request is answered from the receipt even if the Pass
      // itself is undone in between. Recorded for fresh and duplicate
      // Passes alike; requests without an ID keep the existence
      // guard alone.
      if (requestId !== null) {
        const nowMs = Date.now();
        writeDiscoverDecisionReceipt(tx, db, uid, buildDiscoverDecisionReceipts(
          decisionsSnap.get('requestReceipts'),
          requestId,
          {action: 'pass', toUid, matched: false, recordedAtMs: nowMs},
          nowMs,
        ));
      }
    });

    return {passed: true};
  },
);
