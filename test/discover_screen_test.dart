import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/discover/discover_screen.dart';
import 'package:polycircle/services/connection_service.dart';
import 'package:polycircle/services/discover_location_service.dart';
import 'package:polycircle/services/discovery_service.dart';
import 'package:polycircle/services/profile_media_service.dart';
import 'package:polycircle/widgets/discovery_orbit.dart';
import 'package:polycircle/widgets/learn_entry_button.dart';
import 'package:polycircle/widgets/orbit_night_sky.dart';
import 'package:polycircle/widgets/safety_entry_button.dart';

Map<String, dynamic> _profile(int index) => {
      'uid': 'profile-$index',
      'displayName': 'Profile $index',
      'age': 25 + index,
      'city': 'Fictional City',
      'region': 'FC',
      'headline': 'An emulator-safe nearby world',
      'intentionTags': ['Friendship', 'Dating'],
    };

class _FakeDiscoverRepository implements DiscoverRepository {
  _FakeDiscoverRepository({
    Map<int, int>? candidateCounts,
    this.duplicateAtPageBoundary = false,
    this.nextPageGate,
  }) : candidateCounts = candidateCounts ?? const {20: 2};

  int distanceMiles = 20;
  final Map<int, int> candidateCounts;
  final bool duplicateAtPageBoundary;
  final Future<void>? nextPageGate;
  final List<int> savedDistances = [];
  final List<String?> requestedCursors = [];
  int candidateLoads = 0;
  int locationUpdates = 0;
  int locationUpdateFailures = 0;

  @override
  Future<DiscoverPage> loadCandidates({
    int limit = discoverPageSize,
    String? cursor,
  }) async {
    candidateLoads++;
    requestedCursors.add(cursor);
    if (cursor != null && nextPageGate != null) await nextPageGate;
    final count = candidateCounts[distanceMiles] ?? 0;
    final pageIndex = cursor == null ? 0 : int.parse(cursor.split('-').last);
    final start = pageIndex * limit;
    final end = start + limit < count ? start + limit : count;
    final profiles = start >= count
        ? const <Map<String, dynamic>>[]
        : List.generate(
            end - start,
            (index) => _profile(start + index),
            growable: true,
          );
    if (duplicateAtPageBoundary && pageIndex > 0 && profiles.isNotEmpty) {
      profiles[0] = _profile(start - 1);
    }
    final hasMore = end < count;
    return DiscoverPage(
      profiles: profiles,
      nextCursor: hasMore ? 'page-${pageIndex + 1}' : null,
      hasMore: hasMore,
    );
  }

  @override
  Future<int> loadDistanceMiles() async => distanceMiles;

  @override
  Future<void> saveDistanceMiles(int distanceMiles) async {
    this.distanceMiles = distanceMiles;
    savedDistances.add(distanceMiles);
  }

  @override
  Future<void> updateLocation({
    required double latitude,
    required double longitude,
    required double accuracyMeters,
    required DateTime observedAt,
  }) async {
    locationUpdates++;
    if (locationUpdateFailures > 0) {
      locationUpdateFailures--;
      throw StateError('Simulated location write failure.');
    }
  }
}

class _FakeLocationProvider implements DiscoverLocationProvider {
  _FakeLocationProvider(this.outcome);

  DiscoverLocationOutcome outcome;
  int requests = 0;
  int settingsOpens = 0;

  @override
  Future<void> openSettings(DiscoverLocationStatus status) async {
    settingsOpens++;
  }

  @override
  Future<DiscoverLocationOutcome> requestCurrentLocation() async {
    requests++;
    return outcome;
  }
}

DiscoverLocationOutcome _readyLocation() => DiscoverLocationOutcome(
      DiscoverLocationStatus.ready,
      sample: DiscoverLocationSample(
        latitude: 12.3456,
        longitude: -45.6789,
        accuracyMeters: 250,
        observedAt: DateTime.now(),
      ),
    );

Widget _app(
  _FakeDiscoverRepository repository,
  _FakeLocationProvider location, {
  DiscoverLocationSession? locationSession,
  Future<bool> Function(String uid)? likeUser,
  Future<void> Function(String uid)? passUser,
  Future<void> Function(String uid)? returnPassedProfile,
  Widget Function(String uid)? profileImageBuilder,
  Future<List<VisibleProfilePhoto>> Function(String uid)? profilePhotosLoader,
  VoidCallback? openLearnAction,
  bool reduceMotion = true,
}) {
  return MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        disableAnimations: reduceMotion,
        accessibleNavigation: reduceMotion,
      ),
      child: child!,
    ),
    home: Scaffold(
      body: DiscoverScreen(
        discovery: repository,
        locationProvider: location,
        locationSession: locationSession ?? DiscoverLocationSession(),
        likeUser: likeUser ?? (_) async => false,
        passUser: passUser ?? (_) async {},
        returnPassedProfile: returnPassedProfile,
        onViewProfile: (_) {},
        profileImageBuilder: profileImageBuilder ??
            (profilePhotosLoader == null
                ? (_) => const ColoredBox(color: Colors.deepPurple)
                : null),
        profilePhotosLoader: profilePhotosLoader,
        openLearnAction: openLearnAction,
      ),
    ),
  );
}

Future<void> _nextProfiles(WidgetTester tester, int count) async {
  for (var step = 0; step < count; step++) {
    // The focus panel's height varies with the star row it carries
    // (the send action, or the load-failed retry note that replaced
    // the old silent absence), so scroll the Next control into the
    // clear before tapping it.
    await tester.ensureVisible(
      find.byKey(const ValueKey('discovery-next-profile')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('discovery-next-profile')),
    );
    await tester.pumpAndSettle();
  }
}

void main() {
  // Founder direction + refinement, 2026-12-07: the Discover header
  // carries BOTH labeled entries — Learn (book + "Learn") and Safety
  // (shield + "Safety") — high-contrast near-white (the dark theme's
  // textPrimary, 0xFFF8F1FF) on the night sky, never muted
  // purple-on-purple. A safety control that can't be seen is a
  // safety failure.
  testWidgets(
    'Discover header carries labeled high-contrast Learn and Safety '
    'entries',
    (tester) async {
      var learnCalls = 0;
      await tester.pumpWidget(
        _app(
          _FakeDiscoverRepository(),
          _FakeLocationProvider(_readyLocation()),
          openLearnAction: () {
            learnCalls += 1;
          },
        ),
      );
      await tester.pumpAndSettle();

      final learnEntry = find.byKey(const ValueKey('learn-entry-button'));
      expect(learnEntry, findsOneWidget);
      expect(find.byIcon(Icons.menu_book_outlined), findsOneWidget);
      expect(
        find.descendant(of: learnEntry, matching: find.text('Learn')),
        findsOneWidget,
      );
      final learnButton = tester.widget<LearnEntryButton>(
        find.byType(LearnEntryButton),
      );
      expect(learnButton.foregroundColor, const Color(0xFFF8F1FF));

      final safetyEntry = find.byKey(const ValueKey('safety-entry-button'));
      expect(safetyEntry, findsOneWidget);
      expect(find.byIcon(Icons.shield_outlined), findsOneWidget);
      expect(
        find.descendant(of: safetyEntry, matching: find.text('Safety')),
        findsOneWidget,
      );
      expect(find.byTooltip('Safety center'), findsOneWidget);
      final safetyButton = tester.widget<SafetyEntryButton>(
        find.byType(SafetyEntryButton),
      );
      expect(safetyButton.foregroundColor, const Color(0xFFF8F1FF));

      // The contrast pin: both foregrounds must clear a 4.5:1 ratio
      // against the night-sky header band, so a muted-purple
      // regression fails here.
      const band = OrbitNightSky.baseColor;
      for (final fg in [
        learnButton.foregroundColor!,
        safetyButton.foregroundColor!,
      ]) {
        final ratio =
            (fg.computeLuminance() + 0.05) / (band.computeLuminance() + 0.05);
        expect(ratio, greaterThan(4.5));
      }

      await tester.tap(learnEntry);
      await tester.pumpAndSettle();
      expect(learnCalls, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Discover header entries fit at 200% text on a 320px phone',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              accessibleNavigation: true,
              textScaler: const TextScaler.linear(2),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: DiscoverScreen(
              discovery: _FakeDiscoverRepository(),
              locationProvider: _FakeLocationProvider(_readyLocation()),
              locationSession: DiscoverLocationSession(),
              likeUser: (_) async => false,
              passUser: (_) async {},
              onViewProfile: (_) {},
              profileImageBuilder: (_) =>
                  const ColoredBox(color: Colors.deepPurple),
              openLearnAction: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      for (final key in [
        const ValueKey('learn-entry-button'),
        const ValueKey('safety-entry-button'),
      ]) {
        final entry = find.byKey(key);
        expect(entry, findsOneWidget, reason: '$key');
        expect(tester.getRect(entry).right, lessThanOrEqualTo(320));
        expect(tester.getRect(entry).left, greaterThanOrEqualTo(0));
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Discover uses the shared decorative night sky, not Circle trust',
      (tester) async {
    await tester.pumpWidget(
      _app(_FakeDiscoverRepository(), _FakeLocationProvider(_readyLocation())),
    );
    await tester.pumpAndSettle();
    final sky = find.byType(OrbitNightSky);
    expect(sky, findsOneWidget);
    expect(Theme.of(tester.element(sky)).brightness, Brightness.dark);
    final image = tester.widget<Image>(
      find.descendant(of: sky, matching: find.byType(Image)),
    );
    expect(image.image, const AssetImage(OrbitNightSky.artworkAsset));
    expect(image.excludeFromSemantics, isTrue);
    expect(find.text('WORLD PREVIEW'), findsOneWidget);
    expect(find.text('Connected to you'), findsNothing);
    expect(find.byType(DiscoveryOrbit), findsOneWidget);
  });

  // Founder ruling, Dec 9: the orbit stays still while a card is
  // viewed, but the sky in the background keeps moving. Discover
  // now asks the shared night sky to drift — the same living
  // backdrop My Circle uses — and the widget's own gating keeps
  // Reduce Motion in charge.
  testWidgets(
      'Discover sky drifts on its own while a profile card is displayed',
      (tester) async {
    await tester.pumpWidget(
      _app(
        _FakeDiscoverRepository(),
        _FakeLocationProvider(_readyLocation()),
        reduceMotion: false,
      ),
    );
    // No pumpAndSettle in this test: with motion allowed, the
    // sky's controller repeats forever by design, so the test
    // pumps fixed durations, the way the My Circle sky test does.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));

    // A person's card is on screen — the state the ruling is about.
    expect(find.text('WORLD PREVIEW'), findsOneWidget);
    expect(find.text('Profile 0, 25'), findsOneWidget);
    final sky = tester.widget<OrbitNightSky>(find.byType(OrbitNightSky));
    expect(sky.driftEnabled, isTrue);

    Offset skyOffset() {
      final transform =
          tester.widget<Transform>(find.byKey(OrbitNightSky.driftKey));
      final translation = transform.transform.getTranslation();
      return Offset(translation.x, translation.y);
    }

    final first = skyOffset();
    await tester.pump(const Duration(seconds: 5));

    // The sky moved on its own; the person on the card did not change.
    expect((skyOffset() - first).distance, greaterThan(3));
    expect(find.text('Profile 0, 25'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Discover sky stays still under Reduce Motion', (tester) async {
    await tester.pumpWidget(
      _app(_FakeDiscoverRepository(), _FakeLocationProvider(_readyLocation())),
    );
    await tester.pumpAndSettle();

    // The wiring is on — the sky is asked to drift — but Reduce
    // Motion wins, as it does on My Circle: the phase never
    // leaves rest, even as seconds pass.
    final sky = tester.widget<OrbitNightSky>(find.byType(OrbitNightSky));
    expect(sky.driftEnabled, isTrue);

    Offset skyOffset() {
      final transform =
          tester.widget<Transform>(find.byKey(OrbitNightSky.driftKey));
      final translation = transform.transform.getTranslation();
      return Offset(translation.x, translation.y);
    }

    expect(skyOffset(), Offset.zero);
    await tester.pump(const Duration(seconds: 5));
    expect(skyOffset(), Offset.zero);
    expect(tester.takeException(), isNull);
  });

  testWidgets('20-mile default is saved-state authoritative and loads nearby',
      (tester) async {
    final repository = _FakeDiscoverRepository();
    final location = _FakeLocationProvider(_readyLocation());

    await tester.pumpWidget(_app(repository, location));
    await tester.pumpAndSettle();

    expect(find.text('Within 20 mi'), findsOneWidget);
    expect(repository.locationUpdates, 1);
    expect(repository.candidateLoads, 1);
    expect(find.text('Profile 0, 25'), findsOneWidget);
  });

  testWidgets(
    'remount after a successful init reloads candidates without a second location write',
    (tester) async {
      final session = DiscoverLocationSession();
      final repository = _FakeDiscoverRepository();
      final location = _FakeLocationProvider(_readyLocation());

      await tester.pumpWidget(
        _app(repository, location, locationSession: session),
      );
      await tester.pumpAndSettle();

      expect(repository.locationUpdates, 1);
      expect(repository.candidateLoads, 1);
      expect(location.requests, 1);

      // The shell remounts Discover on entry: dispose the screen and
      // mount a fresh one against the same session.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        _app(repository, location, locationSession: session),
      );
      await tester.pumpAndSettle();

      // Candidates reload on entry, but the fresh session write is
      // reused: no second location write and no second GPS read.
      expect(repository.candidateLoads, 2);
      expect(repository.locationUpdates, 1);
      expect(location.requests, 1);
      expect(find.text('Profile 0, 25'), findsOneWidget);
    },
  );

  testWidgets(
    'remount after a failed location write retries the write',
    (tester) async {
      final session = DiscoverLocationSession();
      final repository = _FakeDiscoverRepository()..locationUpdateFailures = 1;
      final location = _FakeLocationProvider(_readyLocation());

      await tester.pumpWidget(
        _app(repository, location, locationSession: session),
      );
      await tester.pumpAndSettle();

      // The write failed, so nothing was recorded in the session and no
      // candidates could load.
      expect(repository.locationUpdates, 1);
      expect(repository.candidateLoads, 0);
      expect(session.lastSuccessfulLocationWriteAt, isNull);
      expect(find.text('Discover is taking a break'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        _app(repository, location, locationSession: session),
      );
      await tester.pumpAndSettle();

      // The remount retries the write instead of reusing a success that
      // never happened; this time it lands and candidates load.
      expect(repository.locationUpdates, 2);
      expect(repository.candidateLoads, 1);
      expect(session.lastSuccessfulLocationWriteAt, isNotNull);
      expect(find.text('Profile 0, 25'), findsOneWidget);
    },
  );

  testWidgets('first page is 15 and profile 12 prefetches the next 15',
      (tester) async {
    final repository = _FakeDiscoverRepository(
      candidateCounts: const {20: 45},
    );
    final location = _FakeLocationProvider(_readyLocation());

    await tester.pumpWidget(_app(repository, location));
    await tester.pumpAndSettle();

    expect(repository.requestedCursors, [null]);
    expect(find.text('1 / 15+'), findsOneWidget);

    await _nextProfiles(tester, 10);
    expect(repository.candidateLoads, 1);
    expect(find.text('11 / 15+'), findsOneWidget);

    await _nextProfiles(tester, 1);
    expect(repository.requestedCursors, [null, 'page-1']);
    expect(find.text('12 / 30+'), findsOneWidget);
  });

  testWidgets('rotation continues through profiles 16, 31, and 45',
      (tester) async {
    final repository = _FakeDiscoverRepository(
      candidateCounts: const {20: 45},
    );
    final location = _FakeLocationProvider(_readyLocation());
    await tester.pumpWidget(_app(repository, location));
    await tester.pumpAndSettle();

    await _nextProfiles(tester, 15);
    expect(find.text('Profile 15, 40'), findsOneWidget);
    expect(find.text('16 / 30+'), findsOneWidget);

    await _nextProfiles(tester, 11);
    expect(repository.requestedCursors, [null, 'page-1', 'page-2']);
    expect(find.text('27 / 45'), findsOneWidget);

    await _nextProfiles(tester, 4);
    expect(find.text('Profile 30, 55'), findsOneWidget);
    await _nextProfiles(tester, 14);
    expect(find.text('Profile 44, 69'), findsOneWidget);
    expect(find.text('45 / 45'), findsOneWidget);
    final next = tester.widget<IconButton>(
      find.byKey(const ValueKey('discovery-next-profile')),
    );
    expect(next.onPressed, isNull);
    await tester.drag(
      find.byKey(const ValueKey('discover-world-scroll-view')),
      const Offset(0, -1800),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('You’ve explored the nearby worlds available right now.'),
      findsOneWidget,
    );
  });

  testWidgets('a delayed prefetch advances naturally after the page boundary',
      (tester) async {
    final gate = Completer<void>();
    final repository = _FakeDiscoverRepository(
      candidateCounts: const {20: 30},
      nextPageGate: gate.future,
    );
    final location = _FakeLocationProvider(_readyLocation());
    await tester.pumpWidget(_app(repository, location));
    await tester.pumpAndSettle();

    for (var step = 0; step < 14; step++) {
      await tester.tap(
        find.byKey(const ValueKey('discovery-next-profile')),
      );
      await tester.pump(const Duration(milliseconds: 520));
    }
    expect(find.text('Profile 14, 39'), findsOneWidget);
    expect(repository.candidateLoads, 2);

    await tester.tap(
      find.byKey(const ValueKey('discovery-next-profile')),
    );
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('discovery-next-profile')),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Profile 15, 40'), findsOneWidget);
    expect(find.text('16 / 30'), findsOneWidget);
  });

  testWidgets('duplicate UIDs in a later response are not appended twice',
      (tester) async {
    final repository = _FakeDiscoverRepository(
      candidateCounts: const {20: 31},
      duplicateAtPageBoundary: true,
    );
    final location = _FakeLocationProvider(_readyLocation());
    await tester.pumpWidget(_app(repository, location));
    await tester.pumpAndSettle();

    await _nextProfiles(tester, 11);
    expect(find.text('12 / 29+'), findsOneWidget);
    await _nextProfiles(tester, 4);
    expect(find.text('Profile 16, 41'), findsOneWidget);
    expect(find.text('16 / 29+'), findsOneWidget);
  });

  testWidgets('profile photos are loaded only for the near-visible window',
      (tester) async {
    final repository = _FakeDiscoverRepository(
      candidateCounts: const {20: 45},
    );
    final location = _FakeLocationProvider(_readyLocation());
    final requestedPhotos = <String>{};
    await tester.pumpWidget(
      _app(
        repository,
        location,
        profileImageBuilder: (uid) {
          requestedPhotos.add(uid);
          return const ColoredBox(color: Colors.deepPurple);
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(requestedPhotos.length,
        lessThanOrEqualTo(DiscoveryOrbitMath.maxVisibleProfiles));
    expect(requestedPhotos.length, lessThan(discoverPageSize));
  });

  testWidgets('protected photo metadata requests are serialized',
      (tester) async {
    final repository = _FakeDiscoverRepository(
      candidateCounts: const {20: 15},
    );
    final location = _FakeLocationProvider(_readyLocation());
    final requestedPhotos = <String>[];
    final requests = <Completer<List<VisibleProfilePhoto>>>[];

    await tester.pumpWidget(
      _app(
        repository,
        location,
        profilePhotosLoader: (uid) {
          requestedPhotos.add(uid);
          final request = Completer<List<VisibleProfilePhoto>>();
          requests.add(request);
          return request.future;
        },
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(requestedPhotos, ['profile-0']);
    requests.first.complete(const <VisibleProfilePhoto>[]);
    await tester.pump();
    await tester.pump();

    expect(requestedPhotos.length, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    requests[1].complete(const <VisibleProfilePhoto>[]);
    await tester.pump();
  });

  testWidgets('changing radius saves and reloads the Orbit population',
      (tester) async {
    final repository = _FakeDiscoverRepository(
      candidateCounts: const {20: 1, 50: 5},
    );
    final location = _FakeLocationProvider(_readyLocation());
    await tester.pumpWidget(_app(repository, location));
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('discover-radius-control')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('discover-radius-sheet')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('discover-radius-50')));
    await tester.pumpAndSettle();

    expect(repository.savedDistances, [50]);
    expect(repository.candidateLoads, 2);
    expect(repository.requestedCursors, [null, null]);
    expect(find.text('Within 50 mi'), findsOneWidget);
    expect(find.text('1 / 5'), findsOneWidget);
  });

  testWidgets('pull-to-refresh starts a fresh cursor session', (tester) async {
    final repository = _FakeDiscoverRepository(
      candidateCounts: const {20: 20},
    );
    final location = _FakeLocationProvider(_readyLocation());
    await tester.pumpWidget(_app(repository, location));
    await tester.pumpAndSettle();

    await tester.drag(
      find.byKey(const ValueKey('discover-world-scroll-view')),
      const Offset(0, 350),
    );
    await tester.pumpAndSettle();

    expect(repository.requestedCursors, [null, null]);
    expect(find.text('1 / 15+'), findsOneWidget);
  });

  testWidgets('narrow Discover Pass end card stays readable and overflow-free',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final repository = _FakeDiscoverRepository();
    final location = _FakeLocationProvider(_readyLocation());
    await tester.pumpWidget(_app(repository, location));
    await tester.pumpAndSettle();
    await _nextProfiles(tester, 1);
    expect(find.text('2 / 2'), findsOneWidget);

    final pass = find.byKey(const ValueKey('discovery-pass'));
    await tester.drag(
      find.byKey(const ValueKey('discover-world-scroll-view')),
      const Offset(0, -500),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(pass);
    await tester.pumpAndSettle();
    expect(tester.getSize(find.text('Pass')).height, lessThan(30));
    await tester.tap(pass);
    await tester.pumpAndSettle();

    expect(find.text('1 / 1'), findsOneWidget);
    final endCard = find.byKey(const ValueKey('discover-end-of-results'));
    await tester.ensureVisible(endCard);
    await tester.pumpAndSettle();
    final message =
        find.text('You’ve explored the nearby worlds available right now.');
    expect(message, findsOneWidget);
    expect(tester.getSize(message).width, greaterThan(140));
    expect(find.text('Refresh'), findsWidgets);
    expect(find.text('Increase radius'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final action in ['Pass', 'Connect']) {
    testWidgets('$action updates remaining orbit count without a refresh',
        (tester) async {
      final repository = _FakeDiscoverRepository();
      final location = _FakeLocationProvider(_readyLocation());
      final actedOn = <String>[];
      await tester.pumpWidget(
        _app(
          repository,
          location,
          passUser: (uid) async {
            actedOn.add(uid);
          },
          likeUser: (uid) async {
            actedOn.add(uid);
            return false;
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('1 / 2'), findsOneWidget);
      await _nextProfiles(tester, 1);
      expect(find.text('2 / 2'), findsOneWidget);

      final actionKey = action == 'Pass'
          ? const ValueKey('discovery-pass')
          : const ValueKey('discovery-connect');
      await tester.drag(
        find.byKey(const ValueKey('discover-world-scroll-view')),
        const Offset(0, -500),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(actionKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(actionKey));
      await tester.pumpAndSettle();

      expect(actedOn, ['profile-1']);
      expect(find.text('Profile 0, 25'), findsOneWidget);
      expect(find.text('Profile 1, 26'), findsNothing);
      expect(find.text('1 / 1'), findsOneWidget);
      expect(find.text('1 / 2'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final action in ['Pass', 'Connect']) {
    testWidgets(
        '$action at the decision limit shows the plain limit state '
        'and keeps browsing', (tester) async {
      final repository = _FakeDiscoverRepository();
      final location = _FakeLocationProvider(_readyLocation());
      await tester.pumpWidget(
        _app(
          repository,
          location,
          passUser: (uid) async =>
              throw const DiscoverDecisionLimitException(50),
          likeUser: (uid) async =>
              throw const DiscoverDecisionLimitException(50),
        ),
      );
      await tester.pumpAndSettle();

      final actionKey = action == 'Pass'
          ? const ValueKey('discovery-pass')
          : const ValueKey('discovery-connect');
      await tester.drag(
        find.byKey(const ValueKey('discover-world-scroll-view')),
        const Offset(0, -500),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(actionKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(actionKey));
      await tester.pumpAndSettle();

      // The limit banner sits at the top of Discover; scroll back up to
      // where a person sees it (the ListView only builds it on screen).
      await tester.drag(
        find.byKey(const ValueKey('discover-world-scroll-view')),
        const Offset(0, 500),
      );
      await tester.pumpAndSettle();

      // The limit state is on the page, in plain words, with no error
      // copy and no purchase prompt.
      expect(
        find.byKey(const ValueKey('discover-decision-limit')),
        findsOneWidget,
      );
      expect(
        find.textContaining('free Discover limit'),
        findsWidgets,
      );
      expect(find.text('Could not save that Pass right now.'), findsNothing);
      expect(find.text('Could not send interest right now.'), findsNothing);
      expect(find.textContaining('Upgrade'), findsNothing);

      // Browsing is not blocked: the focused profile is still on screen
      // and the count is unchanged — the refused decision removed nobody.
      expect(find.text('Profile 0, 25'), findsOneWidget);
      expect(find.text('1 / 2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Discover limit banner clears once a decision succeeds again',
      (tester) async {
    final repository = _FakeDiscoverRepository();
    final location = _FakeLocationProvider(_readyLocation());
    var attempts = 0;
    await tester.pumpWidget(
      _app(
        repository,
        location,
        passUser: (uid) async {
          attempts += 1;
          if (attempts == 1) {
            throw const DiscoverDecisionLimitException(50);
          }
        },
      ),
    );
    await tester.pumpAndSettle();

    Future<void> tapPass() async {
      await tester.drag(
        find.byKey(const ValueKey('discover-world-scroll-view')),
        const Offset(0, -500),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('discovery-pass')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('discovery-pass')));
      await tester.pumpAndSettle();
    }

    Future<void> backToTop() async {
      await tester.drag(
        find.byKey(const ValueKey('discover-world-scroll-view')),
        const Offset(0, 500),
      );
      await tester.pumpAndSettle();
    }

    await tapPass();
    await backToTop();
    expect(
      find.byKey(const ValueKey('discover-decision-limit')),
      findsOneWidget,
    );
    expect(find.text('Profile 0, 25'), findsOneWidget);

    // The window has room again: the next Pass succeeds, removes the
    // profile, and the limit state clears with it.
    await tapPass();
    await backToTop();
    expect(attempts, 2);
    expect(
      find.byKey(const ValueKey('discover-decision-limit')),
      findsNothing,
    );
    expect(find.text('Profile 1, 26'), findsOneWidget);
    expect(find.text('1 / 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final action in ['Pass', 'Connect']) {
    testWidgets('$action at the first batch edge keeps the next profile stable',
        (tester) async {
      final repository = _FakeDiscoverRepository(
        candidateCounts: const {20: 30},
      );
      final location = _FakeLocationProvider(_readyLocation());
      final actedOn = <String>[];
      await tester.pumpWidget(
        _app(
          repository,
          location,
          passUser: (uid) async {
            actedOn.add(uid);
          },
          likeUser: (uid) async {
            actedOn.add(uid);
            return false;
          },
        ),
      );
      await tester.pumpAndSettle();
      await _nextProfiles(tester, 14);
      expect(find.text('Profile 14, 39'), findsOneWidget);

      final actionKey = action == 'Pass'
          ? const ValueKey('discovery-pass')
          : const ValueKey('discovery-connect');
      await tester.drag(
        find.byKey(const ValueKey('discover-world-scroll-view')),
        const Offset(0, -500),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(actionKey));
      await tester.pumpAndSettle();

      expect(actedOn, ['profile-14']);
      expect(find.text('Profile 15, 40'), findsOneWidget);
      expect(find.text('15 / 29'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('permission denied is clear, retryable, and links to settings',
      (tester) async {
    final repository = _FakeDiscoverRepository();
    final location = _FakeLocationProvider(
      const DiscoverLocationOutcome(DiscoverLocationStatus.denied),
    );
    await tester.pumpWidget(_app(repository, location));
    await tester.pumpAndSettle();

    expect(find.text('Nearby Discover needs your location'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('discover-location-retry')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('discover-location-settings')),
      findsOneWidget,
    );
    expect(repository.candidateLoads, 0);

    await tester.tap(
      find.byKey(const ValueKey('discover-location-settings')),
    );
    await tester.pump();
    expect(location.settingsOpens, 1);
  });

  testWidgets('empty state only widens radius after an explicit action',
      (tester) async {
    final repository = _FakeDiscoverRepository(
      candidateCounts: const {20: 0, 30: 1},
    );
    final location = _FakeLocationProvider(_readyLocation());
    await tester.pumpWidget(_app(repository, location));
    await tester.pumpAndSettle();

    expect(find.text('No new worlds within 20 miles.'), findsOneWidget);
    expect(repository.savedDistances, isEmpty);

    await tester.tap(
      find.byKey(const ValueKey('discover-increase-radius')),
    );
    await tester.pumpAndSettle();

    expect(repository.savedDistances, [30]);
    expect(find.text('Profile 0, 25'), findsOneWidget);
  });

  for (final viewport in <Size>[
    const Size(320, 700),
    const Size(390, 800),
    const Size(430, 900),
  ]) {
    testWidgets(
        'full Discover world has no overflow at ${viewport.width.toInt()}x${viewport.height.toInt()}',
        (tester) async {
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = _FakeDiscoverRepository(
        candidateCounts: const {20: 10},
      );
      final location = _FakeLocationProvider(_readyLocation());

      await tester.pumpWidget(_app(repository, location));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Within 20 mi'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('discover-world-scroll-view')),
        findsOneWidget,
      );
    });
  }
  testWidgets('Pass shows Undo; Undo returns the profile to Discover',
      (tester) async {
    final repository = _FakeDiscoverRepository();
    final location = _FakeLocationProvider(_readyLocation());
    final passed = <String>[];
    final returned = <String>[];
    await tester.pumpWidget(
      _app(
        repository,
        location,
        passUser: (uid) async {
          passed.add(uid);
        },
        returnPassedProfile: (uid) async {
          returned.add(uid);
        },
      ),
    );
    await tester.pumpAndSettle();
    await _nextProfiles(tester, 1);
    expect(find.text('Profile 1, 26'), findsOneWidget);

    await tester.drag(
      find.byKey(const ValueKey('discover-world-scroll-view')),
      const Offset(0, -500),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('discovery-pass')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('discovery-pass')));
    await tester.pumpAndSettle();

    expect(passed, ['profile-1']);
    expect(find.text('Profile 1, 26'), findsNothing);
    expect(find.text('Undo'), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();

    expect(returned, ['profile-1']);
    expect(find.text('Back in your Discover'), findsOneWidget);
    // The orbit keeps its current focus (a pass/undo never yanks the
    // member's view); the restored profile is back in the queue and
    // is the next one along.
    await _nextProfiles(tester, 1);
    expect(find.text('Profile 1, 26'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('Pass Undo failure is honest and restores nothing',
      (tester) async {
    final repository = _FakeDiscoverRepository();
    final location = _FakeLocationProvider(_readyLocation());
    await tester.pumpWidget(
      _app(
        repository,
        location,
        passUser: (uid) async {},
        returnPassedProfile: (uid) async {
          throw StateError('offline');
        },
      ),
    );
    await tester.pumpAndSettle();
    await _nextProfiles(tester, 1);
    await tester.drag(
      find.byKey(const ValueKey('discover-world-scroll-view')),
      const Offset(0, -500),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('discovery-pass')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('discovery-pass')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();

    expect(find.text('Profile 1, 26'), findsNothing);
    expect(find.text('Could not undo that Pass right now.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
