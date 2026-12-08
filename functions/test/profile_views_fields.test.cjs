const test = require('node:test');
const assert = require('node:assert/strict');
const {
  DEFAULT_PROFILE_VIEW_SETTINGS,
  PROFILE_VIEW_TODAY_WINDOW_MS,
  PROFILE_VIEW_THIS_WEEK_WINDOW_MS,
  normalizeProfileViewSettings,
  normalizeProfileViewSettingsPatch,
  profileVisibleToOther,
  shouldRecordProfileView,
  isProfileViewerVisible,
  recencyBucketFor,
} = require('../lib/profile_views_fields.js');

// Who-viewed-your-planet (checklist P10) — the founder's ruling of
// 2026-12-08: reciprocal opt-in, default OFF. These tests pin every
// cell of the write-time record gate and the read-time visibility
// gate against the pure fields module; the callables are thin
// Firestore plumbing over exactly these functions.

const NOW = 1_760_000_000_000;

// ---------------------------------------------------------------------------
// Settings defaults — absent means OFF, and nothing flips a member on
// ---------------------------------------------------------------------------

test('settings defaults: absent stored settings are views sharing OFF', () => {
  for (const raw of [null, undefined, {}, 'junk', 42, []]) {
    assert.deepEqual(normalizeProfileViewSettings(raw), {
      viewsSharingEnabled: false,
    });
  }
  assert.deepEqual(DEFAULT_PROFILE_VIEW_SETTINGS, {
    viewsSharingEnabled: false,
  });
});

test('settings normalization: only an explicit true is on', () => {
  assert.deepEqual(
    normalizeProfileViewSettings({viewsSharingEnabled: true}),
    {viewsSharingEnabled: true},
  );
  for (const raw of [
    {viewsSharingEnabled: false},
    {viewsSharingEnabled: 'true'},
    {viewsSharingEnabled: 1},
    {viewsSharingEnabled: null},
    {somethingElse: true},
  ]) {
    assert.deepEqual(normalizeProfileViewSettings(raw), {
      viewsSharingEnabled: false,
    });
  }
});

test('settings patch accepts the one sanctioned field', () => {
  assert.deepEqual(
    normalizeProfileViewSettingsPatch({viewsSharingEnabled: true}),
    {viewsSharingEnabled: true},
  );
  assert.deepEqual(
    normalizeProfileViewSettingsPatch({viewsSharingEnabled: false}),
    {viewsSharingEnabled: false},
  );
});

test('settings patch rejects unknown fields and non-booleans', () => {
  // A client must not be able to smuggle extra state (e.g. an
  // exact-timestamp opt-out) into the settings document.
  assert.throws(
    () => normalizeProfileViewSettingsPatch({lastSeenEnabled: true}),
    /Unknown profile view setting/,
  );
  assert.throws(
    () => normalizeProfileViewSettingsPatch({viewsSharingEnabled: 'yes'}),
    /Invalid profile views value/,
  );
  assert.throws(
    () => normalizeProfileViewSettingsPatch({}),
    /No profile view settings to update/,
  );
  assert.throws(
    () => normalizeProfileViewSettingsPatch(null),
    /Settings update must be an object/,
  );
});

// ---------------------------------------------------------------------------
// Profile visibility mirror (profile_access.canViewOwnerProfile)
// ---------------------------------------------------------------------------

test('profileVisibleToOther mirrors the profile access decision', () => {
  assert.equal(profileVisibleToOther('public', false), true);
  assert.equal(profileVisibleToOther('public', true), true);
  assert.equal(profileVisibleToOther('matches_only', true), true);
  assert.equal(profileVisibleToOther('matches_only', false), false);
  assert.equal(profileVisibleToOther('hidden', true), false);
  assert.equal(profileVisibleToOther('hidden', false), false);
  // Absent or unrecognized visibility is the hidden default.
  assert.equal(profileVisibleToOther(undefined, true), false);
  assert.equal(profileVisibleToOther(null, true), false);
  assert.equal(profileVisibleToOther('everyone', true), false);
});

// ---------------------------------------------------------------------------
// Write-time gate — a view is recorded only under the viewer's opt-in
// ---------------------------------------------------------------------------

const RECORDABLE = {
  isSelfView: false,
  viewerViewsSharingEnabled: true,
  blockedEitherWay: false,
  blockHistoryExists: false,
  viewerCanViewOwnerProfile: true,
};

test('record gate: every gate open records the view', () => {
  assert.equal(shouldRecordProfileView(RECORDABLE), true);
});

test('record gate: the viewer setting OFF records nothing', () => {
  // The core of the ruling: a viewer who never opted in leaves no
  // trace — there is no record to hide later because none is written.
  assert.equal(
    shouldRecordProfileView({...RECORDABLE, viewerViewsSharingEnabled: false}),
    false,
  );
});

test('record gate: self-views are never recorded', () => {
  assert.equal(
    shouldRecordProfileView({...RECORDABLE, isSelfView: true}),
    false,
  );
});

test('record gate: a live block in either direction records nothing', () => {
  assert.equal(
    shouldRecordProfileView({...RECORDABLE, blockedEitherWay: true}),
    false,
  );
});

test('record gate: a pair_block_history record closes the pair forever', () => {
  assert.equal(
    shouldRecordProfileView({...RECORDABLE, blockHistoryExists: true}),
    false,
  );
});

test('record gate: a profile the viewer cannot open accrues no views', () => {
  // Hidden (or matches-only without a match): the full profile cannot
  // be opened, so no view may be recorded through any path.
  assert.equal(
    shouldRecordProfileView({...RECORDABLE, viewerCanViewOwnerProfile: false}),
    false,
  );
});

// ---------------------------------------------------------------------------
// Read-time gate — visibility is evaluated from CURRENT settings
// ---------------------------------------------------------------------------

const VISIBLE = {
  ownerViewsSharingEnabled: true,
  viewerViewsSharingEnabled: true,
  blockedEitherWay: false,
  blockHistoryExists: false,
  viewerIsActiveCompliantMember: true,
  viewerProfileVisibleToOwner: true,
};

test('read gate: every gate open shows the viewer', () => {
  assert.equal(isProfileViewerVisible(VISIBLE), true);
});

test('read gate: the owner setting OFF hides the whole list', () => {
  assert.equal(
    isProfileViewerVisible({...VISIBLE, ownerViewsSharingEnabled: false}),
    false,
  );
});

test('read gate: a viewer who turned their setting off disappears', () => {
  // No snapshots: the record still exists, but read-time evaluation
  // against the viewer's CURRENT setting removes them from the list.
  assert.equal(
    isProfileViewerVisible({...VISIBLE, viewerViewsSharingEnabled: false}),
    false,
  );
});

test('read gate: blocks and block history hide the viewer both ways', () => {
  assert.equal(
    isProfileViewerVisible({...VISIBLE, blockedEitherWay: true}),
    false,
  );
  assert.equal(
    isProfileViewerVisible({...VISIBLE, blockHistoryExists: true}),
    false,
  );
});

test('read gate: a viewer who left good standing is not shown', () => {
  assert.equal(
    isProfileViewerVisible({...VISIBLE, viewerIsActiveCompliantMember: false}),
    false,
  );
});

test('read gate: a viewer whose profile is no longer visible is not shown', () => {
  // The row opens the viewer's full profile; a viewer who has since
  // hidden it must not stay reachable through the viewers list.
  assert.equal(
    isProfileViewerVisible({...VISIBLE, viewerProfileVisibleToOwner: false}),
    false,
  );
});

// ---------------------------------------------------------------------------
// Coarse recency — the only temporal fact that leaves the backend
// ---------------------------------------------------------------------------

test('recency windows are pinned to their literal values', () => {
  // The ruling fixes the coarseness itself: "today" means 24 hours
  // and "this week" means 7 days. These literals are the pin — the
  // boundary test below also uses literal offsets, so a widened or
  // narrowed window fails here even if it is edited consistently.
  assert.equal(PROFILE_VIEW_TODAY_WINDOW_MS, 24 * 60 * 60_000);
  assert.equal(PROFILE_VIEW_THIS_WEEK_WINDOW_MS, 7 * 24 * 60 * 60_000);
});

test('recency buckets are coarse rolling windows', () => {
  assert.equal(recencyBucketFor(NOW, NOW), 'today');
  assert.equal(recencyBucketFor(NOW - 60_000, NOW), 'today');
  // Literal offsets, not the constants: this test is an independent
  // oracle for the window sizes, not a restatement of them.
  assert.equal(recencyBucketFor(NOW - (24 * 60 * 60_000 - 1), NOW), 'today');
  assert.equal(recencyBucketFor(NOW - 24 * 60 * 60_000, NOW), 'this_week');
  assert.equal(
    recencyBucketFor(NOW - (7 * 24 * 60 * 60_000 - 1), NOW),
    'this_week',
  );
  assert.equal(recencyBucketFor(NOW - 7 * 24 * 60 * 60_000, NOW), 'earlier');
  assert.equal(recencyBucketFor(NOW - 90 * 24 * 60 * 60_000, NOW), 'earlier');
});

test('recency bucket clamps clock skew to today', () => {
  assert.equal(recencyBucketFor(NOW + 5 * 60_000, NOW), 'today');
});
