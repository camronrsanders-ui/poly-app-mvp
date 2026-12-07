import fs from 'node:fs';
import path from 'node:path';
import {test} from 'node:test';
import assert from 'node:assert/strict';

const root = path.resolve(import.meta.dirname, '../..');
const read = (relativePath) => fs.readFileSync(path.join(root, relativePath), 'utf8');

const trace = read('functions/src/photo_trace.ts');
const listing = read('functions/src/profile_media_listing.ts');
const media = read('functions/src/profile_media.ts');
const seed = read('functions/scripts/seed_emulator.cjs');
const bucketsModule = read('functions/scripts/profile_media_buckets.cjs');

test('photo trace logging exists and is emulator-gated', () => {
  // The gate is the production guarantee: deployed functions never run
  // with FUNCTIONS_EMULATOR set, so the logger must no-op without it.
  assert.match(trace, /process\.env\.FUNCTIONS_EMULATOR !== 'true'/);
  assert.match(trace, /\[photo-trace\]/);
  // Both delivery callables route their diagnostics through the gate.
  assert.match(listing, /from '\.\/photo_trace'/);
  assert.match(media, /from '\.\/photo_trace'/);
});

test('the listing traces the evidence a photo failure needs', () => {
  // Bucket name + document count separate "the server looked in a
  // different bucket than the seed wrote" from every other cause; the
  // drop lines name why a found photo still did not mint a URL.
  assert.match(listing, /photoTrace\('list\.query'/);
  assert.match(listing, /photoTrace\('list\.drop'/);
  assert.match(listing, /photoTrace\('list\.mint'/);
  assert.match(listing, /photoTrace\('list\.result'/);
  assert.match(listing, /photoTrace\('list\.denied'/);
  assert.match(media, /photoTrace\('access\.mint'/);
  assert.match(media, /photoTrace\('access\.denied'/);
  assert.match(media, /photoTrace\('process\.complete'/);
});

test('production photo delivery is untouched by the diagnostics', () => {
  // Both callables keep their V4 signed-URL production paths; the trace
  // calls must never replace or wrap them.
  assert.match(listing, /getSignedUrl/);
  assert.match(media, /getSignedUrl/);
  assert.match(listing, /expiresInSeconds: 120/);
  assert.match(media, /expiresInSeconds: 120/);
});

test('seed fixture photos are written under every resolvable bucket name', () => {
  // The shared derivation is the single source of the bucket set; the
  // seed must consume it for both fixture families instead of resolving
  // one guessed bucket name on its own.
  assert.match(bucketsModule, /profileMediaBucketNames/);
  assert.match(bucketsModule, /firebasestorage\.app/);
  assert.match(bucketsModule, /appspot\.com/);
  assert.match(seed, /require\('\.\/profile_media_buckets\.cjs'\)/);
  assert.match(seed, /resolveProfileMediaBuckets\(\)/);
  assert.match(seed, /for \(const bucket of buckets\)/);
});
