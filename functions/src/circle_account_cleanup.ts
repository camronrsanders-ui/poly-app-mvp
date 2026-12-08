import {
  FieldValue,
  getFirestore,
} from 'firebase-admin/firestore';
import {onDocumentUpdated} from 'firebase-functions/v2/firestore';

function isDeletionPending(
  snapshot: FirebaseFirestore.DocumentSnapshot,
): boolean {
  return snapshot.exists &&
    snapshot.get('accountStatus') === 'paused' &&
    snapshot.get('deletionRequestedAt') != null;
}

async function queryCircleScopedDocs(
  collection: 'circle_memberships' | 'circle_invites',
  circleIds: string[],
): Promise<FirebaseFirestore.QueryDocumentSnapshot[]> {
  const db = getFirestore();
  const docs: FirebaseFirestore.QueryDocumentSnapshot[] = [];

  for (let offset = 0; offset < circleIds.length; offset += 10) {
    const chunk = circleIds.slice(offset, offset + 10);
    if (chunk.length === 0) continue;

    const snapshot = await db
      .collection(collection)
      .where('circleId', 'in', chunk)
      .get();

    docs.push(...snapshot.docs);
  }

  return docs;
}

async function removeMembershipAndAdjustCountAtomically(
  membershipRef: FirebaseFirestore.DocumentReference,
): Promise<void> {
  const db = getFirestore();

  await db.runTransaction(async (transaction) => {
    const membership = await transaction.get(membershipRef);
    if (!membership.exists) return;

    const circleId = String(membership.get('circleId') ?? '').trim();
    const active = membership.get('status') === 'active';
    const role = String(membership.get('role') ?? 'member');

    if (!active || role === 'owner' || !circleId) {
      transaction.delete(membershipRef);
      return;
    }

    const circleRef = db.collection('circles').doc(circleId);
    const circle = await transaction.get(circleRef);

    transaction.delete(membershipRef);

    if (!circle.exists) return;

    // The membership deletion and persisted count adjustment must commit
    // together. Otherwise a partial BulkWriter failure could leave a stale
    // memberCount or cause a later retry to decrement the same member twice.
    transaction.update(circleRef, {
      memberCount: FieldValue.increment(-1),
      updatedAt: FieldValue.serverTimestamp(),
    });
  });
}

/**
 * Circle data is lifecycle-coupled to account deletion.
 *
 * The main deletion callable pauses the account before destructive cleanup.
 * Listening for that durable state gives Circle cleanup a retriable path even
 * if a later Storage/Auth/tombstone step needs another deletion attempt.
 *
 * There is intentionally no ownership transfer policy yet. If a deleting
 * member owns a Circle, the Circle and its memberships/invitations are removed.
 * A non-owner deletion removes only that person's membership/invitations and
 * decrements the persisted member count for an active membership.
 *
 * Two durability choices matter, mirroring the group cleanup. The
 * trigger retries failed events (retry: true): deleteMyAccount does
 * not await this cleanup and can finish deleting the Auth identity
 * and user document, after which no further user update would ever
 * re-fire it. And the bulk sweep is phased with every write outcome
 * checked: BulkWriter.close() resolves when the writer
 * drains and does NOT reject when an individual write fails
 * permanently, so trusting close() alone would report success over
 * a document that survived its owner's deletion. The owned Circle
 * documents are deleted last because they are the rediscovery
 * anchor for everything scoped to them — their memberships and
 * invitations are found through the circleId queries over the owned
 * Circle ids, and a Circle's conversation metadata document is
 * addressed by the Circle's id. The metadata documents are deleted
 * after the sweep but before the Circle documents themselves: once
 * a Circle document is gone, a failed metadata deletion could
 * never be rediscovered when the last message was another member's.
 * Everything else the sweep touches is rediscoverable from the
 * deleting account's own fields (uid,
 * inviterUid, inviteeUid, senderUid, lastMessageSenderUid), so a
 * failure anywhere before the final phase leaves a state a later
 * invocation can finish.
 */
export const cleanupCircleDataForDeletingAccount = onDocumentUpdated(
  {
    document: 'users/{uid}',
    maxInstances: 10,
    // deleteMyAccount does not await this cleanup and can finish
    // deleting the Auth identity and the user doc on its own, so a
    // transient failure here has no later user update to retrigger
    // the work: failed events must be retried by the platform.
    retry: true,
  },
  async (event) => {
    const after = event.data?.after;
    const uid = String(event.params.uid ?? '').trim();

    if (!uid || !after || !isDeletionPending(after)) return;

    // Run on every update while deletion is pending. The cleanup is idempotent,
    // so a later retry/minimal-marker update can finish work left by a transient
    // failure without requiring the account to transition out of paused state.
    const db = getFirestore();

    const [
      ownedCircles,
      ownMemberships,
      incomingInvites,
      outgoingInvites,
      sentGroupMessages,
      groupConversationMetadata,
    ] = await Promise.all([
      db.collection('circles').where('ownerUid', '==', uid).get(),
      db.collection('circle_memberships').where('uid', '==', uid).get(),
      db.collection('circle_invites').where('inviteeUid', '==', uid).get(),
      db.collection('circle_invites').where('inviterUid', '==', uid).get(),
      db.collection('group_messages').where('senderUid', '==', uid).get(),
      db
        .collection('circle_conversations')
        .where('lastMessageSenderUid', '==', uid)
        .get(),
    ]);

    const ownedCircleIds = ownedCircles.docs.map((doc) => doc.id);
    const ownedCircleIdSet = new Set(ownedCircleIds);

    const [ownedMemberships, ownedInvites] = await Promise.all([
      queryCircleScopedDocs('circle_memberships', ownedCircleIds),
      queryCircleScopedDocs('circle_invites', ownedCircleIds),
    ]);

    const atomicallyRemovedMembershipPaths = new Set<string>();

    // Active non-owner memberships in Circles that survive this account
    // deletion require an atomic membership-delete + count-decrement pair.
    // Process them before the idempotent bulk deletion below.
    for (const membership of ownMemberships.docs) {
      const circleId = String(membership.get('circleId') ?? '').trim();
      const active = membership.get('status') === 'active';
      const role = String(membership.get('role') ?? 'member');

      if (
        !active ||
        role === 'owner' ||
        !circleId ||
        ownedCircleIdSet.has(circleId)
      ) {
        continue;
      }

      await removeMembershipAndAdjustCountAtomically(membership.ref);
      atomicallyRemovedMembershipPaths.add(membership.ref.path);
    }

    const writer = db.bulkWriter();
    const deletedPaths = new Set<string>();

    // BulkWriter.close() resolves when the writer drains; it does
    // NOT reject when an individual write fails permanently — in
    // the Firestore client, a write's failure (after the writer's
    // own retries) belongs to the promise that write returned. So
    // every write's outcome is collected and checked explicitly
    // below: a cleanup that silently lost a write would report
    // success over a document that survived its owner's deletion.
    const sweepOutcomes: Promise<unknown>[] = [];
    const trackSweepWrite = (write: Promise<unknown>) => {
      sweepOutcomes.push(
        write.then(
          () => null,
          (error: unknown) => error,
        ),
      );
    };

    // The owned Circle documents and their conversation metadata
    // are deleted in separate phases after this sweep (below),
    // never in the sweep itself: the Circle documents are the only
    // durable record from
    // which the Circle-scoped memberships, invitations, and
    // metadata can be rediscovered, so they must survive any sweep
    // failure. finalPaths holds both sets of paths so the sweep —
    // in particular the preview scrub, whose query can return an
    // owned Circle's metadata — never touches them here.
    const finalPaths = new Set<string>();
    for (const circle of ownedCircles.docs) {
      finalPaths.add(circle.ref.path);
    }
    for (const circleId of ownedCircleIds) {
      finalPaths.add(
        db.collection('circle_conversations').doc(circleId).path,
      );
    }

    const deleteDoc = (doc: FirebaseFirestore.DocumentSnapshot) => {
      if (
        !doc.exists ||
        deletedPaths.has(doc.ref.path) ||
        atomicallyRemovedMembershipPaths.has(doc.ref.path) ||
        finalPaths.has(doc.ref.path)
      ) {
        return;
      }
      deletedPaths.add(doc.ref.path);
      trackSweepWrite(writer.delete(doc.ref));
    };

    // Circle conversation messages (C4-10) die with the account under
    // the same senderUid sweep deleteMyAccount applies to 1:1 messages.
    for (const message of sentGroupMessages.docs) deleteDoc(message);
    // In surviving Circles, shared conversation metadata whose latest
    // message was this account's must not retain that message's text:
    // scrub the preview-bearing fields (pre-fix docs may carry them).
    for (const doc of groupConversationMetadata.docs) {
      if (deletedPaths.has(doc.ref.path) || finalPaths.has(doc.ref.path)) {
        continue;
      }
      trackSweepWrite(
        writer.set(
          doc.ref,
          {
            lastMessagePreview: FieldValue.delete(),
            lastMessageId: FieldValue.delete(),
            lastMessageSenderUid: FieldValue.delete(),
          },
          {merge: true},
        ),
      );
    }
    for (const membership of ownedMemberships) deleteDoc(membership);
    for (const invite of ownedInvites) deleteDoc(invite);
    for (const invite of incomingInvites.docs) deleteDoc(invite);
    for (const invite of outgoingInvites.docs) deleteDoc(invite);
    for (const membership of ownMemberships.docs) deleteDoc(membership);

    for (const action of [
      'create',
      'invite',
      'respond',
      'leave',
      'list',
    ]) {
      trackSweepWrite(
        writer.delete(
          db.collection('_rate_limits').doc(`circle_${action}_${uid}`),
        ),
      );
    }

    await writer.close();

    const sweepFailures = (await Promise.all(sweepOutcomes)).filter(
      (outcome) => outcome !== null,
    );
    if (sweepFailures.length > 0) {
      // Fail BEFORE any owned Circle document is deleted. The
      // Circle documents anchor rediscovery of the whole scoped
      // sweep; deleting one anyway would orphan whichever
      // membership, invitation, or metadata document the failed
      // write targeted. Throwing fails the invocation, and the
      // trigger's platform retry replays the whole cleanup against
      // the surviving Circles.
      throw new Error(
        'circle account cleanup: ' +
          `${sweepFailures.length} sweep write(s) failed permanently; ` +
          'failing the invocation so it is retried with the ' +
          'owned Circle documents intact',
      );
    }

    // Only now — after the scoped sweep has verifiably committed —
    // are the owned Circles' conversation metadata documents
    // deleted, in their own checked phase. A metadata document is
    // addressed by its Circle's id, which a replay can derive only
    // while the Circle document exists (the only other discovery
    // path, lastMessageSenderUid, matches solely when the deleting
    // account sent the last message). So metadata is deleted BEFORE
    // its Circle anchor — never in the same writer, where the
    // Circle deletion could commit first and strand a failed
    // metadata deletion beyond rediscovery.
    if (ownedCircleIds.length > 0) {
      const metadataWriter = db.bulkWriter();
      const metadataOutcomes: Promise<unknown>[] = [];
      for (const circleId of ownedCircleIds) {
        metadataOutcomes.push(
          metadataWriter
            .delete(db.collection('circle_conversations').doc(circleId))
            .then(
              () => null,
              (error: unknown) => error,
            ),
        );
      }
      await metadataWriter.close();
      const metadataFailures = (
        await Promise.all(metadataOutcomes)
      ).filter((outcome) => outcome !== null);
      if (metadataFailures.length > 0) {
        throw new Error(
          'circle account cleanup: ' +
            `${metadataFailures.length} conversation metadata ` +
            'deletion(s) failed permanently; failing the invocation ' +
            'so it is retried with the owned Circle documents intact',
        );
      }

      // Last, the owned Circle documents themselves. Until this
      // point each Circle stayed discoverable through its ownerUid,
      // so a failure anywhere above leaves a state a later
      // invocation can finish instead of orphans whose Circle
      // document is already gone. The deletion outcomes are checked
      // the same way: if one fails, the invocation fails and the
      // retry sweeps (idempotently) and deletes what remains.
      const finalWriter = db.bulkWriter();
      const finalOutcomes: Promise<unknown>[] = [];
      for (const circleId of ownedCircleIds) {
        finalOutcomes.push(
          finalWriter
            .delete(db.collection('circles').doc(circleId))
            .then(
              () => null,
              (error: unknown) => error,
            ),
        );
      }
      await finalWriter.close();
      const finalFailures = (await Promise.all(finalOutcomes)).filter(
        (outcome) => outcome !== null,
      );
      if (finalFailures.length > 0) {
        throw new Error(
          'circle account cleanup: ' +
            `${finalFailures.length} Circle document deletion(s) ` +
            'failed permanently; failing the invocation so it is ' +
            'retried',
        );
      }
    }
  },
);
