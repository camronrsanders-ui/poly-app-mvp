// Who-viewed-your-planet (checklist P10) — vocabulary, validation, and
// pure gate logic. The callables in profile_views.ts own all Firestore
// access; this module owns the rules that must stay testable without a
// database: the settings default, the write-time record gate, the
// read-time visibility gate, and the coarse recency buckets.
//
// THE RULING (founder, 2026-12-08): who-viewed is reciprocal opt-in,
// default OFF — the same shape as the §4.3 read-receipts matrix.
//   * A view is RECORDED only when the VIEWER's setting is on. A viewer
//     with the setting off leaves no trace: nothing is written, ever.
//   * The owner READS their viewers list only when the OWNER's setting
//     is on, and every row is re-evaluated against BOTH people's
//     CURRENT settings at read time — no snapshots. A viewer who turns
//     the setting off disappears from the list; an owner who turns it
//     off sees the explainer state instead of the list.
//   * Blocked pairs (live block in either direction, or any
//     pair_block_history record — §5b.6) never record and never show.
//   * Self-views are never recorded.
//   * Recency is COARSE by design: the only temporal fact that ever
//     leaves the backend is a bucket ('today' | 'this_week' |
//     'earlier'). No exact timestamp is projected to any client — this
//     is not a surveillance feed.

// ---------------------------------------------------------------------------
// Settings
// ---------------------------------------------------------------------------

export interface ProfileViewSettings {
  // Default is false (absent = off). An absent or unrecognized stored
  // value is OFF — no migration and no default may ever flip a member
  // on.
  viewsSharingEnabled: boolean;
}

export const DEFAULT_PROFILE_VIEW_SETTINGS: ProfileViewSettings = {
  viewsSharingEnabled: false,
};

export function normalizeProfileViewSettings(
  raw: unknown,
): ProfileViewSettings {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    return {...DEFAULT_PROFILE_VIEW_SETTINGS};
  }
  const data = raw as Record<string, unknown>;
  return {viewsSharingEnabled: data.viewsSharingEnabled === true};
}

// Validates a partial settings update. Returns the sanitized patch, or
// throws a plain Error describing the invalid field (the callable layer
// converts it to an HttpsError). Unknown fields are rejected outright so
// a client cannot smuggle extra state into the settings document.
export function normalizeProfileViewSettingsPatch(
  raw: unknown,
): Partial<ProfileViewSettings> {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error('Settings update must be an object.');
  }
  const data = raw as Record<string, unknown>;
  const patch: Partial<ProfileViewSettings> = {};
  for (const key of Object.keys(data)) {
    if (key === 'viewsSharingEnabled') {
      const value = data.viewsSharingEnabled;
      if (typeof value !== 'boolean') {
        throw new Error('Invalid profile views value.');
      }
      patch.viewsSharingEnabled = value;
    } else {
      throw new Error(`Unknown profile view setting: ${key}`);
    }
  }
  if (Object.keys(patch).length === 0) {
    throw new Error('No profile view settings to update.');
  }
  return patch;
}

// ---------------------------------------------------------------------------
// Profile visibility (mirrors profile_access.canViewOwnerProfile)
// ---------------------------------------------------------------------------

// Whether a profile with this stored visibility may be opened by a
// member who is NOT its owner, given whether the two share an active
// match. This mirrors the decision inside canViewOwnerProfile
// (profile_access.ts) so the viewers-list projection can apply it to
// batch-read data without re-reading per person: 'public' opens to any
// signed-in member, 'matches_only' opens to active matches, and every
// other value — including the 'hidden' default for absent values —
// opens to nobody. The viewers list must never become a back door into
// a profile its owner has since hidden.
export function profileVisibleToOther(
  visibility: unknown,
  hasActiveMatch: boolean,
): boolean {
  if (visibility === 'public') return true;
  if (visibility === 'matches_only') return hasActiveMatch;
  return false;
}

// ---------------------------------------------------------------------------
// Write-time gate: may this view be recorded at all?
// ---------------------------------------------------------------------------

export interface RecordProfileViewGateInput {
  // The viewer opened their own profile. Never recorded.
  isSelfView: boolean;
  // The VIEWER's current setting. This is the consent that makes a
  // record lawful under the ruling: off means no record exists.
  viewerViewsSharingEnabled: boolean;
  // A live block in either direction between viewer and owner.
  blockedEitherWay: boolean;
  // Any pair_block_history record for the pair (§5b.6): a block that
  // ever existed closes the pair permanently.
  blockHistoryExists: boolean;
  // The viewer could legitimately open this profile right now
  // (canViewOwnerProfile): the owner is an active compliant member and
  // the profile's current visibility admits this viewer. A hidden
  // profile accrues no views.
  viewerCanViewOwnerProfile: boolean;
}

export function shouldRecordProfileView(
  input: RecordProfileViewGateInput,
): boolean {
  if (input.isSelfView) return false;
  if (!input.viewerViewsSharingEnabled) return false;
  if (input.blockedEitherWay) return false;
  if (input.blockHistoryExists) return false;
  if (!input.viewerCanViewOwnerProfile) return false;
  return true;
}

// ---------------------------------------------------------------------------
// Read-time gate: may this recorded view be shown to the owner now?
// ---------------------------------------------------------------------------

export interface ProfileViewerVisibilityInput {
  // The OWNER's current setting. Off hides the whole list, whatever
  // records exist — hidden, never deleted, and never projected.
  ownerViewsSharingEnabled: boolean;
  // The VIEWER's current setting, re-read at list time. A viewer who
  // turned it off after viewing disappears from the list.
  viewerViewsSharingEnabled: boolean;
  // A live block in either direction between owner and viewer.
  blockedEitherWay: boolean;
  // Any pair_block_history record for the pair (§5b.6).
  blockHistoryExists: boolean;
  // The viewer is still an active compliant member.
  viewerIsActiveCompliantMember: boolean;
  // The viewer still has a profile, and its current visibility admits
  // the owner (profileVisibleToOther): the row opens the viewer's full
  // profile, so a viewer who has gone hidden must not stay listed.
  viewerProfileVisibleToOwner: boolean;
}

// Returns true only when every cell of the read-time matrix grants
// visibility. The callable omits the person entirely otherwise — no
// placeholder row, no count, no field for them at all.
export function isProfileViewerVisible(
  input: ProfileViewerVisibilityInput,
): boolean {
  if (!input.ownerViewsSharingEnabled) return false;
  if (!input.viewerViewsSharingEnabled) return false;
  if (input.blockedEitherWay) return false;
  if (input.blockHistoryExists) return false;
  if (!input.viewerIsActiveCompliantMember) return false;
  if (!input.viewerProfileVisibleToOwner) return false;
  return true;
}

// ---------------------------------------------------------------------------
// Coarse recency — the only temporal fact that leaves the backend
// ---------------------------------------------------------------------------

export type ProfileViewRecencyBucket = 'today' | 'this_week' | 'earlier';

// Rolling windows, deliberately timezone-free: "Today" means within
// the last 24 hours and "This week" within the last 7 days. Anything
// older is simply "Earlier". A server timestamp marginally in the
// future (clock skew) clamps to 'today' rather than leaking precision
// or breaking the ordering.
export const PROFILE_VIEW_TODAY_WINDOW_MS = 24 * 60 * 60_000;
export const PROFILE_VIEW_THIS_WEEK_WINDOW_MS = 7 * 24 * 60 * 60_000;

export function recencyBucketFor(
  lastViewedAtMs: number,
  nowMs: number,
): ProfileViewRecencyBucket {
  const ageMs = nowMs - lastViewedAtMs;
  if (ageMs < PROFILE_VIEW_TODAY_WINDOW_MS) return 'today';
  if (ageMs < PROFILE_VIEW_THIS_WEEK_WINDOW_MS) return 'this_week';
  return 'earlier';
}
