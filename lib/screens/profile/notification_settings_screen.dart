import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';

import '../../services/push_notification_service.dart';

typedef NotificationSettingsLoader = Future<MemberNotificationSettings>
    Function();

typedef NotificationSettingsSaver = Future<MemberNotificationSettings> Function(
    Map<String, bool> patch);

typedef NotificationPermissionStatusLoader = Future<AuthorizationStatus>
    Function();

typedef NotificationPermissionRequester = Future<AuthorizationStatus>
    Function();

/// The member's push notification preferences (X7).
///
/// This screen is the ONE place the OS notification permission is
/// ever requested: the app is consent-first, so nothing prompts on
/// first launch or on any feature surface — the member comes here,
/// reads what each category means, and taps Enable. The per-category
/// toggles below it write through to the backend, which checks the
/// recipient's preference server-side before every send; turning a
/// category off here stops those pushes even for events that happen
/// while this screen is closed.
class NotificationSettingsScreen extends StatefulWidget {
  const NotificationSettingsScreen({
    super.key,
    this.loadSettings,
    this.saveSettings,
    this.loadPermissionStatus,
    this.onEnableNotifications,
  });

  /// Settings loader seam; defaults to the getMyNotificationSettings
  /// callable through [PushNotificationService].
  final NotificationSettingsLoader? loadSettings;

  /// Settings saver seam; defaults to updateMyNotificationSettings.
  final NotificationSettingsSaver? saveSettings;

  /// Permission status seam (never prompts); defaults to the
  /// device's current notification settings.
  final NotificationPermissionStatusLoader? loadPermissionStatus;

  /// The explicit Enable action — the only call path in the app that
  /// may show the OS permission prompt. Defaults to
  /// [PushNotificationService.requestPermissionAndSync].
  final NotificationPermissionRequester? onEnableNotifications;

  @override
  State<NotificationSettingsScreen> createState() =>
      _NotificationSettingsScreenState();
}

class _NotificationSettingsScreenState
    extends State<NotificationSettingsScreen> {
  MemberNotificationSettings? _settings;
  AuthorizationStatus? _permission;
  bool _loadFailed = false;
  bool _enabling = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final loadSettings = widget.loadSettings ??
          () => PushNotificationService().loadMySettings();
      final loadPermission = widget.loadPermissionStatus ??
          () => PushNotificationService().currentPermissionStatus();
      final settings = await loadSettings();
      final permission = await loadPermission();
      if (!mounted) return;
      setState(() {
        _settings = settings;
        _permission = permission;
        _loadFailed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadFailed = true);
    }
  }

  Future<void> _enableNotifications() async {
    setState(() => _enabling = true);
    try {
      final enable = widget.onEnableNotifications ??
          () => PushNotificationService().requestPermissionAndSync();
      final status = await enable();
      if (!mounted) return;
      setState(() => _permission = status);
      if (status == AuthorizationStatus.denied) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Notifications are off for Polycircle. You can turn them '
              'on in your device Settings.',
            ),
          ),
        );
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not update notification permission.'),
        ),
      );
    } finally {
      if (mounted) setState(() => _enabling = false);
    }
  }

  Future<void> _toggle(String key, bool value) async {
    final current = _settings;
    if (current == null) return;
    // Optimistic: flip now, roll back if the backend refuses.
    setState(() => _settings = current.withCategory(key, value));
    try {
      final save = widget.saveSettings ??
          (patch) => PushNotificationService().updateMySettings(patch);
      final saved = await save({key: value});
      if (!mounted) return;
      setState(() => _settings = saved);
    } catch (_) {
      if (!mounted) return;
      setState(() => _settings = current);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save that setting. Please try again.'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Notifications')),
      body: _body(context),
    );
  }

  Widget _body(BuildContext context) {
    if (_loadFailed) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Could not load your notification settings.'),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: () {
                setState(() => _loadFailed = false);
                unawaited(_load());
              },
              child: const Text('Try again'),
            ),
          ],
        ),
      );
    }
    final settings = _settings;
    if (settings == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _permissionCard(context),
        const SizedBox(height: 16),
        Card(
          child: Column(
            children: [
              _toggleTile(
                key: 'shootingStars',
                title: 'Shooting Stars',
                subtitle: 'When someone sends you a Shooting Star',
                value: settings.shootingStars,
              ),
              const Divider(height: 1),
              _toggleTile(
                key: 'invitations',
                title: 'Invitations',
                subtitle: 'Circle invitations, group invitations, and '
                    'reconnection requests',
                value: settings.invitations,
              ),
              const Divider(height: 1),
              _toggleTile(
                key: 'directMessages',
                title: 'Direct messages',
                subtitle: 'When a connection sends you a message',
                value: settings.directMessages,
              ),
              const Divider(height: 1),
              _toggleTile(
                key: 'groupMessages',
                title: 'Group messages',
                subtitle: 'New messages in your group chats',
                value: settings.groupMessages,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'Message notifications show who wrote to you, never what '
          'they wrote. Group messages are off by default so a busy '
          'group never floods your lock screen.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  Widget _permissionCard(BuildContext context) {
    final permission = _permission;
    if (permission == AuthorizationStatus.authorized ||
        permission == AuthorizationStatus.provisional) {
      return const Card(
        child: ListTile(
          leading: Icon(Icons.notifications_active_outlined),
          title: Text('Notifications are on for this device'),
          subtitle: Text(
            'The categories below control what reaches this device.',
          ),
        ),
      );
    }
    if (permission == AuthorizationStatus.denied) {
      // Android 13+ reports `denied` both when the member refused
      // AND when they were never asked (unlike iOS, it has no
      // separate not-determined state once the app can prompt). The
      // request action therefore stays available in this state: on a
      // never-asked Android install it shows the system prompt; on a
      // truly refused install the request returns denied at once and
      // the guidance below is what the member needs.
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Notifications are off for Polycircle',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              const Text(
                'If you have never been asked, Enable will ask now. '
                'If you turned notifications off before, turn them on '
                'in your device Settings; the categories below still '
                'record your choices either way.',
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _enabling ? null : _enableNotifications,
                child: const Text('Enable notifications'),
              ),
            ],
          ),
        ),
      );
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Get notified on this device',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            const Text(
              'Polycircle never asks on its own — notifications start '
              'only if you turn them on here.',
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _enabling ? null : _enableNotifications,
              child: const Text('Enable notifications'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toggleTile({
    required String key,
    required String title,
    required String subtitle,
    required bool value,
  }) {
    return SwitchListTile(
      title: Text(title),
      subtitle: Text(subtitle),
      value: value,
      onChanged: (next) => unawaited(_toggle(key, next)),
    );
  }
}
