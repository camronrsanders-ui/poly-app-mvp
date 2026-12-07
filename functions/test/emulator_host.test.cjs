const test = require('node:test');
const assert = require('node:assert/strict');
const {resolveEmulatorPhotoHost} = require('../lib/emulator_host.js');

// Emulator-only photo delivery: the minted Storage-emulator URL must point
// at the host the client actually uses to reach the emulator. Loopback and
// the Android-emulator alias are the historical behavior; RFC1918 LAN
// addresses pass through so a physical phone on the dev machine's network
// gets URLs it can fetch. Everything else still falls back to loopback.

test('loopback and emulator-alias hosts are unchanged', () => {
  assert.equal(resolveEmulatorPhotoHost('127.0.0.1'), '127.0.0.1');
  assert.equal(resolveEmulatorPhotoHost('localhost'), 'localhost');
  assert.equal(resolveEmulatorPhotoHost('10.0.2.2'), '10.0.2.2');
});

test('RFC1918 LAN hosts pass through so a physical phone can fetch photos', () => {
  assert.equal(resolveEmulatorPhotoHost('192.168.1.50'), '192.168.1.50');
  assert.equal(resolveEmulatorPhotoHost('192.168.0.2'), '192.168.0.2');
  assert.equal(resolveEmulatorPhotoHost('10.1.2.3'), '10.1.2.3');
  assert.equal(resolveEmulatorPhotoHost('10.255.255.254'), '10.255.255.254');
  assert.equal(resolveEmulatorPhotoHost('172.16.0.9'), '172.16.0.9');
  assert.equal(resolveEmulatorPhotoHost('172.31.255.254'), '172.31.255.254');
});

test('public and out-of-range hosts still fall back to loopback', () => {
  assert.equal(resolveEmulatorPhotoHost('8.8.8.8'), '127.0.0.1');
  assert.equal(resolveEmulatorPhotoHost('11.0.0.1'), '127.0.0.1');
  assert.equal(resolveEmulatorPhotoHost('172.32.0.1'), '127.0.0.1');
  assert.equal(resolveEmulatorPhotoHost('172.15.0.1'), '127.0.0.1');
  assert.equal(resolveEmulatorPhotoHost('192.167.1.1'), '127.0.0.1');
  assert.equal(resolveEmulatorPhotoHost('169.254.1.1'), '127.0.0.1');
});

test('malformed hosts still fall back to loopback', () => {
  assert.equal(resolveEmulatorPhotoHost(''), '127.0.0.1');
  assert.equal(resolveEmulatorPhotoHost('example.com'), '127.0.0.1');
  assert.equal(resolveEmulatorPhotoHost('192.168.1.999'), '127.0.0.1');
  assert.equal(resolveEmulatorPhotoHost('192.168.1'), '127.0.0.1');
  assert.equal(resolveEmulatorPhotoHost('192.168.1.1:9199'), '127.0.0.1');
  assert.equal(resolveEmulatorPhotoHost('192.168.1.1.evil.com'), '127.0.0.1');
});
