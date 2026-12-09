import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/circle/my_circle_screen.dart';
import 'package:polycircle/services/circle_membership_service.dart';
import 'package:polycircle/services/profile_media_service.dart';
import 'package:polycircle/widgets/celestial_portrait.dart';
import 'package:polycircle/widgets/polycircle_spatial_orbit.dart';

// TEMPORARY diagnostic for Fix J (not part of the fix): dumps the
// orbit box, the layout mode, and planet sizes at every step of
// the founder's sequence across a grid of geometries, so the
// layer that moves is visible in the CI log. This test always
// fails; the failure message IS the data.

Map<String, dynamic> person(
  String uid,
  String name, {
  bool tall = false,
}) =>
    <String, dynamic>{
      'uid': uid,
      'displayName': name,
      'age': 30,
      if (tall) ...<String, dynamic>{
        'city': 'Somerville',
        'region': 'MA',
        'relationshipStructure': 'Polyamorous',
        'relationshipStatus': 'Connected',
        'headline': 'Community-minded',
      },
    };

const _cfIds = <String>['jordan', 'mia', 'noah', 'lena', 'theo'];

Future<void> pumpScreen(
  WidgetTester tester, {
  required Size size,
  required double textScale,
  required double insetTop,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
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
            person('jordan', 'Alexandria Jordan', tall: true),
            person('noah', 'Noah'),
            person('lena', 'Lena'),
            person('theo', 'Theo'),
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

String snap(WidgetTester tester, String label, List<String> ids) {
  final orbit = find.byWidgetPredicate(
    (widget) => widget is PolycircleSpatialOrbit,
  );
  final orbitSize =
      orbit.evaluate().isEmpty ? 'none' : '${tester.getSize(orbit.first)}';
  final scroll =
      find.byType(SingleChildScrollView).evaluate().isNotEmpty;
  final parts = <String>[];
  for (final id in ids) {
    final portrait = find.descendant(
      of: find.byKey(ValueKey<String>(id)),
      matching: find.byType(CelestialPortrait),
    );
    parts.add(
      portrait.evaluate().isEmpty
          ? '$id:absent'
          : '$id:${tester.getSize(portrait.first)}',
    );
  }
  return '$label orbit=$orbitSize scroll=$scroll [${parts.join(' ')}]';
}

void main() {
  testWidgets('fix-j diagnostic dump', (tester) async {
    final out = StringBuffer();
    final configs = <(Size, double, double)>[
      (const Size(393, 852), 1.0, 0),
      (const Size(393, 769), 1.0, 59),
      (const Size(393, 710), 1.0, 59),
      (const Size(393, 769), 1.15, 59),
      (const Size(393, 769), 1.3, 59),
      (const Size(360, 740), 1.0, 24),
    ];
    for (final (size, textScale, insetTop) in configs) {
      final label = 'cfg ${size.width}x${size.height} ts=$textScale '
          'inset=$insetTop';
      out.writeln('=== $label');
      await pumpScreen(
        tester,
        size: size,
        textScale: textScale,
        insetTop: insetTop,
      );
      out.writeln(snap(tester, 'entry(mine)', const ['mia', 'theo']));
      await tester.tap(find.text('Chosen Family'));
      await tester.pump(const Duration(milliseconds: 350));
      out.writeln(snap(tester, 'mid-travel', _cfIds));
      await tester.pump(const Duration(milliseconds: 400));
      out.writeln(snap(tester, 'travel-done', _cfIds));
      await tester.pumpAndSettle();
      out.writeln(snap(tester, 'settled', _cfIds));
      final portrait = find.descendant(
        of: find.byKey(const ValueKey<String>('theo')),
        matching: find.byType(CelestialPortrait),
      );
      if (portrait.evaluate().isEmpty) {
        out.writeln('theo absent; peek skipped');
        continue;
      }
      final gesture = await tester.startGesture(
        tester.getCenter(portrait.first),
      );
      await tester.pump(const Duration(milliseconds: 400));
      out.writeln(
        'peek overlay: '
        '${find.byKey(const ValueKey('orbit-peek-overlay')).evaluate().isNotEmpty}',
      );
      out.writeln(snap(tester, 'during-peek', _cfIds));
      await gesture.up();
      await tester.pumpAndSettle();
      out.writeln(snap(tester, 'after-peek', _cfIds));
    }
    fail(out.toString());
  });
}
