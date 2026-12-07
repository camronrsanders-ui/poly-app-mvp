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

      expect(
        visible.map((message) => message.id).toList(),
        ['sys-1', 'new-1', 'edge-1', 'pending-1'],
      );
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
      expect(
        isSystemMessageData(const {'senderUid': 'system'}),
        isTrue,
      );
      expect(
        isSystemMessageData(const {'messageType': 'system'}),
        isTrue,
      );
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
