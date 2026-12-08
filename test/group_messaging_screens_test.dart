import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/messages/circle_conversation_screen.dart';
import 'package:polycircle/screens/messages/create_group_screen.dart';
import 'package:polycircle/screens/messages/group_chat_screen.dart';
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

// --- C4-11 free-form group chats -------------------------------------------

GroupConversationSummary groupSummary({
  required String groupId,
  required String title,
  required int lastMessageAtMs,
  String preview = 'Group hello',
}) =>
    GroupConversationSummary(
      kind: 'group',
      conversationId: groupId,
      circleId: '',
      groupId: groupId,
      title: title,
      memberCount: 2,
      lastMessageAtMs: lastMessageAtMs,
      lastMessagePreview: preview,
    );

GroupChatThread groupThread({
  List<GroupMessage> messages = const [],
  List<GroupMember> members = const [],
}) =>
    GroupChatThread(
      groupId: 'group-1',
      groupName: 'Weekend Crew',
      memberCount: members.length,
      messages: messages,
      members: members,
      hasMore: false,
    );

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
  testWidgets(
    'messages list renders a Group row distinctly and opens it on tap',
    (tester) async {
      String? openedGroupId;
      String? openedGroupName;

      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MessagesScreen(
              loadConnections: () async => const [],
              loadBlockedUsers: () async => const [],
              loadGroupConversations: () async => [
                groupSummary(
                  groupId: 'group-1',
                  title: 'Weekend Crew',
                  lastMessageAtMs: 900,
                ),
              ],
              openGroupChat: ({
                required String groupId,
                required String groupName,
              }) async {
                openedGroupId = groupId;
                openedGroupName = groupName;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Weekend Crew'), findsOneWidget);
      expect(find.text('Group'), findsOneWidget);
      expect(find.text('New group'), findsOneWidget);

      await tester.tap(find.text('Weekend Crew'));
      await tester.pumpAndSettle();

      expect(openedGroupId, 'group-1');
      expect(openedGroupName, 'Weekend Crew');
    },
  );

  testWidgets(
    'accepting a pending group invite adds the group to the list',
    (tester) async {
      var accepted = false;
      String? respondedInviteId;
      bool? respondedAccept;

      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MessagesScreen(
              loadConnections: () async => const [],
              loadBlockedUsers: () async => const [],
              loadGroupConversations: () async => accepted
                  ? [
                      groupSummary(
                        groupId: 'group-1',
                        title: 'Weekend Crew',
                        lastMessageAtMs: 900,
                      ),
                    ]
                  : const [],
              loadGroupInvites: () async => accepted
                  ? const []
                  : const [
                      GroupChatInviteSummary(
                        inviteId: 'group-1_alice',
                        groupId: 'group-1',
                        groupName: 'Weekend Crew',
                        inviterDisplayName: 'Bailey',
                        createdAtMs: 500,
                      ),
                    ],
              respondToGroupInvite: ({
                required String inviteId,
                required bool accept,
              }) async {
                respondedInviteId = inviteId;
                respondedAccept = accept;
                accepted = accept;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Group invites'), findsOneWidget);
      expect(find.text('Invited by Bailey'), findsOneWidget);
      expect(find.text('Weekend Crew'), findsOneWidget);

      await tester.tap(find.text('Accept'));
      await tester.pumpAndSettle();

      expect(respondedInviteId, 'group-1_alice');
      expect(respondedAccept, isTrue);
      // The invite row is gone and the group itself is now listed.
      expect(find.text('Group invites'), findsNothing);
      expect(find.text('Group'), findsOneWidget);
      expect(find.text('Weekend Crew'), findsOneWidget);
    },
  );

  testWidgets(
    'declining a pending group invite removes only the invite row',
    (tester) async {
      var declined = false;
      bool? respondedAccept;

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
              loadGroupConversations: () async => const [],
              loadGroupInvites: () async => declined
                  ? const []
                  : const [
                      GroupChatInviteSummary(
                        inviteId: 'group-1_alice',
                        groupId: 'group-1',
                        groupName: 'Weekend Crew',
                        inviterDisplayName: 'Bailey',
                        createdAtMs: 500,
                      ),
                    ],
              respondToGroupInvite: ({
                required String inviteId,
                required bool accept,
              }) async {
                respondedAccept = accept;
                declined = !accept;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Weekend Crew'), findsOneWidget);
      expect(find.text('Bailey'), findsOneWidget);

      await tester.tap(find.text('Decline'));
      await tester.pumpAndSettle();

      expect(respondedAccept, isFalse);
      // The invite is gone; the group never appears, and the 1:1
      // conversation list is untouched.
      expect(find.text('Weekend Crew'), findsNothing);
      expect(find.text('Group invites'), findsNothing);
      expect(find.text('Bailey'), findsOneWidget);
    },
  );

  testWidgets(
    'create group flow renders connections and submits the selection',
    (tester) async {
      String? createdName;
      List<String>? createdInvitees;

      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: CreateGroupScreen(
            loadConnections: () async => [
              <String, dynamic>{'uid': 'bailey', 'displayName': 'Bailey'},
              <String, dynamic>{'uid': 'carol', 'displayName': 'Carol'},
            ],
            loadBlockedUsers: () async => const [],
            createAction: ({
              required String name,
              required List<String> inviteeUids,
            }) async {
              createdName = name;
              createdInvitees = inviteeUids;
              return 'group-1';
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('New group'), findsOneWidget);
      expect(find.text('Bailey'), findsOneWidget);
      expect(find.text('Carol'), findsOneWidget);

      // The create button stays disabled until a valid name and at
      // least one invitee are present.
      final createButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Create group'),
      );
      expect(createButton.onPressed, isNull);

      await tester.enterText(find.byType(TextField), 'Weekend Crew');
      await tester.tap(find.text('Bailey'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Create group'));
      await tester.pumpAndSettle();

      expect(createdName, 'Weekend Crew');
      expect(createdInvitees, ['bailey']);
    },
  );

  testWidgets(
    'group chat renders messages and the members sheet shows invites',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: GroupChatScreen(
            groupId: 'group-1',
            groupName: 'Weekend Crew',
            currentUid: 'alice',
            loader: (_) async => groupThread(
              messages: const [
                GroupMessage(
                  messageId: 'm1',
                  senderUid: 'bailey',
                  text: 'Welcome in!',
                  createdAtMs: 1000,
                ),
              ],
              members: const [
                GroupMember(uid: 'alice', displayName: 'Alice', role: 'owner'),
                GroupMember(
                  uid: 'bailey',
                  displayName: 'Bailey',
                  role: 'member',
                ),
              ],
            ),
            sender: ({required String groupId, required String text}) async {},
            invitesLoader: (_) async => const [
              GroupChatInvite(
                inviteId: 'group-1_carol',
                groupId: 'group-1',
                inviterUid: 'alice',
                inviteeUid: 'carol',
                inviteeDisplayName: 'Carol',
                status: 'pending',
                createdAtMs: 700,
              ),
              GroupChatInvite(
                inviteId: 'group-1_dave',
                groupId: 'group-1',
                inviterUid: 'alice',
                inviteeUid: 'dave',
                inviteeDisplayName: 'Dave',
                status: 'declined',
                createdAtMs: 600,
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Weekend Crew'), findsOneWidget);
      expect(find.text('2 members'), findsOneWidget);
      expect(find.text('Welcome in!'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.people_alt_rounded));
      await tester.pumpAndSettle();

      expect(find.text('Group members'), findsOneWidget);
      expect(find.text('Report'), findsOneWidget);
      expect(find.text('Block'), findsOneWidget);
      expect(find.text('Carol'), findsOneWidget);
      expect(find.text('Invite pending'), findsOneWidget);
      expect(find.text('Dave'), findsOneWidget);
      expect(find.text('Declined'), findsOneWidget);
      expect(find.text('Invite connections'), findsOneWidget);
      expect(find.text('Leave group'), findsOneWidget);
    },
  );

  testWidgets(
    'leaving the group calls the leave action and pops to Messages',
    (tester) async {
      String? leftGroupId;

      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => GroupChatScreen(
                        groupId: 'group-1',
                        groupName: 'Weekend Crew',
                        currentUid: 'alice',
                        loader: (_) async => groupThread(
                          members: const [
                            GroupMember(
                              uid: 'alice',
                              displayName: 'Alice',
                              role: 'owner',
                            ),
                          ],
                        ),
                        sender: ({
                          required String groupId,
                          required String text,
                        }) async {},
                        leaveAction: (groupId) async {
                          leftGroupId = groupId;
                        },
                      ),
                    ),
                  ),
                  child: const Text('Open group'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open group'));
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.people_alt_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Leave group'));
      await tester.pumpAndSettle();

      // The confirm dialog appears; confirming runs the leave.
      expect(find.text('Leave this group?'), findsOneWidget);
      await tester.tap(
        find.widgetWithText(FilledButton, 'Leave group'),
      );
      await tester.pumpAndSettle();

      expect(leftGroupId, 'group-1');
      expect(find.text('Open group'), findsOneWidget);
    },
  );
}
