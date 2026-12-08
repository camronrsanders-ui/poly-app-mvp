import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/messages/chat_screen.dart';

class _Msg {
  _Msg(this.id, this.createdAt, [this.data = const {}]);

  final String id;
  final Timestamp? createdAt;
  final Map<String, dynamic> data;
}

void main() {
  group('chat session filter (spec §5b.5)', () {
    final sessionStart = Timestamp.fromDate(DateTime.utc(2026, 12, 1, 12));

    test('only the system line and new-session messages survive', () {
      final before = _Msg(
        'old-1',
        Timestamp.fromDate(DateTime.utc(2026, 11, 20)),
      );
      final system = _Msg(
        'sys-1',
        Timestamp.fromDate(DateTime.utc(2026, 12, 1, 12, 0, 1)),
        const {
          'senderUid': 'system',
          'messageType': 'system',
          'text': 'You reconnected.',
        },
      );
      final after = _Msg(
        'new-1',
        Timestamp.fromDate(DateTime.utc(2026, 12, 2)),
      );
      final exactlyAtStart = _Msg('edge-1', sessionStart);
      final pending = _Msg('pending-1', null);

      final visible = filterChatDocsToSession<_Msg>(
        docs: [before, system, after, exactlyAtStart, pending],
        sessionStartedAt: sessionStart,
        createdAtOf: (message) => message.createdAt,
      );

      expect(visible.map((message) => message.id).toList(), [
        'sys-1',
        'new-1',
        'edge-1',
        'pending-1',
      ]);
    });

    test('no session boundary keeps the whole history', () {
      final old = _Msg('old-1', Timestamp.fromDate(DateTime.utc(2020, 1)));
      final visible = filterChatDocsToSession<_Msg>(
        docs: [old],
        sessionStartedAt: null,
        createdAtOf: (message) => message.createdAt,
      );
      expect(visible, [old]);
    });

    test('system docs are recognised by either field alone', () {
      expect(isSystemMessageData(const {'senderUid': 'system'}), isTrue);
      expect(isSystemMessageData(const {'messageType': 'system'}), isTrue);
    });

    test('system docs are recognised by type or sender', () {
      expect(
        isSystemMessageData(const {
          'senderUid': 'system',
          'messageType': 'system',
          'text': 'You reconnected.',
        }),
        isTrue,
      );
      expect(
        isSystemMessageData(const {
          'senderUid': 'member-1',
          'messageType': 'text',
          'text': 'hello',
        }),
        isFalse,
      );
    });
  });

  group('text pagination cursor (Codex P1 on PR #117)', () {
    final sessionStart = Timestamp.fromDate(DateTime.utc(2026, 12, 1, 12));

    test(
        'cursor is the earliest text message, not the system line, when '
        'the current session holds more than 100 text messages', () {
      // The current session holds 150 text messages; the live text
      // window carries only the latest 100 (m51..m150). The
      // separately loaded reconnection line sits at the session
      // start, before the whole window. The pre-fix code paged from
      // _visibleDocs.first — the system line — which queries text
      // from before the reconnection and permanently skips m1..m50.
      final system = _Msg('sys-1', sessionStart, const {
        'senderUid': 'system',
        'messageType': 'system',
        'text': 'You reconnected.',
      });
      final window = List.generate(
        100,
        (index) => _Msg(
          'm${51 + index}',
          Timestamp.fromDate(
            sessionStart.toDate().add(Duration(minutes: index + 1)),
          ),
        ),
      );
      final merged = mergeChatDocs<_Msg>(
        retained: const [],
        live: [system, ...window],
        idOf: (message) => message.id,
        createdAtOf: (message) => message.createdAt,
      );
      final visible = visibleChatDocsForSession<_Msg>(
        docs: merged,
        boundaryRequired: true,
        state: ChatSessionBoundaryState.resolved,
        sessionStartedAt: sessionStart,
        createdAtOf: (message) => message.createdAt,
      );

      expect(visible, hasLength(101));
      expect(visible.first.id, 'sys-1');
      final cursor = chatTextPaginationCursor<_Msg>(
        docs: visible,
        isSystemOf: (message) => isSystemMessageData(message.data),
      );
      expect(cursor?.id, 'm51');
    });

    test('cursor is null when only the system line is visible', () {
      final system = _Msg('sys-1', sessionStart, const {
        'senderUid': 'system',
        'messageType': 'system',
        'text': 'You reconnected.',
      });
      expect(
        chatTextPaginationCursor<_Msg>(
          docs: [system],
          isSystemOf: (message) => isSystemMessageData(message.data),
        ),
        isNull,
      );
    });

    test('a history page crossing the session boundary ends pagination', () {
      final before = _Msg(
        'old-1',
        Timestamp.fromDate(DateTime.utc(2026, 11, 20)),
      );
      final atStart = _Msg('edge-1', sessionStart);
      final after = _Msg(
        'new-1',
        Timestamp.fromDate(DateTime.utc(2026, 12, 2)),
      );

      // A full page of pre-session messages must read as "boundary
      // reached", not as "keep paging": the pre-fix code retained the
      // page size, filtered everything out, and re-fetched the same
      // page on every scroll.
      expect(
        chatHistoryPageCrossesSessionBoundary<_Msg>(
          pageDocs: [before],
          sessionStartedAt: sessionStart,
          createdAtOf: (message) => message.createdAt,
        ),
        isTrue,
      );
      expect(
        chatHistoryPageCrossesSessionBoundary<_Msg>(
          pageDocs: [atStart, after],
          sessionStartedAt: sessionStart,
          createdAtOf: (message) => message.createdAt,
        ),
        isFalse,
      );
      expect(
        chatHistoryPageCrossesSessionBoundary<_Msg>(
          pageDocs: [before],
          sessionStartedAt: null,
          createdAtOf: (message) => message.createdAt,
        ),
        isFalse,
      );
    });
  });

  group('session boundary gate (Codex P2 on PR #117)', () {
    final sessionStart = Timestamp.fromDate(DateTime.utc(2026, 12, 1, 12));

    test('history is visible only after the boundary resolves', () {
      expect(
        chatSessionHistoryVisible(
          boundaryRequired: true,
          state: ChatSessionBoundaryState.unresolved,
        ),
        isFalse,
      );
      expect(
        chatSessionHistoryVisible(
          boundaryRequired: true,
          state: ChatSessionBoundaryState.failed,
        ),
        isFalse,
      );
      expect(
        chatSessionHistoryVisible(
          boundaryRequired: true,
          state: ChatSessionBoundaryState.resolved,
        ),
        isTrue,
      );
      // No boundary read required (test seam): always visible.
      for (final state in ChatSessionBoundaryState.values) {
        expect(
          chatSessionHistoryVisible(boundaryRequired: false, state: state),
          isTrue,
        );
      }
    });

    test(
        'a snapshot arriving before the boundary resolves renders nothing, '
        'and after it resolves only the current session renders', () {
      final before = _Msg(
        'old-1',
        Timestamp.fromDate(DateTime.utc(2026, 11, 20)),
      );
      final system = _Msg(
        'sys-1',
        Timestamp.fromDate(DateTime.utc(2026, 12, 1, 12, 0, 1)),
        const {
          'senderUid': 'system',
          'messageType': 'system',
          'text': 'You reconnected.',
        },
      );
      final after = _Msg(
        'new-1',
        Timestamp.fromDate(DateTime.utc(2026, 12, 2)),
      );
      final arrivedEarly = [before, system, after];

      // Snapshot first, boundary still unknown (_sessionStartedAt
      // null): the pre-fix filter kept EVERYTHING with a null
      // boundary, so the previous session rendered — and its
      // messages queued read receipts — until the read landed.
      expect(
        visibleChatDocsForSession<_Msg>(
          docs: arrivedEarly,
          boundaryRequired: true,
          state: ChatSessionBoundaryState.unresolved,
          sessionStartedAt: null,
          createdAtOf: (message) => message.createdAt,
        ),
        isEmpty,
      );
      // Boundary read failed: still nothing — fail closed, the old
      // history must not stay visible indefinitely.
      expect(
        visibleChatDocsForSession<_Msg>(
          docs: arrivedEarly,
          boundaryRequired: true,
          state: ChatSessionBoundaryState.failed,
          sessionStartedAt: null,
          createdAtOf: (message) => message.createdAt,
        ),
        isEmpty,
      );
      // Boundary resolved: only the current session renders.
      expect(
        visibleChatDocsForSession<_Msg>(
          docs: arrivedEarly,
          boundaryRequired: true,
          state: ChatSessionBoundaryState.resolved,
          sessionStartedAt: sessionStart,
          createdAtOf: (message) => message.createdAt,
        ).map((message) => message.id),
        ['sys-1', 'new-1'],
      );
    });
  });

  group('ChatScreen session boundary (Codex P2 on PR #117)', () {
    Future<void> pumpBoundaryChat(
      WidgetTester tester, {
      required Future<Timestamp?> Function(String) loader,
    }) {
      return tester.pumpWidget(
        MaterialApp(
          home: ChatScreen.test(
            conversationId: 'conversation-1',
            otherUid: 'member-2',
            otherDisplayName: 'Alex',
            currentUid: 'member-1',
            sendAction: ({required conversationId, required text}) async {},
            endConnectionAction: (otherUid) async {},
            blockAction: (otherUid) async {},
            reportAction: ({
              required reportedUid,
              required reason,
              required details,
              required contentType,
              contentId,
              conversationId,
            }) async {},
            sessionBoundaryLoader: loader,
          ),
        ),
      );
    }

    testWidgets('no history renders until the boundary resolves', (
      tester,
    ) async {
      final completer = Completer<Timestamp?>();
      await pumpBoundaryChat(tester, loader: (_) => completer.future);
      await tester.pump();

      // The boundary is still unresolved: the chat must sit in its
      // loading state instead of presenting history.
      expect(find.text('Start your conversation'), findsNothing);
      expect(find.text('Could not load messages'), findsNothing);

      completer.complete(Timestamp.fromDate(DateTime.utc(2026, 12, 1, 12)));
      await tester.pumpAndSettle();

      expect(find.text('Start your conversation'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a failed boundary read fails closed with a retry state', (
      tester,
    ) async {
      await pumpBoundaryChat(
        tester,
        loader: (_) async => throw StateError('boundary read failed'),
      );
      await tester.pumpAndSettle();

      // Fail closed: an error/retry state, never the history and
      // never the empty-conversation state.
      expect(find.text('Could not load messages'), findsOneWidget);
      expect(find.text('Start your conversation'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('ChatSystemLine renders a centered quiet line', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ChatSystemLine(text: 'You reconnected.')),
      ),
    );
    expect(find.text('You reconnected.'), findsOneWidget);
    final text = tester.widget<Text>(find.text('You reconnected.'));
    expect(text.textAlign, TextAlign.center);
    expect(
      find.ancestor(
        of: find.text('You reconnected.'),
        matching: find.byType(Center),
      ),
      findsOneWidget,
    );
  });
}
