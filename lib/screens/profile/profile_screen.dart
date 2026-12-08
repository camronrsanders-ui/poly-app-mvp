import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../config/discovery_options.dart';
import '../../services/account_service.dart';
import '../../services/auth_service.dart';
import '../../services/message_state_service.dart';
import '../../services/profile_service.dart';
import '../../services/profile_views_service.dart';
import '../../theme/app_theme.dart';
import 'profile_photos_screen.dart';
import 'profile_viewers_screen.dart';

typedef ProfileEditorLoader = Future<Map<String, dynamic>?> Function(
    String uid);
typedef ProfileEditorSaver = Future<void> Function(
  String uid,
  Map<String, dynamic> values,
);
typedef ProfileEditorAction = Future<void> Function();
typedef MessagingSettingsLoader = Future<MessagingSettings> Function();
typedef MessagingSettingsSaver = Future<MessagingSettings> Function({
  String? presenceSharing,
  bool? readReceiptsEnabled,
});

@visibleForTesting
Future<bool> confirmPermanentAccountDeletion(
  BuildContext context,
) async {
  final first = await showDialog<bool>(
    context: context,
    builder: (context) => AppTheme.darkModal(AlertDialog(
      title: const Text('Delete your account?'),
      content: const Text(
        'This permanently removes your profile and account-owned data. '
        'It cannot be undone.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Continue'),
        ),
      ],
    )),
  );

  if (first != true || !context.mounted) return false;

  var confirmationText = '';

  final second = await showDialog<bool>(
    context: context,
    builder: (context) => AppTheme.darkModal(AlertDialog(
      title: const Text('Final confirmation'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Type DELETE to permanently delete your Polycircle account.',
          ),
          const SizedBox(height: 12),
          TextField(
            onChanged: (value) => confirmationText = value,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'DELETE'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            confirmationText.trim() == 'DELETE',
          ),
          child: const Text('Delete account'),
        ),
      ],
    )),
  );

  return second == true;
}

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key})
      : currentUid = null,
        loadProfile = null,
        saveProfile = null,
        managePhotosAction = null,
        signOutAction = null,
        deleteAccountAction = null,
        loadMessagingSettings = null,
        saveMessagingSettings = null,
        loadProfileViewSettings = null,
        saveProfileViewSettings = null,
        openProfileViewersAction = null;

  @visibleForTesting
  const ProfileScreen.test({
    super.key,
    required this.currentUid,
    required this.loadProfile,
    required this.saveProfile,
    required this.managePhotosAction,
    required this.signOutAction,
    required this.deleteAccountAction,
    this.loadMessagingSettings,
    this.saveMessagingSettings,
    this.loadProfileViewSettings,
    this.saveProfileViewSettings,
    this.openProfileViewersAction,
  });

  final String? currentUid;
  final ProfileEditorLoader? loadProfile;
  final ProfileEditorSaver? saveProfile;
  final ProfileEditorAction? managePhotosAction;
  final ProfileEditorAction? signOutAction;
  final ProfileEditorAction? deleteAccountAction;
  final MessagingSettingsLoader? loadMessagingSettings;
  final MessagingSettingsSaver? saveMessagingSettings;
  final ProfileViewSettingsLoader? loadProfileViewSettings;
  final ProfileViewSettingsSaver? saveProfileViewSettings;
  final ProfileEditorAction? openProfileViewersAction;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  static const _profileVisibilityOptions = ['public', 'hidden', 'matches_only'];
  static const _mapVisibilityOptions = ['public', 'matches_only', 'private'];

  ProfileService? _profileService;
  AuthService? _authService;
  AccountService? _accountService;
  MessageStateService? _messageStateService;
  ProfileViewsService? _profileViewsService;

  MessageStateService get _messageState =>
      _messageStateService ??= MessageStateService();

  ProfileViewsService get _profileViews =>
      _profileViewsService ??= ProfileViewsService();

  // Cycle 4 §4 settings. The defaults are the privacy defaults — Nobody
  // and OFF — and they are what the backend enforces for a member with
  // no stored settings, so showing them before the load lands is honest.
  String _presenceSharing = 'nobody';
  bool _readReceiptsEnabled = false;
  bool _messagingSettingsLoaded = false;
  bool _messagingSettingsLoadFailed = false;

  // Who-viewed-your-planet (P10). The default is OFF — the privacy
  // default the backend enforces for a member with no stored setting —
  // and a failed load shows the same unavailable state as the messaging
  // settings rather than presenting the default as a confirmed value.
  bool _viewsSharingEnabled = false;
  bool _viewSettingsLoaded = false;
  bool _viewSettingsLoadFailed = false;

  String? get _currentUid =>
      widget.currentUid ?? FirebaseAuth.instance.currentUser?.uid;

  Future<Map<String, dynamic>?> _loadProfileOnce(String uid) {
    final injected = widget.loadProfile;
    if (injected != null) return injected(uid);
    _profileService ??= ProfileService();
    return _profileService!.getProfile(uid);
  }

  final _name = TextEditingController();
  final _age = TextEditingController();
  final _city = TextEditingController();
  final _region = TextEditingController();
  final _bio = TextEditingController();
  final _headline = TextEditingController();
  final _gender = TextEditingController();
  final _pronouns = TextEditingController();
  final _orientation = TextEditingController();
  final _relationship = TextEditingController();
  final _relationshipStatus = TextEditingController();
  final _lookingFor = TextEditingController();
  final _interests = TextEditingController();
  bool _loading = true;
  bool _saving = false;
  bool _deleting = false;
  Object? _loadError;
  bool _partnered = false;
  bool _openToConnections = false;
  String _profileVisibility = 'hidden';
  String _mapVisibility = 'private';
  List<String> _intentions = [];
  final Set<String> _preferredStructures = {};
  final Set<String> _preferredIntentions = {};
  RangeValues _ageRange = const RangeValues(18, 99);
  int _distanceRadius = defaultDiscoverDistanceMiles;

  @override
  void initState() {
    super.initState();
    _load();
    _loadMessagingSettings();
    _loadProfileViewSettings();
  }

  Future<void> _loadMessagingSettings() async {
    // Injected profile seams stand in for the whole backend in tests:
    // with no messaging loader injected there, keep the (enforced)
    // defaults and never touch Firebase.
    if (widget.loadMessagingSettings == null && widget.loadProfile != null) {
      if (mounted) {
        setState(() {
          _messagingSettingsLoaded = true;
          _messagingSettingsLoadFailed = false;
        });
      }
      return;
    }
    try {
      final injected = widget.loadMessagingSettings;
      final settings = injected != null
          ? await injected()
          : await _messageState.loadMySettings();
      if (!mounted) return;
      setState(() {
        _presenceSharing = settings.presenceSharing;
        _readReceiptsEnabled = settings.readReceiptsEnabled;
        _messagingSettingsLoaded = true;
        _messagingSettingsLoadFailed = false;
      });
    } catch (_) {
      // A failed load leaves the saved values unknown: the server
      // holds the member's real settings, which may differ from the
      // local defaults. Do not present the defaults as confirmed
      // values — the section shows an unavailable state with a retry
      // instead, and the controls return only once a load succeeds.
      if (mounted) {
        setState(() {
          _messagingSettingsLoaded = false;
          _messagingSettingsLoadFailed = true;
        });
      }
    }
  }

  Future<void> _updateMessagingSettings({
    String? presenceSharing,
    bool? readReceiptsEnabled,
  }) async {
    // Apply locally first only as the control's own state; the saved
    // value comes back from the backend and replaces it, and a failure
    // reverts to the value the backend still holds.
    final previousSharing = _presenceSharing;
    final previousReceipts = _readReceiptsEnabled;
    setState(() {
      if (presenceSharing != null) _presenceSharing = presenceSharing;
      if (readReceiptsEnabled != null) {
        _readReceiptsEnabled = readReceiptsEnabled;
      }
    });
    if (widget.saveMessagingSettings == null && widget.loadProfile != null) {
      // Test stand-in path (see _loadMessagingSettings): apply locally.
      return;
    }
    try {
      final injected = widget.saveMessagingSettings;
      final settings = injected != null
          ? await injected(
              presenceSharing: presenceSharing,
              readReceiptsEnabled: readReceiptsEnabled,
            )
          : await _messageState.updateMySettings(
              presenceSharing: presenceSharing,
              readReceiptsEnabled: readReceiptsEnabled,
            );
      if (!mounted) return;
      setState(() {
        _presenceSharing = settings.presenceSharing;
        _readReceiptsEnabled = settings.readReceiptsEnabled;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _presenceSharing = previousSharing;
        _readReceiptsEnabled = previousReceipts;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save that setting. Please try again.'),
        ),
      );
    }
  }

  Future<void> _loadProfileViewSettings() async {
    // Same test stand-in rule as the messaging settings: with no view
    // settings loader injected in tests, keep the (enforced) default
    // and never touch Firebase.
    if (widget.loadProfileViewSettings == null && widget.loadProfile != null) {
      if (mounted) {
        setState(() {
          _viewSettingsLoaded = true;
          _viewSettingsLoadFailed = false;
        });
      }
      return;
    }
    try {
      final injected = widget.loadProfileViewSettings;
      final settings = injected != null
          ? await injected()
          : await _profileViews.loadMySettings();
      if (!mounted) return;
      setState(() {
        _viewsSharingEnabled = settings.viewsSharingEnabled;
        _viewSettingsLoaded = true;
        _viewSettingsLoadFailed = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _viewSettingsLoaded = false;
          _viewSettingsLoadFailed = true;
        });
      }
    }
  }

  Future<void> _updateProfileViewSettings(bool enabled) async {
    final previous = _viewsSharingEnabled;
    setState(() => _viewsSharingEnabled = enabled);
    if (widget.saveProfileViewSettings == null && widget.loadProfile != null) {
      // Test stand-in path (see _loadProfileViewSettings).
      return;
    }
    try {
      final injected = widget.saveProfileViewSettings;
      final settings = injected != null
          ? await injected(viewsSharingEnabled: enabled)
          : await _profileViews.updateMySettings(
              viewsSharingEnabled: enabled,
            );
      if (!mounted) return;
      setState(() => _viewsSharingEnabled = settings.viewsSharingEnabled);
    } catch (_) {
      if (!mounted) return;
      setState(() => _viewsSharingEnabled = previous);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save that setting. Please try again.'),
        ),
      );
    }
  }

  Future<void> _openProfileViewers() async {
    final injected = widget.openProfileViewersAction;
    if (injected != null) {
      await injected();
    } else {
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const ProfileViewersScreen()),
      );
    }
    // The sharing switch lives on both screens: whatever changed on
    // the viewers screen is the truth here too, so reload on return
    // instead of showing the value this screen loaded earlier.
    if (mounted) await _loadProfileViewSettings();
  }

  String _string(Map<String, dynamic> data, String key) {
    final value = data[key];
    return value is String ? value : '';
  }

  List<String> _strings(Object? raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<String>()
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList(growable: false);
  }

  String _choice(Object? raw, List<String> allowed, String fallback) {
    final value = raw?.toString() ?? '';
    return allowed.contains(value) ? value : fallback;
  }

  bool _shouldRetryProfileLoad(Object error) {
    if (error is TimeoutException) return true;
    if (error is FirebaseException) {
      return const {
        'aborted',
        'cancelled',
        'deadline-exceeded',
        'internal',
        'unavailable',
        'unknown',
      }.contains(error.code);
    }
    return false;
  }

  Future<Map<String, dynamic>?> _loadProfileWithRetry(String uid) async {
    for (var attempt = 1; attempt <= 3; attempt++) {
      try {
        return await _loadProfileOnce(uid).timeout(const Duration(seconds: 8));
      } catch (error) {
        debugPrint('Profile load attempt $attempt/3 failed: $error');
        if (attempt == 3 || !_shouldRetryProfileLoad(error)) rethrow;
        await Future<void>.delayed(
          Duration(milliseconds: attempt == 1 ? 300 : 700),
        );
      }
    }
    throw StateError('Profile load retry loop ended unexpectedly.');
  }

  Future<void> _load() async {
    final uid = _currentUid;
    if (uid == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    if (mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final data = await _loadProfileWithRetry(uid) ?? {};
      _name.text = _string(data, 'displayName');
      _age.text =
          ((data['age'] as num?)?.toInt() ?? 18).clamp(18, 120).toString();
      _city.text = _string(data, 'city');
      _region.text = _string(data, 'region');
      _bio.text = _string(data, 'bio');
      _headline.text = _string(data, 'headline');
      _gender.text = _string(data, 'genderIdentity');
      _pronouns.text = _string(data, 'pronouns');
      _orientation.text = _string(data, 'orientation');
      _relationship.text = _string(data, 'relationshipStructure');
      _relationshipStatus.text = _string(data, 'relationshipStatus');
      _lookingFor.text = _string(data, 'lookingForNote');
      _interests.text = _strings(data['interests']).take(20).join(', ');
      _partnered =
          data['partnered'] is bool ? data['partnered'] as bool : false;
      _openToConnections = data['openToConnections'] is bool
          ? data['openToConnections'] as bool
          : false;
      _profileVisibility = _choice(
          data['profileVisibility'], _profileVisibilityOptions, 'hidden');
      _mapVisibility =
          _choice(data['mapVisibility'], _mapVisibilityOptions, 'private');
      _intentions = _strings(data['intentionTags'])
          .where(connectionIntentionOptions.contains)
          .take(12)
          .toList(growable: true);
      _preferredStructures
        ..clear()
        ..addAll(_strings(data['preferredStructures'])
            .where(relationshipStructureOptions.contains)
            .take(12));
      _preferredIntentions
        ..clear()
        ..addAll(_strings(data['preferredIntentions'])
            .where(connectionIntentionOptions.contains)
            .take(12));

      final minAge = ((data['ageMin'] as num?)?.toDouble() ?? 18)
          .clamp(18, 120)
          .toDouble();
      final maxAgeRaw = ((data['ageMax'] as num?)?.toDouble() ?? 99)
          .clamp(18, 120)
          .toDouble();
      _ageRange = RangeValues(minAge, maxAgeRaw < minAge ? minAge : maxAgeRaw);
      _distanceRadius = normalizedDiscoverDistanceMiles(data['distanceRadius']);
    } catch (error) {
      _loadError = error;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<String> _parsedInterests() => _interests.text
      .split(',')
      .map((item) => item.trim())
      .where((item) => item.isNotEmpty)
      .toSet()
      .take(20)
      .toList(growable: false);

  Future<void> _save() async {
    final uid = _currentUid;
    if (uid == null) return;

    final age = int.tryParse(_age.text.trim());
    if (_name.text.trim().isEmpty || age == null || age < 18 || age > 120) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content:
                Text('Enter a display name and a valid age from 18 to 120.')),
      );
      return;
    }

    setState(() => _saving = true);
    try {
      final values = <String, dynamic>{
        'displayName': _name.text.trim(),
        'age': age,
        'city': _city.text.trim(),
        'region': _region.text.trim(),
        'bio': _bio.text.trim(),
        'headline': _headline.text.trim(),
        'genderIdentity': _gender.text.trim(),
        'pronouns': _pronouns.text.trim(),
        'orientation': _orientation.text.trim(),
        'relationshipStructure': _relationship.text.trim(),
        'relationshipStatus': _relationshipStatus.text.trim(),
        'partnered': _partnered,
        'lookingForNote': _lookingFor.text.trim(),
        'interests': _parsedInterests(),
        'openToConnections': _openToConnections,
        'profileVisibility': _profileVisibility,
        'mapVisibility': _mapVisibility,
        'intentionTags': _intentions,
        'ageMin': _ageRange.start.round(),
        'ageMax': _ageRange.end.round(),
        'distanceRadius': _distanceRadius,
        'preferredStructures': _preferredStructures.toList(growable: false),
        'preferredIntentions': _preferredIntentions.toList(growable: false),
      };
      final injectedSave = widget.saveProfile;
      if (injectedSave != null) {
        await injectedSave(uid, values);
      } else {
        _profileService ??= ProfileService();
        await _profileService!.saveProfile(uid, values);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Profile updated.')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Could not save your profile. Please try again.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _deleteAccount() async {
    if (_deleting) return;

    final confirmed = await confirmPermanentAccountDeletion(context);
    if (!confirmed || !mounted) return;

    setState(() => _deleting = true);
    try {
      final injectedDelete = widget.deleteAccountAction;
      if (injectedDelete != null) {
        await injectedDelete();
      } else {
        _accountService ??= AccountService();
        await _accountService!.deleteMyAccount();
      }
    } on FirebaseFunctionsException catch (e) {
      if (!mounted) return;
      final message = e.code == 'failed-precondition'
          ? 'For your security, sign in again before finishing account deletion.'
          : e.code == 'internal'
              ? 'Deletion is paused safely. Sign in again to finish the remaining cleanup.'
              : 'Account deletion could not be completed. Please try again.';
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Account deletion could not be completed.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    int maxLines = 1,
    int? maxLength,
    TextInputType? keyboardType,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: TextField(
          controller: controller,
          maxLines: maxLines,
          maxLength: maxLength,
          keyboardType: keyboardType,
          decoration: InputDecoration(labelText: label),
        ),
      );

  @override
  void dispose() {
    _name.dispose();
    _age.dispose();
    _city.dispose();
    _region.dispose();
    _bio.dispose();
    _headline.dispose();
    _gender.dispose();
    _pronouns.dispose();
    _orientation.dispose();
    _relationship.dispose();
    _relationshipStatus.dispose();
    _lookingFor.dispose();
    _interests.dispose();
    super.dispose();
  }

  Future<void> _managePhotos() async {
    final injected = widget.managePhotosAction;
    if (injected != null) {
      await injected();
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const ProfilePhotosScreen()),
    );
  }

  Future<void> _signOut() async {
    final injected = widget.signOutAction;
    if (injected != null) {
      await injected();
    } else {
      _authService ??= AuthService();
      await _authService!.signOut();
    }

    if (!mounted) return;

    Navigator.of(context).popUntil(
      (route) => route.isFirst,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_loadError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_outlined, size: 52),
              const SizedBox(height: 14),
              Text('Could not load your profile',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              const Text(
                'Your profile was not changed. Check your connection and try again.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(onPressed: _load, child: const Text('Try again')),
            ],
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text('Your profile', style: Theme.of(context).textTheme.headlineMedium),
        const SizedBox(height: 6),
        const Text(
            'Share enough to be understood without giving up more privacy than you want.'),
        const SizedBox(height: 14),
        OutlinedButton.icon(
          onPressed: _managePhotos,
          icon: const Icon(Icons.photo_library_outlined),
          label: const Text('Manage profile photos'),
        ),
        const SizedBox(height: 22),
        _field(_name, 'Display name', maxLength: 80),
        _field(_age, 'Age', maxLength: 3, keyboardType: TextInputType.number),
        _field(_city, 'City', maxLength: 100),
        _field(_region, 'State / region', maxLength: 100),
        _field(_headline, 'Headline', maxLength: 160),
        _field(_bio, 'About me', maxLines: 4, maxLength: 1500),
        _field(_gender, 'Gender identity', maxLength: 100),
        _field(_pronouns, 'Pronouns', maxLength: 100),
        _field(_orientation, 'Orientation', maxLength: 100),
        _field(_relationship, 'Relationship structure', maxLength: 120),
        _field(_relationshipStatus, 'Relationship status', maxLength: 120),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('I currently have one or more partners'),
          value: _partnered,
          onChanged: (value) => setState(() => _partnered = value),
        ),
        _field(_lookingFor, 'What I am looking for',
            maxLines: 3, maxLength: 1200),
        _field(_interests, 'Interests (comma separated)', maxLines: 2),
        const SizedBox(height: 8),
        Text('Intentions', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: connectionIntentionOptions
              .map((item) => FilterChip(
                    label: Text(item),
                    selected: _intentions.contains(item),
                    onSelected: (selected) => setState(() => selected
                        ? _intentions.add(item)
                        : _intentions.remove(item)),
                  ))
              .toList(),
        ),
        const SizedBox(height: 20),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Open to new connections'),
          subtitle: const Text(
              'Turn this off to stop appearing in Discover for new connections.'),
          value: _openToConnections,
          onChanged: (value) => setState(() => _openToConnections = value),
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: _profileVisibility,
          decoration: const InputDecoration(labelText: 'Profile visibility'),
          items: const [
            DropdownMenuItem(
                value: 'public', child: Text('Public to signed-in members')),
            DropdownMenuItem(value: 'hidden', child: Text('Hidden')),
            DropdownMenuItem(
                value: 'matches_only', child: Text('Connections only')),
          ],
          onChanged: (value) =>
              setState(() => _profileVisibility = value ?? 'hidden'),
        ),
        const SizedBox(height: 14),
        DropdownButtonFormField<String>(
          initialValue: _mapVisibility,
          decoration: const InputDecoration(labelText: 'Circle visibility'),
          items: const [
            DropdownMenuItem(value: 'public', child: Text('Public')),
            DropdownMenuItem(
                value: 'matches_only', child: Text('Connections only')),
            DropdownMenuItem(value: 'private', child: Text('Private')),
          ],
          onChanged: (value) =>
              setState(() => _mapVisibility = value ?? 'private'),
        ),
        const SizedBox(height: 28),
        const Divider(),
        const SizedBox(height: 18),
        Text('Messages & presence',
            style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 6),
        const Text(
          'These settings are about you, and they take effect right away. '
          'They are enforced by the backend, not just hidden in the app.',
        ),
        const SizedBox(height: 20),
        if (_messagingSettingsLoadFailed) ...[
          const Text("Couldn't load your messaging settings."),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _loadMessagingSettings,
            child: const Text('Retry'),
          ),
        ] else ...[
          DropdownButtonFormField<String>(
            initialValue: _presenceSharing,
            key: ValueKey<String>('presence-sharing-$_presenceSharing'),
            decoration: const InputDecoration(
              labelText: "Share when I'm active",
            ),
            items: const [
              DropdownMenuItem(value: 'nobody', child: Text('Nobody')),
              DropdownMenuItem(
                  value: 'connections', child: Text('My connections')),
            ],
            onChanged: _messagingSettingsLoaded
                ? (value) {
                    if (value == null) return;
                    _updateMessagingSettings(presenceSharing: value);
                  }
                : null,
          ),
          const SizedBox(height: 6),
          const Text(
            'When this is set to My connections, people you are connected '
            'with can see "Active now" in Messages while you are using the '
            'app. Nobody is the default, and there is no setting that '
            'shares this with everyone.',
          ),
          const SizedBox(height: 14),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Send read receipts'),
            subtitle: const Text(
              "When this is on, people you message can see when you've read "
              "their messages — and you can see when they've read yours. "
              "It's always both ways.",
            ),
            value: _readReceiptsEnabled,
            onChanged: _messagingSettingsLoaded
                ? (value) =>
                    _updateMessagingSettings(readReceiptsEnabled: value)
                : null,
          ),
        ],
        const SizedBox(height: 14),
        if (_viewSettingsLoadFailed) ...[
          const Text("Couldn't load your profile view setting."),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _loadProfileViewSettings,
            child: const Text('Retry'),
          ),
        ] else ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Share my profile views'),
            subtitle: const Text(
              "When this is on, people whose profiles you view can see "
              "that you viewed them — and you can see who viewed yours. "
              "It's always both ways.",
            ),
            value: _viewsSharingEnabled,
            onChanged: _viewSettingsLoaded
                ? (value) => _updateProfileViewSettings(value)
                : null,
          ),
        ],
        const SizedBox(height: 8),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.visibility_outlined),
          title: const Text('Who viewed your planet'),
          subtitle: const Text(
            'See who opened your full profile — only people who also '
            'have profile views on, and only while yours is on too.',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: _openProfileViewers,
        ),
        const SizedBox(height: 28),
        const Divider(),
        const SizedBox(height: 18),
        Text('Discovery preferences',
            style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 6),
        const Text(
          'These preferences are private. Polycircle applies them on the trusted backend and does not include them in profile views shown to other members.',
        ),
        const SizedBox(height: 20),
        Text('Age range: ${_ageRange.start.round()}–${_ageRange.end.round()}'),
        RangeSlider(
          values: _ageRange,
          min: 18,
          max: 120,
          divisions: 102,
          labels: RangeLabels(
            _ageRange.start.round().toString(),
            _ageRange.end.round().toString(),
          ),
          onChanged: (values) => setState(() => _ageRange = values),
        ),
        const SizedBox(height: 10),
        Text('Preferred relationship structures',
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: relationshipStructureOptions
              .map((item) => FilterChip(
                    label: Text(item),
                    selected: _preferredStructures.contains(item),
                    onSelected: (selected) => setState(() => selected
                        ? _preferredStructures.add(item)
                        : _preferredStructures.remove(item)),
                  ))
              .toList(),
        ),
        const SizedBox(height: 18),
        Text('Preferred intentions',
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: connectionIntentionOptions
              .map((item) => FilterChip(
                    label: Text(item),
                    selected: _preferredIntentions.contains(item),
                    onSelected: (selected) => setState(() => selected
                        ? _preferredIntentions.add(item)
                        : _preferredIntentions.remove(item)),
                  ))
              .toList(),
        ),
        const SizedBox(height: 18),
        DropdownButtonFormField<int>(
          initialValue: _distanceRadius,
          decoration: const InputDecoration(
            labelText: 'Discover distance',
          ),
          items: discoverDistanceOptionsMiles
              .map(
                (distance) => DropdownMenuItem<int>(
                  value: distance,
                  child: Text('Within $distance miles'),
                ),
              )
              .toList(growable: false),
          onChanged: (value) => setState(
            () => _distanceRadius = value ?? defaultDiscoverDistanceMiles,
          ),
        ),
        const Text(
          'Nearby filtering is enforced on the trusted backend. Your precise device location is never included in another member’s profile view.',
        ),
        const SizedBox(height: 28),
        FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(_saving ? 'Saving…' : 'Save profile')),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: (_saving || _deleting) ? null : _signOut,
          icon: const Icon(Icons.logout),
          label: const Text('Log out'),
        ),
        const SizedBox(height: 28),
        const Divider(),
        const SizedBox(height: 16),
        Text('Account & privacy',
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        const Text(
            'Account deletion is permanent and removes your public profile and account-owned data.'),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: (_saving || _deleting) ? null : _deleteAccount,
          icon: const Icon(Icons.delete_forever),
          label: Text(_deleting ? 'Deleting…' : 'Delete my account'),
        ),
        const SizedBox(height: 28),
      ],
    );
  }
}
