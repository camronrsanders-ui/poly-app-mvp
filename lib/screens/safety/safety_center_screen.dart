import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../config/feature_flags.dart';
import '../../content/learn_content.dart';
import '../../services/profile_photo_moderation_service.dart';
import '../../services/safety_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/sky_app_bar.dart';
import '../learn/learn_screen.dart';
import 'profile_photo_moderation_screen.dart';

typedef BlockedUsersLoader = Future<List<Map<String, dynamic>>> Function();
typedef UnblockMemberAction = Future<void> Function(String uid);
typedef ModeratorAccessCheck = Future<bool> Function();

class SafetyCenterScreen extends StatelessWidget {
  const SafetyCenterScreen({
    super.key,
    this.moderatorAccessCheck,
  });

  /// Overrides the moderator-claim check that gates the photo
  /// moderation entry. Production leaves this null: the entry asks
  /// [ProfilePhotoModerationService] and renders only when the
  /// signed-in account holds a moderator claim.
  @visibleForTesting
  final ModeratorAccessCheck? moderatorAccessCheck;

  /// Opens a tel: or sms: URI outside the app (dialer or the
  /// member's messaging app). If the device cannot handle it, say so
  /// plainly — the contact text stays visible on screen either way.
  /// Mirrors the Learn screen's launcher.
  Future<void> _launchUri(BuildContext context, String uri) async {
    var launched = false;
    try {
      launched = await launchUrl(
        Uri.parse(uri),
        mode: LaunchMode.externalApplication,
      );
    } on Exception {
      launched = false;
    }
    if (!launched && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not open that on this device.'),
        ),
      );
    }
  }

  Widget _crisisRow(BuildContext context, CrisisResource resource) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(resource.name, style: theme.textTheme.titleSmall),
        const SizedBox(height: 2),
        SelectableText(
          resource.contact,
          style: theme.textTheme.titleSmall?.copyWith(
            color: theme.colorScheme.primary,
          ),
        ),
        const SizedBox(height: 2),
        Text(resource.note, style: theme.textTheme.bodySmall),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final action in resource.actions)
              FilledButton.tonalIcon(
                onPressed: () => _launchUri(context, action.uri),
                icon: Icon(
                  action.uri.startsWith('sms:')
                      ? Icons.sms_outlined
                      : Icons.call_outlined,
                  size: 18,
                ),
                label: Text(action.label),
              ),
          ],
        ),
      ],
    );
  }

  /// Crisis help comes first in the Safety Center: a member in
  /// danger must reach a crisis line without scrolling past the
  /// explainer cards. The resources are the canonical Learn ones
  /// ([LearnContent.crisisResources]) — one source of truth, so this
  /// screen can never drift from Get Help.
  Widget _crisisHelpCard(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 18),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.favorite_outline, size: 26),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    LearnContent.helpCardHeading,
                    style: theme.textTheme.titleLarge,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(LearnContent.helpCardIntro),
            const Divider(height: 24),
            for (var i = 0; i < LearnContent.crisisResources.length; i++) ...[
              if (i > 0) const SizedBox(height: 12),
              _crisisRow(context, LearnContent.crisisResources[i]),
            ],
            const SizedBox(height: 10),
            Text(
              'Tap a button to call or text. You can also tap and hold '
              'a contact to copy it. In an emergency, call your local '
              'emergency number.',
              style: theme.textTheme.bodySmall,
            ),
            if (FeatureFlags.learnEnabled) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const LearnPage()),
                ),
                icon: const Icon(Icons.menu_book_outlined),
                label: const Text('Get help & learn'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _section(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String body,
  }) {
    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 26),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 6),
                  Text(body),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The staff entry is opportunistic chrome: if the claim check
  /// cannot even run (for example, Firebase is not ready), the entry
  /// stays hidden. The moderation callables re-check the claim
  /// server-side on every call regardless.
  Future<bool> _moderatorAccess() async {
    try {
      return await ProfilePhotoModerationService().hasModeratorAccess();
    } catch (_) {
      return false;
    }
  }

  Widget _moderatorEntry(BuildContext context) {
    final accessCheck = moderatorAccessCheck;
    return FutureBuilder<bool>(
      future: accessCheck != null ? accessCheck() : _moderatorAccess(),
      builder: (context, snapshot) {
        if (snapshot.data != true) return const SizedBox.shrink();
        return Card(
          margin: const EdgeInsets.only(bottom: 18),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.admin_panel_settings_outlined),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Photo moderation',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                const Text(
                  'This entry appears only on accounts with a moderator role. Pending profile photos are reviewed here before they can appear on profiles.',
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const ProfilePhotoModerationScreen(),
                    ),
                  ),
                  icon: const Icon(Icons.photo_filter_outlined),
                  label: const Text('Review pending profile photos'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: const SkyAppBar(title: Text('Safety center')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          _crisisHelpCard(context),
          Text(
            'Your boundaries are part of the product',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 8),
          const Text(
            'Polycircle is built for consensual adult connections. A match never means consent to sexual messages, intimate media, meeting in person, or continued contact.',
          ),
          const SizedBox(height: 20),
          _moderatorEntry(context),
          _section(
            context,
            icon: Icons.block,
            title: 'Block at any time',
            body:
                'Blocking ends interaction through Polycircle. Existing connection and chat access are closed, and any private-media access is revoked. Unblocking does not automatically restore them.',
          ),
          OutlinedButton.icon(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const BlockedMembersScreen()),
            ),
            icon: const Icon(Icons.manage_accounts_outlined),
            label: const Text('Manage blocked members'),
          ),
          const SizedBox(height: 14),
          _section(
            context,
            icon: Icons.link_off,
            title: 'End a connection',
            body:
                'Ending a connection closes the chat and revokes private-media sharing in both directions. The person will not silently reappear in Discover through the current reconnect flow.',
          ),
          _section(
            context,
            icon: Icons.flag_outlined,
            title: 'Report concerning behavior',
            body:
                'Profiles and chats include reporting controls for harassment, threats or violence, child-safety or underage concerns, sexual or non-consensual content, hate speech, fake profiles, scams/spam, misrepresentation, and other safety concerns. Report details are not blocked by the normal posting filter, so you can describe what happened for moderation review.',
          ),
          _section(
            context,
            icon: Icons.filter_alt_outlined,
            title: 'Severe content is blocked before posting',
            body:
                'Polycircle blocks narrow, high-confidence patterns such as direct violent threats and dating or sexual solicitation involving minors before profile text, Circle text, or messages are posted. Broader context still requires reporting and human moderation.',
          ),
          _section(
            context,
            icon: Icons.lock_outline,
            title: 'Private media stays gated',
            body:
                'Private Vault is not available until its additional consent, moderation, retention, and security requirements pass. When enabled, sharing will require explicit consent and protected delivery.',
          ),
          _section(
            context,
            icon: Icons.photo_outlined,
            title: 'Profile photos are protected',
            body:
                'Profile photos use a protected processing and review flow. Other permitted members receive short-lived access instead of permanent public Storage links.',
          ),
          _section(
            context,
            icon: Icons.location_off_outlined,
            title: 'Keep location coarse',
            body:
                'The current profile uses city and region rather than publishing exact location. Share only the location detail you are comfortable putting on your profile.',
          ),
          _section(
            context,
            icon: Icons.people_outline,
            title: 'Relationship descriptions are not verification',
            body:
                'A relationship card describes the account owner’s view. Naming another person does not mean that person has confirmed the relationship or consented to be represented.',
          ),
          _section(
            context,
            icon: Icons.no_accounts_outlined,
            title: 'Adults only',
            body:
                'Polycircle is for people age 18 and older. Sexual or romantic exploitation of minors and sexual content involving minors are prohibited. If a profile or conversation suggests someone is underage, use the child-safety / underage report reason.',
          ),
          const SizedBox(height: 8),
          const Text(
            'Polycircle’s block and report tools are product safety controls, not emergency services. If you are in immediate danger, call your local emergency number — the crisis lines at the top of this screen are free, confidential, and available any time.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

@visibleForTesting
class BlockedMembersScreen extends StatefulWidget {
  const BlockedMembersScreen({
    super.key,
    this.loadBlockedUsers,
    this.unblockMember,
  }) : assert(
          (loadBlockedUsers == null) == (unblockMember == null),
          'loadBlockedUsers and unblockMember must be supplied together.',
        );

  final BlockedUsersLoader? loadBlockedUsers;
  final UnblockMemberAction? unblockMember;

  @override
  State<BlockedMembersScreen> createState() => _BlockedMembersScreenState();
}

class _BlockedMembersScreenState extends State<BlockedMembersScreen> {
  late final BlockedUsersLoader _loadBlockedUsers;
  late final UnblockMemberAction _unblockMember;
  late Future<List<Map<String, dynamic>>> _future;
  final Set<String> _working = {};

  @override
  void initState() {
    super.initState();

    final injectedLoader = widget.loadBlockedUsers;
    final injectedUnblock = widget.unblockMember;

    if (injectedLoader != null && injectedUnblock != null) {
      _loadBlockedUsers = injectedLoader;
      _unblockMember = injectedUnblock;
    } else {
      final safety = SafetyService();
      _loadBlockedUsers = safety.listBlockedUsers;
      _unblockMember = safety.unblockUser;
    }

    _future = _loadBlockedUsers();
  }

  Future<void> _refresh() async {
    final next = _loadBlockedUsers();
    setState(() => _future = next);
    await next;
  }

  Future<void> _unblock(Map<String, dynamic> block) async {
    final uid = block['blockedUid']?.toString() ?? '';
    if (uid.isEmpty || _working.contains(uid)) return;
    final name = block['displayName']?.toString().trim() ?? '';
    final label = name.isEmpty ? 'this member' : name;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AppTheme.darkModal(AlertDialog(
        title: Text('Unblock $label?'),
        content: const Text(
          'Unblocking allows future eligible interaction, but it does not restore a previous match, conversation, or private-media access.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Unblock')),
        ],
      )),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _working.add(uid));
    try {
      await _unblockMember(uid);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$label unblocked.')));
      await _refresh();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Could not unblock this member right now.')),
        );
      }
    } finally {
      if (mounted) setState(() => _working.remove(uid));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: const SkyAppBar(title: Text('Blocked members')),
        body: FutureBuilder<List<Map<String, dynamic>>>(
          future: _future,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting &&
                !snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.error_outline, size: 48),
                      const SizedBox(height: 12),
                      const Text('Could not load blocked members.',
                          textAlign: TextAlign.center),
                      const SizedBox(height: 12),
                      TextButton(
                          onPressed: _refresh, child: const Text('Try again')),
                    ],
                  ),
                ),
              );
            }

            final blocks = snapshot.data ?? const <Map<String, dynamic>>[];
            if (blocks.isEmpty) {
              return RefreshIndicator(
                onRefresh: _refresh,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: const [
                    SizedBox(height: 180),
                    Icon(Icons.check_circle_outline, size: 56),
                    SizedBox(height: 12),
                    Text('No blocked members', textAlign: TextAlign.center),
                  ],
                ),
              );
            }

            return RefreshIndicator(
              onRefresh: _refresh,
              child: ListView.separated(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                itemCount: blocks.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final block = blocks[index];
                  final uid = block['blockedUid']?.toString() ?? '';
                  final rawName = block['displayName']?.toString().trim() ?? '';
                  final name = rawName.isEmpty ? 'Blocked member' : rawName;
                  final working = uid.isNotEmpty && _working.contains(uid);
                  // A hand-built row instead of a ListTile: the text column
                  // must be able to compress on narrow screens. As a
                  // ListTile this row overflowed horizontally by 101px at
                  // the 320dp-wide CI Android viewport once a member was
                  // actually blocked (PR #70's first CI run) — the same
                  // failure would hit real narrow Android phones. The
                  // Expanded column ellipsizes the name and wraps the
                  // subtitle, so the Unblock action always stays on screen.
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                    child: Row(
                      children: [
                        const CircleAvatar(child: Icon(Icons.block)),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Previous connections and private access stay closed.',
                                style: Theme.of(context)
                                    .textTheme
                                    .bodyMedium
                                    ?.copyWith(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurfaceVariant,
                                    ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: working || uid.isEmpty
                              ? null
                              : () => _unblock(block),
                          child: working
                              ? const SizedBox.square(
                                  dimension: 18,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2))
                              : const Text('Unblock'),
                        ),
                      ],
                    ),
                  );
                },
              ),
            );
          },
        ),
      );
}
