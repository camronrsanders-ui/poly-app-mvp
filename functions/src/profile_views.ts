import {
  FieldValue,
  getFirestore,
} from 'firebase-admin/firestore';
import {HttpsError, onCall} from 'firebase-functions/v2/https';
import {
  assertActiveCompliantMember,
  isActiveCompliantMember,
} from './account_compliance';
import {pairIdFor} from './past_connection_fields';
import {canViewOwnerProfile} from './profile_access';
import {toProfileView} from './profile_view_fields';
import {
  ProfileViewSettings,
  isProfileViewerVisible,
  normalizeProfileViewSettings,
  normalizeProfileViewSettingsPatch,
  profileVisibleToOther,
  recencyBucketFor,
  shouldRecordProfileView,
} from './profile_views_fields';

// Who-viewed-your-planet callables (checklist P10).
//
// Data layout (both collections are functions-only in Firestore rules;
// no client can read or write either directly):
//   profile_view_settings/{uid}          — the member's own setting.
//   profile_views/{ownerUid}_{viewerUid} — one record per pair, holding
//                                          only the latest view time.
//
// THE RULING (founder, 2026-12-08): reciprocal opt-in, default OFF.
// A view is recorded only when the VIEWER's setting is on — a viewer
// with it off writes nothing. The owner reads the list only when the
// OWNER's setting is on, and every row is re-gated at read time
// against both people's CURRENT settings, live blocks, and the
// permanent pair_block_history (§5b.6). Nothing here ever returns a raw
// view record or an exact timestamp: the only temporal fact in any
// response is the coarse recencyBucket from profile_views_fields.ts.
//
// A "view" is opening someone's FULL profile (ProfileDetailScreen,
// reached from a Discover card, the focus panel's View, or the
// roster's View). Orbit presence, scene drift, and hold-to-peek never
// call recordProfileView — a glance is not a view, and recording
// glances would punish browsing.

const MAX_VIEWERS_PER_RESPONSE = 50;
// Records are re-gated at read time and some will not survive the
// gates, so the scan reads past the response cap to fill it honestly.
const MAX_VIEW_RECORDS_SCANNED = 100;

function requireUid(auth: {uid: string} | undefined): string {
  if (!auth?.uid) throw new HttpsError('unauthenticated', 'Sign in required.');
  return auth.uid;
}

function requireTargetUid(raw: unknown): string {
  const uid = String(raw ?? '').trim();
  if (!uid || uid.length > 128 || !/^[A-Za-z0-9_-]+$/.test(uid)) {
    throw new HttpsError('invalid-argument', 'Invalid profile owner.');
  }
  return uid;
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
): Promise<ProfileViewSettings> {
  const snap = await db.collection('profile_view_settings').doc(uid).get();
  return normalizeProfileViewSettings(snap.exists ? snap.data() : null);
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

async function blockHistoryExists(
  db: FirebaseFirestore.Firestore,
  a: string,
  b: string,
): Promise<boolean> {
  const snap = await db
    .collection('pair_block_history')
    .doc(pairIdFor(a, b))
    .get();
  return snap.exists;
}

export const getMyProfileViewSettings = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    await assertActiveCompliantMember(db, uid);
    await enforceRateLimit(uid, 'profile_view_settings_get', 120, 60 * 60_000);
    const settings = await readSettings(db, uid);
    return {viewsSharingEnabled: settings.viewsSharingEnabled};
  },
);

export const updateMyProfileViewSettings = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    await assertActiveCompliantMember(db, uid);
    await enforceRateLimit(uid, 'profile_view_settings_update', 60, 60 * 60_000);

    let patch;
    try {
      patch = normalizeProfileViewSettingsPatch(request.data ?? {});
    } catch (error) {
      throw new HttpsError(
        'invalid-argument',
        error instanceof Error ? error.message : 'Invalid settings.',
      );
    }

    const ref = db.collection('profile_view_settings').doc(uid);
    await ref.set(
      {...patch, updatedAt: FieldValue.serverTimestamp()},
      {merge: true},
    );
    const settings = await readSettings(db, uid);
    return {viewsSharingEnabled: settings.viewsSharingEnabled};
  },
);

// Records that the caller opened the target's full profile — when, and
// only when, every write-time gate passes. Every refusal is the same
// quiet {recorded: false}: the response never reveals WHICH gate
// closed (the caller's own setting, a block, the owner's visibility),
// because each of those facts belongs to someone.
export const recordProfileView = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const viewerUid = requireUid(request.auth);
    await assertActiveCompliantMember(db, viewerUid);
    await enforceRateLimit(viewerUid, 'profile_view_record', 300, 60 * 60_000);
    const ownerUid = requireTargetUid(request.data?.ownerUid);

    if (ownerUid === viewerUid) return {recorded: false};

    const [viewerSettings, blocked, history] = await Promise.all([
      readSettings(db, viewerUid),
      blockedEitherWay(db, viewerUid, ownerUid),
      blockHistoryExists(db, viewerUid, ownerUid),
    ]);

    // canViewOwnerProfile asserts the owner's active-compliant state
    // and applies the owner's current profile visibility. A refusal or
    // a failed assertion both mean this view cannot lawfully be
    // recorded — a hidden profile accrues no views.
    let canView = false;
    try {
      canView = await canViewOwnerProfile(db, viewerUid, ownerUid);
    } catch {
      canView = false;
    }

    const recordable = shouldRecordProfileView({
      isSelfView: false,
      viewerViewsSharingEnabled: viewerSettings.viewsSharingEnabled,
      blockedEitherWay: blocked,
      blockHistoryExists: history,
      viewerCanViewOwnerProfile: canView,
    });
    if (!recordable) return {recorded: false};

    // One record per (owner, viewer) pair: repeat views refresh the
    // same document's latest time rather than piling up a history.
    const ref = db
      .collection('profile_views')
      .doc(`${ownerUid}_${viewerUid}`);
    await db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      const base = {
        ownerUid,
        viewerUid,
        lastViewedAt: FieldValue.serverTimestamp(),
      };
      if (snap.exists) {
        tx.update(ref, base);
      } else {
        tx.set(ref, {...base, firstViewedAt: FieldValue.serverTimestamp()});
      }
    });
    return {recorded: true};
  },
);

// The owner's viewers list, most recent first. The owner's own setting
// gates the whole response: off means an empty list and no person data
// at all. Each surviving record is then re-gated against the viewer's
// CURRENT setting, live blocks, block history, member standing, and
// the viewer's current profile visibility — a person who fails any
// gate is simply absent, exactly as if the view had never happened.
export const listMyProfileViewers = onCall(
  {enforceAppCheck: true, maxInstances: 20},
  async (request) => {
    const db = getFirestore();
    const uid = requireUid(request.auth);
    await assertActiveCompliantMember(db, uid);
    await enforceRateLimit(uid, 'profile_view_list', 60, 60 * 60_000);

    const ownerSettings = await readSettings(db, uid);
    if (!ownerSettings.viewsSharingEnabled) {
      return {viewsSharingEnabled: false, viewers: []};
    }

    const recordsSnap = await db
      .collection('profile_views')
      .where('ownerUid', '==', uid)
      .orderBy('lastViewedAt', 'desc')
      .limit(MAX_VIEW_RECORDS_SCANNED)
      .get();
    if (recordsSnap.empty) return {viewsSharingEnabled: true, viewers: []};

    const records = recordsSnap.docs
      .map((doc) => ({
        viewerUid: String(doc.get('viewerUid') ?? ''),
        lastViewedAtMs: timestampMillis(doc.get('lastViewedAt')),
      }))
      .filter((record) => record.viewerUid && record.viewerUid !== uid);
    if (records.length === 0) return {viewsSharingEnabled: true, viewers: []};

    const viewerUids = records.map((record) => record.viewerUid);
    const docRefs = (collection: string, ids: string[]) =>
      ids.map((id) => db.collection(collection).doc(id));
    const [settingsSnaps, userSnaps, profileSnaps, matchSnaps, historySnaps,
      blockSnaps] = await Promise.all([
      db.getAll(...docRefs('profile_view_settings', viewerUids)),
      db.getAll(...docRefs('users', viewerUids)),
      db.getAll(...docRefs('profiles', viewerUids)),
      db.getAll(
        ...viewerUids.map((viewerUid) =>
          db.collection('matches').doc(pairIdFor(uid, viewerUid))),
      ),
      db.getAll(
        ...viewerUids.map((viewerUid) =>
          db.collection('pair_block_history').doc(pairIdFor(uid, viewerUid))),
      ),
      db.getAll(
        ...viewerUids.flatMap((viewerUid) => [
          db.collection('blocks').doc(`${uid}_${viewerUid}`),
          db.collection('blocks').doc(`${viewerUid}_${uid}`),
        ]),
      ),
    ]);

    const byId = (snaps: FirebaseFirestore.DocumentSnapshot[]) =>
      new Map(snaps.map((snap) => [snap.id, snap]));
    const settingsById = byId(settingsSnaps);
    const usersById = byId(userSnaps);
    const profilesById = byId(profileSnaps);
    const matchesById = byId(matchSnaps);
    const historyById = byId(historySnaps);
    const blockedPairs = new Set<string>();
    blockSnaps.forEach((snap) => {
      if (!snap.exists) return;
      const blockerUid = String(snap.get('blockerUid') ?? '');
      const blockedUid = String(snap.get('blockedUid') ?? '');
      if (blockerUid && blockedUid) {
        blockedPairs.add(pairIdFor(blockerUid, blockedUid));
      }
    });

    const nowMs = Date.now();
    const viewers: FirebaseFirestore.DocumentData[] = [];
    for (const record of records) {
      if (viewers.length >= MAX_VIEWERS_PER_RESPONSE) break;
      const viewerUid = record.viewerUid;
      const pair = pairIdFor(uid, viewerUid);
      const viewerSettings = normalizeProfileViewSettings(
        settingsById.get(viewerUid)?.data() ?? null,
      );
      const viewerUser = usersById.get(viewerUid);
      const viewerProfile = profilesById.get(viewerUid);
      const match = matchesById.get(pair);
      const hasActiveMatch =
        match?.exists === true && match.get('active') === true;

      const visible = isProfileViewerVisible({
        ownerViewsSharingEnabled: true,
        viewerViewsSharingEnabled: viewerSettings.viewsSharingEnabled,
        blockedEitherWay: blockedPairs.has(pair),
        blockHistoryExists: historyById.get(pair)?.exists === true,
        viewerIsActiveCompliantMember:
          viewerUser !== undefined && isActiveCompliantMember(viewerUser),
        viewerProfileVisibleToOwner:
          viewerProfile?.exists === true
          && profileVisibleToOther(
            viewerProfile.get('profileVisibility'),
            hasActiveMatch,
          ),
      });
      if (!visible || !viewerProfile?.exists) continue;

      viewers.push({
        ...toProfileView(viewerUid, viewerProfile.data()!),
        recencyBucket: recencyBucketFor(record.lastViewedAtMs ?? 0, nowMs),
      });
    }
    return {viewsSharingEnabled: true, viewers};
  },
);
