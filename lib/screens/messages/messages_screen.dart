import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/connection_service.dart';
import '../../services/group_messaging_service.dart';
import '../../services/message_state_service.dart';
import '../../services/messaging_service.dart';
import '../../services/profile_media_service.dart';
import '../../services/safety_service.dart';
import '../../theme/app_theme.dart';
import 'chat_screen.dart';
import 'circle_conversation_screen.dart';
import 'create_group_screen.dart';
import 'group_chat_screen.dart';

typedef ConversationListLoader = Future<List<Map<String, dynamic>>> Function();

typedef GroupConversationListLoader = Future<List<GroupConversationSummary>>
    Function();

/// Loads the subset of [uids] the backend projects as "Active now" for
/// the signed-in viewer (Cycle 4 §4.1). Uids the viewer may not see are
/// absent from the result — there is no per-person negative signal.
typedef ActiveNowLoader = Future<Set<String>> Function(List<String> uids);

typedef OpenConversationAction = Future<void> Function({
  required String conversationId,
  required String otherUid,
  required String otherDisplayName,
});

typedef OpenGroupConversationAction = Future<void> Function({
  required String circleId,
  required String circleName,
});

typedef GroupInviteListLoader = Future<List<GroupChatInviteSummary>> Function();

typedef GroupInviteRespondAction = Future<void> Function({
  required String inviteId,
  required bool accept,
});

typedef OpenGroupChatAction = Future<void> Function({
  required String groupId,
  required String groupName,
});

typedef OpenCreateGroupAction = Future<void> Function();

typedef EnsureConversationAction = Future<String> Function(String otherUid);

typedef PickerPhotoLoader = Future<List<VisibleProfilePhoto>> Function(
    String ownerUid);

/// The connections a member may start (or resume) a 1:1 chat with,
/// from the same source of truth the conversation list and the
/// profile Message action use: the trusted connections list itself
/// (the `listMyConnections` view, which returns active matches only
/// and already excludes blocks in either direction), minus anyone
/// the member has blocked. Co-members who are not connections are
/// never in this list, so they can never appear in the picker. The
/// `active` check is defensive only — an ended connection's match
/// is inactive, so the backend never returns one; it mirrors the
/// backend's own active-only guard if a stale payload ever carries
/// the flag.
List<Map<String, dynamic>> messageableConnections(
  List<Map<String, dynamic>> connections,
  Set<String> blockedUids,
) {
  final seen = <String>{};
  final eligible = <Map<String, dynamic>>[];
  for (final profile in connections) {
    final uid = profile['uid']?.toString().trim() ?? '';
    if (uid.isEmpty || blockedUids.contains(uid) || !seen.add(uid)) {
      continue;
    }
    if (profile['active'] == false) continue;
    eligible.add(profile);
  }
  return eligible;
}

class MessagesScreen extends StatefulWidget {
  const MessagesScreen({
    super.key,
    this.loadConnections,
    this.loadBlockedUsers,
    this.openConversation,
    this.loadGroupConversations,
    this.openGroupConversation,
    this.loadActiveNowUids,
    this.ensureConversation,
    this.loadVisiblePhotos,
    this.loadGroupInvites,
    this.respondToGroupInvite,
    this.openGroupChat,
    this.openCreateGroup,
  });

  final ConversationListLoader? loadConnections;
  final ConversationListLoader? loadBlockedUsers;
  final OpenConversationAction? openConversation;
  final GroupConversationListLoader? loadGroupConversations;
  final OpenGroupConversationAction? openGroupConversation;
  final ActiveNowLoader? loadActiveNowUids;
  final EnsureConversationAction? ensureConversation;
  final PickerPhotoLoader? loadVisiblePhotos;
  final GroupInviteListLoader? loadGroupInvites;
  final GroupInviteRespondAction? respondToGroupInvite;
  final OpenGroupChatAction? openGroupChat;
  final OpenCreateGroupAction? openCreateGroup;

  @override
  State<MessagesScreen> createState() => _MessagesScreenState();
}

class _MessagesScreenState extends State<MessagesScreen> {
  late final ConnectionService _connections;
  late final SafetyService _safety;
  GroupMessagingService? _groupMessaging;
  ProfileMediaService? _media;
  late Future<List<Map<String, dynamic>>> _future;
  bool _startingConversation = false;

  /// Peers the backend currently projects as "Active now" for this
  /// viewer. Empty until a projection lands, and empty is also the
  /// correct steady state whenever nobody is entitled-and-active: the
  /// list shows presence only as a positive signal (§4.1).
  Set<String> _activeNowUids = const {};

  /// The signed-in member's pending group invites, loaded with the
  /// conversation rows. Accepting one joins the group (it appears
  /// as a row after the reload); declining removes the invite and
  /// nothing else changes for the member.
  List<GroupChatInviteSummary> _groupInvites = const [];

  @override
  void initState() {
    super.initState();
    if (widget.loadConnections == null) {
      _connections = ConnectionService();
    }
    if (widget.loadBlockedUsers == null) {
      _safety = SafetyService();
    }
    _future = _startLoad();
  }

  Future<List<Map<String, dynamic>>> _startLoad() async {
    // Photo URLs are short-lived — the backend signs them for 120
    // seconds — so each list load re-resolves row faces instead of
    // keeping a previous load's URLs for the life of the screen.
    // That is the same lifetime the new-message picker's per-open
    // photo cache has.
    _rowPhotoFutures.clear();
    final conversations = await _loadConversations();
    // Presence never blocks the list: the rows render first, and the
    // "Active now" lines land when the projection returns.
    unawaited(_loadPresence(conversations));
    return conversations;
  }

  Future<void> _loadPresence(List<Map<String, dynamic>> conversations) async {
    final uids = conversations
        .map((profile) => profile['uid']?.toString().trim() ?? '')
        .where((uid) => uid.isNotEmpty)
        .toList(growable: false);
    if (uids.isEmpty) return;
    try {
      final injected = widget.loadActiveNowUids;
      final Set<String> active;
      if (injected != null) {
        active = await injected(uids);
      } else if (widget.loadConnections == null) {
        // Production path only: injected list loaders in tests stand in
        // for the whole backend, so presence stays unloaded there unless
        // a presence loader is injected too.
        active = await MessageStateService().loadActiveNowPeers(uids);
      } else {
        return;
      }
      if (mounted) setState(() => _activeNowUids = active);
    } catch (_) {
      // Presence is a positive-only signal; a failed projection simply
      // shows nothing, which is indistinguishable from "not active".
    }
  }

  Future<List<Map<String, dynamic>>> _loadConnectionMaps() =>
      widget.loadConnections != null
          ? widget.loadConnections!()
          : _connections.loadConnections();

  Future<List<Map<String, dynamic>>> _loadBlockedMaps() =>
      widget.loadBlockedUsers != null
          ? widget.loadBlockedUsers!()
          : _safety.listBlockedUsers();

  Future<List<VisibleProfilePhoto>> _loadPickerPhotos(String ownerUid) {
    final injected = widget.loadVisiblePhotos;
    if (injected != null) {
      return Future.sync(() => injected(ownerUid));
    }
    return Future.sync(
      () => (_media ??= ProfileMediaService()).listVisiblePhotos(ownerUid),
    );
  }

  /// Photo lookups for one-to-one conversation rows, keyed by the
  /// other member's uid and cached across the rebuilds of one list
  /// load: the new-message picker resolves faces through the same
  /// loader, and a rebuild never refetches a face the current load
  /// already asked for. [_startLoad] clears the cache on every
  /// load, because the photo URLs it holds expire quickly.
  final Map<String, Future<List<VisibleProfilePhoto>>> _rowPhotoFutures = {};

  Future<List<VisibleProfilePhoto>> _photosFor(String uid) {
    if (uid.isEmpty) {
      return Future.value(const <VisibleProfilePhoto>[]);
    }
    return _rowPhotoFutures.putIfAbsent(uid, () => _loadPickerPhotos(uid));
  }

  Future<GroupConversationData> _loadGroupConversationData() async {
    try {
      if (widget.loadGroupConversations != null) {
        final rows = await widget.loadGroupConversations!();
        final invites = widget.loadGroupInvites != null
            ? await widget.loadGroupInvites!()
            : const <GroupChatInviteSummary>[];
        return GroupConversationData(
          conversations: rows,
          groupInvites: invites,
        );
      }
      // Constructed lazily inside the guard: group rows are additive,
      // and a group load failure must never take down the one-to-one
      // conversation list.
      _groupMessaging ??= GroupMessagingService();
      return await _groupMessaging!.listMyGroupConversationData();
    } catch (_) {
      return const GroupConversationData(
        conversations: [],
        groupInvites: [],
      );
    }
  }

  Future<List<Map<String, dynamic>>> _loadConversations() async {
    final connectionFuture = _loadConnectionMaps();
    final blockedFuture = _loadBlockedMaps();
    final groupFuture = _loadGroupConversationData();

    final results = await Future.wait<List<Map<String, dynamic>>>([
      connectionFuture,
      blockedFuture,
    ]);
    final groupData = await groupFuture;
    if (mounted) {
      setState(() => _groupInvites = groupData.groupInvites);
    } else {
      _groupInvites = groupData.groupInvites;
    }
    final groupRows = groupData.conversations
        .map((summary) => summary.toListRow())
        .toList(growable: false);

    final connections = results[0];
    final blockedUids = results[1]
        .map((item) => item['blockedUid']?.toString().trim() ?? '')
        .where((uid) => uid.isNotEmpty)
        .toSet();

    final conversations = connections.where((profile) {
      final otherUid = profile['uid']?.toString().trim() ?? '';
      final conversationId = profile['conversationId']?.toString().trim() ?? '';

      if (otherUid.isEmpty || blockedUids.contains(otherUid)) {
        return false;
      }

      return conversationId.isNotEmpty;
    }).toList();

    conversations.addAll(groupRows);
    conversations.sort((a, b) {
      final aTime = (a['lastMessageAtMs'] as num?)?.toInt() ?? 0;
      final bTime = (b['lastMessageAtMs'] as num?)?.toInt() ?? 0;
      return bTime.compareTo(aTime);
    });
    return conversations;
  }

  Future<void> _refresh() async {
    final next = _startLoad();
    setState(() {
      _future = next;
    });
    await next;
  }

  /// Opens a conversation and reloads the list when it returns, so
  /// a conversation started from the picker joins the list (and a
  /// blocked or ended one leaves it) without a tab switch.
  Future<void> _openConversation({
    required String conversationId,
    required String otherUid,
    required String otherDisplayName,
  }) async {
    final injectedOpen = widget.openConversation;
    if (injectedOpen != null) {
      await injectedOpen(
        conversationId: conversationId,
        otherUid: otherUid,
        otherDisplayName: otherDisplayName,
      );
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ChatScreen(
            conversationId: conversationId,
            otherUid: otherUid,
            otherDisplayName: otherDisplayName,
          ),
        ),
      );
    }

    if (!mounted) return;
    await _refresh();
  }

  /// Starts (or resumes) the 1:1 conversation with a person picked
  /// in the new-message picker. A trusted existing conversation ID
  /// is reused first — exactly one conversation per pair — and the
  /// existing `createConversation` path (through
  /// [MessagingService.ensureConversation]) runs only when the
  /// connection has no conversation yet: the same order the profile
  /// Message action uses.
  Future<void> _startConversation(Map<String, dynamic> person) async {
    if (_startingConversation) return;
    final otherUid = person['uid']?.toString().trim() ?? '';
    if (otherUid.isEmpty) return;
    final rawName = person['displayName']?.toString().trim() ?? '';
    final name = rawName.isEmpty ? 'Polycircle connection' : rawName;

    setState(() => _startingConversation = true);
    try {
      var conversationId = person['conversationId']?.toString().trim() ?? '';
      if (conversationId.isEmpty) {
        final injectedEnsure = widget.ensureConversation;
        conversationId = injectedEnsure != null
            ? await injectedEnsure(otherUid)
            : await MessagingService().ensureConversation(otherUid);
      }
      if (!mounted) return;
      await _openConversation(
        conversationId: conversationId,
        otherUid: otherUid,
        otherDisplayName: name,
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not open this conversation right now.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _startingConversation = false);
    }
  }

  Future<void> _openNewMessagePicker() async {
    final person = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => AppTheme.darkModal(_NewMessagePicker(
        loadConnections: _loadConnectionMaps,
        loadBlockedUsers: _loadBlockedMaps,
        loadVisiblePhotos: _loadPickerPhotos,
      )),
    );
    if (person == null || !mounted) return;
    await _startConversation(person);
  }

  /// Opens a free-form group chat and reloads the list on return,
  /// so membership or invite changes made inside it land here.
  Future<void> _openGroupChat({
    required String groupId,
    required String groupName,
  }) async {
    final injectedOpen = widget.openGroupChat;
    if (injectedOpen != null) {
      await injectedOpen(groupId: groupId, groupName: groupName);
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => GroupChatScreen(
            groupId: groupId,
            groupName: groupName,
          ),
        ),
      );
    }
    if (!mounted) return;
    await _refresh();
  }

  /// Opens the create-group screen; on return the list reloads so
  /// a freshly created group appears with its Group label.
  Future<void> _openCreateGroup() async {
    final injectedOpen = widget.openCreateGroup;
    if (injectedOpen != null) {
      await injectedOpen();
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute<bool>(
          builder: (_) => const CreateGroupScreen(),
        ),
      );
    }
    if (!mounted) return;
    await _refresh();
  }

  /// Answers a pending group invite. Accepting joins the group,
  /// which appears as a row after the reload; declining removes
  /// the invite row and nothing else changes for this member.
  Future<void> _respondToGroupInvite(
    GroupChatInviteSummary invite,
    bool accept,
  ) async {
    try {
      final injectedRespond = widget.respondToGroupInvite;
      if (injectedRespond != null) {
        await injectedRespond(inviteId: invite.inviteId, accept: accept);
      } else {
        _groupMessaging ??= GroupMessagingService();
        await _groupMessaging!.respondToGroupChatInvite(
          inviteId: invite.inviteId,
          accept: accept,
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not respond to this invite right now.'),
          ),
        );
      }
      return;
    }
    if (!mounted) return;
    await _refresh();
  }

  String _previewFor(Map<String, dynamic> profile) {
    for (final key in const [
      'lastMessagePreview',
      'lastMessageText',
      'lastMessage',
    ]) {
      final value = profile[key]?.toString().trim() ?? '';
      if (value.isNotEmpty) return value;
    }
    final structure = profile['relationshipStructure']?.toString().trim() ?? '';
    return structure.isEmpty ? 'Open conversation' : structure;
  }

  String _formatConversationTime(Object? rawMillis) {
    if (rawMillis is! num) return '';
    final millis = rawMillis.toInt();
    if (millis <= 0) return '';

    final value = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final date = DateTime(value.year, value.month, value.day);
    final difference = today.difference(date).inDays;

    if (difference == 0) {
      final hour = value.hour == 0
          ? 12
          : value.hour > 12
              ? value.hour - 12
              : value.hour;
      final minute = value.minute.toString().padLeft(2, '0');
      final period = value.hour >= 12 ? 'PM' : 'AM';
      return '$hour:$minute $period';
    }
    if (difference == 1) return 'Yesterday';
    if (difference >= 0 && difference < 7) {
      return const [
        'Mon',
        'Tue',
        'Wed',
        'Thu',
        'Fri',
        'Sat',
        'Sun',
      ][value.weekday - 1];
    }
    return '${value.month}/${value.day}/${value.year.toString().substring(2)}';
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return const _ConversationLoadingState();
        }
        if (snapshot.hasError) {
          return _ConversationStateView(
            icon: Icons.cloud_off_outlined,
            title: 'Could not load conversations',
            message:
                'Your connections are still safe. Check your connection and try again.',
            action: FilledButton.tonalIcon(
              onPressed: _refresh,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Try again'),
            ),
          );
        }

        final conversations = snapshot.data ?? const <Map<String, dynamic>>[];
        if (conversations.isEmpty && _groupInvites.isEmpty) {
          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
              children: [
                const SizedBox(height: 132),
                const _ConversationStateView(
                  icon: Icons.forum_outlined,
                  title: 'No conversations yet',
                  message:
                      'When you connect with someone, start a chat from My Circle.',
                  inline: true,
                ),
                const SizedBox(height: AppSpacing.lg),
                Center(
                  child: _NewMessageAction(
                    onPressed:
                        _startingConversation ? null : _openNewMessagePicker,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Center(
                  child: _NewGroupAction(onPressed: _openCreateGroup),
                ),
              ],
            ),
          );
        }

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.sm,
                AppSpacing.sm,
                AppSpacing.sm,
                0,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: _NewMessageAction(
                      onPressed:
                          _startingConversation ? null : _openNewMessagePicker,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: _NewGroupAction(onPressed: _openCreateGroup),
                  ),
                ],
              ),
            ),
            if (_groupInvites.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.sm,
                  AppSpacing.sm,
                  AppSpacing.sm,
                  0,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(left: AppSpacing.xs),
                      child: Text(
                        'Group invites',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    for (final invite in _groupInvites)
                      Padding(
                        padding: const EdgeInsets.only(
                          bottom: AppSpacing.xs,
                        ),
                        child: _GroupInviteTile(
                          invite: invite,
                          onAccept: () => _respondToGroupInvite(invite, true),
                          onDecline: () => _respondToGroupInvite(invite, false),
                        ),
                      ),
                  ],
                ),
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _refresh,
                child: ListView.separated(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.sm,
                    AppSpacing.sm,
                    AppSpacing.sm,
                    AppSpacing.xl,
                  ),
                  itemCount: conversations.length,
                  separatorBuilder: (_, __) =>
                      const SizedBox(height: AppSpacing.xs),
                  itemBuilder: (context, index) {
                    final profile = conversations[index];
                    if (profile['kind']?.toString() == 'group') {
                      final rawGroupId = profile['groupId']?.toString() ?? '';
                      final groupId = rawGroupId.isNotEmpty
                          ? rawGroupId
                          : profile['conversationId']?.toString() ?? '';
                      if (groupId.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      final groupName =
                          profile['title']?.toString().trim() ?? '';
                      final name = groupName.isEmpty ? 'Group chat' : groupName;
                      final preview = profile['lastMessagePreview']
                                  ?.toString()
                                  .trim()
                                  .isNotEmpty ==
                              true
                          ? profile['lastMessagePreview'].toString().trim()
                          : 'No messages yet';
                      return _ConversationRow(
                        name: name,
                        preview: preview,
                        timestamp:
                            _formatConversationTime(profile['lastMessageAtMs']),
                        kindLabel: 'Group',
                        onTap: () => _openGroupChat(
                          groupId: groupId,
                          groupName: name,
                        ),
                      );
                    }
                    if (profile['kind']?.toString() == 'circle') {
                      final circleId = profile['circleId']?.toString() ?? '';
                      if (circleId.isEmpty) return const SizedBox.shrink();
                      final circleName =
                          profile['title']?.toString().trim() ?? '';
                      final name = circleName.isEmpty ? 'Circle' : circleName;
                      final preview = profile['lastMessagePreview']
                                  ?.toString()
                                  .trim()
                                  .isNotEmpty ==
                              true
                          ? profile['lastMessagePreview'].toString().trim()
                          : 'No messages yet';
                      return _ConversationRow(
                        name: name,
                        preview: preview,
                        timestamp:
                            _formatConversationTime(profile['lastMessageAtMs']),
                        kindLabel: 'Circle',
                        onTap: () async {
                          final injectedOpen = widget.openGroupConversation;
                          if (injectedOpen != null) {
                            await injectedOpen(
                              circleId: circleId,
                              circleName: name,
                            );
                          } else {
                            await Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => CircleConversationScreen(
                                  circleId: circleId,
                                  circleName: name,
                                ),
                              ),
                            );
                          }
                          if (!mounted) return;
                          await _refresh();
                        },
                      );
                    }
                    final otherUid = profile['uid']?.toString() ?? '';
                    final conversationId =
                        profile['conversationId']?.toString() ?? '';
                    if (otherUid.isEmpty || conversationId.isEmpty) {
                      return const SizedBox.shrink();
                    }

                    final rawName =
                        profile['displayName']?.toString().trim() ?? '';
                    final name =
                        rawName.isEmpty ? 'Polycircle connection' : rawName;
                    final preview = _previewFor(profile);
                    final timestamp =
                        _formatConversationTime(profile['lastMessageAtMs']);

                    // Keyed by the conversation's identity: a refresh
                    // that replaces, reorders, or removes rows must
                    // never let a reused row element show the previous
                    // member's photo beside a new name. A row whose
                    // conversation stays in place keeps its element,
                    // so a same-person refresh can retain its own
                    // portrait while the re-resolved lookup is in
                    // flight; any other row starts from its own
                    // initial.
                    return _ConversationRow(
                      key: ValueKey<String>(
                        'conversation-row-$conversationId',
                      ),
                      name: name,
                      preview: preview,
                      timestamp: timestamp,
                      activeNow: _activeNowUids.contains(otherUid),
                      photoFuture: _photosFor(otherUid),
                      onTap: () => _openConversation(
                        conversationId: conversationId,
                        otherUid: otherUid,
                        otherDisplayName: name,
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ConversationRow extends StatelessWidget {
  const _ConversationRow({
    super.key,
    required this.name,
    required this.preview,
    required this.timestamp,
    required this.onTap,
    this.kindLabel,
    this.activeNow = false,
    this.photoFuture,
  });

  final String name;
  final String preview;
  final String timestamp;
  final VoidCallback onTap;
  final String? kindLabel;

  /// The other member's visible photos, for one-to-one rows only.
  /// Circle and group rows pass null: no single face stands for
  /// them, so they always keep the initial treatment. When the
  /// future resolves with a photo, the row shows the face; while
  /// it is loading, when there is no photo, and when the photo
  /// itself fails to load, the row keeps the initial gradient —
  /// the same photo-state pattern as the new-message picker.
  final Future<List<VisibleProfilePhoto>>? photoFuture;

  /// Cycle 4 §4.1: presence renders in this list as a dot PLUS the words
  /// "Active now" — never color alone — and only for peers the backend
  /// projected as entitled-and-active. It never sorts or decorates the
  /// row beyond this one line.
  final bool activeNow;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = PolycircleColors.of(context);
    final initial = name.characters.first.toUpperCase();

    final initialAvatar = Container(
      width: 52,
      height: 52,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppTheme.brandPurple, AppTheme.accentPink],
        ),
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      alignment: Alignment.center,
      child: Text(
        initial,
        style: theme.textTheme.titleLarge?.copyWith(
          color: Colors.white,
          fontWeight: FontWeight.w800,
        ),
      ),
    );

    return Semantics(
      button: true,
      label: [
        if (kindLabel != null) '$kindLabel conversation',
        'Conversation with $name',
        preview,
        if (activeNow) 'Active now',
        if (timestamp.isNotEmpty) timestamp,
      ].join(', '),
      child: Material(
        color: semantic.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          side: BorderSide(color: semantic.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 80),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
              child: Row(
                children: [
                  if (photoFuture == null)
                    initialAvatar
                  else
                    FutureBuilder<List<VisibleProfilePhoto>>(
                      future: photoFuture,
                      builder: (context, snapshot) {
                        final photos =
                            snapshot.data ?? const <VisibleProfilePhoto>[];
                        if (photos.isEmpty) return initialAvatar;
                        return ClipRRect(
                          borderRadius: BorderRadius.circular(AppRadius.lg),
                          child: Image.network(
                            photos.first.url.toString(),
                            width: 52,
                            height: 52,
                            fit: BoxFit.cover,
                            cacheWidth:
                                (128 * MediaQuery.devicePixelRatioOf(context))
                                    .ceil()
                                    .clamp(128, 512),
                            errorBuilder: (_, __, ___) => initialAvatar,
                          ),
                        );
                      },
                    ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  color: semantic.textPrimary,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            if (kindLabel != null) ...[
                              const SizedBox(width: AppSpacing.xs),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: AppSpacing.xs,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: semantic.surfaceMuted,
                                  borderRadius: BorderRadius.circular(
                                    AppRadius.pill,
                                  ),
                                  border: Border.all(
                                    color: semantic.border,
                                  ),
                                ),
                                child: Text(
                                  kindLabel!,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: semantic.textSecondary,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: AppSpacing.xxs),
                        Text(
                          preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: semantic.textSecondary,
                          ),
                        ),
                        if (activeNow) ...[
                          const SizedBox(height: AppSpacing.xxs),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: const BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: Color(0xFF2E7D32),
                                ),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                'Active now',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: semantic.textSecondary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (timestamp.isNotEmpty)
                        Text(
                          timestamp,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: semantic.textSecondary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      const SizedBox(height: AppSpacing.xs),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: semantic.textMuted,
                        semanticLabel: 'Open conversation',
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ConversationLoadingState extends StatelessWidget {
  const _ConversationLoadingState();

  @override
  Widget build(BuildContext context) {
    final semantic = PolycircleColors.of(context);
    return Semantics(
      label: 'Loading conversations',
      child: ListView.separated(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.all(AppSpacing.sm),
        itemCount: 5,
        separatorBuilder: (_, __) => const SizedBox(height: AppSpacing.xs),
        itemBuilder: (context, index) => Container(
          height: 80,
          padding: const EdgeInsets.all(AppSpacing.sm),
          decoration: BoxDecoration(
            color: semantic.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: semantic.border),
          ),
          child: Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: semantic.surfaceMuted,
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      height: 14,
                      width: 130,
                      decoration: BoxDecoration(
                        color: semantic.surfaceMuted,
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Container(
                      height: 11,
                      width: 210,
                      decoration: BoxDecoration(
                        color: semantic.surfaceRaised,
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ConversationStateView extends StatelessWidget {
  const _ConversationStateView({
    required this.icon,
    required this.title,
    required this.message,
    this.action,
    this.inline = false,
  });

  final IconData icon;
  final String title;
  final String message;
  final Widget? action;
  final bool inline;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = PolycircleColors.of(context);
    final content = Column(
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
    );

    if (inline) return content;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.xxl),
        child: content,
      ),
    );
  }
}

/// The labelled compose entry for the Messages tab. The label is
/// text, never icon-only, so a first-time member finds it without
/// opening a profile first.
class _NewMessageAction extends StatelessWidget {
  const _NewMessageAction({required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      onPressed: onPressed,
      icon: const Icon(Icons.edit_rounded),
      label: const Text('New message'),
    );
  }
}

/// The labelled group-creation entry, sitting alongside the 1:1
/// compose entry in the same visual language: text, never icon-only.
class _NewGroupAction extends StatelessWidget {
  const _NewGroupAction({required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: const Icon(Icons.group_add_rounded),
      label: const Text('New group'),
    );
  }
}

/// One pending group invite in the Messages list, with its Accept
/// and Decline actions. Declining removes this row and nothing else
/// changes for the member — the group stays invisible to them.
class _GroupInviteTile extends StatelessWidget {
  const _GroupInviteTile({
    required this.invite,
    required this.onAccept,
    required this.onDecline,
  });

  final GroupChatInviteSummary invite;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = PolycircleColors.of(context);
    final name = invite.groupName.isEmpty ? 'Group chat' : invite.groupName;
    final inviter = invite.inviterDisplayName;
    return Material(
      color: semantic.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        side: BorderSide(color: semantic.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: semantic.textPrimary,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    inviter.isEmpty ? 'Group invite' : 'Invited by $inviter',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: semantic.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            TextButton(
              onPressed: onDecline,
              child: const Text('Decline'),
            ),
            FilledButton.tonal(
              onPressed: onAccept,
              child: const Text('Accept'),
            ),
          ],
        ),
      ),
    );
  }
}

class _PickerData {
  const _PickerData({
    required this.connectionCount,
    required this.people,
  });

  /// Everyone the trusted connections list returned, before the
  /// picker filters anyone out. This is what tells the two empty
  /// states apart: no connections at all, versus connections that
  /// are all blocked or ended.
  final int connectionCount;
  final List<Map<String, dynamic>> people;
}

/// The 1:1 new-message picker: the member's confirmed connections
/// only, from the same loaders the conversation list uses. There
/// is deliberately no other people source here — Circle co-members
/// who are not connections cannot be picked.
class _NewMessagePicker extends StatefulWidget {
  const _NewMessagePicker({
    required this.loadConnections,
    required this.loadBlockedUsers,
    required this.loadVisiblePhotos,
  });

  final ConversationListLoader loadConnections;
  final ConversationListLoader loadBlockedUsers;
  final PickerPhotoLoader loadVisiblePhotos;

  @override
  State<_NewMessagePicker> createState() => _NewMessagePickerState();
}

class _NewMessagePickerState extends State<_NewMessagePicker> {
  late Future<_PickerData> _future;
  final Map<String, Future<List<VisibleProfilePhoto>>> _photoFutures = {};

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<_PickerData> _load() async {
    final results = await Future.wait<List<Map<String, dynamic>>>([
      widget.loadConnections(),
      widget.loadBlockedUsers(),
    ]);
    final connections = results[0];
    final blockedUids = results[1]
        .map((item) => item['blockedUid']?.toString().trim() ?? '')
        .where((uid) => uid.isNotEmpty)
        .toSet();
    return _PickerData(
      connectionCount: connections.length,
      people: messageableConnections(connections, blockedUids),
    );
  }

  Future<void> _retry() async {
    final next = _load();
    setState(() {
      _future = next;
    });
    await next;
  }

  Future<List<VisibleProfilePhoto>> _photosFor(String uid) {
    if (uid.isEmpty) {
      return Future.value(const <VisibleProfilePhoto>[]);
    }
    return _photoFutures.putIfAbsent(
      uid,
      () => Future.sync(() => widget.loadVisiblePhotos(uid)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = PolycircleColors.of(context);
    final colors = theme.colorScheme;

    return Material(
      color: semantic.surface,
      borderRadius: const BorderRadius.vertical(
        top: Radius.circular(AppRadius.xl),
      ),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.72,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: AppSpacing.sm),
              Align(
                alignment: Alignment.center,
                child: Container(
                  width: 42,
                  height: 5,
                  decoration: BoxDecoration(
                    color: colors.outlineVariant,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.xl,
                  AppSpacing.md,
                  AppSpacing.sm,
                  0,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'New message',
                        style: theme.textTheme.titleLarge?.copyWith(
                          color: semantic.textPrimary,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.xl,
                  0,
                  AppSpacing.xl,
                  AppSpacing.sm,
                ),
                child: Text(
                  'Choose a connection to chat with.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: semantic.textSecondary,
                  ),
                ),
              ),
              Expanded(
                child: FutureBuilder<_PickerData>(
                  future: _future,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting &&
                        !snapshot.hasData) {
                      return const Center(
                        child: CircularProgressIndicator(
                          semanticsLabel: 'Loading connections',
                        ),
                      );
                    }
                    if (snapshot.hasError) {
                      return _ConversationStateView(
                        icon: Icons.cloud_off_outlined,
                        title: 'Could not load your connections',
                        message:
                            'Your connections are still safe. Check your connection and try again.',
                        action: FilledButton.tonalIcon(
                          onPressed: _retry,
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('Try again'),
                        ),
                      );
                    }

                    final data = snapshot.data ??
                        const _PickerData(connectionCount: 0, people: []);
                    if (data.people.isEmpty) {
                      if (data.connectionCount == 0) {
                        return const _ConversationStateView(
                          icon: Icons.people_outline_rounded,
                          title: 'No connections yet',
                          message:
                              'Connect with someone first — find people in Discover or My Circle, then start a chat here.',
                        );
                      }
                      return const _ConversationStateView(
                        icon: Icons.people_outline_rounded,
                        title: 'No one available to message',
                        message:
                            'Blocked or ended connections do not appear here.',
                      );
                    }

                    return ListView.builder(
                      padding: const EdgeInsets.only(bottom: AppSpacing.xl),
                      itemCount: data.people.length,
                      itemBuilder: (context, index) {
                        final person = data.people[index];
                        final uid = person['uid']?.toString() ?? '';
                        final rawName =
                            person['displayName']?.toString().trim() ?? '';
                        final name =
                            rawName.isEmpty ? 'Polycircle connection' : rawName;
                        return ListTile(
                          leading: _PickerAvatar(
                            name: name,
                            photoFuture: _photosFor(uid),
                          ),
                          title: Text(name),
                          subtitle: const Text('Connected to you'),
                          trailing: Icon(
                            Icons.chevron_right_rounded,
                            color: semantic.textMuted,
                            semanticLabel: 'Message $name',
                          ),
                          onTap: () => Navigator.of(context).pop(person),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A picker's face for one connection, following the same
/// photo-state pattern as My Circle: the visible photo when there
/// is one, and the member's initial otherwise — including when the
/// photo itself fails to load.
class _PickerAvatar extends StatelessWidget {
  const _PickerAvatar({
    required this.name,
    required this.photoFuture,
  });

  final String name;
  final Future<List<VisibleProfilePhoto>> photoFuture;

  Widget _fallback(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: colors.secondaryContainer,
      child: Center(
        child: Text(
          name.characters.first.toUpperCase(),
          style: Theme.of(context).textTheme.titleLarge?.copyWith(
                color: colors.onSecondaryContainer,
                fontWeight: FontWeight.w800,
              ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 48,
      child: ClipOval(
        child: FutureBuilder<List<VisibleProfilePhoto>>(
          future: photoFuture,
          builder: (context, snapshot) {
            final photos = snapshot.data ?? const <VisibleProfilePhoto>[];
            if (photos.isNotEmpty) {
              return Image.network(
                photos.first.url.toString(),
                width: double.infinity,
                height: double.infinity,
                fit: BoxFit.cover,
                cacheWidth: (128 * MediaQuery.devicePixelRatioOf(context))
                    .ceil()
                    .clamp(128, 512),
                errorBuilder: (_, __, ___) => _fallback(context),
              );
            }
            return _fallback(context);
          },
        ),
      ),
    );
  }
}
