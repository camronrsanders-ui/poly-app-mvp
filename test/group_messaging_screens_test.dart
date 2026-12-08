import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/messages/circle_conversation_screen.dart';
import 'package:polycircle/screens/messages/messages_screen.dart';
import 'package:polycircle/services/group_messaging_service.dart';

GroupConversationSummary circleSummary({
  required String circleId,
  required String title,
  required int lastMessageAtMs,
  String preview = 'See you Saturday',
}) =>
    GroupConversationSummary(
      kind: 'circle',
      conversationId: circleId,
      circleId: circleId,
      title: title,
      memberCount: 3,
      lastMessageAtMs: lastMessageAtMs,
      lastMessagePreview: preview,
    );

CircleConversationThread thread({
  List<GroupMessage> messages = const [],
  List<GroupMember> members = const [],
}) =>
    CircleConversationThread(
      circleId: 'circle-1',
      circleName: 'Weekend House',
      messages: messages,
      members: members,
      hasMore: false,
    );

Future<void> pumpCircleScreen(
  WidgetTester tester, {
  required CircleConversationLoader loader,
  CircleConversationSender? sender,
}) async {
  tester.view.physicalSize = const Size(1000, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MaterialApp(
      home: CircleConversationScreen(
        circleId: 'circle-1',
        circleName: 'Weekend House',
        currentUid: 'alice',
        loader: loader,
        sender: sender ??
            ({required String circleId, required String text}) async {},
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'messages list renders a Circle row distinctly and opens it on tap',
    (tester) async {
      String? openedCircleId;
      String? openedCircleName;

      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MessagesScreen(
              loadConnections: () async => [
                <String, dynamic>{
                  'uid': 'bailey',
                  'displayName': 'Bailey',
                  'conversationId': 'chat-bailey',
                  'lastMessageAtMs': 100,
                  'lastMessagePreview': 'One to one',
                },
              ],
              loadBlockedUsers: () async => const [],
              loadGroupConversations: () async => [
                circleSummary(
                  circleId: 'circle-1',
                  title: 'Weekend House',
                  lastMessageAtMs: 900,
                ),
              ],
              openGroupConversation: ({
                required String circleId,
                required String circleName,
              }) async {
                openedCircleId = circleId;
                openedCircleName = circleName;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The Circle row is labeled in plain words and sorted together
      // with one-to-one rows by most recent activity.
      expect(find.text('Weekend House'), findsOneWidget);
      expect(find.text('Circle'), findsOneWidget);
      expect(find.text('See you Saturday'), findsOneWidget);
      expect(find.text('Bailey'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Weekend House')).dy,
        lessThan(tester.getTopLeft(find.text('Bailey')).dy),
      );

      await tester.tap(find.text('Weekend House'));
      await tester.pumpAndSettle();

      expect(openedCircleId, 'circle-1');
      expect(openedCircleName, 'Weekend House');
    },
  );

  testWidgets(
    'circle conversation renders messages with sender names and sends',
    (tester) async {
      final sent = <String>[];
      var loadCount = 0;

      await pumpCircleScreen(
        tester,
        loader: (_) async {
          loadCount++;
          return thread(
            messages: [
              const GroupMessage(
                messageId: 'm1',
                senderUid: 'bailey',
                text: 'Welcome in!',
                createdAtMs: 1000,
              ),
              if (loadCount > 1)
                const GroupMessage(
                  messageId: 'm2',
                  senderUid: 'alice',
                  text: 'Glad to be here',
                  createdAtMs: 2000,
                ),
            ],
            members: const [
              GroupMember(uid: 'alice', displayName: 'Alice', role: 'owner'),
              GroupMember(uid: 'bailey', displayName: 'Bailey', role: 'member'),
            ],
          );
        },
        sender: ({required String circleId, required String text}) async {
          sent.add(text);
        },
      );

      expect(find.text('Welcome in!'), findsOneWidget);
      expect(find.text('Bailey'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Glad to be here');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();

      expect(sent, ['Glad to be here']);
      expect(find.text('Glad to be here'), findsOneWidget);
    },
  );

  testWidgets('composer keeps the draft when a send fails', (tester) async {
    await pumpCircleScreen(
      tester,
      loader: (_) async => thread(),
      sender: ({required String circleId, required String text}) async {
        throw Exception('callable unavailable');
      },
    );

    await tester.enterText(find.byType(TextField), 'Do not lose this');
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();

    // The failure is surfaced and the draft survives it untouched.
    expect(
        find.text('Could not send your message. Try again.'), findsOneWidget);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, 'Do not lose this');
  });

  testWidgets('composer clears the draft after a successful send',
      (tester) async {
    final sent = <String>[];
    var loadCount = 0;

    await pumpCircleScreen(
      tester,
      loader: (_) async {
        loadCount++;
        return thread(
          messages: [
            if (loadCount > 1)
              const GroupMessage(
                messageId: 'm1',
                senderUid: 'alice',
                text: 'Sent and cleared',
                createdAtMs: 1000,
              ),
          ],
        );
      },
      sender: ({required String circleId, required String text}) async {
        sent.add(text);
      },
    );

    await tester.enterText(find.byType(TextField), 'Sent and cleared');
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();

    expect(sent, ['Sent and cleared']);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, isEmpty);
  });

  testWidgets('circle conversation shows the honest empty state',
      (tester) async {
    await pumpCircleScreen(
      tester,
      loader: (_) async => thread(),
    );

    expect(find.text('No messages yet'), findsOneWidget);
    expect(
      find.text('Messages here are shared with everyone in this Circle.'),
      findsOneWidget,
    );
  });

  testWidgets('members sheet lists members and exposes Report and Block',
      (tester) async {
    await pumpCircleScreen(
      tester,
      loader: (_) async => thread(
        members: const [
          GroupMember(uid: 'alice', displayName: 'Alice', role: 'owner'),
          GroupMember(uid: 'bailey', displayName: 'Bailey', role: 'member'),
        ],
      ),
    );

    await tester.tap(find.byIcon(Icons.people_alt_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Circle members'), findsOneWidget);
    expect(find.text('Bailey'), findsOneWidget);
    expect(find.text('Report'), findsOneWidget);
    expect(find.text('Block'), findsOneWidget);
  });
}
