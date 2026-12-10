import fs from 'node:fs';
import path from 'node:path';
import {test} from 'node:test';
import assert from 'node:assert/strict';

// Who-viewed-your-planet (checklist P10) contract pins.
//
// These pins guard the privacy shape of the feature, not its pixels:
// views are recorded only under the VIEWER's opt-in; the owner's list
// is a read-time projection gated on BOTH people's current settings,
// live blocks, and the permanent pair_block_history; the raw records
// live in functions-only collections; and no exact timestamp ever
// leaves the backend — recency is a coarse bucket or it is nothing.

const root = path.resolve(import.meta.dirname, '../..');
const read = (relativePath) =>
  fs.readFileSync(path.join(root, relativePath), 'utf8');

const indexConfig = JSON.parse(read('firestore.indexes.json'));

const rules = read('firestore.rules');
const fields = read('functions/src/profile_views_fields.ts');
const callables = read('functions/src/profile_views.ts');
const entry = read('functions/src/entry.ts');
const viewsService = read('lib/services/profile_views_service.dart');
const viewersScreen = read('lib/screens/profile/profile_viewers_screen.dart');
const profile = read('lib/screens/profile/profile_screen.dart');
const profileDetail = read('lib/screens/profile/profile_detail_screen.dart');

test('P10 collections are functions-only in the rules', () => {
  for (const collection of ['profile_view_settings', 'profile_views']) {
    const pattern = new RegExp(
      `match /${collection}/\\{[^}]+\\} \\{ allow read, write: if false; \\}`,
    );
    assert.match(rules, pattern, `${collection} must deny all client access`);
  }
});

test('the four profile-views callables are exported from the entry point', () => {
  for (const name of [
    'getMyProfileViewSettings',
    'updateMyProfileViewSettings',
    'recordProfileView',
    'listMyProfileViewers',
  ]) {
    assert.match(entry, new RegExp(`\\b${name}\\b`), `${name} exported`);
    assert.match(
      callables,
      new RegExp(`export const ${name} = onCall`),
      `${name} is a callable`,
    );
    assert.match(
      viewsService,
      new RegExp(`callFunction\\('${name}'[,\\)]`),
      `client calls ${name}`,
    );
  }
});

test('the setting defaults OFF and only an explicit true turns it on', () => {
  assert.match(fields, /viewsSharingEnabled: false/);
  assert.match(fields, /data\.viewsSharingEnabled === true/);
  // Unknown patch fields are rejected, so no client can smuggle extra
  // state into the settings document.
  assert.match(fields, /Unknown profile view setting/);
  // The client model applies the same fail-closed default.
  assert.match(viewsService, /this\.viewsSharingEnabled = false/);
  assert.match(viewsService, /data\['viewsSharingEnabled'\] == true/);
});

test('the record gate refuses self-views, non-opted-in viewers, blocks, history, and unopenable profiles', () => {
  assert.match(fields, /if \(input\.isSelfView\) return false;/);
  assert.match(fields, /if \(!input\.viewerViewsSharingEnabled\) return false;/);
  assert.match(fields, /if \(input\.blockedEitherWay\) return false;/);
  assert.match(fields, /if \(input\.blockHistoryExists\) return false;/);
  assert.match(fields, /if \(!input\.viewerCanViewOwnerProfile\) return false;/);
  // The callable consults the same block surfaces as Past Connections:
  // live blocks in both directions plus the permanent tombstone.
  assert.match(callables, /pair_block_history/);
  assert.match(callables, /canViewOwnerProfile/);
  // Refusals are one quiet shape — the response never says which gate
  // closed, because each closed gate is somebody's private fact.
  assert.match(callables, /if \(!recordable\) return \{recorded: false\};/);
});

test('one record per pair: repeat views refresh the same document', () => {
  assert.match(
    callables,
    /collection\('profile_views'\)\s*\.doc\(`\$\{ownerUid\}_\$\{viewerUid\}`\)/,
  );
  assert.match(callables, /lastViewedAt: FieldValue\.serverTimestamp\(\)/);
});

test('the read gate re-evaluates both current settings at list time', () => {
  assert.match(fields, /if \(!input\.ownerViewsSharingEnabled\) return false;/);
  assert.match(fields, /if \(!input\.viewerViewsSharingEnabled\) return false;/);
  assert.match(fields, /if \(!input\.viewerIsActiveCompliantMember\) return false;/);
  assert.match(fields, /if \(!input\.viewerProfileVisibleToOwner\) return false;/);
  // The owner's own setting gates the whole response before any
  // record is read: off means an empty list and no person data at all.
  assert.match(
    callables,
    /if \(!ownerSettings\.viewsSharingEnabled\) \{\s*return \{viewsSharingEnabled: false, viewers: \[\]\};\s*\}/,
  );
});

test('no exact timestamp ever leaves the backend', () => {
  // Rows are built from the profile projection plus the bucket — the
  // raw record (and its server timestamp) is never spread or returned.
  assert.match(callables, /recencyBucket: recencyBucketFor\(record\.lastViewedAtMs \?\? 0, nowMs\)/);
  const pushStart = callables.indexOf('viewers.push({');
  assert.ok(pushStart >= 0, 'viewers row construction present');
  const pushBlock = callables.slice(
    pushStart,
    callables.indexOf('});', pushStart),
  );
  assert.match(pushBlock, /\.\.\.toProfileView\(viewerUid/);
  // No lastViewedAt FIELD on the row: the only use of the raw time is
  // as the bucket function's input.
  assert.doesNotMatch(pushBlock, /^\s*lastViewedAt\s*:/m);
  // The client has no timestamp to render even if it wanted to.
  assert.doesNotMatch(viewsService, /lastViewedAt/);
  assert.doesNotMatch(viewersScreen, /lastViewedAt/);
  // The bucket vocabulary is the whole temporal vocabulary.
  assert.match(fields, /'today' \| 'this_week' \| 'earlier'/);
  assert.match(viewsService, /'today' => 'Today'/);
  assert.match(viewsService, /'this_week' => 'This week'/);
  assert.doesNotMatch(fields, /lastSeen/);
  assert.doesNotMatch(callables, /lastSeen/);
});

test('Firestore indexes include the viewers lookup composite', () => {
  // The list query filters on ownerUid and orders by lastViewedAt
  // descending. Neither the emulator nor unit tests can detect a
  // missing index (production throws FAILED_PRECONDITION), so this
  // pin is the CI-level guard — the same lesson as PR #114.
  assert.match(
    callables,
    /\.where\('ownerUid', '==', uid\)\s*\.orderBy\('lastViewedAt', 'desc'\)/,
  );
  const found = indexConfig.indexes.find((entry) => {
    if (entry.collectionGroup !== 'profile_views') return false;
    if (entry.fields.length !== 2) return false;
    return entry.fields[0].fieldPath === 'ownerUid'
      && entry.fields[0].order === 'ASCENDING'
      && entry.fields[1].fieldPath === 'lastViewedAt'
      && entry.fields[1].order === 'DESCENDING';
  });
  assert.ok(found, 'Missing composite index for the viewers query (ownerUid, lastViewedAt desc)');
});

test('a view is recorded only where a full profile opens', () => {
  // The full-profile screen carries the one record hook, fired once
  // per open.
  assert.match(profileDetail, /recordView\(_uid\)/);
  assert.match(profileDetail, /ProfileViewsService\(\)/);
  // Glances never record: the orbit, the roster/focus surfaces, and
  // Discover browsing contain no record call at all — a peek is a
  // glance, and recording glances would punish browsing.
  for (const surface of [
    'lib/widgets/polycircle_spatial_orbit.dart',
    'lib/screens/circle/my_circle_screen.dart',
    'lib/screens/discover/discover_screen.dart',
    'lib/screens/messages/messages_screen.dart',
    'lib/screens/messages/chat_screen.dart',
  ]) {
    let source = '';
    try {
      source = read(surface);
    } catch {
      continue; // surface renamed/removed: nothing to confine
    }
    assert.doesNotMatch(source, /recordProfileView/, `${surface} must not record views`);
    assert.doesNotMatch(source, /Who viewed your planet/, `${surface} must not render the viewers list`);
  }
});

test('the viewers list renders only on its own screen, reached from Profile', () => {
  assert.match(viewersScreen, /Who viewed your planet/);
  assert.match(profile, /Who viewed your planet/);
  assert.match(profile, /ProfileViewersScreen/);
  // The reciprocal explainer rides both homes of the setting, in the
  // same words as the read-receipts explainer's bargain.
  for (const source of [profile, viewersScreen]) {
    assert.match(source, /Share my profile views/);
    assert.match(source, /It's always both ways\./);
  }
  // The OFF state is an explainer, never an empty list pretending.
  assert.match(viewersScreen, /Profile views are off/);
  assert.match(
    viewersScreen,
    /your views are never recorded/,
  );
  // Defaults on both screens are the privacy default.
  assert.match(profile, /bool _viewsSharingEnabled = false/);
  assert.match(viewersScreen, /bool _viewsSharingEnabled = false/);
});

test('turning the setting off clears the list on the spot', () => {
  // The client drops the rows the moment the switch moves — the
  // backend hides them everywhere else at the same moment, because
  // every read is re-gated; neither side waits for the other.
  assert.match(viewersScreen, /if \(!enabled\) _viewers = const \[\];/);
});

test('account deletion sweeps the who-viewed data in both directions', () => {
  // A deleted account leaves no browsing history behind: records
  // where the member was the planet owner AND where they were the
  // viewer, their sharing setting, and the feature's rate-limit
  // docs all go in the same deleteMyAccount sweep as every other
  // collection the account owned.
  const index = read('functions/src/index.ts');
  const start = index.indexOf('export const deleteMyAccount');
  assert.ok(start >= 0, 'deleteMyAccount exists');
  const region = index.slice(start, index.indexOf('\nexport', start + 10));
  assert.match(
    region,
    /collection\('profile_views'\)\.where\('ownerUid', '==', uid\)/,
  );
  assert.match(
    region,
    /collection\('profile_views'\)\.where\('viewerUid', '==', uid\)/,
  );
  assert.match(region, /deleteDocs\(profileViewsAsOwner\.docs\)/);
  assert.match(region, /deleteDocs\(profileViewsAsViewer\.docs\)/);
  assert.match(region, /collection\('profile_view_settings'\)\.doc\(uid\)/);
  for (const action of [
    'profile_view_settings_get',
    'profile_view_settings_update',
    'profile_view_record',
    'profile_view_list',
  ]) {
    assert.ok(
      region.includes(`'${action}'`),
      `deletion sweeps the ${action} rate-limit doc`,
    );
  }
});

test('stale list responses are dropped and Profile reloads on return', () => {
  // A viewers-list response that lands after the member changed the
  // sharing setting describes the state BEFORE the change; the
  // generation token makes the screen drop it whole instead of
  // restoring the ON state and the cleared list.
  assert.match(viewersScreen, /int _viewersRequestGeneration = 0;/);
  assert.match(
    viewersScreen,
    /generation != _viewersRequestGeneration\) return;/,
  );
  const setSharing = viewersScreen.slice(
    viewersScreen.indexOf('Future<void> _setViewsSharing'),
    viewersScreen.indexOf('Future<List<VisibleProfilePhoto>> _photosFor'),
  );
  assert.match(setSharing, /_viewersRequestGeneration\+\+;/);
  // The Profile screen's switch and the viewers screen's switch are
  // the same setting: returning from the viewers screen reloads it,
  // so this screen never shows a stale OFF while views are being
  // recorded under an ON set over there.
  const open = profile.slice(
    profile.indexOf('Future<void> _openProfileViewers'),
    profile.indexOf('String _string('),
  );
  assert.match(open, /await _loadProfileViewSettings\(\);/);
});
