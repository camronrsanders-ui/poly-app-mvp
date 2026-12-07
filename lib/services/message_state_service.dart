import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

/// The member's own Cycle 4 §4 messaging settings, exactly as the backend
/// projects them. Defaults are the privacy defaults: presence sharing is
/// 'nobody' and read receipts are off — an absent settings document means
/// the same thing server-side, so these defaults are safe to apply before
/// (or instead of) a successful load.
class MessagingSettings {
  const MessagingSettings({
    this.presenceSharing = 'nobody',
    this.readReceiptsEnabled = false,
  });

  /// 'nobody' or 'connections'. There is no 'everyone' value, by design.
  final String presenceSharing;
  final bool readReceiptsEnabled;

  factory MessagingSettings.fromMap(Map<String, dynamic> data) {
    final sharing = data['presenceSharing']?.toString() ?? '';
    return MessagingSettings(
      presenceSharing: sharing == 'connections' ? 'connections' : 'nobody',
      readReceiptsEnabled: data['readReceiptsEnabled'] == true,
    );
  }
}

/// The server-projected state of one conversation for the chat screen:
/// whether the other participant may be shown as "Active now" to this
/// viewer, and the state of the viewer's own latest sent message.
class ConversationPeerState {
  const ConversationPeerState({
    this.peerActiveNow = false,
    this.latestSentMessageId,
    this.latestSentState,
  });

  /// True only when the backend projected `peerActiveNow: true` — the
  /// field is omitted entirely for everyone the viewer may not see, so
  /// anything but an explicit true is "say nothing".
  final bool peerActiveNow;

  /// The id of the viewer's latest sent message, when they have sent one.
  final String? latestSentMessageId;

  /// 'sent', 'delivered', or 'read' — server-projected under the §4.2
  /// honesty rule and the §4.3 reciprocal matrix. Never upgraded locally.
  final String? latestSentState;

  factory ConversationPeerState.fromMap(Map<String, dynamic> data) {
    final state = data['latestSentState']?.toString() ?? '';
    return ConversationPeerState(
      peerActiveNow: data['peerActiveNow'] == true,
      latestSentMessageId: data['latestSentMessageId']?.toString(),
      latestSentState: const {'sent', 'delivered', 'read'}.contains(state)
          ? state
          : null,
    );
  }
}

/// Client for the Cycle 4 §4 message-state callables. Every read of
/// presence or read state goes through these trusted projections: raw
/// heartbeats and receipt markers are in functions-only collections that
/// no client can read directly.
class MessageStateService {
  MessageStateService({
    FirebaseAuth? auth,
    FirebaseFunctions? functions,
  })  : _auth = auth ?? FirebaseAuth.instance,
        _functions = functions ?? FirebaseFunctions.instance;

  final FirebaseAuth _auth;
  final FirebaseFunctions _functions;

  bool get _signedIn => _auth.currentUser != null;

  Future<MessagingSettings> loadMySettings() async {
    final callable = _functions.httpsCallable('getMyMessagingSettings');
    final result = await callable.call<Map<String, dynamic>>();
    return MessagingSettings.fromMap(result.data);
  }

  Future<MessagingSettings> updateMySettings({
    String? presenceSharing,
    bool? readReceiptsEnabled,
  }) async {
    final callable = _functions.httpsCallable('updateMyMessagingSettings');
    final result = await callable.call<Map<String, dynamic>>({
      if (presenceSharing != null) 'presenceSharing': presenceSharing,
      if (readReceiptsEnabled != null)
        'readReceiptsEnabled': readReceiptsEnabled,
    });
    return MessagingSettings.fromMap(result.data);
  }

  /// Foreground heartbeat. Best-effort by design: a failed touch simply
  /// means this member does not appear active, which is the absence of a
  /// signal — never an error worth surfacing.
  Future<void> touchPresence() async {
    if (!_signedIn) return;
    try {
      final callable = _functions.httpsCallable('touchPresence');
      await callable.call<Map<String, dynamic>>();
    } catch (_) {
      // Presence is opt-in decoration on messaging; never block on it.
    }
  }

  /// The subset of [uids] the backend projects as "Active now" for this
  /// viewer. Uids the viewer may not see are simply absent from the
  /// result — the response carries no field for them at all.
  Future<Set<String>> loadActiveNowPeers(List<String> uids) async {
    if (!_signedIn || uids.isEmpty) return const {};
    final callable = _functions.httpsCallable('getActiveNowPeers');
    final result = await callable.call<Map<String, dynamic>>({
      'uids': uids,
    });
    final raw = result.data['activeNowUids'];
    if (raw is! List) return const {};
    return raw.map((value) => value.toString()).toSet();
  }

  Future<ConversationPeerState> loadConversationPeerState(
    String conversationId,
  ) async {
    final callable = _functions.httpsCallable('getConversationPeerState');
    final result = await callable.call<Map<String, dynamic>>({
      'conversationId': conversationId,
    });
    return ConversationPeerState.fromMap(result.data);
  }

  /// Confirms, from this (the recipient's) client, that a message from
  /// the other participant reached this device ('delivered') or was
  /// viewed in the open conversation ('read'). These acks are the only
  /// source of delivery/read markers server-side.
  Future<void> ackReceipt({
    required String conversationId,
    required String messageId,
    required String kind,
  }) async {
    final callable = _functions.httpsCallable('ackConversationReceipt');
    await callable.call<Map<String, dynamic>>({
      'conversationId': conversationId,
      'messageId': messageId,
      'kind': kind,
    });
  }
}
