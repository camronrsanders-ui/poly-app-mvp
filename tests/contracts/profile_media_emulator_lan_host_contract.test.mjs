import fs from 'node:fs';
import path from 'node:path';
import {test} from 'node:test';
import assert from 'node:assert/strict';

const root = path.resolve(import.meta.dirname, '../..');
const media = fs.readFileSync(
  path.join(root, 'functions/src/profile_media.ts'),
  'utf8',
);
const listing = fs.readFileSync(
  path.join(root, 'functions/src/profile_media_listing.ts'),
  'utf8',
);
const helper = fs.readFileSync(
  path.join(root, 'functions/src/emulator_host.ts'),
  'utf8',
);

// The emulator branch of both photo-delivery callables used to coerce any
// requested emulator host outside {127.0.0.1, localhost, 10.0.2.2} back to
// 127.0.0.1. A physical phone reaches the emulator through the dev
// machine's LAN address, so every minted photo URL pointed at the phone
// itself and faces fell back to initials on device. The host now resolves
// through one shared helper that also passes RFC1918 LAN addresses.

test('both photo callables resolve the emulator host through the shared helper', () => {
  for (const source of [media, listing]) {
    assert.match(
      source,
      /import \{resolveEmulatorPhotoHost\} from '\.\/emulator_host';/,
    );
    assert.match(
      source,
      /const emulatorHost = resolveEmulatorPhotoHost\(requestedHost\);/,
    );
    // The old coercion allowlist is gone from both call sites.
    assert.doesNotMatch(source, /requestedHost === '10\.0\.2\.2'/);
    // The emulator branch stays emulator-gated and Storage-emulator-shaped.
    assert.match(source, /runningInFunctionsEmulator\(\)/);
    assert.match(source, /http:\/\/\$\{emulatorHost\}:9199\/v0\/b\//);
  }
});

test('the helper passes loopback, the emulator alias, and RFC1918 LAN hosts', () => {
  assert.match(helper, /'127\.0\.0\.1', 'localhost', '10\.0\.2\.2'/);
  assert.match(helper, /first === 10/);
  assert.match(helper, /first === 172 && second >= 16 && second <= 31/);
  assert.match(helper, /first === 192 && second === 168/);
  // Anything unrecognized still falls back to loopback.
  assert.match(helper, /return '127\.0\.0\.1';/);
});

test('production photo delivery in profile_media is byte-for-byte unchanged', () => {
  const productionBlock = [
    '    const [url] = await getStorage().bucket().file(storagePath).getSignedUrl({',
    "      action: 'read',",
    '      expires: Date.now() + 2 * 60 * 1000,',
    '    });',
    '    return {url, expiresInSeconds: 120};',
  ].join('\n');
  assert.ok(
    media.includes(productionBlock),
    'profile_media production signed-URL block must not change',
  );
});

test('production photo delivery in profile_media_listing is byte-for-byte unchanged', () => {
  const productionBlock = [
    '          const [url] = await file.getSignedUrl({',
    "            action: 'read',",
    '            expires: Date.now() + 2 * 60 * 1000,',
    '          });',
  ].join('\n');
  assert.ok(
    listing.includes(productionBlock),
    'profile_media_listing production signed-URL block must not change',
  );
});
