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
  FieldPath,
  FieldValue,
  Timestamp,
  getFirestore,
} from 'firebase-admin/firestore';

import {HttpsError, onCall} from 'firebase-functions/v2/https';

import {assertActiveCompliantMember} from './account_compliance';
import {notifyGroupInvite} from './push_notifications';

import {
  GROUP_MESSAGES_MAX_PAGE,
  applyLeaveGroup,
  blockPairSet,
  blockedUidsForViewer,
  buildGroupChatDoc,
  buildGroupChatInviteDoc,
  filterBlockedMembers,
  filterBlockedMessages,
  filterGroupInvitesForViewer,
  filterMessagesFromJoinForward,
  groupInviteId,
  groupMemberJoinedAtMs,
  groupMessagePageCursor,
  groupMessageRawKey,
  visibleKnownSenderUids,
  groupMessageRawKeyFromMs,
  hasAnyBlockedPair,
  membershipJoinedAtMs,
  selectVisibleConversationPreview,
  normalizeGroupMessageText,
  normalizeGroupName,
  normalizeInviteeUids,
  toCircleConversationListItem,
  toGroupChatInviteView,
  toGroupConversationListItem,
  toGroupMemberView,
  toGroupMessageView,
  toPendingGroupInviteView,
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

// Loads the viewer's COMPLETE bilateral block set: every blocks doc
// where the viewer is the blocker or the blocked party (the two-query
// shape deleteMyAccount uses for its blocks sweep). The set is loaded
// independently of Circle membership on purpose: a blocked person's
// messages must stay hidden after they leave the Circle, and blocking
// someone who already left must still hide their past messages.
async function loadViewerBlockedUids(
  db: FirebaseFirestore.Firestore,
  uid: string,
): Promise<Set<string>> {
  const [outgoingSnap, incomingSnap] = await Promise.all([
    db.collection('blocks').where('blockerUid', '==', uid).get(),
    db.collection('blocks').where('blockedUid', '==', uid).get(),
  ]);
  return blockedUidsForViewer(
    uid,
    [...outgoingSnap.docs, ...incomingSnap.docs].map((doc) => ({
      blockerUid: doc.get('blockerUid'),
      blockedUid: doc.get('blockedUid'),
    })),
  );
}

function pairId(a: string, b: string): string {
  return [a, b].sort().join('_');
}

// A confirmed connection is an active matches doc for the pair —
// the same source of truth the 1:1 messaging paths use.
async function isConfirmedConnection(
  db: FirebaseFirestore.Firestore,
  a: string,
  b: string,
): Promise<boolean> {
  const match = await db.collection('matches').doc(pairId(a, b)).get();
  return match.exists && match.get('active') === true;
}

// Loads the set of blocked unordered pairs covering every pair in
// [uids]: every blocks doc where a candidate is the blocker or the
// blocked party (the same two-query shape as loadViewerBlockedUids),
// keeping only pairs whose other end is also a candidate, so the
// all-pairs check in group_messaging_fields sees a block whichever
// way it was placed.
async function loadBlockPairSetForUids(
  db: FirebaseFirestore.Firestore,
  uids: readonly string[],
): Promise<Set<string>> {
  const unique = [...new Set(uids.filter((uid) => uid))];
  if (unique.length < 2) return new Set<string>();
  const candidate = new Set(unique);
  const [outgoingSnap, incomingSnap] = await Promise.all([
    db.collection('blocks').where('blockerUid', 'in', unique).get(),
    db.collection('blocks').where('blockedUid', 'in', unique).get(),
  ]);
  return blockPairSet(
    [...outgoingSnap.docs, ...incomingSnap.docs]
      .map((doc) => ({
        blockerUid: doc.get('blockerUid'),
        blockedUid: doc.get('blockedUid'),
      }))
      .filter(
        (pair) =>
          candidate.has(String(pair.blockerUid ?? '')) &&
          candidate.has(String(pair.blockedUid ?? '')),
      ),
  );
}

interface GroupChatContext {
  groupName: string;
  creatorUid: string;
  joinedAtMs: number;
  memberUids: string[];
  blockedUids: Set<string>;
}

// Loads a group chat and proves the caller is a current member.
// Membership is re-read on every call: leaving (or being the last
// member out, which closes the group) ends access immediately.
async function loadGroupChatContext(
  uid: string,
  groupId: string,
): Promise<GroupChatContext> {
  const db = getFirestore();
  const groupSnap = await db.collection('group_chats').doc(groupId).get();
  if (!groupSnap.exists) {
    throw new HttpsError('not-found', 'Group chat not found.');
  }
  if (groupSnap.get('active') !== true) {
    throw new HttpsError(
      'failed-precondition',
      'This group chat is no longer active.',
    );
  }
  const memberUids = (groupSnap.get('memberUids') as unknown[])
    ?.map((value) => String(value ?? ''))
    .filter((value) => value) ?? [];
  if (!memberUids.includes(uid)) {
    throw new HttpsError(
      'permission-denied',
      'Only current group members can use this group chat.',
    );
  }
  const blockedUids = await loadViewerBlockedUids(db, uid);
  return {
    groupName: String(groupSnap.get('name') ?? ''),
    creatorUid: String(groupSnap.get('creatorUid') ?? ''),
    joinedAtMs: groupMemberJoinedAtMs(groupSnap.data(), uid),
    memberUids,
    blockedUids,
  };
}

// Resolves profile display names for a set of uids ('' when a
// profile or name is missing), using the same profiles collection
// the Circle member list reads.
async function loadProfileDisplayNames(
  db: FirebaseFirestore.Firestore,
  uids: readonly string[],
): Promise<Map<string, string>> {
  const unique = [...new Set(uids.filter((uid) => uid))];
  const names = new Map<string, string>();
  if (unique.length === 0) return names;
  const snaps = await db.getAll(
    ...unique.map((memberUid) => db.collection('profiles').doc(memberUid)),
  );
  for (const snap of snaps) {
    const raw =
      typeof snap.get('displayName') === 'string'
        ? snap.get('displayName').trim()
        : '';
    names.set(snap.id, raw ? raw.slice(0, 80) : '');
  }
  return names;
}

// Loads the caller's active Circle membership, the Circle itself, the
// active member roster, and the caller's complete blocked set.
// Membership is the source of truth and is re-read on every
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

  const blockedUids = await loadViewerBlockedUids(db, uid);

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
    const joinedAtMsByCircle = new Map<string, number>();
    for (const doc of membershipsSnap.docs) {
      if (doc.get('status') !== 'active') continue;
      const circleId = String(doc.get('circleId') ?? '');
      if (circleId && !joinedAtMsByCircle.has(circleId)) {
        circleIds.push(circleId);
        joinedAtMsByCircle.set(circleId, membershipJoinedAtMs(doc.data()));
      }
    }

    const blockedUids = await loadViewerBlockedUids(db, uid);

    const circleSnaps =
      circleIds.length > 0
        ? await db.getAll(
            ...circleIds.map((id) => db.collection('circles').doc(id)),
          )
        : [];

    // Previews are derived per viewer from the messages themselves,
    // never read from a shared per-Circle summary doc: a
    // message sent before the viewer joined, or by someone in the
    // viewer's blocked set, must not leak its text into this list.
    // Cost per Circle: one indexed query (conversationId + createdAt
    // desc) bounded to a page of post-join candidates; in the common
    // case the first candidate is the visible preview.
    const circleConversations = (
      await Promise.all(
        circleIds.map(async (circleId, index) => {
          const circle = circleSnaps[index];
          // Archived Circles have closed conversations; they do not
          // appear in the conversation list.
          if (!circle.exists || circle.get('status') !== 'active') {
            return null;
          }
          const joinedAtMs = joinedAtMsByCircle.get(circleId) ?? 0;
          const messagesSnap = await db
            .collection('group_messages')
            .where('conversationId', '==', circleId)
            .where(
              'createdAt',
              '>=',
              Timestamp.fromMillis(joinedAtMs),
            )
            .orderBy('createdAt', 'desc')
            .limit(GROUP_MESSAGES_MAX_PAGE)
            .get();
          const preview = selectVisibleConversationPreview(
            messagesSnap.docs
              .map((doc) => toGroupMessageView(doc.id, doc.data()))
              .filter((view) => view.senderUid !== ''),
            joinedAtMs,
            blockedUids,
          );
          return toCircleConversationListItem({
            circleId,
            circleName: circle.get('name'),
            memberCount: circle.get('memberCount'),
            lastMessageAtMs: preview.lastMessageAtMs,
            lastMessagePreview: preview.lastMessagePreview,
          });
        }),
      )
    )
      .filter((item) => item !== null);

    // Free-form group chats (C4-11): the caller's active groups,
    // with the preview derived per viewer exactly like Circles —
    // from the messages themselves, inside the member's own
    // join-forward window and outside their complete blocked set.
    // Nothing visible to this member yields an empty preview and a
    // zero timestamp.
    const groupsSnap = await db
      .collection('group_chats')
      .where('memberUids', 'array-contains', uid)
      .limit(200)
      .get();
    const groupConversations = await Promise.all(
      groupsSnap.docs
        .filter((doc) => doc.get('active') === true)
        .map(async (doc) => {
          const groupId = doc.id;
          const joinedAtMs = groupMemberJoinedAtMs(doc.data(), uid);
          const memberUids = (doc.get('memberUids') as unknown[])
            ?.map((value) => String(value ?? ''))
            .filter((value) => value) ?? [];
          const messagesSnap = await db
            .collection('group_messages')
            .where('conversationId', '==', groupId)
            .where(
              'createdAt',
              '>=',
              Timestamp.fromMillis(joinedAtMs),
            )
            .orderBy('createdAt', 'desc')
            .limit(GROUP_MESSAGES_MAX_PAGE)
            .get();
          const preview = selectVisibleConversationPreview(
            messagesSnap.docs
              .map((messageDoc) =>
                toGroupMessageView(messageDoc.id, messageDoc.data()),
              )
              .filter((view) => view.senderUid !== ''),
            joinedAtMs,
            blockedUids,
          );
          return toGroupConversationListItem({
            groupId,
            groupName: doc.get('name'),
            memberCount: memberUids.length,
            lastMessageAtMs: preview.lastMessageAtMs,
            lastMessagePreview: preview.lastMessagePreview,
          });
        }),
    );

    const conversations = [...circleConversations, ...groupConversations]
      .sort((a, b) => b.lastMessageAtMs - a.lastMessageAtMs);

    // The caller's pending group invites. A declined invite never
    // appears here: declining gives the person zero visibility of
    // the group, so only pending invites are shaped for the invitee.
    const invitesSnap = await db
      .collection('group_chat_invites')
      .where('inviteeUid', '==', uid)
      .limit(200)
      .get();
    // Block-filter BEFORE shaping: if the inviter and the invitee
    // have blocked each other (either direction) since the invite
    // was sent, the pair is mutually invisible, so neither the
    // group name nor the inviter's display name may surface here.
    const pendingInviteViews = filterGroupInvitesForViewer(
      invitesSnap.docs
        .filter((doc) => doc.get('status') === 'pending')
        .map((doc) => toGroupChatInviteView(doc.id, doc.data())),
      blockedUids,
    );
    const inviteGroupIds = [
      ...new Set(pendingInviteViews.map((view) => view.groupId)),
    ].filter((groupId) => groupId);
    const inviteGroupSnaps =
      inviteGroupIds.length > 0
        ? await db.getAll(
            ...inviteGroupIds.map((id) =>
              db.collection('group_chats').doc(id),
            ),
          )
        : [];
    const inviteGroupById = new Map(
      inviteGroupSnaps.map((snap) => [snap.id, snap]),
    );
    const inviterNames = await loadProfileDisplayNames(
      db,
      pendingInviteViews.map((view) => view.inviterUid),
    );
    const groupInvites = pendingInviteViews
      .filter((view) => {
        const group = inviteGroupById.get(view.groupId);
        return group?.exists === true && group.get('active') === true;
      })
      .map((view) => {
        const group = inviteGroupById.get(view.groupId);
        return toPendingGroupInviteView({
          inviteId: view.inviteId,
          groupId: view.groupId,
          groupName: group?.get('name'),
          inviterDisplayName: inviterNames.get(view.inviterUid),
          createdAtMs: view.createdAtMs,
        });
      })
      .sort((a, b) => b.createdAtMs - a.createdAtMs);

    return {conversations, groupInvites};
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
    const beforeId = String(data['beforeId'] ?? '');
    const knownSenderUids = Array.isArray(data['knownSenderUids'])
      ? (data['knownSenderUids'] as unknown[])
      : null;
    const beforeSecRaw = data['beforeSec'];
    const beforeSec =
      typeof beforeSecRaw === 'number' && Number.isFinite(beforeSecRaw)
        ? Math.floor(beforeSecRaw)
        : null;
    const beforeNanosRaw = Number(data['beforeNanos'] ?? 0);
    const beforeNanos = Number.isFinite(beforeNanosRaw)
      ? Math.min(999999999, Math.max(0, Math.floor(beforeNanosRaw)))
      : 0;

    const context = await loadCircleConversationContext(uid, circleId);
    // Server-authoritative revalidation for the client's retained
    // history: which of the senders it already holds are still
    // visible to this viewer under the current blocked set.
    const visibleSenderUids =
      knownSenderUids && knownSenderUids.length > 0
        ? visibleKnownSenderUids(knownSenderUids, context.blockedUids)
        : undefined;

    let query = db
      .collection('group_messages')
      .where('conversationId', '==', circleId)
      .orderBy('createdAt', 'desc')
      .orderBy(FieldPath.documentId(), 'desc');
    if (beforeSec !== null && beforeId !== '') {
      // Cursor v2: resume strictly after the exact raw document the
      // previous page ended on, at full timestamp precision
      // (seconds + nanoseconds + id), so messages that share a
      // millisecond — or a whole timestamp — are never skipped or
      // repeated across pages.
      query = query.startAfter(
        new Timestamp(beforeSec, beforeNanos),
        beforeId,
      );
    } else if (beforeMs > 0 && beforeId !== '') {
      // Legacy millisecond cursor (pre-v2 clients): same resume
      // shape, at millisecond precision.
      query = query.startAfter(Timestamp.fromMillis(beforeMs), beforeId);
    } else if (beforeMs > 0) {
      query = query.where(
        'createdAt',
        '<',
        Timestamp.fromMillis(beforeMs),
      );
    }
    const messagesSnap = await query.limit(limit + 1).get();
    const hasMore = messagesSnap.docs.length > limit;
    const pageDocs = messagesSnap.docs.slice(0, limit);
    const rawViews: GroupMessageView[] = pageDocs.map((doc) =>
      toGroupMessageView(doc.id, doc.data()),
    );
    // The next-page cursor comes from the RAW page's last document
    // (see groupMessagePageCursor): a page whose messages all
    // filter out still advances it, and the continuation carries
    // the document's full-precision sort key (seconds + nanoseconds
    // + id), never the truncated display millisecond.
    const lastDoc = pageDocs[pageDocs.length - 1];
    const lastRawView = rawViews[rawViews.length - 1];
    const lastRawKey = lastDoc
      ? (groupMessageRawKey(lastDoc.id, lastDoc.data()) ??
        (lastRawView
          ? groupMessageRawKeyFromMs(
              lastRawView.messageId,
              lastRawView.createdAtMs,
            )
          : null))
      : null;
    const {nextBeforeMs, nextBeforeSec, nextBeforeNanos, nextBeforeId} =
      groupMessagePageCursor(lastRawKey, lastRawView?.createdAtMs ?? null);

    const views: GroupMessageView[] = rawViews.filter(
      (view) => view.senderUid !== '',
    );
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
      nextBeforeMs,
      nextBeforeSec,
      nextBeforeNanos,
      nextBeforeId,
      ...(visibleSenderUids ? {visibleSenderUids} : {}),
    };
  },
);

// ---------------------------------------------------------------------------
// Idempotent sends.
//
// The client mints one idempotency id per composer draft, shaped
// 'cm_' + a random suffix, and reuses it when a send's outcome was
// ambiguous — the write landed but the response was lost, so the
// member taps send again. When an id is supplied it becomes the
// message document id, and the write runs in a transaction: if that
// exact message (same sender, same conversation, same text) is
// already stored, the retry is a no-op success instead of a
// duplicate. A malformed id is rejected outright so it can never
// become a document id by accident, and an id already taken by a
// different message is a conflict, never an overwrite.
// ---------------------------------------------------------------------------

function parseClientMessageId(raw: unknown): string | null {
  if (raw === undefined || raw === null) return null;
  const value = String(raw);
  if (!/^cm_[A-Za-z0-9_-]{8,96}$/.test(value)) {
    throw new HttpsError('invalid-argument', 'Invalid client message id.');
  }
  return value;
}

// If [existing] is exactly the message this send is trying to write,
// returns its stored creation time so the retry can succeed as a
// no-op; a different message under the same id is a conflict.
function dedupedCreatedAtMs(
  existing: FirebaseFirestore.DocumentSnapshot,
  expected: {senderUid: string; conversationId: string; text: string},
): number {
  if (
    existing.get('senderUid') !== expected.senderUid ||
    existing.get('conversationId') !== expected.conversationId ||
    existing.get('text') !== expected.text
  ) {
    throw new HttpsError(
      'already-exists',
      'That message id is already in use.',
    );
  }
  const createdAt = existing.get('createdAt');
  return createdAt instanceof Timestamp ? createdAt.toMillis() : Date.now();
}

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

    const clientMessageId = parseClientMessageId(data['clientMessageId']);
    const metadataRef = db.collection('circle_conversations').doc(circleId);
    const messageFields = {
      conversationId: circleId,
      conversationKind: 'circle',
      senderUid: uid,
      text,
      createdAt: FieldValue.serverTimestamp(),
      isDeleted: false,
      messageType: 'text',
    };
    // The shared metadata doc carries no message text: previews are
    // derived per viewer by listMyGroupConversations, because what a
    // viewer may see depends on their join time and blocked set.
    const metadataFields = {
      circleId,
      lastMessageAt: FieldValue.serverTimestamp(),
      lastMessageSenderUid: uid,
      // Scrub the pre-fix fields that could retain message text or
      // a stale shared preview on docs written by older builds.
      lastMessagePreview: FieldValue.delete(),
      lastMessageId: FieldValue.delete(),
      updatedAt: FieldValue.serverTimestamp(),
    };

    if (clientMessageId) {
      const messageRef = db.collection('group_messages').doc(clientMessageId);
      const createdAtMs = await db.runTransaction(async (tx) => {
        const existing = await tx.get(messageRef);
        if (existing.exists) {
          return dedupedCreatedAtMs(existing, {
            senderUid: uid,
            conversationId: circleId,
            text,
          });
        }
        tx.set(messageRef, messageFields);
        tx.set(metadataRef, metadataFields, {merge: true});
        return Date.now();
      });
      return {messageId: messageRef.id, createdAtMs};
    }

    const messageRef = db.collection('group_messages').doc();
    const batch = db.batch();
    batch.set(messageRef, messageFields);
    batch.set(metadataRef, metadataFields, {merge: true});
    await batch.commit();

    return {messageId: messageRef.id, createdAtMs: Date.now()};
  },
);

// ---------------------------------------------------------------------------
// Free-form group chats (Cycle 4 ticket C4-11, spec §5c.2).
//
// Membership is invitation-only: creating a group makes the creator
// its only member and sends one pending invite per invitee; a person
// becomes a member only by accepting. Every callable below re-checks
// membership server-side, so leaving or declining takes effect on the
// very next call.
// ---------------------------------------------------------------------------

export const createGroupChat = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const uid = requireUid(request.auth);
    const db = getFirestore();
    await assertActiveCompliantMember(db, uid);
    await consumeRateLimit(uid, 'create_group_chat', 20, 60_000);

    const data = (request.data ?? {}) as Record<string, unknown>;
    let name: string;
    let inviteeUids: string[];
    try {
      name = normalizeGroupName(data['name']);
      inviteeUids = normalizeInviteeUids(data['inviteeUids'], uid);
    } catch (error) {
      throw new HttpsError(
        'invalid-argument',
        error instanceof Error ? error.message : 'Invalid group chat.',
      );
    }

    // Every invitee must be an active compliant member and a
    // confirmed connection of the creator: non-connections cannot
    // be invited, ever.
    for (const inviteeUid of inviteeUids) {
      await assertActiveCompliantMember(db, inviteeUid);
      if (!(await isConfirmedConnection(db, uid, inviteeUid))) {
        throw new HttpsError(
          'failed-precondition',
          'Group invites can only go to your confirmed connections.',
        );
      }
    }

    // All-pairs block check, both directions: the creator against
    // each invitee and every invitee against every other invitee.
    const blockedPairs = await loadBlockPairSetForUids(db, [
      uid,
      ...inviteeUids,
    ]);
    if (hasAnyBlockedPair([uid, ...inviteeUids], blockedPairs)) {
      throw new HttpsError(
        'permission-denied',
        'A blocked pair cannot share a group chat.',
      );
    }

    const groupRef = db.collection('group_chats').doc();
    const groupId = groupRef.id;
    const batch = db.batch();
    batch.set(groupRef, {
      ...buildGroupChatDoc(name, uid, Date.now()),
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    const inviteIds: string[] = [];
    for (const inviteeUid of inviteeUids) {
      const inviteId = groupInviteId(groupId, inviteeUid);
      inviteIds.push(inviteId);
      batch.set(db.collection('group_chat_invites').doc(inviteId), {
        ...buildGroupChatInviteDoc(groupId, uid, inviteeUid),
        createdAt: FieldValue.serverTimestamp(),
        respondedAt: null,
      });
    }
    await batch.commit();

    // The invitations have committed; tell each invitee (X7). The
    // notify wrapper applies every send-time gate itself and never
    // throws, so a push failure cannot fail the group creation.
    for (const [index, inviteeUid] of inviteeUids.entries()) {
      await notifyGroupInvite(db, {
        inviterUid: uid,
        inviteeUid,
        groupId,
        inviteId: inviteIds[index],
      });
    }

    return {groupId, inviteIds};
  },
);

export const respondToGroupChatInvite = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const uid = requireUid(request.auth);
    const db = getFirestore();
    await assertActiveCompliantMember(db, uid);
    await consumeRateLimit(uid, 'respond_group_invite', 30, 60_000);

    const data = (request.data ?? {}) as Record<string, unknown>;
    const inviteId = requireId(data['inviteId'], 'invite id');
    if (typeof data['accept'] !== 'boolean') {
      throw new HttpsError('invalid-argument', 'Invalid invite response.');
    }
    const accept = data['accept'];

    const inviteRef = db.collection('group_chat_invites').doc(inviteId);
    const inviteSnap = await inviteRef.get();
    if (!inviteSnap.exists) {
      throw new HttpsError('not-found', 'Group invite not found.');
    }
    if (inviteSnap.get('inviteeUid') !== uid) {
      throw new HttpsError(
        'permission-denied',
        'Only the invited member can respond to this invite.',
      );
    }
    if (inviteSnap.get('status') !== 'pending') {
      throw new HttpsError(
        'failed-precondition',
        'This invite has already been answered.',
      );
    }
    const groupId = String(inviteSnap.get('groupId') ?? '');

    if (!accept) {
      // Declining leaves the invitee with zero visibility of the
      // group: they are not a member, the group never appears in
      // their list, and they cannot read its messages.
      await inviteRef.update({
        status: 'declined',
        respondedAt: FieldValue.serverTimestamp(),
      });
      return {groupId, accepted: false};
    }

    const groupRef = db.collection('group_chats').doc(groupId);
    const groupSnap = await groupRef.get();
    if (!groupSnap.exists || groupSnap.get('active') !== true) {
      throw new HttpsError(
        'failed-precondition',
        'This group chat is no longer active.',
      );
    }
    await assertActiveCompliantMember(db, uid);
    const currentMemberUids = (groupSnap.get('memberUids') as unknown[])
      ?.map((value) => String(value ?? ''))
      .filter((value) => value) ?? [];

    // Block-pair facts are loaded OUTSIDE the transaction (blocks
    // are append-only for this purpose), from the roster as last
    // read plus every block that involves the invitee personally —
    // the invitee-centric merge means a pair between the invitee
    // and ANY member is covered even if that member joined after
    // this pre-read. The roster those pairs are CHECKED against is
    // re-read inside the transaction below, so two invitees who
    // blocked each other after invitation cannot both validate
    // against the same stale roster and end up as co-members.
    let blockedPairs = new Set<string>();
    if (!currentMemberUids.includes(uid)) {
      blockedPairs = await loadBlockPairSetForUids(db, [
        uid,
        ...currentMemberUids,
      ]);
      const [inviteeOutgoingSnap, inviteeIncomingSnap] = await Promise.all([
        db.collection('blocks').where('blockerUid', '==', uid).get(),
        db.collection('blocks').where('blockedUid', '==', uid).get(),
      ]);
      for (const pair of blockPairSet(
        [...inviteeOutgoingSnap.docs, ...inviteeIncomingSnap.docs].map(
          (doc) => ({
            blockerUid: doc.get('blockerUid'),
            blockedUid: doc.get('blockedUid'),
          }),
        ),
      )) {
        blockedPairs.add(pair);
      }
    }

    await db.runTransaction(async (tx) => {
      const [freshInviteSnap, freshGroupSnap] = await Promise.all([
        tx.get(inviteRef),
        tx.get(groupRef),
      ]);
      if (!freshInviteSnap.exists) {
        throw new HttpsError('not-found', 'Group invite not found.');
      }
      if (freshInviteSnap.get('inviteeUid') !== uid) {
        throw new HttpsError(
          'permission-denied',
          'Only the invited member can respond to this invite.',
        );
      }
      if (freshInviteSnap.get('status') !== 'pending') {
        throw new HttpsError(
          'failed-precondition',
          'This invite has already been answered.',
        );
      }
      if (!freshGroupSnap.exists || freshGroupSnap.get('active') !== true) {
        throw new HttpsError(
          'failed-precondition',
          'This group chat is no longer active.',
        );
      }
      const memberUids = (freshGroupSnap.get('memberUids') as unknown[])
        ?.map((value) => String(value ?? ''))
        .filter((value) => value) ?? [];

      if (!memberUids.includes(uid)) {
        // Accept re-checks the invitee against ALL current members,
        // both directions, against the FRESH transactional roster:
        // a block placed since the invite was sent still keeps the
        // pair out of the same group.
        if (hasAnyBlockedPair([uid, ...memberUids], blockedPairs)) {
          throw new HttpsError(
            'permission-denied',
            'A blocked pair cannot share a group chat.',
          );
        }
        tx.update(groupRef, {
          memberUids: FieldValue.arrayUnion(uid),
          [`memberJoinedAtMs.${uid}`]: Date.now(),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
      tx.update(inviteRef, {
        status: 'accepted',
        respondedAt: FieldValue.serverTimestamp(),
      });
    });

    return {groupId, accepted: true};
  },
);

export const inviteToGroupChat = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const uid = requireUid(request.auth);
    const db = getFirestore();
    await assertActiveCompliantMember(db, uid);
    await consumeRateLimit(uid, 'invite_group_chat', 30, 60_000);

    const data = (request.data ?? {}) as Record<string, unknown>;
    const groupId = requireId(data['groupId'], 'group id');
    const inviteeUid = requireId(data['inviteeUid'], 'invitee id');
    if (inviteeUid === uid) {
      throw new HttpsError(
        'invalid-argument',
        'You cannot invite yourself.',
      );
    }

    // Any current member may invite (flagged founder default), but
    // membership is re-checked on this call like every other.
    const context = await loadGroupChatContext(uid, groupId);
    if (context.memberUids.includes(inviteeUid)) {
      throw new HttpsError(
        'failed-precondition',
        'That member is already in this group.',
      );
    }
    await assertActiveCompliantMember(db, inviteeUid);
    if (!(await isConfirmedConnection(db, uid, inviteeUid))) {
      throw new HttpsError(
        'failed-precondition',
        'Group invites can only go to your confirmed connections.',
      );
    }

    // The invitee must be block-free against the caller AND every
    // current member, both directions (the all-pairs set covers the
    // caller because the caller is a current member).
    const blockedPairs = await loadBlockPairSetForUids(db, [
      inviteeUid,
      ...context.memberUids,
    ]);
    if (hasAnyBlockedPair([inviteeUid, ...context.memberUids], blockedPairs)) {
      throw new HttpsError(
        'permission-denied',
        'A blocked pair cannot share a group chat.',
      );
    }

    const inviteId = groupInviteId(groupId, inviteeUid);
    const inviteRef = db.collection('group_chat_invites').doc(inviteId);
    const existing = await inviteRef.get();
    if (existing.exists && existing.get('status') === 'pending') {
      throw new HttpsError(
        'failed-precondition',
        'That member already has a pending invite to this group.',
      );
    }
    await inviteRef.set({
      ...buildGroupChatInviteDoc(groupId, uid, inviteeUid),
      createdAt: FieldValue.serverTimestamp(),
      respondedAt: null,
    });

    // The invitation has committed; tell the invitee (X7). The
    // notify wrapper applies every send-time gate itself and never
    // throws, so a push failure cannot fail the invite.
    await notifyGroupInvite(db, {
      inviterUid: uid,
      inviteeUid,
      groupId,
      inviteId,
    });

    return {inviteId};
  },
);

export const listGroupChatMessages = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const uid = requireUid(request.auth);
    const db = getFirestore();
    await assertActiveCompliantMember(db, uid);
    await consumeRateLimit(uid, 'list_group_messages', 60, 60_000);

    const data = (request.data ?? {}) as Record<string, unknown>;
    const groupId = requireId(data['groupId'], 'group id');

    const rawLimit = Number(data['limit'] ?? GROUP_MESSAGES_MAX_PAGE);
    const limit = Math.min(
      GROUP_MESSAGES_MAX_PAGE,
      Math.max(1, Number.isFinite(rawLimit) ? Math.floor(rawLimit) : 50),
    );
    const beforeMs = Number(data['beforeMs'] ?? 0);
    const beforeId = String(data['beforeId'] ?? '');
    const knownSenderUids = Array.isArray(data['knownSenderUids'])
      ? (data['knownSenderUids'] as unknown[])
      : null;
    const beforeSecRaw = data['beforeSec'];
    const beforeSec =
      typeof beforeSecRaw === 'number' && Number.isFinite(beforeSecRaw)
        ? Math.floor(beforeSecRaw)
        : null;
    const beforeNanosRaw = Number(data['beforeNanos'] ?? 0);
    const beforeNanos = Number.isFinite(beforeNanosRaw)
      ? Math.min(999999999, Math.max(0, Math.floor(beforeNanosRaw)))
      : 0;

    const context = await loadGroupChatContext(uid, groupId);
    // Server-authoritative revalidation for the client's retained
    // history: which of the senders it already holds are still
    // visible to this viewer under the current blocked set.
    const visibleSenderUids =
      knownSenderUids && knownSenderUids.length > 0
        ? visibleKnownSenderUids(knownSenderUids, context.blockedUids)
        : undefined;

    let query = db
      .collection('group_messages')
      .where('conversationId', '==', groupId)
      .orderBy('createdAt', 'desc')
      .orderBy(FieldPath.documentId(), 'desc');
    if (beforeSec !== null && beforeId !== '') {
      // Cursor v2: resume strictly after the exact raw document the
      // previous page ended on, at full timestamp precision
      // (seconds + nanoseconds + id), so messages that share a
      // millisecond — or a whole timestamp — are never skipped or
      // repeated across pages.
      query = query.startAfter(
        new Timestamp(beforeSec, beforeNanos),
        beforeId,
      );
    } else if (beforeMs > 0 && beforeId !== '') {
      // Legacy millisecond cursor (pre-v2 clients): same resume
      // shape, at millisecond precision.
      query = query.startAfter(Timestamp.fromMillis(beforeMs), beforeId);
    } else if (beforeMs > 0) {
      query = query.where(
        'createdAt',
        '<',
        Timestamp.fromMillis(beforeMs),
      );
    }
    const messagesSnap = await query.limit(limit + 1).get();
    const hasMore = messagesSnap.docs.length > limit;
    const pageDocs = messagesSnap.docs.slice(0, limit);
    const rawViews: GroupMessageView[] = pageDocs.map((doc) =>
      toGroupMessageView(doc.id, doc.data()),
    );
    // The next-page cursor comes from the RAW page's last document
    // (see groupMessagePageCursor): a page whose messages all
    // filter out still advances it, and the continuation carries
    // the document's full-precision sort key (seconds + nanoseconds
    // + id), never the truncated display millisecond.
    const lastDoc = pageDocs[pageDocs.length - 1];
    const lastRawView = rawViews[rawViews.length - 1];
    const lastRawKey = lastDoc
      ? (groupMessageRawKey(lastDoc.id, lastDoc.data()) ??
        (lastRawView
          ? groupMessageRawKeyFromMs(
              lastRawView.messageId,
              lastRawView.createdAtMs,
            )
          : null))
      : null;
    const {nextBeforeMs, nextBeforeSec, nextBeforeNanos, nextBeforeId} =
      groupMessagePageCursor(lastRawKey, lastRawView?.createdAtMs ?? null);

    const views: GroupMessageView[] = rawViews.filter(
      (view) => view.senderUid !== '',
    );
    // Same composition as the Circle path: join-forward first, then
    // blocked-author filtering over the viewer's complete block set.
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
          memberUid === context.creatorUid ? 'owner' : 'member',
        ),
      ),
      uid,
      context.blockedUids,
    );

    return {
      groupId,
      groupName: context.groupName,
      memberCount: context.memberUids.length,
      messages: visible,
      members,
      hasMore,
      nextBeforeMs,
      nextBeforeSec,
      nextBeforeNanos,
      nextBeforeId,
      ...(visibleSenderUids ? {visibleSenderUids} : {}),
    };
  },
);

export const sendGroupChatMessage = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const uid = requireUid(request.auth);
    const db = getFirestore();
    await assertActiveCompliantMember(db, uid);
    await consumeRateLimit(uid, 'send_group_message', 60, 60_000);

    const data = (request.data ?? {}) as Record<string, unknown>;
    const groupId = requireId(data['groupId'], 'group id');

    let text: string;
    try {
      text = normalizeGroupMessageText(data['text']);
    } catch (error) {
      throw new HttpsError(
        'invalid-argument',
        error instanceof Error ? error.message : 'Invalid message.',
      );
    }

    // Membership (and the group still being active) is enforced on
    // every send, so leaving the group ends sending immediately.
    await loadGroupChatContext(uid, groupId);

    const clientMessageId = parseClientMessageId(data['clientMessageId']);
    const groupRef = db.collection('group_chats').doc(groupId);
    const messageFields = {
      conversationId: groupId,
      conversationKind: 'group',
      senderUid: uid,
      text,
      createdAt: FieldValue.serverTimestamp(),
      isDeleted: false,
      messageType: 'text',
    };
    // No preview text is stored on the shared group doc: previews
    // are derived per viewer by listMyGroupConversations, because
    // what a viewer may see depends on their join time and blocks.
    const groupTouch = {
      updatedAt: FieldValue.serverTimestamp(),
    };

    if (clientMessageId) {
      const messageRef = db.collection('group_messages').doc(clientMessageId);
      const createdAtMs = await db.runTransaction(async (tx) => {
        const existing = await tx.get(messageRef);
        if (existing.exists) {
          return dedupedCreatedAtMs(existing, {
            senderUid: uid,
            conversationId: groupId,
            text,
          });
        }
        tx.set(messageRef, messageFields);
        tx.update(groupRef, groupTouch);
        return Date.now();
      });
      return {messageId: messageRef.id, createdAtMs};
    }

    const messageRef = db.collection('group_messages').doc();
    const batch = db.batch();
    batch.set(messageRef, messageFields);
    batch.update(groupRef, groupTouch);
    await batch.commit();

    return {messageId: messageRef.id, createdAtMs: Date.now()};
  },
);

export const listGroupChatInvites = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const uid = requireUid(request.auth);
    const db = getFirestore();
    await assertActiveCompliantMember(db, uid);
    await consumeRateLimit(uid, 'list_group_invites', 60, 60_000);

    const data = (request.data ?? {}) as Record<string, unknown>;
    const groupId = requireId(data['groupId'], 'group id');

    // Members only: the pending + declined invite states are
    // visible to the group's members and to no one else (flagged
    // founder default). A declined person sees nothing of the group.
    await loadGroupChatContext(uid, groupId);

    const invitesSnap = await db
      .collection('group_chat_invites')
      .where('groupId', '==', groupId)
      .limit(200)
      .get();
    const inviteDocs = invitesSnap.docs.filter((doc) => {
      const status = doc.get('status');
      return status === 'pending' || status === 'declined';
    });
    const inviteeNames = await loadProfileDisplayNames(
      db,
      inviteDocs.map((doc) => String(doc.get('inviteeUid') ?? '')),
    );
    const invites = inviteDocs
      .map((doc) => {
        const view = toGroupChatInviteView(doc.id, doc.data());
        const inviteeDisplayName = inviteeNames.get(view.inviteeUid) ?? '';
        return {
          ...view,
          ...(inviteeDisplayName ? {inviteeDisplayName} : {}),
        };
      })
      .sort((a, b) => a.createdAtMs - b.createdAtMs);

    return {groupId, invites};
  },
);

export const leaveGroupChat = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const uid = requireUid(request.auth);
    const db = getFirestore();
    await assertActiveCompliantMember(db, uid);
    await consumeRateLimit(uid, 'leave_group_chat', 30, 60_000);

    const data = (request.data ?? {}) as Record<string, unknown>;
    const groupId = requireId(data['groupId'], 'group id');

    const groupRef = db.collection('group_chats').doc(groupId);

    // The leave is transactional: the post-leave roster is computed
    // from the roster re-read INSIDE the transaction, so concurrent
    // leaves cannot resurrect each other and a concurrent accept
    // cannot be erased by a stale full-array overwrite.
    let leaveActive = true;
    await db.runTransaction(async (tx) => {
      const groupSnap = await tx.get(groupRef);
      if (!groupSnap.exists) {
        throw new HttpsError('not-found', 'Group chat not found.');
      }
      const memberUids = (groupSnap.get('memberUids') as unknown[])
        ?.map((value) => String(value ?? ''))
        .filter((value) => value) ?? [];
      if (!memberUids.includes(uid)) {
        throw new HttpsError(
          'permission-denied',
          'Only current group members can leave this group chat.',
        );
      }
      const joinedMap = (groupSnap.get('memberJoinedAtMs') ?? {}) as Record<
        string,
        unknown
      >;
      const joinedNumbers: Record<string, number> = {};
      for (const [memberUid, value] of Object.entries(joinedMap)) {
        if (typeof value === 'number') joinedNumbers[memberUid] = value;
      }
      const after = applyLeaveGroup(memberUids, joinedNumbers, uid);

      // Quiet leave: no system message is written. The departed
      // member loses all access immediately because every callable
      // re-checks membership; the last member out closes the group.
      tx.update(groupRef, {
        memberUids: after.memberUids,
        [`memberJoinedAtMs.${uid}`]: FieldValue.delete(),
        active: after.active,
        updatedAt: FieldValue.serverTimestamp(),
      });
      leaveActive = after.active;
    });

    return {groupId, left: true, active: leaveActive};
  },
);
