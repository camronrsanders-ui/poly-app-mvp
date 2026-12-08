import 'package:flutter/material.dart';

import '../../services/profile_media_service.dart';
import '../../services/profile_views_service.dart';
import 'profile_detail_screen.dart';

typedef ProfileViewSettingsLoader = Future<ProfileViewSettings> Function();
typedef ProfileViewSettingsSaver = Future<ProfileViewSettings> Function({
  required bool viewsSharingEnabled,
});
typedef ProfileViewersLoader = Future<ProfileViewersResult> Function();
typedef ProfileViewerPhotosLoader = Future<List<VisibleProfilePhoto>> Function(
    String ownerUid);
typedef ProfileViewerOpenAction = Future<void> Function(
    Map<String, dynamic> profile);

/// Who viewed your planet (checklist P10).
///
/// The setting is reciprocal opt-in, default OFF, and this screen is
/// honest about both halves of that bargain: OFF shows the explainer
/// and the turn-on control and never a list; ON shows the owner's
/// viewers with coarse recency only (Today / This week / Earlier —
/// the backend never sends an exact time). Turning the setting off
/// clears the list on the spot; the backend hides it everywhere else
/// at the same moment, because every read is re-gated against both
/// people's current settings.
class ProfileViewersScreen extends StatefulWidget {
  const ProfileViewersScreen({super.key})
      : _loadSettings = null,
        _saveSettings = null,
        _loadViewers = null,
        _loadVisiblePhotos = null,
        _openProfile = null;

  @visibleForTesting
  const ProfileViewersScreen.test({
    super.key,
    required ProfileViewSettingsLoader loadSettings,
    required ProfileViewSettingsSaver saveSettings,
    required ProfileViewersLoader loadViewers,
    required ProfileViewerPhotosLoader loadVisiblePhotos,
    ProfileViewerOpenAction? openProfile,
  })  : _loadSettings = loadSettings,
        _saveSettings = saveSettings,
        _loadViewers = loadViewers,
        _loadVisiblePhotos = loadVisiblePhotos,
        _openProfile = openProfile;

  final ProfileViewSettingsLoader? _loadSettings;
  final ProfileViewSettingsSaver? _saveSettings;
  final ProfileViewersLoader? _loadViewers;
  final ProfileViewerPhotosLoader? _loadVisiblePhotos;
  final ProfileViewerOpenAction? _openProfile;

  @override
  State<ProfileViewersScreen> createState() => _ProfileViewersScreenState();
}

class _ProfileViewersScreenState extends State<ProfileViewersScreen> {
  ProfileViewsService? _viewsService;
  ProfileMediaService? _mediaService;

  ProfileViewsService get _views => _viewsService ??= ProfileViewsService();
  ProfileMediaService get _media => _mediaService ??= ProfileMediaService();

  bool _loadingSettings = true;
  bool _settingsLoadFailed = false;
  bool _viewsSharingEnabled = false;
  bool _savingSetting = false;

  bool _loadingViewers = false;
  bool _viewersLoadFailed = false;
  List<ProfileViewer> _viewers = const [];

  /// Monotonic token for viewers-list requests. A list response is
  /// applied only while it is still the newest request AND no sharing
  /// change has happened since it started: an older response that
  /// lands after the member turned sharing off must never restore
  /// the ON state or the list it cleared.
  int _viewersRequestGeneration = 0;

  final Map<String, Future<List<VisibleProfilePhoto>>> _photoFutures = {};

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<ProfileViewSettings> _requestSettings() {
    final injected = widget._loadSettings;
    return injected != null ? injected() : _views.loadMySettings();
  }

  Future<ProfileViewersResult> _requestViewers() {
    final injected = widget._loadViewers;
    return injected != null ? injected() : _views.loadMyViewers();
  }

  Future<void> _loadSettings() async {
    setState(() {
      _loadingSettings = true;
      _settingsLoadFailed = false;
    });
    try {
      final settings = await _requestSettings();
      if (!mounted) return;
      setState(() {
        _viewsSharingEnabled = settings.viewsSharingEnabled;
        _loadingSettings = false;
      });
      if (settings.viewsSharingEnabled) await _loadViewers();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingSettings = false;
        _settingsLoadFailed = true;
      });
    }
  }

  Future<void> _loadViewers() async {
    final generation = ++_viewersRequestGeneration;
    setState(() {
      _loadingViewers = true;
      _viewersLoadFailed = false;
    });
    try {
      final result = await _requestViewers();
      if (!mounted || generation != _viewersRequestGeneration) return;
      setState(() {
        _loadingViewers = false;
        // Trust the projection: if the backend says the setting is
        // off (changed anywhere), the list does not exist here either.
        _viewsSharingEnabled = result.viewsSharingEnabled;
        _viewers = result.viewsSharingEnabled ? result.viewers : const [];
      });
    } catch (_) {
      if (!mounted || generation != _viewersRequestGeneration) return;
      setState(() {
        _loadingViewers = false;
        _viewersLoadFailed = true;
      });
    }
  }

  Future<void> _setViewsSharing(bool enabled) async {
    if (_savingSetting) return;
    // A sharing change invalidates every list request still in
    // flight: their responses describe the state BEFORE this change.
    _viewersRequestGeneration++;
    final previous = _viewsSharingEnabled;
    setState(() {
      _savingSetting = true;
      _viewsSharingEnabled = enabled;
      // Off takes effect immediately on this screen too: the list is
      // gone the moment the switch moves, not when the server replies.
      if (!enabled) _viewers = const [];
    });
    try {
      final injected = widget._saveSettings;
      final settings = injected != null
          ? await injected(viewsSharingEnabled: enabled)
          : await _views.updateMySettings(viewsSharingEnabled: enabled);
      if (!mounted) return;
      setState(() {
        _savingSetting = false;
        _viewsSharingEnabled = settings.viewsSharingEnabled;
        if (!settings.viewsSharingEnabled) _viewers = const [];
      });
      if (settings.viewsSharingEnabled) await _loadViewers();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _savingSetting = false;
        _viewsSharingEnabled = previous;
      });
      // The switch fell back to ON: restore the list it had cleared.
      if (previous) await _loadViewers();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save that setting. Please try again.'),
        ),
      );
    }
  }

  Future<List<VisibleProfilePhoto>> _photosFor(String uid) {
    return _photoFutures.putIfAbsent(uid, () {
      final injected = widget._loadVisiblePhotos;
      return injected != null ? injected(uid) : _media.listVisiblePhotos(uid);
    });
  }

  Future<void> _openViewer(ProfileViewer viewer) async {
    final injected = widget._openProfile;
    if (injected != null) {
      await injected(viewer.profile);
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ProfileDetailScreen(profile: viewer.profile),
      ),
    );
  }

  Widget _viewerPhoto(ProfileViewer viewer) {
    return SizedBox.square(
      dimension: 56,
      child: ClipOval(
        child: FutureBuilder<List<VisibleProfilePhoto>>(
          future: _photosFor(viewer.uid),
          builder: (context, snapshot) {
            // The same three states as the orbit (spec §6.1): a failed
            // listing is a failed photo — the distinct broken tile,
            // never the person's initial. Waiting and genuinely empty
            // listings show the initial.
            if (snapshot.hasError) return _photoFailed();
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
                frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
                  final loaded = wasSynchronouslyLoaded || frame != null;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      _photoInitial(viewer),
                      AnimatedOpacity(
                        opacity: loaded ? 1 : 0,
                        duration: const Duration(milliseconds: 180),
                        child: child,
                      ),
                    ],
                  );
                },
                errorBuilder: (_, __, ___) => _photoFailed(),
              );
            }
            return _photoInitial(viewer);
          },
        ),
      ),
    );
  }

  Widget _photoInitial(ProfileViewer viewer) {
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: colors.secondaryContainer,
      child: Center(
        child: Text(
          viewer.displayName.characters.first.toUpperCase(),
          style: Theme.of(context).textTheme.titleLarge?.copyWith(
                color: colors.onSecondaryContainer,
                fontWeight: FontWeight.w800,
              ),
        ),
      ),
    );
  }

  Widget _photoFailed() {
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      key: const ValueKey<String>('profile-viewer-photo-failed'),
      color: colors.errorContainer,
      child: Center(
        child: Icon(
          Icons.broken_image_outlined,
          color: colors.onErrorContainer,
          semanticLabel: 'Photo could not be loaded',
        ),
      ),
    );
  }

  Widget _settingSwitch() {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('Share my profile views'),
      subtitle: const Text(
        "When this is on, people whose profiles you view can see that "
        "you viewed them — and you can see who viewed yours. "
        "It's always both ways.",
      ),
      value: _viewsSharingEnabled,
      onChanged: _savingSetting ? null : _setViewsSharing,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Who viewed your planet')),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loadingSettings) {
      return const Center(
        child: CircularProgressIndicator(
          semanticsLabel: 'Loading profile view settings',
        ),
      );
    }
    if (_settingsLoadFailed) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_outlined, size: 52),
              const SizedBox(height: 14),
              Text(
                "Couldn't load your profile view settings",
                style: Theme.of(context).textTheme.titleLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              const Text(
                'Nothing was changed. Check your connection and try again.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _loadSettings,
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
      );
    }
    if (!_viewsSharingEnabled) {
      return ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            'Profile views are off',
            style: Theme.of(context).textTheme.headlineMedium,
          ),
          const SizedBox(height: 8),
          const Text(
            'A view means opening a full profile — never a glance, a '
            'peek, or passing someone in the orbit. While this is off, '
            'your views are never recorded, and nobody\u2019s views of '
            'your planet are shown to you.',
          ),
          const SizedBox(height: 12),
          _settingSwitch(),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        _settingSwitch(),
        const SizedBox(height: 8),
        const Divider(),
        const SizedBox(height: 8),
        if (_loadingViewers)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: CircularProgressIndicator(
                semanticsLabel: 'Loading your viewers',
              ),
            ),
          )
        else if (_viewersLoadFailed) ...[
          const Text("Couldn't load your viewers."),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _loadViewers,
            child: const Text('Retry'),
          ),
        ] else if (_viewers.isEmpty)
          const Text(
            'Nobody has viewed your planet yet. Views appear here only '
            'from people who also have profile views on.',
          )
        else
          ..._viewers.map(
            (viewer) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: _viewerPhoto(viewer),
              title: Text(viewer.displayName),
              subtitle: Text('Viewed your planet · ${viewer.recencyLabel}'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _openViewer(viewer),
            ),
          ),
      ],
    );
  }
}
