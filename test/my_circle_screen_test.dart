import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/circle/my_circle_screen.dart';
import 'package:polycircle/services/circle_membership_service.dart';
import 'package:polycircle/services/profile_media_service.dart';
import 'package:polycircle/widgets/celestial_portrait.dart';
import 'package:polycircle/widgets/orbit_night_sky.dart';
import 'package:polycircle/widgets/polycircle_spatial_orbit.dart';

Map<String, dynamic> connection(
  String uid,
  String name, {
  String city = 'Somerville',
}) =>
    <String, dynamic>{
      'uid': uid,
      'displayName': name,
      'age': 30,
      'city': city,
      'region': 'MA',
      'relationshipStructure': 'Polyamorous',
      'relationshipStatus': 'Connected',
      'headline': 'Community-minded',
    };

/// A connection whose self-described status is deliberately
/// distinct from the basis vocabulary, so text finders can never
/// confuse the basis line ("Connected to you") with the status
/// line ("… • Open to connections").
Map<String, dynamic> openConnection(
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
      'relationshipStatus': 'Open to connections',
      'headline': 'Community-minded',
    };

/// A Circle owned by someone else — a shared Circle — with member
/// records exactly as listMyCircles serves them: {uid,
/// displayName?} and nothing else.
CircleSummary sharedCircle({
  required String name,
  required List<Map<String, dynamic>> members,
  String circleId = 'circle-1',
}) {
  return CircleSummary(
    circleId: circleId,
    name: name,
    ownerUid: 'jordan',
    role: 'member',
    memberCount: members.length + 1,
    members: members,
  );
}

Future<void> openWorld(
  WidgetTester tester,
  String worldName,
) async {
  await tester.tap(find.text(worldName));
  await tester.pump(const Duration(milliseconds: 700));
  await tester.pumpAndSettle();
}

CircleMembershipSnapshot snapshot({
  List<CircleSummary> circles = const <CircleSummary>[],
  List<CircleInviteSummary> invites = const <CircleInviteSummary>[],
  List<ArchivedCircleSummary> archivedCircles = const <ArchivedCircleSummary>[],
}) {
  return CircleMembershipSnapshot(
    circles: circles,
    invites: invites,
    archivedCircles: archivedCircles,
  );
}

Future<Map<String, dynamic>?> defaultProfile(String uid) async {
  return <String, dynamic>{
    'displayName': 'Cam',
  };
}

Future<CircleMembershipSnapshot> defaultSnapshot() async => snapshot();

Future<List<VisibleProfilePhoto>> defaultPhotos(String uid) async {
  return const <VisibleProfilePhoto>[];
}

bool isSpatialOrbit(Widget widget) {
  return widget is PolycircleSpatialOrbit<Map<String, dynamic>>;
}

Future<void> pumpCircle(
  WidgetTester tester, {
  required CircleConnectionsLoader loadConnections,
  MyCircleProfileLoader? loadProfile,
  MyCircleSnapshotLoader? loadSnapshot,
  MyCirclePhotosLoader? loadVisiblePhotos,
  MyCircleAction? openSafetyAction,
  MyCircleAction? openManagerAction,
  MyCircleProfileOpenAction? openProfileAction,
  MyCircleCreateAction? createCircleAction,
  MyCircleInviteAction? inviteMemberAction,
  MyCircleRespondAction? respondToInviteAction,
  MyCircleCircleAction? leaveCircleAction,
  MyCircleCircleAction? archiveCircleAction,
  MyCircleCircleAction? unarchiveCircleAction,
  VoidCallback? onFindPeople,
  bool reduceMotion = false,
  bool enableIdleOrbit = false,
  ThemeMode themeMode = ThemeMode.light,
  double textScale = 1,
  Size size = const Size(1100, 1800),
  bool resizeToAvoidBottomInset = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.light(),
      darkTheme: ThemeData.dark(),
      themeMode: themeMode,
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: reduceMotion,
            accessibleNavigation: reduceMotion,
          ),
          child: child!,
        );
      },
      home: Scaffold(
        resizeToAvoidBottomInset: resizeToAvoidBottomInset,
        body: MyCircleScreen(
          uidProvider: () => 'owner-1',
          enableIdleOrbit: enableIdleOrbit,
          loadConnections: loadConnections,
          loadProfile: loadProfile ?? defaultProfile,
          loadSnapshot: loadSnapshot ?? defaultSnapshot,
          loadVisiblePhotos: loadVisiblePhotos ?? defaultPhotos,
          openSafetyAction: openSafetyAction,
          openManagerAction: openManagerAction,
          openProfileAction: openProfileAction,
          createCircleAction: createCircleAction,
          inviteMemberAction: inviteMemberAction,
          respondToInviteAction: respondToInviteAction,
          leaveCircleAction: leaveCircleAction,
          archiveCircleAction: archiveCircleAction,
          unarchiveCircleAction: unarchiveCircleAction,
          onFindPeople: onFindPeople,
        ),
      ),
    ),
  );
  if (enableIdleOrbit && !reduceMotion) {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
  } else {
    await tester.pumpAndSettle();
  }
}

void main() {
  for (final reduced in [false, true]) {
    testWidgets(
      reduced
          ? 'Reduce Motion keeps the backdrop still'
          : 'the galaxy moves independently and shares the scene pause control',
      (tester) async {
        await pumpCircle(
          tester,
          enableIdleOrbit: true,
          reduceMotion: reduced,
          loadConnections: () async => [connection('Avery', 'Avery')],
        );
        // The sky drifts on its own. Avery's one-person orbit
        // rotates too (founder defect, Dec 7) — asserted below.
        final orbit =
            tester.widget<PolycircleSpatialOrbit<Map<String, dynamic>>>(
          find.byWidgetPredicate(isSpatialOrbit),
        );
        final controller = orbit.controller!;
        final people = controller.normalizedPositions;
        final finder = find.byKey(OrbitNightSky.driftKey);
        Offset offset() {
          final v = tester.widget<Transform>(finder).transform.getTranslation();
          return Offset(v.x, v.y);
        }

        final first = offset();
        final originalImage = tester.element(find.byWidgetPredicate((widget) =>
            widget is Image &&
            widget.image is AssetImage &&
            (widget.image as AssetImage).assetName ==
                OrbitNightSky.artworkAsset));
        await tester.pump(const Duration(seconds: 5));
        if (reduced) {
          expect(controller.normalizedPositions, people);
        } else {
          // A one-person world rotates like every other world:
          // only the camera moves — Avery stays the focused person
          // while the ring turns around them.
          expect(
            (controller.normalizedPositions['Avery']! - people['Avery']!)
                .distance,
            greaterThan(.005),
          );
        }
        expect(find.text('Avery, 30'), findsOneWidget);
        if (reduced) {
          expect(offset(), first);
          expect(find.byTooltip('Pause scene motion'), findsNothing);
          return;
        }

        expect((offset() - first).distance, greaterThan(3));
        expect(originalImage.mounted, isTrue);
        await tester.tap(find.byTooltip('Pause scene motion'));
        await tester.pump();
        final paused = offset();
        await tester.pump(const Duration(seconds: 4));
        expect(offset(), paused);
        await tester.tap(find.byTooltip('Resume scene motion'));
        await tester.pump();
        expect((offset() - paused).distance, lessThan(.001));
        await tester.pump(const Duration(seconds: 4));
        expect(offset(), isNot(paused));

        final beforeSwitch = offset();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump(const Duration(seconds: 4));
        expect(offset(), beforeSwitch);
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect((offset() - beforeSwitch).distance, lessThan(.001));
        await tester.pump(const Duration(seconds: 4));
        expect(offset(), isNot(beforeSwitch));
      },
    );
  }

  for (final reduced in [false, true]) {
    testWidgets(
      reduced
          ? 'system Reduce Motion blocks continuous orbit drift'
          : 'natural drift keeps the same focus and can be paused and resumed',
      (tester) async {
        await pumpCircle(
          tester,
          enableIdleOrbit: true,
          reduceMotion: reduced,
          loadConnections: () async => [
            for (final name in ['Ana', 'Bo', 'Cy', 'Di', 'Ell'])
              connection(name, name),
          ],
        );
        final orbit =
            tester.widget<PolycircleSpatialOrbit<Map<String, dynamic>>>(
          find.byWidgetPredicate(isSpatialOrbit),
        );
        final controller = orbit.controller!;
        final first = controller.normalizedPositions;
        await tester.pump(const Duration(seconds: 3));
        final afterDrift = controller.normalizedPositions;
        if (reduced) {
          expect(find.byTooltip('Pause scene motion'), findsNothing);
          expect(afterDrift, first);
          return;
        }
        expect(
            (afterDrift['Ana']! - first['Ana']!).distance, greaterThan(.005));
        expect(find.text('Ana, 30'), findsOneWidget);
        await tester.tap(find.byTooltip('Pause scene motion'));
        await tester.pump();
        final paused = controller.normalizedPositions;
        await tester.pump(const Duration(seconds: 3));
        expect(controller.normalizedPositions, paused);
        await tester.tap(find.byTooltip('Resume scene motion'));
        await tester.pump();
        expect(controller.normalizedPositions, paused);
        await tester.pump(const Duration(seconds: 3));
        expect(controller.normalizedPositions, isNot(paused));

        final beforeHold = controller.normalizedPositions;
        final orbitRect =
            tester.getRect(find.byWidgetPredicate(isSpatialOrbit));
        final finger = await tester.startGesture(orbitRect.center);
        await tester.pump(const Duration(seconds: 2));
        expect(controller.normalizedPositions, beforeHold);
        await finger.up();
        await tester.pump();
        expect(controller.normalizedPositions, beforeHold);
        await tester.pump(const Duration(seconds: 3));
        expect(controller.normalizedPositions, isNot(beforeHold));
        expect(find.text('Ana, 30'), findsOneWidget);

        final beforeBackground = controller.normalizedPositions;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump(const Duration(seconds: 3));
        expect(controller.normalizedPositions, beforeBackground);
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(controller.normalizedPositions, beforeBackground);
        await tester.pump(const Duration(seconds: 3));
        expect(controller.normalizedPositions, isNot(beforeBackground));
      },
    );
  }

  // Founder defect (Dec 7): the initially displayed Circle — his own,
  // holding a single person — did not rotate at all; rotation only
  // appeared after switching to a different Circle. Every world must
  // rotate equivalently, on first mount and after a switch, however
  // many people it holds. Reduced motion still means stillness.
  for (final reduced in [false, true]) {
    testWidgets(
      reduced
          ? 'Reduce Motion keeps a one-person personal world still'
          : 'a one-person personal world rotates on first mount',
      (tester) async {
        await pumpCircle(
          tester,
          enableIdleOrbit: true,
          reduceMotion: reduced,
          loadConnections: () async => [connection('Jordan', 'Jordan')],
        );
        final orbit =
            tester.widget<PolycircleSpatialOrbit<Map<String, dynamic>>>(
          find.byWidgetPredicate(isSpatialOrbit),
        );
        final controller = orbit.controller!;
        final first = controller.normalizedPositions;
        // No world switch anywhere in this test: the rotation must
        // already be running on the world that appears first.
        await tester.pump(const Duration(seconds: 3));
        final afterDrift = controller.normalizedPositions;
        if (reduced) {
          expect(afterDrift, first);
          return;
        }
        expect(
          (afterDrift['Jordan']! - first['Jordan']!).distance,
          greaterThan(.005),
        );
        // The drift is a camera move only: Jordan stays focused.
        expect(find.text('Jordan, 30'), findsOneWidget);
      },
    );
  }

  testWidgets('a shared Circle with a single member rotates too',
      (tester) async {
    await pumpCircle(
      tester,
      enableIdleOrbit: true,
      loadConnections: () async => [connection('Jordan', 'Jordan')],
      loadSnapshot: () async => snapshot(
        circles: [
          sharedCircle(
            name: 'Chosen Family',
            members: [
              {'uid': 'sam', 'displayName': 'Sam'},
            ],
          ),
        ],
      ),
    );
    // Switch worlds by hand: once the drift is running the scene
    // never settles, so pumpAndSettle cannot be used here. The
    // 620 ms world travel advances frame by frame, so step the
    // clock in increments until the new world is presented.
    await tester.tap(find.text('Chosen Family'));
    for (var step = 0; step < 4; step++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    await tester.pump();
    final orbit = tester.widget<PolycircleSpatialOrbit<Map<String, dynamic>>>(
      find.byWidgetPredicate(isSpatialOrbit),
    );
    final controller = orbit.controller!;
    final first = controller.normalizedPositions;
    expect(first.keys, contains('sam'));
    await tester.pump(const Duration(seconds: 3));
    final afterDrift = controller.normalizedPositions;
    expect(
      (afterDrift['sam']! - first['sam']!).distance,
      greaterThan(.005),
    );
  });

  testWidgets(
      'loaded YOU portrait survives the entire flick without remounting',
      (tester) async {
    final ownerPhoto = Uri.parse('https://fixture.invalid/owner.jpg');
    await pumpCircle(
      tester,
      loadConnections: () async => [
        for (final name in ['Ana', 'Bo', 'Cy', 'Di', 'Ell'])
          connection(name, name),
      ],
      loadVisiblePhotos: (id) async => id == 'owner-1'
          ? [VisibleProfilePhoto(photoId: 'owner-photo', url: ownerPhoto)]
          : [],
    );
    final owner = find.byWidgetPredicate(
      (widget) => widget is CelestialPortrait && widget.isOwner,
    );
    final image = find.descendant(of: owner, matching: find.byType(Image));
    expect(image, findsOneWidget);
    final mountedPhoto = tester.element(image);

    final orbit = find.byWidgetPredicate(isSpatialOrbit);
    final rect = tester.getRect(orbit);
    await tester.timedDragFrom(
      rect.topLeft + Offset(rect.width / 2 - 105, rect.height * .43 + 82),
      const Offset(196, 0),
      const Duration(milliseconds: 123),
      frequency: 120,
    );
    for (var frame = 0; frame < 55; frame++) {
      await tester.pump(const Duration(milliseconds: 60));
      expect(image, findsOneWidget,
          reason: 'owner photo absent on frame $frame');
      expect(tester.element(image), same(mountedPhoto),
          reason: 'owner photo remounted on frame $frame');
    }
    await tester.pumpAndSettle();
  });

  testWidgets('orbit frames use authorized photos and preserve the fallback',
      (tester) async {
    final approved = Uri.parse('https://fixture.invalid/avatar.jpg');
    await pumpCircle(
      tester,
      loadConnections: () async => [
        connection('avery', 'Avery'),
        connection('reese', 'Reese'),
      ],
      loadVisiblePhotos: (id) async => id == 'avery'
          ? [VisibleProfilePhoto(photoId: 'photo', url: approved)]
          : [],
    );

    final frames = tester.widgetList<CelestialPortrait>(
      find.byType(CelestialPortrait),
    );
    expect(frames.where((frame) => frame.isOwner), hasLength(1));
    expect(frames.where((frame) => !frame.isOwner), hasLength(2));
    final images = tester.widgetList<Image>(find.byType(Image));
    expect(
      images.map((image) => image.image).whereType<ResizeImage>().where(
            (image) => image.imageProvider == NetworkImage(approved.toString()),
          ),
      hasLength(1),
    );
    expect(find.text('R'), findsOneWidget);
    expect(find.text('Connected to you'), findsOneWidget);
  });

  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('My Circle is a dark, decorative scene in ${mode.name} mode',
        (tester) async {
      await pumpCircle(
        tester,
        themeMode: mode,
        loadConnections: () async => [connection('avery', 'Avery')],
      );
      final galaxy = find.byWidgetPredicate((widget) =>
          widget is Image &&
          widget.image is AssetImage &&
          (widget.image as AssetImage).assetName == OrbitNightSky.artworkAsset);
      expect(find.byType(OrbitNightSky), findsOneWidget);
      expect(galaxy, findsOneWidget);
      expect(tester.widget<Image>(galaxy).excludeFromSemantics, isTrue);
      final basis = find.text('Connected to you');
      expect(basis, findsOneWidget);
      expect(Theme.of(tester.element(basis)).brightness, Brightness.dark);
      expect(find.text('View').hitTestable(), findsOneWidget);
    });
  }

  testWidgets('populated world dock accommodates two lines at 200% text',
      (tester) async {
    const circleName = 'Long named Somerville Circle';
    await pumpCircle(
      tester,
      textScale: 2,
      size: const Size(375, 812),
      reduceMotion: true,
      loadConnections: () async => [connection('avery', 'Avery')],
      loadSnapshot: () async => snapshot(circles: [
        sharedCircle(
          name: circleName,
          members: [
            {'uid': 'riley', 'displayName': 'Riley'}
          ],
        ),
      ]),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('New').hitTestable(), findsOneWidget);
    await openWorld(tester, circleName);
    expect(tester.takeException(), isNull);
    expect(
      find.text(
          'In Long named Somerville Circle with you · Not connected to you'),
      findsOneWidget,
    );
  });

  testWidgets(
    'rapid Next presses advance from the pending target, not the old panel',
    (tester) async {
      await pumpCircle(
        tester,
        loadConnections: () async => [
          openConnection('one', 'Avery'),
          openConnection('two', 'Charlie'),
          openConnection('three', 'Morgan'),
          openConnection('four', 'Riley'),
        ],
      );
      final next = find.byTooltip('Next person');
      await tester.tap(next);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(next);
      await tester.pumpAndSettle();

      final orbit = tester.widget<PolycircleSpatialOrbit<Map<String, dynamic>>>(
        find.byWidgetPredicate(isSpatialOrbit),
      );
      expect(orbit.controller!.pendingFocusId, isNull);
      expect(find.text('Morgan'), findsAtLeastNWidgets(1));
      expect(find.text('Charlie'), findsNothing);
      expect(find.text('Connected to you'), findsOneWidget);
    },
  );

  testWidgets(
    'Load failure exposes a working My Circle retry',
    (tester) async {
      var loads = 0;

      await pumpCircle(
        tester,
        loadConnections: () async {
          loads += 1;
          if (loads == 1) {
            throw StateError('temporary load failure');
          }
          return const <Map<String, dynamic>>[];
        },
      );

      expect(find.text('Reload My Circle'), findsOneWidget);

      await tester.tap(find.text('Reload My Circle'));
      await tester.pumpAndSettle();

      expect(loads, 2);
      expect(find.text('Your universe is waiting'), findsOneWidget);
    },
  );

  testWidgets(
    'Empty universe Safety and Manage actions are functional',
    (tester) async {
      var safetyCalls = 0;
      var manageCalls = 0;

      await pumpCircle(
        tester,
        loadConnections: () async => const <Map<String, dynamic>>[],
        openSafetyAction: () async {
          safetyCalls += 1;
        },
        openManagerAction: () async {
          manageCalls += 1;
        },
      );

      await tester.tap(find.byIcon(Icons.shield_outlined));
      await tester.pumpAndSettle();
      expect(safetyCalls, 1);

      await tester.tap(find.text('Manage relationships'));
      await tester.pumpAndSettle();
      expect(manageCalls, 1);
    },
  );

  testWidgets(
    'Empty universe Find people is the only filled button and fires once',
    (tester) async {
      var findPeopleCalls = 0;

      await pumpCircle(
        tester,
        loadConnections: () async => const <Map<String, dynamic>>[],
        onFindPeople: () {
          findPeopleCalls += 1;
        },
      );

      expect(find.text('Your universe is waiting'), findsOneWidget);
      expect(
        find.text(
          'Your connections will appear here. '
          'Find people in Discover to start building your Circle.',
        ),
        findsOneWidget,
      );

      // Exactly one filled button on the screen, and it is Find people.
      expect(find.byType(FilledButton), findsOneWidget);
      expect(
        find.ancestor(
          of: find.text('Find people'),
          matching: find.byType(FilledButton),
        ),
        findsOneWidget,
      );

      // Manage relationships stays on this screen as the outlined action.
      expect(
        find.ancestor(
          of: find.text('Manage relationships'),
          matching: find.byType(OutlinedButton),
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('Find people'));
      await tester.pumpAndSettle();
      expect(findPeopleCalls, 1);
    },
  );

  testWidgets(
    'Circle creation remains reachable above a compact landscape keyboard',
    (tester) async {
      String? submitted;
      await pumpCircle(
        tester,
        textScale: 2,
        loadConnections: () async => [],
        createCircleAction: (name) async {
          submitted = name;
          return CircleSummary(
            circleId: 'keyboard-circle',
            name: name,
            ownerUid: 'owner-1',
            role: 'owner',
            memberCount: 1,
          );
        },
        onFindPeople: () {},
      );
      await tester.ensureVisible(find.text('Create a Circle'));
      await tester.tap(find.text('Create a Circle'));
      await tester.pumpAndSettle();
      final name = find.widgetWithText(TextField, 'Circle name');
      await tester.enterText(name, 'Park Friends');
      tester.view.physicalSize = const Size(640, 360);
      tester.view.viewInsets = const FakeViewPadding(bottom: 200);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final create = find.widgetWithText(FilledButton, 'Create Circle');
      await tester.ensureVisible(create);
      await tester.pumpAndSettle();
      expect(create.hitTestable(), findsOneWidget);
      expect(tester.getRect(create).bottom, lessThanOrEqualTo(160));
      await tester.tap(create);
      await tester.pumpAndSettle();
      expect(submitted, 'Park Friends');
    },
  );

  testWidgets(
    'A person with no connections can create and reopen a Circle',
    (tester) async {
      CircleSummary? created;
      var creations = 0;
      await pumpCircle(
        tester,
        loadConnections: () async => const <Map<String, dynamic>>[],
        loadSnapshot: () async => snapshot(
          circles: [if (created != null) created!],
        ),
        createCircleAction: (name) async {
          creations += 1;
          return created = CircleSummary(
            circleId: 'park-circle',
            name: name,
            ownerUid: 'owner-1',
            role: 'owner',
            memberCount: 1,
          );
        },
        onFindPeople: () {},
      );

      expect(find.widgetWithText(FilledButton, 'Find people'), findsOneWidget);
      await tester.tap(find.text('Create a Circle'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Circle name'),
        'Park Friends',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create Circle'));
      await tester.pumpAndSettle();
      expect(creations, 1);
      expect(find.text('Park Friends is just you right now.'), findsOneWidget);

      await openWorld(tester, 'My Circle');
      expect(find.text('Your universe is waiting'), findsOneWidget);
      await openWorld(tester, 'Park Friends');
      expect(find.text('Park Friends is just you right now.'), findsOneWidget);
      expect(creations, 1);
    },
  );

  testWidgets(
    'Empty My Circle can open a shared Circle without implying connection',
    (tester) async {
      await pumpCircle(
        tester,
        reduceMotion: true,
        loadConnections: () async => const <Map<String, dynamic>>[],
        loadSnapshot: () async => snapshot(
          circles: [
            sharedCircle(
              name: 'Park Friends',
              members: [
                {'uid': 'jordan', 'displayName': 'Jordan'},
              ],
            ),
          ],
        ),
        onFindPeople: () {},
      );

      expect(find.text('Your universe is waiting'), findsOneWidget);
      await openWorld(tester, 'Park Friends');
      expect(
        find.text('In Park Friends with you · Not connected to you'),
        findsOneWidget,
      );
      expect(find.text('Connected to you'), findsNothing);
    },
  );

  testWidgets(
    'Empty universe Find people is disabled without the shell callback',
    (tester) async {
      await pumpCircle(
        tester,
        loadConnections: () async => const <Map<String, dynamic>>[],
      );

      final button = tester.widget<FilledButton>(
        find.byType(FilledButton),
      );
      expect(button.onPressed, isNull);
    },
  );

  testWidgets(
    'Empty universe shows pending Circle invitations',
    (tester) async {
      final invite = const CircleInviteSummary(
        inviteId: 'invite-empty-1',
        circleId: 'circle-empty-1',
        circleName: 'Boston Crew',
        inviterUid: 'alex',
      );

      await pumpCircle(
        tester,
        loadConnections: () async => const <Map<String, dynamic>>[],
        loadSnapshot: () async => snapshot(
          invites: <CircleInviteSummary>[invite],
        ),
        respondToInviteAction: ({
          required String inviteId,
          required bool accept,
        }) async {
          return accept;
        },
      );

      expect(find.text('Your universe is waiting'), findsOneWidget);
      // C4-1: the pinned notice carries the invitation inline,
      // above the zero state — no tap-through to a sheet.
      expect(find.text("You're invited to join Boston Crew"), findsOneWidget);
      expect(find.text('Accept'), findsOneWidget);
      expect(find.text('Decline'), findsOneWidget);
    },
  );

  testWidgets(
    'Populated universe keeps the spatial orbit and opens focused profile',
    (tester) async {
      Map<String, dynamic>? opened;

      await pumpCircle(
        tester,
        loadConnections: () async => <Map<String, dynamic>>[
          connection('alex', 'Alex'),
        ],
        openProfileAction: (person) async {
          opened = Map<String, dynamic>.from(person);
          return null;
        },
      );

      expect(find.text('MY CIRCLE'), findsOneWidget);
      expect(
        find.byWidgetPredicate(isSpatialOrbit),
        findsOneWidget,
      );
      expect(find.text('Alex, 30'), findsOneWidget);

      await tester.tap(find.text('View'));
      await tester.pumpAndSettle();

      expect(opened?['uid'], 'alex');
      expect(opened?['displayName'], 'Alex');
    },
  );

  testWidgets(
    'Blocking from profile triggers a fresh universe load',
    (tester) async {
      var loads = 0;

      await pumpCircle(
        tester,
        loadConnections: () async {
          loads += 1;
          return <Map<String, dynamic>>[
            connection('alex', 'Alex'),
          ];
        },
        openProfileAction: (person) async => 'blocked',
      );

      expect(loads, 1);

      await tester.tap(find.text('View'));
      await tester.pumpAndSettle();

      expect(loads, 2);
    },
  );

  testWidgets(
    'Circle world selection switches the active spatial universe',
    (tester) async {
      final alex = connection('alex', 'Alex');
      final circle = const CircleSummary(
        circleId: 'friends-1',
        name: 'Friends',
        ownerUid: 'owner-1',
        role: 'owner',
        memberCount: 1,
        members: <Map<String, dynamic>>[
          <String, dynamic>{
            'uid': 'alex',
            'displayName': 'Alex',
          },
        ],
      );

      await pumpCircle(
        tester,
        loadConnections: () async => <Map<String, dynamic>>[alex],
        loadSnapshot: () async => snapshot(
          circles: <CircleSummary>[circle],
        ),
      );

      expect(find.text('MY CIRCLE'), findsOneWidget);
      expect(find.text('Friends'), findsOneWidget);

      await tester.tap(find.text('Friends'));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();

      expect(find.text('FRIENDS'), findsOneWidget);
      expect(find.text('Private Circle • You created this'), findsOneWidget);
      expect(find.text('Alex, 30'), findsOneWidget);
    },
  );

  testWidgets(
    'Create Circle enables only for a nonblank name and updates as text changes',
    (tester) async {
      var creates = 0;

      await pumpCircle(
        tester,
        loadConnections: () async => <Map<String, dynamic>>[
          connection('alex', 'Alex'),
        ],
        createCircleAction: (name) async {
          creates += 1;
          throw StateError('submit should remain disabled');
        },
      );

      await tester.tap(find.text('New'));
      await tester.pumpAndSettle();

      final createButton = find.widgetWithText(FilledButton, 'Create Circle');
      final nameField = find.widgetWithText(TextField, 'Circle name');

      expect(tester.widget<FilledButton>(createButton).onPressed, isNull);

      await tester.enterText(nameField, '   ');
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(createButton).onPressed, isNull);

      await tester.enterText(nameField, ' Boston Crew ');
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(createButton).onPressed, isNotNull);

      await tester.enterText(nameField, ' ');
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(createButton).onPressed, isNull);
      expect(creates, 0);
    },
  );

  testWidgets(
    'Create Circle sends the trimmed name and reports success',
    (tester) async {
      String? createdName;

      await pumpCircle(
        tester,
        loadConnections: () async => <Map<String, dynamic>>[
          connection('alex', 'Alex'),
        ],
        createCircleAction: (name) async {
          createdName = name;
          return const CircleSummary(
            circleId: 'new-circle',
            name: 'Boston Crew',
            ownerUid: 'owner-1',
            role: 'owner',
            memberCount: 1,
          );
        },
      );

      await tester.tap(find.text('New'));
      await tester.pumpAndSettle();

      expect(find.text('Create a new world'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextField, 'Circle name'),
        '  Boston Crew  ',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Create Circle'));
      await tester.pumpAndSettle();

      expect(createdName, 'Boston Crew');
      expect(
        find.text('Boston Crew is now part of your universe.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Failed Circle creation is recoverable on a later retry',
    (tester) async {
      var attempts = 0;

      await pumpCircle(
        tester,
        loadConnections: () async => <Map<String, dynamic>>[
          connection('alex', 'Alex'),
        ],
        createCircleAction: (name) async {
          attempts += 1;
          if (attempts == 1) {
            throw StateError('temporary create failure');
          }
          return const CircleSummary(
            circleId: 'retry-circle',
            name: 'Retry Circle',
            ownerUid: 'owner-1',
            role: 'owner',
            memberCount: 1,
          );
        },
      );

      for (var attempt = 0; attempt < 2; attempt += 1) {
        await tester.tap(find.text('New'));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextField, 'Circle name'),
          'Retry Circle',
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Create Circle'));
        await tester.pumpAndSettle();
      }

      expect(attempts, 2);
    },
  );

  testWidgets(
    'Circle creation at the tier limit shows the plain limit state',
    (tester) async {
      await pumpCircle(
        tester,
        loadConnections: () async => <Map<String, dynamic>>[
          connection('alex', 'Alex'),
        ],
        createCircleAction: (name) async =>
            throw const CircleCreationLimitException(2),
      );

      await tester.tap(find.text('New'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Circle name'),
        'One Too Many',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Create Circle'));
      await tester.pumpAndSettle();

      // The limit renders as itself — not as a failure, and with no
      // upgrade or buy action attached (billing is not enabled).
      expect(
        find.text('Free profiles can create 2 Circles.'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Could not create that Circle'),
        findsNothing,
      );
      expect(find.textContaining('Upgrade'), findsNothing);
      expect(find.textContaining('Buy'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Owner invite sends the exact Circle and member IDs',
    (tester) async {
      String? invitedCircleId;
      String? invitedUid;
      final circle = const CircleSummary(
        circleId: 'friends-1',
        name: 'Friends',
        ownerUid: 'owner-1',
        role: 'owner',
        memberCount: 1,
      );

      await pumpCircle(
        tester,
        loadConnections: () async => <Map<String, dynamic>>[
          connection('alex', 'Alex'),
        ],
        loadSnapshot: () async => snapshot(
          circles: <CircleSummary>[circle],
        ),
        inviteMemberAction: ({
          required circleId,
          required inviteeUid,
        }) async {
          invitedCircleId = circleId;
          invitedUid = inviteeUid;
        },
      );

      await tester.tap(find.text('Friends'));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Invite people'));
      await tester.pumpAndSettle();

      expect(find.text('Invite into Friends'), findsOneWidget);

      await tester.tap(find.text('Alex'));
      await tester.pumpAndSettle();

      expect(invitedCircleId, 'friends-1');
      expect(invitedUid, 'alex');
      expect(find.textContaining('Invitation sent to Alex'), findsOneWidget);
    },
  );

  testWidgets(
    'Incoming Circle invitation accepts with the exact decision',
    (tester) async {
      String? receivedInviteId;
      bool? acceptedDecision;
      final invite = const CircleInviteSummary(
        inviteId: 'invite-1',
        circleId: 'circle-1',
        circleName: 'Boston Crew',
        inviterUid: 'alex',
      );

      await pumpCircle(
        tester,
        loadConnections: () async => <Map<String, dynamic>>[
          connection('alex', 'Alex'),
        ],
        loadSnapshot: () async => snapshot(
          invites: <CircleInviteSummary>[invite],
        ),
        respondToInviteAction: ({
          required String inviteId,
          required bool accept,
        }) async {
          receivedInviteId = inviteId;
          acceptedDecision = accept;
          return accept;
        },
      );

      expect(find.text("You're invited to join Boston Crew"), findsOneWidget);

      await tester.tap(find.text('Accept'));
      await tester.pumpAndSettle();

      expect(receivedInviteId, 'invite-1');
      expect(acceptedDecision, isTrue);
      expect(find.text('Welcome to Boston Crew.'), findsOneWidget);
    },
  );

  testWidgets(
    'Incoming Circle invitation can be explicitly declined',
    (tester) async {
      String? receivedInviteId;
      bool? acceptedDecision;
      final invite = const CircleInviteSummary(
        inviteId: 'invite-2',
        circleId: 'circle-2',
        circleName: 'Chosen Family',
        inviterUid: 'alex',
      );

      await pumpCircle(
        tester,
        loadConnections: () async => <Map<String, dynamic>>[
          connection('alex', 'Alex'),
        ],
        loadSnapshot: () async => snapshot(
          invites: <CircleInviteSummary>[invite],
        ),
        respondToInviteAction: ({
          required String inviteId,
          required bool accept,
        }) async {
          receivedInviteId = inviteId;
          acceptedDecision = accept;
          return false;
        },
      );

      expect(
        find.text("You're invited to join Chosen Family"),
        findsOneWidget,
      );

      await tester.tap(find.text('Decline'));
      await tester.pumpAndSettle();

      expect(receivedInviteId, 'invite-2');
      expect(acceptedDecision, isFalse);
      expect(find.text('Circle invitation declined.'), findsOneWidget);
    },
  );

  testWidgets(
    'Previous and Next step focus through the roster',
    (tester) async {
      await pumpCircle(
        tester,
        loadConnections: () async => <Map<String, dynamic>>[
          connection('ana', 'Ana'),
          connection('bo', 'Bo'),
          connection('cy', 'Cy'),
        ],
      );

      expect(find.text('Ana, 30'), findsOneWidget);

      await tester.tap(find.byTooltip('Next person'));
      await tester.pumpAndSettle();

      expect(find.text('Bo, 30'), findsOneWidget);

      await tester.tap(find.byTooltip('Next person'));
      await tester.pumpAndSettle();

      expect(find.text('Cy, 30'), findsOneWidget);

      await tester.tap(find.byTooltip('Previous person'));
      await tester.pumpAndSettle();

      expect(find.text('Bo, 30'), findsOneWidget);
    },
  );

  testWidgets(
    'Everyone search result remains reachable above a compact keyboard',
    (tester) async {
      await pumpCircle(
        tester,
        // Isolate the modal from the underlying orbit layout.
        resizeToAvoidBottomInset: false,
        loadConnections: () async => [
          connection('ana', 'Ana'),
          connection('bo', 'Bo'),
        ],
      );
      await tester.ensureVisible(find.text('Everyone · 2'));
      await tester.tap(find.text('Everyone · 2'));
      await tester.pumpAndSettle();
      final search = find.widgetWithText(TextField, 'Search people');
      await tester.enterText(search, 'Bo');
      tester.view.physicalSize = const Size(640, 1000);
      tester.view.viewInsets = const FakeViewPadding(bottom: 840);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final result = find.widgetWithText(ListTile, 'Bo');
      await tester.scrollUntilVisible(
        result,
        96,
        scrollable: find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Scrollable &&
                widget.axisDirection == AxisDirection.down,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(result.hitTestable(), findsOneWidget);
      expect(tester.getRect(result).center.dy, lessThan(160));
      await tester.tap(result);
      await tester.pumpAndSettle();
      expect(find.text('Bo, 30'), findsOneWidget);
    },
  );

  testWidgets(
    'Everyone roster reaches people beyond the orbit render cap',
    (tester) async {
      await pumpCircle(
        tester,
        loadConnections: () async => List<Map<String, dynamic>>.generate(
          30,
          (index) => connection('person-$index', 'Person $index'),
        ),
      );

      // The total is always visible: the render cap is never silent.
      expect(find.text('Everyone · 30'), findsOneWidget);

      await tester.tap(find.text('Everyone · 30'));
      await tester.pumpAndSettle();

      expect(find.text('Everyone in My Circle'), findsOneWidget);
      expect(find.text('Person 1'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Person 29');
      await tester.pumpAndSettle();

      // Scoped to the roster tile: the search field's own text
      // also contains 'Person 29' at this point.
      final person29Tile = find.widgetWithText(
        ListTile,
        'Person 29',
      );

      expect(person29Tile, findsOneWidget);

      await tester.tap(person29Tile);
      await tester.pumpAndSettle();

      // Person 30 of 30 — outside the rendered window — is now
      // the focused person.
      expect(find.text('Person 29, 30'), findsOneWidget);
    },
  );

  testWidgets(
    'Reduced motion switches worlds instantly, without camera travel',
    (tester) async {
      final alex = connection('alex', 'Alex');
      final circle = const CircleSummary(
        circleId: 'friends-1',
        name: 'Friends',
        ownerUid: 'owner-1',
        role: 'owner',
        memberCount: 1,
        members: <Map<String, dynamic>>[
          <String, dynamic>{
            'uid': 'alex',
            'displayName': 'Alex',
          },
        ],
      );

      await pumpCircle(
        tester,
        reduceMotion: true,
        loadConnections: () async => <Map<String, dynamic>>[alex],
        loadSnapshot: () async => snapshot(
          circles: <CircleSummary>[circle],
        ),
      );

      expect(find.text('MY CIRCLE'), findsOneWidget);

      await tester.tap(find.text('Friends'));
      await tester.pump();

      // One frame, no 620ms camera travel: the world has swapped.
      expect(find.text('FRIENDS'), findsOneWidget);
      expect(find.text('Alex, 30'), findsOneWidget);
    },
  );

  testWidgets(
    'Populated owner Circle exposes Invite and Archive in Circle options',
    (tester) async {
      String? invitedCircleId;
      String? invitedUid;
      final alex = connection('alex', 'Alex');
      final circle = const CircleSummary(
        circleId: 'friends-1',
        name: 'Friends',
        ownerUid: 'owner-1',
        role: 'owner',
        memberCount: 2,
        members: <Map<String, dynamic>>[
          <String, dynamic>{
            'uid': 'alex',
            'displayName': 'Alex',
          },
        ],
      );

      await pumpCircle(
        tester,
        loadConnections: () async => <Map<String, dynamic>>[alex],
        loadSnapshot: () async => snapshot(
          circles: <CircleSummary>[circle],
        ),
        inviteMemberAction: ({
          required circleId,
          required inviteeUid,
        }) async {
          invitedCircleId = circleId;
          invitedUid = inviteeUid;
        },
      );

      await tester.tap(find.text('Friends'));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Circle options'));
      await tester.pumpAndSettle();

      expect(find.text('Invite to this Circle'), findsOneWidget);
      expect(find.text('Archive this Circle'), findsOneWidget);
      expect(find.text('Leave this Circle'), findsNothing);

      await tester.tap(find.text('Invite to this Circle'));
      await tester.pumpAndSettle();

      expect(find.text('Invite into Friends'), findsOneWidget);

      await tester.tap(find.widgetWithText(ListTile, 'Alex'));
      await tester.pumpAndSettle();

      expect(invitedCircleId, 'friends-1');
      expect(invitedUid, 'alex');
      expect(find.textContaining('Invitation sent to Alex'), findsOneWidget);
    },
  );

  testWidgets(
    'Member leaves a populated Circle only after confirming',
    (tester) async {
      final leftCircleIds = <String>[];
      final alex = connection('alex', 'Alex');
      final circle = const CircleSummary(
        circleId: 'book-club-1',
        name: 'Book Club',
        ownerUid: 'alex',
        role: 'member',
        memberCount: 2,
        members: <Map<String, dynamic>>[
          <String, dynamic>{
            'uid': 'alex',
            'displayName': 'Alex',
          },
        ],
      );

      await pumpCircle(
        tester,
        loadConnections: () async => <Map<String, dynamic>>[alex],
        loadSnapshot: () async => snapshot(
          circles: <CircleSummary>[circle],
        ),
        leaveCircleAction: (circleId) async {
          leftCircleIds.add(circleId);
        },
      );

      await tester.tap(find.text('Book Club'));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Circle options'));
      await tester.pumpAndSettle();

      expect(find.text('Leave this Circle'), findsOneWidget);
      expect(find.text('Invite to this Circle'), findsNothing);
      expect(find.text('Archive this Circle'), findsNothing);

      await tester.tap(find.text('Leave this Circle'));
      await tester.pumpAndSettle();

      expect(find.text('Leave Book Club?'), findsOneWidget);
      expect(leftCircleIds, isEmpty);

      await tester.tap(find.text('Leave Circle'));
      await tester.pumpAndSettle();

      expect(leftCircleIds, <String>['book-club-1']);
      expect(find.text('You left Book Club.'), findsOneWidget);
    },
  );

  testWidgets(
    'Owner archives a populated Circle only after confirming',
    (tester) async {
      final archivedCircleIds = <String>[];
      final alex = connection('alex', 'Alex');
      final circle = const CircleSummary(
        circleId: 'friends-1',
        name: 'Friends',
        ownerUid: 'owner-1',
        role: 'owner',
        memberCount: 2,
        members: <Map<String, dynamic>>[
          <String, dynamic>{
            'uid': 'alex',
            'displayName': 'Alex',
          },
        ],
      );

      await pumpCircle(
        tester,
        loadConnections: () async => <Map<String, dynamic>>[alex],
        loadSnapshot: () async => snapshot(
          circles: <CircleSummary>[circle],
        ),
        archiveCircleAction: (circleId) async {
          archivedCircleIds.add(circleId);
        },
      );

      await tester.tap(find.text('Friends'));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Circle options'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Archive this Circle'));
      await tester.pumpAndSettle();

      expect(find.text('Archive Friends?'), findsOneWidget);
      expect(archivedCircleIds, isEmpty);

      await tester.tap(find.text('Archive Circle'));
      await tester.pumpAndSettle();

      expect(archivedCircleIds, <String>['friends-1']);
      expect(find.textContaining('is archived'), findsOneWidget);
    },
  );

  testWidgets(
    'Archived Circles restore from Circle options',
    (tester) async {
      final restoredCircleIds = <String>[];

      await pumpCircle(
        tester,
        loadConnections: () async => <Map<String, dynamic>>[
          connection('alex', 'Alex'),
        ],
        loadSnapshot: () async => snapshot(
          archivedCircles: const <ArchivedCircleSummary>[
            ArchivedCircleSummary(
              circleId: 'old-crew-1',
              name: 'Old Crew',
              memberCount: 3,
            ),
          ],
        ),
        unarchiveCircleAction: (circleId) async {
          restoredCircleIds.add(circleId);
        },
      );

      await tester.tap(find.byTooltip('Circle options'));
      await tester.pumpAndSettle();

      expect(find.text('Archived Circles'), findsOneWidget);

      await tester.tap(find.text('Archived Circles'));
      await tester.pumpAndSettle();

      expect(find.text('Old Crew'), findsOneWidget);

      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();

      expect(restoredCircleIds, <String>['old-crew-1']);
    },
  );

  group('Cycle 2 — connection basis surfaces', () {
    // The Friends fixture: Jordan is the viewer's confirmed
    // connection AND a member of the shared Circle; Alex is a
    // member only. Ground truth the surfaces must state.
    Future<void> pumpFriends(
      WidgetTester tester, {
      bool reduceMotion = false,
      MyCircleProfileOpenAction? openProfileAction,
    }) async {
      await pumpCircle(
        tester,
        reduceMotion: reduceMotion,
        loadConnections: () async => <Map<String, dynamic>>[
          openConnection('jordan', 'Jordan'),
        ],
        loadSnapshot: () async => snapshot(
          circles: <CircleSummary>[
            sharedCircle(
              name: 'Friends',
              members: <Map<String, dynamic>>[
                <String, dynamic>{
                  'uid': 'jordan',
                  'displayName': 'Jordan',
                },
                <String, dynamic>{
                  'uid': 'alex',
                  'displayName': 'Alex',
                },
              ],
            ),
          ],
        ),
        openProfileAction: openProfileAction,
      );
    }

    testWidgets(
      'Circle glass states connection basis and attributes the style',
      (tester) async {
        await pumpFriends(tester);
        await openWorld(tester, 'Friends');

        // Jordan is focused by default (first in roster order).
        expect(find.text('Jordan, 30'), findsOneWidget);
        expect(find.text('Connected to you'), findsOneWidget);
        expect(
          find.text(
            'Their relationship style: Polyamorous • Open to connections',
          ),
          findsOneWidget,
        );

        // The bare join never appears as a standalone text.
        expect(
          find.text('Polyamorous • Open to connections'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Circle glass states co-member basis with the Circle named',
      (tester) async {
        await pumpFriends(tester);
        await openWorld(tester, 'Friends');

        await tester.tap(find.byTooltip('Next person'));
        await tester.pumpAndSettle();

        expect(
          find.text('In Friends with you · Not connected to you'),
          findsOneWidget,
        );
        expect(find.text('Connected to you'), findsNothing);
      },
    );

    testWidgets(
      'Mine world glass states connection basis',
      (tester) async {
        await pumpCircle(
          tester,
          loadConnections: () async => <Map<String, dynamic>>[
            openConnection('jordan', 'Jordan'),
          ],
        );

        expect(find.text('Jordan, 30'), findsOneWidget);
        expect(find.text('Connected to you'), findsOneWidget);
      },
    );

    testWidgets(
      'orbit node semantics announce basis for both kinds of people',
      (tester) async {
        await pumpFriends(tester);
        await openWorld(tester, 'Friends');

        // Alex is unfocused: his semantics label is exactly the
        // basis statement, with his name.
        expect(
          find.bySemanticsLabel(
            RegExp('Alex, in Friends with you, not connected to you'),
          ),
          findsOneWidget,
        );

        await tester.tap(find.byTooltip('Next person'));
        await tester.pumpAndSettle();

        // Now Jordan is unfocused and Alex focused; Jordan's label
        // states the connection basis.
        expect(
          find.bySemanticsLabel(RegExp('Jordan, connected to you')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'sparse connection still reads Connected to you (privacy C3)',
      (tester) async {
        // A confirmed connection whose profile carries nothing but
        // uid + displayName: the merged map is identical in
        // richness to a member record. Basis must come from the
        // topology set, never from field presence.
        await pumpCircle(
          tester,
          loadConnections: () async => <Map<String, dynamic>>[
            <String, dynamic>{
              'uid': 'jordan',
              'displayName': 'Jordan',
            },
          ],
          loadSnapshot: () async => snapshot(
            circles: <CircleSummary>[
              sharedCircle(
                name: 'Friends',
                members: <Map<String, dynamic>>[
                  <String, dynamic>{
                    'uid': 'jordan',
                    'displayName': 'Jordan',
                  },
                  <String, dynamic>{
                    'uid': 'alex',
                    'displayName': 'Alex',
                  },
                ],
              ),
            ],
          ),
        );
        await openWorld(tester, 'Friends');

        expect(find.text('Connected to you'), findsOneWidget);
        expect(find.textContaining('Not connected to you'), findsNothing);

        await tester.tap(find.text('Everyone · 2'));
        await tester.pumpAndSettle();

        final jordanTile = find.widgetWithText(ListTile, 'Jordan');
        expect(jordanTile, findsOneWidget);
        final subtitle = tester.widget<ListTile>(jordanTile).subtitle;
        expect((subtitle as Text).data, 'Connected to you');
      },
    );

    testWidgets(
      'Everyone roster leads with basis and attributes the style',
      (tester) async {
        await pumpFriends(tester);
        await openWorld(tester, 'Friends');

        await tester.tap(find.text('Everyone · 2'));
        await tester.pumpAndSettle();

        // A member-only row previously had no subtitle at all; it
        // now carries exactly the basis segment.
        final alexTile = find.widgetWithText(ListTile, 'Alex');
        expect(alexTile, findsOneWidget);
        expect(
          (tester.widget<ListTile>(alexTile).subtitle as Text).data,
          'In Friends with you · Not connected to you',
        );

        final jordanTile = find.widgetWithText(ListTile, 'Jordan');
        expect(jordanTile, findsOneWidget);
        expect(
          (tester.widget<ListTile>(jordanTile).subtitle as Text).data,
          'Connected to you  •  '
          'Their relationship style: Polyamorous • Open to connections  •  '
          'Somerville, MA',
        );
      },
    );

    testWidgets(
      'nameless co-member is labelled Circle member, never Connection',
      (tester) async {
        await pumpCircle(
          tester,
          loadConnections: () async => <Map<String, dynamic>>[
            openConnection('jordan', 'Jordan'),
          ],
          loadSnapshot: () async => snapshot(
            circles: <CircleSummary>[
              sharedCircle(
                name: 'Friends',
                members: <Map<String, dynamic>>[
                  <String, dynamic>{'uid': 'alex'},
                ],
              ),
            ],
          ),
        );
        await openWorld(tester, 'Friends');

        expect(find.text('Circle member'), findsWidgets);
        expect(
          find.text('In Friends with you · Not connected to you'),
          findsOneWidget,
        );
        expect(find.text('Connection'), findsNothing);
      },
    );

    testWidgets(
      'nameless connection keeps the Connection fallback',
      (tester) async {
        await pumpCircle(
          tester,
          loadConnections: () async => <Map<String, dynamic>>[
            <String, dynamic>{'uid': 'jordan'},
          ],
        );

        expect(find.text('Connection'), findsWidgets);
        expect(find.text('Connected to you'), findsOneWidget);
        expect(find.text('Circle member'), findsNothing);
      },
    );

    testWidgets(
      'a long Circle name renders the full basis line, uncut',
      (tester) async {
        const longCircleName =
            'The Extraordinarily Long-Named Circle of Friends and Neighbors';

        await pumpCircle(
          tester,
          loadConnections: () async => <Map<String, dynamic>>[
            openConnection('jordan', 'Jordan'),
          ],
          loadSnapshot: () async => snapshot(
            circles: <CircleSummary>[
              sharedCircle(
                name: longCircleName,
                members: <Map<String, dynamic>>[
                  <String, dynamic>{
                    'uid': 'alex',
                    'displayName': 'Alex',
                  },
                ],
              ),
            ],
          ),
        );
        await openWorld(tester, longCircleName);

        final basis = find.text(
          'In $longCircleName with you · Not connected to you',
        );
        expect(basis, findsOneWidget);

        // Never truncated: no line cap, no ellipsis.
        final basisText = tester.widget<Text>(basis);
        expect(basisText.maxLines, isNull);
        expect(basisText.overflow, isNull);
      },
    );

    testWidgets(
      'long names wrap in full in the roster and stay searchable',
      (tester) async {
        const longName = 'Alexandra Constantina Reyes-Hernandez '
            'De La Vega Montenegro Salazar Fernandez Jr';

        await pumpCircle(
          tester,
          loadConnections: () async => <Map<String, dynamic>>[
            openConnection('jordan', 'Jordan'),
          ],
          loadSnapshot: () async => snapshot(
            circles: <CircleSummary>[
              sharedCircle(
                name: 'Friends',
                members: <Map<String, dynamic>>[
                  <String, dynamic>{
                    'uid': 'alex',
                    'displayName': longName,
                  },
                  <String, dynamic>{
                    'uid': 'jordan',
                    'displayName': 'Jordan',
                  },
                ],
              ),
            ],
          ),
        );
        await openWorld(tester, 'Friends');

        await tester.tap(find.text('Everyone · 2'));
        await tester.pumpAndSettle();

        final tile = find.widgetWithText(ListTile, longName);
        expect(tile, findsOneWidget);

        final title = tester.widget<ListTile>(tile).title as Text;
        expect(title.data, longName);
        expect(title.maxLines, isNull);

        await tester.enterText(find.byType(TextField), 'Constantina');
        await tester.pumpAndSettle();

        expect(find.widgetWithText(ListTile, longName), findsOneWidget);
      },
    );

    testWidgets(
      'the person map that leaves the screen carries no basis (privacy C2)',
      (tester) async {
        final captured = <Map<String, dynamic>>[];

        await pumpCircle(
          tester,
          loadConnections: () async => <Map<String, dynamic>>[
            openConnection('jordan', 'Jordan'),
          ],
          loadSnapshot: () async => snapshot(
            circles: <CircleSummary>[
              sharedCircle(
                name: 'Friends',
                members: <Map<String, dynamic>>[
                  <String, dynamic>{
                    'uid': 'alex',
                    'displayName': 'Alex',
                  },
                  <String, dynamic>{
                    'uid': 'jordan',
                    'displayName': 'Jordan',
                  },
                ],
              ),
            ],
          ),
          openProfileAction: (person) async {
            captured.add(Map<String, dynamic>.from(person));
            return null;
          },
        );
        await openWorld(tester, 'Friends');

        // Open both people's profiles, one step apart. (Which of
        // the two holds the initial focus is the orbit's business;
        // the containment claim is about both maps.)
        await tester.tap(find.text('View'));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Next person'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('View'));
        await tester.pumpAndSettle();

        expect(captured, hasLength(2));

        final bySize = [...captured]
          ..sort((a, b) => a.length.compareTo(b.length));

        // The member-only map is exactly the served member record…
        expect(
          bySize[0].keys,
          unorderedEquals(<String>['uid', 'displayName']),
        );

        // …and the connection map is exactly the connection
        // payload. Neither carries a basis key.
        expect(bySize[1].containsKey('basis'), isFalse);
        expect(
          bySize[1].keys,
          unorderedEquals(<String>[
            'uid',
            'displayName',
            'age',
            'city',
            'region',
            'relationshipStructure',
            'relationshipStatus',
            'headline',
          ]),
        );
        expect(bySize[0].containsKey('basis'), isFalse);
      },
    );

    testWidgets(
      'reduced motion keeps the basis statements',
      (tester) async {
        await pumpFriends(tester, reduceMotion: true);

        await tester.tap(find.text('Friends'));
        await tester.pump();

        // One frame, no camera travel — and the basis is stated.
        expect(find.text('FRIENDS'), findsOneWidget);
        expect(find.text('Connected to you'), findsOneWidget);

        await tester.tap(find.byTooltip('Next person'));
        await tester.pumpAndSettle();

        expect(
          find.text('In Friends with you · Not connected to you'),
          findsOneWidget,
        );
      },
    );
  });
  group('orbit composition polish', () {
    List<Rect> portraitRects(WidgetTester tester) {
      return [
        for (final element in find.byType(CelestialPortrait).evaluate())
          () {
            final box = element.renderObject! as RenderBox;
            return box.localToGlobal(Offset.zero) & box.size;
          }(),
      ];
    }

    void expectNoPortraitOverlap(WidgetTester tester, String phase) {
      final rects = portraitRects(tester);
      expect(rects.length, greaterThan(1), reason: phase);
      for (var i = 0; i < rects.length; i++) {
        for (var j = i + 1; j < rects.length; j++) {
          final a = rects[i];
          final b = rects[j];
          final distance = (a.center - b.center).distance;
          expect(
            distance,
            greaterThanOrEqualTo(a.width / 2 + b.width / 2 - 1),
            reason: 'portraits $i and $j overlap at $phase: '
                '$a vs $b',
          );
        }
      }
    }

    Future<void> sampleDraggedRevolution(
      WidgetTester tester,
    ) async {
      final owner = find.byWidgetPredicate(
        (widget) => widget is CelestialPortrait && widget.isOwner,
      );
      final planet = find.byWidgetPredicate(
        (widget) => widget is CelestialPortrait && !widget.isOwner,
      );
      final sceneCenter = tester.getCenter(owner);
      final start = tester.getCenter(planet);
      final radius = (start - sceneCenter).distance;
      final startAngle = math.atan2(
        start.dy - sceneCenter.dy,
        start.dx - sceneCenter.dx,
      );
      final gesture = await tester.startGesture(start);
      for (var step = 1; step <= 24; step++) {
        final angle = startAngle + step * 2 * math.pi / 24;
        await gesture.moveTo(
          sceneCenter +
              Offset(math.cos(angle) * radius, math.sin(angle) * radius),
        );
        await tester.pump(const Duration(milliseconds: 16));
        expectNoPortraitOverlap(tester, 'drag phase $step');
      }
      await gesture.up();
      await tester.pump();
    }

    for (final count in [1, 2, 5, 12]) {
      testWidgets(
        'planets never overlap the center or each other at count $count',
        (tester) async {
          for (final size in [const Size(375, 812), const Size(360, 740)]) {
            await pumpCircle(
              tester,
              size: size,
              enableIdleOrbit: count > 1,
              loadConnections: () async => [
                for (var i = 0; i < count; i++)
                  connection('person-$i', 'Person $i'),
              ],
            );
            expectNoPortraitOverlap(tester, 'at rest ($size)');
            if (count == 1) {
              await sampleDraggedRevolution(tester);
            } else {
              // Idle drift carries the focused person around the
              // whole ring without changing focus: a full lap in
              // 76s, sampled every 3s of fake time.
              for (var step = 1; step <= 25; step++) {
                await tester.pump(const Duration(seconds: 3));
                expectNoPortraitOverlap(tester, 'drift step $step ($size)');
              }
            }
            expect(tester.takeException(), isNull);
          }
        },
      );
    }

    testWidgets(
      'the focused name pill never overlaps the Everyone control',
      (tester) async {
        for (final size in [const Size(375, 812), const Size(375, 667)]) {
          for (final count in [1, 5]) {
            // Each configuration needs a fresh screen: the
            // harness re-pumps the same widget type in the same
            // slot, so the mounted screen's State survives and
            // keeps the FIRST configuration's roster (its loaders
            // are read once, in initState) — without the unmount
            // the count-5 configurations would still be showing
            // 'Everyone · 1' from the count-1 configuration.
            await tester.pumpWidget(const SizedBox());
            await pumpCircle(
              tester,
              size: size,
              loadConnections: () async => [
                for (var i = 0; i < count; i++)
                  connection('person-$i', 'Person $i'),
              ],
            );
            final pill = find.ancestor(
              of: find.text('Person 0'),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Container && widget.constraints?.maxWidth == 112,
              ),
            );
            expect(pill, findsOneWidget, reason: '$size count $count');
            final pillRect = tester.getRect(pill);
            final everyoneRect = tester.getRect(
              find.text('Everyone · $count'),
            );
            expect(
              pillRect.overlaps(everyoneRect),
              isFalse,
              reason: 'pill $pillRect overlaps Everyone $everyoneRect '
                  'at $size with $count people',
            );
          }
        }
      },
    );

    testWidgets(
      'focus panel fits a short landscape viewport without overflow',
      (tester) async {
        await pumpCircle(
          tester,
          size: const Size(820, 330),
          loadConnections: () async => [
            for (var i = 0; i < 5; i++) connection('person-$i', 'Person $i'),
          ],
        );
        expect(tester.takeException(), isNull);
        expect(find.text('Connected to you'), findsOneWidget);
        final view = find.text('View');
        await tester.ensureVisible(view);
        await tester.pumpAndSettle();
        expect(view.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'focus panel fits an 844 by 390 landscape viewport',
      (tester) async {
        await pumpCircle(
          tester,
          size: const Size(844, 390),
          loadConnections: () async => [
            for (var i = 0; i < 5; i++) connection('person-$i', 'Person $i'),
          ],
        );
        expect(tester.takeException(), isNull);
        final view = find.text('View');
        await tester.ensureVisible(view);
        await tester.pumpAndSettle();
        expect(find.text('Connected to you').hitTestable(), findsOneWidget);
        expect(view.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'focus panel fits a shared Circle world at 200 percent text',
      (tester) async {
        await pumpCircle(
          tester,
          size: const Size(375, 812),
          textScale: 2,
          reduceMotion: true,
          loadConnections: () async => <Map<String, dynamic>>[],
          loadSnapshot: () async => snapshot(
            circles: <CircleSummary>[
              sharedCircle(
                name: 'Friends',
                members: <Map<String, dynamic>>[
                  for (var i = 0; i < 5; i++)
                    <String, dynamic>{
                      'uid': 'member-$i',
                      'displayName': 'Member $i',
                    },
                ],
              ),
            ],
          ),
        );
        await openWorld(tester, 'Friends');
        expect(tester.takeException(), isNull);
        final basis = find.text(
          'In Friends with you · Not connected to you',
        );
        expect(basis, findsOneWidget);
        final view = find.text('View');
        await tester.ensureVisible(view);
        await tester.pumpAndSettle();
        expect(basis.hitTestable(), findsOneWidget);
        expect(view.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'planet photo states: loaded, failed, and no photo are distinct',
      (tester) async {
        final photo = Uri.parse('https://fixture.invalid/pam.jpg');
        await pumpCircle(
          tester,
          reduceMotion: true,
          loadConnections: () async => <Map<String, dynamic>>[],
          loadSnapshot: () async => snapshot(
            circles: <CircleSummary>[
              sharedCircle(
                name: 'Friends',
                members: <Map<String, dynamic>>[
                  <String, dynamic>{'uid': 'pam', 'displayName': 'Pam'},
                  <String, dynamic>{'uid': 'fay', 'displayName': 'Fay'},
                  <String, dynamic>{'uid': 'ned', 'displayName': 'Ned'},
                  <String, dynamic>{'uid': 'uma', 'displayName': 'Uma'},
                  <String, dynamic>{'uid': 'ola', 'displayName': 'Ola'},
                ],
              ),
            ],
          ),
          loadVisiblePhotos: (id) async {
            if (id == 'fay') {
              throw StateError('photo listing failed');
            }
            if (id == 'pam') {
              return [VisibleProfilePhoto(photoId: 'pam-photo', url: photo)];
            }
            return const <VisibleProfilePhoto>[];
          },
        );
        await openWorld(tester, 'Friends');
        await tester.pumpAndSettle();

        Finder planet(String uid) => find.byKey(ValueKey<String>(uid));

        // Loaded: Pam's planet carries an Image. (In the test
        // environment the fixture URL cannot actually decode, so
        // this asserts the Image is mounted in her planet; the
        // crossfade wrapper itself is exercised on device.)
        expect(
          find.descendant(of: planet('pam'), matching: find.byType(Image)),
          findsOneWidget,
        );

        // Failed: Fay's planet is the distinct failed tile — the
        // broken-image icon under its key — and NOT her initial.
        expect(
          find.descendant(
            of: planet('fay'),
            matching: find.byKey(
              const ValueKey<String>('person-photo-load-failed'),
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: planet('fay'),
            matching: find.byIcon(Icons.broken_image_outlined),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: planet('fay'), matching: find.text('F')),
          findsNothing,
        );

        // No photo: Ned's initial remains the terminal state.
        expect(
          find.descendant(of: planet('ned'), matching: find.text('N')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: planet('ned'), matching: find.byType(Image)),
          findsNothing,
        );
        expect(
          find.descendant(
            of: planet('ned'),
            matching: find.byIcon(Icons.broken_image_outlined),
          ),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });
}
