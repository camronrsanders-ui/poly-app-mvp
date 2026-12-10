import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/circle/my_circle_screen.dart';
import 'package:polycircle/services/circle_membership_service.dart';
import 'package:polycircle/services/profile_media_service.dart';
import 'package:polycircle/widgets/celestial_portrait.dart';
import 'package:polycircle/widgets/polycircle_spatial_orbit.dart';

// TEMPORARY diagnostic #3 for Fix J (not part of the fix):
// dumps the accept-reload portrait inventory and the compact
// roster sheet inventory. Always fails; the text is the data.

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

List<Map<String, dynamic>> connections() => [
      person('mia', 'Mia'),
      person('jordan', 'Jordan', medium: true),
      person('noah', 'Noah'),
      person('lena', 'Lena'),
      person('theo', 'Theo Bennett-James', tall: true),
      person('avery', 'Avery'),
    ];

String portraitInventory(WidgetTester tester, List<String> ids) {
  final parts = <String>[];
  for (final id in ids) {
    final portrait = find.descendant(
      of: find.byKey(ValueKey<String>(id)),
      matching: find.byType(CelestialPortrait),
    );
    parts.add('$id:${portrait.evaluate().length}');
  }
  return parts.join(' ');
}

String allTexts(WidgetTester tester) {
  final texts = <String>[];
  for (final element in find.byType(Text).evaluate()) {
    final widget = element.widget as Text;
    texts.add(widget.data ?? '<null>');
  }
  return texts.join(' | ');
}

void main() {
  testWidgets('diag3 A: accept-reload portrait inventory', (tester) async {
    tester.view.physicalSize = const Size(393, 800);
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
            loadConnections: () async => connections(),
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
              invites: [
                CircleInviteSummary(
                  inviteId: 'invite-1',
                  circleId: 'circle-1',
                  circleName: 'Chosen Family',
                  inviterUid: 'jordan',
                ),
              ],
              archivedCircles: [],
            ),
            loadVisiblePhotos: (uid) async => const <VisibleProfilePhoto>[],
            respondToInviteAction: ({
              required String inviteId,
              required bool accept,
            }) async =>
                accept,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final out = StringBuffer();
    out.writeln(
      'entry: ${portraitInventory(tester, [
            'mia',
            'jordan',
            'noah',
            'lena',
            'theo',
            'avery'
          ])}',
    );
    await tester.tap(find.text('Accept'));
    await tester.pumpAndSettle();
    final orbit = find.byWidgetPredicate(
      (widget) => widget is PolycircleSpatialOrbit,
    );
    out.writeln(
      'after accept: orbit=${orbit.evaluate().length} '
      'size=${orbit.evaluate().isEmpty ? 'none' : tester.getSize(orbit.first)}',
    );
    out.writeln(
      'portraits: ${portraitInventory(tester, [
            'jordan',
            'mia',
            'noah',
            'lena',
            'theo'
          ])}',
    );
    out.writeln('texts: ${allTexts(tester)}');
    out.writeln('exception: ${tester.takeException()}');
    fail(out.toString());
  });

  testWidgets('diag3 B: compact roster sheet inventory', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        themeMode: ThemeMode.light,
        home: Scaffold(
          body: MyCircleScreen(
            uidProvider: () => 'owner-1',
            enableIdleOrbit: false,
            loadConnections: () async => connections(),
            loadProfile: (uid) async => <String, dynamic>{
              'displayName': 'Cam',
            },
            loadSnapshot: () async => const CircleMembershipSnapshot(
              circles: [],
              invites: [],
              archivedCircles: [],
            ),
            loadVisiblePhotos: (uid) async => const <VisibleProfilePhoto>[],
            openSafetyAction: () async {},
            openProfileAction: (person) async => null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final out = StringBuffer();
    out.writeln('exception after load: ${tester.takeException()}');
    final everyone = find.text('Everyone · 6');
    out.writeln('everyone found: ${everyone.evaluate().length}');
    await tester.ensureVisible(everyone);
    await tester.pumpAndSettle();
    await tester.tap(everyone);
    await tester.pumpAndSettle();
    out.writeln('exception after sheet: ${tester.takeException()}');
    out.writeln('texts: ${allTexts(tester)}');
    fail(out.toString());
  });
}
