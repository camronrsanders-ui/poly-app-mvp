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
  const _GateHarness({super.key, required this.initialIds, this.rowHeight});

  final List<String> initialIds;
  final double? rowHeight;

  @override
  State<_GateHarness> createState() => _GateHarnessState();
}

class _GateHarnessState extends State<_GateHarness> {
  final ReadAckLedger ledger = ReadAckLedger();
  final List<String> acked = <String>[];
  late final List<String> _ids = List<String>.of(widget.initialIds);

  void addMessage(String id) {
    setState(() => _ids.add(id));
  }

  void _onBecameVisible(String id) {
    if (!ledger.tryClaim(id)) return;
    acked.add(id);
    ledger.settle(id, success: true);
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
              scrollCacheExtent: const ScrollCacheExtent.pixels(250),
              itemCount: _ids.length,
              itemBuilder: (context, index) {
                final id = _ids[index];
                return MessageReadVisibilityGate(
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
  Size surface = const Size(400, 300),
}) async {
  tester.view.physicalSize = surface;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: _GateHarness(key: key, initialIds: ids, rowHeight: rowHeight),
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
      expect(find.text('m4'), findsOneWidget); // built, below the fold
      expect(find.text('m9'), findsNothing); // not even built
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
