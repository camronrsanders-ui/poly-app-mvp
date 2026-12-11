import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/discover/discover_screen.dart';
import 'package:polycircle/screens/discover/shooting_star_review_screen.dart';
import 'package:polycircle/screens/profile/profile_detail_screen.dart';
import 'package:polycircle/services/discover_location_service.dart';
import 'package:polycircle/services/discovery_service.dart';
import 'package:polycircle/services/shooting_star_service.dart';
import 'package:polycircle/widgets/shooting_star_celestial.dart';
import 'package:polycircle/widgets/shooting_star_flight.dart';
import 'package:polycircle/widgets/shooting_star_mark.dart';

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
  @override
  Future<DiscoverPage> loadCandidates({
    int limit = discoverPageSize,
    String? cursor,
  }) async {
    return DiscoverPage(
      profiles: [_profile(0), _profile(1)],
      nextCursor: null,
      hasMore: false,
    );
  }

  @override
  Future<int> loadDistanceMiles() async => 20;

  @override
  Future<void> saveDistanceMiles(int distanceMiles) async {}

  @override
  Future<void> updateLocation({
    required double latitude,
    required double longitude,
    required double accuracyMeters,
    required DateTime observedAt,
  }) async {}
}

class _FakeLocationProvider implements DiscoverLocationProvider {
  @override
  Future<void> openSettings(DiscoverLocationStatus status) async {}

  @override
  Future<DiscoverLocationOutcome> requestCurrentLocation() async {
    return DiscoverLocationOutcome(
      DiscoverLocationStatus.ready,
      sample: DiscoverLocationSample(
        latitude: 12.3456,
        longitude: -45.6789,
        accuracyMeters: 250,
        observedAt: DateTime.now(),
      ),
    );
  }
}

class _FakeShootingStarRepository implements ShootingStarRepository {
  _FakeShootingStarRepository(this.inbox);

  ShootingStarInbox inbox;
  final List<String> sentTo = [];
  final List<(String, bool)> responses = [];
  int inboxLoads = 0;

  @override
  Future<ShootingStarInbox> loadInbox() async {
    inboxLoads++;
    return inbox;
  }

  @override
  Future<ShootingStarSendOutcome> sendStar(String toUid) async {
    sentTo.add(toUid);
    return const ShootingStarSendOutcome(
      expiresAtMs: 999,
      nextFreeStarAtMs: null,
    );
  }

  @override
  Future<void> respondToStar(String otherUid, {required bool accept}) async {
    responses.add((otherUid, accept));
    inbox = ShootingStarInbox(
      received: const [],
      sent: inbox.sent,
      quota: inbox.quota,
    );
  }
}

ShootingStarInbox _inbox({
  List<ShootingStarReceived> received = const [],
  List<ShootingStarSent> sent = const [],
  int sentInWindow = 0,
  int? nextFreeStarAtMs,
}) {
  return ShootingStarInbox(
    received: received,
    sent: sent,
    quota: ShootingStarQuota(
      limit: 1,
      windowMs: 7 * 24 * 60 * 60 * 1000,
      sentInWindow: sentInWindow,
      nextFreeStarAtMs: nextFreeStarAtMs,
    ),
  );
}

ShootingStarReceived _receivedStar() {
  return const ShootingStarReceived(
    fromUid: 'sender-1',
    displayName: 'Sender One',
    createdAtMs: 1000,
    expiresAtMs: 2000,
    profile: {
      'uid': 'sender-1',
      'displayName': 'Sender One',
      'age': 31,
      'city': 'Fictional City',
      'bio': 'Here for the long conversation.',
      'relationshipStructure': 'Polyamorous',
      'intentionTags': ['Dating'],
      'interests': ['Books'],
    },
  );
}

class _FlakyShootingStarRepository implements ShootingStarRepository {
  _FlakyShootingStarRepository(this.inbox);

  final ShootingStarInbox inbox;
  int failuresRemaining = 1;
  int inboxLoads = 0;

  @override
  Future<ShootingStarInbox> loadInbox() async {
    inboxLoads++;
    if (failuresRemaining > 0) {
      failuresRemaining--;
      throw StateError('Star inbox unavailable.');
    }
    return inbox;
  }

  @override
  Future<ShootingStarSendOutcome> sendStar(String toUid) async {
    return const ShootingStarSendOutcome(
      expiresAtMs: 999,
      nextFreeStarAtMs: null,
    );
  }

  @override
  Future<void> respondToStar(String otherUid, {required bool accept}) async {}
}

/// Scripted for the success-then-failure sequence: the first inbox
/// load succeeds with a free star, the send is refused (the free star
/// was already spent), the refresh the refusal triggers fails, and
/// the next load — the focus panel's Retry — succeeds with the spent
/// quota the server actually holds.
class _RefusedThenFlakyShootingStarRepository
    implements ShootingStarRepository {
  int inboxLoads = 0;
  final List<String> sendAttempts = [];

  static const nextFreeStarAtMs = 1893456000000;

  @override
  Future<ShootingStarInbox> loadInbox() async {
    inboxLoads++;
    if (inboxLoads == 2) {
      throw StateError('Star inbox unavailable.');
    }
    if (inboxLoads >= 3) {
      return _inbox(sentInWindow: 1, nextFreeStarAtMs: nextFreeStarAtMs);
    }
    return _inbox();
  }

  @override
  Future<ShootingStarSendOutcome> sendStar(String toUid) async {
    sendAttempts.add(toUid);
    throw const ShootingStarQuotaSpentException(nextFreeStarAtMs);
  }

  @override
  Future<void> respondToStar(String otherUid, {required bool accept}) async {}
}

Widget _discoverApp(ShootingStarRepository stars, {bool reduce = true}) {
  return MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
      child: child!,
    ),
    home: Scaffold(
      body: DiscoverScreen(
        discovery: _FakeDiscoverRepository(),
        locationProvider: _FakeLocationProvider(),
        locationSession: DiscoverLocationSession(),
        likeUser: (_) async => false,
        passUser: (_) async {},
        onViewProfile: (_) {},
        profileImageBuilder: (_) => const ColoredBox(color: Colors.deepPurple),
        shootingStarRepository: stars,
      ),
    ),
  );
}

void main() {
  testWidgets('motion policy skips the outbound flight under Reduce Motion', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return TextButton(
                onPressed: () => showShootingStarDeparture(context),
                child: const Text('Finish confirmed send'),
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('Finish confirmed send'));
    await tester.pump();
    expect(find.byKey(const ValueKey('shooting-star-departure')), findsNothing);
  });

  testWidgets('send action is available, sends, then shows sent state', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final stars = _FakeShootingStarRepository(_inbox());
    await tester.pumpWidget(_discoverApp(stars, reduce: false));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();

    final button = find.byKey(const ValueKey('discovery-shoot-star'));
    expect(button, findsOneWidget);
    expect(find.text('Send a Shooting Star'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(button).onPressed, isNotNull);

    // The Discover page scrolls; the star action sits below the fold
    // at this viewport height, so bring it into view before tapping.
    await tester.ensureVisible(button);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    await tester.tap(button);
    await tester.pump();
    await tester.pump();
    expect(
      find.byKey(const ValueKey('shooting-star-departure')),
      findsOneWidget,
    );
    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pump();
    expect(find.byKey(const ValueKey('shooting-star-departure')), findsNothing);

    expect(stars.sentTo, ['profile-0']);
    expect(find.text('Shooting star sent to Profile 0.'), findsOneWidget);
    expect(find.text('Shooting star sent'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
  });

  testWidgets('spent quota disables the action and names the return date', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const nextFree = 1797000000000;
    final stars = _FakeShootingStarRepository(
      _inbox(sentInWindow: 1, nextFreeStarAtMs: nextFree),
    );
    await tester.pumpWidget(_discoverApp(stars));
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('discovery-shoot-star'));
    expect(button, findsOneWidget);
    expect(
      find.text('Next free star ${shootingStarDateLabel(nextFree)}'),
      findsOneWidget,
    );
    expect(tester.widget<OutlinedButton>(button).onPressed, isNull);

    await tester.tap(button, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(stars.sentTo, isEmpty);
  });

  testWidgets('a pending star to the focused person shows the sent state', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final stars = _FakeShootingStarRepository(
      _inbox(
        sent: const [
          ShootingStarSent(
            toUid: 'profile-0',
            displayName: 'Profile 0',
            state: ShootingStarSentState.pending,
            createdAtMs: 1000,
            expiresAtMs: 2000,
          ),
        ],
        sentInWindow: 1,
        nextFreeStarAtMs: 1797000000000,
      ),
    );
    await tester.pumpWidget(_discoverApp(stars));
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('discovery-shoot-star'));
    expect(find.text('Shooting star sent'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
  });

  testWidgets('the banner opens the review and Connect answers the star', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final stars = _FakeShootingStarRepository(
      _inbox(received: [_receivedStar()]),
    );
    await tester.pumpWidget(_discoverApp(stars));
    await tester.pumpAndSettle();

    final banner = find.byKey(const ValueKey('discover-shooting-stars-banner'));
    expect(banner, findsOneWidget);
    expect(find.text('A shooting star is waiting for you'), findsOneWidget);

    await tester.tap(banner);
    await tester.pumpAndSettle();

    expect(find.byType(ShootingStarReviewScreen), findsOneWidget);
    expect(find.text('Sender One, 31'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('shooting-star-connect')));
    await tester.pumpAndSettle();

    expect(stars.responses, [('sender-1', true)]);
    expect(find.byType(ShootingStarReviewScreen), findsNothing);
    expect(find.text('You connected 🎉'), findsOneWidget);
    expect(banner, findsNothing);
  });

  testWidgets('Pass answers silently and asks nothing further', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final stars = _FakeShootingStarRepository(
      _inbox(received: [_receivedStar()]),
    );
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: ShootingStarReviewScreen(
          star: _receivedStar(),
          repository: stars,
          loadVisiblePhotos: (_) async => const [],
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('shooting-star-pass')));
    await tester.pumpAndSettle();

    expect(stars.responses, [('sender-1', false)]);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(ShootingStarReviewScreen), findsNothing);
  });

  testWidgets('the review screen safety menu blocks the sender and pops', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    String? blockedUid;
    final stars = _FakeShootingStarRepository(
      _inbox(received: [_receivedStar()]),
    );
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: ShootingStarReviewScreen(
          star: _receivedStar(),
          repository: stars,
          loadVisiblePhotos: (_) async => const [],
          blockAction: (uid) async => blockedUid = uid,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('shooting-star-safety-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Block'));
    await tester.pumpAndSettle();
    expect(find.text('Block this person?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Block'));
    await tester.pumpAndSettle();

    expect(blockedUid, 'sender-1');
    expect(find.byType(ShootingStarReviewScreen), findsNothing);
  });

  testWidgets('the review screen safety menu reports the sender profile', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Map<String, Object?>? report;
    final stars = _FakeShootingStarRepository(
      _inbox(received: [_receivedStar()]),
    );
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: ShootingStarReviewScreen(
          star: _receivedStar(),
          repository: stars,
          loadVisiblePhotos: (_) async => const [],
          reportAction:
              ({
                required reportedUid,
                required reason,
                required details,
                required contentType,
                contentId,
              }) async {
                report = {
                  'reportedUid': reportedUid,
                  'reason': reason,
                  'contentType': contentType,
                  'contentId': contentId,
                };
              },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('shooting-star-safety-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Report'));
    await tester.pumpAndSettle();
    expect(find.text('Report profile'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Submit report'));
    await tester.pumpAndSettle();

    expect(report, {
      'reportedUid': 'sender-1',
      'reason': 'harassment',
      'contentType': 'profile',
      'contentId': 'sender-1',
    });
  });

  testWidgets('reduced motion swaps the flight for a static star badge', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: const Scaffold(body: ShootingStarFlight()),
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey('shooting-star-static-badge')),
      findsOneWidget,
    );
  });

  testWidgets('with motion allowed the star actually flies', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: ShootingStarFlight())),
    );
    await tester.pump();

    expect(find.byType(ShootingStarFlight), findsOneWidget);
    expect(
      find.byKey(const ValueKey('shooting-star-static-badge')),
      findsNothing,
    );

    // The regression this guards: the flight controller must START on
    // first mount — the painter's progress has to leave zero.
    final painterFinder = find.byWidgetPredicate(
      (widget) =>
          widget is CustomPaint &&
          widget.painter != null &&
          widget.painter.runtimeType.toString() == '_ShootingStarPainter',
    );
    expect(painterFinder, findsOneWidget);
    double progressOf() {
      final painter =
          tester.widget<CustomPaint>(painterFinder).painter as dynamic;
      return painter.progress as double;
    }

    expect(progressOf(), 0);
    await tester.pump(const Duration(milliseconds: 500));
    expect(progressOf(), greaterThan(0));
    // Let the one-shot flight finish so no timer is left pending.
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('profile screen offers the star and sends it', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final sentTo = <String>[];
    final send = Completer<ShootingStarSendOutcome>();
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileDetailScreen.test(
          profile: const {'uid': 'target-1', 'displayName': 'Alex'},
          showConnectAction: true,
          reportUser: ({
            required String reportedUid,
            required String reason,
            required String details,
            required String contentType,
            String? contentId,
            String? conversationId,
          }) async {},
          loadCircle: (_) async => const [],
          loadVisiblePhotos: (_) async => const [],
          loadShootingStarAvailability: (_) async =>
              const ShootingStarAvailability(
                state: ShootingStarButtonState.available,
                nextFreeStarAtMs: null,
              ),
          sendShootingStar: (uid) async {
            sentTo.add(uid);
            return send.future;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('profile-shoot-star'));
    await tester.scrollUntilVisible(button, 200);
    await tester.pumpAndSettle();
    expect(find.text('Send a Shooting Star'), findsOneWidget);

    await tester.tap(button);
    await tester.pump();
    expect(find.byKey(const ValueKey('shooting-star-departure')), findsNothing);
    send.complete(
      const ShootingStarSendOutcome(expiresAtMs: 999, nextFreeStarAtMs: null),
    );
    await tester.pump();
    await tester.pump();
    expect(
      find.byKey(const ValueKey('shooting-star-departure')),
      findsOneWidget,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('shooting-star-departure')), findsNothing);

    expect(sentTo, ['target-1']);
    expect(find.text('Shooting star sent.'), findsOneWidget);
    expect(find.text('Shooting star sent'), findsOneWidget);
  });

  testWidgets('profile screen shows the spent state with its return date', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const nextFree = 1797000000000;
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileDetailScreen.test(
          profile: const {'uid': 'target-1', 'displayName': 'Alex'},
          showConnectAction: true,
          reportUser: ({
            required String reportedUid,
            required String reason,
            required String details,
            required String contentType,
            String? contentId,
            String? conversationId,
          }) async {},
          loadCircle: (_) async => const [],
          loadVisiblePhotos: (_) async => const [],
          loadShootingStarAvailability: (_) async =>
              const ShootingStarAvailability(
                state: ShootingStarButtonState.spent,
                nextFreeStarAtMs: nextFree,
              ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('profile-shoot-star'));
    await tester.scrollUntilVisible(button, 200);
    await tester.pumpAndSettle();
    expect(
      find.text('Next free star ${shootingStarDateLabel(nextFree)}'),
      findsOneWidget,
    );
    expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
  });

  testWidgets('focus panel puts the Shooting Star first, above the '
      'profile world action', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final stars = _FakeShootingStarRepository(_inbox());
    await tester.pumpWidget(_discoverApp(stars));
    await tester.pumpAndSettle();

    // Pinning: with a successfully loaded inbox the focus panel DOES
    // render the send action, and it is the FIRST action — above
    // "Enter their profile world", where a scanning thumb finds it.
    final starAction = find.byKey(const ValueKey('discovery-shoot-star'));
    final worldAction = find.byKey(
      const ValueKey('discovery-enter-profile-world'),
    );
    expect(starAction, findsOneWidget);
    expect(worldAction, findsOneWidget);
    expect(find.text('Send a Shooting Star'), findsOneWidget);
    expect(
      tester.getTopLeft(starAction).dy,
      lessThan(tester.getTopLeft(worldAction).dy),
    );
  });

  testWidgets('a failed star inbox load shows a retry in the focus '
      'panel and the retry restores the send action', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final stars = _FlakyShootingStarRepository(_inbox());
    await tester.pumpWidget(_discoverApp(stars));
    await tester.pumpAndSettle();

    // The failure must not silently hide the feature: no send action,
    // but a calm retryable note in its place.
    expect(find.byKey(const ValueKey('discovery-shoot-star')), findsNothing);
    expect(find.text("Couldn't load star options"), findsOneWidget);
    final retry = find.byKey(const ValueKey('discovery-shoot-star-retry'));
    expect(retry, findsOneWidget);

    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();

    expect(stars.inboxLoads, 2);
    expect(find.text("Couldn't load star options"), findsNothing);
    expect(find.byKey(const ValueKey('discovery-shoot-star')), findsOneWidget);
    expect(find.text('Send a Shooting Star'), findsOneWidget);
  });

  testWidgets('profile screen shows a retry when the star load fails '
      'and the retry restores the button', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var attempts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileDetailScreen.test(
          profile: const {'uid': 'target-1', 'displayName': 'Alex'},
          showConnectAction: true,
          reportUser: ({
            required String reportedUid,
            required String reason,
            required String details,
            required String contentType,
            String? contentId,
            String? conversationId,
          }) async {},
          loadCircle: (_) async => const [],
          loadVisiblePhotos: (_) async => const [],
          loadShootingStarAvailability: (_) async {
            attempts++;
            if (attempts == 1) {
              throw StateError('Star options unavailable.');
            }
            return const ShootingStarAvailability(
              state: ShootingStarButtonState.available,
              nextFreeStarAtMs: null,
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('profile-shoot-star')), findsNothing);
    expect(find.text("Couldn't load star options"), findsOneWidget);
    final retry = find.byKey(const ValueKey('profile-shoot-star-retry'));
    await tester.scrollUntilVisible(retry, 200);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();

    expect(attempts, 2);
    expect(find.text("Couldn't load star options"), findsNothing);
    expect(find.byKey(const ValueKey('profile-shoot-star')), findsOneWidget);
    expect(find.text('Send a Shooting Star'), findsOneWidget);
  });

  testWidgets('a refused send whose refresh fails swaps the stale send '
      'action for a retry, and the retry restores the verified '
      'spent state', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final stars = _RefusedThenFlakyShootingStarRepository();
    await tester.pumpWidget(_discoverApp(stars));
    await tester.pumpAndSettle();

    // Load #1 succeeded: the free star is offered.
    final button = find.byKey(const ValueKey('discovery-shoot-star'));
    expect(button, findsOneWidget);
    expect(find.text('Send a Shooting Star'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(button).onPressed, isNotNull);
    expect(stars.inboxLoads, 1);

    // The send is refused — the star was already spent — and the
    // refresh that refusal triggers (load #2) fails.
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('shooting-star-departure')), findsNothing);
    expect(stars.sendAttempts, ['profile-0']);
    expect(stars.inboxLoads, 2);

    // The stale inbox must not keep promising the star: the send
    // action is gone and the retryable failure note takes its place
    // until a successful load re-verifies the quota state.
    expect(button, findsNothing);
    expect(find.text('Send a Shooting Star'), findsNothing);
    expect(
      find.byKey(const ValueKey('discovery-shoot-star-load-error')),
      findsOneWidget,
    );
    expect(find.text("Couldn't load star options"), findsOneWidget);
    final retry = find.byKey(const ValueKey('discovery-shoot-star-retry'));
    expect(retry, findsOneWidget);

    // Let the refusal snackbar clear before tapping Retry.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    // Retry: load #3 succeeds with the spent quota the server holds,
    // so the action returns disabled — it never offers the star again.
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();

    expect(stars.inboxLoads, 3);
    expect(
      find.byKey(const ValueKey('discovery-shoot-star-load-error')),
      findsNothing,
    );
    expect(button, findsOneWidget);
    expect(
      find.text(
        'Next free star ${shootingStarDateLabel(_RefusedThenFlakyShootingStarRepository.nextFreeStarAtMs)}',
      ),
      findsOneWidget,
    );
    expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
    // No second send was ever attempted.
    expect(stars.sendAttempts, ['profile-0']);
  });

  // ── The founder mix (2026-12-09): the feature wears the
  // Starlight Glint on every everyday surface, never the stock
  // Material star glyph ──

  testWidgets('the send action wears the Glint when available', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final stars = _FakeShootingStarRepository(_inbox());
    await tester.pumpWidget(_discoverApp(stars));
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('discovery-shoot-star'));
    expect(
      find.descendant(of: button, matching: find.byType(ShootingStarGlint)),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.star_rounded), findsNothing);
    expect(find.byIcon(Icons.star_outline_rounded), findsNothing);
  });

  testWidgets('the send action wears the Glint when pending', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final stars = _FakeShootingStarRepository(
      _inbox(
        sent: const [
          ShootingStarSent(
            toUid: 'profile-0',
            displayName: 'Profile 0',
            state: ShootingStarSentState.pending,
            createdAtMs: 1000,
            expiresAtMs: 2000,
          ),
        ],
        sentInWindow: 1,
        nextFreeStarAtMs: 1797000000000,
      ),
    );
    await tester.pumpWidget(_discoverApp(stars));
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('discovery-shoot-star'));
    expect(find.text('Shooting star sent'), findsOneWidget);
    expect(
      find.descendant(of: button, matching: find.byType(ShootingStarGlint)),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.star_rounded), findsNothing);
  });

  testWidgets('the send action wears the Glint when spent', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final stars = _FakeShootingStarRepository(
      _inbox(sentInWindow: 1, nextFreeStarAtMs: 1797000000000),
    );
    await tester.pumpWidget(_discoverApp(stars));
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('discovery-shoot-star'));
    expect(
      find.descendant(of: button, matching: find.byType(ShootingStarGlint)),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.star_rounded), findsNothing);
  });

  testWidgets('the received banner wears the Glint', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final stars = _FakeShootingStarRepository(
      _inbox(received: [_receivedStar()]),
    );
    await tester.pumpWidget(_discoverApp(stars));
    await tester.pumpAndSettle();

    final banner = find.byKey(const ValueKey('discover-shooting-stars-banner'));
    expect(banner, findsOneWidget);
    expect(
      find.descendant(of: banner, matching: find.byType(ShootingStarGlint)),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.star_rounded), findsNothing);
  });

  testWidgets('the review Connect action wears the Glint', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final stars = _FakeShootingStarRepository(
      _inbox(received: [_receivedStar()]),
    );
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: ShootingStarReviewScreen(
          star: _receivedStar(),
          repository: stars,
          loadVisiblePhotos: (_) async => const [],
        ),
      ),
    );
    await tester.pumpAndSettle();

    final connect = find.byKey(const ValueKey('shooting-star-connect'));
    expect(
      find.descendant(of: connect, matching: find.byType(ShootingStarGlint)),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.star_rounded), findsNothing);
  });

  testWidgets('the profile star button wears the Glint when available', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: ProfileDetailScreen.test(
          profile: const {'uid': 'target-1', 'displayName': 'Alex'},
          showConnectAction: true,
          reportUser: ({
            required String reportedUid,
            required String reason,
            required String details,
            required String contentType,
            String? contentId,
            String? conversationId,
          }) async {},
          loadCircle: (_) async => const [],
          loadVisiblePhotos: (_) async => const [],
          loadShootingStarAvailability: (_) async =>
              const ShootingStarAvailability(
                state: ShootingStarButtonState.available,
                nextFreeStarAtMs: null,
              ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('profile-shoot-star'));
    await tester.scrollUntilVisible(button, 200);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: button, matching: find.byType(ShootingStarGlint)),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.star_rounded), findsNothing);
  });

  testWidgets('the profile star button wears the Glint when spent', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: ProfileDetailScreen.test(
          profile: const {'uid': 'target-1', 'displayName': 'Alex'},
          showConnectAction: true,
          reportUser: ({
            required String reportedUid,
            required String reason,
            required String details,
            required String contentType,
            String? contentId,
            String? conversationId,
          }) async {},
          loadCircle: (_) async => const [],
          loadVisiblePhotos: (_) async => const [],
          loadShootingStarAvailability: (_) async =>
              const ShootingStarAvailability(
                state: ShootingStarButtonState.spent,
                nextFreeStarAtMs: 1797000000000,
              ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('profile-shoot-star'));
    await tester.scrollUntilVisible(button, 200);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: button, matching: find.byType(ShootingStarGlint)),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.star_rounded), findsNothing);
  });

  testWidgets('both load-error stand-ins wear the muted Glint, not the '
      'outline glyph', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final stars = _FlakyShootingStarRepository(_inbox());
    await tester.pumpWidget(_discoverApp(stars));
    await tester.pumpAndSettle();

    final discoverError = find.byKey(
      const ValueKey('discovery-shoot-star-load-error'),
    );
    expect(discoverError, findsOneWidget);
    expect(
      find.descendant(
        of: discoverError,
        matching: find.byType(ShootingStarGlint),
      ),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.star_outline_rounded), findsNothing);

    await tester.pumpWidget(
      MaterialApp(
        home: ProfileDetailScreen.test(
          profile: const {'uid': 'target-1', 'displayName': 'Alex'},
          showConnectAction: true,
          reportUser: ({
            required String reportedUid,
            required String reason,
            required String details,
            required String contentType,
            String? contentId,
            String? conversationId,
          }) async {},
          loadCircle: (_) async => const [],
          loadVisiblePhotos: (_) async => const [],
          loadShootingStarAvailability: (_) async =>
              throw StateError('Star options unavailable.'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final profileError = find.byKey(
      const ValueKey('profile-shoot-star-load-error'),
    );
    expect(profileError, findsOneWidget);
    expect(
      find.descendant(
        of: profileError,
        matching: find.byType(ShootingStarGlint),
      ),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.star_outline_rounded), findsNothing);
  });

  testWidgets('the arrival runs approach, bloom, then settles on the Glint', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: ShootingStarFlight())),
    );
    await tester.pump();

    final painterFinder = find.byWidgetPredicate(
      (widget) =>
          widget is CustomPaint &&
          widget.painter != null &&
          widget.painter.runtimeType.toString() == '_ShootingStarPainter',
    );
    expect(painterFinder, findsOneWidget);
    dynamic painter() =>
        tester.widget<CustomPaint>(painterFinder).painter as dynamic;

    // Approach: the comet is diving; no bloom, no glint yet.
    expect(painter().phase.toString(), 'ShootingStarFlightPhase.approach');
    expect(painter().bloomEnvelope as double, 0);
    expect(painter().settleGlintOpacity as double, 0);

    // 900 ms in: the comet has landed and the supernova is blooming.
    await tester.pump(const Duration(milliseconds: 900));
    expect(painter().phase.toString(), 'ShootingStarFlightPhase.bloom');
    expect(painter().bloomEnvelope as double, greaterThan(0.5));
    expect(painter().settleGlintOpacity as double, 0);

    // 1600 ms in: the bloom is decaying and the Glint has arrived.
    await tester.pump(const Duration(milliseconds: 700));
    expect(painter().phase.toString(), 'ShootingStarFlightPhase.settle');
    expect(painter().settleGlintOpacity as double, 1);

    // The end state persists: the settled Glint stays in the sky.
    await tester.pump(const Duration(milliseconds: 400));
    expect(painter().progress as double, 1);
    expect(painter().phase.toString(), 'ShootingStarFlightPhase.settle');
    expect(painter().settleGlintOpacity as double, 1);
  });

  // The arrival is a one-shot moment. However it is interrupted —
  // Reduce Motion switching on, or the app leaving the foreground —
  // it finishes exactly once: the static mark while Reduce Motion is
  // active, and the settled mark afterwards. Never a frozen
  // mid-bloom frame, never a replayed burst.
  group('interrupted arrivals settle exactly once', () {
    Widget flightApp({required bool reduceMotion}) {
      return MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(disableAnimations: reduceMotion),
          child: child!,
        ),
        home: const Scaffold(body: ShootingStarFlight()),
      );
    }

    final painterFinder = find.byWidgetPredicate(
      (widget) =>
          widget is CustomPaint &&
          widget.painter != null &&
          widget.painter.runtimeType.toString() == '_ShootingStarPainter',
    );

    testWidgets('reduce motion on mid-bloom, then off: settled, never frozen', (
      tester,
    ) async {
      await tester.pumpWidget(flightApp(reduceMotion: false));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 820));
      dynamic painter() =>
          tester.widget<CustomPaint>(painterFinder).painter as dynamic;
      // Mid-bloom when the interruption lands (820 / 1900 = 43.16%).
      expect(painter().progress as double, closeTo(0.4316, 0.01));
      expect(painter().phase.toString(), 'ShootingStarFlightPhase.bloom');

      // Reduce Motion on: the static Glint badge replaces the flight.
      await tester.pumpWidget(flightApp(reduceMotion: true));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('shooting-star-static-badge')),
        findsOneWidget,
      );
      expect(painterFinder, findsNothing);

      // Reduce Motion off again: the SETTLED mark — not the frozen
      // 43.16% bloom frame, and not a restarted flight.
      await tester.pumpWidget(flightApp(reduceMotion: false));
      await tester.pump();
      expect(painter().progress as double, 1);
      expect(painter().phase.toString(), 'ShootingStarFlightPhase.settle');
      expect(painter().settleGlintOpacity as double, 1);
      await tester.pump(const Duration(milliseconds: 600));
      expect(painter().progress as double, 1);
    });

    testWidgets('opened under reduce motion, motion enabled later: '
        'settled at once, no delayed flight', (tester) async {
      await tester.pumpWidget(flightApp(reduceMotion: true));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('shooting-star-static-badge')),
        findsOneWidget,
      );

      await tester.pumpWidget(flightApp(reduceMotion: false));
      await tester.pump();
      dynamic painter() =>
          tester.widget<CustomPaint>(painterFinder).painter as dynamic;
      expect(painter().progress as double, 1);
      expect(painter().phase.toString(), 'ShootingStarFlightPhase.settle');
      // A delayed flight would be mid-approach by now.
      await tester.pump(const Duration(milliseconds: 400));
      expect(painter().progress as double, 1);
    });

    testWidgets('backgrounded mid-flight: settled on return, no replay', (
      tester,
    ) async {
      await tester.pumpWidget(flightApp(reduceMotion: false));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      dynamic painter() =>
          tester.widget<CustomPaint>(painterFinder).painter as dynamic;
      // Mid-approach when the app leaves (500 / 1900 = 26.32%).
      expect(painter().progress as double, closeTo(0.2632, 0.01));

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(painter().progress as double, 1);
      expect(painter().phase.toString(), 'ShootingStarFlightPhase.settle');
      expect(painter().settleGlintOpacity as double, 1);
      await tester.pump(const Duration(milliseconds: 600));
      expect(painter().progress as double, 1);
    });
  });

  testWidgets('reduced motion badge holds the Glint, not the stock glyph', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: const Scaffold(body: ShootingStarFlight()),
      ),
    );
    await tester.pump();

    final badge = find.byKey(const ValueKey('shooting-star-static-badge'));
    expect(badge, findsOneWidget);
    expect(
      find.descendant(of: badge, matching: find.byType(ShootingStarGlint)),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.star_rounded), findsNothing);
  });
}
