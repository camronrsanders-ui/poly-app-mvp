'use strict';

// Which Storage buckets the emulator seed writes fixture photo objects to.
//
// profile_media documents store only a path; every consumer
// (listMyProfilePhotos, getProfilePhotoAccess, and the moderation review
// path) resolves the object through the Admin SDK's DEFAULT bucket in
// the Functions runtime. That default comes from the FIREBASE_CONFIG the
// Firebase CLI injects into the emulator. For a signed-in CLI on a real
// project it is the project's registered default bucket, whose name is
// "<projectId>.firebasestorage.app" for projects created with the new
// bucket naming and "<projectId>.appspot.com" for older projects.
//
// The seed runs as a standalone script and cannot see the runtime's
// injected config, so guessing one spelling can silently diverge from
// the bucket the callables read. That is exactly what happened on the
// founder's 2026-12-07 rig run: the seed's fallback wrote
// "polycircle-staging-82204f.appspot.com" while the project's registered
// bucket (the staging GoogleService-Info.plist's STORAGE_BUCKET) is
// "polycircle-staging-82204f.firebasestorage.app" — every seeded face
// rendered as an initial, the listing swallowed each missing-object
// error, and no log anywhere showed a failure.
//
// The seed therefore writes each fixture object under EVERY name the
// runtime could resolve: the FIREBASE_CONFIG-named bucket when the
// seed's own environment carries one, plus both project spellings.
// Buckets are free namespaces inside the Storage emulator; the extra
// copies cost nothing and keep the fixture visible either way. The
// [photo-trace] lines the callables log in emulator mode name the
// bucket the runtime actually used, so the divergence — should the
// naming ever change again — is visible in one rig run instead of
// inferred after the fact.
function profileMediaBucketNames(projectId, firebaseConfigJson) {
  const names = [];
  const add = (name) => {
    if (typeof name !== 'string') return;
    const value = name.trim();
    if (value && !names.includes(value)) names.push(value);
  };
  if (firebaseConfigJson) {
    try {
      add(JSON.parse(firebaseConfigJson).storageBucket);
    } catch (_) {
      // A malformed config must never narrow the fixture bucket set.
    }
  }
  add(`${projectId}.appspot.com`);
  add(`${projectId}.firebasestorage.app`);
  return names;
}

module.exports = {profileMediaBucketNames};
