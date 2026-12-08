import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../services/circle_view_service.dart';
import '../../services/profile_media_service.dart';
import '../../services/profile_service.dart';
import '../../services/past_connections_service.dart';
import '../../services/push_notification_service.dart';
import '../../widgets/sky_app_bar.dart';
import 'notification_settings_screen.dart';
import 'past_connections_screen.dart';
import 'profile_photos_screen.dart';
import 'profile_screen.dart';

enum _PreviewAudience { member, connection }

typedef SelfProfileUidProvider = String? Function();

typedef SelfProfileLoader = Future<Map<String, dynamic>?> Function(String uid);

typedef SelfProfilePhotosLoader = Future<List<ProfileMediaStatus>> Function();

typedef SelfProfilePhotoAccessLoader = Future<Uri> Function(String photoId);

typedef SelfProfileCircleLoader = Future<List<Map<String, dynamic>>> Function(
  String uid,
);

typedef SelfProfileAction = Future<void> Function();

typedef SelfProfilePastConnectionsLoader = Future<int> Function();

typedef SelfProfilePastConnectionsOpener = Future<void> Function(
  BuildContext context,
);

typedef SelfProfileNotificationsOpener = Future<void> Function(
  BuildContext context,
);

class SelfProfileScreen extends StatefulWidget {
  const SelfProfileScreen({
    super.key,
    this.uidProvider,
    this.loadProfile,
    this.loadPhotos,
    this.getPhotoAccess,
    this.loadCircle,
    this.editProfileAction,
    this.managePhotosAction,
    this.signOutAction,
    this.loadPastConnectionsBadge,
    this.openPastConnections,
    this.openNotifications,
  });

  final SelfProfileUidProvider? uidProvider;
  final SelfProfileLoader? loadProfile;
  final SelfProfilePhotosLoader? loadPhotos;
  final SelfProfilePhotoAccessLoader? getPhotoAccess;
  final SelfProfileCircleLoader? loadCircle;
  final SelfProfileAction? editProfileAction;
  final SelfProfileAction? managePhotosAction;
  final SelfProfileAction? signOutAction;

  /// Waiting-count badge seam for the Past Connections entry
  /// (spec §5b.5): returns pendingIncomingCount. Defaults to the
  /// Past Connections callable.
  final SelfProfilePastConnectionsLoader? loadPastConnectionsBadge;

  /// Navigation seam for the Past Connections entry; defaults to
  /// pushing [PastConnectionsScreen].
  final SelfProfilePastConnectionsOpener? openPastConnections;

  /// Navigation seam for the Notifications entry (X7); defaults to
  /// pushing [NotificationSettingsScreen].
  final SelfProfileNotificationsOpener? openNotifications;

  @override
  State<SelfProfileScreen> createState() => _SelfProfileScreenState();
}

class _SelfProfileScreenState extends State<SelfProfileScreen>
    with WidgetsBindingObserver {
  ProfileService? _profiles;
  ProfileMediaService? _media;
  CircleViewService? _circle;

  late Future<_SelfProfileData> _future;
  late Future<int> _pastConnectionsBadge;
  _PreviewAudience _audience = _PreviewAudience.member;
  bool _reloadInFlight = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _future = _load();
    _pastConnectionsBadge = _loadBadge();
  }

  Future<int> _loadBadge() async {
    final loader = widget.loadPastConnectionsBadge;
    if (loader != null) return loader();
    try {
      final data = await PastConnectionsService().loadPastConnections();
      return (data['pendingIncomingCount'] as num?)?.toInt() ?? 0;
    } catch (_) {
      // The badge is additive: a failed count read hides the badge,
      // never the entry.
      return 0;
    }
  }

  void _refreshBadge() {
    setState(() {
      _pastConnectionsBadge = _loadBadge();
    });
  }

  Future<void> _openPastConnections() async {
    final opener = widget.openPastConnections;
    if (opener != null) {
      await opener(context);
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const PastConnectionsScreen(),
        ),
      );
    }
    if (mounted) _refreshBadge();
  }

  Future<void> _openNotifications() async {
    final opener = widget.openNotifications;
    if (opener != null) {
      await opener(context);
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const NotificationSettingsScreen(),
        ),
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_reload());
      _refreshBadge();
    }
  }

  Future<Uri?> _loadPhotoAccessWithRetry(String photoId) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final injectedAccess = widget.getPhotoAccess;
        if (injectedAccess != null) {
          return await injectedAccess(photoId);
        }
        _media ??= ProfileMediaService();
        return await _media!.getAccessUrl(photoId);
      } catch (_) {
        if (attempt == 2) return null;
        await Future<void>.delayed(
          Duration(milliseconds: attempt == 0 ? 250 : 750),
        );
      }
    }
    return null;
  }

  Future<_SelfProfileData> _load() async {
    final injectedUidProvider = widget.uidProvider;
    final uid = injectedUidProvider != null
        ? injectedUidProvider()
        : FirebaseAuth.instance.currentUser?.uid;
    if (uid == null || uid.isEmpty) {
      throw StateError('Sign in required.');
    }

    final injectedProfileLoader = widget.loadProfile;
    final Map<String, dynamic>? loadedProfile;
    if (injectedProfileLoader != null) {
      loadedProfile = await injectedProfileLoader(uid);
    } else {
      _profiles ??= ProfileService();
      loadedProfile = await _profiles!.getProfile(uid);
    }
    final profile = Map<String, dynamic>.from(
      loadedProfile ?? <String, dynamic>{},
    );
    profile['uid'] = uid;

    final injectedPhotosLoader = widget.loadPhotos;
    final List<ProfileMediaStatus> statuses;
    if (injectedPhotosLoader != null) {
      statuses = await injectedPhotosLoader();
    } else {
      _media ??= ProfileMediaService();
      statuses = await _media!.listMyPhotos();
    }
    final active = statuses
        .where((photo) => photo.status == 'active')
        .toList(growable: false)
      ..sort((a, b) {
        final aTime = a.createdAt?.millisecondsSinceEpoch ?? 0;
        final bTime = b.createdAt?.millisecondsSinceEpoch ?? 0;
        return bTime.compareTo(aTime);
      });

    final visiblePhotos = <VisibleProfilePhoto>[];
    for (final photo in active) {
      final url = await _loadPhotoAccessWithRetry(photo.photoId);
      if (url == null) continue;
      visiblePhotos.add(VisibleProfilePhoto(
        photoId: photo.photoId,
        url: url,
        createdAt: photo.createdAt,
      ));
    }

    List<Map<String, dynamic>> circleCards = const [];
    try {
      final injectedCircleLoader = widget.loadCircle;
      if (injectedCircleLoader != null) {
        circleCards = await injectedCircleLoader(uid);
      } else {
        _circle ??= CircleViewService();
        circleCards = await _circle!.loadForProfile(uid);
      }
    } catch (_) {
      // The basic member-facing preview remains usable if Circle is unavailable.
    }

    return _SelfProfileData(
      profile: profile,
      photoStatuses: statuses,
      visiblePhotos: visiblePhotos,
      circleCards: circleCards,
    );
  }

  Future<void> _reload() async {
    if (_reloadInFlight) return;
    _reloadInFlight = true;
    try {
      final next = _load();
      if (mounted) {
        setState(() {
          _future = next;
        });
      }
      try {
        await next;
      } catch (_) {
        // FutureBuilder owns the visible error state for this request.
      }
    } finally {
      _reloadInFlight = false;
    }
  }

  Future<void> _editProfile() async {
    final injectedAction = widget.editProfileAction;
    if (injectedAction != null) {
      await injectedAction();
    } else {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => const Scaffold(
            appBar: SkyAppBar(title: Text('Edit profile')),
            body: ProfileScreen(),
          ),
        ),
      );
    }
    if (mounted) await _reload();
  }

  Future<void> _managePhotos() async {
    final injectedAction = widget.managePhotosAction;
    if (injectedAction != null) {
      await injectedAction();
    } else {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => const ProfilePhotosScreen()),
      );
    }
    if (mounted) await _reload();
  }

  Future<void> _signOut() async {
    final injectedAction = widget.signOutAction;
    if (injectedAction != null) {
      await injectedAction();
    } else {
      // Stop pushes to this device before the session ends (X7):
      // unregister is best-effort and never throws, so it can never
      // block a sign-out.
      await PushNotificationService().unregisterCurrentDevice();
      await FirebaseAuth.instance.signOut();
    }

    if (!mounted) return;

    Navigator.of(context).popUntil(
      (route) => route.isFirst,
    );
  }

  String _text(Map<String, dynamic> profile, String key, {int? maxLength}) {
    final raw = profile[key];
    if (raw is! String) return '';
    final value = raw.trim();
    if (maxLength == null || value.length <= maxLength) return value;
    return value.substring(0, maxLength);
  }

  int? _age(Map<String, dynamic> profile) {
    final raw = profile['age'];
    if (raw is! num) return null;
    final value = raw.toInt();
    return value >= 18 && value <= 120 ? value : null;
  }

  List<String> _strings(
    Map<String, dynamic> profile,
    String key, {
    required int maxItems,
    required int maxItemLength,
  }) {
    final raw = profile[key];
    if (raw is! List) return const [];
    final seen = <String>{};
    final output = <String>[];
    for (final item in raw.whereType<String>()) {
      var value = item.trim();
      if (value.isEmpty) continue;
      if (value.length > maxItemLength) {
        value = value.substring(0, maxItemLength);
      }
      if (!seen.add(value)) continue;
      output.add(value);
      if (output.length >= maxItems) break;
    }
    return output;
  }

  Widget _chips(List<String> values) {
    if (values.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: values
          .map((value) => Chip(label: Text(value)))
          .toList(growable: false),
    );
  }

  Widget _photoArea(_SelfProfileData data) {
    final photos = data.visiblePhotos;
    if (photos.isNotEmpty) {
      return SizedBox(
        height: 360,
        child: PageView.builder(
          itemCount: photos.length,
          itemBuilder: (context, index) {
            final photo = photos[index];
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: Image.network(
                  photo.url.toString(),
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => _photoPlaceholder(
                    'This protected photo link expired. Pull down to refresh.',
                  ),
                ),
              ),
            );
          },
        ),
      );
    }

    final approved =
        data.photoStatuses.any((photo) => photo.status == 'active');
    if (approved) {
      return _photoPlaceholder(
        'Your approved profile photo is temporarily unavailable. Pull down to refresh.',
      );
    }

    final pending = data.photoStatuses.any((photo) =>
        photo.status == 'awaiting_upload' ||
        photo.status == 'pending_processing' ||
        photo.status == 'processed_pending_review');
    return _photoPlaceholder(
      pending
          ? 'Your photo is still processing or awaiting review. You will see it here after approval.'
          : 'Add an approved profile photo to see it here.',
    );
  }

  Widget _photoPlaceholder(String message) => Container(
        height: 260,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
        ),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircleAvatar(
                  radius: 48,
                  child: Icon(Icons.person, size: 46),
                ),
                const SizedBox(height: 14),
                Text(message, textAlign: TextAlign.center),
              ],
            ),
          ),
        ),
      );

  List<Map<String, dynamic>> _circleForAudience(_SelfProfileData data) {
    final mapVisibility = _text(data.profile, 'mapVisibility');
    final isConnection = _audience == _PreviewAudience.connection;

    if (mapVisibility == 'private') return const [];
    if (mapVisibility == 'matches_only' && !isConnection) return const [];
    if (mapVisibility != 'public' && mapVisibility != 'matches_only') {
      return const [];
    }

    final output = <Map<String, dynamic>>[];
    for (final raw in data.circleCards) {
      final visibility = raw['visibility']?.toString() ?? 'private';
      if (visibility == 'private') continue;
      if (visibility == 'matches_only' && !isConnection) continue;
      if (visibility != 'public' &&
          visibility != 'matches_only' &&
          visibility != 'unnamed_public') {
        continue;
      }

      final card = Map<String, dynamic>.from(raw);
      // H-10: both preview audiences are non-owners, and the trusted
      // Circle view now withholds every card's name and note from
      // non-owners at any visibility - so the preview removes them
      // from every card too, not only unnamed_public ones.
      card.remove('displayNameOptional');
      card.remove('note');
      output.add(card);
    }
    output.sort((a, b) =>
        (a['sortOrder'] as num? ?? 0).compareTo(b['sortOrder'] as num? ?? 0));
    return output;
  }

  String _circleEmptyText(_SelfProfileData data) {
    final mapVisibility = _text(data.profile, 'mapVisibility');
    final isConnection = _audience == _PreviewAudience.connection;
    if (mapVisibility == 'private') {
      return 'Your Circle is private, so it is not shown in this member-facing preview.';
    }
    if (mapVisibility == 'matches_only' && !isConnection) {
      return 'Your Circle is shared with connections only.';
    }
    return 'No Circle details are shared with this audience.';
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_SelfProfileData>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError || snapshot.data == null) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.cloud_off_outlined, size: 52),
                  const SizedBox(height: 14),
                  Text(
                    'Could not load your profile preview',
                    style: Theme.of(context).textTheme.titleLarge,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Your profile was not changed. Try again to request fresh protected profile data.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                      onPressed: _reload, child: const Text('Try again')),
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: _signOut,
                    icon: const Icon(Icons.logout_rounded),
                    label: const Text('Log out'),
                  ),
                ],
              ),
            ),
          );
        }

        final data = snapshot.data!;
        final profile = data.profile;
        final displayName = _text(profile, 'displayName', maxLength: 80).isEmpty
            ? 'Your profile'
            : _text(profile, 'displayName', maxLength: 80);
        final age = _age(profile);
        final location = [
          _text(profile, 'city', maxLength: 100),
          _text(profile, 'region', maxLength: 100),
        ].where((value) => value.isNotEmpty).join(', ');
        final headline = _text(profile, 'headline', maxLength: 160);
        final bio = _text(profile, 'bio', maxLength: 1500);
        final pronouns = _text(profile, 'pronouns', maxLength: 100);
        final gender = _text(profile, 'genderIdentity', maxLength: 100);
        final orientation = _text(profile, 'orientation', maxLength: 100);
        final structure =
            _text(profile, 'relationshipStructure', maxLength: 120);
        final relationshipStatus =
            _text(profile, 'relationshipStatus', maxLength: 120);
        final lookingFor = _text(profile, 'lookingForNote', maxLength: 1200);
        final customIdentityTags = _strings(
          profile,
          'customIdentityTags',
          maxItems: 12,
          maxItemLength: 100,
        );
        final intentions = _strings(
          profile,
          'intentionTags',
          maxItems: 12,
          maxItemLength: 100,
        );
        final interests = _strings(
          profile,
          'interests',
          maxItems: 20,
          maxItemLength: 100,
        );
        final visibility = _text(profile, 'profileVisibility');
        final circleCards = _circleForAudience(data);

        return RefreshIndicator(
          onRefresh: _reload,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(20),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.visibility_outlined),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'View my profile',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Preview the profile fields and approved protected photos that other members can receive. Private discovery preferences are never shown here.',
                      ),
                      const SizedBox(height: 14),
                      SegmentedButton<_PreviewAudience>(
                        segments: const [
                          ButtonSegment(
                            value: _PreviewAudience.member,
                            icon: Icon(Icons.person_outline),
                            label: Text('Member'),
                          ),
                          ButtonSegment(
                            value: _PreviewAudience.connection,
                            icon: Icon(Icons.people_outline),
                            label: Text('Connection'),
                          ),
                        ],
                        selected: {_audience},
                        onSelectionChanged: (selection) {
                          if (selection.isNotEmpty) {
                            setState(() => _audience = selection.first);
                          }
                        },
                      ),
                      const SizedBox(height: 10),
                      Text(
                        _audience == _PreviewAudience.member
                            ? 'Member preview: how a signed-in member who is not connected to you can see your shared profile.'
                            : 'Connection preview: how an active connection can see profile and Circle fields allowed by your privacy settings.',
                      ),
                      if (visibility == 'hidden') ...[
                        const SizedBox(height: 10),
                        const Text(
                          'Your profile is currently hidden. This is a preview only; hidden profiles are not available through normal member discovery.',
                        ),
                      ] else if (visibility == 'matches_only' &&
                          _audience == _PreviewAudience.member) ...[
                        const SizedBox(height: 10),
                        const Text(
                          'Your profile is set to Connections only, so a non-connected member normally cannot open it. This preview lets you inspect the content safely.',
                        ),
                      ],
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: _editProfile,
                              icon: const Icon(Icons.edit_outlined),
                              label: const Text('Edit profile'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _managePhotos,
                              icon: const Icon(Icons.photo_library_outlined),
                              label: const Text('Photos'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.history_rounded),
                  title: const Text('Past Connections'),
                  subtitle: const Text(
                    'Passed profiles and ended connections',
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FutureBuilder<int>(
                        future: _pastConnectionsBadge,
                        builder: (context, badgeSnapshot) {
                          final count = badgeSnapshot.data ?? 0;
                          if (count <= 0) {
                            return const SizedBox.shrink();
                          }
                          return Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: Badge(label: Text('$count')),
                          );
                        },
                      ),
                      const Icon(Icons.chevron_right_rounded),
                    ],
                  ),
                  onTap: _openPastConnections,
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.notifications_outlined),
                  title: const Text('Notifications'),
                  subtitle: const Text(
                    'Shooting Stars, invitations, and messages',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: _openNotifications,
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: ListTile(
                  leading: const Icon(
                    Icons.logout_rounded,
                  ),
                  title: const Text(
                    'Log out',
                  ),
                  subtitle: const Text(
                    'Sign out of this device',
                  ),
                  trailing: const Icon(
                    Icons.chevron_right_rounded,
                  ),
                  onTap: _signOut,
                ),
              ),
              const SizedBox(height: 16),
              _photoArea(data),
              const SizedBox(height: 18),
              Text(
                age == null ? displayName : '$displayName, $age',
                style: Theme.of(context).textTheme.headlineMedium,
                textAlign: TextAlign.center,
              ),
              if (headline.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(headline, textAlign: TextAlign.center),
              ],
              if (location.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(location, textAlign: TextAlign.center),
              ],
              const SizedBox(height: 22),
              if (pronouns.isNotEmpty ||
                  gender.isNotEmpty ||
                  orientation.isNotEmpty ||
                  customIdentityTags.isNotEmpty)
                _chips([
                  pronouns,
                  gender,
                  orientation,
                  ...customIdentityTags,
                ].where((value) => value.isNotEmpty).toList(growable: false)),
              if (structure.isNotEmpty || relationshipStatus.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  'Relationship style',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 6),
                Text([
                  structure,
                  relationshipStatus,
                ].where((value) => value.isNotEmpty).join(' • ')),
              ],
              if (bio.isNotEmpty) ...[
                const SizedBox(height: 20),
                Text('About', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 6),
                Text(bio),
              ],
              if (intentions.isNotEmpty) ...[
                const SizedBox(height: 20),
                Text('Intentions',
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                _chips(intentions),
              ],
              if (interests.isNotEmpty) ...[
                const SizedBox(height: 20),
                Text('Interests',
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                _chips(interests),
              ],
              if (lookingFor.isNotEmpty) ...[
                const SizedBox(height: 20),
                Text('Looking for',
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 6),
                Text(lookingFor),
              ],
              const SizedBox(height: 26),
              const Divider(),
              const SizedBox(height: 18),
              Text('Circle preview',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 6),
              const Text(
                'Circle cards below are filtered to the selected audience. Private cards remain hidden, and card names and notes are now visible only to you until the other person confirms.',
              ),
              const SizedBox(height: 12),
              if (circleCards.isEmpty)
                Text(_circleEmptyText(data))
              else
                ...circleCards.map((card) {
                  final name =
                      card['displayNameOptional']?.toString().trim() ?? '';
                  final label =
                      card['label']?.toString().trim() ?? 'Connection';
                  final type = card['connectionType']?.toString().trim() ?? '';
                  final status = card['status']?.toString().trim() ?? '';
                  final note = card['note']?.toString().trim() ?? '';
                  final subtitleParts = [type, status]
                      .where((value) => value.isNotEmpty)
                      .join(' • ');
                  return Card(
                    child: ListTile(
                      leading: const Icon(Icons.hub_outlined),
                      title: Text(name.isEmpty ? label : '$label · $name'),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (subtitleParts.isNotEmpty) Text(subtitleParts),
                          if (note.isNotEmpty) Text(note),
                        ],
                      ),
                    ),
                  );
                }),
              const SizedBox(height: 28),
            ],
          ),
        );
      },
    );
  }
}

class _SelfProfileData {
  const _SelfProfileData({
    required this.profile,
    required this.photoStatuses,
    required this.visiblePhotos,
    required this.circleCards,
  });

  final Map<String, dynamic> profile;
  final List<ProfileMediaStatus> photoStatuses;
  final List<VisibleProfilePhoto> visiblePhotos;
  final List<Map<String, dynamic>> circleCards;
}
