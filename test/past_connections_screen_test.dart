import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/profile/past_connections_screen.dart';

Map<String, dynamic> _payload({
  List<Map<String, dynamic>> passed = const [],
  List<Map<String, dynamic>> ended = const [],
  int pendingIncomingCount = 0,
}) =>
    <String, dynamic>{
      'passed': passed,
      'ended': ended,
      'pendingIncomingCount': pendingIncomingCount,
    };

Map<String, dynamic> _endedRow(
  String uid,
  String name, {
  String requestState = 'none',
  bool canRequest = true,
  int? cooldownUntilMs,
  Map<String, dynamic>? note,
}) =>
    <String, dynamic>{
      'uid': uid,
      'displayName': name,
      'endedAtMs': DateTime.utc(2026, 10, 3, 12).millisecondsSinceEpoch,
      'endedByMe': true,
      'note': note,
      'requestState': requestState,
      'cooldownUntilMs': cooldownUntilMs,
      'canRequest': canRequest,
    };

Future<void> _pump(
  WidgetTester tester,
  Map<String, dynamic> payload, {
  PastConnectionsUidAction? returnPassedProfile,
  PastConnectionsUidAction? dismissPassedProfile,
  PastConnectionsUidAction? requestReconnect,
  PastConnectionsRespondAction? respondToReconnect,
  PastConnectionsUidAction? dismissEndedConnection,
}) async {
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: PastConnectionsScreen(
        loadPastConnections: () async => payload,
        returnPassedProfile: returnPassedProfile ?? (_) async {},
        dismissPassedProfile: dismissPassedProfile ?? (_) async {},
        requestReconnect: requestReconnect ?? (_) async {},
        respondToReconnect: respondToReconnect ?? (_, __) async {},
        dismissEndedConnection: dismissEndedConnection ?? (_) async {},
        loadPhotos: (_) async => const [],
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Passed rows show name, date, return action and honesty footer',
      (tester) async {
    final returned = <String>[];
    await _pump(
      tester,
      _payload(passed: [
        {
          'uid': 'passed-1',
          'displayName': 'Robin',
          'passedAtMs': DateTime.utc(2026, 11, 2, 12).millisecondsSinceEpoch,
        },
      ]),
      returnPassedProfile: (uid) async => returned.add(uid),
    );

    expect(find.text('Robin'), findsOneWidget);
    expect(find.text('Passed November 2, 2026'), findsOneWidget);
    expect(
      find.textContaining("Passes older than 12 months can't be brought back"),
      findsOneWidget,
    );

    await tester.tap(find.text('Return to my Discover'));
    await tester.pumpAndSettle();
    expect(returned, ['passed-1']);
  });

  testWidgets('Ended rows render the full request state matrix',
      (tester) async {
    await _pump(
      tester,
      _payload(ended: [
        _endedRow('e-none', 'Ana'),
        _endedRow('e-out', 'Ben', requestState: 'pending_outgoing'),
        _endedRow('e-in', 'Cleo', requestState: 'pending_incoming'),
        _endedRow(
          'e-cool',
          'Dev',
          requestState: 'declined_cooldown',
          canRequest: false,
          cooldownUntilMs: DateTime.utc(2027, 5, 4, 12).millisecondsSinceEpoch,
        ),
        _endedRow('e-closed', 'Eli',
            requestState: 'route_closed', canRequest: false),
      ]),
    );

    expect(find.text('Connected to you · ended October 2026'), findsWidgets);
    // none -> request action
    expect(find.text('Request to reconnect'), findsOneWidget);
    // pending_outgoing
    expect(
      find.text('Request sent — waiting for their answer.'),
      findsOneWidget,
    );
    // pending_incoming
    expect(find.text('Cleo wants to reconnect'), findsOneWidget);
    expect(find.text('Accept'), findsOneWidget);
    expect(find.text('Decline'), findsOneWidget);
    // declined_cooldown with the lift date
    expect(
      find.text('Declined · you can ask again after May 4, 2027'),
      findsOneWidget,
    );
    // route_closed -> quiet state, no action
    expect(
      find.text('Reconnection is closed for this connection.'),
      findsOneWidget,
    );
    expect(find.text('Forget'), findsNWidgets(5));
  });

  testWidgets('notes render in both directions', (tester) async {
    await _pump(
      tester,
      _payload(ended: [
        _endedRow('e-mine', 'Ana', note: {
          'text': 'Wishing you well.',
          'fromUid': 'me',
          'mine': true,
        }),
        _endedRow('e-theirs', 'Ben', note: {
          'text': 'Take care out there.',
          'fromUid': 'e-theirs',
          'mine': false,
        }),
      ]),
    );

    expect(find.text('You left a note: Wishing you well.'), findsOneWidget);
    expect(
      find.text('Ben left a note: Take care out there.'),
      findsOneWidget,
    );
  });

  testWidgets('Accept and Decline call respond with the right values',
      (tester) async {
    final responses = <(String, bool)>[];
    await _pump(
      tester,
      _payload(ended: [
        _endedRow('e-in', 'Cleo', requestState: 'pending_incoming'),
      ]),
      respondToReconnect: (uid, accept) async => responses.add((uid, accept)),
    );

    await tester.tap(find.text('Decline'));
    await tester.pumpAndSettle();
    expect(responses, [('e-in', false)]);

    await tester.tap(find.text('Accept'));
    await tester.pumpAndSettle();
    expect(responses, [('e-in', false), ('e-in', true)]);
  });

  testWidgets('Forget asks for confirmation before dismissing', (tester) async {
    final forgotten = <String>[];
    await _pump(
      tester,
      _payload(ended: [_endedRow('e-1', 'Ana')]),
      dismissEndedConnection: (uid) async => forgotten.add(uid),
    );

    await tester.tap(find.text('Forget'));
    await tester.pumpAndSettle();
    expect(find.text('Forget this connection?'), findsOneWidget);
    expect(forgotten, isEmpty);

    await tester.tap(find.text('Forget').last);
    await tester.pumpAndSettle();
    expect(forgotten, ['e-1']);
  });

  testWidgets('Request to reconnect tap calls requestReconnect',
      (tester) async {
    final requested = <String>[];
    await _pump(
      tester,
      _payload(ended: [_endedRow('e-1', 'Ana')]),
      requestReconnect: (uid) async => requested.add(uid),
    );

    await tester.tap(find.text('Request to reconnect'));
    await tester.pumpAndSettle();
    expect(requested, ['e-1']);
  });

  testWidgets('Passed dismiss asks for finality confirmation first',
      (tester) async {
    final dismissed = <String>[];
    await _pump(
      tester,
      _payload(passed: [
        {
          'uid': 'passed-1',
          'displayName': 'Robin',
          'passedAtMs': DateTime.utc(2026, 11, 2, 12).millisecondsSinceEpoch,
        },
      ]),
      dismissPassedProfile: (uid) async => dismissed.add(uid),
    );

    await tester.tap(find.byTooltip('Remove this pass for good'));
    await tester.pumpAndSettle();
    expect(find.text('Remove this pass?'), findsOneWidget);
    expect(dismissed, isEmpty);

    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(dismissed, ['passed-1']);
  });

  testWidgets('empty states render for both sections', (tester) async {
    await _pump(tester, _payload());
    expect(find.text('No passed profiles to show.'), findsOneWidget);
    expect(find.text('No ended connections to show.'), findsOneWidget);
  });

  testWidgets('load failure shows a retry that reloads', (tester) async {
    var loads = 0;
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: PastConnectionsScreen(
          loadPastConnections: () async {
            loads += 1;
            if (loads == 1) throw StateError('offline');
            return _payload();
          },
          loadPhotos: (_) async => const [],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Could not load your past connections.'), findsOneWidget);

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(loads, 2);
    expect(find.text('No passed profiles to show.'), findsOneWidget);
  });

  test('payload parsing counts pending incoming requests', () {
    final data = PastConnectionsData.fromCallable(_payload(
      pendingIncomingCount: 3,
      ended: [_endedRow('e-1', 'Ana', requestState: 'pending_incoming')],
    ));
    expect(data.pendingIncomingCount, 3);
    expect(data.ended.single.requestState, 'pending_incoming');
    expect(data.ended.single.canRequest, isTrue);
  });
}
