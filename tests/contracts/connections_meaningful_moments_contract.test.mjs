import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';

// Cycle 4 C4-1: the Connections tab is removed and its capabilities
// are homed in My Circle (the merged people surface) and on the
// person's profile (Ruling 1). This contract file keeps its name
// for history; its assertions now pin the merged surface. The full
// migration proof is docs/cycle-4/c4-1-capability-inventory.md.

const myCircle = fs.readFileSync(
  'lib/screens/circle/my_circle_screen.dart',
  'utf8',
);

const profile = fs.readFileSync(
  'lib/screens/profile/profile_detail_screen.dart',
  'utf8',
);

const messages = fs.readFileSync(
  'lib/screens/messages/messages_screen.dart',
  'utf8',
);

const shell = fs.readFileSync(
  'lib/screens/main_shell.dart',
  'utf8',
);

test('Merged My Circle surface owns the people experience', () => {
  assert.equal(
    fs.existsSync('lib/screens/connections/connections_screen.dart'),
    false,
    'The Connections screen must stay removed.',
  );
  assert.match(myCircle, /All connections/);
  assert.match(myCircle, /This Circle/);
  assert.match(myCircle, /Manage relationships/);
  assert.match(myCircle, /You're invited to join/);
  assert.match(myCircle, /No one matches in/);
});

test('Profile preserves trusted connection actions (Ruling 1)', () => {
  assert.match(profile, /isConfirmedConnection/);
  assert.match(profile, /ensureConversation/);
  assert.match(profile, /endConnection/);
  assert.match(myCircle, /isConfirmedConnection: isConfirmedConnection/);
  assert.match(myCircle, /showConnectAction: false/);
});

test('Merged surface carries no out-of-conversation check-in entry and no invented message content', () => {
  assert.doesNotMatch(myCircle, /'Check in'/);
  assert.doesNotMatch(profile, /'Check in'/);
  assert.match(messages, /start a chat from My Circle/);
  assert.doesNotMatch(messages, /Connections tab/);
});

test('Four-tab shell owns its headers without regressing Discover styling', () => {
  assert.match(shell, /final discoverSelected = _index == 0;/);
  assert.match(
    shell,
    /final ownsItsHeader = discoverSelected \|\| _index == 1;/,
  );
  assert.match(
    shell,
    /MyCircleScreen\(onFindPeople: \(\) => _selectTab\(0\)\)/,
  );
  assert.doesNotMatch(shell, /ConnectionsScreen/);
  assert.match(shell, /_MainNavigation\(/);
  assert.match(shell, /immersive: discoverSelected/);
  assert.match(shell, /discover-dark-navigation/);
});
