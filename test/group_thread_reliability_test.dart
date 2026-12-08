import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/messages/circle_conversation_screen.dart';
import 'package:polycircle/screens/messages/group_chat_screen.dart';
import 'package:polycircle/screens/messages/group_thread_widgets.dart';
import 'package:polycircle/services/group_messaging_service.dart';

// Reliability coverage for the group/Circle thread screens, from the
// 2026-12-08 independent observer audit: an accepted send followed
// by a failing reload used to escape as an unhandled exception and
// replace the composer with an error panel, inviting a duplicate
// retry of a message that had already sent. These tests pin the
// separated outcomes: the WRITE result decides the draft; a failed
// READ is an inline "Could not refresh" state with a retry.

const _members = [
  GroupMember(uid: 'alice', displayName: 'Alice', role: 'owner'),
  GroupMember(uid: 'bailey', displayName: 'Bailey', role: 'member'),
];

CircleConversationThread _circleThread(List<GroupMessage> messages) =>
    CircleConversationThread(
      circleId: 'circle-1',
      circleName: 'Weekend House',
      messages: messages,
      members: _members,
      hasMore: false,
    );

GroupChatThread _groupThread(List<GroupMessage> messages) => GroupChatThread(
      groupId: 'group-1',
      groupName: 'Weekend Crew',
      memberCount: _members.length,
      messages: messages,
      members: _members,
      hasMore: false,
    );

GroupMessage _msg(String id, String sender, String text, int at) =>
    GroupMessage(messageId: id, senderUid: sender, text: text, createdAtMs: at);

void _bigView(WidgetTester tester) {
  tester.view.physicalSize = const Size(1000, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpCircle(
  WidgetTester tester, {
  required CircleConversationLoader loader,
  CircleConversationSender? sender,
  CircleConversationBlockAction? blockAction,
}) async {
  _bigView(tester);
  await tester.pumpWidget(
    MaterialApp(
      home: CircleConversationScreen(
        circleId: 'circle-1',
        circleName: 'Weekend House',
        currentUid: 'alice',
        loader: loader,
        sender: sender ??
            ({required String circleId, required String text}) async {},
        blockAction: blockAction,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pumpGroup(
  WidgetTester tester, {
  required GroupChatLoader loader,
  GroupChatSender? sender,
  GroupChatInvitesLoader? invitesLoader,
  GroupChatBlockAction? blockAction,
}) async {
  _bigView(tester);
  await tester.pumpWidget(
    MaterialApp(
      home: GroupChatScreen(
        groupId: 'group-1',
        groupName: 'Weekend Crew',
        currentUid: 'alice',
        loader: loader,
        sender: sender ??
            ({required String groupId, required String text}) async {},
        invitesLoader: invitesLoader,
        blockAction: blockAction,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'circle: accepted send + failing reload keeps the thread, clears '
    'the draft once, and offers a refresh retry',
    (tester) async {
      var failReads = false;
      var sent = false;
      await _pumpCircle(
        tester,
        loader: (_) async {
          if (failReads) throw Exception('read unavailable');
          return _circleThread([
            _msg('m1', 'bailey', 'Welcome in!', 1000),
            if (sent) _msg('m2', 'alice', 'Sent anyway', 2000),
          ]);
        },
        sender: ({required String circleId, required String text}) async {
          sent = true;
          failReads = true;
        },
      );

      expect(find.text('Welcome in!'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Sent anyway');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();

      // No unhandled exception escaped the send path.
      expect(tester.takeException(), isNull);
      // The accepted write cleared the draft exactly once...
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, isEmpty);
      // ...the composer is still there (no error panel replaced it),
      // the last good thread is still readable, and the failed READ
      // is reported as a refresh problem with a retry.
      expect(find.text('Could not load this conversation'), findsNothing);
      expect(find.text('Welcome in!'), findsOneWidget);
      expect(find.text('Could not refresh'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      // Recovery: the retry reloads and the sent message shows once.
      failReads = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Could not refresh'), findsNothing);
      expect(find.text('Sent anyway'), findsOneWidget);
    },
  );

  testWidgets(
    'group: accepted send + failing reload keeps the thread, clears '
    'the draft once, and offers a refresh retry',
    (tester) async {
      var failReads = false;
      var sent = false;
      await _pumpGroup(
        tester,
        loader: (_) async {
          if (failReads) throw Exception('read unavailable');
          return _groupThread([
            _msg('m1', 'bailey', 'Welcome in!', 1000),
            if (sent) _msg('m2', 'alice', 'Sent anyway', 2000),
          ]);
        },
        sender: ({required String groupId, required String text}) async {
          sent = true;
          failReads = true;
        },
      );

      expect(find.text('Welcome in!'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Sent anyway');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, isEmpty);
      expect(find.text('Could not load this group chat'), findsNothing);
      expect(find.text('Welcome in!'), findsOneWidget);
      expect(find.text('Could not refresh'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      failReads = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Could not refresh'), findsNothing);
      expect(find.text('Sent anyway'), findsOneWidget);
    },
  );

  testWidgets(
    'circle: a stale in-flight poll cannot overwrite a newer refresh',
    (tester) async {
      final completers = <Completer<CircleConversationThread>>[];
      _bigView(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: CircleConversationScreen(
            circleId: 'circle-1',
            circleName: 'Weekend House',
            currentUid: 'alice',
            loader: (_) {
              final completer = Completer<CircleConversationThread>();
              completers.add(completer);
              return completer.future;
            },
            sender: ({required String circleId, required String text}) async {},
          ),
        ),
      );
      await tester.pump();
      // The initial load is still in flight (spinner). Complete it.
      completers[0].complete(_circleThread([
        _msg('m1', 'bailey', 'First version', 1000),
      ]));
      await tester.pumpAndSettle();
      expect(find.text('First version'), findsOneWidget);

      // Fire the 20s poll; its load stays in flight.
      await tester.pump(const Duration(seconds: 21));
      expect(completers.length, 2);

      // Send: the accepted write starts a NEWER load.
      await tester.enterText(find.byType(TextField), 'Fresh news');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pump();
      await tester.pump();
      expect(completers.length, 3);

      // The newer load lands first and applies.
      completers[2].complete(_circleThread([
        _msg('m1', 'bailey', 'First version', 1000),
        _msg('m2', 'alice', 'Fresh news', 2000),
      ]));
      await tester.pump();
      expect(find.text('Fresh news'), findsOneWidget);

      // The stale poll lands last with pre-send data: discarded.
      completers[1].complete(_circleThread([
        _msg('m1', 'bailey', 'First version', 1000),
      ]));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Fresh news'), findsOneWidget);
      expect(find.text('First version'), findsOneWidget);
    },
  );

  testWidgets(
    'circle: membership revoked mid-session clears the thread honestly',
    (tester) async {
      var revoked = false;
      await _pumpCircle(
        tester,
        loader: (_) async {
          if (revoked) {
            throw FirebaseFunctionsException(
              message: 'Only active Circle members can use this conversation.',
              code: 'permission-denied',
            );
          }
          return _circleThread([_msg('m1', 'bailey', 'Welcome in!', 1000)]);
        },
        sender: ({required String circleId, required String text}) async {
          revoked = true;
        },
      );

      expect(find.text('Welcome in!'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'One last word');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      // The stale thread is gone — not kept, not persisted — and the
      // honest no-access state replaces it, composer included.
      expect(find.text('Welcome in!'), findsNothing);
      expect(find.text('Could not load this conversation'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    },
  );

  testWidgets(
    'group: the thread renders without waiting for the invites load, '
    'and a failed invites load never breaks it',
    (tester) async {
      final invites = Completer<List<GroupChatInvite>>();
      await _pumpGroup(
        tester,
        loader: (_) async =>
            _groupThread([_msg('m1', 'bailey', 'Welcome in!', 1000)]),
        invitesLoader: (_) => invites.future,
      );

      // The invites request is still pending; the thread is usable.
      expect(tester.takeException(), isNull);
      expect(find.text('Welcome in!'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);

      invites.completeError(Exception('invites unavailable'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Welcome in!'), findsOneWidget);
    },
  );

  testWidgets(
    'circle: a successful block hides the member locally even when '
    'the follow-up refresh fails',
    (tester) async {
      var failReads = false;
      await _pumpCircle(
        tester,
        loader: (_) async {
          if (failReads) throw Exception('read unavailable');
          return _circleThread([
            _msg('m1', 'bailey', 'Welcome in!', 1000),
            _msg('m2', 'alice', 'Glad to be here', 2000),
          ]);
        },
        blockAction: (_) async {
          failReads = true;
        },
      );

      expect(find.text('Welcome in!'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.people_alt_rounded));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'Bailey'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Block'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Block'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      // The follow-up refresh failed, so the retention banner is
      // showing — but the blocked member's messages are already
      // gone: the block itself removed them locally, not the read.
      expect(find.text('Could not refresh'), findsOneWidget);
      expect(find.text('Welcome in!'), findsNothing);
      expect(find.text('Glad to be here'), findsOneWidget);

      // The roster no longer lists the blocked member either.
      await tester.tap(find.byIcon(Icons.people_alt_rounded));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'Bailey'), findsNothing);
      expect(find.widgetWithText(ListTile, 'Alice (you)'), findsOneWidget);
    },
  );

  testWidgets(
    'group: a successful block hides the member locally even when '
    'the follow-up refresh fails',
    (tester) async {
      var failReads = false;
      await _pumpGroup(
        tester,
        loader: (_) async {
          if (failReads) throw Exception('read unavailable');
          return _groupThread([
            _msg('m1', 'bailey', 'Welcome in!', 1000),
            _msg('m2', 'alice', 'Glad to be here', 2000),
          ]);
        },
        blockAction: (_) async {
          failReads = true;
        },
      );

      expect(find.text('Welcome in!'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.people_alt_rounded));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'Bailey'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Block'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Block'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Could not refresh'), findsOneWidget);
      expect(find.text('Welcome in!'), findsNothing);
      expect(find.text('Glad to be here'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.people_alt_rounded));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'Bailey'), findsNothing);
      expect(find.widgetWithText(ListTile, 'Alice (you)'), findsOneWidget);
    },
  );

  testWidgets(
    'composer keeps the draft and swallows nothing when onSend throws',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GroupMessageComposer(
              onSend: (_) async => throw Exception('boom'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'Keep me');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, 'Keep me');
    },
  );
}
