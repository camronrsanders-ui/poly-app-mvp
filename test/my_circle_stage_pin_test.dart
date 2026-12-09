import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/circle/my_circle_screen.dart';
import 'package:polycircle/services/circle_membership_service.dart';
import 'package:polycircle/services/profile_media_service.dart';
import 'package:polycircle/widgets/celestial_portrait.dart';
import 'package:polycircle/widgets/polycircle_spatial_orbit.dart';
import 'package:polycircle/widgets/safety_entry_button.dart';

// Fix J, Addendum 26 evidence: the stage pin's behavior under
// (1) a same-roster data refresh that changes panel heights,
// (2) a large-roster world switch, and (3) the compact
// viewports where the orbit cannot show portraits at all —
// there the roster and Safety paths must carry the surface.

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

Finder orbitFinder() => find.byWidgetPredicate(
      (widget) => widget is PolycircleSpatialOrbit,
    );

double orbitHeight(WidgetTester tester) =>
    tester.getSize(orbitFinder()).height;

Finder portraitOf(String id) => find.descendant(
      of: find.byKey(ValueKey<String>(id)),
      matching: find.byType(CelestialPortrait),
    );

List<double> sortedWidths(WidgetTester tester, List<String> ids) {
  final widths = <double>[];
  for (final id in ids) {
    final portrait = portraitOf(id);
    if (portrait.evaluate().isEmpty) continue;
    widths.add(tester.getSize(portrait).width);
  }
  return widths..sort();
}

void main() {
  testWidgets(
    'stage pin: a same-roster refresh that changes panel '
    'heights remeasures',
    (tester) async {
      var theoTall = true;
      var accepted = 0;
      tester.view.physicalSize = const Size(393, 800);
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
                person('theo', 'Theo Bennett-James', tall: theoTall),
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
              loadVisiblePhotos: (uid) async =>
                  const <VisibleProfilePhoto>[],
              respondToInviteAction: ({
                required String inviteId,
                required bool accept,
              }) async {
                accepted++;
                return accept;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Accepting reloads the surface onto Chosen Family with
      // Theo's tall panel in the roster.
      await tester.tap(find.text('Accept'));
      await tester.pumpAndSettle();
      expect(accepted, 1);
      expect(find.text('Jordan, 30'), findsOneWidget);
      final tallPinHeight = orbitHeight(tester);

      // The pin holds for the tallest panel's focus.
      await tester.tap(portraitOf('theo'));
      await tester.pumpAndSettle();
      expect(
        orbitHeight(tester),
        tallPinHeight,
        reason: 'the stage must stay pinned at the tall-panel '
            'height when Theo is focused',
      );
      await tester.tap(portraitOf('jordan'));
      await tester.pumpAndSettle();

      // Same roster, changed content: Theo's headline (and
      // with it his panel's extra line) is gone after the
      // refresh. The pin must remeasure — the stage grows to
      // the new tallest panel's pin.
      theoTall = false;
      await tester.tap(find.text('Accept'));
      await tester.pumpAndSettle();
      expect(accepted, 2);
      expect(find.text('Jordan, 30'), findsOneWidget);
      final refreshedHeight = orbitHeight(tester);
      expect(
        refreshedHeight,
        greaterThan(tallPinHeight + 10),
        reason: 'the stage must re-pin once the tallest panel '
            'shrinks (was $tallPinHeight, now $refreshedHeight); '
            'a stale pin would keep the old height',
      );

      // And the refreshed pin holds under focus changes too.
      await tester.tap(portraitOf('theo'));
      await tester.pumpAndSettle();
      expect(
        orbitHeight(tester),
        refreshedHeight,
        reason: 'the refreshed stage must stay pinned when '
            'Theo is focused',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'stage pin: a 12-person world switch settles promptly and '
    'pins',
    (tester) async {
      final ids = [for (var i = 1; i <= 12; i++) 'p$i'];
      tester.view.physicalSize = const Size(393, 800);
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
                for (var i = 1; i <= 12; i++)
                  person(
                    'p$i',
                    'Person $i',
                    medium: i.isOdd,
                    tall: i == 12,
                  ),
              ],
              loadProfile: (uid) async => <String, dynamic>{
                'displayName': 'Cam',
              },
              loadSnapshot: () async => CircleMembershipSnapshot(
                circles: [
                  CircleSummary(
                    circleId: 'circle-big',
                    name: 'Big Circle',
                    ownerUid: 'p1',
                    role: 'member',
                    memberCount: 13,
                    members: <Map<String, dynamic>>[
                      for (var i = 1; i <= 12; i++)
                        <String, dynamic>{'uid': 'p$i'},
                    ],
                  ),
                ],
                invites: const [],
                archivedCircles: const [],
              ),
              loadVisiblePhotos: (uid) async =>
                  const <VisibleProfilePhoto>[],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      String signature() {
        final parts = <String>[];
        for (final id in ids) {
          final portrait = portraitOf(id);
          if (portrait.evaluate().isEmpty) {
            parts.add('$id:absent');
          } else {
            final rect = tester.getRect(portrait);
            parts.add('$id:${rect.width}@${rect.topLeft}');
          }
        }
        return parts.join('|');
      }

      await tester.tap(find.text('Big Circle'));
      var frames = 0;
      var settled = false;
      var sawMeasurement = false;
      String? previous;
      while (frames < 200) {
        await tester.pump(const Duration(milliseconds: 16));
        frames++;
        final copies = find
            .text('Person 1, 30', skipOffstage: false)
            .evaluate()
            .length;
        // The new world's measurement stack is the proof the
        // switch actually happened (the two worlds share a
        // roster, so their geometry alone cannot say so).
        if (copies == 2) {
          sawMeasurement = true;
        }
        final current = signature();
        // Settled: the new world's measurement was seen and
        // is gone again (the pin has landed and the stack is
        // removed), every portrait is rendered, and geometry
        // is stable.
        if (sawMeasurement &&
            !current.contains('absent') &&
            copies == 1) {
          if (current == previous) {
            settled = true;
            break;
          }
          previous = current;
        }
      }
      expect(
        settled,
        isTrue,
        reason: 'the 12-person world did not settle within '
            '200 frames',
      );
      expect(
        frames,
        lessThanOrEqualTo(150),
        reason: 'the 12-person world switch took $frames '
            'frames to settle; the world travel (~39) and the '
            'entrance (~42) account for most of that, and the '
            'panel measurement is one offstage frame — a '
            'visible pay-for-it cost would blow this bound',
      );

      // The pin engaged for the big roster: focusing the
      // tallest panel changes nothing.
      final beforeHeight = orbitHeight(tester);
      final beforeWidths = sortedWidths(tester, ids);
      await tester.tap(portraitOf('p12'));
      await tester.pumpAndSettle();
      expect(
        orbitHeight(tester),
        beforeHeight,
        reason: 'the big world stage must stay pinned when '
            'its tallest panel is focused',
      );
      expect(
        sortedWidths(tester, ids),
        beforeWidths,
        reason: 'the big world composition must not change '
            'when its tallest panel is focused',
      );
      expect(tester.takeException(), isNull);
    },
  );

  Future<void> compactUsability(
    WidgetTester tester, {
    required Size size,
    required double textScale,
    required String label,
  }) async {
    var safetyOpened = false;
    String? openedUid;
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
            loadSnapshot: () async =>
                const CircleMembershipSnapshot(
              circles: [],
              invites: [],
              archivedCircles: [],
            ),
            loadVisiblePhotos: (uid) async =>
                const <VisibleProfilePhoto>[],
            openSafetyAction: () async {
              safetyOpened = true;
            },
            openProfileAction: (person) async {
              openedUid = person['uid']?.toString();
              return null;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // In these viewports the compact layout cannot show
    // portraits (the measured scroll stage falls below the
    // composition's viability height — pre-existing behavior,
    // unchanged by Fix J). Safety and the roster are the
    // designed paths through the surface here, and both must
    // work. Safety first, while the page is at its top.
    final safety = find.byType(SafetyEntryButton);
    expect(
      safety,
      findsOneWidget,
      reason: '$label: the Safety entry must be present',
    );
    await tester.tap(safety);
    await tester.pump();
    expect(
      safetyOpened,
      isTrue,
      reason: '$label: the Safety entry must open Safety',
    );

    // The roster lists everyone and opens a profile — no
    // portrait required.
    final everyone = find.text('Everyone · 6');
    await tester.ensureVisible(everyone);
    await tester.pumpAndSettle();
    await tester.tap(everyone);
    await tester.pumpAndSettle();
    for (final name in [
      'Mia',
      'Jordan',
      'Noah',
      'Lena',
      'Theo Bennett-James',
      'Avery',
    ]) {
      expect(
        find.text(name),
        findsOneWidget,
        reason: '$label: the roster must list $name',
      );
    }
    await tester.tap(find.text('Theo Bennett-James'));
    await tester.pumpAndSettle();
    expect(
      openedUid,
      'theo',
      reason: '$label: a person must open from the roster',
    );
    expect(tester.takeException(), isNull);
  }

  testWidgets(
    'compact 320x640: roster and Safety carry the surface',
    (tester) async {
      await compactUsability(
        tester,
        size: const Size(320, 640),
        textScale: 1.0,
        label: '320x640',
      );
    },
  );

  testWidgets(
    'compact 393x769 at 1.3x text: roster and Safety carry '
    'the surface',
    (tester) async {
      await compactUsability(
        tester,
        size: const Size(393, 769),
        textScale: 1.3,
        label: '393x769 @1.3',
      );
    },
  );
}
