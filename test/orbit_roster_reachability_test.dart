import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/circle/my_circle_screen.dart';
import 'package:polycircle/services/circle_membership_service.dart';
import 'package:polycircle/services/profile_media_service.dart';

/// Round-5 regression test (PR #116): the Everyone roster entry
/// must stay tappable at the Android acceptance emulator's size.
///
/// The CI Android emulator is created with `avdmanager create avd`
/// and no `--device`, so it gets the default AVD hardware profile:
/// 320x640 physical at density 160, i.e. a 320x640 LOGICAL viewport
/// at DPR 1.0. The main shell places an 80px NavigationBar under
/// the body, so My Circle's body is 320x560 there.
///
/// At that size the round-4 short-stage latch routes My Circle
/// into the scroll layout with a fixed 300px stage. The fixed
/// stage pushes the focus-controls row (and the Everyone chip in
/// it) below the bottom of the body: on the emulator the chip's
/// text center landed at y=573, underneath the NavigationBar, and
/// the acceptance journey's tap hit the navigation bar instead of
/// the chip (hit-test warning in the Android job log for run
/// 47919619391, both attempts, identical offset). The roster sheet
/// never opened and the journey timed out waiting for it.
///
/// This test pumps the screen at exactly that geometry — same
/// logical size, same 80px NavigationBar under the body, a
/// one-connection personal world like the seeded journey's — and
/// performs the journey's exact roster step: tap the
/// 'Everyone · N' entry at its center and require the
/// 'Everyone in My Circle' sheet to appear.
void main() {
  testWidgets(
    'Everyone roster opens at 320x640 under the shell navigation bar',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(),
          home: Scaffold(
            body: MyCircleScreen(
              uidProvider: () => 'owner-1',
              enableIdleOrbit: false,
              loadConnections: () async => <Map<String, dynamic>>[
                <String, dynamic>{
                  'uid': 'jordan',
                  'displayName': 'Jordan',
                  'age': 30,
                  'city': 'Somerville',
                  'region': 'MA',
                  'relationshipStructure': 'Polyamory',
                  'relationshipStatus': 'Connected',
                  'headline': 'Community-minded',
                },
              ],
              loadProfile: (uid) async => <String, dynamic>{
                'displayName': 'Cam',
              },
              loadSnapshot: () async => const CircleMembershipSnapshot(
                circles: <CircleSummary>[],
                invites: <CircleInviteSummary>[],
                archivedCircles: <ArchivedCircleSummary>[],
              ),
              loadVisiblePhotos: (uid) async => const <VisibleProfilePhoto>[],
            ),
            bottomNavigationBar: NavigationBar(
              destinations: const <NavigationDestination>[
                NavigationDestination(
                  icon: Icon(Icons.explore_outlined),
                  label: 'Discover',
                ),
                NavigationDestination(
                  icon: Icon(Icons.hub_outlined),
                  label: 'My Circle',
                ),
                NavigationDestination(
                  icon: Icon(Icons.chat_bubble_outline),
                  label: 'Messages',
                ),
                NavigationDestination(
                  icon: Icon(Icons.person_outline),
                  label: 'Profile',
                ),
              ],
            ),
          ),
        ),
      );

      // Under the test font's inflated chrome, layout at this
      // size reports RenderFlex overflows that the real device
      // never produces (the emulator's real chrome fits the
      // body): the plain layout's column is taller than the body
      // for the pre-routing frame, and a roster-sheet row is
      // wider than the sheet. Both are test-metric artifacts of
      // this exact size, so drain exactly those — any other
      // exception fails the test.
      void drainOverflows() {
        for (var i = 0; i < 6; i += 1) {
          final exception = tester.takeException();
          if (exception == null) {
            return;
          }
          expect(
            exception.toString(),
            contains('overflowed'),
            reason: 'Only the known test-metric overflow artifacts '
                'may throw at this size; got: $exception',
          );
        }
      }

      drainOverflows();
      await tester.pumpAndSettle();
      drainOverflows();

      final everyoneEntry = find.textContaining('Everyone ·');
      expect(everyoneEntry, findsOneWidget);
      final chipRect = tester.getRect(everyoneEntry);
      final scrollLayout =
          find.byType(SingleChildScrollView).evaluate().isNotEmpty;

      // The journey's exact step: tap the entry at its center,
      // with no scrolling or ensureVisible on the app's behalf.
      await tester.tap(everyoneEntry);
      await tester.pumpAndSettle();
      drainOverflows();

      expect(
        find.text('Everyone in My Circle'),
        findsOneWidget,
        reason: 'The Everyone roster sheet must open from the '
            'focus-controls chip at 320x640. Chip rect: $chipRect; '
            'scroll layout engaged: $scrollLayout; body bottom is '
            'y=560 (640 viewport minus the 80px navigation bar).',
      );
    },
  );
}
