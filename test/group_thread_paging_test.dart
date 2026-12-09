import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/messages/circle_conversation_screen.dart';
import 'package:polycircle/screens/messages/group_chat_screen.dart';
import 'package:polycircle/services/group_messaging_service.dart';

// Paging coverage for the group/Circle thread screens, from the
// 2026-12-08 independent observer audit (P2): the backend bounded
// its pages and reported hasMore, but no screen ever asked for an
// earlier page, so older in-scope messages were unreachable. These
// tests drive the client against fake loaders that honor the
// server contract — a page is the newest-first slice, the cursor
// (nextBeforeMs/nextBeforeId) names the last RAW message of the
// page (v2: seconds + nanoseconds + id), and hasMore reports
// whether raw history remains.

const _members = [
  GroupMember(uid: 'alice', displayName: 'Alice', role: 'owner'),
  GroupMember(uid: 'bailey', displayName: 'Bailey', role: 'member'),
];

GroupMessage _msg(String id, String sender, String text, int at) =>
    GroupMessage(messageId: id, senderUid: sender, text: text, createdAtMs: at);

GroupChatThread _groupThread(
  List<GroupMessage> messages, {
  bool hasMore = false,
  int? nextBeforeMs,
  String? nextBeforeId,
  List<String>? visibleSenderUids,
}) =>
    GroupChatThread(
      groupId: 'group-1',
      groupName: 'Weekend Crew',
      memberCount: _members.length,
      messages: messages,
      members: _members,
      hasMore: hasMore,
      nextBeforeMs: nextBeforeMs,
      nextBeforeId: nextBeforeId,
      visibleSenderUids: visibleSenderUids,
    );

CircleConversationThread _circleThread(
  List<GroupMessage> messages, {
  bool hasMore = false,
  int? nextBeforeMs,
  String? nextBeforeId,
  List<String>? visibleSenderUids,
}) =>
    CircleConversationThread(
      circleId: 'circle-1',
      circleName: 'Weekend House',
      messages: messages,
      members: _members,
      hasMore: hasMore,
      nextBeforeMs: nextBeforeMs,
      nextBeforeId: nextBeforeId,
      visibleSenderUids: visibleSenderUids,
    );

void _bigView(WidgetTester tester) {
  tester.view.physicalSize = const Size(1000, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpGroup(
  WidgetTester tester, {
  required GroupChatLoader loader,
  GroupChatPageLoader? pageLoader,
}) async {
  _bigView(tester);
  await tester.pumpWidget(
    MaterialApp(
      home: GroupChatScreen(
        groupId: 'group-1',
        groupName: 'Weekend Crew',
        currentUid: 'alice',
        loader: loader,
        pageLoader: pageLoader,
        sender: ({required String groupId, required String text}) async {},
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pumpCircle(
  WidgetTester tester, {
  required CircleConversationLoader loader,
  CircleConversationPageLoader? pageLoader,
}) async {
  _bigView(tester);
  await tester.pumpWidget(
    MaterialApp(
      home: CircleConversationScreen(
        circleId: 'circle-1',
        circleName: 'Weekend House',
        currentUid: 'alice',
        loader: loader,
        pageLoader: pageLoader,
        sender: ({required String circleId, required String text}) async {},
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'group: paging merges by id, dedupes the overlap, keeps '
    'same-timestamp order, and retires the control at the end',
    (tester) async {
      final cursors = <String>[];
      await _pumpGroup(
        tester,
        loader: (_) async => _groupThread(
          [
            _msg('m5a', 'bailey', 'five a', 5000),
            _msg('m5b', 'bailey', 'five b', 5000),
            _msg('m6', 'alice', 'six', 6000),
          ],
          hasMore: true,
          nextBeforeMs: 5000,
          nextBeforeId: 'm5a',
        ),
        pageLoader: (
          _, {
          int? beforeMs,
          int? beforeSec,
          int? beforeNanos,
          String? beforeId,
        }) async {
          cursors.add('$beforeMs/$beforeId');
          if (beforeId == 'm5a') {
            return _groupThread(
              [
                // Same timestamp as the cursor, id below it: the
                // tie-break continuation. Plus a duplicate of a
                // head message, which must merge to one copy.
                _msg('m50', 'bailey', 'five oh', 5000),
                _msg('m5b', 'bailey', 'five b', 5000),
                _msg('m4', 'alice', 'four', 4000),
                _msg('m3', 'bailey', 'three', 3000),
              ],
              hasMore: true,
              nextBeforeMs: 3000,
              nextBeforeId: 'm3',
            );
          }
          return _groupThread(
            [
              _msg('m2', 'bailey', 'two', 2000),
              _msg('m1', 'alice', 'one', 1000),
            ],
            hasMore: false,
          );
        },
      );

      expect(find.text('Load earlier messages'), findsOneWidget);

      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();

      expect(cursors, ['5000/m5a']);
      expect(find.text('five oh'), findsOneWidget);
      expect(find.text('five b'), findsOneWidget);
      expect(find.text('three'), findsOneWidget);
      // Oldest at the visual top, newest at the bottom; the three
      // same-timestamp messages order by id between them.
      double dy(String text) => tester.getTopLeft(find.text(text)).dy;
      expect(dy('three') < dy('five oh'), isTrue);
      expect(dy('five oh') < dy('five a'), isTrue);
      expect(dy('five a') < dy('five b'), isTrue);
      expect(dy('five b') < dy('six'), isTrue);
      expect(find.text('Load earlier messages'), findsOneWidget);

      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();

      expect(cursors, ['5000/m5a', '3000/m3']);
      expect(find.text('one'), findsOneWidget);
      expect(find.text('Load earlier messages'), findsNothing);
    },
  );

  testWidgets(
    'group: a fully filtered page auto-advances to visible history',
    (tester) async {
      var pageCalls = 0;
      await _pumpGroup(
        tester,
        loader: (_) async => _groupThread(
          [_msg('m9', 'bailey', 'nine', 9000)],
          hasMore: true,
          nextBeforeMs: 9000,
          nextBeforeId: 'm9',
        ),
        pageLoader: (
          _, {
          int? beforeMs,
          int? beforeSec,
          int? beforeNanos,
          String? beforeId,
        }) async {
          pageCalls++;
          if (pageCalls == 1) {
            // Everything on this page filtered out server-side
            // (blocked sender / pre-join): empty, but the raw
            // cursor advanced and history remains.
            return _groupThread(
              const [],
              hasMore: true,
              nextBeforeMs: 5000,
              nextBeforeId: 'm5',
            );
          }
          return _groupThread(
            [_msg('m2', 'bailey', 'two', 2000)],
            hasMore: false,
          );
        },
      );

      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();

      expect(pageCalls, 2);
      expect(find.text('two'), findsOneWidget);
      expect(find.text('Load earlier messages'), findsNothing);
    },
  );

  testWidgets(
    'group: a failed page load is an inline retry, never a thread error',
    (tester) async {
      var failPage = true;
      await _pumpGroup(
        tester,
        loader: (_) async => _groupThread(
          [_msg('m9', 'bailey', 'nine', 9000)],
          hasMore: true,
          nextBeforeMs: 9000,
          nextBeforeId: 'm9',
        ),
        pageLoader: (
          _, {
          int? beforeMs,
          int? beforeSec,
          int? beforeNanos,
          String? beforeId,
        }) async {
          if (failPage) throw Exception('page unavailable');
          return _groupThread(
            [_msg('m1', 'bailey', 'one', 1000)],
            hasMore: false,
          );
        },
      );

      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();

      expect(find.text('Could not load earlier messages'), findsOneWidget);
      expect(find.text('nine'), findsOneWidget);

      failPage = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(find.text('one'), findsOneWidget);
      expect(find.text('Could not load earlier messages'), findsNothing);
      expect(find.text('Load earlier messages'), findsNothing);
    },
  );

  testWidgets(
    'group: a head refresh keeps paged history and the paging cursor',
    (tester) async {
      var head = _groupThread(
        [_msg('m9', 'bailey', 'nine', 9000)],
        hasMore: true,
        nextBeforeMs: 9000,
        nextBeforeId: 'm9',
      );
      final cursors = <String>[];
      await _pumpGroup(
        tester,
        loader: (_) async => head,
        pageLoader: (
          _, {
          int? beforeMs,
          int? beforeSec,
          int? beforeNanos,
          String? beforeId,
        }) async {
          cursors.add('$beforeMs/$beforeId');
          if (beforeId == 'm5') {
            return _groupThread(const [], hasMore: false);
          }
          return _groupThread(
            [_msg('m5', 'bailey', 'five', 5000)],
            hasMore: true,
            nextBeforeMs: 5000,
            nextBeforeId: 'm5',
          );
        },
      );

      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();
      expect(find.text('five'), findsOneWidget);

      // A new message lands; the 20-second poll refreshes the head.
      head = _groupThread(
        [
          _msg('m9', 'bailey', 'nine', 9000),
          _msg('m10', 'alice', 'ten', 10000),
        ],
        hasMore: true,
        nextBeforeMs: 9000,
        nextBeforeId: 'm9',
      );
      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();

      expect(find.text('ten'), findsOneWidget);
      expect(find.text('five'), findsOneWidget);

      // The next page continues from the paged frontier (5000/m5),
      // not from the refreshed head's tail (9000/m9).
      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();
      expect(cursors, ['9000/m9', '5000/m5']);
    },
  );

  testWidgets(
    'group: a refresh that pushes the oldest head messages off the '
    'page retains them in the visible history',
    (tester) async {
      var loads = 0;
      await _pumpGroup(
        tester,
        loader: (_) async {
          loads++;
          if (loads == 1) {
            return _groupThread(
              [
                _msg('m3', 'bailey', 'three', 3000),
                _msg('m2', 'alice', 'two', 2000),
                _msg('m1', 'bailey', 'one', 1000),
              ],
              hasMore: true,
              nextBeforeMs: 1000,
              nextBeforeId: 'm1',
            );
          }
          // Two newer messages push m2 and m1 off the newest page.
          return _groupThread(
            [
              _msg('m5', 'alice', 'five', 5000),
              _msg('m4', 'bailey', 'four', 4000),
              _msg('m3', 'bailey', 'three', 3000),
            ],
            hasMore: true,
            nextBeforeMs: 3000,
            nextBeforeId: 'm3',
          );
        },
      );

      expect(find.text('one'), findsOneWidget);

      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();

      // m2 and m1 fell off the head page but stay visible: they
      // moved into paged history instead of dropping into the gap
      // between the refreshed head and the paging frontier.
      expect(find.text('five'), findsOneWidget);
      expect(find.text('two'), findsOneWidget);
      expect(find.text('one'), findsOneWidget);
    },
  );

  testWidgets(
    'group: a sender filtered out of a quiet refresh loses their '
    'paged-in messages too',
    (tester) async {
      var loads = 0;
      await _pumpGroup(
        tester,
        loader: (_) async {
          loads++;
          if (loads == 1) {
            return _groupThread(
              [
                _msg('m5', 'alice', 'five', 5000),
                _msg('m4', 'bailey', 'four', 4000),
              ],
              hasMore: true,
              nextBeforeMs: 4000,
              nextBeforeId: 'm4',
            );
          }
          // A block landed in either direction from another
          // session: the server now filters Bailey out, and nothing
          // newer arrived in the same interval.
          return _groupThread(
            [_msg('m5', 'alice', 'five', 5000)],
            hasMore: true,
            nextBeforeMs: 5000,
            nextBeforeId: 'm5',
          );
        },
        pageLoader: (
          _, {
          int? beforeMs,
          int? beforeSec,
          int? beforeNanos,
          String? beforeId,
        }) async {
          return _groupThread(
            [
              _msg('m3', 'bailey', 'three', 3000),
              _msg('m2', 'alice', 'two', 2000),
            ],
            hasMore: false,
          );
        },
      );

      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();
      expect(find.text('three'), findsOneWidget);

      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();

      // Bailey's messages are gone from the head AND from paged
      // history; Alice's paged message stays.
      expect(find.text('four'), findsNothing);
      expect(find.text('three'), findsNothing);
      expect(find.text('five'), findsOneWidget);
      expect(find.text('two'), findsOneWidget);
    },
  );

  testWidgets(
    'group: paging reaches the start of a 100+ message history',
    (tester) async {
      final headMessages = [
        for (var i = 100; i < 200; i++)
          _msg('m$i', 'bailey', 'head $i', i * 1000),
      ];
      await _pumpGroup(
        tester,
        loader: (_) async => _groupThread(
          headMessages,
          hasMore: true,
          nextBeforeMs: 100000,
          nextBeforeId: 'm100',
        ),
        pageLoader: (
          _, {
          int? beforeMs,
          int? beforeSec,
          int? beforeNanos,
          String? beforeId,
        }) async {
          expect(beforeMs, 100000);
          expect(beforeId, 'm100');
          return _groupThread(
            [
              for (var i = 0; i < 100; i++)
                _msg('h$i', 'alice', 'history $i', i * 1000),
            ],
            hasMore: false,
          );
        },
      );

      await tester.scrollUntilVisible(
        find.text('Load earlier messages'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();

      expect(find.text('Load earlier messages'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('history 0'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('history 0'), findsOneWidget);
    },
  );

  testWidgets(
    'circle: paging loads earlier history and retires the control',
    (tester) async {
      await _pumpCircle(
        tester,
        loader: (_) async => _circleThread(
          [_msg('m8', 'bailey', 'eight', 8000)],
          hasMore: true,
          nextBeforeMs: 8000,
          nextBeforeId: 'm8',
        ),
        pageLoader: (
          _, {
          int? beforeMs,
          int? beforeSec,
          int? beforeNanos,
          String? beforeId,
        }) async {
          expect(beforeMs, 8000);
          expect(beforeId, 'm8');
          return _circleThread(
            [
              _msg('m2', 'alice', 'two', 2000),
              _msg('m1', 'bailey', 'one', 1000),
            ],
            hasMore: false,
          );
        },
      );

      expect(find.text('Load earlier messages'), findsOneWidget);
      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();

      expect(find.text('one'), findsOneWidget);
      expect(find.text('two'), findsOneWidget);
      expect(find.text('eight'), findsOneWidget);
      expect(find.text('Load earlier messages'), findsNothing);
    },
  );

  testWidgets(
    'group: a block confirmed elsewhere purges an older-only sender '
    'from paged history on the next refresh',
    (tester) async {
      var loads = 0;
      await _pumpGroup(
        tester,
        loader: (_) async {
          loads++;
          if (loads == 1) {
            return _groupThread(
              [
                _msg('m5', 'alice', 'five', 5000),
                _msg('m4', 'alice', 'four', 4000),
              ],
              hasMore: true,
              nextBeforeMs: 4000,
              nextBeforeId: 'm4',
            );
          }
          // A block landed elsewhere (profile / other session /
          // the other party). Bailey never appears in the head at
          // all — only in paged history — and the server's
          // revalidation answer names only Alice as still visible.
          return _groupThread(
            [
              _msg('m5', 'alice', 'five', 5000),
              _msg('m4', 'alice', 'four', 4000),
            ],
            hasMore: true,
            nextBeforeMs: 4000,
            nextBeforeId: 'm4',
            visibleSenderUids: const ['alice'],
          );
        },
        pageLoader: (
          _, {
          int? beforeMs,
          int? beforeSec,
          int? beforeNanos,
          String? beforeId,
        }) async {
          return _groupThread(
            [
              _msg('m3', 'bailey', 'three', 3000),
              _msg('m2', 'bailey', 'two', 2000),
            ],
            hasMore: false,
          );
        },
      );

      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();
      expect(find.text('three'), findsOneWidget);
      expect(find.text('two'), findsOneWidget);

      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();

      expect(find.text('three'), findsNothing);
      expect(find.text('two'), findsNothing);
      expect(find.text('five'), findsOneWidget);
      expect(find.text('four'), findsOneWidget);
    },
  );

  testWidgets(
    'group: the same purge lands even when new messages arrive in '
    'the same interval',
    (tester) async {
      var loads = 0;
      await _pumpGroup(
        tester,
        loader: (_) async {
          loads++;
          if (loads == 1) {
            return _groupThread(
              [
                _msg('m5', 'alice', 'five', 5000),
                _msg('m4', 'alice', 'four', 4000),
              ],
              hasMore: true,
              nextBeforeMs: 4000,
              nextBeforeId: 'm4',
            );
          }
          return _groupThread(
            [
              _msg('m6', 'alice', 'six', 6000),
              _msg('m5', 'alice', 'five', 5000),
              _msg('m4', 'alice', 'four', 4000),
            ],
            hasMore: true,
            nextBeforeMs: 4000,
            nextBeforeId: 'm4',
            visibleSenderUids: const ['alice'],
          );
        },
        pageLoader: (
          _, {
          int? beforeMs,
          int? beforeSec,
          int? beforeNanos,
          String? beforeId,
        }) async {
          return _groupThread(
            [
              _msg('m3', 'bailey', 'three', 3000),
              _msg('m2', 'bailey', 'two', 2000),
            ],
            hasMore: false,
          );
        },
      );

      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();
      expect(find.text('three'), findsOneWidget);

      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();

      expect(find.text('six'), findsOneWidget);
      expect(find.text('three'), findsNothing);
      expect(find.text('two'), findsNothing);
    },
  );

  testWidgets(
    'circle: a block confirmed elsewhere purges an older-only '
    'sender from paged history on the next refresh',
    (tester) async {
      var loads = 0;
      await _pumpCircle(
        tester,
        loader: (_) async {
          loads++;
          if (loads == 1) {
            return _circleThread(
              [
                _msg('m5', 'alice', 'five', 5000),
                _msg('m4', 'alice', 'four', 4000),
              ],
              hasMore: true,
              nextBeforeMs: 4000,
              nextBeforeId: 'm4',
            );
          }
          return _circleThread(
            [
              _msg('m5', 'alice', 'five', 5000),
              _msg('m4', 'alice', 'four', 4000),
            ],
            hasMore: true,
            nextBeforeMs: 4000,
            nextBeforeId: 'm4',
            visibleSenderUids: const ['alice'],
          );
        },
        pageLoader: (
          _, {
          int? beforeMs,
          int? beforeSec,
          int? beforeNanos,
          String? beforeId,
        }) async {
          return _circleThread(
            [
              _msg('m3', 'bailey', 'three', 3000),
              _msg('m2', 'bailey', 'two', 2000),
            ],
            hasMore: false,
          );
        },
      );

      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();
      expect(find.text('three'), findsOneWidget);
      expect(find.text('two'), findsOneWidget);

      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();

      expect(find.text('three'), findsNothing);
      expect(find.text('two'), findsNothing);
      expect(find.text('five'), findsOneWidget);
      expect(find.text('four'), findsOneWidget);
    },
  );

  testWidgets(
    'circle: the same purge lands even when new messages arrive '
    'in the same interval',
    (tester) async {
      var loads = 0;
      await _pumpCircle(
        tester,
        loader: (_) async {
          loads++;
          if (loads == 1) {
            return _circleThread(
              [
                _msg('m5', 'alice', 'five', 5000),
                _msg('m4', 'alice', 'four', 4000),
              ],
              hasMore: true,
              nextBeforeMs: 4000,
              nextBeforeId: 'm4',
            );
          }
          return _circleThread(
            [
              _msg('m6', 'alice', 'six', 6000),
              _msg('m5', 'alice', 'five', 5000),
              _msg('m4', 'alice', 'four', 4000),
            ],
            hasMore: true,
            nextBeforeMs: 4000,
            nextBeforeId: 'm4',
            visibleSenderUids: const ['alice'],
          );
        },
        pageLoader: (
          _, {
          int? beforeMs,
          int? beforeSec,
          int? beforeNanos,
          String? beforeId,
        }) async {
          return _circleThread(
            [
              _msg('m3', 'bailey', 'three', 3000),
              _msg('m2', 'bailey', 'two', 2000),
            ],
            hasMore: false,
          );
        },
      );

      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();
      expect(find.text('three'), findsOneWidget);

      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();

      expect(find.text('six'), findsOneWidget);
      expect(find.text('three'), findsNothing);
      expect(find.text('two'), findsNothing);
    },
  );
  testWidgets(
    'group: one refresh renders a new sender\'s first message AND '
    'purges blocked older history in the same pass',
    (tester) async {
      var loads = 0;
      await _pumpGroup(
        tester,
        loader: (_) async {
          loads++;
          if (loads == 1) {
            return _groupThread(
              [
                _msg('m5', 'alice', 'five', 5000),
                _msg('m4', 'alice', 'four', 4000),
              ],
              hasMore: true,
              nextBeforeMs: 4000,
              nextBeforeId: 'm4',
            );
          }
          // Carol's first-ever message arrives in the same
          // interval as Bailey's block. The server returns Carol's
          // message as authorized; the revalidation answer covers
          // only the senders the client already knew (Alice and
          // Bailey) and now names only Alice.
          return _groupThread(
            [
              _msg('m7', 'carol', 'seven', 7000),
              _msg('m5', 'alice', 'five', 5000),
              _msg('m4', 'alice', 'four', 4000),
            ],
            hasMore: true,
            nextBeforeMs: 4000,
            nextBeforeId: 'm4',
            visibleSenderUids: const ['alice'],
          );
        },
        pageLoader: (
          _, {
          int? beforeMs,
          int? beforeSec,
          int? beforeNanos,
          String? beforeId,
        }) async {
          return _groupThread(
            [
              _msg('m3', 'bailey', 'three', 3000),
              _msg('m2', 'bailey', 'two', 2000),
            ],
            hasMore: false,
          );
        },
      );

      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();
      expect(find.text('three'), findsOneWidget);

      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();

      // The new sender's authorized message renders...
      expect(find.text('seven'), findsOneWidget);
      // ...and the blocked sender's older history is gone in the
      // same pass.
      expect(find.text('three'), findsNothing);
      expect(find.text('two'), findsNothing);
      expect(find.text('five'), findsOneWidget);
    },
  );

  testWidgets(
    'circle: one refresh renders a new sender\'s first message AND '
    'purges blocked older history in the same pass',
    (tester) async {
      var loads = 0;
      await _pumpCircle(
        tester,
        loader: (_) async {
          loads++;
          if (loads == 1) {
            return _circleThread(
              [
                _msg('m5', 'alice', 'five', 5000),
                _msg('m4', 'alice', 'four', 4000),
              ],
              hasMore: true,
              nextBeforeMs: 4000,
              nextBeforeId: 'm4',
            );
          }
          return _circleThread(
            [
              _msg('m7', 'carol', 'seven', 7000),
              _msg('m5', 'alice', 'five', 5000),
              _msg('m4', 'alice', 'four', 4000),
            ],
            hasMore: true,
            nextBeforeMs: 4000,
            nextBeforeId: 'm4',
            visibleSenderUids: const ['alice'],
          );
        },
        pageLoader: (
          _, {
          int? beforeMs,
          int? beforeSec,
          int? beforeNanos,
          String? beforeId,
        }) async {
          return _circleThread(
            [
              _msg('m3', 'bailey', 'three', 3000),
              _msg('m2', 'bailey', 'two', 2000),
            ],
            hasMore: false,
          );
        },
      );

      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();
      expect(find.text('three'), findsOneWidget);

      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();

      expect(find.text('seven'), findsOneWidget);
      expect(find.text('three'), findsNothing);
      expect(find.text('two'), findsNothing);
      expect(find.text('five'), findsOneWidget);
    },
  );

  testWidgets(
    'circle: a sender filtered out of a quiet refresh loses their '
    'paged-in messages too',
    (tester) async {
      var loads = 0;
      await _pumpCircle(
        tester,
        loader: (_) async {
          loads++;
          if (loads == 1) {
            return _circleThread(
              [
                _msg('m5', 'alice', 'five', 5000),
                _msg('m4', 'bailey', 'four', 4000),
              ],
              hasMore: true,
              nextBeforeMs: 4000,
              nextBeforeId: 'm4',
            );
          }
          // A block landed in either direction from another
          // session: the server now filters Bailey out, and nothing
          // newer arrived in the same interval.
          return _circleThread(
            [_msg('m5', 'alice', 'five', 5000)],
            hasMore: true,
            nextBeforeMs: 5000,
            nextBeforeId: 'm5',
          );
        },
        pageLoader: (
          _, {
          int? beforeMs,
          int? beforeSec,
          int? beforeNanos,
          String? beforeId,
        }) async {
          return _circleThread(
            [
              _msg('m3', 'bailey', 'three', 3000),
              _msg('m2', 'alice', 'two', 2000),
            ],
            hasMore: false,
          );
        },
      );

      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();
      expect(find.text('three'), findsOneWidget);

      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();

      // Bailey's messages are gone from the head AND from paged
      // history; Alice's paged message stays.
      expect(find.text('four'), findsNothing);
      expect(find.text('three'), findsNothing);
      expect(find.text('five'), findsOneWidget);
      expect(find.text('two'), findsOneWidget);
    },
  );

  testWidgets(
    'circle: a fully filtered page auto-advances to visible history',
    (tester) async {
      var pageCalls = 0;
      await _pumpCircle(
        tester,
        loader: (_) async => _circleThread(
          [_msg('m9', 'bailey', 'nine', 9000)],
          hasMore: true,
          nextBeforeMs: 9000,
          nextBeforeId: 'm9',
        ),
        pageLoader: (
          _, {
          int? beforeMs,
          int? beforeSec,
          int? beforeNanos,
          String? beforeId,
        }) async {
          pageCalls++;
          if (pageCalls == 1) {
            // Everything on this page filtered out server-side
            // (blocked sender / pre-join): empty, but the raw
            // cursor advanced and history remains.
            return _circleThread(
              const [],
              hasMore: true,
              nextBeforeMs: 5000,
              nextBeforeId: 'm5',
            );
          }
          return _circleThread(
            [_msg('m2', 'bailey', 'two', 2000)],
            hasMore: false,
          );
        },
      );

      await tester.tap(find.text('Load earlier messages'));
      await tester.pumpAndSettle();

      expect(pageCalls, 2);
      expect(find.text('two'), findsOneWidget);
      expect(find.text('Load earlier messages'), findsNothing);
    },
  );
}
