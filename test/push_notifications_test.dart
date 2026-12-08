import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/profile/notification_settings_screen.dart';
import 'package:polycircle/services/push_notification_router.dart';
import 'package:polycircle/services/push_notification_service.dart';

// Push notifications (checklist X7) — client pins.
//
// The routing table is pure, so every wired type is pinned directly.
// The settings screen is pinned through its injected seams: toggles
// write the right patch keys, a failed save rolls the switch back,
// and the Enable action — the only permission prompt in the app —
// fires only from the permission card's button.

void main() {
  group('routeForPushData — the deep-link routing table', () {
    test('a Shooting Star routes to Discover, where its banner lives', () {
      final route = routeForPushData(const {
        'type': 'shooting_star',
        'starId': 'uidA_uidB',
        'fromUid': 'uidA',
      });
      expect(route, isNotNull);
      expect(route!.tabIndex, 0);
      expect(route.openPastConnections, isFalse);
    });

    test('a Circle invitation routes to My Circle', () {
      final route = routeForPushData(const {
        'type': 'circle_invite',
        'circleId': 'circle1',
        'inviteId': 'circle1_uidB',
      });
      expect(route, isNotNull);
      expect(route!.tabIndex, 1);
    });

    test('a group invitation routes to Messages, where invites live', () {
      final route = routeForPushData(const {
        'type': 'group_invite',
        'groupId': 'group1',
        'inviteId': 'group1_uidB',
      });
      expect(route, isNotNull);
      expect(route!.tabIndex, 2);
    });

    test('a reconnection request routes to Profile + Past Connections', () {
      final route = routeForPushData(const {
        'type': 'reconnect_request',
        'fromUid': 'uidA',
      });
      expect(route, isNotNull);
      expect(route!.tabIndex, 3);
      expect(route.openPastConnections, isTrue);
    });

    test('a direct message routes to the Messages tab only', () {
      // Fully generic previews (founder-ratified): the payload
      // carries no name, so the route opens the tab and the member
      // picks the conversation from the list — the peer's identity
      // loads from app data, never from the payload.
      final route = routeForPushData(const {
        'type': 'direct_message',
        'conversationId': 'conv1',
        'otherUid': 'uidA',
      });
      expect(route, isNotNull);
      expect(route!.tabIndex, 2);
      expect(route.openPastConnections, isFalse);
    });

    test('unknown or empty payloads do not route', () {
      expect(routeForPushData(const {}), isNull);
      expect(routeForPushData(const {'type': 'marketing_blast'}), isNull);
      expect(routeForPushData(const {'type': ''}), isNull);
    });
  });

  group('MemberNotificationSettings', () {
    test('defaults are the founder-pinned ones', () {
      const settings = MemberNotificationSettings();
      expect(settings.shootingStars, isTrue);
      expect(settings.invitations, isTrue);
      expect(settings.directMessages, isTrue);
      expect(settings.groupMessages, isFalse);
    });

    test('fromMap fills absent keys from the defaults', () {
      final settings = MemberNotificationSettings.fromMap(const {
        'shootingStars': false,
        'groupMessages': true,
      });
      expect(settings.shootingStars, isFalse);
      expect(settings.invitations, isTrue);
      expect(settings.directMessages, isTrue);
      expect(settings.groupMessages, isTrue);
    });
  });

  group('NotificationSettingsScreen', () {
    Future<void> pumpScreen(
      WidgetTester tester, {
      MemberNotificationSettings initial = const MemberNotificationSettings(),
      required List<Map<String, bool>> savedPatches,
      bool saverFails = false,
      AuthorizationStatus permission = AuthorizationStatus.notDetermined,
      void Function()? onEnable,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: NotificationSettingsScreen(
            loadSettings: () async => initial,
            saveSettings: (patch) async {
              savedPatches.add(patch);
              if (saverFails) throw StateError('save failed');
              var next = initial;
              patch.forEach((key, value) {
                next = next.withCategory(key, value);
              });
              return next;
            },
            loadPermissionStatus: () async => permission,
            onEnableNotifications: () async {
              onEnable?.call();
              return AuthorizationStatus.authorized;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('renders the four category toggles with the defaults',
        (tester) async {
      await pumpScreen(tester, savedPatches: []);
      expect(find.text('Shooting Stars'), findsOneWidget);
      expect(find.text('Invitations'), findsOneWidget);
      expect(find.text('Direct messages'), findsOneWidget);
      expect(find.text('Group messages'), findsOneWidget);
      final switches = tester
          .widgetList<SwitchListTile>(find.byType(SwitchListTile))
          .toList();
      expect(switches.map((tile) => tile.value), [true, true, true, false]);
    });

    testWidgets('toggling a category saves exactly that patch key',
        (tester) async {
      final patches = <Map<String, bool>>[];
      await pumpScreen(tester, savedPatches: patches);
      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      expect(patches, [
        {'shootingStars': false},
      ]);
    });

    testWidgets('the group-messages toggle can be turned on deliberately',
        (tester) async {
      final patches = <Map<String, bool>>[];
      await pumpScreen(tester, savedPatches: patches);
      await tester.tap(find.byType(Switch).last);
      await tester.pumpAndSettle();
      expect(patches, [
        {'groupMessages': true},
      ]);
    });

    testWidgets('a failed save rolls the switch back', (tester) async {
      final patches = <Map<String, bool>>[];
      await pumpScreen(tester, savedPatches: patches, saverFails: true);
      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      final first = tester.widget<SwitchListTile>(
        find.byType(SwitchListTile).first,
      );
      expect(first.value, isTrue);
      expect(find.text('Could not save that setting. Please try again.'),
          findsOneWidget);
    });

    testWidgets('the Enable button is the permission request', (tester) async {
      var enableCalls = 0;
      await pumpScreen(
        tester,
        savedPatches: [],
        onEnable: () => enableCalls += 1,
      );
      expect(find.text('Enable notifications'), findsOneWidget);
      await tester.tap(find.text('Enable notifications'));
      await tester.pumpAndSettle();
      expect(enableCalls, 1);
      // After a grant the card reports the device state instead of
      // offering the button again.
      expect(find.text('Enable notifications'), findsNothing);
      expect(
        find.text('Notifications are on for this device'),
        findsOneWidget,
      );
    });

    testWidgets(
        'a denied permission shows guidance AND keeps the request action',
        (tester) async {
      // Android 13+ reports denied for the never-asked state too, so
      // the Enable action must survive in this state — it is the only
      // way a fresh Android install can ever be prompted.
      var enableCalls = 0;
      await pumpScreen(
        tester,
        savedPatches: [],
        permission: AuthorizationStatus.denied,
        onEnable: () => enableCalls += 1,
      );
      expect(
        find.text('Notifications are off for Polycircle'),
        findsOneWidget,
      );
      expect(find.text('Enable notifications'), findsOneWidget);
      await tester.tap(find.text('Enable notifications'));
      await tester.pumpAndSettle();
      expect(enableCalls, 1);
    });
  });
}
