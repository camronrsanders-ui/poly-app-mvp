import 'package:flutter/material.dart';

import '../../services/connection_service.dart';
import '../../services/group_messaging_service.dart';
import '../../services/safety_service.dart';
import '../../services/ugc_text_policy.dart';
import '../../theme/app_theme.dart';
import 'messages_screen.dart';

typedef CreateGroupAction = Future<String> Function({
  required String name,
  required List<String> inviteeUids,
});

typedef CreateGroupConnectionsLoader = Future<List<Map<String, dynamic>>>
    Function();

/// Creates a free-form group chat (spec §5c.2): a name plus a
/// multi-select of the creator's confirmed connections. Creating
/// the group sends each selected connection a pending invite —
/// nobody becomes a member until they accept.
class CreateGroupScreen extends StatefulWidget {
  const CreateGroupScreen({
    super.key,
    this.loadConnections,
    this.loadBlockedUsers,
    this.createAction,
  });

  final CreateGroupConnectionsLoader? loadConnections;
  final CreateGroupConnectionsLoader? loadBlockedUsers;
  final CreateGroupAction? createAction;

  @override
  State<CreateGroupScreen> createState() => _CreateGroupScreenState();
}

class _CreateGroupScreenState extends State<CreateGroupScreen> {
  final TextEditingController _nameController = TextEditingController();
  late Future<List<Map<String, dynamic>>> _future;
  final Set<String> _selected = <String>{};
  bool _creating = false;

  @override
  void initState() {
    super.initState();
    _future = _load();
    _nameController.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _load() async {
    final results = await Future.wait<List<Map<String, dynamic>>>([
      widget.loadConnections != null
          ? widget.loadConnections!()
          : ConnectionService().loadConnections(),
      widget.loadBlockedUsers != null
          ? widget.loadBlockedUsers!()
          : SafetyService().listBlockedUsers(),
    ]);
    final blockedUids = results[1]
        .map((item) => item['blockedUid']?.toString().trim() ?? '')
        .where((uid) => uid.isNotEmpty)
        .toSet();
    return messageableConnections(results[0], blockedUids);
  }

  String get _name =>
      _nameController.text.trim().replaceAll(RegExp(r'\s+'), ' ');

  bool get _nameValid =>
      _name.isNotEmpty &&
      _name.length <= 80 &&
      UgcTextPolicy.violationFor(_name) == null;

  bool get _canCreate =>
      _nameValid && _selected.isNotEmpty && !_creating;

  Future<void> _create() async {
    if (!_canCreate) return;
    setState(() => _creating = true);
    try {
      if (widget.createAction != null) {
        await widget.createAction!(
          name: _name,
          inviteeUids: _selected.toList(growable: false),
        );
      } else {
        await GroupMessagingService().createGroupChat(
          name: _name,
          inviteeUids: _selected.toList(growable: false),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not create this group. Try again.'),
          ),
        );
        setState(() => _creating = false);
      }
      return;
    }
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = PolycircleColors.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('New group')),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.lg,
              AppSpacing.lg,
              AppSpacing.sm,
            ),
            child: TextField(
              controller: _nameController,
              maxLength: 80,
              decoration: const InputDecoration(
                labelText: 'Group name',
                hintText: 'Name this group',
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.sm,
              AppSpacing.lg,
              AppSpacing.xs,
            ),
            child: Text(
              'Invite your connections',
              style: theme.textTheme.titleMedium?.copyWith(
                color: semantic.textPrimary,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              0,
              AppSpacing.lg,
              AppSpacing.sm,
            ),
            child: Text(
              'They join only if they accept the invite.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: semantic.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: FutureBuilder<List<Map<String, dynamic>>>(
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
                  return const Center(
                    child: Text('Could not load your connections.'),
                  );
                }
                final people =
                    snapshot.data ?? const <Map<String, dynamic>>[];
                if (people.isEmpty) {
                  return const Center(
                    child: Padding(
                      padding: EdgeInsets.all(AppSpacing.xl),
                      child: Text(
                        'No connections yet. Connect with someone '
                        'first, then start a group here.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  );
                }
                return ListView.builder(
                  itemCount: people.length,
                  itemBuilder: (context, index) {
                    final person = people[index];
                    final uid = person['uid']?.toString() ?? '';
                    final rawName =
                        person['displayName']?.toString().trim() ?? '';
                    final name =
                        rawName.isEmpty ? 'Polycircle connection' : rawName;
                    return CheckboxListTile(
                      value: _selected.contains(uid),
                      title: Text(name),
                      subtitle: const Text('Connected to you'),
                      onChanged: (value) {
                        setState(() {
                          if (value == true) {
                            _selected.add(uid);
                          } else {
                            _selected.remove(uid);
                          }
                        });
                      },
                    );
                  },
                );
              },
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _canCreate ? _create : null,
                  child: const Text('Create group'),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
