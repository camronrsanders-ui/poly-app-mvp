const test = require('node:test');
const assert = require('node:assert/strict');
const {profileMediaBucketNames} = require('../scripts/profile_media_buckets.cjs');

// The emulator seed writes fixture photo objects under every bucket name
// the Functions runtime could resolve as the Admin SDK default. The
// runtime's name comes from the FIREBASE_CONFIG the Firebase CLI
// injects, which the standalone seed cannot see; a project registered
// with the new bucket naming resolves "<projectId>.firebasestorage.app"
// while older projects resolve "<projectId>.appspot.com". Writing only
// one spelling is what left every seeded portrait invisible on the
// founder's 2026-12-07 rig run (seed wrote .appspot.com; the staging
// project's registered bucket is .firebasestorage.app).

test('without injected config both project bucket spellings are written', () => {
  assert.deepEqual(
    profileMediaBucketNames('polycircle-staging-82204f', undefined),
    [
      'polycircle-staging-82204f.appspot.com',
      'polycircle-staging-82204f.firebasestorage.app',
    ],
  );
  assert.deepEqual(
    profileMediaBucketNames('demo-polycircle', ''),
    ['demo-polycircle.appspot.com', 'demo-polycircle.firebasestorage.app'],
  );
});

test('a config-named bucket leads and is never duplicated', () => {
  assert.deepEqual(
    profileMediaBucketNames(
      'demo-polycircle',
      JSON.stringify({storageBucket: 'demo-polycircle.appspot.com'}),
    ),
    ['demo-polycircle.appspot.com', 'demo-polycircle.firebasestorage.app'],
  );
  assert.deepEqual(
    profileMediaBucketNames(
      'polycircle-staging-82204f',
      JSON.stringify({
        storageBucket: 'polycircle-staging-82204f.firebasestorage.app',
      }),
    ),
    [
      'polycircle-staging-82204f.firebasestorage.app',
      'polycircle-staging-82204f.appspot.com',
    ],
  );
});

test('a custom config bucket is added alongside both spellings', () => {
  assert.deepEqual(
    profileMediaBucketNames(
      'demo-custom',
      JSON.stringify({storageBucket: 'demo-custom-custom-bucket'}),
    ),
    [
      'demo-custom-custom-bucket',
      'demo-custom.appspot.com',
      'demo-custom.firebasestorage.app',
    ],
  );
});

test('malformed or bucket-less config never narrows the set', () => {
  const both = ['demo-x.appspot.com', 'demo-x.firebasestorage.app'];
  assert.deepEqual(profileMediaBucketNames('demo-x', '{not json'), both);
  assert.deepEqual(profileMediaBucketNames('demo-x', '{}'), both);
  assert.deepEqual(
    profileMediaBucketNames('demo-x', JSON.stringify({storageBucket: '  '})),
    both,
  );
  assert.deepEqual(
    profileMediaBucketNames('demo-x', JSON.stringify({storageBucket: 42})),
    both,
  );
});
