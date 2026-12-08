import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../services/connection_service.dart';
import '../../services/group_messaging_service.dart';
import '../../services/safety_service.dart';
import '../../services/ugc_text_policy.dart';
import '../../theme/app_theme.dart';
import '../../widgets/sky_app_bar.dart';
import 'chat_screen.dart';
import 'group_thread_widgets.dart';

typedef GroupChatLoader = Future<GroupChatThread> Function(
  String groupId,
);

typedef GroupChatSender = Future<void> Function({
  required String groupId,
  required String text,
});

typedef GroupChatInvitesLoader = Future<List<GroupChatInvite>> Function(
  String groupId,
);

typedef GroupChatLeaveAction = Future<void> Function(
  String groupId,
);

typedef GroupChatInviteAction = Future<void> Function({
  required String groupId,
  required List<String> inviteeUids,
});

typedef GroupChatConnectionsLoader = Future<List<Map<String, dynamic>>>
    Function();

typedef GroupChatBlockAction = Future<void> Function(
  String blockedUid,
);

/// A free-form group chat (spec §5c.2). Membership is
/// invitation-only and the backend re-checks it on every call, so
/// leaving the group ends access here on the very next load. Group
/// messages carry no read state.
class GroupChatScreen extends StatefulWidget {
  const GroupChatScreen({
    super.key,
    required this.groupId,
    this.groupName,
    this.currentUid,
    this.loader,
    this.sender,
    this.invitesLoader,
    this.leaveAction,
    this.inviteAction,
    this.loadConnections,
    this.reportAction,
    this.blockAction,
  });

  final String groupId;
  final String? groupName;
  final String? currentUid;
  final GroupChatLoader? loader;
  final GroupChatSender? sender;
  final GroupChatInvitesLoader? invitesLoader;
  final GroupChatLeaveAction? leaveAction;
  final GroupChatInviteAction? inviteAction;
  final GroupChatConnectionsLoader? loadConnections;
  final ChatReportAction? reportAction;
  final GroupChatBlockAction? blockAction;

  @override
  State<GroupChatScreen> createState() => _GroupChatScreenState();
}

class _GroupChatScreenState extends State<GroupChatScreen>
    with WidgetsBindingObserver {
  /// Bounded foreground refresh for the open thread, mirroring the
  /// Circle conversation screen: group messages are backend-only,
  /// so the thread is re-read on this interval while the screen is
  /// open and the app is foregrounded.
  static const Duration threadRefreshInterval = Duration(seconds: 20);

  GroupMessagingService? _service;
  SafetyService? _safety;
  late Future<GroupChatThread> _future;
  GroupChatThread? _thread;
  List<GroupChatInvite> _invites = const [];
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
      if (mounted) unawaited(_refresh());
      _startRefreshTimer();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _stopRefreshTimer();
    }
  }

  Future<GroupChatThread> _load() async {
    final thread = widget.loader != null
        ? await widget.loader!(widget.groupId)
        : await _serviceOrCreate.listGroupChatMessages(widget.groupId);
    // Invites ride along for the members sheet; a failed invite
    // load never takes the thread down with it.
    var invites = _invites;
    try {
      invites = widget.invitesLoader != null
          ? await widget.invitesLoader!(widget.groupId)
          : widget.loader != null
              ? _invites
              : await _serviceOrCreate.listGroupChatInvites(widget.groupId);
    } catch (_) {
      invites = _invites;
    }
    if (mounted) {
      setState(() {
        _thread = thread;
        _invites = invites;
      });
    } else {
      _thread = thread;
      _invites = invites;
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
  /// send keeps the member's draft intact alongside the error.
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
        await widget.sender!(groupId: widget.groupId, text: trimmed);
      } else {
        await _serviceOrCreate.sendGroupChatMessage(
          groupId: widget.groupId,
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

  String _senderName(String senderUid, GroupChatThread thread) {
    if (senderUid == _currentUid) return 'You';
    for (final member in thread.members) {
      if (member.uid == senderUid && member.displayName.isNotEmpty) {
        return member.displayName;
      }
    }
    return 'Group member';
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
          member.displayName.isEmpty ? 'Group member' : member.displayName,
      conversationId: widget.groupId,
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

  Future<void> _leaveGroup() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AppTheme.darkModal(AlertDialog(
        title: const Text('Leave this group?'),
        content: const Text(
          'You will lose access to this group chat right away. '
          'You can only rejoin if a member invites you again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Leave group'),
          ),
        ],
      )),
    );
    if (confirmed != true || !mounted) return;
    try {
      if (widget.leaveAction != null) {
        await widget.leaveAction!(widget.groupId);
      } else {
        await _serviceOrCreate.leaveGroupChat(groupId: widget.groupId);
      }
    } catch (_) {
      _showMessage('Could not leave this group. Try again.');
      return;
    }
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  Future<void> _inviteConnections(GroupChatThread thread) async {
    final memberUids = thread.members.map((member) => member.uid).toSet();
    final List<Map<String, dynamic>> connections;
    try {
      connections = widget.loadConnections != null
          ? await widget.loadConnections!()
          : await ConnectionService().loadConnections();
    } catch (_) {
      _showMessage('Could not load your connections. Try again.');
      return;
    }
    if (!mounted) return;
    final candidates = connections.where((person) {
      final uid = person['uid']?.toString().trim() ?? '';
      return uid.isNotEmpty && !memberUids.contains(uid);
    }).toList(growable: false);

    final selected = <String>{};
    final chosen = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AppTheme.darkModal(StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Invite connections'),
          content: candidates.isEmpty
              ? const Text(
                  'All of your connections are already in this group.',
                )
              : SizedBox(
                  width: double.maxFinite,
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: candidates.length,
                    itemBuilder: (context, index) {
                      final person = candidates[index];
                      final uid = person['uid']?.toString() ?? '';
                      final rawName =
                          person['displayName']?.toString().trim() ?? '';
                      final name =
                          rawName.isEmpty ? 'Polycircle connection' : rawName;
                      return CheckboxListTile(
                        value: selected.contains(uid),
                        title: Text(name),
                        onChanged: (value) {
                          setDialogState(() {
                            if (value == true) {
                              selected.add(uid);
                            } else {
                              selected.remove(uid);
                            }
                          });
                        },
                      );
                    },
                  ),
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.of(dialogContext).pop(true),
              child: const Text('Send invites'),
            ),
          ],
        ),
      )),
    );
    if (chosen != true || selected.isEmpty || !mounted) return;
    try {
      if (widget.inviteAction != null) {
        await widget.inviteAction!(
          groupId: widget.groupId,
          inviteeUids: selected.toList(growable: false),
        );
      } else {
        for (final inviteeUid in selected) {
          await _serviceOrCreate.inviteToGroupChat(
            groupId: widget.groupId,
            inviteeUid: inviteeUid,
          );
        }
      }
    } catch (_) {
      _showMessage('Could not send those invites. Try again.');
      return;
    }
    _showMessage('Invites sent.');
    await _refresh();
  }

  void _showMembers(GroupChatThread thread) {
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
                  'Group members',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final member in thread.members)
                      _memberTile(sheetContext, member),
                    if (_invites.isNotEmpty) ...[
                      const Padding(
                        padding: EdgeInsets.fromLTRB(
                          AppSpacing.lg,
                          AppSpacing.md,
                          AppSpacing.lg,
                          AppSpacing.xs,
                        ),
                        child: Text(
                          'Invites',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      for (final invite in _invites)
                        ListTile(
                          leading: const CircleAvatar(
                            child: Icon(Icons.mail_outline_rounded),
                          ),
                          title: Text(
                            invite.inviteeDisplayName.isEmpty
                                ? 'Invited member'
                                : invite.inviteeDisplayName,
                          ),
                          subtitle: Text(
                            invite.isDeclined ? 'Declined' : 'Invite pending',
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.sm,
                  AppSpacing.lg,
                  0,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          Navigator.of(sheetContext).pop();
                          await _inviteConnections(thread);
                        },
                        icon: const Icon(Icons.person_add_alt_rounded),
                        label: const Text('Invite connections'),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.xs,
                  AppSpacing.lg,
                  AppSpacing.sm,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: TextButton.icon(
                        onPressed: () async {
                          Navigator.of(sheetContext).pop();
                          await _leaveGroup();
                        },
                        icon: const Icon(Icons.logout_rounded),
                        label: const Text('Leave group'),
                      ),
                    ),
                  ],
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

  Widget _memberTile(BuildContext sheetContext, GroupMember member) {
    final isSelf = member.uid == _currentUid;
    final name =
        member.displayName.isEmpty ? 'Group member' : member.displayName;
    return ListTile(
      leading: CircleAvatar(
        child: Text(name.characters.first.toUpperCase()),
      ),
      title: Text(isSelf ? '$name (you)' : name),
      subtitle: Text(member.role == 'owner' ? 'Group creator' : 'Member'),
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
  }

  @override
  Widget build(BuildContext context) {
    final semantic = PolycircleColors.of(context);
    final title = _thread?.groupName ?? widget.groupName ?? 'Group chat';
    final memberCount = _thread?.memberCount ?? 0;
    return Scaffold(
      appBar: SkyAppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title),
            if (memberCount > 0)
              Text(
                memberCount == 1 ? '1 member' : '$memberCount members',
                style: TextStyle(
                  fontSize: 12,
                  // The header band is dark in both modes (SkyAppBar),
                  // so the subtitle resolves the dark palette, not the
                  // page's brightness-matched one.
                  color: PolycircleColors.dark.textSecondary,
                ),
              ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Group members',
            onPressed: _thread == null ? null : () => _showMembers(_thread!),
            icon: const Icon(Icons.people_alt_rounded),
          ),
        ],
      ),
      body: FutureBuilder<GroupChatThread>(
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
                      'Could not load this group chat',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      'If you recently left this group, you no longer '
                      'have access to its messages.',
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
                                'in this group.',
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
