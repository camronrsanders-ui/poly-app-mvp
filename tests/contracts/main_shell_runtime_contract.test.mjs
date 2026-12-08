import fs from 'node:fs';
import path from 'node:path';
import {test} from 'node:test';
import assert from 'node:assert/strict';

const root = path.resolve(import.meta.dirname, '../..');
const shell = fs.readFileSync(path.join(root, 'lib/screens/main_shell.dart'), 'utf8');

test('main shell lazy-loads tabs instead of starting every network-backed screen at launch', () => {
  assert.match(shell, /late final List<Widget\?> _pages/);
  assert.match(shell, /_pages\[_index\] = _buildPage\(_index\)/);
  assert.match(
    shell,
    /0 => const DiscoverScreen\(\)/,
  );
  assert.match(
    shell,
    /final injectedBuilder = widget\.pageBuilder/,
  );
  assert.match(shell, /_pages\[value\] \?\?= _buildPage\(value\)/);
  assert.doesNotMatch(
    shell,
    /children:\s*const\s*\[\s*DiscoverScreen\(\),\s*ConnectionsScreen\(\),\s*CircleScreen\(\),\s*MessagesScreen\(\),\s*ProfileScreen\(\)/,
  );
});

test('every shell AppBar header carries the labeled Learn entry', () => {
  // Founder direction, 2026-12-07: a labeled Learn entry (book icon
  // + the word "Learn", via the shared LearnEntryButton) sits in the
  // shell AppBar actions on every AppBar tab, replacing the PR #103
  // icon-only Profile-only book action.
  assert.match(shell, /LearnEntryButton\(/);
  assert.doesNotMatch(shell, /_index == 3 && FeatureFlags\.learnEnabled/);
  const button = fs.readFileSync(
    path.join(root, 'lib/widgets/learn_entry_button.dart'),
    'utf8',
  );
  assert.match(button, /Icons\.menu_book_outlined/);
  assert.match(button, /Text\('Learn'\)/);
});

test('shell Safety entry is labeled and high-contrast white', () => {
  // Founder refinement, 2026-12-07: the shield entry was missed at
  // first glance because it rendered muted against the purple
  // header band — in his words a safety concern, not a style note:
  // a safety control that can't be seen is a safety failure. The
  // shell header therefore carries the shared labeled Safety entry
  // (shield + "Safety") in white on the night-sky band.
  assert.match(shell, /SafetyEntryButton\(/);
  assert.match(shell, /foregroundColor: Colors\.white/);
  const button = fs.readFileSync(
    path.join(root, 'lib/widgets/safety_entry_button.dart'),
    'utf8',
  );
  assert.match(button, /Icons\.shield_outlined/);
  assert.match(button, /Text\('Safety'\)/);
});
