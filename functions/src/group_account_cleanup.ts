import {
  FieldValue,
  getFirestore,
} from 'firebase-admin/firestore';
import {onDocumentUpdated} from 'firebase-functions/v2/firestore';

import {
  applyGroupAccountRemoval,
  timestampToMs,
} from './group_messaging_fields';

function isDeletionPending(
  snapshot: FirebaseFirestore.DocumentSnapshot,
): boolean {
  return snapshot.exists &&
    snapshot.get('accountStatus') === 'paused' &&
    snapshot.get('deletionRequestedAt') != null;
}

type GroupRemovalOutcome = 'disbanded' | 'updated' | 'unchanged';

// Applies the account removal to one group inside a transaction.
// The post-removal roster and owner are computed from the roster
// re-read INSIDE the transaction (the same discipline as
// leaveGroupChat), so a concurrent accept cannot be erased by a
// stale full-array overwrite and a concurrent leave cannot
// resurrect the departing account.
async function removeAccountFromGroupAtomically(
  groupRef: FirebaseFirestore.DocumentReference,
  uid: string,
): Promise<GroupRemovalOutcome> {
  const db = getFirestore();
  let outcome: GroupRemovalOutcome = 'unchanged';

  await db.runTransaction(async (transaction) => {
    const group = await transaction.get(groupRef);
    if (!group.exists) return;

    const creatorUid = String(group.get('creatorUid') ?? '');
    const memberUids = ((group.get('memberUids') as unknown[]) ?? [])
      .map((value) => String(value ?? ''))
      .filter((value) => value);

    if (creatorUid !== uid && !memberUids.includes(uid)) return;

    const joinedMap = (group.get('memberJoinedAtMs') ?? {}) as Record<
      string,
      unknown
    >;
    const joinedNumbers: Record<string, number> = {};
    for (const memberUid of memberUids) {
      joinedNumbers[memberUid] = timestampToMs(joinedMap[memberUid]);
    }

    const after = applyGroupAccountRemoval(
      memberUids,
      joinedNumbers,
      creatorUid,
      uid,
    );

    if (after.disband) {
      transaction.delete(groupRef);
      outcome = 'disbanded';
      return;
    }

    transaction.update(groupRef, {
      memberUids: after.memberUids,
      memberJoinedAtMs: after.memberJoinedAtMs,
      creatorUid: after.creatorUid,
      active: after.active,
      updatedAt: FieldValue.serverTimestamp(),
    });
    outcome = 'updated';
  });

  return outcome;
}

/**
 * Free-form group chat data is lifecycle-coupled to account deletion.
 *
 * deleteMyAccount is the only account-deletion flow (it is the sole
 * caller of Auth deleteUser in the backend), and the group surface
 * from C4-11 was the one part of it left undefined: the flow sweeps
 * group_messages by sender, but group_chats and group_chat_invites
 * were swept by no flow. This trigger is the retriable companion for
 * those collections, keyed to the same durable deletion-pending
 * state as cleanupCircleDataForDeletingAccount: the callable pauses
 * the account before destructive cleanup, so listening for that
 * state lets a later retry finish group work left by a transient
 * failure. The cleanup is idempotent and safe to run on every update
 * while deletion is pending.
 *
 * The lifecycle itself is the founder's 2026-12-08 ruling: groups
 * live on, and ownership passes to the longest-standing remaining
 * member. A group whose creator was its only member disbands with
 * nothing left behind. Invitations to or from the deleted account
 * are removed in both directions whatever their status, so no stale
 * invite remains actionable and no settled invite keeps naming the
 * account in a group's member-facing invite list.
 */
export const cleanupGroupDataForDeletingAccount = onDocumentUpdated(
  {
    document: 'users/{uid}',
    maxInstances: 10,
  },
  async (event) => {
    const after = event.data?.after;
    const uid = String(event.params.uid ?? '').trim();

    if (!uid || !after || !isDeletionPending(after)) return;

    const db = getFirestore();

    const [
      createdGroups,
      memberGroups,
      incomingInvites,
      outgoingInvites,
    ] = await Promise.all([
      db.collection('group_chats').where('creatorUid', '==', uid).get(),
      db
        .collection('group_chats')
        .where('memberUids', 'array-contains', uid)
        .get(),
      db
        .collection('group_chat_invites')
        .where('inviteeUid', '==', uid)
        .get(),
      db
        .collection('group_chat_invites')
        .where('inviterUid', '==', uid)
        .get(),
    ]);

    const groupIds = new Set<string>();
    for (const doc of [...createdGroups.docs, ...memberGroups.docs]) {
      groupIds.add(doc.id);
    }

    const disbandedGroupIds: string[] = [];
    for (const groupId of groupIds) {
      const outcome = await removeAccountFromGroupAtomically(
        db.collection('group_chats').doc(groupId),
        uid,
      );
      if (outcome === 'disbanded') disbandedGroupIds.push(groupId);
    }

    const writer = db.bulkWriter();
    const deletedPaths = new Set<string>();

    const deleteDoc = (doc: FirebaseFirestore.DocumentSnapshot) => {
      if (!doc.exists || deletedPaths.has(doc.ref.path)) return;
      deletedPaths.add(doc.ref.path);
      writer.delete(doc.ref);
    };

    for (const invite of incomingInvites.docs) deleteDoc(invite);
    for (const invite of outgoingInvites.docs) deleteDoc(invite);

    // A disbanded group leaves nothing behind: every invite and
    // every message scoped to it dies with it, including messages
    // from members who left earlier (the sender sweep in the
    // deletion flows cannot reach those, and with no group doc no
    // read path can ever surface them again). Surviving groups keep
    // their history untouched: only the departed account's own
    // messages are removed there, by the senderUid sweep the
    // deletion flows already apply.
    for (const groupId of disbandedGroupIds) {
      const [invites, messages] = await Promise.all([
        db
          .collection('group_chat_invites')
          .where('groupId', '==', groupId)
          .get(),
        db
          .collection('group_messages')
          .where('conversationId', '==', groupId)
          .get(),
      ]);
      for (const invite of invites.docs) deleteDoc(invite);
      for (const message of messages.docs) deleteDoc(message);
    }

    for (const action of [
      'list_conversations',
      'list_circle_messages',
      'send_circle_message',
      'create_group_chat',
      'respond_group_invite',
      'invite_group_chat',
      'list_group_messages',
      'send_group_message',
      'list_group_invites',
      'leave_group_chat',
    ]) {
      writer.delete(
        db.collection('_rate_limits').doc(`group_${action}_${uid}`),
      );
    }

    await writer.close();
  },
);
