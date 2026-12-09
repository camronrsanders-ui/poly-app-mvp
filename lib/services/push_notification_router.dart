/// The deep-link routing table for push notification taps (X7).
///
/// The server data payload carries routing ids only — a `type` plus
/// the ids of the event. This module is the single place that turns
/// such a payload into a destination, and it is pure Dart so the
/// whole table is unit-testable without Firebase.
///
/// Notifications are fully generic (founder-ratified 2026-12-08):
/// no payload — and therefore no route — carries any personal name
/// or message content. A route is only a tab index plus, for
/// reconnection requests, the Past Connections surface on top of the
/// Profile tab. A direct-message tap lands on the Messages tab,
/// where the conversation list shows who wrote; names live behind
/// the authenticated open, loaded from app data — never in the
/// transport payload.
class PushNotificationRoute {
  const PushNotificationRoute({
    required this.tabIndex,
    this.openPastConnections = false,
  });

  /// Tab in the four-tab shell: 0 Discover, 1 My Circle, 2 Messages,
  /// 3 Profile.
  final int tabIndex;

  /// For reconnect_request routes: after selecting the Profile tab,
  /// open Past Connections, where the request waits.
  final bool openPastConnections;
}

/// Resolves a push data payload to a route, or null when the payload
/// is unknown (a malformed or future payload type must degrade to
/// "the app simply opened", never to a wrong screen).
PushNotificationRoute? routeForPushData(Map<String, dynamic> data) {
  final type = data['type']?.toString() ?? '';
  switch (type) {
    case 'shooting_star':
      // Shooting Stars are reviewed from the Discover banner.
      return const PushNotificationRoute(tabIndex: 0);
    case 'circle_invite':
      // Circle invitations live in My Circle.
      return const PushNotificationRoute(tabIndex: 1);
    case 'group_invite':
      // Group invitations live in the Messages tab's invites section.
      return const PushNotificationRoute(tabIndex: 2);
    case 'reconnect_request':
      return const PushNotificationRoute(
        tabIndex: 3,
        openPastConnections: true,
      );
    case 'direct_message':
      // The conversation itself opens from the Messages list, where
      // the peer's identity loads from app data.
      return const PushNotificationRoute(tabIndex: 2);
    default:
      return null;
  }
}
