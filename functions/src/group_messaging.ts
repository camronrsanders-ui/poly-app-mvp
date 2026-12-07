// Circle conversations (Cycle 4 ticket C4-10, spec §5c.1).
//
// One conversation per Circle, governed entirely by Circle membership:
// join the Circle and you are in its conversation; leave and you lose
// access on the very next call (checked server-side every time, never
// cached). Group messages live in the backend-only group_messages
// collection and Circle conversation metadata in circle_conversations;
// clients reach both only through these callables. The audited 1:1
// conversations/messages paths are untouched.
//
// Pure rules (text policy, blocked-pair filtering, join-forward
// history, view shaping) live in group_messaging_fields.ts.

import {
  FieldValue,
  Timestamp,
  getFirestore,
} from 'firebase-admin/firestore';

import {HttpsError, onCall} from 'firebase-functions/v2/https';

import {assertActiveCompliantMember} from './account_compliance';

import {
  GROUP_MESSAGES_MAX_PAGE,
  blockedUidsForViewer,
  filterBlockedMembers,
  filterBlockedMessages,
  filterMessagesFromJoinForward,
  groupMessagePreview,
  membershipJoinedAtMs,
  normalizeGroupMessageText,
  timestampToMs,
  toCircleConversationListItem,
  toGroupMemberView,
  toGroupMessageView,
  type GroupMemberView,
  type GroupMessageView,
} from './group_messaging_fields';

function requireUid(auth: {uid: string} | undefined): string {
  if (!auth?.uid) {
    throw new HttpsError('unauthenticated', 'Sign in required.');
  }
  return auth.uid;
}

function requireId(raw: unknown, label: string): string {
  const value = String(raw ?? '').trim();
  if (!value || value.length > 128 || !/^[A-Za-z0-9:_-]+$/.test(value)) {
    throw new HttpsError('invalid-argument', `Invalid ${label}.`);
  }
  return value;
}

function membershipId(circleId: string, uid: string): string {
  return `${circleId}_${uid}`;
}

async function consumeRateLimit(
  uid: string,
  action: string,
  maximum: number,
  windowMs: number,
): Promise<void> {
  const db = getFirestore();
  const ref = db.collection('_rate_limits').doc(`group_${action}_${uid}`);
  const now = Date.now();
  await db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    const windowStartMs = Number(snap.get('windowStartMs') ?? 0);
    const count = Number(snap.get('count') ?? 0);
    if (!snap.exists || now - windowStartMs >= windowMs) {
      tx.set(ref, {
        uid,
        action: `group_${action}`,
        windowStartMs: now,
        count: 1,
        updatedAt: FieldValue.serverTimestamp(),
      });
      return;
    }
    if (count >= maximum) {
      throw new HttpsError(
        'resource-exhausted',
        'Too many requests. Try again later.',
      );
    }
    tx.set(
      ref,
      {count: count + 1, updatedAt: FieldValue.serverTimestamp()},
      {merge: true},
    );
  });
}

interface CircleConversationContext {
  circleName: string;
  joinedAtMs: number;
  memberUids: string[];
  memberRoles: Map<string, string>;
  blockedUids: Set<string>;
}

// Loads the caller's active Circle membership, the Circle itself, the
// active member roster, and the caller's blocked set within that
// roster. Membership is the source of truth and is re-read on every
// call: a departed member fails here immediately.
async function loadCircleConversationContext(
  uid: string,
  circleId: string,
): Promise<CircleConversationContext> {
  const db = getFirestore();

  const [membershipSnap, circleSnap] = await Promise.all([
    db
      .collection('circle_memberships')
      .doc(membershipId(circleId, uid))
      .get(),
    db.collection('circles').doc(circleId).get(),
  ]);

  if (!circleSnap.exists) {
    throw new HttpsError('not-found', 'Circle not found.');
  }

  // Flagged founder-reversible default: an archived Circle's
  // conversation is closed.
  if (circleSnap.get('status') !== 'active') {
    throw new HttpsError(
      'failed-precondition',
      'This Circle is archived, so its conversation is closed.',
    );
  }

  if (
    !membershipSnap.exists ||
    membershipSnap.get('status') !== 'active' ||
    membershipSnap.get('circleId') !== circleId ||
    membershipSnap.get('uid') !== uid
  ) {
    throw new HttpsError(
      'permission-denied',
      'Only active Circle members can use this conversation.',
    );
  }

  const membershipsSnap = await db
    .collection('circle_memberships')
    .where('circleId', '==', circleId)
    .limit(500)
    .get();

  const memberUids: string[] = [];
  const memberRoles = new Map<string, string>();
  for (const doc of membershipsSnap.docs) {
    if (doc.get('status') !== 'active') continue;
    const memberUid = String(doc.get('uid') ?? '');
    if (!memberUid || memberRoles.has(memberUid)) continue;
    memberUids.push(memberUid);
    memberRoles.set(memberUid, String(doc.get('role') ?? 'member'));
  }

  const blockRefs = memberUids
    .filter((memberUid) => memberUid !== uid)
    .flatMap((memberUid) => [
      db.collection('blocks').doc(`${uid}_${memberUid}`),
      db.collection('blocks').doc(`${memberUid}_${uid}`),
    ]);
  const blockSnaps =
    blockRefs.length > 0 ? await db.getAll(...blockRefs) : [];
  const blockedUids = blockedUidsForViewer(
    uid,
    blockSnaps
      .filter((snap) => snap.exists)
      .map((snap) => ({
        blockerUid: snap.get('blockerUid'),
        blockedUid: snap.get('blockedUid'),
      })),
  );

  return {
    circleName: String(circleSnap.get('name') ?? ''),
    joinedAtMs: membershipJoinedAtMs(membershipSnap.data()),
    memberUids,
    memberRoles,
    blockedUids,
  };
}

export const listMyGroupConversations = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const uid = requireUid(request.auth);
    const db = getFirestore();
    await assertActiveCompliantMember(db, uid);
    await consumeRateLimit(uid, 'list_conversations', 60, 60_000);

    const membershipsSnap = await db
      .collection('circle_memberships')
      .where('uid', '==', uid)
      .limit(200)
      .get();

    const circleIds: string[] = [];
    for (const doc of membershipsSnap.docs) {
      if (doc.get('status') !== 'active') continue;
      const circleId = String(doc.get('circleId') ?? '');
      if (circleId && !circleIds.includes(circleId)) {
        circleIds.push(circleId);
      }
    }

    if (circleIds.length === 0) {
      return {conversations: [], groupInvites: []};
    }

    const [circleSnaps, metadataSnaps] = await Promise.all([
      db.getAll(...circleIds.map((id) => db.collection('circles').doc(id))),
      db.getAll(
        ...circleIds.map((id) =>
          db.collection('circle_conversations').doc(id),
        ),
      ),
    ]);

    const conversations = circleIds
      .map((circleId, index) => {
        const circle = circleSnaps[index];
        // Archived Circles have closed conversations; they do not
        // appear in the conversation list.
        if (!circle.exists || circle.get('status') !== 'active') {
          return null;
        }
        const metadata = metadataSnaps[index];
        return toCircleConversationListItem({
          circleId,
          circleName: circle.get('name'),
          memberCount: circle.get('memberCount'),
          lastMessageAtMs: metadata.exists
            ? timestampToMs(metadata.get('lastMessageAt'))
            : 0,
          lastMessagePreview: metadata.exists
            ? metadata.get('lastMessagePreview')
            : '',
        });
      })
      .filter((item) => item !== null)
      .sort((a, b) => b.lastMessageAtMs - a.lastMessageAtMs);

    // PR 2 extends this same callable with free-form group chats and
    // pending group invites; the field ships now so the client shape
    // never changes.
    return {conversations, groupInvites: []};
  },
);

export const listCircleConversationMessages = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const uid = requireUid(request.auth);
    const db = getFirestore();
    await assertActiveCompliantMember(db, uid);
    await consumeRateLimit(uid, 'list_circle_messages', 60, 60_000);

    const data = (request.data ?? {}) as Record<string, unknown>;
    const circleId = requireId(data['circleId'], 'Circle id');

    const rawLimit = Number(data['limit'] ?? GROUP_MESSAGES_MAX_PAGE);
    const limit = Math.min(
      GROUP_MESSAGES_MAX_PAGE,
      Math.max(1, Number.isFinite(rawLimit) ? Math.floor(rawLimit) : 50),
    );
    const beforeMs = Number(data['beforeMs'] ?? 0);

    const context = await loadCircleConversationContext(uid, circleId);

    let query = db
      .collection('group_messages')
      .where('conversationId', '==', circleId)
      .orderBy('createdAt', 'desc');
    if (beforeMs > 0) {
      query = query.where(
        'createdAt',
        '<',
        Timestamp.fromMillis(beforeMs),
      );
    }
    const messagesSnap = await query.limit(limit + 1).get();
    const hasMore = messagesSnap.docs.length > limit;

    const views: GroupMessageView[] = messagesSnap.docs
      .slice(0, limit)
      .map((doc) => toGroupMessageView(doc.id, doc.data()))
      .filter((view) => view.senderUid !== '');
    // Join-forward first, then blocked-pair filtering; the departed
    // sender's messages remain visible to remaining members.
    const visible = filterBlockedMessages(
      filterMessagesFromJoinForward(views, context.joinedAtMs),
      context.blockedUids,
    );
    visible.sort((a, b) => a.createdAtMs - b.createdAtMs);

    const profileSnaps =
      context.memberUids.length > 0
        ? await db.getAll(
            ...context.memberUids.map((memberUid) =>
              db.collection('profiles').doc(memberUid),
            ),
          )
        : [];
    const profileById = new Map(
      profileSnaps.map((snap) => [snap.id, snap.data()]),
    );
    const members: GroupMemberView[] = filterBlockedMembers(
      context.memberUids.map((memberUid) =>
        toGroupMemberView(
          memberUid,
          profileById.get(memberUid),
          context.memberRoles.get(memberUid),
        ),
      ),
      uid,
      context.blockedUids,
    );

    return {
      circleId,
      circleName: context.circleName,
      messages: visible,
      members,
      hasMore,
    };
  },
);

export const sendCircleConversationMessage = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const uid = requireUid(request.auth);
    const db = getFirestore();
    await assertActiveCompliantMember(db, uid);
    await consumeRateLimit(uid, 'send_circle_message', 60, 60_000);

    const data = (request.data ?? {}) as Record<string, unknown>;
    const circleId = requireId(data['circleId'], 'Circle id');

    let text: string;
    try {
      text = normalizeGroupMessageText(data['text']);
    } catch (error) {
      throw new HttpsError(
        'invalid-argument',
        error instanceof Error ? error.message : 'Invalid message.',
      );
    }

    // Membership (and the archived-Circle close) is enforced on every
    // send, so leaving the Circle ends sending immediately.
    await loadCircleConversationContext(uid, circleId);

    const messageRef = db.collection('group_messages').doc();
    const metadataRef = db.collection('circle_conversations').doc(circleId);
    const batch = db.batch();
    batch.set(messageRef, {
      conversationId: circleId,
      conversationKind: 'circle',
      senderUid: uid,
      text,
      createdAt: FieldValue.serverTimestamp(),
      isDeleted: false,
      messageType: 'text',
    });
    batch.set(
      metadataRef,
      {
        circleId,
        lastMessageAt: FieldValue.serverTimestamp(),
        lastMessageId: messageRef.id,
        lastMessagePreview: groupMessagePreview(text),
        updatedAt: FieldValue.serverTimestamp(),
      },
      {merge: true},
    );
    await batch.commit();

    return {messageId: messageRef.id, createdAtMs: Date.now()};
  },
);
