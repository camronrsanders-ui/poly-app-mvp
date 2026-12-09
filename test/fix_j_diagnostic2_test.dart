import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/circle/my_circle_screen.dart';
import 'package:polycircle/services/circle_membership_service.dart';
import 'package:polycircle/services/profile_media_service.dart';
import 'package:polycircle/widgets/celestial_portrait.dart';
import 'package:polycircle/widgets/polycircle_spatial_orbit.dart';

// TEMPORARY diagnostic #2 for Fix J (not part of the fix): hunts
// the steep stage-height band and tests the focus-change hop —
// switch worlds, settle, peek one person, then TAP that person
// (focus change to a taller panel) and tap back, dumping orbit
// box, layout mode, and portrait sizes at every step. Always
// fails; the failure message IS the data.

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
            padding: const EdgeInsets.only(top: 59),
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

String snap(WidgetTester tester, String label, List<String> ids) {
  final orbit = find.byWidgetPredicate(
    (widget) => widget is PolycircleSpatialOrbit,
  );
  final orbitSize =
      orbit.evaluate().isEmpty ? 'none' : '${tester.getSize(orbit.first)}';
  final scroll = find.byType(SingleChildScrollView).evaluate().isNotEmpty;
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

Finder portraitOf(String id) => find.descendant(
      of: find.byKey(ValueKey<String>(id)),
      matching: find.byType(CelestialPortrait),
    );

void main() {
  testWidgets('fix-j diagnostic 2: steep band + focus hop', (tester) async {
    final out = StringBuffer();
    for (final height in <double>[780, 800, 820, 840]) {
      out.writeln('=== cfg 393x$height ts=1.0 inset=59');
      await pumpScreen(tester, size: Size(393, height));
      out.writeln(snap(tester, 'entry(mine)', const ['mia', 'theo']));
      await tester.tap(find.text('Chosen Family'));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      out.writeln(snap(tester, 'cf-settled', _cfIds));
      final theoPortrait = portraitOf('theo');
      if (theoPortrait.evaluate().isEmpty) {
        out.writeln('theo absent; sequence skipped');
        continue;
      }
      final gesture = await tester.startGesture(
        tester.getCenter(theoPortrait.first),
      );
      await tester.pump(const Duration(milliseconds: 400));
      out.writeln(snap(tester, 'during-peek(theo)', _cfIds));
      await gesture.up();
      await tester.pumpAndSettle();
      out.writeln(snap(tester, 'after-peek(theo)', _cfIds));
      await tester.tap(portraitOf('theo').first);
      await tester.pumpAndSettle();
      out.writeln(snap(tester, 'after-tap(theo)', _cfIds));
      await tester.tap(portraitOf('jordan').first);
      await tester.pumpAndSettle();
      out.writeln(snap(tester, 'after-tap(jordan)', _cfIds));
    }
    fail(out.toString());
  });
}
