/// The deep-link routing table for push notification taps (X7).
///
/// The server data payload carries routing ids only — a `type` plus
/// the ids needed to open the right screen. This module is the single
/// place that turns such a payload into a destination, and it is pure
/// Dart so the whole table is unit-testable without Firebase.
///
/// The payload never carries message content, relationship
/// structure, or third-party information, so neither does a route:
/// the most a route holds is a tab index, one conversation's ids, and
/// the peer's display name (the same name the notification itself
/// displayed, needed for the chat screen's header).
class PushNotificationRoute {
  const PushNotificationRoute({
    required this.tabIndex,
    this.conversationId,
    this.otherUid,
    this.otherDisplayName,
    this.openPastConnections = false,
  });

  /// Tab in the four-tab shell: 0 Discover, 1 My Circle, 2 Messages,
  /// 3 Profile.
  final int tabIndex;

  /// For direct_message routes: the conversation to open.
  final String? conversationId;

  /// For direct_message routes: the other participant.
  final String? otherUid;

  /// For direct_message routes: the peer's display name for the chat
  /// header. This is the sender's name — already shown in the
  /// notification itself — never message content.
  final String? otherDisplayName;

  /// For reconnect_request routes: after selecting the Profile tab,
  /// open Past Connections, where the request waits.
  final bool openPastConnections;
}

/// Resolves a push data payload to a route, or null when the payload
/// is unknown or incomplete (a malformed or future payload type must
/// degrade to "the app simply opened", never to a wrong screen).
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
      final conversationId = data['conversationId']?.toString() ?? '';
      final otherUid = data['otherUid']?.toString() ?? '';
      if (conversationId.isEmpty || otherUid.isEmpty) return null;
      final name = data['otherDisplayName']?.toString() ?? '';
      return PushNotificationRoute(
        tabIndex: 2,
        conversationId: conversationId,
        otherUid: otherUid,
        otherDisplayName: name.isEmpty ? 'Member' : name,
      );
    default:
      return null;
  }
}
