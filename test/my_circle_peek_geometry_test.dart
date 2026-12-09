import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/circle/my_circle_screen.dart';
import 'package:polycircle/services/circle_membership_service.dart';
import 'package:polycircle/services/profile_media_service.dart';
import 'package:polycircle/widgets/celestial_portrait.dart';
import 'package:polycircle/widgets/polycircle_spatial_orbit.dart';

// Founder device report (Dec 9, physical iPhone): in My Circle,
// after switching to the Chosen Family world and holding on a
// planet to peek, every planet got smaller and stayed smaller
// until he switched tabs and came back. The peek itself worked.
//
// These tests exercise that exact sequence against the real
// screen and pin the geometry invariant the peek must hold: a
// planet's rendered size and position after a peek are exactly
// what they were before it, with no navigation or rebuild
// in between. Each case also records the orbit's own box and
// whether the screen took its scroll layout, so a failure names
// the layer that moved.

Map<String, dynamic> connection(
  String uid,
  String name,
) =>
    <String, dynamic>{
      'uid': uid,
      'displayName': name,
      'age': 30,
      'city': 'Somerville',
      'region': 'MA',
      'relationshipStructure': 'Polyamorous',
      'relationshipStatus': 'Connected',
      'headline': 'Community-minded',
    };

const _memberIds = <String>['jordan', 'mia', 'noah', 'lena', 'theo'];

CircleSummary chosenFamily() {
  return const CircleSummary(
    circleId: 'circle-1',
    name: 'Chosen Family',
    ownerUid: 'jordan',
    role: 'member',
    memberCount: 6,
    members: <Map<String, dynamic>>[
      <String, dynamic>{'uid': 'jordan', 'displayName': 'Jordan'},
      <String, dynamic>{'uid': 'mia', 'displayName': 'Mia'},
      <String, dynamic>{'uid': 'noah', 'displayName': 'Noah'},
      <String, dynamic>{'uid': 'lena', 'displayName': 'Lena'},
      <String, dynamic>{'uid': 'theo', 'displayName': 'Theo'},
    ],
  );
}

Future<void> pumpCircle(
  WidgetTester tester, {
  required Size size,
  double textScale = 1.0,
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
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        );
      },
      home: Scaffold(
        body: MyCircleScreen(
          uidProvider: () => 'owner-1',
          enableIdleOrbit: false,
          loadConnections: () async => [
            connection('mia', 'Mia'),
            connection('noah', 'Noah'),
            connection('lena', 'Lena'),
            connection('theo', 'Theo'),
            connection('avery', 'Avery'),
          ],
          loadProfile: (uid) async => <String, dynamic>{
            'displayName': 'Cam',
          },
          loadSnapshot: () async => CircleMembershipSnapshot(
            circles: [chosenFamily()],
            invites: const [],
            archivedCircles: const [],
          ),
          loadVisiblePhotos: (uid) async => const <VisibleProfilePhoto>[],
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder peekOverlay() => find.byKey(const ValueKey('orbit-peek-overlay'));

Map<String, Rect> planetRects(WidgetTester tester, List<String> ids) {
  final rects = <String, Rect>{};
  for (final id in ids) {
    final portrait = find.descendant(
      of: find.byKey(ValueKey<String>(id)),
      matching: find.byType(CelestialPortrait),
    );
    if (portrait.evaluate().isEmpty) continue;
    rects[id] = tester.getRect(portrait);
  }
  return rects;
}

String describe(
  Map<String, Rect> rects,
  Size orbitBox,
  bool scrollLayout,
) {
  final planets = rects.entries
      .map(
        (entry) =>
            '${entry.key}@${entry.value.topLeft} ${entry.value.width}x${entry.value.height}',
      )
      .join(', ');
  return 'orbitBox=$orbitBox scrollLayout=$scrollLayout planets=[$planets]';
}

Future<void> exercisePeek(
  WidgetTester tester, {
  required List<String> ids,
  required String holdId,
  required String caseLabel,
}) async {
  Size orbitBox() {
    final orbit = find.byWidgetPredicate(
      (widget) => widget is PolycircleSpatialOrbit,
    );
    return tester.getSize(orbit);
  }

  bool scrollLayout() =>
      find.byType(SingleChildScrollView).evaluate().isNotEmpty;

  final before = planetRects(tester, ids);
  final beforeBox = orbitBox();
  final beforeScroll = scrollLayout();
  expect(
    before.length,
    ids.length,
    reason: '$caseLabel: every planet rendered before the peek; '
        '${describe(before, beforeBox, beforeScroll)}',
  );

  final portrait = find.descendant(
    of: find.byKey(ValueKey<String>(holdId)),
    matching: find.byType(CelestialPortrait),
  );
  final gesture = await tester.startGesture(tester.getCenter(portrait));
  await tester.pump(const Duration(milliseconds: 400));
  expect(
    peekOverlay(),
    findsOneWidget,
    reason: '$caseLabel: the peek card itself must appear',
  );
  final during = planetRects(tester, ids);
  final duringBox = orbitBox();
  final duringScroll = scrollLayout();

  await gesture.up();
  await tester.pumpAndSettle();
  expect(peekOverlay(), findsNothing);
  final after = planetRects(tester, ids);
  final afterBox = orbitBox();
  final afterScroll = scrollLayout();

  expect(
    during,
    before,
    reason: '$caseLabel: planet geometry changed WHILE the peek '
        'was open.\nbefore: ${describe(before, beforeBox, beforeScroll)}'
        '\nduring: ${describe(during, duringBox, duringScroll)}',
  );
  expect(
    after,
    before,
    reason: '$caseLabel: planet geometry did not restore after '
        'the peek closed.\nbefore: ${describe(before, beforeBox, beforeScroll)}'
        '\nafter: ${describe(after, afterBox, afterScroll)}',
  );
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets(
    'peek geometry: switch to Chosen Family, peek, geometry restores '
    '(393x852)',
    (tester) async {
      await pumpCircle(tester, size: const Size(393, 852));
      await tester.tap(find.text('Chosen Family'));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      await exercisePeek(
        tester,
        ids: _memberIds,
        holdId: 'theo',
        caseLabel: '393x852',
      );
    },
  );

  testWidgets(
    'peek geometry: switch to Chosen Family, peek, geometry restores '
    '(393x769, shell body height)',
    (tester) async {
      await pumpCircle(tester, size: const Size(393, 769));
      await tester.tap(find.text('Chosen Family'));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      await exercisePeek(
        tester,
        ids: _memberIds,
        holdId: 'theo',
        caseLabel: '393x769',
      );
    },
  );

  testWidgets(
    'peek geometry: switch to Chosen Family, peek, geometry restores '
    '(320x640)',
    (tester) async {
      await pumpCircle(tester, size: const Size(320, 640));
      await tester.tap(find.text('Chosen Family'));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      await exercisePeek(
        tester,
        ids: _memberIds,
        holdId: 'theo',
        caseLabel: '320x640',
      );
    },
  );

  testWidgets(
    'peek geometry: switch to Chosen Family, peek, geometry restores '
    '(393x769, text scale 1.3)',
    (tester) async {
      await pumpCircle(
        tester,
        size: const Size(393, 769),
        textScale: 1.3,
      );
      await tester.tap(find.text('Chosen Family'));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      await exercisePeek(
        tester,
        ids: _memberIds,
        holdId: 'theo',
        caseLabel: '393x769 textScale 1.3',
      );
    },
  );

  testWidgets(
    'peek geometry: peek in My Circle world, geometry restores '
    '(393x852)',
    (tester) async {
      await pumpCircle(tester, size: const Size(393, 852));
      await exercisePeek(
        tester,
        ids: const ['mia', 'noah', 'lena', 'theo', 'avery'],
        holdId: 'theo',
        caseLabel: 'my-circle 393x852',
      );
    },
  );
}
