import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/circle/my_circle_screen.dart';
import 'package:polycircle/screens/main_shell.dart';
import 'package:polycircle/screens/profile/profile_detail_screen.dart';
import 'package:polycircle/services/circle_membership_service.dart';
import 'package:polycircle/services/profile_media_service.dart';

// Cycle 4 C4-1: four-tab shell, two-view roster, pinned
// invitations in both homes, and the Ruling 1 profile-action
// matrix (Message + End connection only for confirmed
// connections).

Map<String, dynamic> person(
  String uid,
  String name, {
  String? conversationId,
}) =>
    <String, dynamic>{
      'uid': uid,
      'displayName': name,
      'age': 30,
      'city': 'Somerville',
      'region': 'MA',
      'relationshipStructure': 'Polyamorous',
      'relationshipStatus': 'Open to connections',
      'headline': 'Community-minded',
      if (conversationId != null) 'conversationId': conversationId,
    };

CircleMembershipSnapshot snapshot({
  List<CircleSummary> circles = const <CircleSummary>[],
  List<CircleInviteSummary> invites = const <CircleInviteSummary>[],
}) =>
    CircleMembershipSnapshot(circles: circles, invites: invites);

Future<void> pumpCircle(
  WidgetTester tester, {
  required List<Map<String, dynamic>> connections,
  CircleMembershipSnapshot? snap,
  MyCircleRespondAction? respondToInviteAction,
  MyCircleProfileOpenAction? openProfileAction,
}) async {
  tester.view.physicalSize = const Size(1100, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MyCircleScreen(
          uidProvider: () => 'owner-1',
          enableIdleOrbit: false,
          loadConnections: () async => connections,
          loadProfile: (_) async => {'displayName': 'Cam'},
          loadSnapshot: () async => snap ?? snapshot(),
          loadVisiblePhotos: (_) async => const <VisibleProfilePhoto>[],
          respondToInviteAction: respondToInviteAction,
          openProfileAction: openProfileAction,
          onFindPeople: () {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> pumpProfile(
  WidgetTester tester, {
  required Map<String, dynamic> profile,
  bool isConfirmedConnection = false,
  bool showConnectAction = false,
  ProfileEnsureConversation? ensureConversation,
  ProfileEndConnectionAction? endConnection,
  ProfileOpenConversationAction? openConversation,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: ProfileDetailScreen.test(
        profile: profile,
        showConnectAction: showConnectAction,
        isConfirmedConnection: isConfirmedConnection,
        reportUser: ({
          required String reportedUid,
          required String reason,
          required String details,
          required String contentType,
          String? contentId,
          String? conversationId,
        }) async {},
        loadCircle: (_) async => const [],
        loadVisiblePhotos: (_) async => const <VisibleProfilePhoto>[],
        ensureConversation: ensureConversation,
        endConnection: endConnection,
        openConversation: openConversation,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('four-tab shell', () {
    Future<void> pumpShell(
      WidgetTester tester, {
      String? initialRoute,
      int invitations = 0,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MainShell(
            initialRoute: initialRoute,
            loadInvitationCount: () async => invitations,
            pageBuilder: (index, onFindPeople) =>
                Center(child: Text('Shell page $index')),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('exactly four destinations with the Cycle 4 labels',
        (tester) async {
      await pumpShell(tester);
      expect(find.byType(NavigationDestination), findsNWidgets(4));
      for (final label in ['Discover', 'My Circle', 'Messages', 'Profile']) {
        expect(
          find.descendant(
            of: find.byType(NavigationBar),
            matching: find.text(label),
          ),
          findsOneWidget,
          reason: label,
        );
      }
      expect(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.text('Connect'),
        ),
        findsNothing,
      );
    });

    testWidgets('the Connections route redirects to My Circle', (tester) async {
      expect(MainShell.tabIndexForRoute('/connections'), 1);
      expect(MainShell.tabIndexForRoute('connections'), 1);
      await pumpShell(tester, initialRoute: '/connections');
      expect(find.text('Shell page 1'), findsOneWidget);
    });

    testWidgets('My Circle tab badge and label count waiting invitations',
        (tester) async {
      await pumpShell(tester, invitations: 2);
      final destination = tester
          .widgetList<NavigationDestination>(
            find.byType(NavigationDestination),
          )
          .toList()[1];
      expect(destination.label, 'My Circle');
      expect(destination.tooltip, 'My Circle, 2 invitations waiting');
      expect(find.text('2'), findsWidgets);
    });
  });

  group('two-view roster', () {
    Future<void> pumpFriends(WidgetTester tester) async {
      await pumpCircle(
        tester,
        connections: [person('jordan', 'Jordan')],
        snap: snapshot(circles: const [
          CircleSummary(
            circleId: 'circle-1',
            name: 'Friends',
            ownerUid: 'jordan',
            role: 'member',
            memberCount: 3,
            members: [
              {'uid': 'jordan', 'displayName': 'Jordan'},
              {'uid': 'alex', 'displayName': 'Alex'},
            ],
          ),
        ]),
      );
      await tester.tap(find.text('Friends'));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Everyone · 2'));
      await tester.pumpAndSettle();
    }

    testWidgets(
        'opens on This Circle with connections and co-members, truthful basis',
        (tester) async {
      await pumpFriends(tester);
      expect(find.text('This Circle · 2'), findsOneWidget);
      expect(find.text('All connections · 1'), findsOneWidget);
      final alexTile = find.widgetWithText(ListTile, 'Alex');
      expect(alexTile, findsOneWidget);
      expect(
        (tester.widget<ListTile>(alexTile).subtitle as Text).data,
        'In Friends with you · Not connected to you',
      );
      expect(find.widgetWithText(ListTile, 'Jordan'), findsOneWidget);
    });

    testWidgets('All connections shows confirmed connections only',
        (tester) async {
      await pumpFriends(tester);
      await tester.tap(find.text('All connections · 1'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'Jordan'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'Alex'), findsNothing);
      final jordanTile = find.widgetWithText(ListTile, 'Jordan');
      expect(
        (tester.widget<ListTile>(jordanTile).subtitle as Text).data,
        contains('Connected to you'),
      );

      // Search is scoped to the active view and names it when empty.
      await tester.enterText(find.byType(TextField), 'Alex');
      await tester.pumpAndSettle();
      expect(find.text('No one matches in All connections'), findsOneWidget);

      // Switching back restores the co-member in This Circle.
      await tester.enterText(find.byType(TextField), '');
      await tester.tap(find.text('This Circle · 2'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'Alex'), findsOneWidget);
    });

    testWidgets('roster header carries Manage relationships', (tester) async {
      await pumpFriends(tester);
      expect(find.text('Manage relationships'), findsOneWidget);
    });
  });

  group('pinned invitations, two homes', () {
    const invite = CircleInviteSummary(
      inviteId: 'invite-1',
      circleId: 'circle-9',
      circleName: 'Boston Crew',
      inviterUid: 'alex',
    );

    testWidgets('notice is inline in the populated state and accepts',
        (tester) async {
      String? respondedId;
      bool? respondedAccept;
      await pumpCircle(
        tester,
        connections: [person('alex', 'Alex')],
        snap: snapshot(invites: const [invite]),
        respondToInviteAction: ({
          required String inviteId,
          required bool accept,
        }) async {
          respondedId = inviteId;
          respondedAccept = accept;
          return accept;
        },
      );
      expect(find.text("You're invited to join Boston Crew"), findsOneWidget);
      expect(find.text('Alex invited you'), findsOneWidget);
      await tester.tap(find.text('Accept'));
      await tester.pumpAndSettle();
      expect(respondedId, 'invite-1');
      expect(respondedAccept, isTrue);
    });

    testWidgets('the roster Invitations section acts on the same model',
        (tester) async {
      String? respondedId;
      bool? respondedAccept;
      await pumpCircle(
        tester,
        connections: [person('alex', 'Alex')],
        snap: snapshot(invites: const [invite]),
        respondToInviteAction: ({
          required String inviteId,
          required bool accept,
        }) async {
          respondedId = inviteId;
          respondedAccept = accept;
          return accept;
        },
      );
      await tester.tap(find.text('Everyone · 1'));
      await tester.pumpAndSettle();
      expect(find.text('Invitations'), findsOneWidget);
      // Two Accept buttons exist (notice + roster); the roster one
      // is inside the sheet.
      await tester.tap(find.text('Accept').last);
      await tester.pumpAndSettle();
      expect(respondedId, 'invite-1');
      expect(respondedAccept, isTrue);
      // The roster row is gone after acting.
      expect(find.text('Invitations'), findsNothing);
    });

    testWidgets(
        'zero-connection state keeps Create a Circle and shows the notice',
        (tester) async {
      await pumpCircle(
        tester,
        connections: const [],
        snap: snapshot(invites: const [invite]),
        respondToInviteAction: ({
          required String inviteId,
          required bool accept,
        }) async =>
            accept,
      );
      expect(find.text('Your universe is waiting'), findsOneWidget);
      expect(find.text("You're invited to join Boston Crew"), findsOneWidget);
      expect(
        find.ancestor(
          of: find.text('Create a Circle'),
          matching: find.byType(OutlinedButton),
        ),
        findsOneWidget,
      );
    });

    testWidgets('notice caps at 3 rows and See all expands in place',
        (tester) async {
      await pumpCircle(
        tester,
        connections: [person('alex', 'Alex')],
        snap: snapshot(invites: [
          for (var i = 1; i <= 4; i++)
            CircleInviteSummary(
              inviteId: 'invite-$i',
              circleId: 'circle-$i',
              circleName: 'Crew $i',
              inviterUid: 'alex',
            ),
        ]),
        respondToInviteAction: ({
          required String inviteId,
          required bool accept,
        }) async =>
            accept,
      );
      expect(find.text("You're invited to join Crew 3"), findsOneWidget);
      expect(find.text("You're invited to join Crew 4"), findsNothing);
      await tester.tap(find.text('See all'));
      await tester.pumpAndSettle();
      expect(find.text("You're invited to join Crew 4"), findsOneWidget);
    });
  });

  group('Codex review regressions', () {
    testWidgets('empty shared world: Everyone · 0 opens the roster empty state',
        (tester) async {
      await pumpCircle(
        tester,
        connections: [person('jordan', 'Jordan')],
        snap: snapshot(circles: const [
          CircleSummary(
            circleId: 'circle-1',
            name: 'Friends',
            ownerUid: 'owner-1',
            role: 'owner',
            memberCount: 1,
            members: [],
          ),
        ]),
      );
      await tester.tap(find.text('Friends'));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Everyone · 0'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final sheet = find.byType(DraggableScrollableSheet);
      expect(find.text('Everyone in Friends'), findsOneWidget);
      expect(
        find.descendant(
          of: sheet,
          matching: find.text('Friends is just you right now.'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: sheet,
          matching: find.text('All connections · 1'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: sheet,
          matching: find.text('Invite people'),
        ),
        findsOneWidget,
      );
    });

    testWidgets(
        'failed invitation response keeps the roster row and the notice',
        (tester) async {
      const invite = CircleInviteSummary(
        inviteId: 'invite-1',
        circleId: 'circle-9',
        circleName: 'Boston Crew',
        inviterUid: 'alex',
      );
      await pumpCircle(
        tester,
        connections: [person('alex', 'Alex')],
        snap: snapshot(invites: const [invite]),
        respondToInviteAction: ({
          required String inviteId,
          required bool accept,
        }) async =>
            throw StateError('backend unavailable'),
      );
      await tester.tap(find.text('Everyone · 1'));
      await tester.pumpAndSettle();
      expect(find.text('Invitations'), findsOneWidget);
      await tester.tap(find.text('Accept').last);
      await tester.pumpAndSettle();
      // The roster row stays (with its retry) and the pinned notice
      // still shows the invitation: the two homes do not diverge.
      expect(find.text('Invitations'), findsOneWidget);
      expect(
        find.text("You're invited to join Boston Crew"),
        findsNWidgets(2),
      );
      expect(
        find.text('Could not update that Circle invitation.'),
        findsOneWidget,
      );
    });

    testWidgets(
        'ending a connection from the roster dismisses the sheet onto '
        'the reloaded surface', (tester) async {
      final connections = [person('jordan', 'Jordan')];
      await pumpCircle(
        tester,
        connections: connections,
        openProfileAction: (person) async {
          connections.removeWhere((item) => item['uid'] == 'jordan');
          return 'ended';
        },
      );
      await tester.tap(find.text('Everyone · 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('All connections · 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Jordan'));
      await tester.pumpAndSettle();
      // Sheet dismissed; the reloaded surface no longer carries
      // Jordan as a connection at all.
      expect(find.text('Everyone in My Circle'), findsNothing);
      expect(find.text('Your universe is waiting'), findsOneWidget);
    });

    testWidgets('blocking a connection from the roster dismisses the sheet',
        (tester) async {
      await pumpCircle(
        tester,
        connections: [person('jordan', 'Jordan')],
        openProfileAction: (person) async => 'blocked',
      );
      await tester.tap(find.text('Everyone · 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('All connections · 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Jordan'));
      await tester.pumpAndSettle();
      expect(find.text('Everyone in My Circle'), findsNothing);
      expect(find.widgetWithText(ListTile, 'Jordan'), findsNothing);
    });
  });

  group('Ruling 1 — profile action matrix', () {
    testWidgets('connection without a conversation: Message ensures one',
        (tester) async {
      String? ensuredUid;
      String? openedId;
      await pumpProfile(
        tester,
        profile: person('target-1', 'Alex'),
        isConfirmedConnection: true,
        ensureConversation: (uid) async {
          ensuredUid = uid;
          return 'conversation-new';
        },
        openConversation: ({
          required String conversationId,
          required String otherUid,
          required String otherDisplayName,
        }) async {
          openedId = conversationId;
        },
      );
      expect(find.text('Message'), findsOneWidget);
      expect(find.text('End connection'), findsOneWidget);
      await tester.tap(find.text('Message'));
      await tester.pumpAndSettle();
      expect(ensuredUid, 'target-1');
      expect(openedId, 'conversation-new');
    });

    testWidgets('connection with a conversation: Message reuses its ID',
        (tester) async {
      var ensureCalls = 0;
      String? openedId;
      await pumpProfile(
        tester,
        profile: person('target-1', 'Alex', conversationId: 'conversation-7'),
        isConfirmedConnection: true,
        ensureConversation: (uid) async {
          ensureCalls++;
          return 'conversation-new';
        },
        openConversation: ({
          required String conversationId,
          required String otherUid,
          required String otherDisplayName,
        }) async {
          openedId = conversationId;
        },
      );
      await tester.tap(find.text('Message'));
      await tester.pumpAndSettle();
      expect(ensureCalls, 0);
      expect(openedId, 'conversation-7');
    });

    testWidgets('connection: End connection confirms then ends and pops',
        (tester) async {
      String? endedUid;
      await pumpProfile(
        tester,
        profile: person('target-1', 'Alex'),
        isConfirmedConnection: true,
        endConnection: (uid, {farewellNote}) async {
          endedUid = uid;
        },
      );
      await tester.tap(find.text('End connection'));
      await tester.pumpAndSettle();
      expect(find.text('End connection?'), findsOneWidget);
      await tester.tap(find.text('End connection').last);
      await tester.pumpAndSettle();
      expect(endedUid, 'target-1');
      expect(find.text('Message'), findsNothing);
    });

    testWidgets('co-member who is not a connection sees neither action',
        (tester) async {
      await pumpProfile(
        tester,
        profile: person('target-1', 'Alex'),
        isConfirmedConnection: false,
      );
      expect(find.text('Message'), findsNothing);
      expect(find.text('End connection'), findsNothing);
      expect(find.text('Send interest'), findsNothing);
    });

    testWidgets('Discover candidate sees neither action, interest unchanged',
        (tester) async {
      await pumpProfile(
        tester,
        profile: person('target-1', 'Alex'),
        isConfirmedConnection: false,
        showConnectAction: true,
      );
      expect(find.text('Message'), findsNothing);
      expect(find.text('End connection'), findsNothing);
      await tester.scrollUntilVisible(find.text('Send interest'), 200);
      expect(find.text('Send interest'), findsOneWidget);
    });
  });
}
