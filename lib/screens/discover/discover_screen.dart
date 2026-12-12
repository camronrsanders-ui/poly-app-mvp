import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../config/discovery_options.dart';
import '../../services/connection_service.dart';
import '../../services/discover_location_service.dart';
import '../../services/discovery_service.dart';
import '../../services/past_connections_service.dart';
import '../../services/profile_media_service.dart';
import '../../services/shooting_star_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/discovery_orbit.dart';
import '../../widgets/learn_entry_button.dart';
import '../../widgets/shooting_star_celestial.dart';
import '../../widgets/shooting_star_mark.dart';
import '../../widgets/safety_entry_button.dart';
import '../../widgets/orbit_night_sky.dart';
import '../profile/profile_detail_screen.dart';
import '../learn/learn_screen.dart';
import '../safety/safety_center_screen.dart';
import 'shooting_star_review_screen.dart';

class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({
    super.key,
    this.discovery,
    this.locationProvider,
    this.locationSession,
    this.likeUser,
    this.passUser,
    this.returnPassedProfile,
    this.onViewProfile,
    this.profileImageBuilder,
    this.profilePhotosLoader,
    this.shootingStarRepository,
    this.openLearnAction,
  });

  final DiscoverRepository? discovery;
  final DiscoverLocationProvider? locationProvider;
  final DiscoverLocationSession? locationSession;
  final Future<bool> Function(String uid)? likeUser;
  final Future<void> Function(String uid)? passUser;

  /// Undo seam for a Pass (spec §5b.4): returns a passed profile to
  /// the queue through the Past Connections callable. Defaults to
  /// [PastConnectionsService.returnPassedProfile].
  final Future<void> Function(String uid)? returnPassedProfile;
  final ValueChanged<Map<String, dynamic>>? onViewProfile;

  /// Overrides the header Learn entry's action in tests. Production
  /// leaves this null: the entry pushes the Learn screen itself.
  final VoidCallback? openLearnAction;

  final Widget Function(String uid)? profileImageBuilder;
  final Future<List<VisibleProfilePhoto>> Function(String uid)?
      profilePhotosLoader;
  final ShootingStarRepository? shootingStarRepository;

  @override
  State<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends State<DiscoverScreen> {
  static const _locationRefreshInterval = Duration(minutes: 15);
  static const _prefetchRemainingProfiles = 3;
  static const _maximumRetainedProfiles = 60;
  static const _retainedProfilesBehindFocus = 15;
  static const _maximumPhotoFutures = 20;

  late final DiscoverRepository _discovery;
  late final DiscoverLocationProvider _locationProvider;
  late final DiscoverLocationSession _locationSession;
  late final Future<bool> Function(String uid) _likeUser;
  late final Future<void> Function(String uid) _passUser;
  late final Future<void> Function(String uid) _returnPassedProfile;
  late final Future<List<VisibleProfilePhoto>> Function(String uid)?
      _profilePhotosLoader;
  final Set<String> _actingOn = {};
  final Set<String> _sessionUids = {};
  final Map<String, int> _sessionOrdinals = {};
  // Explicit Pass/Connect/Block removals affect the displayed count.
  // Paginated, memory-trimmed profiles must still count as delivered.
  final Set<int> _removedSessionOrdinals = <int>{};
  final Map<String, Future<List<VisibleProfilePhoto>>> _photoFutures = {};
  Future<void> _photoLoadTail = Future<void>.value();
  ShootingStarRepository? _starRepository;
  ShootingStarInbox? _starInbox;
  bool _starLoadFailed = false;
  List<Map<String, dynamic>> _profiles = const [];
  String? _nextCursor;
  int _distanceMiles = defaultDiscoverDistanceMiles;
  int _sessionGeneration = 0;
  int _sessionDeliveredCount = 0;
  int _focusedIndex = 0;
  bool _initializing = true;
  bool _loadingInitialPage = false;
  bool _prefetching = false;
  bool _hasMore = false;
  bool _savingDistance = false;
  Object? _setupError;
  Object? _pageError;
  bool _decisionLimitReached = false;
  DiscoverLocationStatus? _locationProblem;

  @override
  void initState() {
    super.initState();
    _discovery = widget.discovery ?? DiscoveryService();
    _locationProvider =
        widget.locationProvider ?? const PlatformDiscoverLocationProvider();
    _locationSession = widget.locationSession ?? DiscoverLocationSession.shared;
    if (widget.likeUser != null && widget.passUser != null) {
      _likeUser = widget.likeUser!;
      _passUser = widget.passUser!;
    } else {
      final connections = ConnectionService();
      _likeUser = widget.likeUser ?? connections.likeUser;
      _passUser = widget.passUser ?? connections.passUser;
    }
    // Lazy: constructing the service touches Firebase singletons, so
    // the default is a closure that builds it only when an Undo is
    // actually tapped (tests inject the seam or never tap Undo).
    _returnPassedProfile = widget.returnPassedProfile ??
        ((uid) => PastConnectionsService().returnPassedProfile(uid));
    _profilePhotosLoader = widget.profileImageBuilder == null
        ? widget.profilePhotosLoader ?? ProfileMediaService().listVisiblePhotos
        : null;
    _initializeDiscover();
    unawaited(_loadShootingStars());
  }

  ShootingStarRepository get _stars => _starRepository ??=
      widget.shootingStarRepository ?? ShootingStarService();

  /// Loads the shooting-star inbox (received stars + quota). A
  /// failure is never silent: the banner still hides (there is
  /// nothing confirmed to announce), but the focus panel swaps the
  /// send action for a small retryable "Couldn't load star options"
  /// note rather than the feature vanishing without a trace.
  ///
  /// A failure after an earlier success is no different: from that
  /// moment the earlier inbox's quota state is unverified, so the
  /// send action is withdrawn (see the DiscoveryOrbit construction)
  /// and the note takes its place until a load succeeds again.
  /// Confirmed state is never rewritten — a star that truly sent
  /// stays in the inbox; only the offer to send another one waits
  /// for re-verification.
  Future<void> _loadShootingStars() async {
    try {
      final inbox = await _stars.loadInbox();
      if (!mounted) return;
      setState(() {
        _starInbox = inbox;
        _starLoadFailed = false;
      });
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint('Shooting stars load failed: $error');
        debugPrintStack(stackTrace: stackTrace);
      }
      if (!mounted) return;
      setState(() => _starLoadFailed = true);
    }
  }

  ShootingStarButtonState? _shootingStarStateFor(String uid) {
    final inbox = _starInbox;
    if (inbox == null) return null;
    return shootingStarAvailabilityFor(inbox, uid).state;
  }

  String? get _nextFreeStarLabel {
    final nextFree = _starInbox?.quota.nextFreeStarAtMs;
    return nextFree == null ? null : shootingStarDateLabel(nextFree);
  }

  VoidCallback? _closeStarDeparture;

  Future<void> _shootStar(Map<String, dynamic> profile) async {
    final uid = profile['uid'] as String?;
    if (uid == null || _actingOn.contains(uid)) return;

    setState(() => _actingOn.add(uid));
    try {
      final outcome = await _stars.sendStar(uid);
      if (!mounted) return;
      _closeStarDeparture?.call();
      _closeStarDeparture = showShootingStarDeparture(context);
      final inbox = _starInbox;
      if (inbox != null) {
        setState(() {
          _starInbox = ShootingStarInbox(
            received: inbox.received,
            sent: [
              ShootingStarSent(
                toUid: uid,
                displayName: profile['displayName']?.toString() ?? 'Member',
                state: ShootingStarSentState.pending,
                createdAtMs: DateTime.now().millisecondsSinceEpoch,
                expiresAtMs: outcome.expiresAtMs,
              ),
              ...inbox.sent,
            ],
            quota: ShootingStarQuota(
              limit: inbox.quota.limit,
              windowMs: inbox.quota.windowMs,
              sentInWindow: inbox.quota.sentInWindow + 1,
              nextFreeStarAtMs: outcome.nextFreeStarAtMs,
            ),
          );
        });
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Shooting star sent to ${profile['displayName']?.toString() ?? 'them'}.',
          ),
        ),
      );
    } on ShootingStarQuotaSpentException catch (error) {
      if (!mounted) return;
      final label = error.nextFreeStarAtMs == null
          ? null
          : shootingStarDateLabel(error.nextFreeStarAtMs!);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            label == null
                ? 'You have already sent your free shooting star for now.'
                : 'Your next free shooting star arrives $label.',
          ),
        ),
      );
      unawaited(_loadShootingStars());
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint('Shooting star send failed: $error');
        debugPrintStack(stackTrace: stackTrace);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not send a shooting star right now.'),
        ),
      );
    } finally {
      if (mounted) setState(() => _actingOn.remove(uid));
    }
  }

  Future<void> _reviewNextShootingStar() async {
    final inbox = _starInbox;
    if (inbox == null || inbox.received.isEmpty) return;
    final result = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => ShootingStarReviewScreen(
          star: inbox.received.first,
          repository: _stars,
          loadVisiblePhotos: _profilePhotosLoader,
        ),
      ),
    );
    if (!mounted) return;
    await _loadShootingStars();
    if (!mounted) return;
    if (result == 'connected') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('You connected 🎉')),
      );
    }
  }

  /// The received-stars banner at the top of Discover (D9): the
  /// in-app notification surface for a waiting star. There is no push
  /// infrastructure in the app; like invitations, a waiting star is
  /// surfaced here, impossible to miss, one tap from the review.
  Widget _shootingStarsBanner() {
    final inbox = _starInbox;
    if (inbox == null || inbox.received.isEmpty) {
      return const SizedBox.shrink();
    }
    final count = inbox.received.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 2),
      child: Material(
        color: const Color(0xFF2A1B3D),
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          key: const ValueKey('discover-shooting-stars-banner'),
          borderRadius: BorderRadius.circular(16),
          onTap: _reviewNextShootingStar,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                const ShootingStarGlint(size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    count == 1
                        ? 'A shooting star is waiting for you'
                        : 'Shooting stars for you ($count)',
                    style: const TextStyle(
                      color: Color(0xFFF5EAFF),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const Text(
                  'Review',
                  style: TextStyle(color: Color(0xFFFFE9A8)),
                ),
                const Icon(
                  Icons.chevron_right_rounded,
                  color: Color(0xFFFFE9A8),
                  size: 20,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _closeStarDeparture?.call();
    _sessionGeneration++;
    super.dispose();
  }

  Future<void> _initializeDiscover() async {
    try {
      final distance = await _discovery.loadDistanceMiles();
      if (!mounted) return;
      setState(() {
        _distanceMiles = normalizedDiscoverDistanceMiles(distance);
      });

      // Entry never forces a location rewrite. The shell remounts this
      // screen on every entry, and the updateDiscoverLocation callable is
      // rate-limited server-side, so _refreshLocation with force: false
      // reuses the session's last successful write while it is fresh and
      // writes only when no fresh write exists. A failed write records
      // nothing in the session, so the next entry retries the write.
      final hasLocation = await _refreshLocation(force: false);
      if (!mounted) return;
      if (hasLocation) {
        setState(() => _initializing = false);
        await _startFreshSession();
      } else {
        setState(() => _initializing = false);
      }
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint('Discover setup failed: $error');
        debugPrintStack(stackTrace: stackTrace);
      }
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _setupError = error;
      });
    }
  }

  Future<bool> _refreshLocation({required bool force}) async {
    if (!force &&
        _locationSession.hasFreshLocationWrite(
          DateTime.now(),
          _locationRefreshInterval,
        )) {
      return true;
    }

    final outcome = await _locationProvider.requestCurrentLocation();
    if (!mounted) return false;
    final sample = outcome.sample;
    if (outcome.status != DiscoverLocationStatus.ready || sample == null) {
      setState(() => _locationProblem = outcome.status);
      return false;
    }

    setState(() => _locationProblem = null);
    await _discovery.updateLocation(
      latitude: sample.latitude,
      longitude: sample.longitude,
      accuracyMeters: sample.accuracyMeters,
      observedAt: sample.observedAt,
    );
    if (!mounted) return false;
    _locationSession.recordSuccessfulLocationWrite(DateTime.now());
    setState(() {
      _locationProblem = null;
      _setupError = null;
    });
    return true;
  }

  Future<List<VisibleProfilePhoto>> _photosFor(String uid) {
    if (uid.isEmpty) return Future.value(const <VisibleProfilePhoto>[]);

    return _photoFutures.putIfAbsent(
      uid,
      () {
        final requestGeneration = _sessionGeneration;
        final request = _photoLoadTail.then(
          (_) => requestGeneration == _sessionGeneration
              ? _profilePhotosLoader!(uid)
              : Future.value(const <VisibleProfilePhoto>[]),
        );
        _photoLoadTail = request.then<void>(
          (_) {},
          onError: (Object _, StackTrace __) {},
        );
        return request;
      },
    );
  }

  void _primeProfilePhoto(Map<String, dynamic>? profile) {
    if (_profilePhotosLoader == null || profile == null) return;
    final uid = _profileUid(profile);
    if (uid == null) return;
    _photosFor(uid).ignore();
  }

  String? _profileUid(Map<String, dynamic> profile) {
    final uid = profile['uid']?.toString().trim() ?? '';
    return uid.isEmpty ? null : uid;
  }

  Future<void> _startFreshSession() async {
    if (!mounted || _locationProblem != null) return;
    final generation = ++_sessionGeneration;
    setState(() {
      _profiles = const [];
      _sessionUids.clear();
      _sessionOrdinals.clear();
      _removedSessionOrdinals.clear();
      _photoFutures.clear();
      _nextCursor = null;
      _sessionDeliveredCount = 0;
      _focusedIndex = 0;
      _loadingInitialPage = true;
      _prefetching = false;
      _hasMore = false;
      _pageError = null;
      _setupError = null;
      _decisionLimitReached = false;
    });

    try {
      final page = await _discovery.loadCandidates(limit: discoverPageSize);
      if (!mounted || generation != _sessionGeneration) return;
      _primeProfilePhoto(page.profiles.firstOrNull);
      setState(() {
        _appendPage(page);
        _loadingInitialPage = false;
      });
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint('Discover first page failed: $error');
        debugPrintStack(stackTrace: stackTrace);
      }
      if (!mounted || generation != _sessionGeneration) return;
      setState(() {
        _loadingInitialPage = false;
        _pageError = error;
      });
    }
  }

  void _appendPage(DiscoverPage page) {
    final nextProfiles = List<Map<String, dynamic>>.of(_profiles);
    for (final profile in page.profiles) {
      final uid = _profileUid(profile);
      if (uid == null || !_sessionUids.add(uid)) continue;
      _sessionDeliveredCount++;
      _sessionOrdinals[uid] = _sessionDeliveredCount;
      nextProfiles.add(profile);
    }
    _nextCursor = page.nextCursor;
    _hasMore = page.hasMore && page.nextCursor != null;
    _profiles = nextProfiles;
    _trimRetainedFeed();
  }

  void _trimRetainedFeed() {
    final overflow = _profiles.length - _maximumRetainedProfiles;
    if (overflow <= 0) return;
    final safeToRemove = math.max(
      0,
      _focusedIndex - _retainedProfilesBehindFocus,
    );
    final removeCount = math.min(overflow, safeToRemove);
    if (removeCount <= 0) return;
    final removed = _profiles.take(removeCount).toList(growable: false);
    _profiles = _profiles.sublist(removeCount);
    _focusedIndex = math.max(0, _focusedIndex - removeCount);
    for (final profile in removed) {
      final uid = _profileUid(profile);
      if (uid != null) _photoFutures.remove(uid);
    }
  }

  Future<void> _prefetchNextPage() async {
    final cursor = _nextCursor;
    if (!mounted || _prefetching || !_hasMore || cursor == null) return;
    final generation = _sessionGeneration;
    setState(() {
      _prefetching = true;
      _pageError = null;
    });
    try {
      final page = await _discovery.loadCandidates(
        limit: discoverPageSize,
        cursor: cursor,
      );
      if (!mounted || generation != _sessionGeneration) return;
      setState(() {
        _appendPage(page);
        _prefetching = false;
      });
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint('Discover prefetch failed: $error');
        debugPrintStack(stackTrace: stackTrace);
      }
      if (!mounted || generation != _sessionGeneration) return;
      setState(() {
        _prefetching = false;
        _pageError = error;
        if (error is DiscoverSessionExpiredException) {
          _hasMore = false;
          _nextCursor = null;
        }
      });
    }
  }

  void _focusChanged(int index) {
    if (!mounted || _profiles.isEmpty) return;
    final nextIndex = index.clamp(0, _profiles.length - 1);
    _primeProfilePhoto(_profiles[nextIndex]);
    if (_focusedIndex != nextIndex) {
      setState(() => _focusedIndex = nextIndex);
    }
    _prunePhotoFutures(nextIndex);
    if (_profiles.length - nextIndex - 1 <= _prefetchRemainingProfiles) {
      unawaited(_prefetchNextPage());
    }
  }

  void _prunePhotoFutures(int focusedIndex) {
    if (_photoFutures.length <= _maximumPhotoFutures) return;
    final retainedUids = <String>{};
    final start = math.max(0, focusedIndex - 7);
    final end = math.min(_profiles.length, focusedIndex + 11);
    for (var index = start; index < end; index++) {
      final uid = _profileUid(_profiles[index]);
      if (uid != null) retainedUids.add(uid);
    }
    _photoFutures.removeWhere((uid, _) => !retainedUids.contains(uid));
  }

  int _remainingSessionOrdinal(int index) {
    final safeIndex = index.clamp(0, _profiles.length - 1);
    final uid = _profileUid(_profiles[safeIndex]);
    final deliveredOrdinal =
        uid == null ? safeIndex + 1 : (_sessionOrdinals[uid] ?? safeIndex + 1);
    final removedBefore = _removedSessionOrdinals
        .where((ordinal) => ordinal < deliveredOrdinal)
        .length;
    return deliveredOrdinal - removedBefore;
  }

  String _counterLabel(int index) {
    if (_profiles.isEmpty) return '0';
    final ordinal = _remainingSessionOrdinal(index);
    final total = _sessionDeliveredCount - _removedSessionOrdinals.length;
    return '$ordinal / $total${_hasMore ? '+' : ''}';
  }

  String _counterSemantics(int index) {
    if (_profiles.isEmpty) return 'No profiles';
    final ordinal = _remainingSessionOrdinal(index);
    return _hasMore
        ? 'Profile $ordinal in this Discover session, more nearby profiles available'
        : 'Profile $ordinal in this Discover session';
  }

  void _reload() {
    if (!mounted || _locationProblem != null) return;
    unawaited(_startFreshSession());
  }

  Future<void> _refresh() async {
    final hasLocation = await _refreshLocation(force: false);
    if (!mounted || !hasLocation) return;
    await _startFreshSession();
  }

  void _removeProfile(String uid) {
    final index = _profiles.indexWhere(
      (profile) => _profileUid(profile) == uid,
    );
    if (index < 0) return;
    setState(() {
      final nextProfiles = List<Map<String, dynamic>>.of(_profiles)
        ..removeAt(index);
      _profiles = nextProfiles;
      final ordinal = _sessionOrdinals[uid];
      if (ordinal != null) _removedSessionOrdinals.add(ordinal);
      _photoFutures.remove(uid);
      _focusedIndex =
          _profiles.isEmpty ? 0 : index.clamp(0, _profiles.length - 1);
    });
    if (_profiles.length - _focusedIndex - 1 <= _prefetchRemainingProfiles) {
      unawaited(_prefetchNextPage());
    }
  }

  /// Puts a profile removed by a Pass back where it was (Pass Undo,
  /// spec §5b.4). The profile map is the one this session already
  /// delivered — nothing about it is fabricated or re-fetched.
  void _restoreProfile(Map<String, dynamic> profile, int index) {
    final uid = _profileUid(profile);
    if (uid == null) return;
    if (_profiles.any((candidate) => _profileUid(candidate) == uid)) return;
    setState(() {
      final nextProfiles = List<Map<String, dynamic>>.of(_profiles);
      final at = index.clamp(0, nextProfiles.length);
      nextProfiles.insert(at, profile);
      _profiles = nextProfiles;
      final ordinal = _sessionOrdinals[uid];
      if (ordinal != null) _removedSessionOrdinals.remove(ordinal);
      _focusedIndex = at;
    });
  }

  Future<void> _undoPass(
    Map<String, dynamic> profile,
    int index,
    String uid,
  ) async {
    try {
      await _returnPassedProfile(uid);
      if (!mounted) return;
      _restoreProfile(profile, index);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Back in your Discover')),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not undo that Pass right now.'),
        ),
      );
    }
  }

  Future<void> _like(Map<String, dynamic> profile) async {
    final uid = profile['uid'] as String?;
    if (uid == null || _actingOn.contains(uid)) return;

    setState(() => _actingOn.add(uid));
    try {
      final matched = await _likeUser(uid);
      if (!mounted) return;
      // A decision just succeeded, so any earlier limit state is over.
      if (_decisionLimitReached) {
        setState(() => _decisionLimitReached = false);
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(matched ? 'You connected 🎉' : 'Interest sent.'),
        ),
      );
      _removeProfile(uid);
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint('Discover like failed: $error');
        debugPrintStack(stackTrace: stackTrace);
      }
      if (!mounted) return;
      if (error is DiscoverDecisionLimitException) {
        setState(() => _decisionLimitReached = true);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('You have reached the free Discover limit for now.'),
          ),
        );
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not send interest right now.')),
      );
    } finally {
      if (mounted) setState(() => _actingOn.remove(uid));
    }
  }

  Future<void> _pass(Map<String, dynamic> profile) async {
    final uid = profile['uid'] as String?;
    if (uid == null || _actingOn.contains(uid)) return;

    setState(() => _actingOn.add(uid));
    try {
      await _passUser(uid);
      if (!mounted) return;
      // A decision just succeeded, so any earlier limit state is over.
      if (_decisionLimitReached) {
        setState(() => _decisionLimitReached = false);
      }
      final removedIndex = _profiles.indexWhere(
        (candidate) => _profileUid(candidate) == uid,
      );
      _removeProfile(uid);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content:
              const Text('Passed. This profile will stay out of Discover.'),
          duration: const Duration(seconds: 5),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () => unawaited(
              _undoPass(profile, removedIndex < 0 ? 0 : removedIndex, uid),
            ),
          ),
        ),
      );
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint('Discover pass failed: $error');
        debugPrintStack(stackTrace: stackTrace);
      }
      if (!mounted) return;
      if (error is DiscoverDecisionLimitException) {
        setState(() => _decisionLimitReached = true);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('You have reached the free Discover limit for now.'),
          ),
        );
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save that Pass right now.')),
      );
    } finally {
      if (mounted) setState(() => _actingOn.remove(uid));
    }
  }

  Future<void> _viewProfile(Map<String, dynamic> profile) async {
    final override = widget.onViewProfile;
    if (override != null) {
      override(profile);
      return;
    }
    final result = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => ProfileDetailScreen(profile: profile),
      ),
    );

    if (!mounted) return;
    if (result == 'liked' || result == 'matched' || result == 'blocked') {
      final uid = _profileUid(profile);
      if (uid != null) _removeProfile(uid);
    }
  }

  Widget _profileImage(String uid) {
    final override = widget.profileImageBuilder;
    if (override != null) return override(uid);
    return FutureBuilder<List<VisibleProfilePhoto>>(
      future: _photosFor(uid),
      builder: (context, snapshot) {
        final photos = snapshot.data ?? const <VisibleProfilePhoto>[];
        if (photos.isNotEmpty) {
          return Image.network(
            photos.first.url.toString(),
            width: double.infinity,
            height: double.infinity,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.high,
            isAntiAlias: true,
            gaplessPlayback: true,
            cacheWidth: 640,
            errorBuilder: (_, __, ___) => _photoFallback(),
          );
        }

        if (snapshot.connectionState == ConnectionState.waiting) {
          return const ColoredBox(
            color: Color(0xFF21122F),
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        return _photoFallback();
      },
    );
  }

  Widget _photoFallback() {
    return const DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(-0.35, -0.4),
          radius: 0.95,
          colors: [
            Color(0xFF68418A),
            Color(0xFF321A43),
            Color(0xFF130B1B),
          ],
        ),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(
            Icons.person_rounded,
            size: 33,
            color: Color(0xFFE8D7F9),
          ),
          Positioned(
            top: 9,
            right: 10,
            child: Icon(
              Icons.auto_awesome,
              size: 10,
              color: Color(0xB3DDB8FF),
            ),
          ),
        ],
      ),
    );
  }

  void _openSafetyCenter() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const SafetyCenterScreen(),
      ),
    );
  }

  void _openLearn() {
    final injectedAction = widget.openLearnAction;
    if (injectedAction != null) {
      injectedAction();
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const LearnPage(),
      ),
    );
  }

  Future<void> _retryLocation() async {
    if (_initializing) return;
    setState(() {
      _initializing = true;
      _setupError = null;
    });
    try {
      final hasLocation = await _refreshLocation(force: true);
      if (!mounted) return;
      setState(() => _initializing = false);
      if (hasLocation) await _startFreshSession();
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint('Discover location retry failed: $error');
        debugPrintStack(stackTrace: stackTrace);
      }
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _setupError = error;
      });
    }
  }

  Future<void> _openLocationSettings() async {
    final status = _locationProblem;
    if (status == null) return;
    await _locationProvider.openSettings(status);
  }

  Future<void> _showDistancePicker() async {
    if (_savingDistance) return;
    final selected = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => AppTheme.darkModal(
        _DiscoverDistanceSheet(selectedMiles: _distanceMiles),
      ),
    );
    if (selected == null || selected == _distanceMiles || !mounted) return;
    await _setDistance(selected);
  }

  Future<void> _setDistance(int distanceMiles) async {
    if (_savingDistance ||
        !discoverDistanceOptionsMiles.contains(distanceMiles)) {
      return;
    }
    setState(() => _savingDistance = true);
    try {
      await _discovery.saveDistanceMiles(distanceMiles);
      if (!mounted) return;
      setState(() => _distanceMiles = distanceMiles);
      if (_locationProblem == null) await _startFreshSession();
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint('Discover distance update failed: $error');
        debugPrintStack(stackTrace: stackTrace);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not update your Discover radius right now.'),
        ),
      );
    } finally {
      if (mounted) setState(() => _savingDistance = false);
    }
  }

  Widget _locationUnavailable(DiscoverLocationStatus status) {
    final servicesDisabled = status == DiscoverLocationStatus.servicesDisabled;
    final permissionUnavailable = status == DiscoverLocationStatus.denied ||
        status == DiscoverLocationStatus.restricted;
    return _StateMessage(
      icon: Icons.location_off_outlined,
      title: 'Nearby Discover needs your location',
      text: servicesDisabled
          ? 'Turn on Location Services, then retry. Polycircle only requests a foreground location when Discover needs it.'
          : permissionUnavailable
              ? 'Allow location while using Polycircle to find nearby worlds. Your precise coordinates are never shown to other members.'
              : 'We could not get a current location. Check your connection and device location, then retry.',
      action: Wrap(
        alignment: WrapAlignment.center,
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xs,
        children: [
          FilledButton.tonalIcon(
            key: const ValueKey('discover-location-retry'),
            onPressed: _retryLocation,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Retry'),
          ),
          if (servicesDisabled || permissionUnavailable)
            OutlinedButton.icon(
              key: const ValueKey('discover-location-settings'),
              onPressed: _openLocationSettings,
              icon: const Icon(Icons.settings_outlined),
              label: const Text('Open settings'),
            ),
        ],
      ),
    );
  }

  Widget _discoverContent() {
    if (_loadingInitialPage) {
      return const _DiscoverLoadingState();
    }

    final pageError = _pageError;
    if (_profiles.isEmpty && pageError != null) {
      if (pageError is DiscoverLocationRequiredException) {
        return _locationUnavailable(DiscoverLocationStatus.unavailable);
      }
      return _StateMessage(
        icon: Icons.cloud_off_outlined,
        title: 'Discover is taking a break',
        text:
            'We could not load profiles. Check your connection and try again.',
        debugDetails: kDebugMode ? pageError.toString() : null,
        action: FilledButton.tonalIcon(
          onPressed: _reload,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('Try again'),
        ),
      );
    }

    if (_profiles.isEmpty) {
      final nextDistance = nextDiscoverDistanceMiles(_distanceMiles);
      return _StateMessage(
        icon: Icons.travel_explore_rounded,
        title: 'No new worlds within $_distanceMiles miles.',
        text:
            'You’re caught up nearby. Refresh to check again, or choose a wider radius when you want to explore farther.',
        action: Wrap(
          alignment: WrapAlignment.center,
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.xs,
          children: [
            FilledButton.tonalIcon(
              key: const ValueKey('discover-empty-refresh'),
              onPressed: _reload,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Refresh'),
            ),
            if (nextDistance != null)
              OutlinedButton.icon(
                key: const ValueKey('discover-increase-radius'),
                onPressed: () => _setDistance(nextDistance),
                icon: const Icon(Icons.radar_rounded),
                label: Text('Increase to $nextDistance mi'),
              ),
          ],
        ),
      );
    }

    final atEnd = !_hasMore && _focusedIndex >= _profiles.length - 1;
    final nextDistance = nextDiscoverDistanceMiles(_distanceMiles);
    return RefreshIndicator(
      color: AppTheme.accentBlue,
      backgroundColor: const Color(0xFF21122F),
      onRefresh: _refresh,
      child: ListView(
        key: const ValueKey('discover-world-scroll-view'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(0, AppSpacing.xxs, 0, AppSpacing.xl),
        children: [
          if (_decisionLimitReached)
            const _DiscoverDecisionLimitBanner(
              key: ValueKey('discover-decision-limit'),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0x45140C1D),
                borderRadius: BorderRadius.circular(AppRadius.xl),
                border: Border.all(color: const Color(0x664A2B61)),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x66000000),
                    blurRadius: 24,
                    offset: Offset(0, 10),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppRadius.xl),
                child: DiscoveryOrbit(
                  profiles: _profiles,
                  imageBuilder: _profileImage,
                  onViewProfile: _viewProfile,
                  onLike: _like,
                  onPass: _pass,
                  onShootStar: (_starInbox == null || _starLoadFailed)
                      ? null
                      : _shootStar,
                  shootingStarStateFor: _shootingStarStateFor,
                  nextFreeStarLabel: _nextFreeStarLabel,
                  shootingStarLoadFailed: _starLoadFailed,
                  onRetryShootingStars: () => unawaited(_loadShootingStars()),
                  isActing: (uid) => _actingOn.contains(uid),
                  onFocusChanged: _focusChanged,
                  onRequestMore: () => unawaited(_prefetchNextPage()),
                  hasMoreProfiles: _hasMore,
                  loadingMore: _prefetching,
                  counterLabelBuilder: _counterLabel,
                  counterSemanticsBuilder: _counterSemantics,
                ),
              ),
            ),
          ),
          if (_prefetching && _focusedIndex >= _profiles.length - 1)
            const Padding(
              key: ValueKey('discover-page-boundary-loading'),
              padding:
                  EdgeInsets.only(top: AppSpacing.sm, bottom: AppSpacing.xs),
              child: Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                ),
              ),
            ),
          if (pageError != null && !_prefetching && _hasMore)
            _DiscoverPagingMessage(
              key: const ValueKey('discover-page-retry'),
              icon: Icons.cloud_off_outlined,
              text: 'The next nearby worlds could not load yet.',
              actionLabel: 'Retry',
              onAction: () => unawaited(_prefetchNextPage()),
            ),
          if (atEnd)
            _DiscoverPagingMessage(
              key: const ValueKey('discover-end-of-results'),
              icon: Icons.auto_awesome_rounded,
              text: 'You’ve explored the nearby worlds available right now.',
              actionLabel: 'Refresh',
              onAction: _reload,
              secondaryLabel: nextDistance == null ? null : 'Increase radius',
              onSecondary: nextDistance == null
                  ? null
                  : () => _setDistance(nextDistance),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: AppTheme.dark,
      child: _DiscoverWorld(
        onOpenSafetyCenter: _openSafetyCenter,
        onOpenLearn: _openLearn,
        distanceMiles: _distanceMiles,
        distanceBusy: _savingDistance,
        onChangeDistance: _showDistancePicker,
        child: Column(
          children: [
            _shootingStarsBanner(),
            Expanded(
              child: _initializing
                  ? const _DiscoverLoadingState()
                  : _locationProblem != null
                      ? _locationUnavailable(_locationProblem!)
                      : _setupError != null
                          ? _StateMessage(
                              icon: Icons.cloud_off_outlined,
                              title: 'Discover is taking a break',
                              text:
                                  'We could not prepare nearby Discover. Check your connection and try again.',
                              debugDetails:
                                  kDebugMode ? _setupError.toString() : null,
                              action: FilledButton.tonalIcon(
                                onPressed: _retryLocation,
                                icon: const Icon(Icons.refresh_rounded),
                                label: const Text('Try again'),
                              ),
                            )
                          : _discoverContent(),
            ),
          ],
        ),
      ),
    );
  }
}

class _DiscoverPagingMessage extends StatelessWidget {
  const _DiscoverPagingMessage({
    super.key,
    required this.icon,
    required this.text,
    required this.actionLabel,
    required this.onAction,
    this.secondaryLabel,
    this.onSecondary,
  });

  final IconData icon;
  final String text;
  final String actionLabel;
  final VoidCallback onAction;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  @override
  Widget build(BuildContext context) {
    final semantic = PolycircleColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.xs,
      ),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.sm),
        decoration: BoxDecoration(
          color: semantic.surfaceRaised.withValues(alpha: 0.82),
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: semantic.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .primary
                        .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                  alignment: Alignment.center,
                  child: Icon(icon, size: 20, color: AppTheme.accentBlue),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    text,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: semantic.textSecondary,
                          height: 1.35,
                        ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xxs,
              children: [
                TextButton(onPressed: onAction, child: Text(actionLabel)),
                if (secondaryLabel != null && onSecondary != null)
                  TextButton(
                    onPressed: onSecondary,
                    child: Text(secondaryLabel!),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The free-tier Discover decision limit state (D10). Plain and honest:
/// it says what paused and when it opens again, and it carries no action
/// button — there is nothing to buy and nothing to retry, because
/// browsing itself is never blocked. Decisions unlock on their own as
/// the rolling 24-hour window moves.
class _DiscoverDecisionLimitBanner extends StatelessWidget {
  const _DiscoverDecisionLimitBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final semantic = PolycircleColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.xs,
      ),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.sm),
        decoration: BoxDecoration(
          color: semantic.surfaceRaised.withValues(alpha: 0.82),
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: semantic.border),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: Theme.of(context)
                    .colorScheme
                    .primary
                    .withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              alignment: Alignment.center,
              child: const Icon(
                Icons.hourglass_top_rounded,
                size: 20,
                color: AppTheme.accentBlue,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                'You have reached the free Discover limit for now. '
                'Passing and sending interest open up again as your '
                '24-hour window moves — and you can keep browsing.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: semantic.textSecondary,
                      height: 1.35,
                    ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DiscoverWorld extends StatelessWidget {
  const _DiscoverWorld({
    required this.onOpenSafetyCenter,
    required this.onOpenLearn,
    required this.distanceMiles,
    required this.distanceBusy,
    required this.onChangeDistance,
    required this.child,
  });

  final VoidCallback onOpenSafetyCenter;
  final VoidCallback onOpenLearn;
  final int distanceMiles;
  final bool distanceBusy;
  final VoidCallback onChangeDistance;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = PolycircleColors.of(context);
    return ColoredBox(
      key: const ValueKey('discover-cosmic-world'),
      color: OrbitNightSky.baseColor,
      child: Stack(
        children: [
          // Founder ruling, Dec 9: the orbit itself stays still
          // while a card is viewed, but the sky behind it keeps
          // moving — the shared night sky's own drift, the same
          // living backdrop My Circle already uses.
          const Positioned.fill(child: OrbitNightSky(driftEnabled: true)),
          SafeArea(
            bottom: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.lg,
                    AppSpacing.sm,
                    AppSpacing.sm,
                    AppSpacing.xs,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  width: 9,
                                  height: 9,
                                  decoration: const BoxDecoration(
                                    color: AppTheme.accentPink,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: AppSpacing.xs),
                                Expanded(
                                  child: Text(
                                    'Explore your orbit',
                                    style:
                                        theme.textTheme.headlineSmall?.copyWith(
                                      color: semantic.textPrimary,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.35,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: AppSpacing.xxs),
                            Text(
                              'Move through the people whose worlds may cross yours.',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: semantic.textSecondary,
                                height: 1.35,
                              ),
                            ),
                            const SizedBox(height: AppSpacing.sm),
                            Semantics(
                              button: true,
                              label:
                                  'Discovery radius, within $distanceMiles miles',
                              hint: 'Activate to change your nearby radius',
                              child: OutlinedButton.icon(
                                key: const ValueKey('discover-radius-control'),
                                onPressed:
                                    distanceBusy ? null : onChangeDistance,
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: semantic.textPrimary,
                                  backgroundColor: semantic.surfaceRaised
                                      .withValues(alpha: 0.70),
                                  side:
                                      BorderSide(color: semantic.borderStrong),
                                  minimumSize: const Size(
                                    0,
                                    AppTheme.minimumTapTarget,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.md,
                                    vertical: AppSpacing.xs,
                                  ),
                                  shape: const StadiumBorder(),
                                ),
                                icon: distanceBusy
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.location_on_outlined,
                                        size: 18,
                                      ),
                                label: Text('Within $distanceMiles mi'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                // Founder direction + refinement, 2026-12-07: the
                // header carries BOTH labeled entries — Learn and
                // Safety — high-contrast in the dark theme's
                // textPrimary (0xFFF8F1FF, near-white) on the night
                // sky, never muted purple-on-purple. They get their
                // own row so the labels keep full width at 200%
                // text scale instead of squeezing the title column.
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.lg,
                    AppSpacing.xs,
                    AppSpacing.sm,
                    AppSpacing.xs,
                  ),
                  child: Row(
                    children: [
                      LearnEntryButton(
                        onPressed: onOpenLearn,
                        foregroundColor: semantic.textPrimary,
                        backgroundColor:
                            semantic.surfaceRaised.withValues(alpha: 0.70),
                        borderColor: semantic.borderStrong,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      SafetyEntryButton(
                        key: const ValueKey('discover-safety-center'),
                        onPressed: onOpenSafetyCenter,
                        foregroundColor: semantic.textPrimary,
                        backgroundColor:
                            semantic.surfaceRaised.withValues(alpha: 0.70),
                        borderColor: semantic.borderStrong,
                      ),
                    ],
                  ),
                ),
                Expanded(child: child),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DiscoverDistanceSheet extends StatelessWidget {
  const _DiscoverDistanceSheet({required this.selectedMiles});

  final int selectedMiles;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = PolycircleColors.of(context);
    return SafeArea(
      top: false,
      child: Container(
        key: const ValueKey('discover-radius-sheet'),
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.sm,
          AppSpacing.lg,
          AppSpacing.xl,
        ),
        decoration: BoxDecoration(
          color: semantic.surface,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AppRadius.xl),
          ),
          border: Border(top: BorderSide(color: semantic.borderStrong)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 42,
                height: 4,
                decoration: BoxDecoration(
                  color: semantic.borderStrong,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              'Explore nearby',
              style: theme.textTheme.titleLarge?.copyWith(
                color: semantic.textPrimary,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: AppSpacing.xxs),
            Text(
              'Choose how far your Orbit reaches. It will never widen silently.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: semantic.textSecondary,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            for (final miles in discoverDistanceOptionsMiles)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Semantics(
                  button: true,
                  selected: miles == selectedMiles,
                  label: '$miles mile Discover radius',
                  child: Material(
                    color: miles == selectedMiles
                        ? theme.colorScheme.primary.withValues(alpha: 0.16)
                        : semantic.surfaceRaised,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      side: BorderSide(
                        color: miles == selectedMiles
                            ? theme.colorScheme.primary
                            : semantic.border,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      key: ValueKey('discover-radius-$miles'),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                      ),
                      textColor: semantic.textPrimary,
                      iconColor: theme.colorScheme.primary,
                      title: Text(
                        '$miles mi',
                        style: theme.textTheme.titleMedium,
                      ),
                      trailing: miles == selectedMiles
                          ? const Icon(Icons.check_circle_rounded)
                          : const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.of(context).pop(miles),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _DiscoverLoadingState extends StatelessWidget {
  const _DiscoverLoadingState();

  @override
  Widget build(BuildContext context) {
    final semantic = PolycircleColors.of(context);
    return Semantics(
      label: 'Loading nearby profiles',
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 220,
                height: 220,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Container(
                      width: 210,
                      height: 210,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: semantic.border),
                      ),
                    ),
                    Container(
                      width: 142,
                      height: 142,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: semantic.border.withValues(alpha: 0.72),
                        ),
                      ),
                    ),
                    Container(
                      width: 84,
                      height: 84,
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [AppTheme.brandPurple, AppTheme.accentPink],
                        ),
                        borderRadius: BorderRadius.circular(AppRadius.xl),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x663DC7F3),
                            blurRadius: 28,
                            spreadRadius: 2,
                          ),
                        ],
                      ),
                      alignment: Alignment.center,
                      child: const Icon(
                        Icons.public_rounded,
                        color: Colors.white,
                        size: 34,
                      ),
                    ),
                    const Positioned(
                      top: 18,
                      right: 42,
                      child: _OrbitDot(color: AppTheme.accentBlue, size: 16),
                    ),
                    const Positioned(
                      bottom: 30,
                      left: 26,
                      child: _OrbitDot(color: AppTheme.accentGold, size: 13),
                    ),
                    const Positioned(
                      bottom: 18,
                      right: 55,
                      child: _OrbitDot(color: AppTheme.accentPink, size: 11),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.xl),
              const CircularProgressIndicator(),
              const SizedBox(height: AppSpacing.md),
              Text(
                'Finding nearby worlds…',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: semantic.textPrimary,
                      fontWeight: FontWeight.w800,
                    ),
              ),
              const SizedBox(height: AppSpacing.xxs),
              Text(
                'Matching your preferences while keeping precise location private.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: semantic.textSecondary,
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OrbitDot extends StatelessWidget {
  const _OrbitDot({required this.color, required this.size});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.42),
            blurRadius: 12,
          ),
        ],
      ),
    );
  }
}

class _StateMessage extends StatelessWidget {
  const _StateMessage({
    required this.icon,
    required this.title,
    required this.text,
    required this.action,
    this.debugDetails,
  });

  final IconData icon;
  final String title;
  final String text;
  final Widget action;
  final String? debugDetails;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final semantic = PolycircleColors.of(context);
    // Tighter vertical padding than the original card: the
    // Discover header now also carries the labeled Learn/Safety
    // entries row, and on a short viewport the state card's
    // actions must stay on screen (they fell below the fold of
    // an 800x600 test surface once the row was added).
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.xl,
          vertical: AppSpacing.xs,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 430),
          child: Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: semantic.surfaceRaised.withValues(alpha: 0.84),
              borderRadius: BorderRadius.circular(AppRadius.xl),
              border: Border.all(color: semantic.border),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x66000000),
                  blurRadius: 28,
                  offset: Offset(0, 12),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        theme.colorScheme.primary.withValues(alpha: 0.24),
                        AppTheme.accentBlue.withValues(alpha: 0.12),
                      ],
                    ),
                    borderRadius: BorderRadius.circular(AppRadius.xl),
                    border: Border.all(color: semantic.border),
                  ),
                  alignment: Alignment.center,
                  child: Icon(icon, size: 34, color: AppTheme.accentBlue),
                ),
                const SizedBox(height: AppSpacing.lg),
                Text(
                  title,
                  style: theme.textTheme.titleLarge?.copyWith(
                    color: semantic.textPrimary,
                    fontWeight: FontWeight.w800,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  text,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: semantic.textSecondary,
                    height: 1.45,
                  ),
                ),
                if (debugDetails != null && debugDetails!.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  SelectableText(
                    debugDetails!,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: semantic.textMuted,
                    ),
                  ),
                ],
                const SizedBox(height: AppSpacing.lg),
                action,
              ],
            ),
          ),
        ),
      ),
    );
  }
}
