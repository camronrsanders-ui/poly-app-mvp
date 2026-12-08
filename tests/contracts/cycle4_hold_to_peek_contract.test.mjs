import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';

// Cycle 4 C4-3 pins: hold-to-peek is glance-only (spec §1.6) and
// the focus panel's Message action is gated on the confirmed-
// connection signal (§1.7) — never on a conversationId.

const peek = fs.readFileSync('lib/widgets/orbit_peek.dart', 'utf8');
const orbit = fs.readFileSync(
  'lib/widgets/polycircle_spatial_orbit.dart',
  'utf8',
);
const myCircle = fs.readFileSync(
  'lib/screens/circle/my_circle_screen.dart',
  'utf8',
);
const discover = fs.readFileSync(
  'lib/widgets/discovery_orbit.dart',
  'utf8',
);

test('peek gesture numbers are the spec constants in one place', () => {
  assert.match(peek, /holdThreshold = Duration\(milliseconds: 300\)/);
  assert.match(peek, /slop = kTouchSlop/);
  assert.match(orbit, /OrbitPeekGesture\.holdThreshold/);
  assert.match(orbit, /OrbitPeekGesture\.slop/);
});

test('peek card is non-interactive and excluded from semantics', () => {
  assert.match(peek, /ExcludeSemantics/);
  assert.match(peek, /IgnorePointer/);
  assert.match(orbit, /peekContentBuilder/);
  // No peek in Discover: the Discover orbit never wires one up.
  assert.doesNotMatch(discover, /peekContentBuilder/);
});

test('peek photo is three-state with no retry control', () => {
  assert.match(peek, /PersonPhotoState/);
  assert.match(peek, /person-photo-image/);
  assert.match(peek, /person-photo-none/);
  assert.match(peek, /person-photo-failed/);
  assert.doesNotMatch(peek, /Retry/);
  assert.doesNotMatch(peek, /onPressed/);
});

test('focus panel Message is gated on the topology signal', () => {
  assert.match(myCircle, /isConfirmedConnection/);
  assert.match(myCircle, /connectedUids\.contains\(_uidOf\(selected\)\)/);
  assert.match(myCircle, /label: const Text\('Message'\)/);
  // The panel opens the conversation through the same
  // ensureConversation path the profile uses.
  assert.match(myCircle, /ensureConversation\(uid\)/);
  assert.match(myCircle, /ensureConversationAction/);
});
