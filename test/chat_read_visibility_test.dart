import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/messages/chat_screen.dart';

// Read-truthfulness (observer audit P1, Dec 2026): a message row the
// list has merely BUILT — rows beyond the visible viewport are built
// into the cache extent — must never produce a read ack. Only a row
// that actually intersects the viewport on the foreground route may
// ack, and only once. These tests drive MessageReadVisibilityGate
// composed with ReadAckLedger exactly as ChatScreen wires them: the
// gate reports genuine visibility, the ledger claims each ack.

/// A list of fixed-height incoming-message rows behind the gate,
/// recording acks through a [ReadAckLedger] the way ChatScreen does.
class _GateHarness extends StatefulWidget {
  const _GateHarness({
    super.key,
    required this.initialIds,
    this.rowHeight,
    this.failFirstAttemptOf = const <String>{},
  });

  final List<String> initialIds;
  final double? rowHeight;

  /// Ids whose first ack attempt fails transiently (the attempt is
  /// recorded, the ack does not land), modeling a flaky callable.
  final Set<String> failFirstAttemptOf;

  @override
  State<_GateHarness> createState() => _GateHarnessState();
}

class _GateHarnessState extends State<_GateHarness> {
  final ReadAckLedger ledger = ReadAckLedger();
  final List<String> acked = <String>[];
  final List<String> attempts = <String>[];
  late final List<String> _ids = List<String>.of(widget.initialIds);

  void addMessage(String id) {
    setState(() => _ids.add(id));
  }

  // Mirrors ChatScreen._loadOlderHistory retaining an older page:
  // the retained messages land ahead of every loaded message, so
  // each loaded message's list index shifts.
  void prependMessages(List<String> ids) {
    setState(() => _ids.insertAll(0, ids));
  }

  // Mirrors ChatScreen._queueMarkRead: claim through the ledger,
  // settle with the attempt's outcome, report whether it landed.
  Future<bool> _onBecameVisible(String id) async {
    if (!ledger.tryClaim(id)) return ledger.isAcked(id);
    attempts.add(id);
    final fail = widget.failFirstAttemptOf.contains(id) &&
        attempts.where((a) => a == id).length == 1;
    ledger.settle(id, success: !fail);
    if (fail) return false;
    acked.add(id);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          TextButton(
            onPressed: () {
              showModalBottomSheet<void>(
                context: context,
                builder: (_) => const SizedBox(
                  height: 120,
                  child: Center(child: Text('Sheet body')),
                ),
              );
            },
            child: const Text('Open sheet'),
          ),
          Expanded(
            child: ListView.builder(
              // The replacement type (ScrollCacheExtent) does not
              // resolve under the project's pinned Flutter SDK —
              // the analyzer reports undefined_identifier at the use
              // site — so the harness keeps cacheExtent, with the
              // deprecation suppressed for this one test-only line.
              // ignore: deprecated_member_use
              cacheExtent: 250,
              itemCount: _ids.length,
              itemBuilder: (context, index) {
                final id = _ids[index];
                // Keyed by message id, exactly as ChatScreen keys
                // its gates: an unkeyed gate's state is matched by
                // position when older history shifts the indices,
                // and a state that already reported for one message
                // would swallow the replacement message's ack.
                return MessageReadVisibilityGate(
                  key: ValueKey(id),
                  onBecameVisible: () => _onBecameVisible(id),
                  child: SizedBox(
                    height: widget.rowHeight ?? 100,
                    child: Text(id),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> _pumpHarness(
  WidgetTester tester, {
  required GlobalKey<_GateHarnessState> key,
  required List<String> ids,
  double? rowHeight,
  Set<String> failFirstAttemptOf = const <String>{},
  Size surface = const Size(400, 300),
}) async {
  tester.view.physicalSize = surface;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: _GateHarness(
        key: key,
        initialIds: ids,
        rowHeight: rowHeight,
        failFirstAttemptOf: failFirstAttemptOf,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('read ack visibility gate (observer control shape)', () {
    testWidgets(
        'a built-but-offscreen row acks nothing; scrolled into view it '
        'acks exactly once', (tester) async {
      final key = GlobalKey<_GateHarnessState>();
      await _pumpHarness(
        tester,
        key: key,
        ids: [for (var i = 0; i < 10; i++) 'm$i'],
      );
      final state = key.currentState!;

      // The viewport is 300 tall under a header row, so the list
      // shows roughly the first two 100px rows. The cache extent
      // (250) builds several more rows below the fold — they exist
      // in the tree but have never been on screen.
      expect(find.text('m4', skipOffstage: false), findsOneWidget);
      expect(find.text('m9', skipOffstage: false), findsNothing);
      expect(state.acked, containsAll(<String>['m0', 'm1']));
      expect(state.acked, isNot(contains('m3')));
      expect(state.acked, isNot(contains('m4')));
      expect(state.acked, isNot(contains('m5')));
      // Nothing acked twice.
      expect(state.acked.length, state.acked.toSet().length);

      // Scroll down: rows that enter the viewport ack, once each.
      await tester.drag(find.byType(ListView), const Offset(0, -250));
      await tester.pumpAndSettle();
      expect(state.acked, containsAll(<String>['m3', 'm4']));
      expect(state.acked.length, state.acked.toSet().length);

      // Scroll to the very bottom and back to the top: rows are
      // recycled and their gates rebuilt, but the ledger still
      // admits no second ack for any message.
      await tester.drag(find.byType(ListView), const Offset(0, -2000));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, 2000));
      await tester.pumpAndSettle();
      expect(state.acked.length, state.acked.toSet().length);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a sheet covering the chat holds the ack until it lifts',
        (tester) async {
      final key = GlobalKey<_GateHarnessState>();
      await _pumpHarness(
        tester,
        key: key,
        ids: const ['m0', 'm1', 'm2'],
        rowHeight: 60,
        surface: const Size(400, 400),
      );
      final state = key.currentState!;
      expect(state.acked, containsAll(<String>['m0', 'm1', 'm2']));

      // Open a modal sheet over the list, then a new message lands
      // in the (geometrically visible) list underneath it.
      await tester.tap(find.text('Open sheet'));
      await tester.pumpAndSettle();
      expect(find.text('Sheet body'), findsOneWidget);
      state.addMessage('m3');
      await tester.pumpAndSettle();

      // The row is built and inside the list's viewport rect, but
      // the route is covered: no ack may fire.
      expect(find.text('m3'), findsOneWidget);
      expect(state.acked, isNot(contains('m3')));

      // Dismiss the sheet (tap the barrier beside the list, clear
      // of the header button and the sheet itself): the ack lands.
      await tester.tapAt(const Offset(20, 60));
      await tester.pumpAndSettle();
      expect(find.text('Sheet body'), findsNothing);
      expect(state.acked, contains('m3'));
      expect(
        state.acked.where((id) => id == 'm3').length,
        1,
        reason: 'the covered-then-revealed row acks exactly once',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'a failed ack retries exactly once when the still-mounted '
        'row leaves and re-enters the viewport', (tester) async {
      final key = GlobalKey<_GateHarnessState>();
      await _pumpHarness(
        tester,
        key: key,
        ids: [for (var i = 0; i < 10; i++) 'm$i'],
        failFirstAttemptOf: const {'m1'},
      );
      final state = key.currentState!;
      int attemptsOf(String id) => state.attempts.where((a) => a == id).length;

      // m1 is on screen from the start and its first ack attempt
      // fails transiently: the attempt happened, no ack landed, and
      // no retry fires while the row simply rests in the viewport.
      expect(attemptsOf('m1'), 1);
      expect(state.acked, isNot(contains('m1')));
      await tester.pumpAndSettle();
      expect(attemptsOf('m1'), 1);

      // Scroll m1 out of the viewport — it stays built inside the
      // cache extent, so the same mounted gate observes the exit and
      // re-arms — then back in: the next genuine entry retries,
      // exactly one more attempt, and it lands.
      await tester.drag(find.byType(ListView), const Offset(0, -250));
      await tester.pumpAndSettle();
      expect(state.acked, isNot(contains('m1')));
      await tester.drag(find.byType(ListView), const Offset(0, 250));
      await tester.pumpAndSettle();
      expect(attemptsOf('m1'), 2);
      expect(state.acked.where((id) => id == 'm1').length, 1);

      // The ack has landed: further exits and entries attempt
      // nothing more.
      await tester.drag(find.byType(ListView), const Offset(0, -250));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, 250));
      await tester.pumpAndSettle();
      expect(attemptsOf('m1'), 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'loading older history: a different message landing on an '
        'already-reported row position still acks exactly once',
        (tester) async {
      final key = GlobalKey<_GateHarnessState>();
      await _pumpHarness(
        tester,
        key: key,
        ids: [for (var i = 0; i < 10; i++) 'm$i'],
      );
      final state = key.currentState!;
      int attemptsOf(String id) => state.attempts.where((a) => a == id).length;

      // The first rows are genuinely seen and acked; the gates at
      // those positions have reported and latched.
      expect(state.acked, containsAll(<String>['m0', 'm1']));
      expect(attemptsOf('m0'), 1);
      expect(attemptsOf('m1'), 1);

      // Older history loads: the retained page lands ahead of every
      // loaded message, so the indices shift and different messages
      // now occupy the positions whose gates already reported. The
      // newly landed rows at the top are genuinely visible — the
      // route is current, the app is resumed, and they intersect
      // the viewport.
      state.prependMessages(const ['old-0', 'old-1', 'old-2']);
      await tester.pumpAndSettle();

      // The replacement messages ack, each exactly once: keyed by
      // message id, their gates are their own states, not the
      // latched states of the rows they replaced.
      expect(state.acked, containsAll(<String>['old-0', 'old-1']));
      expect(attemptsOf('old-0'), 1);
      expect(attemptsOf('old-1'), 1);
      // The shifted rows kept their own gates through the move:
      // m0 and m1 are not acked a second time, and nothing anywhere
      // acked twice.
      expect(attemptsOf('m0'), 1);
      expect(attemptsOf('m1'), 1);
      expect(state.acked.length, state.acked.toSet().length);
      expect(tester.takeException(), isNull);
    });
  });

  group('ChatScreen gate wiring (source pin)', () {
    // The widget tests above drive the gate through a harness that
    // mirrors ChatScreen's itemBuilder; this pin holds the mirror
    // honest: the production construction must carry the same key,
    // or the recycled-state defect returns in the real list while
    // the harness stays green.
    test('the message list keys each read gate by message id', () {
      final source =
          File('lib/screens/messages/chat_screen.dart').readAsStringSync();
      final construction =
          source.indexOf('return MessageReadVisibilityGate(');
      expect(
        construction,
        isNonNegative,
        reason: 'the incoming-row gate construction must exist',
      );
      final end = source.indexOf(');', construction);
      expect(
        source.substring(construction, end),
        contains('key: ValueKey(doc.id)'),
        reason:
            'an unkeyed gate lets a position-recycled gate state '
            'swallow the read ack of the message that replaces its '
            'row after older history loads; the gate must be keyed '
            'by message id',
      );
    });
  });

  group('ReadAckLedger', () {
    test('a successful ack is claimed once and never again', () {
      final ledger = ReadAckLedger();
      expect(ledger.tryClaim('m1'), isTrue);
      expect(ledger.tryClaim('m1'), isFalse); // already in flight
      ledger.settle('m1', success: true);
      expect(ledger.isAcked('m1'), isTrue);
      expect(ledger.tryClaim('m1'), isFalse); // already acked
    });

    test('a failed ack releases the claim for a later retry', () {
      final ledger = ReadAckLedger();
      expect(ledger.tryClaim('m1'), isTrue);
      ledger.settle('m1', success: false);
      expect(ledger.isAcked('m1'), isFalse);
      expect(ledger.isInFlight('m1'), isFalse);
      expect(ledger.tryClaim('m1'), isTrue);
      ledger.settle('m1', success: true);
      expect(ledger.isAcked('m1'), isTrue);
    });

    test('claims are independent per message', () {
      final ledger = ReadAckLedger();
      expect(ledger.tryClaim('m1'), isTrue);
      expect(ledger.tryClaim('m2'), isTrue);
      ledger.settle('m2', success: true);
      expect(ledger.isAcked('m1'), isFalse);
      expect(ledger.isAcked('m2'), isTrue);
    });
  });

  group('peerStateFailureClearsProjection', () {
    test('confirmed authorization failures clear the cache', () {
      expect(
        peerStateFailureClearsProjection(
          FirebaseFunctionsException(
            message: 'nope',
            code: 'permission-denied',
          ),
        ),
        isTrue,
      );
      expect(
        peerStateFailureClearsProjection(
          FirebaseFunctionsException(message: 'nope', code: 'unauthenticated'),
        ),
        isTrue,
      );
      // The §4.4 widget test's shape: a test double carrying the
      // code as its message classifies the same way.
      expect(
        peerStateFailureClearsProjection(StateError('permission-denied')),
        isTrue,
      );
    });

    test('transient failures keep the last good projection', () {
      expect(
        peerStateFailureClearsProjection(
          FirebaseFunctionsException(message: 'later', code: 'unavailable'),
        ),
        isFalse,
      );
      expect(
        peerStateFailureClearsProjection(
          FirebaseFunctionsException(
            message: 'slow down',
            code: 'resource-exhausted',
          ),
        ),
        isFalse,
      );
      expect(
        peerStateFailureClearsProjection(StateError('connection reset')),
        isFalse,
      );
      expect(
        peerStateFailureClearsProjection(Exception('socket closed')),
        isFalse,
      );
    });
  });
}
