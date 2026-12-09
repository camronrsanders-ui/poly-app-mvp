import 'dart:async';
import 'dart:math';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../services/group_messaging_service.dart';
import '../../services/safety_service.dart';
import '../../services/ugc_text_policy.dart';
import '../../theme/app_theme.dart';
import '../../widgets/sky_app_bar.dart';
import 'chat_screen.dart';
import 'group_thread_widgets.dart';

typedef CircleConversationLoader = Future<CircleConversationThread> Function(
  String circleId,
);

typedef CircleConversationPageLoader = Future<CircleConversationThread>
    Function(
  String circleId, {
  int? beforeMs,
  int? beforeSec,
  int? beforeNanos,
  String? beforeId,
});

typedef CircleConversationSender = Future<void> Function({
  required String circleId,
  required String text,
});

typedef CircleConversationBlockAction = Future<void> Function(
  String blockedUid,
);

/// The one conversation that belongs to a Circle (spec §5c.1).
/// Membership governs it: the backend re-checks active Circle
/// membership on every call, so leaving the Circle ends access here
/// with no separate step. Group messages carry no read state.
class CircleConversationScreen extends StatefulWidget {
  const CircleConversationScreen({
    super.key,
    required this.circleId,
    this.circleName,
    this.currentUid,
    this.loader,
    this.pageLoader,
    this.sender,
    this.reportAction,
    this.blockAction,
  });

  final String circleId;
  final String? circleName;
  final String? currentUid;
  final CircleConversationLoader? loader;
  final CircleConversationPageLoader? pageLoader;
  final CircleConversationSender? sender;
  final ChatReportAction? reportAction;
  final CircleConversationBlockAction? blockAction;

  @override
  State<CircleConversationScreen> createState() =>
      _CircleConversationScreenState();
}

class _CircleConversationScreenState extends State<CircleConversationScreen>
    with WidgetsBindingObserver {
  /// Bounded foreground refresh for the open thread. Group messages
  /// are backend-only, so the client cannot stream them the way the
  /// 1:1 chat streams Firestore; mirroring the chat screen's
  /// peer-state pattern instead, the thread is re-read on this
  /// interval while the screen is open and the app is foregrounded.
  static const Duration threadRefreshInterval = Duration(seconds: 20);

  GroupMessagingService? _service;
  SafetyService? _safety;

  /// The last good thread. Once one exists it stays on screen across
  /// failed refreshes: a failed READ is surfaced by the refresh
  /// banner, never by replacing the thread (or the composer) with an
  /// error panel, and never by reporting an accepted send as failed.
  CircleConversationThread? _thread;

  /// The first-load failure, shown only while there is no thread to
  /// show. A membership/permission denial also lands here, with the
  /// thread cleared: stale thread data is never kept or persisted
  /// once access has ended.
  Object? _loadError;
  bool _refreshFailed = false;

  /// Load generations: every load takes the next generation, and a
  /// completion applies only while its generation is still the
  /// latest — an older poll landing after a newer refresh can never
  /// resurrect stale state. Polls additionally skip entirely while
  /// any load is in flight, so fetches never overlap.
  int _loadGeneration = 0;
  bool _loadInFlight = false;
  Timer? _refreshTimer;

  /// Earlier history, paged in through the "Load earlier messages"
  /// control and merged with the head thread by message id. Kept
  /// apart from [_thread] so a head refresh — which re-reads only
  /// the newest page — can never discard history the member
  /// explicitly paged in.
  List<GroupMessage> _earlierMessages = const [];

  /// The paging cursor chain. It is seeded from the FIRST
  /// successful thread load and advanced only by the page loader:
  /// head refreshes never touch it, because a refresh's
  /// nextBefore* describes the newest page's tail, not the frontier
  /// of paged history. The cursor itself is the last RAW message
  /// of a page (the backend computes it before filtering), so a
  /// page whose messages all filter out still advances it.
  bool _pagingSeeded = false;
  bool _hasMoreEarlier = false;
  int? _nextBeforeMs;
  int? _nextBeforeSec;
  int? _nextBeforeNanos;
  String? _nextBeforeId;
  bool _loadingEarlier = false;
  bool _earlierLoadFailed = false;

  /// The idempotency id minted for the composer's current draft,
  /// plus the exact text it was minted for. A retry of the same
  /// draft after an ambiguous failure (the write landed but the
  /// response was lost) reuses the id and the backend dedupes it;
  /// editing the draft retires the id (see _handleDraftChanged).
  String? _draftMessageId;
  String? _draftMessageText;

  // Services are built lazily so injected test doubles never touch
  // Firebase, and the defaults are created only on first real use.
  GroupMessagingService get _serviceOrCreate =>
      _service ??= GroupMessagingService();
  SafetyService get _safetyOrCreate => _safety ??= SafetyService();

  String get _currentUid =>
      widget.currentUid ?? FirebaseAuth.instance.currentUser?.uid ?? '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_startLoad());
    _startRefreshTimer();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopRefreshTimer();
    super.dispose();
  }

  /// Starts (or restarts) the bounded foreground thread refresh. The
  /// timer only ever runs while this screen is mounted and the app
  /// is in the foreground: [didChangeAppLifecycleState] cancels it
  /// when the app leaves the foreground and restarts it on resume.
  void _startRefreshTimer() {
    _refreshTimer?.cancel();
    _refreshTimer = Timer.periodic(threadRefreshInterval, (_) => _pollTick());
  }

  void _stopRefreshTimer() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
  }

  /// A poll fires only while this route is the visible one and the
  /// app is foregrounded — never from behind a sheet, a dialog, or
  /// another route — and never while another load is in flight.
  void _pollTick() {
    if (!mounted || _loadInFlight) return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
      return;
    }
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    unawaited(_startLoad());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Whatever was posted while the app was away should be visible
      // without leaving and re-entering the conversation.
      if (mounted) unawaited(_startLoad());
      _startRefreshTimer();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      // No thread polling while the app is backgrounded; resume
      // restarts the timer and refreshes immediately (above).
      _stopRefreshTimer();
    }
  }

  Future<CircleConversationThread> _fetchThread() {
    return widget.loader != null
        ? widget.loader!(widget.circleId)
        : _serviceOrCreate.listCircleConversationMessages(
            widget.circleId,
            knownSenderUids: _knownSenderUids(),
          );
  }

  /// Runs one load and applies its outcome. This future never
  /// throws: every failure is classified and reflected in state, so
  /// no caller — timer, send path, or retry button — can surface an
  /// unhandled exception from a read.
  Future<void> _startLoad() async {
    final generation = ++_loadGeneration;
    _loadInFlight = true;
    try {
      final thread = await _fetchThread();
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        final checked = _filterToVisibleSenders(thread);
        _reconcilePagedHistory(checked);
        _thread = checked;
        _loadError = null;
        _refreshFailed = false;
        if (!_pagingSeeded) {
          _pagingSeeded = true;
          _hasMoreEarlier = checked.hasMore;
          _nextBeforeMs = checked.nextBeforeMs;
          _nextBeforeSec = checked.nextBeforeSec;
          _nextBeforeNanos = checked.nextBeforeNanos;
          _nextBeforeId = checked.nextBeforeId;
        }
        _dropInvisibleEarlier(checked.visibleSenderUids);
      });
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      _applyLoadError(error);
    } finally {
      if (generation == _loadGeneration) _loadInFlight = false;
    }
  }

  Future<void> _refresh() => _startLoad();

  Future<CircleConversationThread> _fetchEarlierPage() {
    if (widget.pageLoader != null) {
      return widget.pageLoader!(
        widget.circleId,
        beforeMs: _nextBeforeMs,
        beforeSec: _nextBeforeSec,
        beforeNanos: _nextBeforeNanos,
        beforeId: _nextBeforeId,
      );
    }
    return _serviceOrCreate.listCircleConversationMessages(
      widget.circleId,
      beforeMs: _nextBeforeMs,
      beforeSec: _nextBeforeSec,
      beforeNanos: _nextBeforeNanos,
      beforeId: _nextBeforeId,
    );
  }

  /// Loads the next page of earlier history and merges it in. Runs
  /// on its own track: it neither cancels nor is cancelled by the
  /// head loads, and a failed page load is a small inline retry —
  /// never a thread error. A page whose messages all filtered out
  /// server-side (blocked senders, pre-join history) still advanced
  /// the raw cursor, so fetching continues until something visible
  /// arrives or history ends — bounded per tap so a long filtered
  /// stretch cannot spin against the backend's rate limit.
  Future<void> _loadEarlier() async {
    if (_loadingEarlier || !_hasMoreEarlier || _thread == null) return;
    if (widget.pageLoader == null && widget.loader != null) {
      // An injected head loader with no page double (widget tests)
      // has no paging source to read; the control simply retires.
      setState(() => _hasMoreEarlier = false);
      return;
    }
    setState(() {
      _loadingEarlier = true;
      _earlierLoadFailed = false;
    });
    try {
      var pagesFetched = 0;
      var addedVisible = false;
      while (mounted &&
          _thread != null &&
          _hasMoreEarlier &&
          !addedVisible &&
          pagesFetched < 10) {
        final page = await _fetchEarlierPage();
        if (!mounted || _thread == null) return;
        pagesFetched++;
        final knownIds = <String>{
          for (final message in _thread!.messages) message.messageId,
          for (final message in _earlierMessages) message.messageId,
        };
        final fresh = page.messages
            .where((message) => !knownIds.contains(message.messageId))
            .toList(growable: false);
        setState(() {
          if (fresh.isNotEmpty) {
            _earlierMessages = _mergeMessages(_earlierMessages, fresh);
          }
          _hasMoreEarlier = page.hasMore;
          _nextBeforeMs = page.nextBeforeMs;
          _nextBeforeSec = page.nextBeforeSec;
          _nextBeforeNanos = page.nextBeforeNanos;
          _nextBeforeId = page.nextBeforeId;
        });
        addedVisible = fresh.isNotEmpty;
      }
    } catch (error) {
      if (!mounted) return;
      if (_isAccessDenied(error)) {
        _applyLoadError(error);
      } else {
        setState(() => _earlierLoadFailed = true);
      }
    } finally {
      if (mounted) {
        setState(() => _loadingEarlier = false);
      } else {
        _loadingEarlier = false;
      }
    }
  }

  /// Merges two message lists by id (later copies win) and orders
  /// them oldest-first, breaking same-timestamp ties by id so the
  /// order is stable across pages.
  List<GroupMessage> _mergeMessages(
    List<GroupMessage> first,
    List<GroupMessage> second,
  ) {
    final byId = <String, GroupMessage>{
      for (final message in first) message.messageId: message,
      for (final message in second) message.messageId: message,
    };
    final merged = byId.values.toList(growable: false);
    merged.sort((a, b) {
      final byTime = a.createdAtMs.compareTo(b.createdAtMs);
      return byTime != 0 ? byTime : a.messageId.compareTo(b.messageId);
    });
    return merged;
  }


  /// The senders of every message this screen currently holds —
  /// sent with each head load so the server can revalidate the
  /// retained history against the current blocked set.
  List<String> _knownSenderUids() {
    final senders = <String>{
      for (final message in _earlierMessages) message.senderUid,
      for (final message in _thread?.messages ?? const <GroupMessage>[])
        message.senderUid,
    };
    senders.remove('');
    return senders.toList(growable: false);
  }

  /// Applies the server's revalidation answer to the fresh head:
  /// when the response names the senders still visible to the
  /// viewer, retained head messages from any other sender are
  /// dropped. A block confirmed anywhere — this screen, a
  /// profile, another session, or the other party — is judged by
  /// the server against the current blocked set, so the client
  /// never infers visibility from page shapes.
  CircleConversationThread _filterToVisibleSenders(
    CircleConversationThread thread,
  ) {
    final visible = thread.visibleSenderUids;
    if (visible == null) return thread;
    final keep = visible.toSet();
    if (thread.messages.every((m) => keep.contains(m.senderUid))) {
      return thread;
    }
    return CircleConversationThread(
      circleId: thread.circleId,
      circleName: thread.circleName,
      messages: [
        for (final message in thread.messages)
          if (keep.contains(message.senderUid)) message,
      ],
      members: thread.members,
      hasMore: thread.hasMore,
      nextBeforeMs: thread.nextBeforeMs,
      nextBeforeSec: thread.nextBeforeSec,
      nextBeforeNanos: thread.nextBeforeNanos,
      nextBeforeId: thread.nextBeforeId,
      visibleSenderUids: thread.visibleSenderUids,
    );
  }

  /// The paged-history half of the revalidation: after a head
  /// load, drop already-paged messages whose sender the server no
  /// longer reports as visible. Runs after reconciliation so even
  /// messages reconciliation just retained are covered.
  void _dropInvisibleEarlier(List<String>? visibleSenderUids) {
    if (visibleSenderUids == null || _earlierMessages.isEmpty) return;
    final keep = visibleSenderUids.toSet();
    if (_earlierMessages.every((m) => keep.contains(m.senderUid))) {
      return;
    }
    _earlierMessages = _earlierMessages
        .where((message) => keep.contains(message.senderUid))
        .toList(growable: false);
  }

  static int _compareMessageKeys(GroupMessage a, GroupMessage b) {
    final byTime = a.createdAtMs.compareTo(b.createdAtMs);
    return byTime != 0 ? byTime : a.messageId.compareTo(b.messageId);
  }

  /// Reconciles paged-in history with a fresh head load. Two things
  /// can make a message vanish from the head between loads, and
  /// they need opposite handling:
  ///
  /// - Newer messages pushed the oldest head messages off the
  ///   newest page. Those displaced messages are history the member
  ///   can still see, so they move into [_earlierMessages] —
  ///   otherwise they would fall into the gap between the refreshed
  ///   head and the paging frontier and become unreachable.
  /// - The server filtered a sender out (a block landed in either
  ///   direction, from this screen, another screen, or another
  ///   session). When no newer message arrived in the same
  ///   interval, a vanished sender was filtered, not displaced:
  ///   their already-paged messages are dropped too, so the block
  ///   takes effect over the whole visible thread at the next
  ///   successful refresh, not just over the newest page.
  ///
  /// Authorization itself is NOT inferred here when the server
  /// answers the revalidation (see _filterToVisibleSenders and
  /// _dropInvisibleEarlier): that answer covers older-only
  /// senders and blocks masked by simultaneous new messages
  /// exactly. The vanish-based purge below is the fallback for
  /// loads that carry no revalidation answer; in that case a
  /// block landing in the same interval as newer messages is
  /// indistinguishable from displacement, and the head page
  /// itself is always server-fresh.
  void _reconcilePagedHistory(CircleConversationThread fresh) {
    final previous = _thread;
    if (previous == null || !_pagingSeeded) return;
    if (fresh.messages.isEmpty) {
      // The server now shows nothing: no cached history can be
      // trusted to remain visible either.
      if (previous.messages.isNotEmpty) _earlierMessages = const [];
      return;
    }
    if (previous.messages.isEmpty) return;
    final freshIds = {
      for (final message in fresh.messages) message.messageId,
    };
    final displaced = [
      for (final message in previous.messages)
        if (!freshIds.contains(message.messageId)) message,
    ];
    if (displaced.isEmpty) return;
    final freshNewest = fresh.messages.reduce(
      (a, b) => _compareMessageKeys(a, b) >= 0 ? a : b,
    );
    final previousNewest = previous.messages.reduce(
      (a, b) => _compareMessageKeys(a, b) >= 0 ? a : b,
    );
    if (_compareMessageKeys(freshNewest, previousNewest) > 0) {
      final freshOldest = fresh.messages.reduce(
        (a, b) => _compareMessageKeys(a, b) <= 0 ? a : b,
      );
      final retained = [
        for (final message in displaced)
          if (_compareMessageKeys(message, freshOldest) < 0) message,
      ];
      if (retained.isNotEmpty) {
        _earlierMessages = _mergeMessages(_earlierMessages, retained);
      }
    } else {
      final filteredSenders = {
        for (final message in displaced) message.senderUid,
      };
      if (_earlierMessages.any(
        (message) => filteredSenders.contains(message.senderUid),
      )) {
        _earlierMessages = _earlierMessages
            .where(
              (message) => !filteredSenders.contains(message.senderUid),
            )
            .toList(growable: false);
      }
    }
  }

  /// The messages on screen: the head thread merged with every
  /// paged-in earlier page, deduped by id.
  List<GroupMessage> _visibleMessages(CircleConversationThread thread) {
    if (_earlierMessages.isEmpty) return thread.messages;
    return _mergeMessages(_earlierMessages, thread.messages);
  }

  void _applyLoadError(Object error) {
    if (_isAccessDenied(error)) {
      // Membership or permission ended (left the Circle, Circle
      // archived, signed out): clear the thread and stop polling.
      // Stale thread data is neither shown nor kept.
      setState(() {
        _thread = null;
        _earlierMessages = const [];
        _pagingSeeded = false;
        _hasMoreEarlier = false;
        _nextBeforeMs = null;
        _nextBeforeSec = null;
        _nextBeforeNanos = null;
        _nextBeforeId = null;
        _earlierLoadFailed = false;
        _loadError = error;
        _refreshFailed = false;
      });
      _stopRefreshTimer();
      return;
    }
    setState(() {
      if (_thread == null) {
        _loadError = error;
      } else {
        // Transient failure with a thread on screen: keep the last
        // good thread readable and offer the retry in the banner.
        _refreshFailed = true;
      }
    });
  }

  /// Whether [error] means access to this conversation has ended,
  /// as opposed to a transient read failure. The backend reports
  /// membership loss as permission-denied, a missing Circle as
  /// not-found, and an archived Circle (or inactive group) as
  /// failed-precondition.
  bool _isAccessDenied(Object error) {
    if (error is FirebaseFunctionsException) {
      return error.code == 'permission-denied' ||
          error.code == 'not-found' ||
          error.code == 'failed-precondition' ||
          error.code == 'unauthenticated';
    }
    return false;
  }

  static String _newClientMessageId() {
    final random = Random.secure();
    final suffix = List.generate(
      24,
      (_) => random.nextInt(16).toRadixString(16),
    ).join();
    return 'cm_$suffix';
  }

  void _handleDraftChanged(String value) {
    if (_draftMessageId != null && value.trim() != _draftMessageText) {
      _draftMessageId = null;
      _draftMessageText = null;
    }
  }

  /// Sends [text] and reports whether the WRITE was accepted. The
  /// composer clears its draft only on a true result. The refresh
  /// that follows an accepted write is best-effort and fully
  /// separated from the send outcome: if the reload fails, the send
  /// still reports success (the draft clears exactly once, so the
  /// member is never invited to retry a message that already sent)
  /// and the failure surfaces as "Could not refresh" instead.
  Future<bool> _send(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;
    if (trimmed.length > 2000) {
      _showMessage('Message is too long.');
      return false;
    }
    try {
      UgcTextPolicy.ensureAllowed(trimmed);
    } on UgcPolicyViolation catch (violation) {
      _showMessage(violation.userMessage);
      return false;
    }
    // Mint (or reuse) the idempotency id for this exact draft text.
    if (_draftMessageId == null || _draftMessageText != trimmed) {
      _draftMessageId = _newClientMessageId();
      _draftMessageText = trimmed;
    }
    try {
      if (widget.sender != null) {
        await widget.sender!(circleId: widget.circleId, text: trimmed);
      } else {
        await _serviceOrCreate.sendCircleConversationMessage(
          circleId: widget.circleId,
          text: trimmed,
          clientMessageId: _draftMessageId,
        );
      }
    } catch (_) {
      _showMessage('Could not send your message. Try again.');
      return false;
    }
    _draftMessageId = null;
    _draftMessageText = null;
    unawaited(_startLoad());
    return true;
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  String _senderName(String senderUid, CircleConversationThread thread) {
    if (senderUid == _currentUid) return 'You';
    for (final member in thread.members) {
      if (member.uid == senderUid && member.displayName.isNotEmpty) {
        return member.displayName;
      }
    }
    return 'Circle member';
  }

  Future<void> _reportMember(GroupMember member) async {
    final reportAction = widget.reportAction ??
        ({
          required String reportedUid,
          required String reason,
          required String details,
          required String contentType,
          String? contentId,
          String? conversationId,
        }) =>
            _safetyOrCreate.reportUser(
              reportedUid: reportedUid,
              reason: reason,
              details: details,
              contentType: contentType,
              contentId: contentId,
              conversationId: conversationId,
            );
    await showChatReportFlow(
      context: context,
      reportedUid: member.uid,
      otherDisplayName:
          member.displayName.isEmpty ? 'Circle member' : member.displayName,
      conversationId: widget.circleId,
      reportUser: reportAction,
    );
  }

  /// A successful block hides the member locally at once. The
  /// refresh that follows a block can fail transiently, and the
  /// retained last-good thread must never keep a blocked member's
  /// messages or roster entry on screen while it waits for a read
  /// to succeed — the block, not the next read, removes them.
  void _forgetBlockedMember(String uid) {
    final thread = _thread;
    if (thread == null) return;
    setState(() {
      _thread = CircleConversationThread(
        circleId: thread.circleId,
        circleName: thread.circleName,
        messages: [
          for (final message in thread.messages)
            if (message.senderUid != uid) message,
        ],
        members: [
          for (final member in thread.members)
            if (member.uid != uid) member,
        ],
        hasMore: thread.hasMore,
        nextBeforeMs: thread.nextBeforeMs,
        nextBeforeSec: thread.nextBeforeSec,
        nextBeforeNanos: thread.nextBeforeNanos,
        nextBeforeId: thread.nextBeforeId,
      );
    });
  }

  Future<void> _blockMember(GroupMember member) async {
    final name =
        member.displayName.isEmpty ? 'this member' : member.displayName;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AppTheme.darkModal(AlertDialog(
        title: Text('Block $name?'),
        content: const Text(
          'They will no longer be visible to you here, and you will '
          'no longer be visible to them.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Block'),
          ),
        ],
      )),
    );
    if (confirmed != true || !mounted) return;
    try {
      if (widget.blockAction != null) {
        await widget.blockAction!(member.uid);
      } else {
        await _safetyOrCreate.blockUser(member.uid);
      }
    } catch (_) {
      _showMessage('Could not block this member. Try again.');
      return;
    }
    if (!mounted) return;
    _forgetBlockedMember(member.uid);
    // Paged-in history was filtered when it was fetched; drop the
    // blocked sender's earlier messages now so the block takes
    // effect over the whole visible thread, not just the head page
    // the coming refresh re-reads.
    if (_earlierMessages.any((message) => message.senderUid == member.uid)) {
      setState(() {
        _earlierMessages = _earlierMessages
            .where((message) => message.senderUid != member.uid)
            .toList(growable: false);
      });
    }
    Navigator.of(context).pop();
    _showMessage('Member blocked.');
    await _refresh();
  }

  void _showMembers(CircleConversationThread thread) {
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      builder: (sheetContext) {
        final sheet = SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.sm,
                ),
                child: Text(
                  'Circle members',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: thread.members.length,
                  itemBuilder: (context, index) {
                    final member = thread.members[index];
                    final isSelf = member.uid == _currentUid;
                    final name = member.displayName.isEmpty
                        ? 'Circle member'
                        : member.displayName;
                    return ListTile(
                      leading: CircleAvatar(
                        child: Text(
                          name.characters.first.toUpperCase(),
                        ),
                      ),
                      title: Text(isSelf ? '$name (you)' : name),
                      subtitle: Text(
                        member.role == 'owner' ? 'Circle owner' : 'Member',
                      ),
                      trailing: isSelf
                          ? null
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                TextButton(
                                  onPressed: () async {
                                    Navigator.of(sheetContext).pop();
                                    await _reportMember(member);
                                  },
                                  child: const Text('Report'),
                                ),
                                TextButton(
                                  onPressed: () => _blockMember(member),
                                  child: const Text('Block'),
                                ),
                              ],
                            ),
                    );
                  },
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
            ],
          ),
        );
        return AppTheme.darkModal(sheet);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final semantic = PolycircleColors.of(context);
    final thread = _thread;
    return Scaffold(
      appBar: SkyAppBar(
        title: Text(
          thread?.circleName ?? widget.circleName ?? 'Circle conversation',
        ),
        actions: [
          IconButton(
            tooltip: 'Circle members',
            onPressed: thread == null ? null : () => _showMembers(thread),
            icon: const Icon(Icons.people_alt_rounded),
          ),
        ],
      ),
      body: thread == null
          ? _buildLoadState(semantic)
          : _buildThread(semantic, thread),
    );
  }

  Widget _buildLoadState(PolycircleColors semantic) {
    if (_loadError == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off_outlined,
              size: 40,
              color: semantic.textSecondary,
            ),
            const SizedBox(height: AppSpacing.md),
            const Text(
              'Could not load this conversation',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              'If you recently left this Circle, you no longer '
              'have access to its conversation.',
              textAlign: TextAlign.center,
              style: TextStyle(color: semantic.textSecondary),
            ),
            const SizedBox(height: AppSpacing.lg),
            FilledButton.tonalIcon(
              onPressed: _refresh,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildThread(
    PolycircleColors semantic,
    CircleConversationThread thread,
  ) {
    final messages = _visibleMessages(thread);
    return Column(
      children: [
        Expanded(
          child: messages.isEmpty && !_hasMoreEarlier
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.xl),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.forum_outlined,
                          size: 40,
                          color: semantic.textSecondary,
                        ),
                        const SizedBox(height: AppSpacing.md),
                        const Text(
                          'No messages yet',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          'Messages here are shared with everyone '
                          'in this Circle.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: semantic.textSecondary),
                        ),
                      ],
                    ),
                  ),
                )
              : GroupThreadList(
                  messages: messages,
                  currentUid: _currentUid,
                  senderNameFor: (senderUid) => _senderName(senderUid, thread),
                  hasMoreEarlier: _hasMoreEarlier,
                  loadingEarlier: _loadingEarlier,
                  earlierLoadFailed: _earlierLoadFailed,
                  onLoadEarlier: () => unawaited(_loadEarlier()),
                ),
        ),
        if (_refreshFailed)
          GroupThreadRefreshBanner(
            onRetry: () => unawaited(_startLoad()),
          ),
        GroupMessageComposer(
          onSend: _send,
          onDraftChanged: _handleDraftChanged,
        ),
      ],
    );
  }
}
