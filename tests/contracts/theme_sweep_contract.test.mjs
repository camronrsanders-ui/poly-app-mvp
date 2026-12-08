import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';

// Cycle 4 §3.2 rule 2 + §3.4 (ticket C4-4): the theme sweep. One
// forced-dark modal theme app-wide, the night-sky header band on the
// pushed routes the spec names, and the dead light-galaxy asset gone.

function readLib(rel) {
  return fs.readFileSync(path.join('lib', rel), 'utf8');
}

function* dartFiles(dir) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) yield* dartFiles(full);
    else if (entry.name.endsWith('.dart')) yield full;
  }
}

test('the light galaxy is referenced nowhere and the asset is removed', () => {
  const pubspec = fs.readFileSync('pubspec.yaml', 'utf8');
  assert.ok(!pubspec.includes('galaxy_light'), 'pubspec still lists galaxy_light');
  for (const file of dartFiles('lib')) {
    const src = fs.readFileSync(file, 'utf8');
    assert.ok(!src.includes('galaxy_light'), `${file} still references galaxy_light`);
  }
  assert.ok(
    !fs.existsSync('assets/circle/galaxy_light.webp'),
    'assets/circle/galaxy_light.webp still exists',
  );
  assert.ok(
    fs.existsSync('assets/circle/galaxy_dark.webp'),
    'the dark galaxy asset must remain',
  );
});

test('the app theme defines the single modal theme', () => {
  const theme = readLib('theme/app_theme.dart');
  assert.match(theme, /dialogTheme: DialogThemeData\(/);
  assert.match(theme, /bottomSheetTheme: BottomSheetThemeData\(/);
  assert.match(theme, /popupMenuTheme: PopupMenuThemeData\(/);
  // Material 3 menu items resolve labels from labelTextStyle; the pin
  // must be present or light-mode menus render dark labels on the
  // pinned dark surface.
  assert.match(theme, /labelTextStyle: WidgetStateProperty/);
  assert.match(theme, /static Widget darkModal\(/);
  // The modal chrome is pinned to the dark token set, not the
  // brightness-matched semantic set.
  assert.match(theme, /backgroundColor: overlay\.surface/);
  assert.match(theme, /modalBackgroundColor: overlay\.surface/);
  assert.match(theme, /color: overlay\.surfaceRaised/);
});

test('every spec-named pushed route wears the SkyAppBar band', () => {
  const banded = [
    'screens/messages/chat_screen.dart',
    'screens/messages/circle_conversation_screen.dart',
    'screens/messages/group_chat_screen.dart',
    'screens/safety/safety_center_screen.dart',
    'screens/onboarding/onboarding_screen.dart',
    'screens/profile/profile_detail_screen.dart',
    'screens/profile/self_profile_screen.dart',
    'screens/profile/profile_photos_screen.dart',
  ];
  for (const rel of banded) {
    assert.match(readLib(rel), /SkyAppBar\(/, `${rel} has no SkyAppBar`);
  }
});

test('every modal call site wraps its content in the dark modal theme', () => {
  const modalFiles = [
    'screens/circle/my_circle_screen.dart',
    'screens/circle/relationship_manager_screen.dart',
    'screens/discover/discover_screen.dart',
    'screens/messages/chat_screen.dart',
    'screens/messages/circle_conversation_screen.dart',
    'screens/messages/group_chat_screen.dart',
    'screens/messages/messages_screen.dart',
    'screens/messages/shared_moments_screen.dart',
    'screens/messages/shared_plans_screen.dart',
    'screens/profile/profile_detail_screen.dart',
    'screens/profile/profile_photos_screen.dart',
    'screens/profile/profile_screen.dart',
    'screens/safety/profile_photo_moderation_screen.dart',
    'screens/safety/safety_center_screen.dart',
    'screens/compliance/compliance_gate_screen.dart',
    'widgets/check_in_card.dart',
  ];
  let total = 0;
  for (const rel of modalFiles) {
    const src = readLib(rel);
    const count = (src.match(/AppTheme\.darkModal\(/g) ?? []).length;
    assert.ok(count >= 1, `${rel} has a modal call site but no darkModal wrap`);
    total += count;
  }
  // 36 expression-builder wraps + 2 block-builder sheets + the
  // Discover distance sheet + 3 picker builders.
  assert.ok(total >= 42, `expected at least 42 darkModal wraps, found ${total}`);
});
