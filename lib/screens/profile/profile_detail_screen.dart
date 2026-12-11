import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/circle_view_service.dart';
import '../../services/connection_service.dart';
import '../../services/farewell_note_policy.dart';
import '../../services/messaging_service.dart';
import '../../services/profile_media_service.dart';
import '../../services/profile_views_service.dart';
import '../../services/safety_service.dart';
import '../../services/shooting_star_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/shooting_star_celestial.dart';
import '../../widgets/shooting_star_mark.dart';
import '../../widgets/sky_app_bar.dart';
import '../../widgets/why_our_worlds_cross.dart';
import '../messages/chat_screen.dart';

typedef ProfileReportAction = Future<void> Function({
  required String reportedUid,
  required String reason,
  required String details,
  required String contentType,
  String? contentId,
  String? conversationId,
});

typedef ProfileCircleLoader = Future<List<Map<String, dynamic>>> Function(
    String ownerUid);

typedef ProfileVisiblePhotosLoader = Future<List<VisibleProfilePhoto>> Function(
    String ownerUid);

typedef ProfileEnsureConversation = Future<String> Function(String otherUid);

typedef ProfileShootingStarAvailabilityLoader = Future<ShootingStarAvailability>
    Function(String otherUid);

typedef ProfileShootingStarSender = Future<ShootingStarSendOutcome> Function(
    String otherUid);

typedef ProfileEndConnectionAction = Future<void> Function(
  String otherUid, {
  String? farewellNote,
});

typedef ProfileOpenConversationAction = Future<void> Function({
  required String conversationId,
  required String otherUid,
  required String otherDisplayName,
});

/// Records one full-profile view (P10). Fire-and-forget: the backend
/// records only under the viewer's own opt-in and every other gate,
/// and a refused or failed record never disturbs the profile on
/// screen. Only this screen — the full profile — carries the hook:
/// orbit presence, scene drift, and hold-to-peek are glances, and a
/// glance is not a view.
typedef ProfileViewRecorder = Future<void> Function(String ownerUid);

class ProfileDetailScreen extends StatefulWidget {
  const ProfileDetailScreen({
    super.key,
    required this.profile,
    this.showConnectAction = true,
    this.isConfirmedConnection = false,
    this.loadShootingStarAvailability,
    this.sendShootingStar,
  })  : _reportUser = null,
        _loadCircle = null,
        _loadVisiblePhotos = null,
        _ensureConversation = null,
        _endConnectionAction = null,
        _openConversation = null,
        _recordView = null,
        _showWorldCrossing = true;

  @visibleForTesting
  const ProfileDetailScreen.test({
    super.key,
    required this.profile,
    this.showConnectAction = false,
    this.isConfirmedConnection = false,
    required ProfileReportAction reportUser,
    required ProfileCircleLoader loadCircle,
    required ProfileVisiblePhotosLoader loadVisiblePhotos,
    ProfileEnsureConversation? ensureConversation,
    ProfileEndConnectionAction? endConnection,
    ProfileOpenConversationAction? openConversation,
    ProfileViewRecorder? recordView,
    this.loadShootingStarAvailability,
    this.sendShootingStar,
  })  : _reportUser = reportUser,
        _loadCircle = loadCircle,
        _loadVisiblePhotos = loadVisiblePhotos,
        _ensureConversation = ensureConversation,
        _endConnectionAction = endConnection,
        _openConversation = openConversation,
        _recordView = recordView,
        _showWorldCrossing = false;

  final Map<String, dynamic> profile;
  final bool showConnectAction;

  /// True only when the caller knows — from the connections list
  /// itself, the same source of truth the roster and the orbit
  /// topology use — that this person is a confirmed connection of
  /// the viewer. Never derived from the profile map's own fields:
  /// a co-member's member record and a connection record without a
  /// conversation are indistinguishable that way. Only a confirmed
  /// connection sees the Message and End connection actions.
  final bool isConfirmedConnection;

  /// Shooting Stars (D8): the send action on a not-yet-connected
  /// profile. Null loaders fall back to the real service. A load
  /// failure never renders an unconfirmed quota state and is never
  /// silent either: the actions area shows a small retryable
  /// "Couldn't load star options" note until a load succeeds.
  final ProfileShootingStarAvailabilityLoader? loadShootingStarAvailability;
  final ProfileShootingStarSender? sendShootingStar;
  final ProfileReportAction? _reportUser;
  final ProfileCircleLoader? _loadCircle;
  final ProfileVisiblePhotosLoader? _loadVisiblePhotos;
  final ProfileEnsureConversation? _ensureConversation;
  final ProfileEndConnectionAction? _endConnectionAction;
  final ProfileOpenConversationAction? _openConversation;
  final ProfileViewRecorder? _recordView;
  final bool _showWorldCrossing;

  @override
  State<ProfileDetailScreen> createState() => _ProfileDetailScreenState();
}

class _ProfileDetailScreenState extends State<ProfileDetailScreen> {
  ConnectionService? _connectionService;
  SafetyService? _safetyService;
  ProfileViewsService? _profileViewsService;
  late final ProfileReportAction _reportUser;
  late final ProfileCircleLoader _loadCircle;
  late final ProfileVisiblePhotosLoader _loadVisiblePhotos;
  late final ProfileViewRecorder? _recordView;
  late Future<List<VisibleProfilePhoto>> _photoFuture;
  late final Future<List<Map<String, dynamic>>> _circleFuture;
  bool _acting = false;
  ShootingStarAvailability? _starAvailability;
  bool _starLoadFailed = false;
  bool _starActing = false;

  ConnectionService get _connections =>
      _connectionService ??= ConnectionService();

  SafetyService get _safety => _safetyService ??= SafetyService();

  String get _uid => widget.profile['uid']?.toString() ?? '';
  String _text(String key) => widget.profile[key]?.toString().trim() ?? '';

  @override
  void initState() {
    super.initState();

    final injectedReport = widget._reportUser;
    final injectedCircle = widget._loadCircle;
    final injectedPhotos = widget._loadVisiblePhotos;

    if (injectedReport != null &&
        injectedCircle != null &&
        injectedPhotos != null) {
      _reportUser = injectedReport;
      _loadCircle = injectedCircle;
      _loadVisiblePhotos = injectedPhotos;
      _recordView = widget._recordView;
    } else {
      final safety = _safety;
      final circle = CircleViewService();
      final profileMedia = ProfileMediaService();

      _reportUser = ({
        required String reportedUid,
        required String reason,
        required String details,
        required String contentType,
        String? contentId,
        String? conversationId,
      }) {
        return safety.reportUser(
          reportedUid: reportedUid,
          reason: reason,
          details: details,
          contentType: contentType,
          contentId: contentId,
          conversationId: conversationId,
        );
      };

      _loadCircle = circle.loadForProfile;
      _loadVisiblePhotos = profileMedia.listVisiblePhotos;
      _recordView =
          (_profileViewsService ??= ProfileViewsService()).recordProfileView;
    }

    _photoFuture = _requestPhotos();
    // Create the privacy-gated Circle request once per profile route.
    // Constructing this Future in build() could retrigger a denied callable
    // on every frame while the member's photos or popup animate.
    _circleFuture = _uid.isEmpty
        ? Future.value(const <Map<String, dynamic>>[])
        : _loadCircle(_uid);
    // Opening this screen IS the view P10 counts — the full profile,
    // reached from a Discover card, the focus panel's View, or the
    // roster's View. Recorded once per open, fire-and-forget; the
    // backend's gates decide whether anything is written.
    final recordView = _recordView;
    if (recordView != null && _uid.isNotEmpty) {
      recordView(_uid);
    }

    if (widget.showConnectAction &&
        !widget.isConfirmedConnection &&
        _uid.isNotEmpty) {
      unawaited(_loadStarAvailability());
    }
  }

  /// Loads the shooting-star state for this profile. A failure never
  /// renders an unconfirmed quota state, but it is not silent either:
  /// the actions area shows the retryable load-failed note until a
  /// retry succeeds. The failure takes precedence over any earlier
  /// loaded state — a stale availability must not keep offering the
  /// star once a refresh has failed.
  Future<void> _loadStarAvailability() async {
    try {
      final loader = widget.loadShootingStarAvailability ??
          ShootingStarService().loadAvailabilityFor;
      final availability = await loader(_uid);
      if (!mounted) return;
      setState(() {
        _starAvailability = availability;
        _starLoadFailed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _starLoadFailed = true);
    }
  }

  VoidCallback? _closeStarDeparture;

  Future<void> _shootStar() async {
    if (_uid.isEmpty || _starActing) return;
    setState(() => _starActing = true);
    try {
      final sender = widget.sendShootingStar ?? ShootingStarService().sendStar;
      final outcome = await sender(_uid);
      if (!mounted) return;
      _closeStarDeparture?.call();
      _closeStarDeparture = showShootingStarDeparture(context);
      setState(() {
        _starAvailability = ShootingStarAvailability(
          state: ShootingStarButtonState.pending,
          nextFreeStarAtMs: outcome.nextFreeStarAtMs,
        );
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Shooting star sent.')),
      );
    } on ShootingStarQuotaSpentException catch (error) {
      if (!mounted) return;
      setState(() {
        _starAvailability = ShootingStarAvailability(
          state: ShootingStarButtonState.spent,
          nextFreeStarAtMs: error.nextFreeStarAtMs,
        );
      });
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
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not send a shooting star right now.'),
        ),
      );
    } finally {
      if (mounted) setState(() => _starActing = false);
    }
  }

  Widget _shootingStarButton() {
    final availability = _starAvailability;
    if (availability == null) return const SizedBox.shrink();
    final label = switch (availability.state) {
      ShootingStarButtonState.available => 'Send a Shooting Star',
      ShootingStarButtonState.pending => 'Shooting star sent',
      ShootingStarButtonState.spent => availability.nextFreeStarAtMs == null
          ? 'Shooting star used this week'
          : 'Next free star '
              '${shootingStarDateLabel(availability.nextFreeStarAtMs!)}',
    };
    final enabled =
        availability.state == ShootingStarButtonState.available && !_starActing;
    return OutlinedButton.icon(
      key: const ValueKey('profile-shoot-star'),
      onPressed: enabled ? _shootStar : null,
      icon: ShootingStarGlint(size: 18, opacity: enabled ? 1 : 0.38),
      label: Text(label),
    );
  }

  /// The calm, retryable stand-in for the Shooting Star button when
  /// the availability load failed. The feature is never silently
  /// absent: the actions area says what happened and offers the
  /// retry in the same spot the button occupies.
  Widget _shootingStarLoadError() {
    return Row(
      key: const ValueKey('profile-shoot-star-load-error'),
      children: [
        const ShootingStarGlint(size: 16, muted: true),
        const SizedBox(width: 7),
        const Expanded(
          child: Text("Couldn't load star options"),
        ),
        TextButton(
          key: const ValueKey('profile-shoot-star-retry'),
          onPressed: () => unawaited(_loadStarAvailability()),
          child: const Text('Retry'),
        ),
      ],
    );
  }

  List<String> _strings(String key) {
    final raw = widget.profile[key];
    if (raw is! List) return const [];
    return raw
        .whereType<String>()
        .where((item) => item.trim().isNotEmpty)
        .toList(growable: false);
  }

  Future<void> _like() async {
    if (_uid.isEmpty || _acting) return;
    setState(() => _acting = true);
    try {
      final matched = await _connections.likeUser(_uid);
      if (!mounted) return;
      Navigator.of(context).pop(matched ? 'matched' : 'liked');
    } on DiscoverDecisionLimitException {
      // The decision limit is a plan state, not a failure: name it
      // plainly instead of the generic send error.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('You have reached the free Discover limit for now.'),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not send interest right now.')),
        );
      }
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  /// Opens this connection's conversation, reusing a trusted
  /// existing conversation ID before asking for one to be created —
  /// the same path the Connections card used before the merge.
  Future<void> _message() async {
    if (_uid.isEmpty || _acting || !widget.isConfirmedConnection) return;
    setState(() => _acting = true);
    try {
      var conversationId =
          widget.profile['conversationId']?.toString().trim() ?? '';
      if (conversationId.isEmpty) {
        final injectedEnsure = widget._ensureConversation;
        conversationId = injectedEnsure != null
            ? await injectedEnsure(_uid)
            : await MessagingService().ensureConversation(_uid);
      }
      if (!mounted) return;
      final displayName =
          _text('displayName').isEmpty ? 'Connection' : _text('displayName');
      final injectedOpen = widget._openConversation;
      if (injectedOpen != null) {
        await injectedOpen(
          conversationId: conversationId,
          otherUid: _uid,
          otherDisplayName: displayName,
        );
      } else {
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => ChatScreen(
              conversationId: conversationId,
              otherUid: _uid,
              otherDisplayName: displayName,
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not open this conversation right now.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  /// Ends this connection with the same confirm-dialog semantics
  /// the Connections card menu used before the merge, plus the
  /// optional farewell note (spec §5b): the note field lives inside
  /// the confirm dialog, a note the policy refuses is shown inline
  /// and the connection does NOT end, and End proceeds with or
  /// without a note.
  Future<void> _endConnection() async {
    if (_uid.isEmpty || _acting || !widget.isConfirmedConnection) return;
    final name =
        _text('displayName').isEmpty ? 'this connection' : _text('displayName');
    final note = await showDialog<String?>(
      context: context,
      builder: (context) =>
          AppTheme.darkModal(_EndConnectionDialog(name: name)),
    );
    if (note == null || !mounted) return;
    setState(() => _acting = true);
    try {
      final injectedEnd = widget._endConnectionAction;
      if (injectedEnd != null) {
        await injectedEnd(_uid, farewellNote: note.isEmpty ? null : note);
      } else {
        await _connections.endConnection(
          _uid,
          farewellNote: note.isEmpty ? null : note,
        );
      }
      if (!mounted) return;
      Navigator.of(context).pop('ended');
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not end this connection right now.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _block() async {
    if (_uid.isEmpty || _acting) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AppTheme.darkModal(AlertDialog(
        title: const Text('Block this person?'),
        content: const Text(
          'They will no longer be able to interact with you. Any existing match, chat access, and private-media sharing are revoked.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Block'),
          ),
        ],
      )),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _acting = true);
    try {
      await _safety.blockUser(_uid);
      if (!mounted) return;
      Navigator.of(context).pop('blocked');
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not block this person right now.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _report() async {
    if (_uid.isEmpty || _acting) return;
    const reasons = <String, String>{
      'harassment': 'Harassment',
      'threats_violence': 'Threats or violence',
      'child_safety': 'Child safety / underage concern',
      'sexual_content': 'Sexual content or solicitation',
      'nonconsensual_content': 'Non-consensual content',
      'hate_speech': 'Hate speech',
      'fake_profile': 'Fake profile',
      'misrepresentation': 'Misrepresentation',
      'spam': 'Spam or scam',
      'other': 'Other',
    };
    var reason = 'harassment';
    var detailsText = '';

    final submitted = await showDialog<bool>(
      context: context,
      builder: (context) => AppTheme.darkModal(StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Report profile'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: reason,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Reason'),
                items: reasons.entries
                    .map(
                      (entry) => DropdownMenuItem(
                        value: entry.key,
                        child: Text(
                          entry.value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    )
                    .toList(growable: false),
                onChanged: (value) =>
                    setDialogState(() => reason = value ?? 'harassment'),
              ),
              const SizedBox(height: 12),
              TextField(
                onChanged: (value) => detailsText = value,
                maxLength: 2000,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Details (optional)',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Submit report'),
            ),
          ],
        ),
      )),
    );

    final detailText = detailsText.trim();
    if (submitted != true || !mounted) return;

    setState(() => _acting = true);
    try {
      await _reportUser(
        reportedUid: _uid,
        reason: reason,
        details: detailText,
        contentType: 'profile',
        contentId: _uid,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Report submitted. Thank you for helping keep Polycircle safer.',
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not submit the report right now.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _acting = false);
    }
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

  Future<List<VisibleProfilePhoto>> _requestPhotos() => _uid.isEmpty
      ? Future.value(const <VisibleProfilePhoto>[])
      : Future.sync(() => _loadVisiblePhotos(_uid));

  void _retryPhotos(Future<List<VisibleProfilePhoto>> failedRequest) {
    // A second tap before the next frame must not start another request.
    if (!identical(failedRequest, _photoFuture)) return;
    final nextRequest = _requestPhotos();
    setState(() {
      _photoFuture = nextRequest;
    });
  }

  Widget _photoLoadError({
    required String message,
    required VoidCallback onRetry,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 4),
            TextButton(onPressed: onRetry, child: const Text('Retry photos')),
          ],
        ),
      ),
    );
  }

  Widget _profilePhotos() {
    final request = _photoFuture;
    return FutureBuilder<List<VisibleProfilePhoto>>(
      future: request,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const SizedBox(
            height: 110,
            child: Center(
              child: CircularProgressIndicator(
                semanticsLabel: 'Loading profile photos',
              ),
            ),
          );
        }
        if (snapshot.hasError) {
          // Keep the cause private, including when access was denied.
          return _photoLoadError(
            message: 'Could not load profile photos.',
            onRetry: () => _retryPhotos(request),
          );
        }
        final photos = snapshot.data ?? const <VisibleProfilePhoto>[];
        if (photos.isEmpty) {
          return const Center(
            child: CircleAvatar(
              radius: 48,
              child: Icon(Icons.person, size: 46),
            ),
          );
        }
        return SizedBox(
          height: 360,
          child: PageView.builder(
            itemCount: photos.length,
            itemBuilder: (context, index) {
              final photo = photos[index];
              return Semantics(
                container: true,
                explicitChildNodes: true,
                label: 'Profile photo ${index + 1} of ${photos.length}',
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: Image.network(
                      photo.url.toString(),
                      excludeFromSemantics: true,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => _photoLoadError(
                        message: 'Could not load this photo.',
                        // Recheck current visibility and obtain fresh URLs.
                        onRetry: () => _retryPhotos(request),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _closeStarDeparture?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_uid.isEmpty) {
      return const Scaffold(
        appBar: SkyAppBar(title: Text('Profile')),
        body: Center(child: Text('This profile is unavailable.')),
      );
    }

    final displayName =
        _text('displayName').isEmpty ? 'Profile' : _text('displayName');
    final age = widget.profile['age'] is num
        ? (widget.profile['age'] as num).toInt()
        : null;
    final location = [_text('city'), _text('region')]
        .where((value) => value.isNotEmpty)
        .join(', ');
    final headline = _text('headline');
    final bio = _text('bio');
    final pronouns = _text('pronouns');
    final gender = _text('genderIdentity');
    final orientation = _text('orientation');
    final structure = _text('relationshipStructure');
    final status = _text('relationshipStatus');
    final lookingFor = _text('lookingForNote');
    final intentions = _strings('intentionTags');
    final interests = _strings('interests');

    return Scaffold(
      appBar: SkyAppBar(
        title: Text(displayName),
        actions: [
          PopupMenuButton<String>(
            enabled: !_acting,
            onSelected: (value) {
              if (value == 'report') _report();
              if (value == 'block') _block();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'report', child: Text('Report')),
              PopupMenuItem(value: 'block', child: Text('Block')),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          // The calling screen already has the permitted profile summary.
          // Keep it above the independently authorized gallery so a pending
          // request or a tall finished gallery cannot push it off-screen.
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
          if (widget.isConfirmedConnection) ...[
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _acting ? null : _message,
                    icon: const Icon(Icons.chat_bubble_outline_rounded),
                    label: const Text('Message'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _acting ? null : _endConnection,
                    icon: const Icon(Icons.link_off_rounded),
                    label: const Text('End connection'),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 18),
          _profilePhotos(),
          const SizedBox(height: 22),
          Text(
            'Step into their world',
            style: Theme.of(context).textTheme.titleLarge,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 6),
          const Text(
            'Explore the details they chose to share, then see where your worlds naturally overlap.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 18),
          if (widget._showWorldCrossing)
            WhyOurWorldsCrossSection(otherProfile: widget.profile),
          const SizedBox(height: 22),
          if (pronouns.isNotEmpty ||
              gender.isNotEmpty ||
              orientation.isNotEmpty)
            _chips(
              [pronouns, gender, orientation]
                  .where((value) => value.isNotEmpty)
                  .toList(),
            ),
          if (structure.isNotEmpty || status.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(
              'Relationship style',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              [structure, status]
                  .where((value) => value.isNotEmpty)
                  .join(' • '),
            ),
          ],
          if (bio.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text('About', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(bio),
          ],
          if (intentions.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text('Intentions', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            _chips(intentions),
          ],
          if (interests.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text('Interests', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            _chips(interests),
          ],
          if (lookingFor.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text('Looking for', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(lookingFor),
          ],
          const SizedBox(height: 26),
          const Divider(),
          const SizedBox(height: 18),
          Text('Their Circle', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 6),
          const Text(
            'Relationship details appear only when their Circle and individual card privacy settings allow it.',
          ),
          const SizedBox(height: 12),
          FutureBuilder<List<Map<String, dynamic>>>(
            future: _circleFuture,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(
                    child: CircularProgressIndicator(
                      semanticsLabel: 'Loading shared Circle details',
                    ),
                  ),
                );
              }
              if (snapshot.hasError) {
                return const Text('This Circle is not shared with you.');
              }
              final cards = snapshot.data ?? const [];
              if (cards.isEmpty) {
                return const Text(
                  'No Circle details are currently shared with you.',
                );
              }
              return Column(
                children: cards.map((card) {
                  final name =
                      card['displayNameOptional']?.toString().trim() ?? '';
                  final label =
                      card['label']?.toString().trim() ?? 'Connection';
                  final type = card['connectionType']?.toString().trim() ?? '';
                  final cardStatus = card['status']?.toString().trim() ?? '';
                  final note = card['note']?.toString().trim() ?? '';
                  final subtitleParts = [type, cardStatus]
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
                }).toList(growable: false),
              );
            },
          ),
          if (widget.showConnectAction) ...[
            const SizedBox(height: 28),
            FilledButton.icon(
              onPressed: _acting ? null : _like,
              icon: const Icon(Icons.favorite_border),
              label: Text(_acting ? 'Please wait…' : 'Send interest'),
            ),
            if (_starLoadFailed) ...[
              const SizedBox(height: 12),
              _shootingStarLoadError(),
            ] else if (_starAvailability != null) ...[
              const SizedBox(height: 12),
              _shootingStarButton(),
            ],
          ],
          const SizedBox(height: 28),
        ],
      ),
    );
  }
}

/// The end-connection confirm dialog with the optional farewell note.
/// It owns its [TextEditingController] so the controller is disposed
/// by the framework when the dialog route is removed — disposing it
/// as the showDialog future resolves would break the exit animation
/// (the field rebuilds against a disposed controller).
class _EndConnectionDialog extends StatefulWidget {
  const _EndConnectionDialog({required this.name});

  final String name;

  @override
  State<_EndConnectionDialog> createState() => _EndConnectionDialogState();
}

class _EndConnectionDialogState extends State<_EndConnectionDialog> {
  final TextEditingController _noteController = TextEditingController();
  String? _noteError;

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  void _submit() {
    final refusal = FarewellNotePolicy.refusalFor(_noteController.text);
    if (refusal != null) {
      setState(() => _noteError = refusal);
      return;
    }
    Navigator.pop(context, FarewellNotePolicy.validate(_noteController.text));
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.name;
    return AlertDialog(
      title: const Text('End connection?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Ending your connection with $name will close the conversation and '
              'revoke any Private Vault access in both directions. This cannot be '
              'undone automatically.',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _noteController,
              maxLength: FarewellNotePolicy.maxLength,
              maxLines: 3,
              decoration: InputDecoration(
                labelText: 'Leave a note for $name? — optional',
                errorText: _noteError,
              ),
              onChanged: (_) {
                if (_noteError != null) {
                  setState(() => _noteError = null);
                }
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('End connection'),
        ),
      ],
    );
  }
}
