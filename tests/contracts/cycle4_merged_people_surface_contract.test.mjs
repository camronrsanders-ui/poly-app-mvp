import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';

// Cycle 4 C4-1 pins: the four-tab shell, the Connections redirect,
// the two-view roster, pinned invitations, and the Ruling 1
// profile actions. The migration proof itself is
// docs/cycle-4/c4-1-capability-inventory.md.

const shell = fs.readFileSync('lib/screens/main_shell.dart', 'utf8');
const myCircle = fs.readFileSync(
  'lib/screens/circle/my_circle_screen.dart',
  'utf8',
);
const profile = fs.readFileSync(
  'lib/screens/profile/profile_detail_screen.dart',
  'utf8',
);

test('shell has exactly the four Cycle 4 destinations', () => {
  for (const label of ['Discover', 'My Circle', 'Messages', 'Profile']) {
    assert.match(shell, new RegExp(`label: '${label}'`));
  }
  assert.doesNotMatch(shell, /ConnectionsScreen/);
  assert.doesNotMatch(shell, /label: 'Connect'/);
  assert.equal(
    fs.existsSync('lib/screens/connections/connections_screen.dart'),
    false,
  );
});

test('Connections route redirects to My Circle', () => {
  assert.match(shell, /tabIndexForRoute/);
  assert.match(shell, /'\/connections'.*=> 1/s);
});

test('My Circle tab carries the invitation badge and SR label', () => {
  assert.match(shell, /invitations waiting/);
  assert.match(shell, /Badge\(/);
  assert.match(shell, /loadInvitationCount/);
});

test('shell app bars wear the shared night-sky band', () => {
  assert.match(shell, /flexibleSpace: const OrbitNightSky\(\)/);
  assert.match(shell, /OrbitNightSky/);
});

test('roster pins both views, the switcher, and view-named empty copy', () => {
  assert.match(myCircle, /All connections ·/);
  assert.match(myCircle, /This Circle ·/);
  assert.match(myCircle, /SegmentedButton<bool>/);
  assert.match(myCircle, /No one matches in/);
  assert.match(myCircle, /_rosterAllConnections/);
  assert.match(myCircle, /is just you/);
});

test('profile Message and End actions are gated on the confirmed-connection signal', () => {
  const guards = profile.match(
    /!widget\.isConfirmedConnection\) return;/g,
  );
  assert.ok(guards && guards.length >= 2);
  assert.match(profile, /MessagingService\(\)\.ensureConversation\(_uid\)/);
  assert.match(
    profile,
    /_connections\.endConnection\(\s*_uid,\s*farewellNote:/,
  );
  // The signal is passed in by callers that know it; it is never
  // guessed from conversationId alone.
  assert.match(myCircle, /connectedUids\.contains\(_uidOf\(person\)\)/);
});
