import 'dart:async';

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
    this.sender,
    this.reportAction,
    this.blockAction,
  });

  final String circleId;
  final String? circleName;
  final String? currentUid;
  final CircleConversationLoader? loader;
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
  late Future<CircleConversationThread> _future;
  CircleConversationThread? _thread;
  Timer? _refreshTimer;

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
    _future = _load();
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
    _refreshTimer = Timer.periodic(threadRefreshInterval, (_) {
      if (mounted) unawaited(_refresh());
    });
  }

  void _stopRefreshTimer() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Whatever was posted while the app was away should be visible
      // without leaving and re-entering the conversation.
      if (mounted) unawaited(_refresh());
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

  Future<CircleConversationThread> _load() async {
    final thread = widget.loader != null
        ? await widget.loader!(widget.circleId)
        : await _serviceOrCreate
            .listCircleConversationMessages(widget.circleId);
    // Publish the thread so the AppBar members action enables; the
    // FutureBuilder alone would never rebuild the AppBar.
    if (mounted) {
      setState(() {
        _thread = thread;
      });
    } else {
      _thread = thread;
    }
    return thread;
  }

  Future<void> _refresh() async {
    final next = _load();
    setState(() {
      _future = next;
    });
    await next;
  }

  /// Sends [text] and reports whether the send was confirmed. The
  /// composer clears its draft only on a true result, so a failed
  /// send — a callable error or a local UGC rejection alike — keeps
  /// the member's draft intact alongside the error message.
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
    try {
      if (widget.sender != null) {
        await widget.sender!(circleId: widget.circleId, text: trimmed);
      } else {
        await _serviceOrCreate.sendCircleConversationMessage(
          circleId: widget.circleId,
          text: trimmed,
        );
      }
    } catch (_) {
      _showMessage('Could not send your message. Try again.');
      return false;
    }
    await _refresh();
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
    return Scaffold(
      appBar: SkyAppBar(
        title: Text(
          _thread?.circleName ?? widget.circleName ?? 'Circle conversation',
        ),
        actions: [
          IconButton(
            tooltip: 'Circle members',
            onPressed: _thread == null ? null : () => _showMembers(_thread!),
            icon: const Icon(Icons.people_alt_rounded),
          ),
        ],
      ),
      body: FutureBuilder<CircleConversationThread>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting &&
              !snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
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

          final thread = snapshot.data!;
          return Column(
            children: [
              Expanded(
                child: thread.messages.isEmpty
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
                                style: TextStyle(
                                  color: semantic.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    : GroupThreadList(
                        messages: thread.messages,
                        currentUid: _currentUid,
                        senderNameFor: (senderUid) =>
                            _senderName(senderUid, thread),
                      ),
              ),
              GroupMessageComposer(onSend: _send),
            ],
          );
        },
      ),
    );
  }
}
