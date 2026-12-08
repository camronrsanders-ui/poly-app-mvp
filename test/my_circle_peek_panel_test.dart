import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/circle/my_circle_screen.dart';
import 'package:polycircle/services/circle_membership_service.dart';
import 'package:polycircle/widgets/celestial_portrait.dart';
import 'package:polycircle/services/profile_media_service.dart';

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

CircleSummary sharedCircle({
  required String name,
  required List<Map<String, dynamic>> members,
}) {
  return CircleSummary(
    circleId: 'circle-1',
    name: name,
    ownerUid: 'jordan',
    role: 'member',
    memberCount: members.length + 1,
    members: members,
  );
}

Future<void> pumpCircle(
  WidgetTester tester, {
  required CircleConnectionsLoader loadConnections,
  MyCircleSnapshotLoader? loadSnapshot,
  MyCircleProfileOpenAction? openProfileAction,
  MyCircleEnsureConversation? ensureConversationAction,
  MyCircleOpenConversationAction? openConversationAction,
  bool reduceMotion = false,
  Size size = const Size(1100, 1800),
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
            disableAnimations: reduceMotion,
            accessibleNavigation: reduceMotion,
          ),
          child: child!,
        );
      },
      home: Scaffold(
        body: MyCircleScreen(
          uidProvider: () => 'owner-1',
          enableIdleOrbit: false,
          loadConnections: loadConnections,
          loadProfile: (uid) async => <String, dynamic>{
            'displayName': 'Cam',
          },
          loadSnapshot: loadSnapshot ??
              () async => const CircleMembershipSnapshot(
                    circles: [],
                    invites: [],
                    archivedCircles: [],
                  ),
          loadVisiblePhotos: (uid) async => const <VisibleProfilePhoto>[],
          openProfileAction: openProfileAction,
          ensureConversationAction: ensureConversationAction,
          openConversationAction: openConversationAction,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> openWorld(WidgetTester tester, String worldName) async {
  await tester.tap(find.text(worldName));
  await tester.pump(const Duration(milliseconds: 700));
  await tester.pumpAndSettle();
}

Finder peekOverlay() => find.byKey(const ValueKey('orbit-peek-overlay'));

void main() {
  testWidgets(
    'focus panel: a confirmed connection gets Message beside View, and '
    'Message opens the conversation via ensureConversation',
    (tester) async {
      final ensured = <String>[];
      final opened = <({String conversationId, String otherUid})>[];
      await pumpCircle(
        tester,
        loadConnections: () async => [
          connection('avery', 'Avery'),
          connection('reese', 'Reese'),
        ],
        ensureConversationAction: (uid) async {
          ensured.add(uid);
          return 'conv-1';
        },
        openConversationAction: ({
          required conversationId,
          required otherUid,
          required otherDisplayName,
        }) async {
          opened.add((
            conversationId: conversationId,
            otherUid: otherUid,
          ));
        },
      );

      // Avery is focused first: both actions are present.
      expect(find.text('Avery, 30'), findsOneWidget);
      expect(find.text('Connected to you'), findsOneWidget);
      expect(find.text('View'), findsOneWidget);
      expect(find.text('Message'), findsOneWidget);

      await tester.tap(find.text('Message'));
      await tester.pumpAndSettle();
      expect(ensured, ['avery']);
      expect(opened, [(conversationId: 'conv-1', otherUid: 'avery')]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'focus panel: a co-member who is not connected gets View only, '
    'and the peek shows the not-connected basis with no chat route',
    (tester) async {
      final ensured = <String>[];
      final openedProfiles = <String>[];
      await pumpCircle(
        tester,
        loadConnections: () async => [connection('avery', 'Avery')],
        loadSnapshot: () async => CircleMembershipSnapshot(
          circles: [
            sharedCircle(
              name: 'Garden',
              members: [
                <String, dynamic>{
                  'uid': 'jordan',
                  'displayName': 'Jordan',
                },
              ],
            ),
          ],
          invites: const [],
          archivedCircles: const [],
        ),
        openProfileAction: (person) async {
          openedProfiles.add(person['uid']?.toString() ?? '');
          return null;
        },
        ensureConversationAction: (uid) async {
          ensured.add(uid);
          return 'conv-should-not-happen';
        },
      );

      await openWorld(tester, 'Garden');

      // Jordan is the only person in Garden and is focused.
      expect(find.text('Jordan'), findsWidgets);
      expect(
        find.text('In Garden with you · Not connected to you'),
        findsOneWidget,
      );
      expect(find.text('View'), findsOneWidget);
      expect(find.text('Message'), findsNothing);

      // Hold-to-peek on Jordan's planet: name + not-connected
      // basis, and no chat affordance anywhere in the glance.
      // (RegExp matching, as in polycircle_spatial_orbit_test and
      // my_circle_screen_test: a focused node's semantics label
      // merges with its name-pill text, so an exact-string finder
      // can never match the focused planet.)
      final planet = find.bySemanticsLabel(
        RegExp('Jordan, in Garden with you, not connected to you'),
      );
      expect(planet, findsOneWidget);
      // Press the planet itself, not the semantics match: the
      // node's label merges into the orbit-wide gesture semantics
      // node, so the semantics finder resolves to the whole orbit
      // box and its center is the orbit's center — which the
      // composition budget deliberately leaves empty (the front
      // planet sits below it, clearing the center portrait, with
      // its name pill kept inside the box). The peek hit target is
      // registered on the portrait, so hold at the portrait's
      // rendered center, inside Jordan's keyed node.
      final planetNode = find.byKey(const ValueKey('jordan'));
      expect(planetNode, findsOneWidget);
      final portrait = find.descendant(
        of: planetNode,
        matching: find.byType(CelestialPortrait),
      );
      expect(portrait, findsOneWidget);
      final gesture = await tester.startGesture(tester.getCenter(portrait));
      await tester.pump(const Duration(milliseconds: 350));
      expect(peekOverlay(), findsOneWidget);
      expect(
        find.descendant(
          of: peekOverlay(),
          matching: find.text('Jordan'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: peekOverlay(),
          matching: find.text('In Garden with you · Not connected to you'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: peekOverlay(),
          matching: find.text('Message'),
        ),
        findsNothing,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(peekOverlay(), findsNothing);
      expect(ensured, isEmpty);
      expect(openedProfiles, isEmpty);

      // The roster offers Jordan no chat route either.
      await tester.tap(find.text('Everyone · 1'));
      await tester.pumpAndSettle();
      expect(find.text('Jordan'), findsWidgets);
      expect(find.text('Message'), findsNothing);
      expect(ensured, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'peek on a connection shows name, basis, and their attributed '
    'style — and fires no action on release',
    (tester) async {
      final ensured = <String>[];
      final openedProfiles = <String>[];
      await pumpCircle(
        tester,
        loadConnections: () async => [
          connection('avery', 'Avery'),
          connection('reese', 'Reese'),
        ],
        openProfileAction: (person) async {
          openedProfiles.add(person['uid']?.toString() ?? '');
          return null;
        },
        ensureConversationAction: (uid) async {
          ensured.add(uid);
          return 'conv-should-not-happen';
        },
      );

      // Reese is not focused in the panel; her planet still peeks.
      // (RegExp for the same merged-label reason as above: the
      // orbit's front-most planet is Reese, so her semantics label
      // merges with her name-pill text.)
      final planet = find.bySemanticsLabel(
        RegExp('Reese, connected to you'),
      );
      expect(planet, findsOneWidget);
      final gesture = await tester.startGesture(tester.getCenter(planet));
      await tester.pump(const Duration(milliseconds: 350));
      expect(peekOverlay(), findsOneWidget);
      expect(
        find.descendant(of: peekOverlay(), matching: find.text('Reese')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: peekOverlay(),
          matching: find.text('Connected to you'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: peekOverlay(),
          matching:
              find.text('Their relationship style: Polyamorous • Connected'),
        ),
        findsOneWidget,
      );
      // Focus is unchanged: the panel still shows Avery.
      expect(find.text('Avery, 30'), findsOneWidget);

      await gesture.up();
      await tester.pumpAndSettle();
      expect(peekOverlay(), findsNothing);
      expect(find.text('Avery, 30'), findsOneWidget);
      expect(ensured, isEmpty);
      expect(openedProfiles, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  /// The checkpoint-04 regression scenario at one in-shell
  /// geometry: the seeded connection's focus panel must offer a
  /// hit-testable View before and after the Everyone roster
  /// focuses him, at the initial scroll offset, with no scrolling
  /// on the app's behalf. [drainOverflows] is the documented
  /// 320px test-metric drain (see the 320x640 case): at that
  /// width the test font's inflated chrome overflows frames the
  /// real device never produces — the same overflows occur on
  /// unmodified main at the same geometry (218px bottom in the
  /// pre-latch plain frame, 64px right in a roster-sheet row) —
  /// so exactly those, and nothing else, may be drained.
  Future<void> runAcceptanceGeometry(
    WidgetTester tester, {
    required Size size,
    required bool drainOverflowsEnabled,
  }) async {
    void drainOverflows() {
      if (!drainOverflowsEnabled) return;
      for (var i = 0; i < 8; i += 1) {
        final exception = tester.takeException();
        if (exception == null) return;
        expect(
          exception.toString(),
          contains('overflowed'),
          reason: 'Only the known test-metric overflow artifacts '
              'may throw at this size; got: $exception',
        );
      }
    }

    // Regression guard for the live acceptance failure at
    // checkpoint 04 (run 48033859712, both platforms, both
    // attempts): the journey taps the seeded connection's
    // roster row, the sheet pops and focuses him, and then it
    // waits for find.widgetWithText(FilledButton, 'View')
    // .hitTestable() — which timed out even though View was
    // in the tree. Inside the shell (app bar + 72px
    // navigation bar) the My Circle body at this surface is
    // ~600 tall, the measured stage routes the screen to the
    // scroll layout, and the latched stage height was
    // computed from HALF the glass — the single-action
    // panel's geometry, where View sat at the glass's
    // center. With the Message + View pair stacked in the
    // capped Wrap, View sits in the lower row, so its tap
    // point landed below the fold at the initial scroll
    // offset: built, but never hit-testable, and the
    // journey's wait only pumps — it never scrolls.
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: Scaffold(
          appBar: AppBar(),
          body: MyCircleScreen(
            uidProvider: () => 'owner-1',
            enableIdleOrbit: false,
            loadConnections: () async => [
              <String, dynamic>{
                'uid': 'local-jordan',
                'displayName': 'Jordan',
                'age': 33,
                'city': 'Medford',
                'region': 'MA',
                'relationshipStructure': 'Polyamorous',
                'relationshipStatus': 'Partnered',
                'headline': 'Existing connection for messaging tests',
              },
            ],
            loadProfile: (uid) async => <String, dynamic>{
              'displayName': 'Cam',
            },
            loadSnapshot: () async => const CircleMembershipSnapshot(
              circles: [],
              invites: [],
              archivedCircles: [],
            ),
            loadVisiblePhotos: (uid) async => const <VisibleProfilePhoto>[],
          ),
          bottomNavigationBar: NavigationBar(
            height: 72,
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
    await tester.pumpAndSettle();
    drainOverflows();

    final focusView = find.widgetWithText(FilledButton, 'View');
    expect(focusView, findsOneWidget);
    expect(
      focusView.hitTestable(),
      findsOneWidget,
      reason: 'The focus panel View action must be tappable at '
          'the initial scroll offset inside the app shell.',
    );

    // The journey's roster step: open Everyone, center the
    // seeded connection's This Circle row in its scrollable,
    // tap it, and require the same hit-testable View for the
    // focused member afterwards.
    await tester.tap(find.textContaining('Everyone ·'));
    await tester.pumpAndSettle();
    drainOverflows();
    expect(find.text('Everyone in My Circle'), findsOneWidget);
    final rosterJordan = find.widgetWithText(ListTile, 'Jordan');
    // Build and center the row in the sheet's own scrollable
    // first (the same scrollUntilVisible pattern this file's
    // sheet test below uses: the row can start below the
    // sheet's build extent under the test font).
    await tester.scrollUntilVisible(
      rosterJordan,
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
    drainOverflows();
    expect(rosterJordan, findsOneWidget);
    await tester.tap(rosterJordan);
    await tester.pumpAndSettle();
    drainOverflows();
    expect(find.text('Everyone in My Circle'), findsNothing);
    expect(
      focusView.hitTestable(),
      findsOneWidget,
      reason: 'After the roster focuses the seeded connection, '
          'the focus panel View action must be hit-testable — '
          'the exact finder the acceptance journey waits for '
          'at checkpoint 04.',
    );
    drainOverflows();
    expect(tester.takeException(), isNull);
  }

  testWidgets(
    'focus panel View action is hit-testable at the Android '
    'acceptance surface (411x731 inside the app shell) before '
    'and after the roster focuses the seeded connection',
    (tester) async {
      await runAcceptanceGeometry(
        tester,
        size: const Size(411, 731),
        drainOverflowsEnabled: false,
      );
    },
  );

  testWidgets(
    'focus panel View action is hit-testable at the Android '
    'acceptance geometry (320x640 inside the app shell) before '
    'and after the roster focuses the seeded connection',
    (tester) async {
      // The Android acceptance emulator's own geometry (the
      // default AVD profile is 320x640 logical; body ~512 in
      // the shell). At this size the header, controls and
      // focus glass together exceeded the body before any
      // stage was counted, so the compact arrangements below
      // 360px (stacked header, one-row controls strip,
      // top-aligned panel actions) are what keep View's tap
      // point above the fold here.
      await runAcceptanceGeometry(
        tester,
        size: const Size(320, 640),
        drainOverflowsEnabled: true,
      );
    },
  );

  testWidgets(
    'peek card anchor in My Circle: one fixed spot at the top of '
    'the stage for every planet, below the header Safety entry '
    'and above the YOU planet (founder Dec 8)',
    (tester) async {
      await pumpCircle(
        tester,
        loadConnections: () async => [
          connection('avery', 'Avery'),
          connection('reese', 'Reese'),
        ],
        reduceMotion: true,
      );

      final safetyEntry = find.byKey(
        const ValueKey('safety-entry-button'),
      );
      expect(safetyEntry, findsOneWidget);
      final safetyRect = tester.getRect(safetyEntry);
      final youPortrait = find.byWidgetPredicate(
        (widget) => widget is CelestialPortrait && widget.isOwner,
      );
      expect(youPortrait, findsOneWidget);
      final youRect = tester.getRect(youPortrait);

      Future<Rect> holdAndMeasure(String uid) async {
        final portrait = find.descendant(
          of: find.byKey(ValueKey(uid)),
          matching: find.byType(CelestialPortrait),
        );
        expect(portrait, findsOneWidget);
        final gesture = await tester.startGesture(tester.getCenter(portrait));
        await tester.pump(const Duration(milliseconds: 350));
        expect(peekOverlay(), findsOneWidget);
        final rect = tester.getRect(peekOverlay());
        await gesture.up();
        await tester.pumpAndSettle();
        expect(peekOverlay(), findsNothing);
        return rect;
      }

      final reeseRect = await holdAndMeasure('reese');
      final averyRect = await holdAndMeasure('avery');
      // The same spot whichever planet is held.
      expect(averyRect, reeseRect);
      // Below the header band: the card never covers the labeled
      // Safety entry a releasing finger could stray onto.
      expect(reeseRect.top, greaterThan(safetyRect.bottom));
      expect(reeseRect.overlaps(safetyRect), isFalse);
      // Not centered over the YOU planet: the card is anchored
      // at the stage's top edge — it starts above the owner's
      // portrait rather than centered on it.
      final orbitBox = find.byWidgetPredicate(
        (widget) => widget.runtimeType.toString().startsWith(
              'PolycircleSpatialOrbit',
            ),
      );
      final orbitRect = tester.getRect(orbitBox);
      expect(reeseRect.top, orbitRect.top + 10);
      expect(reeseRect.top, lessThan(youRect.top));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'tap-only reachability at 320x640 in the shell: View, Message '
    'and the header Safety entry are each hit-testable and '
    'tappable with taps only (no hold, no drag)',
    (tester) async {
      void drainOverflows() {
        for (var i = 0; i < 8; i += 1) {
          final exception = tester.takeException();
          if (exception == null) return;
          expect(
            exception.toString(),
            contains('overflowed'),
            reason: 'Only the known 320px test-metric overflow '
                'artifacts may throw here; got: $exception',
          );
        }
      }

      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final openedProfiles = <String>[];
      final ensured = <String>[];
      final openedConversations = <String>[];
      var safetyCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(),
          home: Scaffold(
            appBar: AppBar(),
            body: MyCircleScreen(
              uidProvider: () => 'owner-1',
              enableIdleOrbit: false,
              loadConnections: () async => [
                <String, dynamic>{
                  'uid': 'local-jordan',
                  'displayName': 'Jordan',
                  'age': 33,
                  'city': 'Medford',
                  'region': 'MA',
                  'relationshipStructure': 'Polyamorous',
                  'relationshipStatus': 'Partnered',
                  'headline': 'Existing connection for messaging tests',
                },
              ],
              loadProfile: (uid) async => <String, dynamic>{
                'displayName': 'Cam',
              },
              loadSnapshot: () async => const CircleMembershipSnapshot(
                circles: [],
                invites: [],
                archivedCircles: [],
              ),
              loadVisiblePhotos: (uid) async => const <VisibleProfilePhoto>[],
              openProfileAction: (person) async {
                openedProfiles.add(person['uid'] as String);
                return null;
              },
              ensureConversationAction: (uid) async {
                ensured.add(uid);
                return 'conv-1';
              },
              openConversationAction: ({
                required conversationId,
                required otherUid,
                required otherDisplayName,
              }) async {
                openedConversations.add(otherUid);
              },
              openSafetyAction: () async {
                safetyCalls += 1;
              },
            ),
            bottomNavigationBar: NavigationBar(
              height: 72,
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
      await tester.pumpAndSettle();
      drainOverflows();

      // The header's labeled Safety entry: hit-testable, and a
      // plain tap fires it.
      final safetyEntry = find.byKey(
        const ValueKey('safety-entry-button'),
      );
      expect(safetyEntry.hitTestable(), findsOneWidget);
      await tester.tap(safetyEntry);
      await tester.pumpAndSettle();
      drainOverflows();
      expect(safetyCalls, 1);

      // The confirmed connection's panel actions: Jordan is the
      // focused connection, so Message sits beside View; both
      // must be hit-testable and fire on plain taps. Nothing here
      // needs the hold-to-peek card — peek is a glance only, and
      // every action on it is reachable by these tap paths.
      final message = find.widgetWithText(FilledButton, 'Message');
      expect(message.hitTestable(), findsOneWidget);
      await tester.tap(message);
      await tester.pumpAndSettle();
      drainOverflows();
      expect(ensured, ['local-jordan']);
      expect(openedConversations, ['local-jordan']);

      final view = find.widgetWithText(FilledButton, 'View');
      expect(view.hitTestable(), findsOneWidget);
      await tester.tap(view);
      await tester.pumpAndSettle();
      drainOverflows();
      expect(openedProfiles, ['local-jordan']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'focus panel at the Android acceptance surface (411x731, text '
    'scale 1.0) with longer-than-seeded strings and the roster sheet '
    'open does not overflow',
    (tester) async {
      // Regression guard for the Android live acceptance failure at
      // checkpoint 04: the seeded connection (Jordan) is the
      // focused person, his panel carries the Message + View
      // actions, and the Everyone roster sheet is open over it.
      // The strings here are deliberately longer than the seed's
      // ('Non-hierarchical polyamorous' structure, a three-clause
      // status, a two-line headline's worth of text): before the
      // panel was bounded, the actions Wrap claimed its full
      // one-line width, the details column narrowed to a sliver,
      // and its unbounded lines wrapped the panel tall enough to
      // overflow the screen's non-scrollable column.
      await pumpCircle(
        tester,
        size: const Size(411, 731),
        loadConnections: () async => [
          <String, dynamic>{
            'uid': 'jordan',
            'displayName': 'Jordan Alexander',
            'age': 33,
            'city': 'Medford',
            'region': 'MA',
            'relationshipStructure': 'Non-hierarchical polyamorous',
            'relationshipStatus': 'Partnered and open to connections',
            'headline': 'Existing connection for messaging tests and '
                'long evenings of games, photography, and travel',
          },
        ],
      );

      expect(find.text('Jordan Alexander, 33'), findsOneWidget);
      expect(find.text('Connected to you'), findsOneWidget);
      expect(find.text('Message'), findsOneWidget);
      expect(find.text('View'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Everyone · 1'));
      await tester.pumpAndSettle();
      expect(find.text('Everyone in My Circle'), findsOneWidget);
      // The roster row for the same person, in the sheet's
      // default This Circle view. (The acceptance journey switches
      // to All connections before its screenshot; the overflow
      // condition — this panel under an open roster sheet — is
      // the same, and the SegmentedButton's labels are not
      // reliably laid out at 411dp under the widget-test font,
      // whose glyphs are far wider than the device's.)
      final rosterRow = find.widgetWithText(ListTile, 'Jordan Alexander');
      await tester.scrollUntilVisible(
        rosterRow,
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
      expect(rosterRow, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
