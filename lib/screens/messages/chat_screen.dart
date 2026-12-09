import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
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
import '../../widgets/sky_app_bar.dart';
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
      (left, right) =>
          _compareChatItems(left, right, idOf: idOf, createdAtOf: createdAtOf),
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

/// Resolution state of the conversation's session boundary (§5b.5).
/// The boundary read is independent of the message streams, so a
/// snapshot can arrive before it completes — and it can fail. Neither
/// case may be treated as "no boundary": [unresolved] and [failed]
/// both keep history hidden until a read succeeds.
enum ChatSessionBoundaryState { unresolved, resolved, failed }

/// Whether message history may render (and read receipts may be
/// queued for it) given the boundary state. When no boundary read is
/// required (widget-test seam with the stream disabled and no loader
/// injected) history is always visible; otherwise only a successfully
/// resolved boundary opens the gate — fail closed on [ChatSessionBoundaryState.failed].
@visibleForTesting
bool chatSessionHistoryVisible({
  required bool boundaryRequired,
  required ChatSessionBoundaryState state,
}) {
  return !boundaryRequired || state == ChatSessionBoundaryState.resolved;
}

/// The docs the chat may actually present: nothing at all while the
/// session boundary is unresolved or failed (a snapshot that arrived
/// early must not leak the previous session, even briefly), otherwise
/// the session-filtered docs.
@visibleForTesting
List<T> visibleChatDocsForSession<T>({
  required List<T> docs,
  required bool boundaryRequired,
  required ChatSessionBoundaryState state,
  required Timestamp? sessionStartedAt,
  required Timestamp? Function(T item) createdAtOf,
}) {
  if (!chatSessionHistoryVisible(
    boundaryRequired: boundaryRequired,
    state: state,
  )) {
    return <T>[];
  }
  return filterChatDocsToSession(
    docs: docs,
    sessionStartedAt: sessionStartedAt,
    createdAtOf: createdAtOf,
  );
}

/// The text-history pagination cursor: the earliest TEXT document in
/// the visible timeline. System lines are loaded separately from the
/// text stream and sort by their own timestamp — the reconnection
/// line precedes the live text window whenever the current session
/// holds more messages than the window — so the merged timeline's
/// first document is NOT a valid cursor for the text query. Using it
/// would page text messages from before the system line and skip the
/// current-session messages outside the live window for good.
@visibleForTesting
T? chatTextPaginationCursor<T>({
  required List<T> docs,
  required bool Function(T item) isSystemOf,
}) {
  for (final doc in docs) {
    if (!isSystemOf(doc)) return doc;
  }
  return null;
}

/// Whether a fetched history page reaches back across the session
/// boundary: any page document older than [sessionStartedAt] means
/// the current session's history is exhausted, so pagination stops
/// instead of re-fetching filtered-out pre-session pages forever.
@visibleForTesting
bool chatHistoryPageCrossesSessionBoundary<T>({
  required Iterable<T> pageDocs,
  required Timestamp? sessionStartedAt,
  required Timestamp? Function(T item) createdAtOf,
}) {
  if (sessionStartedAt == null) return false;
  for (final doc in pageDocs) {
    final createdAt = createdAtOf(doc);
    if (createdAt != null &&
        createdAt.toDate().isBefore(sessionStartedAt.toDate())) {
      return true;
    }
  }
  return false;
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
          style: Theme.of(context)
              .textTheme
              .bodySmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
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
  final prefixLength = previousLive.indexWhere(
    (item) => idOf(item) == firstNewId,
  );
  final newIds = newLive.map(idOf).toSet();
  if (prefixLength < 0) {
    // A resumed bounded listener can advance by more than one full window.
    // Retain the prior window only when the replacement is full and has no
    // overlap at all; overlapping removals remain ambiguous and fail closed.
    final previousIds = previousLive.map(idOf).toSet();
    final newContainsPrevious = newLive.any(
      (item) => previousIds.contains(idOf(item)),
    );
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

/// Bookkeeping for recipient-side read acks within one conversation
/// visit. A message whose read ack has landed never needs a second
/// one, however often its row is rebuilt, recycled, or scrolled past
/// again; a message whose ack failed keeps its claim released, so a
/// later visibility pass may retry it — when the row's gate is next
/// built, or when a still-mounted row leaves the viewport and
/// genuinely enters it again (its gate re-arms on exit after a
/// failure). Public only as a narrow test seam for the
/// read-truthfulness fix (observer audit, Dec 2026).
@visibleForTesting
class ReadAckLedger {
  final Set<String> _inFlight = <String>{};
  final Set<String> _acked = <String>{};

  /// Claims the ack for [messageId]: true only for a claim that is
  /// neither already acked nor already in flight.
  bool tryClaim(String messageId) {
    if (_acked.contains(messageId)) return false;
    return _inFlight.add(messageId);
  }

  /// Settles a claimed ack. Success is remembered for the rest of
  /// the visit; failure releases the claim for a later retry.
  void settle(String messageId, {required bool success}) {
    _inFlight.remove(messageId);
    if (success) _acked.add(messageId);
  }

  bool isAcked(String messageId) => _acked.contains(messageId);

  bool isInFlight(String messageId) => _inFlight.contains(messageId);
}

/// Whether a failed peer-state read is a confirmed authorization
/// change — the ONLY failure that may clear the cached §4 projection.
///
/// §4.4 requires blocked people to be absent from caches too: when
/// the server answers a read with permission-denied (the peer blocked
/// this member, or this member's own access ended), stale presence
/// and an elevated status word must come down at once. Every other
/// failure — a network blip, a throttled or unavailable callable —
/// is transient: the last good projection stays until the next
/// bounded refresh, because wiping truthful state on a blip would
/// flicker "Active now" and drop a verified "Read" back to "Sent"
/// for no reason.
///
/// Production failures arrive as [FirebaseFunctionsException]s, whose
/// code is the signal; the string forms are accepted too, so wrapped
/// errors and test doubles carrying the same codes classify alike.
@visibleForTesting
bool peerStateFailureClearsProjection(Object error) {
  if (error is FirebaseFunctionsException) {
    return error.code == 'permission-denied' || error.code == 'unauthenticated';
  }
  final text = error.toString().toLowerCase();
  return text.contains('permission-denied') ||
      text.contains('permission_denied') ||
      text.contains('unauthenticated');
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
    builder: (context) => AppTheme.darkModal(StatefulBuilder(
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
    )),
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
        const SnackBar(content: Text('Could not submit the report right now.')),
      );
    }
  }
}

/// Gates one incoming message row's read ack on the row being
/// genuinely seen.
///
/// A list builder builds rows OUTSIDE the visible viewport (its
/// cache extent), so "the row was built" must never be treated as
/// "the recipient saw the message": the §4.2 honesty rule binds what
/// the client reports exactly as much as what the server projects.
/// This gate wraps one incoming message row and calls
/// [onBecameVisible] — the first time the row's frame
/// actually intersects the scroll viewport while this screen's route
/// is the foreground route of a resumed app. A sheet or dialog over
/// the chat, a pushed route, or a backgrounded app all hold the ack
/// back; when the cover lifts, the route-status rebuild re-checks.
///
/// The callback reports whether the ack landed. A failed ack does
/// not latch the gate for good: once the row has genuinely left the
/// viewport, the gate re-arms, and the row's next genuine entry
/// retries — at most one attempt per entry, so a row resting on
/// screen never spins retries against a failing backend.
///
/// Public only as a narrow regression-test seam: the observer-shaped
/// control tests (a built-but-offscreen row acks nothing; a row
/// scrolled into view acks once) drive this widget directly.
class MessageReadVisibilityGate extends StatefulWidget {
  const MessageReadVisibilityGate({
    super.key,
    required this.onBecameVisible,
    required this.child,
  });

  /// Called when the row becomes genuinely visible. The returned
  /// future reports whether the ack landed: false re-arms the gate
  /// for the row's next entry after it leaves the viewport.
  final Future<bool> Function() onBecameVisible;

  final Widget child;

  @override
  State<MessageReadVisibilityGate> createState() =>
      _MessageReadVisibilityGateState();
}

class _MessageReadVisibilityGateState extends State<MessageReadVisibilityGate>
    with WidgetsBindingObserver {
  ModalRoute<dynamic>? _route;
  ScrollableState? _scrollable;
  ScrollPosition? _scrollPosition;
  bool _reported = false;
  bool _ackFailed = false;
  bool _checkScheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // ModalRoute.of and Scrollable.maybeOf are dependency reads,
    // legal here; the cached objects then answer live (isCurrent,
    // the viewport's render box) at any later moment, including
    // from post-frame callbacks where dependency reads are not
    // allowed.
    _route = ModalRoute.of(context);
    _scrollable = Scrollable.maybeOf(context);
    final position = _scrollable?.position;
    if (!identical(position, _scrollPosition)) {
      _scrollPosition?.removeListener(_scheduleCheck);
      _scrollPosition = position;
      _scrollPosition?.addListener(_scheduleCheck);
    }
    _scheduleCheck();
  }

  @override
  void didUpdateWidget(MessageReadVisibilityGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    _scheduleCheck();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Returning to the foreground is a fresh chance to be seen.
    if (state == AppLifecycleState.resumed) _scheduleCheck();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollPosition?.removeListener(_scheduleCheck);
    super.dispose();
  }

  void _scheduleCheck() {
    // A failed ack keeps checks coming so the gate can observe the
    // row leaving the viewport (which re-arms it); a landed or
    // in-flight ack needs no further checks.
    if (_checkScheduled) return;
    if (_reported && !_ackFailed) return;
    _checkScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkScheduled = false;
      if (mounted && (!_reported || _ackFailed)) _checkVisibility();
    });
  }

  void _checkVisibility() {
    // A covered route is not being looked at: sheets, dialogs, and
    // pushed routes all leave this route not-current, and the ack
    // waits until the member is actually back on this screen.
    final route = _route;
    if (route != null && !route.isCurrent) return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
      return;
    }
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final scrollable = _scrollable;
    if (scrollable == null) return;
    final viewportBox = scrollable.context.findRenderObject();
    if (viewportBox is! RenderBox || !viewportBox.hasSize) return;
    final rowRect = box.localToGlobal(Offset.zero) & box.size;
    final viewportRect =
        viewportBox.localToGlobal(Offset.zero) & viewportBox.size;
    if (!rowRect.overlaps(viewportRect)) {
      // A failed ack re-arms only once the row has genuinely left
      // the viewport: the retry belongs to the row's next entry,
      // never to a row that merely stays on screen.
      if (_ackFailed) {
        _ackFailed = false;
        _reported = false;
      }
      return;
    }
    if (_reported) return;
    _reported = true;
    unawaited(() async {
      var succeeded = false;
      try {
        succeeded = await widget.onBecameVisible();
      } catch (_) {
        // A throwing ack is a failed ack: re-arm on exit below.
      }
      if (mounted && !succeeded) _ackFailed = true;
    }());
  }

  @override
  Widget build(BuildContext context) {
    // Depending on the route rebuilds this gate when a covering
    // route is pushed or popped, which re-runs the visibility check
    // for a row that was held back while covered.
    ModalRoute.of(context);
    _scheduleCheck();
    return widget.child;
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

/// Loads the conversation's session boundary (§5b.5). Production reads
/// it through [MessagingService.loadSessionStartedAt]; tests inject a
/// loader they control so the unresolved/failed states are reachable.
typedef ChatSessionBoundaryLoader = Future<Timestamp?> Function(
  String conversationId,
);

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
        receiptAck = null,
        sessionBoundaryLoader = null;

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
    this.sessionBoundaryLoader,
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

  /// Test seam for the §5b.5 session-boundary read; production builds
  /// read it through [MessagingService] instead.
  final ChatSessionBoundaryLoader? sessionBoundaryLoader;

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

  /// Read-ack claims for this visit: a message is acked read at
  /// most once, and only after its row has genuinely been seen (see
  /// [MessageReadVisibilityGate] and [_queueMarkRead]).
  final ReadAckLedger _readAckLedger = ReadAckLedger();

  /// This screen's route, cached in [didChangeDependencies].
  /// [ModalRoute.isCurrent] is a live property, so the cached route
  /// answers correctly at any moment; it is null only before the
  /// first dependency pass (initState), when the route is by
  /// construction the one being created.
  ModalRoute<dynamic>? _route;

  /// Whether the app is in the foreground, tracked from
  /// [didChangeAppLifecycleState]. Starts true: the screen cannot be
  /// created by a backgrounded app.
  bool _appInForeground = true;

  /// Cycle 4 §4 peer state, exactly as the backend projects it: whether
  /// the other participant may be shown as "Active now" to this viewer,
  /// and the state of this viewer's latest sent message. Starts empty —
  /// no presence, and the latest sent message reads "Sent" (the §4.2
  /// floor: the server accepted it) until a projection says more.
  ConversationPeerState _peerState = const ConversationPeerState();
  DateTime? _lastPeerStateFetch;
  Timer? _peerStateRefreshTimer;

  /// Polling hygiene for the §4 projection: fetches never overlap,
  /// and a result that lands after a newer fetch started is
  /// discarded rather than applied over fresher state.
  bool _peerStateFetchInFlight = false;
  int _peerStateFetchGeneration = 0;
  final Set<String> _deliveredAcksInFlight = {};
  final Set<String> _momentSavesInFlight = {};
  final Map<String, QueryDocumentSnapshot<Map<String, dynamic>>>
      _retainedDocsById = {};

  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _messageSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _systemSubscription;
  List<QueryDocumentSnapshot<Map<String, dynamic>>> _liveDocs = const [];
  List<QueryDocumentSnapshot<Map<String, dynamic>>> _systemDocs = const [];
  Timestamp? _sessionStartedAt;

  /// The §5b.5 boundary read's resolution state. Starts resolved only
  /// when no read is required or the boundary was injected; otherwise
  /// history stays gated (see [chatSessionHistoryVisible]) until
  /// [_resolveSessionBoundary] succeeds, and a failed read fails
  /// closed instead of leaving the previous session on screen.
  ChatSessionBoundaryState _sessionBoundaryState =
      ChatSessionBoundaryState.resolved;

  /// Latest live snapshot received while the boundary gate was closed.
  /// Buffered, never rendered or acked, and replayed through
  /// [_onLiveSnapshot] once the boundary resolves.
  QuerySnapshot<Map<String, dynamic>>? _pendingLiveSnapshot;

  /// Latest system-line docs received while the boundary gate was
  /// closed; applied once the boundary resolves.
  List<QueryDocumentSnapshot<Map<String, dynamic>>>? _pendingSystemDocs;

  /// Pagination cursor for TEXT history, tracked independently of the
  /// merged timeline: the earliest in-session text document loaded so
  /// far. The separately loaded system line is never the cursor (see
  /// [chatTextPaginationCursor]).
  QueryDocumentSnapshot<Map<String, dynamic>>? _textHistoryCursor;

  /// Whether a session-boundary read must complete before history may
  /// render: always in production (live stream), and in tests when a
  /// boundary loader is injected.
  bool get _boundaryRequired =>
      widget.sessionBoundaryLoader != null || !widget.disableMessageStream;

  bool get _historyVisible => chatSessionHistoryVisible(
        boundaryRequired: _boundaryRequired,
        state: _sessionBoundaryState,
      );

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
      if (widget.disableMessageStream && widget.sessionBoundaryLoader == null) {
        // Test seam with no streams and no boundary read: nothing can
        // arrive, so the gate starts open exactly as before.
        _loadingLiveMessages = false;
        _hasMoreHistory = false;
        _sessionBoundaryState = ChatSessionBoundaryState.resolved;
      } else {
        if (widget.disableMessageStream) {
          _hasMoreHistory = false;
        } else {
          _listenToMessages();
          _listenToSystemMessages();
        }
        if (widget.sessionStartedAt != null) {
          _sessionBoundaryState = ChatSessionBoundaryState.resolved;
        } else {
          // The listeners may deliver a snapshot before this read
          // completes; until it resolves, that snapshot is buffered
          // and no history renders (see _onLiveSnapshot).
          _sessionBoundaryState = ChatSessionBoundaryState.unresolved;
          unawaited(_resolveSessionBoundary());
        }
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

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  /// Whether this screen's route is the foreground route — not
  /// covered by a sheet, dialog, or pushed route, and not a stale
  /// route instance underneath another screen.
  bool get _isForegroundRoute => _route?.isCurrent ?? true;

  /// Whether peer state may be loaded at all in this configuration: an
  /// injected loader always may; the live service only when the message
  /// stream is live too (widget tests disable the stream precisely to
  /// keep Firebase out of the tree).
  bool get _peerStateEnabled =>
      widget.peerStateLoader != null || !widget.disableMessageStream;

  /// Reloads the §4 projection. Throttled: presence and receipt state
  /// change on human timescales, and the callable is rate-limited
  /// server-side, so refresh triggers are bounded by construction.
  ///
  /// Polling hygiene (observer audit, Dec 2026): a refresh runs only
  /// while this chat is the foreground route of a foregrounded app —
  /// a covered or backgrounded chat has no one looking at its
  /// presence or status line, and its reads are wasted. Fetches never
  /// overlap, and a result that lands after a newer fetch started is
  /// discarded rather than applied over fresher state. A failed read
  /// clears the cached projection ONLY on a confirmed authorization
  /// change ([peerStateFailureClearsProjection]); a transient failure
  /// keeps the last good projection until the next bounded refresh.
  Future<void> _refreshPeerState({bool force = false}) async {
    if (!_peerStateEnabled || _currentUid == null) return;
    if (!_appInForeground || !_isForegroundRoute) return;
    if (_peerStateFetchInFlight) return;
    final now = DateTime.now();
    final last = _lastPeerStateFetch;
    if (!force && last != null && now.difference(last).inSeconds < 10) {
      return;
    }
    _lastPeerStateFetch = now;
    _peerStateFetchInFlight = true;
    final generation = ++_peerStateFetchGeneration;
    try {
      final injected = widget.peerStateLoader;
      final state = injected != null
          ? await injected(widget.conversationId)
          : await _messageState.loadConversationPeerState(
              widget.conversationId,
            );
      if (!mounted || generation != _peerStateFetchGeneration) return;
      setState(() => _peerState = state);
    } catch (error) {
      if (!mounted || generation != _peerStateFetchGeneration) return;
      if (peerStateFailureClearsProjection(error)) {
        // A confirmed authorization change (§4.4): the server now
        // refuses this member the peer projection — for example the
        // peer blocking this member, which the callable answers with
        // permission-denied. The reset is load-bearing, not cosmetic:
        // an earlier successful projection in this session may have
        // shown presence or an elevated status, and it must not
        // leave that stale state rendered or cached. Blocked people
        // are absent from caches too.
        setState(() => _peerState = const ConversationPeerState());
      }
      // Any other failure is transient: keep the last good
      // projection. It is re-read on the next bounded refresh, and
      // presence and the status word stay truthful in the meantime.
      // Never block the chat either way.
    } finally {
      _peerStateFetchInFlight = false;
    }
  }

  /// Sends one receipt ack and returns whether it landed. Callers
  /// that must never repeat a successful ack (read — see
  /// [ReadAckLedger]) settle their bookkeeping from this; a
  /// transient failure is safe to retry on a later pass and never
  /// blocks rendering.
  Future<bool> _ackReceipt(String messageId, String kind) async {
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
      return true;
    } catch (_) {
      // The marker simply stays where it was.
      return false;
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
      unawaited(
        _ackReceipt(doc.id, 'delivered').whenComplete(() {
          _deliveredAcksInFlight.remove(doc.id);
        }),
      );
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
      _appInForeground = true;
      unawaited(_refreshPeerState(force: true));
      _startPeerStateRefreshTimer();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _appInForeground = false;
      // No peer-state polling while the app is backgrounded; resume
      // restarts the timer and refreshes immediately (above).
      _stopPeerStateRefreshTimer();
    }
  }

  void _bumpCheckInRefresh() {
    _checkInRefreshSignal.value += 1;
  }

  void _listenToMessages() {
    _messageSubscription = _messages
        .watchMessages(widget.conversationId)
        .listen(_onLiveSnapshot, onError: _onLiveError, cancelOnError: true);
  }

  /// Resolves the §5b.5 session boundary. A null result is a
  /// successful read too: the conversation has no boundary and its
  /// whole history is the current session. Only after this succeeds
  /// may buffered snapshots render. On failure the screen fails
  /// closed: subscriptions stop, anything already buffered or shown
  /// is dropped, and the previous session never stays visible.
  Future<void> _resolveSessionBoundary() async {
    try {
      final loader = widget.sessionBoundaryLoader;
      final startedAt = loader != null
          ? await loader(widget.conversationId)
          : await _messages.loadSessionStartedAt(widget.conversationId);
      if (!mounted) return;
      setState(() {
        _sessionStartedAt = startedAt;
        _sessionBoundaryState = ChatSessionBoundaryState.resolved;
        if (widget.disableMessageStream) _loadingLiveMessages = false;
      });
      _refreshTextHistoryCursor();
      final pendingSystemDocs = _pendingSystemDocs;
      _pendingSystemDocs = null;
      if (pendingSystemDocs != null) {
        setState(() => _systemDocs = pendingSystemDocs);
      }
      final pendingLiveSnapshot = _pendingLiveSnapshot;
      _pendingLiveSnapshot = null;
      if (pendingLiveSnapshot != null) {
        _onLiveSnapshot(pendingLiveSnapshot);
      }
    } catch (_) {
      if (!mounted) return;
      unawaited(_messageSubscription?.cancel());
      _messageSubscription = null;
      unawaited(_systemSubscription?.cancel());
      _systemSubscription = null;
      setState(() {
        _sessionBoundaryState = ChatSessionBoundaryState.failed;
        _liveDocs = const [];
        _systemDocs = const [];
        _retainedDocsById.clear();
        _textHistoryCursor = null;
        _pendingLiveSnapshot = null;
        _pendingSystemDocs = null;
        _loadingLiveMessages = false;
        _loadingHistory = false;
      });
    }
  }

  /// Retry offered by the boundary-failure state: re-subscribes and
  /// re-reads the boundary. History stays gated until the read
  /// succeeds.
  Future<void> _retrySessionBoundary() async {
    if (!mounted || _sessionBoundaryState != ChatSessionBoundaryState.failed) {
      return;
    }
    setState(() {
      _sessionBoundaryState = ChatSessionBoundaryState.unresolved;
      _loadingLiveMessages = true;
      _liveMessagesError = null;
    });
    if (!widget.disableMessageStream) {
      _listenToMessages();
      _listenToSystemMessages();
    }
    await _resolveSessionBoundary();
  }

  void _listenToSystemMessages() {
    _systemSubscription =
        _messages.watchSystemMessages(widget.conversationId).listen(
      (snapshot) {
        if (!mounted) return;
        if (!_historyVisible) {
          // The boundary has not resolved yet: hold the system lines
          // with the rest of the history instead of rendering them.
          _pendingSystemDocs = snapshot.docs.toList(growable: false);
          return;
        }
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
    if (!_historyVisible) {
      // The session boundary has not resolved (or its read failed):
      // buffer the snapshot without rendering it and without acking
      // any receipts for it. It replays once the boundary resolves.
      _pendingLiveSnapshot = snapshot;
      return;
    }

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
      _refreshTextHistoryCursor();
    });

    // This snapshot IS the recipient-side delivery event (§4.2): the
    // newest incoming message has reached this device, so ack delivery
    // for it. Read is acked separately, and only once the message's
    // row has actually been seen in the viewport (see
    // MessageReadVisibilityGate and _queueMarkRead).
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
    return visibleChatDocsForSession(
      docs: merged,
      boundaryRequired: _boundaryRequired,
      state: _sessionBoundaryState,
      sessionStartedAt: _sessionStartedAt,
      createdAtOf: (doc) => doc.data()['createdAt'] as Timestamp?,
    );
  }

  /// The in-session TEXT documents loaded so far (retained history
  /// pages plus the live text window), in timeline order. System
  /// lines are deliberately absent: they are not part of the text
  /// stream and never participate in text pagination.
  List<QueryDocumentSnapshot<Map<String, dynamic>>> get _textDocsInSession {
    final merged = mergeChatDocs<QueryDocumentSnapshot<Map<String, dynamic>>>(
      retained: _retainedDocsById.values,
      live: _liveDocs,
      idOf: (doc) => doc.id,
      createdAtOf: (doc) => doc.data()['createdAt'] as Timestamp?,
    );
    return filterChatDocsToSession(
      docs: merged,
      sessionStartedAt: _sessionStartedAt,
      createdAtOf: (doc) => doc.data()['createdAt'] as Timestamp?,
    );
  }

  void _refreshTextHistoryCursor() {
    _textHistoryCursor = chatTextPaginationCursor(
      docs: _textDocsInSession,
      isSystemOf: (doc) => isSystemMessageData(doc.data()),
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
    if (_loadingHistory ||
        !_hasMoreHistory ||
        _liveMessagesError != null ||
        !_historyVisible) {
      return;
    }

    // Page from the earliest loaded TEXT message, never from the
    // merged timeline's first entry: the separately loaded system
    // line can sort before the whole live text window, and using it
    // as the cursor would page from before the reconnection and skip
    // the current-session messages outside the window permanently.
    final cursor = _textHistoryCursor;
    if (cursor == null) return;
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
      // Only the in-session part of the page may be retained; a page
      // that reaches back across the session boundary also ends
      // pagination, so a full pre-session page is never re-fetched
      // in a loop.
      final inSessionPageDocs = filterChatDocsToSession(
        docs: pageDocs,
        sessionStartedAt: _sessionStartedAt,
        createdAtOf: (doc) => doc.data()['createdAt'] as Timestamp?,
      );
      final reachedSessionBoundary = chatHistoryPageCrossesSessionBoundary(
        pageDocs: pageDocs,
        sessionStartedAt: _sessionStartedAt,
        createdAtOf: (doc) => doc.data()['createdAt'] as Timestamp?,
      );

      setState(() {
        for (final doc in inSessionPageDocs) {
          if (!liveIds.contains(doc.id)) {
            _retainedDocsById[doc.id] = doc;
          }
        }
        if (pageDocs.length < _historyPageSize || reachedSessionBoundary) {
          _hasMoreHistory = false;
        }
        _loadingHistory = false;
        _refreshTextHistoryCursor();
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

  /// Read ack for an incoming message that has genuinely been seen:
  /// [MessageReadVisibilityGate] invokes this only when the message's
  /// row intersects the visible viewport on the foreground chat
  /// route. Merely being BUILT by the list never acks read — the
  /// builder also builds rows outside the viewport, and "Read" may
  /// only be reported for a message the recipient actually saw
  /// (§4.2). This corrects the build-triggered ack PR #114 shipped
  /// with a disclosed "generous edge": the Dec 2026 observer audit
  /// showed built-but-unseen rows were being reported read, which
  /// crosses the same honesty rule the Sent/Delivered distinction
  /// already follows.
  ///
  /// The ack goes to the trusted callable, which records the marker
  /// in the functions-only receipts collection; the sender can only
  /// ever see it through the §4.3 reciprocal projection. The ledger
  /// claims each ack, so a message is acked at most once per visit
  /// however often its row is rebuilt or scrolled past; a failed ack
  /// releases the claim and the row's gate re-arms once the row has
  /// left the viewport, so the ack is retried on the row's next
  /// genuine entry (or when its gate is next built). A row that
  /// stays continuously visible makes no second attempt — it simply
  /// stays at its truthful state. Returns whether the message is
  /// acked as far as this call can tell, which is what the gate's
  /// latch consumes.
  Future<bool> _queueMarkRead(String messageId) async {
    if (!_readAckLedger.tryClaim(messageId)) {
      // Already acked is final. Already in flight means another
      // gate owns the attempt: report acked only if it has in fact
      // landed, so this gate re-arms rather than mistaking an
      // in-flight failure for a success.
      return _readAckLedger.isAcked(messageId);
    }
    final succeeded = await _ackReceipt(messageId, 'read');
    _readAckLedger.settle(messageId, success: succeeded);
    return succeeded;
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
      builder: (context) => AppTheme.darkModal(AlertDialog(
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
      )),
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
      builder: (context) => AppTheme.darkModal(AlertDialog(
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
      )),
    );

    if (confirmed != true) return;

    try {
      await _messages.unsendMessage(messageId);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not unsend this message right now.'),
        ),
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
      builder: (context) => AppTheme.darkModal(SafeArea(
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
      )),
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
        await injectedSend(conversationId: widget.conversationId, text: text);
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
      builder: (context) => AppTheme.darkModal(AlertDialog(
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
      )),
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
      builder: (context) => AppTheme.darkModal(AlertDialog(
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
      )),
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
    if (_boundaryRequired &&
        _sessionBoundaryState == ChatSessionBoundaryState.failed) {
      // The session-boundary read failed: fail closed. The previous
      // session's history must not stay visible, so the chat shows
      // this retry state instead of any messages.
      return _ChatStateView(
        icon: Icons.cloud_off_outlined,
        title: 'Could not load messages',
        message:
            'Your conversation is still here. Check your connection and try again.',
        action: FilledButton.tonalIcon(
          onPressed: () => unawaited(_retrySessionBoundary()),
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('Try again'),
        ),
      );
    }
    if (!_historyVisible) {
      // The session boundary has not resolved yet: no history — and
      // therefore no read receipts — until it does.
      return const _ChatLoadingState();
    }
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
        final canLongPress = !isDeleted;
        final bubble = _MessageBubble(
          text: text,
          timestamp: _formatMessageTime(data['createdAt']),
          isMine: isMine,
          isDeleted: isDeleted,
          onLongPress: canLongPress
              ? () => _showMessageActions(messageId: doc.id, isMine: isMine)
              : null,
        );
        if (!isMine && !isDeleted) {
          // The read ack waits for the gate: the row must actually
          // be seen in the viewport, not merely built (see
          // _queueMarkRead).
          return MessageReadVisibilityGate(
            key: ValueKey(doc.id),
            onBecameVisible: () => _queueMarkRead(doc.id),
            child: bubble,
          );
        }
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
      appBar: SkyAppBar(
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
              PopupMenuItem(value: 'end', child: Text('End connection')),
              PopupMenuItem(value: 'report', child: Text('Report person')),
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
                      border: Border(top: BorderSide(color: semantic.border)),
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
  const _HistoryStatusRow({required this.loading, required this.onRetry});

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
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: semantic.textSecondary),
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
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: semantic.textSecondary),
            ),
          ),
          TextButton(onPressed: onRetry, child: const Text('Retry')),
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
              child: Icon(icon, size: 34, color: theme.colorScheme.primary),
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
