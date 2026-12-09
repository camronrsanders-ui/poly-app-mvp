import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/circle/my_circle_screen.dart';
import 'package:polycircle/services/circle_membership_service.dart';
import 'package:polycircle/services/profile_media_service.dart';
import 'package:polycircle/widgets/celestial_portrait.dart';
import 'package:polycircle/widgets/polycircle_spatial_orbit.dart';

// Fix J — founder device report (Dec 9, physical iPhone): in My
// Circle he switched to the Chosen Family world, held down on a
// profile to peek — after the peek, ALL the planets got smaller
// and did NOT change back until he switched tabs and came back.
//
// Diagnosis (measured on unmodified main; see PR #141): the peek
// itself moves nothing. The orbit's stage in the plain layout is
// the Column remainder after the focused person's glass panel
// takes its natural height, and the orbit composition is
// steeply height-sensitive in the 180-330px band — so when
// focus lands on a person whose panel is taller (here Theo's
// headline adds one line, +26px of panel), the stage loses
// those 26px and every portrait collapses (measured: orbit
// 240 -> 214px tall, focused portrait 48.0 -> 28.4px at
// 393x800). The shrink persists exactly while that person
// stays focused; a tab switch recreates the screen, which is
// why it "fixed" it for the founder.
//
// These tests run the founder's sequence and pin the invariant
// the fix must hold: within a world, planet geometry is
// identical before the peek, during it, after it, and after
// focusing the peeked person — with no navigation or rebuild
// in between.

Map<String, dynamic> person(
  String uid,
  String name, {
  bool medium = false,
  bool tall = false,
}) =>
    <String, dynamic>{
      'uid': uid,
      'displayName': name,
      'age': 30,
      if (medium || tall) ...<String, dynamic>{
        'city': 'Somerville',
        'region': 'MA',
        'relationshipStructure': 'Polyamorous',
        'relationshipStatus': 'Connected',
      },
      if (tall) ...<String, dynamic>{
        'headline': 'Community-minded',
      },
    };

const _cfIds = <String>['jordan', 'mia', 'noah', 'lena', 'theo'];

Future<void> pumpScreen(
  WidgetTester tester, {
  required Size size,
  required double insetTop,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.light(),
      darkTheme: ThemeData.dark(),
      themeMode: ThemeMode.light,
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            padding: EdgeInsets.only(top: insetTop),
          ),
          child: child!,
        );
      },
      home: Scaffold(
        body: MyCircleScreen(
          uidProvider: () => 'owner-1',
          enableIdleOrbit: false,
          loadConnections: () async => [
            person('mia', 'Mia'),
            person('jordan', 'Jordan', medium: true),
            person('noah', 'Noah'),
            person('lena', 'Lena'),
            person('theo', 'Theo Bennett-James', tall: true),
            person('avery', 'Avery'),
          ],
          loadProfile: (uid) async => <String, dynamic>{
            'displayName': 'Cam',
          },
          loadSnapshot: () async => const CircleMembershipSnapshot(
            circles: [
              CircleSummary(
                circleId: 'circle-1',
                name: 'Chosen Family',
                ownerUid: 'jordan',
                role: 'member',
                memberCount: 6,
                members: <Map<String, dynamic>>[
                  <String, dynamic>{'uid': 'jordan'},
                  <String, dynamic>{'uid': 'mia'},
                  <String, dynamic>{'uid': 'noah'},
                  <String, dynamic>{'uid': 'lena'},
                  <String, dynamic>{'uid': 'theo'},
                ],
              ),
            ],
            invites: [],
            archivedCircles: [],
          ),
          loadVisiblePhotos: (uid) async => const <VisibleProfilePhoto>[],
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder portraitOf(String id) => find.descendant(
      of: find.byKey(ValueKey<String>(id)),
      matching: find.byType(CelestialPortrait),
    );

Map<String, Rect> planetRects(WidgetTester tester) {
  final rects = <String, Rect>{};
  for (final id in _cfIds) {
    final portrait = portraitOf(id);
    if (portrait.evaluate().isEmpty) continue;
    rects[id] = tester.getRect(portrait);
  }
  return rects;
}

String describe(WidgetTester tester, Map<String, Rect> rects) {
  final orbit = find.byWidgetPredicate(
    (widget) => widget is PolycircleSpatialOrbit,
  );
  final orbitSize =
      orbit.evaluate().isEmpty ? 'none' : '${tester.getSize(orbit.first)}';
  final scroll = find.byType(SingleChildScrollView).evaluate().isNotEmpty;
  final planets = rects.entries
      .map((entry) => '${entry.key}@${entry.value.topLeft} '
          '${entry.value.width}x${entry.value.height}')
      .join(', ');
  return 'orbit=$orbitSize scroll=$scroll [$planets]';
}

Future<void> founderSequence(
  WidgetTester tester, {
  required String caseLabel,
}) async {
  // Entry world is My Circle (focused: Mia). Verify, then switch
  // to Chosen Family exactly as the founder did.
  expect(
    find.text('Mia, 30'),
    findsOneWidget,
    reason: '$caseLabel: entry world must be My Circle (Mia focused)',
  );
  await tester.tap(find.text('Chosen Family'));
  await tester.pump(const Duration(milliseconds: 700));
  await tester.pumpAndSettle();
  expect(
    find.text('Jordan, 30'),
    findsOneWidget,
    reason: '$caseLabel: active world must be Chosen Family '
        '(Jordan focused) after the switch',
  );

  final before = planetRects(tester);
  expect(
    before.length,
    _cfIds.length,
    reason: '$caseLabel: every Chosen Family planet rendered '
        'before the peek; ${describe(tester, before)}',
  );
  final orbitRect = tester.getRect(
    find.byWidgetPredicate(
      (widget) => widget is PolycircleSpatialOrbit,
    ),
  );
  expect(
    orbitRect.contains(tester.getCenter(portraitOf('theo'))),
    isTrue,
    reason: '$caseLabel: the peek target (Theo) must be in view '
        'inside the orbit; ${describe(tester, before)}',
  );

  // The founder's hold: peek Theo, then release.
  final gesture = await tester.startGesture(
    tester.getCenter(portraitOf('theo')),
  );
  await tester.pump(const Duration(milliseconds: 400));
  expect(
    find.byKey(const ValueKey('orbit-peek-overlay')),
    findsOneWidget,
    reason: '$caseLabel: the peek card itself must appear',
  );
  final during = planetRects(tester);
  expect(
    during,
    before,
    reason: '$caseLabel: geometry changed WHILE the peek was open.'
        '\nbefore: ${describe(tester, before)}'
        '\nduring: ${describe(tester, during)}',
  );
  await gesture.up();
  await tester.pumpAndSettle();
  final afterPeek = planetRects(tester);
  expect(
    afterPeek,
    before,
    reason: '$caseLabel: geometry changed after the peek closed.'
        '\nbefore: ${describe(tester, before)}'
        '\nafter: ${describe(tester, afterPeek)}',
  );

  // Focusing the peeked person (the natural next touch) must not
  // resize the world either: Theo's panel is taller than
  // Jordan's, and on unmodified main the stage — and with it
  // every portrait — shrinks here and stays shrunk.
  await tester.tap(portraitOf('theo'));
  await tester.pumpAndSettle();
  expect(
    find.text('Theo Bennett-James, 30'),
    findsOneWidget,
    reason: '$caseLabel: Theo must be focused after the tap',
  );
  final afterFocus = planetRects(tester);
  expect(
    afterFocus,
    before,
    reason: '$caseLabel: focusing the peeked person shrank the '
        'world.\nbefore: ${describe(tester, before)}'
        '\nafter focus: ${describe(tester, afterFocus)}',
  );

  // And focusing back must restore exactly the same geometry.
  await tester.tap(portraitOf('jordan'));
  await tester.pumpAndSettle();
  final restored = planetRects(tester);
  expect(
    restored,
    before,
    reason: '$caseLabel: geometry did not restore on focusing '
        'back.\nbefore: ${describe(tester, before)}'
        '\nrestored: ${describe(tester, restored)}',
  );
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets(
    'Fix J: switch, peek, and focus keep Chosen Family geometry '
    '(393x800)',
    (tester) async {
      await pumpScreen(
        tester,
        size: const Size(393, 800),
        insetTop: 59,
      );
      await founderSequence(tester, caseLabel: '393x800');
    },
  );

  testWidgets(
    'Fix J: switch, peek, and focus keep Chosen Family geometry '
    '(393x780)',
    (tester) async {
      await pumpScreen(
        tester,
        size: const Size(393, 780),
        insetTop: 59,
      );
      await founderSequence(tester, caseLabel: '393x780');
    },
  );

  testWidgets(
    'Fix J: switch, peek, and focus keep Chosen Family geometry '
    '(393x852)',
    (tester) async {
      await pumpScreen(
        tester,
        size: const Size(393, 852),
        insetTop: 0,
      );
      await founderSequence(tester, caseLabel: '393x852');
    },
  );
}
