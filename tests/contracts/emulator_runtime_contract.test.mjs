import fs from 'node:fs';
import path from 'node:path';
import {test} from 'node:test';
import assert from 'node:assert/strict';

const root = path.resolve(import.meta.dirname, '../..');
const read = (relativePath) => fs.readFileSync(path.join(root, relativePath), 'utf8');

const runtime = read('lib/config/firebase_runtime.dart');
const main = read('lib/main.dart');
const seed = read('functions/scripts/seed_emulator.cjs');
const functionsPackage = JSON.parse(read('functions/package.json'));
const nvmrc = read('.nvmrc').trim();

test('Firebase emulator routing is explicit, guarded, and off by default', () => {
  assert.match(runtime, /USE_FIREBASE_EMULATORS/);
  assert.match(runtime, /defaultValue:\s*false/);
  assert.match(runtime, /POLYCIRCLE_LOCAL_RELEASE_SMOKE/);
  assert.match(runtime, /if \(!useFirebaseEmulators\)/);
  assert.match(runtime, /if \(!kDebugMode && !localReleaseSmoke\)/);
  assert.match(runtime, /Release emulator routing requires/);
  assert.match(main, /await configureFirebaseRuntime\(\);/);
});

test('local seed requires loopback emulator hosts before it can write anything', () => {
  assert.match(seed, /FIRESTORE_EMULATOR_HOST/);
  assert.match(seed, /FIREBASE_AUTH_EMULATOR_HOST/);
  assert.match(seed, /FIREBASE_STORAGE_EMULATOR_HOST/);
  assert.match(seed, /isLoopbackEmulatorHost/);
  assert.match(seed, /127\\\.0\\\.0\\\.1/);
  assert.match(seed, /Refusing to seed: emulator hosts must be loopback addresses/);
});

test('approved Polycircle project IDs are accepted only with explicit emulator-only acknowledgement', () => {
  assert.match(seed, /nativeFirebaseProjectIds = new Set/);
  assert.match(seed, /'poly-circle-j5v6dy'/);
  assert.match(seed, /'polycircle-staging-82204f'/);
  assert.match(seed, /POLYCIRCLE_ALLOW_REAL_PROJECT_EMULATOR/);
  assert.match(seed, /nativeFirebaseProjectIds\.has\(projectId\)/);
  assert.match(seed, /projectId\.startsWith\('demo-'\)/);
});

test('Orbit stress fixtures are emulator-only and limited to reviewed densities', () => {
  assert.match(seed, /POLYCIRCLE_DISCOVER_FIXTURE_COUNT/);
  assert.match(seed, /new Set\(\[2, 5, 10, 15, 45\]\)/);
  assert.match(seed, /POLYCIRCLE_DISCOVER_FIXTURE_RADIUS/);
  assert.match(seed, /new Set\(\[5, 10, 20, 30, 50, 100\]\)/);
  assert.match(seed, /discoverStressPeople\.slice\(0, discoverFixtureCount - 2\)/);
  assert.match(seed, /resetDiscoverFixtureState/);
  assert.match(seed, /local-discover-/);
  assert.match(seed, /discoverFixtureDistancesMiles/);
  assert.match(seed, /collection\('member_locations'\)/);
  assert.match(seed, /source: 'emulator_fixture'/);
  assert.match(seed, /seedDiscoverPhotos/);
  assert.match(seed, /collection\('profile_media'\)/);
  assert.match(seed, /status: 'active'/);
  // Seeded photos must land in every bucket the profile-photo callables
  // could resolve. The callables read the Admin SDK's DEFAULT bucket,
  // whose name comes from the FIREBASE_CONFIG the CLI injects into the
  // Functions runtime — for this project that is the registered
  // "<projectId>.firebasestorage.app" (see the staging
  // GoogleService-Info.plist), NOT the "<projectId>.appspot.com"
  // fallback. A previous revision of this contract pinned the seed to
  // the .appspot.com spelling alone, on the inference that the callables
  // never look elsewhere; on the founder's 2026-12-07 device test every
  // seeded portrait still silently failed to render, because the
  // runtime's bucket was the other spelling. The seed now writes each
  // fixture object under every candidate name via the shared
  // profile_media_buckets.cjs derivation.
  assert.match(seed, /resolveProfileMediaBuckets/);
  assert.match(seed, /profile_media_buckets\.cjs/);
  assert.doesNotMatch(read('lib/services/discovery_service.dart'), /local-discover-/);
});

test('nearby fixtures use fictional coordinates and never a developer location', () => {
  assert.match(seed, /latitude: 12\.3456/);
  assert.match(seed, /longitude: -45\.6789/);
  assert.doesNotMatch(seed, /navigator\.geolocation|CoreLocation|LocationManager/);
});

test('seeded profile and Circle fixtures stay inside production document schemas', () => {
  // Email and emulator-only auth claims belong to Auth/user records, never the
  // public profile document. The remaining fixture fields must stay compatible
  // with the production profile schema used by normal client editing.
  assert.match(
    seed,
    /const \{email: _email, authClaims: _authClaims, \.\.\.profile\} = person;/,
  );
  const profileSeed = seed.match(/async function seedPerson[\s\S]*?\n\}/)?.[0] ?? '';
  assert.match(profileSeed, /authClaims: _authClaims/);
  assert.doesNotMatch(profileSeed.match(/collection\('profiles'\)[\s\S]*?\n  \}\, \{merge: true\}\);/)?.[0] ?? '', /authClaims|email:/);
  assert.doesNotMatch(
    seed.match(/collection\('relationship_cards'\)[\s\S]*?\n  \}\);/)?.[0] ?? '',
    /cardId:/,
  );
});

test('Functions local tooling is pinned to Node 22 and exposes the seed command', () => {
  assert.equal(nvmrc, '22');
  assert.equal(functionsPackage.engines.node, '22');
  assert.equal(functionsPackage.scripts['seed:emulator'], 'node scripts/seed_emulator.cjs');
});
