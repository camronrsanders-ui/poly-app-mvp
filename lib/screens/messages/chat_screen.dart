import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../config/feature_flags.dart';
import '../../services/check_in_service.dart';
import '../../services/connection_service.dart';
import '../../services/message_state_service.dart';
import '../../services/messaging_service.dart';
import '../../services/safety_service.dart';
import '../../services/shared_moments_service.dart';
import '../../services/ugc_text_policy.dart';
import '../../theme/app_theme.dart';
import '../../widgets/check_in_card.dart';
import '../../widgets/conversation_space_header.dart';
import 'shared_moments_screen.dart';
import 'shared_plans_screen.dart';

int _compareChatItems<T>(
  T left,
  T right, {
  required String Function(T item) idOf,
  required Timestamp? Function(T item) createdAtOf,
}) {
  final leftTime = createdAtOf(left);
  final rightTime = createdAtOf(right);
  if (leftTime == null && rightTime == null) {
    return idOf(left).compareTo(idOf(right));
  }
  if (leftTime == null) return 1;
  if (rightTime == null) return -1;

  final byTime = leftTime.compareTo(rightTime);
  return byTime != 0 ? byTime : idOf(left).compareTo(idOf(right));
}

/// Public only as a narrow regression-test seam for chat history ordering.
@visibleForTesting
List<T> mergeChatDocs<T>({
  required Iterable<T> retained,
  required Iterable<T> live,
  required String Function(T item) idOf,
  required Timestamp? Function(T item) createdAtOf,
}) {
  final mergedById = <String, T>{};
  for (final item in retained) {
    mergedById[idOf(item)] = item;
  }
  for (final item in live) {
    mergedById[idOf(item)] = item;
  }

  final sorted = mergedById.values.toList(growable: false)
    ..sort(
      (left, right) => _compareChatItems(
        left,
        right,
        idOf: idOf,
        createdAtOf: createdAtOf,
      ),
    );
  return sorted;
}

/// Whether a message document is a system line (spec §5b.5): the
/// restoring callable writes it with `senderUid == 'system'` and
/// `messageType == 'system'`, and clients can never forge one.
@visibleForTesting
bool isSystemMessageData(Map<String, dynamic> data) {
  return data['messageType'] == 'system' || data['senderUid'] == 'system';
}

/// Keeps only the messages at/after [sessionStartedAt] (spec §5b.5):
/// a restored conversation presents as new and empty, with the
/// "You reconnected." system line as its first message. Messages
/// whose timestamp has not resolved yet are kept — they belong to
/// the live tail, not to the buried history. A null session start
/// keeps everything.
@visibleForTesting
List<T> filterChatDocsToSession<T>({
  required Iterable<T> docs,
  required Timestamp? sessionStartedAt,
  required Timestamp? Function(T item) createdAtOf,
}) {
  if (sessionStartedAt == null) return docs.toList(growable: false);
  return docs.where((item) {
    final createdAt = createdAtOf(item);
    if (createdAt == null) return true;
    return !createdAt.toDate().isBefore(sessionStartedAt.toDate());
  }).toList(growable: false);
}

/// A centered, quiet system line in the chat timeline (for example
/// "You reconnected."). No sender, no reply affordances.
class ChatSystemLine extends StatelessWidget {
  const ChatSystemLine({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
        ),
      ),
    );
  }
}

/// Public only as a narrow regression-test seam for live-window retention.
@visibleForTesting
List<T> chatDocsEvictedFromLiveWindow<T>({
  required List<T> previousLive,
  required List<T> newLive,
  required String Function(T item) idOf,
  required int liveWindowSize,
}) {
  if (previousLive.isEmpty || newLive.length != liveWindowSize) {
    return <T>[];
  }

  final firstNewId = idOf(newLive.first);
  final prefixLength =
      previousLive.indexWhere((item) => idOf(item) == firstNewId);
  final newIds = newLive.map(idOf).toSet();
  if (prefixLength < 0) {
    // A resumed bounded listener can advance by more than one full window.
    // Retain the prior window only when the replacement is full and has no
    // overlap at all; overlapping removals remain ambiguous and fail closed.
    final previousIds = previousLive.map(idOf).toSet();
    final newContainsPrevious =
        newLive.any((item) => previousIds.contains(idOf(item)));
    if (!newContainsPrevious) {
      return previousLive
          .where((item) => !newIds.contains(idOf(item)))
          .toList(growable: false);
    }
    return <T>[];
  }
  if (prefixLength == 0) return <T>[];

  return previousLive
      .take(prefixLength)
      .where((item) => !newIds.contains(idOf(item)))
      .toList(growable: false);
}

/// Keep the newest message in view only when the member was already
/// following the live tail; never jump away from deliberately read history.
@visibleForTesting
bool chatShouldFollowLatest({
  required bool didInitialScroll,
  required bool wasNearBottom,
  required String? previousLastId,
  required String? latestLastId,
}) {
  return didInitialScroll &&
      wasNearBottom &&
      latestLastId != null &&
      latestLastId != previousLastId;
}

/// Maps a server-projected latest-sent state to its plain word (§4.2).
/// Public only as a narrow test seam for the honesty rule: with no
/// projection — no delivery verification available — the word is "Sent",
/// and "Delivered" can only ever come from an explicit 'delivered' or
/// 'read' projection built on the recipient's own confirmation.
@visibleForTesting
String latestSentStatusWord(String? projectedState) {
  return switch (projectedState) {
    'delivered' => 'Delivered',
    'read' => 'Read',
    _ => 'Sent',
  };
}

/// A newly delivered message from the signed-in sender should be brought
/// into view after Send, even if the keyboard changed the scroll extent.
@visibleForTesting
bool chatShouldFollowOwnSentMessage({
  required bool awaitingOwnSend,
  required String? currentUid,
  required String? previousLastId,
  required String? latestLastId,
  required String? latestSenderUid,
}) {
  return awaitingOwnSend &&
      currentUid != null &&
      currentUid.isNotEmpty &&
      latestSenderUid == currentUid &&
      latestLastId != null &&
      latestLastId != previousLastId;
}

/// Whether a live-snapshot delivery is a NEW message from the other
/// participant (H-4). The first snapshot after opening the chat is not
/// an arrival — everything in it predates the visit — and neither is a
/// snapshot whose newest message is unchanged or the member's own.
/// [hasPreviousSnapshot] is what tells "first snapshot" apart from
/// "the previous snapshot was empty": an initially empty conversation
/// has a null [previousLastId] in both cases, but only after an empty
/// baseline is the partner's first message an arrival.
@visibleForTesting
bool chatPartnerMessageArrived({
  required bool hasPreviousSnapshot,
  required String? previousLastId,
  required String? latestLastId,
  required String? latestSenderUid,
  required String otherUid,
}) {
  return hasPreviousSnapshot &&
      latestLastId != null &&
      latestLastId != previousLastId &&
      latestSenderUid != null &&
      latestSenderUid == otherUid;
}

/// Debounces an event-driven refresh trigger (H-4). The check-in read
/// callable is rate-limited per user, so refresh triggers are bounded
/// by construction rather than by politeness: a partner who sends three
/// messages in a row refreshes the check-in card once, not three times.
@visibleForTesting
class CheckInRefreshDebouncer {
  CheckInRefreshDebouncer({this.interval = const Duration(seconds: 30)});

  final Duration interval;

  DateTime? _lastTrigger;

  /// Records a trigger attempt at [now] and returns whether a refresh
  /// should fire: the first attempt, or at least [interval] after the
  /// last one that fired.
  bool tryTrigger(DateTime now) {
    final last = _lastTrigger;
    if (last != null && now.difference(last) < interval) return false;
    _lastTrigger = now;
    return true;
  }
}

/// Tracks the own-sent-message viewport follow across frames.
///
/// After the member sends a message, the software keyboard can still be
/// animating: late bottom-inset growth increases the message list's
/// maxScrollExtent after the first scroll jump, which would otherwise
/// leave the just-sent message hidden behind the composer (the Android
/// acceptance journey measured a stable 26px overlap). The follow re-pins
/// to the bottom on every frame until the observed extent is unchanged
/// for [stableFramesRequired] consecutive frames, the member drags the
/// list, or [maxFrames] frames have elapsed.
///
/// A short stable plateau is not proof the viewport is done changing:
/// the just-sent message's pending-to-confirmed snapshot, a late IME
/// inset step, or a relayout can pause for a few frames and then grow
/// the extent again (an integrated QA run measured the sent bubble
/// resting 10px under the composer after exactly such a plateau, with
/// no follow left alive to re-pin it). So once the extent settles, the
/// follow keeps guarding for [guardFrames] more frames: an extent
/// change while guarding resumes re-pinning until the extent settles
/// again, instead of stranding the message under the composer.
@visibleForTesting
class OwnSentMessageFollowTracker {
  OwnSentMessageFollowTracker({
    this.maxFrames = 240,
    this.stableFramesRequired = 2,
    this.guardFrames = 600,
  });

  /// Hard cap so a perpetually changing extent cannot pin the list
  /// forever (240 frames is ~4s at 60fps, far beyond any IME settle).
  final int maxFrames;

  /// Consecutive frames that must report the same maxScrollExtent,
  /// after jumping to it, before the viewport counts as settled.
  final int stableFramesRequired;

  /// Frames the follow keeps watching for a late extent change after
  /// the extent first settles (600 frames is ~10s at 60fps, far beyond
  /// the send acknowledgement and IME settle it guards against).
  final int guardFrames;

  double? _lastMaxExtent;
  int _stableFrames = 0;
  int _frames = 0;
  int _totalFrames = 0;
  int _guardFramesLeft = 0;
  bool _cancelled = false;
  bool _settled = false;

  bool get isActive => !_cancelled && !_settled;

  /// Whether the follow has settled once and is now only watching for
  /// a late extent change. While guarding, the extent the follow
  /// settled at is available as [guardedExtent].
  bool get isGuarding => isActive && _guardFramesLeft > 0;

  /// The extent the follow settled at while guarding, or null when the
  /// follow is not in its guard phase. The driver compares the live
  /// position against this to tell a member scroll-away (same extent,
  /// position short of it) apart from a late extent change.
  double? get guardedExtent => isGuarding ? _lastMaxExtent : null;

  /// Records the extent observed on this frame (sampled after jumping to
  /// the bottom) and returns whether the follow should continue for
  /// another frame.
  bool observeFrame(double maxScrollExtent) {
    if (!isActive) return false;
    _totalFrames += 1;
    if (_totalFrames >= maxFrames + guardFrames) {
      _settled = true;
      return false;
    }
    if (isGuarding) {
      if (maxScrollExtent == _lastMaxExtent) {
        _guardFramesLeft -= 1;
        if (_guardFramesLeft <= 0) {
          _settled = true;
          return false;
        }
        return true;
      }
      // Late extent change after a settle plateau: resume re-pinning
      // until the extent settles again, then guard once more.
      _guardFramesLeft = 0;
      _frames = 0;
      _stableFrames = 0;
      _lastMaxExtent = maxScrollExtent;
      return true;
    }
    _frames += 1;
    if (_lastMaxExtent != null && maxScrollExtent == _lastMaxExtent) {
      _stableFrames += 1;
    } else {
      _stableFrames = 0;
    }
    _lastMaxExtent = maxScrollExtent;
    if (_stableFrames >= stableFramesRequired) {
      if (guardFrames > 0) {
        _guardFramesLeft = guardFrames;
        return true;
      }
      _settled = true;
      return false;
    }
    if (_frames >= maxFrames) {
      _settled = true;
      return false;
    }
    return true;
  }

  /// The member took over the scroll position; stop following.
  void cancel() => _cancelled = true;
}

typedef ChatReportAction = Future<void> Function({
  required String reportedUid,
  required String reason,
  required String details,
  required String contentType,
  String? contentId,
  String? conversationId,
});

typedef ChatSendAction = Future<void> Function({
  required String conversationId,
  required String text,
});

typedef ChatMemberAction = Future<void> Function(String otherUid);

/// The shared report dialog flow. Used by the one-to-one chat screen
/// and by group conversation members sheets (C4-10), so it is a plain
/// production API, not a test seam.
Future<void> showChatReportFlow({
  required BuildContext context,
  required String reportedUid,
  required String otherDisplayName,
  required String conversationId,
  String? messageId,
  required ChatReportAction reportUser,
}) async {
  const reasons = <String, String>{
    'harassment': 'Harassment',
    'threats_violence': 'Threats or violence',
    'child_safety': 'Child safety / underage concern',
    'sexual_content': 'Sexual content or solicitation',
    'nonconsensual_content': 'Non-consensual content',
    'hate_speech': 'Hate speech',
    'fake_profile': 'Fake profile',
    'misrepresentation': 'Misrepresentation',
    'spam': 'Spam or scam',
    'other': 'Other',
  };

  var reason = reasons.keys.first;
  var detailsText = '';
  final reportingMessage = messageId != null;

  final submitted = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setLocalState) => AlertDialog(
        title: Text(
          reportingMessage ? 'Report this message' : 'Report $otherDisplayName',
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (reportingMessage) ...[
                const Text(
                  'The report will include a protected reference to this message so moderators can review the correct content. The message text is not copied into your report details automatically.',
                ),
                const SizedBox(height: 12),
              ],
              // Expand to the dialog's content width: sized by its
              // widest item instead, the field can overflow the dialog
              // on narrow viewports (the longest reason is 31 chars).
              DropdownButtonFormField<String>(
                initialValue: reason,
                isExpanded: true,
                items: reasons.entries
                    .map(
                      (entry) => DropdownMenuItem(
                        value: entry.key,
                        child: Text(entry.value),
                      ),
                    )
                    .toList(growable: false),
                onChanged: (value) =>
                    setLocalState(() => reason = value ?? reason),
                decoration: const InputDecoration(labelText: 'Reason'),
              ),
              const SizedBox(height: 12),
              TextField(
                onChanged: (value) => detailsText = value,
                maxLines: 4,
                maxLength: 2000,
                decoration: const InputDecoration(
                  labelText: 'Details (optional)',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Submit report'),
          ),
        ],
      ),
    ),
  );

  if (submitted != true) return;

  try {
    await reportUser(
      reportedUid: reportedUid,
      reason: reason,
      details: detailsText,
      contentType: reportingMessage ? 'message' : 'account',
      contentId: messageId,
      conversationId: reportingMessage ? conversationId : null,
    );

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Report submitted. Thank you for helping protect the community.',
          ),
        ),
      );
    }
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not submit the report right now.'),
        ),
      );
    }
  }
}

/// Loads the server-projected peer state (presence + latest-sent state)
/// for a conversation. Production reads it from [MessageStateService];
/// tests inject a fixed projection.
typedef ChatPeerStateLoader = Future<ConversationPeerState> Function(
  String conversationId,
);

/// Records a recipient-side receipt ack ('delivered' or 'read') for one
/// of the other participant's messages.
typedef ChatReceiptAck = Future<void> Function({
  required String conversationId,
  required String messageId,
  required String kind,
});

class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.conversationId,
    required this.otherUid,
    required this.otherDisplayName,
  })  : currentUid = null,
        sessionStartedAt = null,
        disableMessageStream = false,
        sendAction = null,
        endConnectionAction = null,
        blockAction = null,
        reportAction = null,
        checkInActions = null,
        peerStateLoader = null,
        receiptAck = null;

  @visibleForTesting
  const ChatScreen.test({
    super.key,
    required this.conversationId,
    required this.otherUid,
    required this.otherDisplayName,
    required this.currentUid,
    required this.sendAction,
    required this.endConnectionAction,
    required this.blockAction,
    required this.reportAction,
    this.checkInActions,
    this.sessionStartedAt,
    this.peerStateLoader,
    this.receiptAck,
    this.disableMessageStream = true,
  });

  final String conversationId;
  final String otherUid;
  final String otherDisplayName;
  final String? currentUid;

  /// Session boundary seam (spec §5b.5): when set, only messages at
  /// or after this instant render. Production reads it from the
  /// conversation document; tests inject it directly.
  final Timestamp? sessionStartedAt;
  final bool disableMessageStream;
  final ChatSendAction? sendAction;
  final ChatMemberAction? endConnectionAction;
  final ChatMemberAction? blockAction;
  final ChatReportAction? reportAction;

  /// Test seam for the check-in card; production builds construct the
  /// actions from [CheckInService] instead.
  final CheckInActions? checkInActions;

  /// Test seam for the Cycle 4 §4 peer-state projection; production
  /// builds read it through [MessageStateService] instead.
  final ChatPeerStateLoader? peerStateLoader;

  /// Test seam for receipt acks; production builds ack through
  /// [MessageStateService] instead.
  final ChatReceiptAck? receiptAck;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  static const int _liveWindowSize = 100;
  static const int _historyPageSize = 30;
  static const double _historyLoadThreshold = 200;

  /// Bounded foreground refresh for the §4 peer-state projection.
  /// Receipt acks land in the functions-only receipts collection, which
  /// the client cannot listen to, so while both chats sit open the
  /// projection is re-read on this interval instead. Twenty seconds
  /// keeps the sender's status from sitting at "Sent" indefinitely
  /// without turning the rate-limited callable into a poll storm.
  static const Duration peerStateRefreshInterval = Duration(seconds: 20);

  final _controller = TextEditingController();
  final _scrollController = ScrollController();
  MessagingService? _messagesInstance;
  ConnectionService? _connectionsInstance;
  SafetyService? _safetyInstance;
  SharedMomentsService? _sharedMomentsInstance;
  CheckInService? _checkInInstance;
  MessageStateService? _messageStateInstance;

  MessagingService get _messages => _messagesInstance ??= MessagingService();
  MessageStateService get _messageState =>
      _messageStateInstance ??= MessageStateService();
  ConnectionService get _connections =>
      _connectionsInstance ??= ConnectionService();
  SafetyService get _safety => _safetyInstance ??= SafetyService();
  SharedMomentsService get _sharedMoments =>
      _sharedMomentsInstance ??= SharedMomentsService();
  CheckInService get _checkIns => _checkInInstance ??= CheckInService();

  CheckInActions get _checkInActions =>
      widget.checkInActions ??
      CheckInActions.fromService(_checkIns, widget.conversationId);

  String? get _currentUid =>
      widget.currentUid ?? FirebaseAuth.instance.currentUser?.uid;
  final Set<String> _readUpdatesInFlight = {};

  /// Cycle 4 §4 peer state, exactly as the backend projects it: whether
  /// the other participant may be shown as "Active now" to this viewer,
  /// and the state of this viewer's latest sent message. Starts empty —
  /// no presence, and the latest sent message reads "Sent" (the §4.2
  /// floor: the server accepted it) until a projection says more.
  ConversationPeerState _peerState = const ConversationPeerState();
  DateTime? _lastPeerStateFetch;
  Timer? _peerStateRefreshTimer;
  final Set<String> _deliveredAcksInFlight = {};
  final Set<String> _momentSavesInFlight = {};
  final Map<String, QueryDocumentSnapshot<Map<String, dynamic>>>
      _retainedDocsById = {};

  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _messageSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _systemSubscription;
  List<QueryDocumentSnapshot<Map<String, dynamic>>> _liveDocs = const [];
  List<QueryDocumentSnapshot<Map<String, dynamic>>> _systemDocs = const [];
  Timestamp? _sessionStartedAt;

  /// Whether any live snapshot has been delivered yet. The arrival
  /// check needs this beside the newest-message id: before the first
  /// snapshot and after an empty one the previous newest id is null
  /// either way, but only the empty baseline makes the partner's next
  /// message an arrival.
  bool _hasLiveSnapshot = false;

  /// Refresh signal for the check-in card (H-4). Check-in reads stay
  /// behind the backend callables — the Firestore rules deny client
  /// reads of connection_check_ins so the compliance and block guards
  /// run on every read — so the card cannot listen for changes. The
  /// screen bumps this signal instead: on app resume, on return from a
  /// pushed route, and (debounced) when the other participant sends a
  /// message.
  final ValueNotifier<int> _checkInRefreshSignal = ValueNotifier<int>(0);
  final CheckInRefreshDebouncer _partnerMessageCheckInRefresh =
      CheckInRefreshDebouncer();
  bool _loadingLiveMessages = true;
  Object? _liveMessagesError;
  bool _loadingHistory = false;
  bool _hasMoreHistory = true;
  bool _historyError = false;
  bool _initialScrollScheduled = false;
  bool _didInitialScroll = false;
  bool _awaitingOwnSentMessage = false;
  OwnSentMessageFollowTracker? _ownSentFollow;
  bool _sending = false;
  bool _reporting = false;
  bool _endingConnection = false;
  bool _blocking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollController.addListener(_onScroll);
    _sessionStartedAt = widget.sessionStartedAt;
    if (_currentUid != null) {
      if (widget.disableMessageStream) {
        _loadingLiveMessages = false;
        _hasMoreHistory = false;
      } else {
        _listenToMessages();
        _listenToSystemMessages();
        unawaited(_loadSessionStartedAt());
      }
      _refreshPeerState(force: true);
      _startPeerStateRefreshTimer();
    }
  }

  /// Starts (or restarts) the bounded foreground peer-state refresh.
  /// The timer only ever runs while this screen is mounted and the app
  /// is in the foreground: [didChangeAppLifecycleState] cancels it when
  /// the app leaves the foreground and restarts it on resume.
  void _startPeerStateRefreshTimer() {
    _peerStateRefreshTimer?.cancel();
    _peerStateRefreshTimer = Timer.periodic(
      peerStateRefreshInterval,
      (_) => unawaited(_refreshPeerState(force: true)),
    );
  }

  void _stopPeerStateRefreshTimer() {
    _peerStateRefreshTimer?.cancel();
    _peerStateRefreshTimer = null;
  }

  /// Whether peer state may be loaded at all in this configuration: an
  /// injected loader always may; the live service only when the message
  /// stream is live too (widget tests disable the stream precisely to
  /// keep Firebase out of the tree).
  bool get _peerStateEnabled =>
      widget.peerStateLoader != null || !widget.disableMessageStream;

  /// Reloads the §4 projection. Throttled: presence and receipt state
  /// change on human timescales, and the callable is rate-limited
  /// server-side, so refresh triggers are bounded by construction.
  Future<void> _refreshPeerState({bool force = false}) async {
    if (!_peerStateEnabled || _currentUid == null) return;
    final now = DateTime.now();
    final last = _lastPeerStateFetch;
    if (!force && last != null && now.difference(last).inSeconds < 10) {
      return;
    }
    _lastPeerStateFetch = now;
    try {
      final injected = widget.peerStateLoader;
      final state = injected != null
          ? await injected(widget.conversationId)
          : await _messageState.loadConversationPeerState(
              widget.conversationId,
            );
      if (mounted) setState(() => _peerState = state);
    } catch (_) {
      // A failed projection degrades to the floor: no presence shown and
      // the latest sent message stays at "Sent". Never block the chat.
      // The reset is load-bearing, not cosmetic: an earlier successful
      // projection in this session may have shown presence or an
      // elevated status, and a later failure — for example the peer
      // blocking this member, which the server answers with
      // permission-denied — must not leave that stale state rendered.
      // §4.4 requires blocked people to be absent from caches too.
      if (mounted) {
        setState(() => _peerState = const ConversationPeerState());
      }
    }
  }

  Future<void> _ackReceipt(String messageId, String kind) async {
    try {
      final injected = widget.receiptAck;
      if (injected != null) {
        await injected(
          conversationId: widget.conversationId,
          messageId: messageId,
          kind: kind,
        );
      } else if (!widget.disableMessageStream) {
        await _messageState.ackReceipt(
          conversationId: widget.conversationId,
          messageId: messageId,
          kind: kind,
        );
      }
    } catch (_) {
      // A transient ack failure is safe: the marker simply stays where it
      // was, and a later snapshot can ack again. Never block rendering.
    }
  }

  /// Delivery ack for the newest incoming message in a snapshot: the
  /// message has actually reached this device (this listener delivered
  /// it), which is the only fact that may ever upgrade a sender's status
  /// to "Delivered" (§4.2).
  void _ackDeliveredForLatestIncoming(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    for (final doc in docs.reversed) {
      final senderUid = doc.data()['senderUid'] as String? ?? '';
      if (senderUid.isEmpty || senderUid == _currentUid) continue;
      if (!_deliveredAcksInFlight.add(doc.id)) return;
      unawaited(_ackReceipt(doc.id, 'delivered').whenComplete(() {
        _deliveredAcksInFlight.remove(doc.id);
      }));
      return;
    }
  }

  @override
  void dispose() {
    _stopPeerStateRefreshTimer();
    WidgetsBinding.instance.removeObserver(this);
    _checkInRefreshSignal.dispose();
    unawaited(_messageSubscription?.cancel());
    unawaited(_systemSubscription?.cancel());
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Returning to the app is a check-in freshness trigger (H-4):
    // whatever the other participant posted while the app was away
    // should be visible without leaving and re-entering the chat.
    if (state == AppLifecycleState.resumed) {
      _bumpCheckInRefresh();
      unawaited(_refreshPeerState(force: true));
      _startPeerStateRefreshTimer();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      // No peer-state polling while the app is backgrounded; resume
      // restarts the timer and refreshes immediately (above).
      _stopPeerStateRefreshTimer();
    }
  }

  void _bumpCheckInRefresh() {
    _checkInRefreshSignal.value += 1;
  }

  void _listenToMessages() {
    _messageSubscription =
        _messages.watchMessages(widget.conversationId).listen(
              _onLiveSnapshot,
              onError: _onLiveError,
              cancelOnError: true,
            );
  }

  Future<void> _loadSessionStartedAt() async {
    try {
      final startedAt =
          await _messages.loadSessionStartedAt(widget.conversationId);
      if (!mounted || startedAt == null) return;
      setState(() => _sessionStartedAt = startedAt);
    } catch (_) {
      // No readable boundary: the conversation renders in full, which
      // is the pre-§5b behaviour for conversations that never ended.
    }
  }

  void _listenToSystemMessages() {
    _systemSubscription =
        _messages.watchSystemMessages(widget.conversationId).listen(
      (snapshot) {
        if (!mounted) return;
        setState(() {
          _systemDocs = snapshot.docs.toList(growable: false);
        });
      },
      onError: (_) {
        // System lines are additive: a failed read never takes the
        // text conversation down with it.
      },
      cancelOnError: false,
    );
  }

  void _onLiveSnapshot(QuerySnapshot<Map<String, dynamic>> snapshot) {
    if (!mounted) return;

    final hasPreviousSnapshot = _hasLiveSnapshot;
    final previousLastId = _liveDocs.isEmpty ? null : _liveDocs.last.id;
    final wasNearBottom = _scrollController.hasClients &&
        _scrollController.position.maxScrollExtent -
                _scrollController.position.pixels <=
            80;
    final newLiveDocs = snapshot.docs.toList(growable: false);
    final latest = newLiveDocs.isEmpty ? null : newLiveDocs.last;
    final latestSenderUid = latest?.data()['senderUid'] as String?;
    final followOwnSend = chatShouldFollowOwnSentMessage(
      awaitingOwnSend: _awaitingOwnSentMessage,
      currentUid: _currentUid,
      previousLastId: previousLastId,
      latestLastId: latest?.id,
      latestSenderUid: latestSenderUid,
    );
    if (followOwnSend) _awaitingOwnSentMessage = false;
    final followLatest = followOwnSend ||
        chatShouldFollowLatest(
          didInitialScroll: _didInitialScroll,
          wasNearBottom: wasNearBottom,
          previousLastId: previousLastId,
          latestLastId: latest?.id,
        );
    final evictedDocs = chatDocsEvictedFromLiveWindow(
      previousLive: _liveDocs,
      newLive: newLiveDocs,
      idOf: (doc) => doc.id,
      liveWindowSize: _liveWindowSize,
    );

    setState(() {
      for (final doc in evictedDocs) {
        _retainedDocsById[doc.id] = doc;
      }
      _liveDocs = newLiveDocs;
      _hasLiveSnapshot = true;
      _loadingLiveMessages = false;
      _liveMessagesError = null;
    });

    // This snapshot IS the recipient-side delivery event (§4.2): the
    // newest incoming message has reached this device, so ack delivery
    // for it. Read is acked separately, when the message is built into
    // the visible list (see _queueMarkRead).
    _ackDeliveredForLatestIncoming(newLiveDocs);

    // A new message from the other participant is the strongest
    // in-session signal that they may also have just checked in (H-4):
    // "I need space" is very often followed by a message. Refresh the
    // card, debounced, so the update does not wait for the member to
    // leave and re-enter the chat. A silent check-in with no message
    // still waits for the next resume or return — the card's "Updated"
    // cue says how fresh it is either way.
    if (chatPartnerMessageArrived(
          hasPreviousSnapshot: hasPreviousSnapshot,
          previousLastId: previousLastId,
          latestLastId: latest?.id,
          latestSenderUid: latestSenderUid,
          otherUid: widget.otherUid,
        ) &&
        _partnerMessageCheckInRefresh.tryTrigger(DateTime.now())) {
      _bumpCheckInRefresh();
    }
    if (chatPartnerMessageArrived(
      hasPreviousSnapshot: hasPreviousSnapshot,
      previousLastId: previousLastId,
      latestLastId: latest?.id,
      latestSenderUid: latestSenderUid,
      otherUid: widget.otherUid,
    )) {
      // The partner just acted; their presence and their receipt markers
      // for my messages may have moved. Throttled inside.
      unawaited(_refreshPeerState());
    }

    if (followOwnSend) {
      _followOwnSentMessageThroughViewportChanges();
    } else if (followLatest) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients) return;
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      });
    }

    if (!_didInitialScroll &&
        !_initialScrollScheduled &&
        newLiveDocs.isNotEmpty) {
      _initialScrollScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _initialScrollScheduled = false;
        if (!mounted || !_scrollController.hasClients) return;
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
        _didInitialScroll = true;
      });
    }
  }

  /// Keep the member's just-sent message pinned to the bottom while the
  /// viewport settles. A single jump is not enough: the keyboard may
  /// still be animating when the send snapshot arrives, and each later
  /// inset change grows the scroll extent behind the composer. Re-jump
  /// every frame until [OwnSentMessageFollowTracker] reports the extent
  /// stable, and keep guarding afterwards for late extent changes; a
  /// member drag cancels the follow immediately.
  void _followOwnSentMessageThroughViewportChanges() {
    final tracker = OwnSentMessageFollowTracker();
    _ownSentFollow = tracker;

    void step() {
      if (!mounted || !identical(_ownSentFollow, tracker)) return;
      if (!tracker.isActive) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !identical(_ownSentFollow, tracker)) return;
        if (!_scrollController.hasClients) {
          step();
          return;
        }
        final position = _scrollController.position;
        final guardedExtent = tracker.guardedExtent;
        if (guardedExtent != null &&
            position.maxScrollExtent == guardedExtent &&
            position.pixels < guardedExtent - 4) {
          // While guarding, the extent is stable and every frame is
          // pinned, so sitting short of the settled extent means the
          // member scrolled away without a drag notification (for
          // example a fling). Stop instead of snapping the list back.
          tracker.cancel();
          return;
        }
        _scrollController.jumpTo(position.maxScrollExtent);
        if (tracker.observeFrame(position.maxScrollExtent)) step();
      });
    }

    step();
  }

  void _onLiveError(Object error) {
    if (!mounted) return;
    setState(() {
      _loadingLiveMessages = false;
      _liveMessagesError = error;
    });
  }

  Future<void> _retryMessages() async {
    if (!mounted || _loadingLiveMessages) return;
    setState(() {
      _loadingLiveMessages = true;
      _liveMessagesError = null;
    });

    final previousSubscription = _messageSubscription;
    _messageSubscription = null;
    if (previousSubscription != null) {
      await previousSubscription.cancel();
    }
    if (!mounted) return;
    _listenToMessages();
  }

  List<QueryDocumentSnapshot<Map<String, dynamic>>> get _visibleDocs {
    final merged = mergeChatDocs<QueryDocumentSnapshot<Map<String, dynamic>>>(
      retained: _retainedDocsById.values,
      live: [..._liveDocs, ..._systemDocs],
      idOf: (doc) => doc.id,
      createdAtOf: (doc) => doc.data()['createdAt'] as Timestamp?,
    );
    return filterChatDocsToSession(
      docs: merged,
      sessionStartedAt: _sessionStartedAt,
      createdAtOf: (doc) => doc.data()['createdAt'] as Timestamp?,
    );
  }

  void _onScroll() {
    if (!_didInitialScroll || !_scrollController.hasClients) return;
    if (_loadingHistory || !_hasMoreHistory || _historyError) return;
    if (_liveMessagesError != null) return;
    if (_scrollController.position.pixels <= _historyLoadThreshold) {
      unawaited(_loadOlderHistory());
    }
  }

  Future<void> _loadOlderHistory() async {
    if (_loadingHistory || !_hasMoreHistory || _liveMessagesError != null) {
      return;
    }

    final docs = _visibleDocs;
    if (docs.isEmpty) return;
    final cursor = docs.first;
    if (cursor.data()['createdAt'] is! Timestamp) return;

    setState(() {
      _loadingHistory = true;
      _historyError = false;
    });

    try {
      final snapshot = await _messages.loadOlderMessages(
        conversationId: widget.conversationId,
        before: cursor,
        limit: _historyPageSize,
      );
      if (!mounted) return;

      final hadScrollPosition = _scrollController.hasClients;
      final oldPixels =
          hadScrollPosition ? _scrollController.position.pixels : 0.0;
      final oldMaxExtent =
          hadScrollPosition ? _scrollController.position.maxScrollExtent : 0.0;
      final pageDocs = snapshot.docs.toList(growable: false);
      final liveIds = _liveDocs.map((doc) => doc.id).toSet();

      setState(() {
        for (final doc in pageDocs) {
          if (!liveIds.contains(doc.id)) {
            _retainedDocsById[doc.id] = doc;
          }
        }
        if (pageDocs.length < _historyPageSize) {
          _hasMoreHistory = false;
        }
        _loadingHistory = false;
      });

      if (hadScrollPosition) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scrollController.hasClients) return;
          final newMaxExtent = _scrollController.position.maxScrollExtent;
          final addedExtent = newMaxExtent - oldMaxExtent;
          final target =
              (oldPixels + addedExtent).clamp(0.0, newMaxExtent).toDouble();
          _scrollController.jumpTo(target);
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingHistory = false;
        _historyError = true;
      });
    }
  }

  /// Read ack for an incoming message that has been built into the
  /// visible list — the recipient is looking at the conversation with
  /// this message in it. The ack goes to the trusted callable, which
  /// records the marker in the functions-only receipts collection; the
  /// sender can only ever see it through the §4.3 reciprocal projection.
  void _queueMarkRead(String messageId) {
    if (!_readUpdatesInFlight.add(messageId)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        await _ackReceipt(messageId, 'read');
      } finally {
        _readUpdatesInFlight.remove(messageId);
      }
    });
  }

  Future<void> _openSharedMoments() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SharedMomentsScreen(
          conversationId: widget.conversationId,
          otherDisplayName: widget.otherDisplayName,
        ),
      ),
    );
    if (!mounted) return;
    // Returning to the chat is a check-in freshness trigger (H-4).
    _bumpCheckInRefresh();
  }

  Future<void> _openSharedPlans() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SharedPlansScreen(
          conversationId: widget.conversationId,
          otherDisplayName: widget.otherDisplayName,
        ),
      ),
    );
    if (!mounted) return;
    // Returning to the chat is a check-in freshness trigger (H-4).
    _bumpCheckInRefresh();
  }

  Future<void> _saveMessageAsMoment(String messageId) async {
    final note = TextEditingController();
    final submitted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Save to Shared Moments?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'This saves a reference to the message, not a copy of its text. If the original message becomes unavailable, its text is not preserved here.',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: note,
                minLines: 2,
                maxLines: 4,
                maxLength: 1200,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Add a note (optional)',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Save message'),
          ),
        ],
      ),
    );
    final noteText = note.text.trim();
    note.dispose();
    if (submitted != true || !_momentSavesInFlight.add(messageId)) return;

    try {
      await _sharedMoments.saveMessage(
        conversationId: widget.conversationId,
        sourceMessageId: messageId,
        note: noteText,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Saved to Shared Moments.')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Shared Moments are not available to save yet.'),
          ),
        );
      }
    } finally {
      _momentSavesInFlight.remove(messageId);
    }
  }

  Future<void> _confirmUnsendMessage(String messageId) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Unsend this message?'),
        content: const Text(
          'The message will be removed for everyone. '
          'A "Message removed" marker will remain.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Unsend'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      await _messages.unsendMessage(messageId);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Could not unsend this message right now.')),
      );
    }
  }

  Future<void> _showMessageActions({
    required String messageId,
    required bool isMine,
  }) async {
    if (_reporting) return;
    if (!FeatureFlags.sharedMomentsEnabled) {
      if (isMine) {
        await _confirmUnsendMessage(messageId);
      } else {
        await _report(messageId: messageId);
      }
      return;
    }

    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                key: const Key('message-action-save-moment'),
                leading: const Icon(Icons.bookmark_add_outlined),
                title: const Text('Save to Shared Moments'),
                subtitle: const Text('Keep a reference to this message.'),
                onTap: () => Navigator.pop(context, 'save'),
              ),
              if (isMine)
                ListTile(
                  key: const Key('message-action-unsend'),
                  leading: const Icon(Icons.delete_outline_rounded),
                  title: const Text('Unsend message'),
                  subtitle: const Text('Remove it for everyone.'),
                  onTap: () => Navigator.pop(context, 'unsend'),
                ),
              if (!isMine)
                ListTile(
                  key: const Key('message-action-report'),
                  leading: const Icon(Icons.flag_outlined),
                  title: const Text('Report message'),
                  onTap: () => Navigator.pop(context, 'report'),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'save') {
      await _saveMessageAsMoment(messageId);
    }
    if (action == 'unsend') {
      await _confirmUnsendMessage(messageId);
    }
    if (action == 'report') {
      await _report(messageId: messageId);
    }
  }

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    // Set this before awaiting the backend; Firestore may deliver our
    // message before sendMessage() resolves.
    _awaitingOwnSentMessage = true;
    _controller.clear();
    try {
      final injectedSend = widget.sendAction;
      if (injectedSend != null) {
        await injectedSend(
          conversationId: widget.conversationId,
          text: text,
        );
      } else {
        await _messages.sendMessage(
          conversationId: widget.conversationId,
          text: text,
        );
      }
      // The server accepted the message: refresh the projection so the
      // status line tracks this message (at "Sent" until the recipient's
      // side confirms more).
      unawaited(_refreshPeerState(force: true));
    } on UgcPolicyViolation catch (error) {
      _awaitingOwnSentMessage = false;
      // Keep rejected text editable so the member can remove the prohibited
      // content rather than losing their draft. Reports are a separate path and
      // are intentionally not passed through this posting filter.
      if (mounted && _controller.text.isEmpty) {
        _controller.text = text;
        _controller.selection = TextSelection.collapsed(offset: text.length);
      }
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.userMessage)));
      }
    } catch (_) {
      _awaitingOwnSentMessage = false;
      // Do not make a transient network/backend error eat the user's draft.
      // If they already started typing a new message while this request was in
      // flight, leave that newer text alone instead of overwriting it.
      if (mounted && _controller.text.isEmpty) {
        _controller.text = text;
        _controller.selection = TextSelection.collapsed(offset: text.length);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Message failed to send. Your text was kept so you can retry.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _endConnection() async {
    if (_endingConnection) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('End connection with ${widget.otherDisplayName}?'),
        content: const Text(
          'This closes the conversation and ends the current connection. '
          'Private media access between you will also be revoked. '
          'Ending a connection does not block the person.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep connection'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('End connection'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() {
      _endingConnection = true;
    });

    try {
      final injectedEnd = widget.endConnectionAction;
      if (injectedEnd != null) {
        await injectedEnd(widget.otherUid);
      } else {
        await _connections.endConnection(widget.otherUid);
      }
      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not end this connection right now.'),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _endingConnection = false;
        });
      }
    }
  }

  Future<void> _block() async {
    if (_blocking) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Block ${widget.otherDisplayName}?'),
        content: const Text(
          'They will no longer be able to interact with you through Polycircle. You can manage blocks later.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Block'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _blocking = true);
    try {
      final injectedBlock = widget.blockAction;
      if (injectedBlock != null) {
        await injectedBlock(widget.otherUid);
      } else {
        await _safety.blockUser(widget.otherUid);
      }
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not block this user right now.')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _blocking = false);
      }
    }
  }

  Future<void> _report({String? messageId}) async {
    if (_reporting) return;

    setState(() => _reporting = true);
    try {
      await showChatReportFlow(
        context: context,
        reportedUid: widget.otherUid,
        otherDisplayName: widget.otherDisplayName,
        conversationId: widget.conversationId,
        messageId: messageId,
        reportUser: ({
          required String reportedUid,
          required String reason,
          required String details,
          required String contentType,
          String? contentId,
          String? conversationId,
        }) {
          final injectedReport = widget.reportAction;
          if (injectedReport != null) {
            return injectedReport(
              reportedUid: reportedUid,
              reason: reason,
              details: details,
              contentType: contentType,
              contentId: contentId,
              conversationId: conversationId,
            );
          }
          return _safety.reportUser(
            reportedUid: reportedUid,
            reason: reason,
            details: details,
            contentType: contentType,
            contentId: contentId,
            conversationId: conversationId,
          );
        },
      );
    } finally {
      if (mounted) {
        setState(() => _reporting = false);
      }
    }
  }

  String _formatMessageTime(Object? rawTimestamp) {
    if (rawTimestamp is! Timestamp) return '';
    final value = rawTimestamp.toDate().toLocal();
    final hour = value.hour == 0
        ? 12
        : value.hour > 12
            ? value.hour - 12
            : value.hour;
    final minute = value.minute.toString().padLeft(2, '0');
    final period = value.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $period';
  }

  Widget _buildMessageContent(String uid) {
    if (_loadingLiveMessages) {
      return const _ChatLoadingState();
    }
    if (_liveMessagesError != null) {
      return _ChatStateView(
        icon: Icons.cloud_off_outlined,
        title: 'Could not load messages',
        message:
            'Your conversation is still here. Check your connection and try again.',
        action: FilledButton.tonalIcon(
          onPressed: _retryMessages,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('Try again'),
        ),
      );
    }

    final docs = _visibleDocs;
    if (docs.isEmpty) {
      return const _ChatStateView(
        icon: Icons.waving_hand_outlined,
        title: 'Start your conversation',
        message:
            'Start with something genuine. Your connection does not have to fit a traditional script.',
      );
    }

    // The §4.2 status line belongs to the latest sent message only —
    // one uniform treatment, under that message, nowhere else.
    String? latestOwnMessageId;
    for (final doc in docs.reversed) {
      final data = doc.data();
      if (data['senderUid'] == uid && data['isDeleted'] != true) {
        latestOwnMessageId = doc.id;
        break;
      }
    }

    final showHistoryStatus = _loadingHistory || _historyError;
    return ListView.builder(
      controller: _scrollController,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.sm,
      ),
      itemCount: docs.length + (showHistoryStatus ? 1 : 0),
      itemBuilder: (context, index) {
        if (showHistoryStatus && index == 0) {
          return _HistoryStatusRow(
            loading: _loadingHistory,
            onRetry: () => unawaited(_loadOlderHistory()),
          );
        }

        final docIndex = showHistoryStatus ? index - 1 : index;
        final doc = docs[docIndex];
        final data = doc.data();
        if (isSystemMessageData(data)) {
          return ChatSystemLine(text: data['text'] as String? ?? '');
        }
        final senderUid = data['senderUid'] as String? ?? '';
        final isMine = senderUid == uid;
        final isDeleted = data['isDeleted'] == true;
        final text =
            isDeleted ? 'Message removed' : (data['text'] as String? ?? '');
        if (!isMine && !isDeleted) {
          _queueMarkRead(doc.id);
        }
        final canLongPress = !isDeleted;
        final bubble = _MessageBubble(
          text: text,
          timestamp: _formatMessageTime(data['createdAt']),
          isMine: isMine,
          isDeleted: isDeleted,
          onLongPress: canLongPress
              ? () => _showMessageActions(
                    messageId: doc.id,
                    isMine: isMine,
                  )
              : null,
        );
        if (doc.id != latestOwnMessageId) return bubble;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            bubble,
            Padding(
              padding: const EdgeInsets.only(right: AppSpacing.xs),
              child: Text(
                _latestSentStatusLabel(doc.id),
                key: const Key('latest-sent-message-status'),
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: PolycircleColors.of(context).textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// The §4.2 status word for the latest sent message. The floor is
  /// "Sent": the message is in the server-delivered snapshot, so the
  /// server accepted it. "Delivered" and "Read" appear only when the
  /// backend projection — built from the recipient's own confirmations
  /// under the §4.3 reciprocal matrix — says exactly that for this
  /// message. The client never upgrades the word on its own.
  String _latestSentStatusLabel(String messageId) {
    final projected = _peerState.latestSentMessageId == messageId
        ? _peerState.latestSentState
        : null;
    return latestSentStatusWord(projected);
  }

  @override
  Widget build(BuildContext context) {
    final uid = _currentUid;
    if (uid == null) {
      return const Scaffold(
        body: _ChatStateView(
          icon: Icons.lock_outline_rounded,
          title: 'Sign in to chat',
          message: 'Your conversations are available after you sign in.',
        ),
      );
    }

    final semantic = PolycircleColors.of(context);
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: ConversationSpaceHeader(
          otherDisplayName: widget.otherDisplayName,
          peerActiveNow: _peerState.peerActiveNow,
        ),
        actions: [
          if (FeatureFlags.sharedMomentsEnabled)
            IconButton(
              key: const Key('conversation-shared-moments'),
              onPressed: _openSharedMoments,
              tooltip: 'Shared moments',
              icon: const Icon(Icons.bookmark_outline_rounded),
            ),
          if (FeatureFlags.sharedPlansEnabled)
            IconButton(
              key: const Key('conversation-shared-plans'),
              onPressed: _openSharedPlans,
              tooltip: 'Plans',
              icon: const Icon(Icons.event_outlined),
            ),
          PopupMenuButton<String>(
            enabled: !_reporting && !_endingConnection && !_blocking,
            tooltip: 'Conversation safety options',
            onSelected: (value) {
              if (value == 'end') _endConnection();
              if (value == 'report') _report();
              if (value == 'block') _block();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'end',
                child: Text('End connection'),
              ),
              PopupMenuItem(
                value: 'report',
                child: Text('Report person'),
              ),
              PopupMenuItem(value: 'block', child: Text('Block')),
            ],
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // The conversation's floor is guaranteed FIRST (H-5). The
            // old flat reserve held back one 240 slice for the composer
            // AND the entire conversation together, so the
            // always-expanded card took everything else and the list
            // kept ~170px — about two message bubbles, and fewer with
            // the keyboard open — against the product rule that the
            // majority of the viewport belongs to the conversation.
            // Now the card receives only what remains after the
            // composer's allowance (76) and a conversation floor of at
            // least 240px — 40% of the body on tall viewports — are
            // reserved. The cap never drops below 120: the card
            // renders collapsed by default, and squeezing its one-line
            // summary out of reach would hide the feature entirely, so
            // on very short bodies the floor yields before the card
            // does. The expanded card scrolls internally past the cap;
            // on tall viewports the cap sits above its natural height,
            // so the layout there is unchanged.
            final conversationFloor = math.max(
              240.0,
              constraints.maxHeight * 0.40,
            );
            final cardMaxHeight = math.max(
              120.0,
              constraints.maxHeight - 76 - conversationFloor,
            );
            return Column(
              children: [
                if (FeatureFlags.checkInEnabled)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: cardMaxHeight),
                    child: SingleChildScrollView(
                      child: CheckInCard(
                        actions: _checkInActions,
                        otherDisplayName: widget.otherDisplayName,
                        otherUid: widget.otherUid,
                        refreshListenable: _checkInRefreshSignal,
                      ),
                    ),
                  ),
                Expanded(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Theme.of(context).scaffoldBackgroundColor,
                      border: Border(
                        top: BorderSide(color: semantic.border),
                      ),
                    ),
                    child: NotificationListener<ScrollStartNotification>(
                      onNotification: (notification) {
                        // Member-driven scrolls carry drag details; the
                        // programmatic follow jumps do not and must not
                        // cancel themselves.
                        if (notification.dragDetails != null) {
                          _ownSentFollow?.cancel();
                        }
                        return false;
                      },
                      child: _buildMessageContent(uid),
                    ),
                  ),
                ),
                _MessageComposer(
                  controller: _controller,
                  sending: _sending,
                  onSend: _send,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _HistoryStatusRow extends StatelessWidget {
  const _HistoryStatusRow({
    required this.loading,
    required this.onRetry,
  });

  final bool loading;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final semantic = PolycircleColors.of(context);
    if (loading) {
      return Semantics(
        label: 'Loading earlier messages',
        child: Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: AppSpacing.xs),
              Text(
                'Loading earlier messages…',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: semantic.textSecondary,
                    ),
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        children: [
          Icon(
            Icons.error_outline_rounded,
            size: 20,
            color: semantic.textSecondary,
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              'Couldn’t load earlier messages.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: semantic.textSecondary,
                  ),
            ),
          ),
          TextButton(
            onPressed: onRetry,
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.text,
    required this.timestamp,
    required this.isMine,
    required this.isDeleted,
    this.onLongPress,
  });

  final String text;
  final String timestamp;
  final bool isMine;
  final bool isDeleted;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = PolycircleColors.of(context);
    final background = isMine ? scheme.primary : semantic.surfaceRaised;
    final foreground = isMine ? scheme.onPrimary : semantic.textPrimary;
    final metadataColor = isMine
        ? scheme.onPrimary.withValues(alpha: 0.84)
        : semantic.textSecondary;
    final border = isMine ? Colors.transparent : semantic.border;

    // No per-message status in the bubble (Cycle 4 §4.2): the single
    // status line lives under the latest sent message only, rendered by
    // the list from the server projection.
    final semanticsParts = <String>[
      isMine ? 'You' : 'Received message',
      text,
      if (timestamp.isNotEmpty) timestamp,
    ];

    return Semantics(
      label: semanticsParts.join(', '),
      button: onLongPress != null,
      hint: onLongPress == null ? null : 'Long press for message actions',
      child: Align(
        alignment: isMine ? Alignment.centerRight : Alignment.centerLeft,
        child: GestureDetector(
          onLongPress: onLongPress,
          behavior: HitTestBehavior.opaque,
          child: Container(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * 0.82,
              minHeight: AppTheme.minimumTapTarget,
            ),
            margin: EdgeInsets.only(
              bottom: AppSpacing.xs,
              left: isMine ? AppSpacing.xxxl : 0,
              right: isMine ? 0 : AppSpacing.xxxl,
            ),
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.sm,
              AppSpacing.sm,
              AppSpacing.xs,
            ),
            decoration: BoxDecoration(
              color: background,
              border: Border.all(color: border),
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(AppRadius.lg),
                topRight: const Radius.circular(AppRadius.lg),
                bottomLeft: Radius.circular(isMine ? AppRadius.lg : 6),
                bottomRight: Radius.circular(isMine ? 6 : AppRadius.lg),
              ),
              boxShadow: isMine
                  ? null
                  : [
                      BoxShadow(
                        color: semantic.shadow,
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  text,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: foreground,
                    fontStyle: isDeleted ? FontStyle.italic : FontStyle.normal,
                    height: 1.35,
                  ),
                ),
                if (timestamp.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    timestamp,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: metadataColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MessageComposer extends StatelessWidget {
  const _MessageComposer({
    required this.controller,
    required this.sending,
    required this.onSend,
  });

  final TextEditingController controller;
  final bool sending;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final semantic = PolycircleColors.of(context);
    return Material(
      color: semantic.surface,
      child: Container(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: semantic.border)),
        ),
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.sm,
          AppSpacing.xs,
          AppSpacing.sm,
          AppSpacing.sm,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                key: const Key('conversation-message-composer'),
                controller: controller,
                minLines: 1,
                maxLines: 5,
                maxLength: 2000,
                textInputAction: TextInputAction.newline,
                decoration: const InputDecoration(
                  hintText: 'Message…',
                  counterText: '',
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: controller,
              builder: (context, value, _) {
                final canSend = !sending && value.text.trim().isNotEmpty;
                return SizedBox.square(
                  dimension: AppTheme.minimumTapTarget,
                  child: IconButton.filled(
                    onPressed: canSend ? onSend : null,
                    style: IconButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.primary,
                      foregroundColor: Theme.of(context).colorScheme.onPrimary,
                      disabledBackgroundColor:
                          Theme.of(context).colorScheme.surfaceContainerHighest,
                      disabledForegroundColor:
                          Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    icon: sending
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.send_rounded),
                    tooltip: 'Send message',
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _ChatLoadingState extends StatelessWidget {
  const _ChatLoadingState();

  @override
  Widget build(BuildContext context) {
    final semantic = PolycircleColors.of(context);
    return Semantics(
      label: 'Loading messages',
      child: ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.all(AppSpacing.md),
        children: [
          _LoadingBubble(
            alignment: Alignment.centerLeft,
            width: 190,
            color: semantic.surfaceRaised,
          ),
          const SizedBox(height: AppSpacing.sm),
          _LoadingBubble(
            alignment: Alignment.centerRight,
            width: 230,
            color:
                Theme.of(context).colorScheme.primary.withValues(alpha: 0.18),
          ),
          const SizedBox(height: AppSpacing.sm),
          _LoadingBubble(
            alignment: Alignment.centerLeft,
            width: 150,
            color: semantic.surfaceRaised,
          ),
          const SizedBox(height: AppSpacing.xl),
          const Center(child: CircularProgressIndicator()),
        ],
      ),
    );
  }
}

class _LoadingBubble extends StatelessWidget {
  const _LoadingBubble({
    required this.alignment,
    required this.width,
    required this.color,
  });

  final Alignment alignment;
  final double width;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: alignment,
      child: Container(
        width: width,
        height: 58,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
      ),
    );
  }
}

class _ChatStateView extends StatelessWidget {
  const _ChatStateView({
    required this.icon,
    required this.title,
    required this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = PolycircleColors.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(AppRadius.xl),
              ),
              alignment: Alignment.center,
              child: Icon(
                icon,
                size: 34,
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleLarge?.copyWith(
                color: semantic.textPrimary,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Text(
                message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: semantic.textSecondary,
                ),
              ),
            ),
            if (action != null) ...[
              const SizedBox(height: AppSpacing.lg),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}
