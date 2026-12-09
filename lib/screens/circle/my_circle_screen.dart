import 'dart:math' as math;
import 'dart:ui';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../config/firebase_runtime.dart';
import '../../services/connection_service.dart';
import '../../services/circle_membership_service.dart';
import '../../services/messaging_service.dart';
import '../../services/profile_media_service.dart';
import '../../services/profile_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/celestial_portrait.dart';
import '../../widgets/learn_entry_button.dart';
import '../../widgets/safety_entry_button.dart';
import '../../widgets/orbit_night_sky.dart';
import '../../widgets/orbit_peek.dart';
import '../../widgets/orbit_scene_motion.dart';
import '../../widgets/polycircle_spatial_orbit.dart';
import 'confirmed_connection_topology.dart';
import '../messages/chat_screen.dart';
import '../messages/circle_conversation_screen.dart';
import '../profile/profile_detail_screen.dart';
import '../learn/learn_screen.dart';
import '../safety/safety_center_screen.dart';
import 'relationship_manager_screen.dart';

typedef MyCircleUidProvider = String? Function();

typedef CircleConnectionsLoader = Future<List<Map<String, dynamic>>> Function();

typedef MyCircleProfileLoader = Future<Map<String, dynamic>?> Function(
  String uid,
);

typedef MyCircleSnapshotLoader = Future<CircleMembershipSnapshot> Function();

typedef MyCirclePhotosLoader = Future<List<VisibleProfilePhoto>> Function(
  String uid,
);

typedef MyCircleAction = Future<void> Function();

typedef MyCircleProfileOpenAction = Future<String?> Function(
  Map<String, dynamic> person,
);

typedef MyCircleCreateAction = Future<CircleSummary> Function(String name);

typedef MyCircleInviteAction = Future<void> Function({
  required String circleId,
  required String inviteeUid,
});

typedef MyCircleRespondAction = Future<bool> Function({
  required String inviteId,
  required bool accept,
});

typedef MyCircleCircleAction = Future<void> Function(
  String circleId,
);

typedef MyCircleEnsureConversation = Future<String> Function(
  String otherUid,
);

typedef MyCircleOpenConversationAction = Future<void> Function({
  required String conversationId,
  required String otherUid,
  required String otherDisplayName,
});

typedef MyCircleConversationAction = Future<void> Function({
  required String circleId,
  required String circleName,
});

class MyCircleScreen extends StatefulWidget {
  const MyCircleScreen({
    super.key,
    this.uidProvider,
    this.loadConnections,
    this.loadProfile,
    this.loadSnapshot,
    this.loadVisiblePhotos,
    this.openSafetyAction,
    this.openLearnAction,
    this.openManagerAction,
    this.openProfileAction,
    this.createCircleAction,
    this.inviteMemberAction,
    this.respondToInviteAction,
    this.leaveCircleAction,
    this.archiveCircleAction,
    this.unarchiveCircleAction,
    this.openCircleConversationAction,
    this.onFindPeople,
    this.ensureConversationAction,
    this.openConversationAction,
    this.enableIdleOrbit = true,
  });

  final MyCircleUidProvider? uidProvider;
  final CircleConnectionsLoader? loadConnections;
  final MyCircleProfileLoader? loadProfile;
  final MyCircleSnapshotLoader? loadSnapshot;
  final MyCirclePhotosLoader? loadVisiblePhotos;
  final MyCircleAction? openSafetyAction;
  final MyCircleAction? openLearnAction;
  final MyCircleAction? openManagerAction;
  final MyCircleProfileOpenAction? openProfileAction;
  final MyCircleCreateAction? createCircleAction;
  final MyCircleInviteAction? inviteMemberAction;
  final MyCircleRespondAction? respondToInviteAction;
  final MyCircleCircleAction? leaveCircleAction;
  final MyCircleCircleAction? archiveCircleAction;
  final MyCircleCircleAction? unarchiveCircleAction;
  final MyCircleConversationAction? openCircleConversationAction;
  final VoidCallback? onFindPeople;
  final MyCircleEnsureConversation? ensureConversationAction;
  final MyCircleOpenConversationAction? openConversationAction;

  /// Enables the ambient drift and its pause control for this view.
  final bool enableIdleOrbit;

  @override
  State<MyCircleScreen> createState() => _MyCircleScreenState();
}

class _MyCircleScreenState extends State<MyCircleScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  ConnectionService? _connections;
  CircleMembershipService? _circleMembership;
  ProfileService? _profiles;
  ProfileMediaService? _media;
  MessagingService? _messaging;

  bool _messagingFocusedPerson = false;

  final _orbitController = PolycircleSpatialOrbitController();

  final Map<String, Future<List<VisibleProfilePhoto>>> _photoFutures = {};

  late Future<_UniverseModel> _future;
  late final AnimationController _worldTravel;

  String _activeWorldId = 'mine';
  String? _pendingWorldId;

  List<Map<String, dynamic>> _migratingPeople = const <Map<String, dynamic>>[];

  Map<String, Offset> _migrationStartPositions = const <String, Offset>{};

  Map<String, dynamic>? _focused;

  int _worldTravelDirection = 1;

  /// Roster view memory for this session only: false shows
  /// "This Circle", true shows "All connections". The roster
  /// always opens on This Circle in a new session.
  bool _rosterAllConnections = false;
  bool _worldTravelSwapped = false;
  bool _orbitPaused = false;

  /// Set once the measured orbit stage has come up shorter than
  /// the orbit's viability height in the plain layout: the
  /// screen then takes the scroll layout (300px stage) at that
  /// viewport height, so the orbit always gets a stage tall
  /// enough for real, disjoint portraits. Reset when the
  /// viewport height changes, so the plain layout is measured
  /// again at the new size.
  bool _shortStage = false;
  double? _shortStageViewportHeight;

  /// The scroll-layout stage height chosen when the short-stage
  /// latch engaged, sized so the focus panel's action stays on
  /// screen: the body's content height minus everything above
  /// the stage (header, world dock), the controls row, and half
  /// the focused-person glass — the glass's View action sits at
  /// its vertical center — less a small margin, measured in the
  /// latch frame; capped at the usual 300, and it yields to
  /// zero before it would push a control off screen. A fixed
  /// 300px stage can push the
  /// controls row — and the Everyone chip in it — and then the
  /// glass entirely past the bottom of a short body (on the
  /// 320x640 Android acceptance emulator the chip's center
  /// landed at y=573 with the body ending at y=560, underneath
  /// the shell's navigation bar, so the journey's tap hit the
  /// navigation bar and the roster sheet never opened). Null
  /// when the layout could not be measured; the fixed 300 is
  /// used then, as before.
  double? _shortStageOrbitHeight;

  /// Fix J — the pinned plain-layout stage height for the
  /// active world. In the plain layout the stage is the Column
  /// remainder after the focused-person glass takes its
  /// natural height, and the orbit composition is steeply
  /// height-sensitive in the 180-330px band, so focusing a
  /// person whose panel is taller (one more wrapped line)
  /// shrank the stage and collapsed every portrait with it,
  /// persistently, until the screen was recreated — the
  /// founder's "planets got smaller after I peeked and never
  /// changed back" (the peek itself moves nothing; focusing
  /// the peeked person is what moved). The pin is the stage
  /// height computed with the TALLEST panel in the world, so
  /// the stage — and with it every portrait's size and
  /// position — is identical for every focus in the world, by
  /// construction. [_stagePinKey] binds the verdict (a height,
  /// or null for "measured, no pin") to the world, its
  /// roster, each person's panel content (the fields the
  /// panel renders, plus confirmed-connection status, which
  /// decides its actions), the viewport size, and the text
  /// scale; any of those changing remeasures — so a data
  /// refresh that changes a panel's height under the same
  /// roster remeasures instead of pinning against a stale
  /// tallest panel. A computed stage below the
  /// composition's viability height records the no-pin
  /// verdict: the natural layout and the short-stage scroll
  /// path above keep governing there, exactly as before.
  String? _stagePinKey;
  double? _pinnedStageHeight;
  String? _stagePinMeasureScheduledFor;
  String? _currentStagePinKey;
  final Map<String, GlobalKey> _glassMeasureKeys = {};

  /// Measure the focus-controls row and the focused-person
  /// glass in the frame the short-stage latch engages, while
  /// the plain layout is still on screen.
  final _focusControlsKey = GlobalKey();
  final _focusedGlassKey = GlobalKey();
  final _viewActionKey = GlobalKey();
  bool _creatingCircle = false;
  bool _sendingCircleInvite = false;
  bool _circleActionInFlight = false;
  String? _respondingCircleInviteId;

  /// Same reduced-motion standard as the orbit widgets: the
  /// platform accessibility signals decide.
  bool get _reduceMotion =>
      OrbitSceneMotion.reduceMotion(MediaQuery.maybeOf(context));

  static final _sceneTheme = AppTheme.dark;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addObserver(this);

    _worldTravel = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 620),
      value: 1,
    )..addListener(_handleWorldTravelFrame);

    _future = _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);

    _worldTravel
      ..removeListener(_handleWorldTravelFrame)
      ..dispose();

    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.paused &&
        state != AppLifecycleState.inactive) {
      return;
    }

    if (_pendingWorldId == null) {
      return;
    }

    // A world switch interrupted by backgrounding completes
    // instantly instead of resuming mid-flight on return: the
    // pending world becomes active now, with no migrating ghosts.
    _worldTravel.stop();

    setState(() {
      if (!_worldTravelSwapped) {
        _activeWorldId = _pendingWorldId!;
        _focused = null;
      }

      _pendingWorldId = null;
      _worldTravelSwapped = false;

      _migratingPeople = const <Map<String, dynamic>>[];

      _migrationStartPositions = const <String, Offset>{};
    });

    _worldTravel.value = 1;
  }

  void _handleWorldTravelFrame() {
    if (_pendingWorldId == null ||
        _worldTravelSwapped ||
        _worldTravel.value < .5) {
      return;
    }

    _worldTravelSwapped = true;

    setState(() {
      _activeWorldId = _pendingWorldId!;
      _focused = null;
    });

    HapticFeedback.selectionClick();
  }

  Future<void> _travelToWorld(
    _CircleWorld target,
    List<_CircleWorld> worlds,
  ) async {
    if (target.id == _activeWorldId || _pendingWorldId != null) {
      return;
    }

    if (_reduceMotion) {
      // Reduced motion: changing worlds is an instant, honest
      // swap — no camera swoop, no members flying across the
      // screen, no migration layer.
      setState(() {
        _activeWorldId = target.id;
        _focused = null;
      });

      HapticFeedback.selectionClick();

      return;
    }

    final source = worlds.firstWhere(
      (world) => world.id == _activeWorldId,
      orElse: () => worlds.first,
    );

    final currentIndex = worlds.indexWhere(
      (world) => world.id == _activeWorldId,
    );

    final targetIndex = worlds.indexWhere(
      (world) => world.id == target.id,
    );

    final targetIds =
        target.people.map(_uidOf).where((id) => id.isNotEmpty).toSet();

    final sharedCandidates = source.people
        .where(
          (person) => targetIds.contains(
            _uidOf(person),
          ),
        )
        .toList();

    final focusedId = _focused == null ? '' : _uidOf(_focused!);

    sharedCandidates.sort(
      (a, b) {
        final aFocused = _uidOf(a) == focusedId;
        final bFocused = _uidOf(b) == focusedId;

        if (aFocused == bFocused) return 0;

        return aFocused ? -1 : 1;
      },
    );

    // Keep this visually special without making the
    // camera transition heavier than necessary.
    final migrating = sharedCandidates.take(3).toList(growable: false);

    final currentPositions = _orbitController.normalizedPositions;

    final startPositions = <String, Offset>{};

    for (final person in migrating) {
      final id = _uidOf(person);
      final position = currentPositions[id];

      if (id.isNotEmpty && position != null) {
        startPositions[id] = position;
      }
    }

    _worldTravelDirection = targetIndex >= currentIndex ? 1 : -1;

    setState(() {
      _pendingWorldId = target.id;
      _worldTravelSwapped = false;

      _migratingPeople = migrating;
      _migrationStartPositions = startPositions;
    });

    HapticFeedback.lightImpact();

    await _worldTravel.forward(from: 0);

    if (!mounted) return;

    setState(() {
      _pendingWorldId = null;
      _worldTravelSwapped = false;

      _migratingPeople = const <Map<String, dynamic>>[];

      _migrationStartPositions = const <String, Offset>{};
    });
  }

  Map<String, dynamic> _selectedIn(_CircleWorld world) {
    if (_focused != null &&
        world.people.any(
          (person) => person['uid'] == _focused?['uid'],
        )) {
      return _focused!;
    }

    return world.people.first;
  }

  /// Steps focus through the FULL roster of the active world —
  /// including people outside the orbit's rendered window, whom
  /// the orbit then slides into view.
  void _stepFocus(
    _CircleWorld world,
    int delta,
  ) {
    final people = world.people;

    if (people.length < 2) return;

    final selectedId =
        _orbitController.pendingFocusId ?? _uidOf(_selectedIn(world));

    final from = people.indexWhere((person) => _uidOf(person) == selectedId);

    final count = people.length;

    final next = people[((from + delta) % count + count) % count];

    _orbitController.focusItem(_uidOf(next));
  }

  void _toggleSceneMotion() {
    setState(() {
      _orbitPaused = !_orbitPaused;
    });
  }

  /// Records a measured orbit-stage height from the plain
  /// (non-scrolling) layout. Below the orbit's viability height
  /// the composition cannot paint viable portraits, so the
  /// screen switches to the scroll layout instead; the verdict
  /// is latched per viewport height and re-measured when the
  /// viewport changes size.
  ///
  /// The scroll stage is NOT a fixed 300. In the scroll layout
  /// the glass's View action sits at the BOTTOM of the glass:
  /// for a confirmed connection the panel's actions are the
  /// Message + View pair stacked in a width-capped Wrap, so
  /// View occupies the Wrap's lower row, below the glass's
  /// vertical center. (The half-glass version of this formula
  /// dated from the single-action panel, whose View sat at the
  /// center; with View in the lower row its center landed
  /// below the fold at the initial scroll offset — present in
  /// the tree but never hit-testable, which is exactly what
  /// the live acceptance journey waits for at checkpoint 04.)
  /// So the stage that keeps View's tap point inside the
  /// body — with the controls row, and the Everyone roster
  /// chip in it, fully above it — is: body content height −
  /// (header + dock) − controls height − the measured
  /// distance from the glass's top to View's center − a 12px
  /// margin, all measured in this same post-frame moment,
  /// while the plain layout is still on screen. The
  /// clearance is measured on the rendered action, not
  /// derived from the glass's height: clearing to View's
  /// bottom edge (or the full glass) starves the stage
  /// below the composition's viability height at marginal
  /// sizes, and clearing half the glass leaves View's tap
  /// point below the fold. When the action cannot be
  /// measured in this frame the clearance falls back to
  /// half the glass height — the original formula. That is
  /// the stage height latched here (capped at the usual
  /// 300, floored at zero — the stage yields before a
  /// control does): every control stays on screen and
  /// tappable at the initial scroll offset. The formula
  /// uses positions, not the measured stage height, so it
  /// stays exact even when the plain column overflowed and
  /// the stage was clamped to zero.
  void _reportStageHeight(BuildContext stageContext, double height) {
    if (_shortStage || height >= OrbitComposition.minViableHeight) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _shortStage) {
        return;
      }
      double? orbitHeight;
      final rootObject = context.findRenderObject();
      final stageObject = stageContext.findRenderObject();
      final controlsObject =
          _focusControlsKey.currentContext?.findRenderObject();
      final glassObject = _focusedGlassKey.currentContext?.findRenderObject();
      if (rootObject is RenderBox &&
          rootObject.hasSize &&
          stageObject is RenderBox &&
          stageObject.hasSize &&
          controlsObject is RenderBox &&
          controlsObject.hasSize &&
          glassObject is RenderBox &&
          glassObject.hasSize) {
        final safeTop = MediaQuery.paddingOf(context).top;
        final contentHeight = rootObject.size.height - safeTop;
        final contentTop = rootObject.localToGlobal(Offset.zero).dy + safeTop;
        final headerDock =
            stageObject.localToGlobal(Offset.zero).dy - contentTop;
        // The distance from the glass's top to the View
        // action's CENTER, measured on the rendered panel:
        // the stage must clear exactly that much glass, no
        // more (a taller allowance — the full glass, or the
        // distance to View's bottom edge — starves the stage
        // below the composition's viability height at
        // marginal sizes) and no less (View's tap point would
        // sit below the fold, which is exactly the live
        // acceptance failure: a tap lands on the center, and
        // hit-testability is judged there). This is the
        // measured form of the original half-glass formula,
        // which was exact only while View sat at the glass's
        // center. Falls back to half the glass height — the
        // original formula — when the action is not
        // measurable in this frame.
        var glassClearance = glassObject.size.height / 2;
        final viewObject = _viewActionKey.currentContext?.findRenderObject();
        if (viewObject is RenderBox && viewObject.hasSize) {
          final viewCenter = viewObject
                  .localToGlobal(
                    Offset(0, viewObject.size.height / 2),
                  )
                  .dy -
              glassObject.localToGlobal(Offset.zero).dy;
          if (viewCenter > 0) {
            glassClearance = viewCenter;
          }
        }
        orbitHeight = contentHeight -
            headerDock -
            controlsObject.size.height -
            glassClearance -
            12.0;
        if (orbitHeight < 0) {
          orbitHeight = 0;
        }
        if (orbitHeight > 300.0) {
          orbitHeight = 300.0;
        }
      }
      setState(() {
        _shortStage = true;
        _shortStageViewportHeight = MediaQuery.sizeOf(context).height;
        _shortStageOrbitHeight = orbitHeight;
      });
    });
  }

  GlobalKey _glassMeasureKeyFor(String uid) =>
      _glassMeasureKeys.putIfAbsent(uid, () => GlobalKey());

  /// Fix J: measure the active world's panels (rendered
  /// offstage for one frame by _buildUniverse) and pin the
  /// plain-layout stage to the height that fits the TALLEST
  /// panel: content height minus everything above the stage,
  /// the controls row, the tallest panel, and a small margin
  /// — the same accounting the short-stage formula above
  /// uses, with the full panel height in place of the View
  /// clearance, because here the panel must fit whole beneath
  /// a stage that never moves. Focus changes then swap
  /// panels inside a fixed leftover and the stage is
  /// identical for every focus in the world. When the
  /// computed stage falls below the composition's viability
  /// height the verdict for [key] is no-pin (null), and the
  /// natural layout keeps governing, exactly as before.
  void _scheduleStagePinMeasurement(
    BuildContext stageContext,
    String key,
    _CircleWorld world,
  ) {
    if (_stagePinKey == key || _stagePinMeasureScheduledFor == key) {
      return;
    }
    _stagePinMeasureScheduledFor = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      if (_stagePinMeasureScheduledFor == key) {
        _stagePinMeasureScheduledFor = null;
      }
      // The build has moved on (a world switch, a resize):
      // this measurement belongs to a layout that no longer
      // exists. A later build schedules its own.
      if (_stagePinKey == key || _currentStagePinKey != key) {
        return;
      }
      final rootObject = context.findRenderObject();
      final stageObject = stageContext.findRenderObject();
      final controlsObject =
          _focusControlsKey.currentContext?.findRenderObject();
      if (rootObject is! RenderBox ||
          !rootObject.hasSize ||
          stageObject is! RenderBox ||
          !stageObject.hasSize ||
          controlsObject is! RenderBox ||
          !controlsObject.hasSize) {
        return;
      }
      var tallestPanel = 0.0;
      for (final person in world.people) {
        final panelObject = _glassMeasureKeyFor(_uidOf(person))
            .currentContext
            ?.findRenderObject();
        if (panelObject is! RenderBox || !panelObject.hasSize) {
          // A panel is not measurable this frame; stay
          // unpinned and let a later build schedule again.
          return;
        }
        if (panelObject.size.height > tallestPanel) {
          tallestPanel = panelObject.size.height;
        }
      }
      final safeTop = MediaQuery.paddingOf(context).top;
      final contentHeight = rootObject.size.height - safeTop;
      final contentTop = rootObject.localToGlobal(Offset.zero).dy + safeTop;
      final headerDock = stageObject.localToGlobal(Offset.zero).dy - contentTop;
      final pinned = contentHeight -
          headerDock -
          controlsObject.size.height -
          tallestPanel -
          12.0;
      setState(() {
        _stagePinKey = key;
        _pinnedStageHeight =
            pinned >= OrbitComposition.minViableHeight ? pinned : null;
      });
    });
  }

  Future<void> _openWorldPeople(
    _CircleWorld world,
    Set<String> connectedUids,
    _UniverseModel model, {
    VoidCallback? onInvitePeople,
  }) async {
    final person = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (context) => AppTheme.darkModal(_WorldPeopleSheet(
        worldName: world.name,
        people: world.people,
        allConnections: model.connections,
        invites: model.invites,
        connections: model.connections,
        // A shared world with no other members has no focused
        // person to select: _selectedIn falls back to
        // world.people.first, which throws on an empty roster.
        // Pass an absent focused UID so the sheet opens on its
        // designed empty state instead.
        focusedUid: world.people.isEmpty
            ? ''
            : _uidOf(
                _selectedIn(world),
              ),
        initialAllConnections: _rosterAllConnections,
        onViewChanged: (all) => _rosterAllConnections = all,
        nameBuilder: (person) => _displayName(person, connectedUids),
        basisBuilder: (person) => _basisLine(person, world, connectedUids),
        avatarBuilder: _personPhoto,
        onRespondInvite: (invite, accept) => _respondToCircleInvitation(
          invite: invite,
          accept: accept,
        ),
        onManage: _openManager,
        onOpenProfile: (person) => _openProfile(
          person,
          isConfirmedConnection: true,
        ),
        onInvitePeople: onInvitePeople,
      )),
    );

    if (!mounted || person == null) return;

    _orbitController.focusItem(_uidOf(person));
  }

  Future<_UniverseModel> _load() async {
    final injectedUidProvider = widget.uidProvider;
    final uid = injectedUidProvider != null
        ? injectedUidProvider()
        : FirebaseAuth.instance.currentUser?.uid;

    if (uid == null) {
      throw StateError('No signed-in user.');
    }

    final injectedConnections = widget.loadConnections;
    final injectedProfile = widget.loadProfile;
    final injectedSnapshot = widget.loadSnapshot;

    final Future<List<Map<String, dynamic>>> connectionsFuture;
    if (injectedConnections != null) {
      connectionsFuture = injectedConnections();
    } else {
      _connections ??= ConnectionService();
      connectionsFuture = _connections!.loadConnections();
    }

    final Future<Map<String, dynamic>?> profileFuture;
    if (injectedProfile != null) {
      profileFuture = injectedProfile(uid);
    } else {
      _profiles ??= ProfileService();
      profileFuture = _profiles!.getProfile(uid);
    }

    final Future<CircleMembershipSnapshot> snapshotFuture;
    if (injectedSnapshot != null) {
      snapshotFuture = injectedSnapshot();
    } else {
      _circleMembership ??= CircleMembershipService();
      snapshotFuture = _circleMembership!.listMyCircles();
    }

    final results = await Future.wait<Object?>([
      connectionsFuture,
      profileFuture,
      snapshotFuture,
    ]);

    final circleSnapshot = results[2] as CircleMembershipSnapshot;

    return _UniverseModel(
      uid: uid,
      profile: results[1] as Map<String, dynamic>? ?? const <String, dynamic>{},
      connections: results[0] as List<Map<String, dynamic>>,
      circles: circleSnapshot.circles,
      invites: circleSnapshot.invites,
      archivedCircles: circleSnapshot.archivedCircles,
    );
  }

  Future<List<VisibleProfilePhoto>> _photosFor(
    String uid,
  ) {
    if (uid.isEmpty) {
      return Future.value(
        const <VisibleProfilePhoto>[],
      );
    }

    return _photoFutures.putIfAbsent(
      uid,
      () {
        final injectedPhotos = widget.loadVisiblePhotos;
        if (injectedPhotos != null) {
          return injectedPhotos(uid);
        }
        _media ??= ProfileMediaService();
        return _media!.listVisiblePhotos(uid);
      },
    );
  }

  void _reload() {
    setState(() {
      _focused = null;
      _photoFutures.clear();
      _future = _load();
    });
  }

  Future<void> _createCircle() async {
    if (_creatingCircle) return;

    final name = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => AppTheme.darkModal(const _CreateCircleSheet()),
    );

    if (!mounted || name == null || name.trim().isEmpty) {
      return;
    }

    setState(() {
      _creatingCircle = true;
    });

    try {
      final injectedCreate = widget.createCircleAction;
      final CircleSummary created;
      if (injectedCreate != null) {
        created = await injectedCreate(name);
      } else {
        _circleMembership ??= CircleMembershipService();
        created = await _circleMembership!.createCircle(
          name,
        );
      }

      if (!mounted) return;

      HapticFeedback.mediumImpact();

      setState(() {
        _creatingCircle = false;
        _activeWorldId = 'circle:${created.circleId}';
        _focused = null;
        _photoFutures.clear();
        _future = _load();
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${created.name} is now part of your universe.',
          ),
        ),
      );
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint(
          'Circle creation failed: $error',
        );
        debugPrintStack(
          stackTrace: stackTrace,
        );
      }

      if (!mounted) return;

      setState(() {
        _creatingCircle = false;
      });

      // A tier limit is not an error: say plainly what the limit is.
      // There is no upgrade or buy action to offer — billing is off.
      if (error is CircleCreationLimitException) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(error.toString()),
          ),
        );
        return;
      }

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Could not create that Circle. '
            'Please try again.',
          ),
        ),
      );
    }
  }

  Future<void> _inviteToCircle({
    required CircleSummary circle,
    required List<Map<String, dynamic>> connections,
  }) async {
    if (_sendingCircleInvite) return;

    final person = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => AppTheme.darkModal(_InviteCircleMemberSheet(
        circleName: circle.name,
        connections: connections,
      )),
    );

    if (!mounted || person == null) return;

    final inviteeUid = person['uid']?.toString().trim() ?? '';

    if (inviteeUid.isEmpty) return;

    final displayName = _name(person);

    setState(() {
      _sendingCircleInvite = true;
    });

    try {
      final injectedInvite = widget.inviteMemberAction;
      if (injectedInvite != null) {
        await injectedInvite(
          circleId: circle.circleId,
          inviteeUid: inviteeUid,
        );
      } else {
        _circleMembership ??= CircleMembershipService();
        await _circleMembership!.inviteMember(
          circleId: circle.circleId,
          inviteeUid: inviteeUid,
        );
      }

      if (!mounted) return;

      HapticFeedback.mediumImpact();

      setState(() {
        _sendingCircleInvite = false;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Invitation sent to $displayName. '
            'They will not appear in ${circle.name} '
            'until they accept.',
          ),
        ),
      );
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint(
          'Circle invitation failed: $error',
        );
        debugPrintStack(
          stackTrace: stackTrace,
        );
      }

      if (!mounted) return;

      setState(() {
        _sendingCircleInvite = false;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Could not send that Circle invitation. '
            'Please try again.',
          ),
        ),
      );
    }
  }

  /// Responds to a Circle invitation. Returns true only when the
  /// response actually landed; a caught failure shows the snackbar
  /// and returns false so callers holding a local copy of the
  /// invitation (the roster sheet) keep the row — and its retry —
  /// instead of diverging from the pinned notice.
  Future<bool> _respondToCircleInvitation({
    required CircleInviteSummary invite,
    required bool accept,
  }) async {
    if (_respondingCircleInviteId != null) {
      return false;
    }

    setState(() {
      _respondingCircleInviteId = invite.inviteId;
    });

    try {
      final injectedRespond = widget.respondToInviteAction;
      final bool accepted;
      if (injectedRespond != null) {
        accepted = await injectedRespond(
          inviteId: invite.inviteId,
          accept: accept,
        );
      } else {
        _circleMembership ??= CircleMembershipService();
        accepted = await _circleMembership!.respondToInvite(
          inviteId: invite.inviteId,
          accept: accept,
        );
      }

      if (!mounted) return true;

      HapticFeedback.mediumImpact();

      setState(() {
        _respondingCircleInviteId = null;

        if (accepted) {
          _activeWorldId = 'circle:${invite.circleId}';
        }

        _focused = null;
        _photoFutures.clear();
        _future = _load();
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            accepted
                ? 'Welcome to ${invite.circleName}.'
                : 'Circle invitation declined.',
          ),
        ),
      );

      return true;
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint(
          'Circle invitation response failed: $error',
        );
        debugPrintStack(
          stackTrace: stackTrace,
        );
      }

      if (!mounted) return false;

      setState(() {
        _respondingCircleInviteId = null;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Could not update that Circle invitation.',
          ),
        ),
      );

      return false;
    }
  }

  Future<bool> _confirmCircleAction({
    required String title,
    required String message,
    required String confirmLabel,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AppTheme.darkModal(AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      )),
    );

    return confirmed ?? false;
  }

  Future<void> _leaveCircle(
    CircleSummary circle,
  ) async {
    if (_circleActionInFlight) return;

    final confirmed = await _confirmCircleAction(
      title: 'Leave ${circle.name}?',
      message: 'You will lose access to this Circle. '
          'The owner can invite you again. '
          'Your own profile and relationship cards are not affected.',
      confirmLabel: 'Leave Circle',
    );

    if (!mounted || !confirmed) return;

    setState(() {
      _circleActionInFlight = true;
    });

    try {
      final injectedLeave = widget.leaveCircleAction;
      if (injectedLeave != null) {
        await injectedLeave(circle.circleId);
      } else {
        _circleMembership ??= CircleMembershipService();
        await _circleMembership!.leaveCircle(
          circle.circleId,
        );
      }

      if (!mounted) return;

      HapticFeedback.mediumImpact();

      setState(() {
        _circleActionInFlight = false;
        _activeWorldId = 'mine';
        _focused = null;
        _photoFutures.clear();
        _future = _load();
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'You left ${circle.name}.',
          ),
        ),
      );
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint(
          'Circle leave failed: $error',
        );
        debugPrintStack(
          stackTrace: stackTrace,
        );
      }

      if (!mounted) return;

      setState(() {
        _circleActionInFlight = false;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Could not leave that Circle. '
            'Please try again.',
          ),
        ),
      );
    }
  }

  Future<void> _archiveCircle(
    CircleSummary circle,
  ) async {
    if (_circleActionInFlight) return;

    final confirmed = await _confirmCircleAction(
      title: 'Archive ${circle.name}?',
      message: 'Members will no longer see this Circle, '
          'and pending invitations will stop working. '
          'Nothing is deleted — you can restore this Circle '
          'anytime from Archived Circles.',
      confirmLabel: 'Archive Circle',
    );

    if (!mounted || !confirmed) return;

    setState(() {
      _circleActionInFlight = true;
    });

    try {
      final injectedArchive = widget.archiveCircleAction;
      if (injectedArchive != null) {
        await injectedArchive(circle.circleId);
      } else {
        _circleMembership ??= CircleMembershipService();
        await _circleMembership!.archiveCircle(
          circle.circleId,
        );
      }

      if (!mounted) return;

      HapticFeedback.mediumImpact();

      setState(() {
        _circleActionInFlight = false;
        _activeWorldId = 'mine';
        _focused = null;
        _photoFutures.clear();
        _future = _load();
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${circle.name} is archived. '
            'Restore it anytime from Archived Circles.',
          ),
        ),
      );
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint(
          'Circle archive failed: $error',
        );
        debugPrintStack(
          stackTrace: stackTrace,
        );
      }

      if (!mounted) return;

      setState(() {
        _circleActionInFlight = false;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Could not archive that Circle. '
            'Please try again.',
          ),
        ),
      );
    }
  }

  Future<bool> _unarchiveCircle(
    ArchivedCircleSummary circle,
  ) async {
    if (_circleActionInFlight) return false;

    setState(() {
      _circleActionInFlight = true;
    });

    try {
      final injectedUnarchive = widget.unarchiveCircleAction;
      if (injectedUnarchive != null) {
        await injectedUnarchive(circle.circleId);
      } else {
        _circleMembership ??= CircleMembershipService();
        await _circleMembership!.unarchiveCircle(
          circle.circleId,
        );
      }

      if (!mounted) return false;

      HapticFeedback.mediumImpact();

      setState(() {
        _circleActionInFlight = false;
        _focused = null;
        _photoFutures.clear();
        _future = _load();
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${circle.name} is back in your worlds.',
          ),
        ),
      );

      return true;
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint(
          'Circle restore failed: $error',
        );
        debugPrintStack(
          stackTrace: stackTrace,
        );
      }

      if (!mounted) return false;

      setState(() {
        _circleActionInFlight = false;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Could not restore that Circle. '
            'Please try again.',
          ),
        ),
      );

      return false;
    }
  }

  Future<void> _openArchivedCircles(
    _UniverseModel model,
  ) async {
    if (model.archivedCircles.isEmpty) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => AppTheme.darkModal(_ArchivedCirclesSheet(
        archivedCircles: model.archivedCircles,
        onRestore: (circle) async {
          final restored = await _unarchiveCircle(circle);

          if (restored && sheetContext.mounted) {
            Navigator.of(sheetContext).pop();
          }
        },
      )),
    );
  }

  Widget _circleHeader({
    required _UniverseModel model,
    required _CircleWorld active,
  }) {
    CircleSummary? activeCircle;

    if (active.id.startsWith('circle:')) {
      final circleId = active.id.substring('circle:'.length);

      for (final candidate in model.circles) {
        if (candidate.circleId == circleId) {
          activeCircle = candidate;
          break;
        }
      }
    }

    final circle = activeCircle;

    VoidCallback? invite;
    VoidCallback? leave;
    VoidCallback? archive;
    VoidCallback? conversation;

    if (circle != null) {
      conversation = () => _openCircleConversation(circle);
      if (circle.isOwner) {
        invite = () => _inviteToCircle(
              circle: circle,
              connections: model.connections,
            );
        archive = () => _archiveCircle(circle);
      } else {
        leave = () => _leaveCircle(circle);
      }
    }

    return _SpatialHeader(
      world: active,
      count: active.memberCount ?? active.people.length,
      onSafety: _openSafety,
      onLearn: _openLearn,
      onManage: _openManager,
      onOpenCircleConversation: conversation,
      onInviteToCircle: invite,
      onLeaveCircle: leave,
      onArchiveCircle: archive,
      onShowArchivedCircles: model.archivedCircles.isNotEmpty
          ? () => _openArchivedCircles(model)
          : null,
    );
  }

  Future<void> _openCircleConversation(CircleSummary circle) async {
    final injectedAction = widget.openCircleConversationAction;
    if (injectedAction != null) {
      await injectedAction(
        circleId: circle.circleId,
        circleName: circle.name,
      );
      return;
    }

    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CircleConversationScreen(
          circleId: circle.circleId,
          circleName: circle.name,
        ),
      ),
    );
  }

  Future<void> _openSafety() async {
    final injectedAction = widget.openSafetyAction;
    if (injectedAction != null) {
      await injectedAction();
      return;
    }

    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const SafetyCenterScreen(),
      ),
    );
  }

  Future<void> _openLearn() async {
    final injectedAction = widget.openLearnAction;
    if (injectedAction != null) {
      await injectedAction();
      return;
    }

    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const LearnPage(),
      ),
    );
  }

  Future<void> _openManager() async {
    final injectedAction = widget.openManagerAction;
    if (injectedAction != null) {
      await injectedAction();
      return;
    }

    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(
            title: const Text('Manage My Circle'),
          ),
          body: const RelationshipManagerScreen(),
        ),
      ),
    );
  }

  /// Opens a profile and returns how it closed ('blocked',
  /// 'ended', or null). A relationship-ending result reloads this
  /// surface; callers presenting snapshot UI on top of it (the
  /// roster sheet) use the returned value to drop the person from
  /// their own copy immediately.
  Future<String?> _openProfile(
    Map<String, dynamic> person, {
    bool isConfirmedConnection = false,
  }) async {
    final injectedAction = widget.openProfileAction;
    final String? result;
    if (injectedAction != null) {
      result = await injectedAction(person);
    } else {
      result = await Navigator.of(context).push<String>(
        MaterialPageRoute(
          builder: (_) => ProfileDetailScreen(
            profile: person,
            showConnectAction: false,
            isConfirmedConnection: isConfirmedConnection,
          ),
        ),
      );
    }

    if (!mounted) return result;

    if (result == 'blocked' || result == 'ended') {
      _reload();
    }

    return result;
  }

  /// Opens (or creates) the conversation with a confirmed
  /// connection from the focus panel — the same
  /// [MessagingService.ensureConversation] path the profile's
  /// Message action uses (§1.7). The caller gates this on the
  /// confirmed-connection signal from the topology set (the same
  /// source as the basis lines); connection status is never
  /// guessed from a conversationId, and a co-member who is not
  /// connected never reaches this method.
  Future<void> _messagePerson(
    Map<String, dynamic> person, {
    required Set<String> connectedUids,
  }) async {
    final uid = _uidOf(person);
    if (uid.isEmpty ||
        _messagingFocusedPerson ||
        !connectedUids.contains(uid)) {
      return;
    }

    setState(() {
      _messagingFocusedPerson = true;
    });

    try {
      final injectedEnsure = widget.ensureConversationAction;
      final conversationId = injectedEnsure != null
          ? await injectedEnsure(uid)
          : await (_messaging ??= MessagingService()).ensureConversation(uid);

      if (!mounted) return;

      final displayName = _displayName(person, connectedUids);
      final injectedOpen = widget.openConversationAction;
      if (injectedOpen != null) {
        await injectedOpen(
          conversationId: conversationId,
          otherUid: uid,
          otherDisplayName: displayName,
        );
      } else {
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => ChatScreen(
              conversationId: conversationId,
              otherUid: uid,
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
      if (mounted) {
        setState(() {
          _messagingFocusedPerson = false;
        });
      }
    }
  }

  /// The hold-to-peek quick-look content for [person] (§1.6): a
  /// strict subset of the focus panel — large three-state photo,
  /// full name, the basis line, and their attributed relationship
  /// style when present. No actions, nothing tappable; retry for a
  /// failed photo lives in the focus panel and the profile, never
  /// here. The orbit renders this non-interactive and excluded
  /// from semantics.
  Widget _peekContent(
    Map<String, dynamic> person,
    _CircleWorld world,
    Set<String> connectedUids,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final name = _displayName(person, connectedUids);
    final relationship = _relationshipStyle(person);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox.square(
          dimension: 132,
          child: ClipOval(
            child: ThreeStatePersonPhoto(
              photoFuture: _photosFor(_uidOf(person)),
              displayName: name,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          name,
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          _basisLine(person, world, connectedUids),
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        if (relationship.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            relationship,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  List<_CircleWorld> _worlds(
    _UniverseModel model,
  ) {
    final people = model.connections;

    final connectionsByUid = <String, Map<String, dynamic>>{
      for (final person in people)
        if (_uidOf(person).isNotEmpty) _uidOf(person): person,
    };

    final worlds = <_CircleWorld>[
      _CircleWorld(
        id: 'mine',
        name: 'My Circle',
        subtitle: 'Your relationship universe',
        icon: Icons.blur_circular_rounded,
        people: people,
      ),
    ];

    for (final circle in model.circles) {
      final circlePeople = circle.members.map(
        (member) {
          final uid = _uidOf(member);

          final connection = connectionsByUid[uid];

          // If this Circle member is
          // already one of YOUR active
          // connections, reuse the richer
          // profile view you already have.
          //
          // Otherwise keep only the
          // minimal Circle identity sent
          // by the membership backend.
          if (connection == null) {
            return member;
          }

          return <String, dynamic>{
            ...member,
            ...connection,
          };
        },
      ).toList(
        growable: false,
      );

      worlds.add(
        _CircleWorld(
          id: 'circle:${circle.circleId}',
          name: circle.name,
          subtitle: circle.isOwner
              ? 'Private Circle • You created this'
              : 'Shared Circle',
          icon: Icons.bubble_chart_rounded,
          memberCount: circle.memberCount,
          people: circlePeople,
        ),
      );
    }

    // Shared Worlds are being visually prototyped against
    // local synthetic fixtures only. Production gets the
    // consent-backed circles collection in the next backend phase.
    if (kDebugMode && useFirebaseEmulators && people.length >= 4) {
      worlds.add(
        _CircleWorld(
          id: 'house',
          name: 'House',
          subtitle: 'Shared Circle preview',
          icon: Icons.home_rounded,
          people: people.take(4).toList(growable: false),
        ),
      );

      worlds.add(
        _CircleWorld(
          id: 'chosen',
          name: 'Chosen Family',
          subtitle: 'Shared Circle preview',
          icon: Icons.favorite_rounded,
          people: people.length <= 5
              ? people
              : people.skip(1).take(5).toList(growable: false),
        ),
      );
    }

    return worlds;
  }

  List<PolycircleTopologyLink> _visibleTopologyFor(
    _CircleWorld world,
    _UniverseModel model,
  ) {
    // Confirmed matches are mutual connections, NOT evidence of being
    // partners, metamours, household members, or chosen family. Draw only
    // owner-to-member connection edges, and only for members actually
    // present in the current view. Group membership alone makes no edge.
    return confirmedConnectionTopology(
      ownerUid: model.uid,
      visibleUids: world.people.map(_uidOf),
      confirmedUids: model.connections.map(_uidOf),
    );
  }

  String _uidOf(
    Map<String, dynamic> person,
  ) {
    return person['uid']?.toString() ?? '';
  }

  String _name(
    Map<String, dynamic> person,
  ) {
    final value = person['displayName']?.toString().trim() ?? '';

    return value.isEmpty ? 'Connection' : value;
  }

  String _relationship(
    Map<String, dynamic> person,
  ) {
    return [
      person['relationshipStructure'],
      person['relationshipStatus'],
    ].whereType<String>().where((value) => value.trim().isNotEmpty).join(' • ');
  }

  String _location(
    Map<String, dynamic> person,
  ) {
    return [
      person['city'],
      person['region'],
    ].whereType<String>().where((value) => value.trim().isNotEmpty).join(', ');
  }

  /// Connection basis for [person] in [world], as a member-facing
  /// statement. Read ONLY from the topology link set: a person is a
  /// confirmed connection iff their uid is a link target. Never
  /// derived from the person map's own fields — a connection who
  /// never filled in optional profile fields produces a map
  /// identical in richness to a member record, so field presence
  /// cannot tell the two apart. Never written onto the person map
  /// either: the map leaves this screen through _openProfile, and
  /// basis is an owner-private orbit fact (§2D).
  String _basisLine(
    Map<String, dynamic> person,
    _CircleWorld world,
    Set<String> connectedUids,
  ) {
    if (connectedUids.contains(_uidOf(person))) {
      return 'Connected to you';
    }

    final circleName = world.name.trim();

    return circleName.isEmpty
        ? 'In this Circle with you · Not connected to you'
        : 'In $circleName with you · Not connected to you';
  }

  /// Display name with a basis-aware fallback: a nameless
  /// connection is a "Connection"; a nameless person who only
  /// shares a Circle with you is a "Circle member". (Before this
  /// split, every nameless person was labelled "Connection" —
  /// including people the viewer is not connected to.)
  String _displayName(
    Map<String, dynamic> person,
    Set<String> connectedUids,
  ) {
    final value = person['displayName']?.toString().trim() ?? '';

    if (value.isNotEmpty) {
      return value;
    }

    return connectedUids.contains(_uidOf(person))
        ? 'Connection'
        : 'Circle member';
  }

  /// Screen-reader label for an orbit node: the display name plus
  /// the basis, in the same words as _basisLine with sentence
  /// punctuation. The visible name pill keeps the plain name.
  String _semanticsLabel(
    Map<String, dynamic> person,
    _CircleWorld world,
    Set<String> connectedUids,
  ) {
    final name = _displayName(person, connectedUids);

    if (connectedUids.contains(_uidOf(person))) {
      return '$name, connected to you';
    }

    final circleName = world.name.trim();

    return circleName.isEmpty
        ? '$name, in this Circle with you, not connected to you'
        : '$name, in $circleName with you, not connected to you';
  }

  /// The person's self-described relationship structure • status,
  /// attributed to them. Their full profile presents the same
  /// content under the title "Relationship style", and the
  /// topology builder's own warning is that this text does not
  /// establish a relationship with the viewer — so it is never
  /// shown bare.
  String _relationshipStyle(
    Map<String, dynamic> person,
  ) {
    final relationship = _relationship(person);

    return relationship.isEmpty
        ? ''
        : 'Their relationship style: $relationship';
  }

  Widget _personPhoto(
    Map<String, dynamic> person,
  ) {
    final uid = person['uid']?.toString() ?? '';

    return FutureBuilder<List<VisibleProfilePhoto>>(
      future: _photosFor(uid),
      builder: (context, snapshot) {
        // A failed listing is a failed photo, not a person with no
        // photo: it gets the distinct failed tile below, never the
        // person's initial. Waiting and genuinely-empty listings
        // keep the initial tile — as the loading visual in the
        // first case and as the terminal state in the second.
        if (snapshot.hasError) {
          return _personPhotoFailed(Theme.of(context));
        }

        final photos = snapshot.data ?? const <VisibleProfilePhoto>[];

        if (photos.isNotEmpty) {
          return Image.network(
            photos.first.url.toString(),
            width: double.infinity,
            height: double.infinity,
            fit: BoxFit.cover,
            // Orbit portraits top out near 120dp. Avoid full-size decode
            // for thumbnails; the profile owns its own image sizing.
            cacheWidth: (128 * MediaQuery.devicePixelRatioOf(context))
                .ceil()
                .clamp(128, 512),
            // The initial stays underneath until the first frame
            // arrives, then the photo crossfades over it: no hard
            // pop on load, and once a frame exists the fallback
            // never comes back during rotation or depth crossings.
            frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
              final loaded = wasSynchronouslyLoaded || frame != null;
              return Stack(
                fit: StackFit.expand,
                children: [
                  _personFallback(person, Theme.of(context)),
                  AnimatedOpacity(
                    opacity: loaded ? 1 : 0,
                    duration: const Duration(milliseconds: 180),
                    child: child,
                  ),
                ],
              );
            },
            errorBuilder: (_, __, ___) => _personPhotoFailed(Theme.of(context)),
          );
        }

        return _personFallback(person, Theme.of(context));
      },
    );
  }

  /// The distinct failed-photo tile (spec §6.1): an icon on the
  /// error container, deliberately unlike the initial tile, and
  /// with no retry control on the planet itself.
  Widget _personPhotoFailed(
    ThemeData theme,
  ) {
    final colors = theme.colorScheme;

    return ColoredBox(
      key: const ValueKey<String>('person-photo-load-failed'),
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

  Widget _personFallback(
    Map<String, dynamic> person,
    ThemeData theme,
  ) {
    final colors = theme.colorScheme;

    return ColoredBox(
      color: colors.secondaryContainer,
      child: Center(
        child: Text(
          _name(person).characters.first.toUpperCase(),
          style: theme.textTheme.headlineMedium?.copyWith(
            color: colors.onSecondaryContainer,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: _sceneTheme,
      child: Material(
        color: OrbitNightSky.baseColor,
        child: FutureBuilder<_UniverseModel>(
          future: _future,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const _SpatialLoading();
            }

            if (snapshot.hasError || snapshot.data == null) {
              if (kDebugMode && snapshot.hasError) {
                debugPrint(
                  'My Circle load failed: ${snapshot.error}',
                );
              }

              return _UniverseError(
                onRetry: _reload,
              );
            }

            return _buildUniverse(
              snapshot.data!,
            );
          },
        ),
      ),
    );
  }

  Widget _buildUniverse(
    _UniverseModel model,
  ) {
    final worlds = _worlds(model);

    var active = worlds.first;

    for (final world in worlds) {
      if (world.id == _activeWorldId) {
        active = world;
        break;
      }
    }

    if (active.people.isEmpty) {
      if (active.id == 'mine') {
        return _EmptyUniverse(
          displayName: model.profile['displayName']?.toString() ?? '',
          photoFuture: _photosFor(model.uid),
          onManage: _openManager,
          onSafety: _openSafety,
          onLearn: _openLearn,
          onFindPeople: widget.onFindPeople,
          onCreateCircle: _creatingCircle ? null : _createCircle,
          worldDock: worlds.length > 1
              ? _WorldDock(
                  worlds: worlds,
                  activeWorldId: active.id,
                  onSelect: (world) => _travelToWorld(world, worlds),
                  onCreate: _createCircle,
                )
              : null,
          invites: model.invites,
          inviteConnections: model.connections,
          respondingInviteId: _respondingCircleInviteId,
          onRespondInvite: (invite, accept) => _respondToCircleInvitation(
            invite: invite,
            accept: accept,
          ),
          onShowArchivedCircles: model.archivedCircles.isNotEmpty
              ? () => _openArchivedCircles(model)
              : null,
        );
      }

      return _buildEmptyCircleUniverse(
        model: model,
        worlds: worlds,
        active: active,
      );
    }

    final selected = _focused != null &&
            active.people.any(
              (person) => person['uid'] == _focused?['uid'],
            )
        ? _focused!
        : active.people.first;

    final topologyLinks = _visibleTopologyFor(active, model);

    // The basis truth for every surface below: a person is a
    // confirmed connection iff their uid is a topology link target.
    // The same set that draws the lines composes the words, so the
    // two can never disagree.
    final connectedUids = topologyLinks
        .map(
          (link) => link.toId,
        )
        .toSet();

    final migratingIds = _pendingWorldId == null
        ? const <String>{}
        : _migratingPeople
            .map(_uidOf)
            .where(
              (id) => id.isNotEmpty,
            )
            .toSet();

    final sceneMotionEnabled = widget.enableIdleOrbit && !_orbitPaused;

    // Give text and controls their natural height at accessibility sizes.
    // Use a bounded orbital stage so the scroll view never owns the layout
    // of the nodes or the world-switch flight.
    //
    // Scrolling is by measured need, not text scale alone: a short
    // viewport (landscape phones, split screen) cannot fit the
    // fixed chrome plus the focused-person panel even at default
    // text, and the non-scrolling Column overflowed across the
    // panel there. When the viewport is short the page scrolls
    // and the orbit keeps a minimum stage height instead.
    //
    // The stage itself is measured too (see _reportStageHeight):
    // tall chrome can leave the Expanded stage shorter than the
    // orbit's viability height at any viewport height, and then
    // the page scrolls the same way, so the orbit's 300px stage
    // replaces a stage too short for viable portraits.
    final largeText = MediaQuery.textScalerOf(context).scale(16) > 22;
    final viewportHeight = MediaQuery.sizeOf(context).height;
    final shortViewport = viewportHeight < 500;
    if (_shortStage &&
        _shortStageViewportHeight != null &&
        viewportHeight != _shortStageViewportHeight) {
      _shortStage = false;
      _shortStageViewportHeight = null;
      _shortStageOrbitHeight = null;
    }
    final scrollForLargeText = largeText || shortViewport || _shortStage;
    var orbitHeight = 430.0;
    if (scrollForLargeText) {
      orbitHeight = largeText ? 330.0 : 300.0;
      if (_shortStage && !largeText) {
        // Short-stage scroll: use the stage height computed when
        // the latch engaged, which keeps the focus-controls row
        // inside the body (see _reportStageHeight).
        orbitHeight = _shortStageOrbitHeight ?? 300.0;
      }
    }

    // Fix J: the pin key for the stage measurement below. It
    // binds the pin to the active world, its roster AND each
    // person's panel content, the viewport size, and the text
    // scale — a refresh that changes a panel under the same
    // roster remeasures (see _stagePinKey).
    final stagePinKey = '${active.id}|${MediaQuery.sizeOf(context)}|'
        '${MediaQuery.textScalerOf(context).scale(16).toStringAsFixed(2)}|'
        '${active.people.map((person) {
          final uid = _uidOf(person);
          return '$uid:${person['displayName']}:${person['age']}:'
              '${person['city']}:${person['region']}:'
              '${person['relationshipStructure']}:'
              '${person['relationshipStatus']}:${person['headline']}:'
              '${connectedUids.contains(uid)}';
        }).join(',')}';
    _currentStagePinKey = stagePinKey;
    final stagePinned = !scrollForLargeText &&
        _stagePinKey == stagePinKey &&
        _pinnedStageHeight != null;

    Widget stage(Widget child) {
      if (scrollForLargeText) {
        return SizedBox(height: orbitHeight, child: child);
      }
      if (stagePinned) {
        // The pinned stage, top-aligned in the space the
        // Column leaves: normally exactly the pin, so the
        // orbit's geometry is focus-invariant. If the chrome
        // above the stage grows past what the pin was
        // measured against (the invitation notice expanding
        // in place), the Expanded remainder shrinks below the
        // pin and the stage yields by that much instead of
        // overflowing the Column — the same yielding the
        // unpinned layout always did.
        return Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              _reportStageHeight(context, constraints.maxHeight);
              final height = constraints.maxHeight < _pinnedStageHeight!
                  ? constraints.maxHeight
                  : _pinnedStageHeight!;
              return Align(
                alignment: Alignment.topCenter,
                child: SizedBox(height: height, child: child),
              );
            },
          ),
        );
      }
      return Expanded(
        child: LayoutBuilder(
          builder: (context, constraints) {
            _reportStageHeight(context, constraints.maxHeight);
            _scheduleStagePinMeasurement(context, stagePinKey, active);
            return child;
          },
        ),
      );
    }

    Widget layout(Widget child) =>
        scrollForLargeText ? SingleChildScrollView(child: child) : child;

    return Stack(
      children: [
        Positioned.fill(
          child: OrbitNightSky(driftEnabled: sceneMotionEnabled),
        ),
        SafeArea(
          bottom: false,
          child: layout(Column(
            children: [
              _circleHeader(
                model: model,
                active: active,
              ),
              _WorldDock(
                worlds: worlds,
                activeWorldId: active.id,
                onSelect: (world) => _travelToWorld(
                  world,
                  worlds,
                ),
                onCreate: _createCircle,
              ),
              if (model.invites.isNotEmpty)
                _CircleInvitationNotice(
                  invites: model.invites,
                  connections: model.connections,
                  respondingInviteId: _respondingCircleInviteId,
                  onRespond: (invite, accept) => _respondToCircleInvitation(
                    invite: invite,
                    accept: accept,
                  ),
                ),
              stage(
                Stack(
                  fit: StackFit.expand,
                  clipBehavior: Clip.none,
                  children: [
                    _WorldCameraTravel(
                      animation: _worldTravel,
                      direction: _worldTravelDirection,
                      child: Center(
                        key: ValueKey(
                          active.id,
                        ),
                        child: PolycircleSpatialOrbit<Map<String, dynamic>>(
                          controller: _orbitController,
                          cinematic: true,
                          allowOpeningDrift: false,
                          continuousDrift: sceneMotionEnabled,
                          allowCinematicEntry: _pendingWorldId == null,
                          hiddenItemIds: migratingIds,
                          topologyLinks: topologyLinks,
                          items: active.people,
                          itemId: _uidOf,
                          labelBuilder: (person) => _displayName(
                            person,
                            connectedUids,
                          ),
                          semanticsLabelBuilder: (person) => _semanticsLabel(
                            person,
                            active,
                            connectedUids,
                          ),
                          avatarBuilder: (
                            context,
                            person,
                            focused,
                          ) =>
                              _personPhoto(
                            person,
                          ),
                          onFocused: (person) {
                            setState(() {
                              _focused = person;
                            });
                          },
                          onOpen: (person) => _openProfile(
                            person,
                            isConfirmedConnection:
                                connectedUids.contains(_uidOf(person)),
                          ),
                          peekContentBuilder: (context, person) => _peekContent(
                            person,
                            active,
                            connectedUids,
                          ),
                          height: orbitHeight,
                          centerBuilder: (_) => _OwnerWorld(
                            displayName:
                                model.profile['displayName']?.toString() ?? '',
                            photoFuture: _photosFor(
                              model.uid,
                            ),
                            worldName: active.name,
                          ),
                        ),
                      ),
                    ),
                    if (_pendingWorldId != null && _migratingPeople.isNotEmpty)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: _SharedMemberMigrationLayer(
                            animation: _worldTravel,
                            direction: _worldTravelDirection,
                            people: _migratingPeople,
                            startPositions: _migrationStartPositions,
                            orbitController: _orbitController,
                            avatarBuilder: _personPhoto,
                            labelBuilder: _name,
                            orbitHeight: orbitHeight,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              _OrbitFocusControls(
                key: _focusControlsKey,
                totalCount: active.people.length,
                canStep: active.people.length > 1 && _pendingWorldId == null,
                canOpenRoster: _pendingWorldId == null,
                onPrevious: () => _stepFocus(active, -1),
                onNext: () => _stepFocus(active, 1),
                onShowEveryone: () =>
                    _openWorldPeople(active, connectedUids, model),
                // The scene-motion pause lives in this strip, in
                // flow at its trailing end — never floating over
                // the scene. During world travel it stays visible
                // but disabled, so the strip does not shift.
                onToggleSceneMotion: widget.enableIdleOrbit && !_reduceMotion
                    ? _toggleSceneMotion
                    : null,
                sceneMotionPaused: _orbitPaused,
                sceneMotionControlEnabled: _pendingWorldId == null,
              ),
              _FocusedPersonGlass(
                key: _focusedGlassKey,
                viewActionKey: _viewActionKey,
                person: selected,
                name: _displayName(selected, connectedUids),
                basis: _basisLine(selected, active, connectedUids),
                relationship: _relationshipStyle(selected),
                location: _location(selected),
                isConfirmedConnection: connectedUids.contains(_uidOf(selected)),
                onOpen: () => _openProfile(
                  selected,
                  isConfirmedConnection:
                      connectedUids.contains(_uidOf(selected)),
                ),
                onMessage: _messagingFocusedPerson
                    ? null
                    : () => _messagePerson(
                          selected,
                          connectedUids: connectedUids,
                        ),
              ),
              const SizedBox(height: 10),
            ],
          )),
        ),
        // Fix J: while the stage pin for this world is
        // unmeasured, render every person's panel offstage
        // for one frame so _scheduleStagePinMeasurement can
        // measure the tallest one (see _pinnedStageHeight).
        // Offstage, and pointer- and semantics-excluded:
        // nothing here paints, taps, or announces.
        if (!scrollForLargeText && _stagePinKey != stagePinKey)
          for (final person in active.people)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: Offstage(
                offstage: true,
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: _FocusedPersonGlass(
                      key: _glassMeasureKeyFor(_uidOf(person)),
                      person: person,
                      name: _displayName(person, connectedUids),
                      basis: _basisLine(person, active, connectedUids),
                      relationship: _relationshipStyle(person),
                      location: _location(person),
                      isConfirmedConnection:
                          connectedUids.contains(_uidOf(person)),
                      onOpen: () {},
                      onMessage:
                          connectedUids.contains(_uidOf(person)) ? () {} : null,
                    ),
                  ),
                ),
              ),
            ),
      ],
    );
  }

  Widget _buildEmptyCircleUniverse({
    required _UniverseModel model,
    required List<_CircleWorld> worlds,
    required _CircleWorld active,
  }) {
    final activeCircleId = active.id.startsWith('circle:')
        ? active.id.substring(
            'circle:'.length,
          )
        : '';

    final activeCircleIsOwner = model.circles.any(
      (circle) => circle.circleId == activeCircleId && circle.isOwner,
    );

    void invitePeople() {
      CircleSummary? circle;
      for (final candidate in model.circles) {
        if (candidate.circleId == activeCircleId) {
          circle = candidate;
          break;
        }
      }
      if (circle == null || !circle.isOwner) return;
      _inviteToCircle(
        circle: circle,
        connections: model.connections,
      );
    }

    final emptyConnectedUids =
        _visibleTopologyFor(active, model).map((link) => link.toId).toSet();

    return Stack(
      children: [
        const Positioned.fill(
          child: OrbitNightSky(),
        ),
        SafeArea(
          bottom: false,
          child: Column(
            children: [
              _circleHeader(
                model: model,
                active: active,
              ),
              _WorldDock(
                worlds: worlds,
                activeWorldId: active.id,
                onSelect: (world) => _travelToWorld(
                  world,
                  worlds,
                ),
                onCreate: _createCircle,
              ),
              if (model.invites.isNotEmpty)
                _CircleInvitationNotice(
                  invites: model.invites,
                  connections: model.connections,
                  respondingInviteId: _respondingCircleInviteId,
                  onRespond: (invite, accept) => _respondToCircleInvitation(
                    invite: invite,
                    accept: accept,
                  ),
                ),
              Expanded(
                child: _EmptyCircleStage(
                  name: active.name,
                  displayName: model.profile['displayName']?.toString() ?? '',
                  onInvite: activeCircleIsOwner ? invitePeople : null,
                ),
              ),
              TextButton.icon(
                onPressed: () => _openWorldPeople(
                  active,
                  emptyConnectedUids,
                  model,
                  onInvitePeople: activeCircleIsOwner ? invitePeople : null,
                ),
                icon: const Icon(Icons.people_alt_rounded),
                label: const Text('Everyone · 0'),
              ),
              const SizedBox(height: 10),
            ],
          ),
        ),
      ],
    );
  }
}

class _CreateCircleSheet extends StatefulWidget {
  const _CreateCircleSheet();

  @override
  State<_CreateCircleSheet> createState() => _CreateCircleSheetState();
}

class _CreateCircleSheetState extends State<_CreateCircleSheet> {
  final _controller = TextEditingController();

  String get _name => _controller.text.trim();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (_name.isEmpty) return;

    Navigator.of(context).pop(
      _name,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    // Reserve keyboard space around the scroll viewport, not inside the
    // form. Even in landscape the whole form remains reachable by scrolling.
    return _CircleKeyboardInset(
      child: Material(
        color: colors.surface,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(32),
        ),
        clipBehavior: Clip.antiAlias,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Align(
                alignment: Alignment.center,
                child: Container(
                  width: 42,
                  height: 5,
                  decoration: BoxDecoration(
                    color: colors.outlineVariant,
                    borderRadius: BorderRadius.circular(
                      999,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 22),
              Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      colors.primaryContainer,
                      colors.secondaryContainer,
                    ],
                  ),
                  boxShadow: [
                    BoxShadow(
                      blurRadius: 24,
                      spreadRadius: 2,
                      color: colors.primary.withAlpha(35),
                    ),
                  ],
                ),
                child: Icon(
                  Icons.bubble_chart_rounded,
                  color: colors.onPrimaryContainer,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                'Create a new world',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
              ),
              const SizedBox(height: 8),
              Text(
                'Give this Circle a name. '
                'It starts private — nobody joins '
                'until they accept your invitation.',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                      height: 1.45,
                    ),
              ),
              const SizedBox(height: 24),
              TextField(
                controller: _controller,
                autofocus: true,
                maxLength: 60,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.done,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _submit(),
                decoration: const InputDecoration(
                  labelText: 'Circle name',
                  hintText: 'House, Chosen Family, Boston Crew…',
                  prefixIcon: Icon(
                    Icons.blur_on_rounded,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(
                    18,
                  ),
                  border: Border.all(
                    color: colors.outlineVariant,
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.verified_user_outlined,
                      size: 20,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Circle membership and '
                        'relationship labels use '
                        'separate consent controls.',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                              height: 1.35,
                            ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _name.isEmpty ? null : _submit,
                  icon: const Icon(
                    Icons.add_circle_outline,
                  ),
                  label: const Text(
                    'Create Circle',
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CircleKeyboardInset extends StatelessWidget {
  const _CircleKeyboardInset({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SafeArea(top: false, child: child),
    );
  }
}

class _ArchivedCirclesSheet extends StatelessWidget {
  const _ArchivedCirclesSheet({
    required this.archivedCircles,
    required this.onRestore,
  });

  final List<ArchivedCircleSummary> archivedCircles;
  final Future<void> Function(ArchivedCircleSummary circle) onRestore;

  String _subtitle(
    ArchivedCircleSummary circle,
  ) {
    final members =
        circle.memberCount == 1 ? '1 member' : '${circle.memberCount} members';

    final archivedAt = circle.archivedAt;

    if (archivedAt == null) {
      return members;
    }

    final date = archivedAt.toLocal().toString().split(' ').first;

    return '$members • Archived $date';
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return Material(
      color: colors.surface,
      borderRadius: const BorderRadius.vertical(
        top: Radius.circular(32),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          24,
          12,
          24,
          24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Align(
              alignment: Alignment.center,
              child: Container(
                width: 42,
                height: 5,
                decoration: BoxDecoration(
                  color: colors.outlineVariant,
                  borderRadius: BorderRadius.circular(
                    999,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 22),
            Text(
              'Archived Circles',
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
            ),
            const SizedBox(height: 8),
            Text(
              'Archived Circles are hidden from every member. '
              'Nothing was deleted — restoring brings a Circle '
              'back with its members exactly as they were.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                    height: 1.45,
                  ),
            ),
            const SizedBox(height: 18),
            ConstrainedBox(
              constraints: const BoxConstraints(
                maxHeight: 300,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final circle in archivedCircles)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(
                          Icons.archive_outlined,
                        ),
                        title: Text(circle.name),
                        subtitle: Text(
                          _subtitle(circle),
                        ),
                        trailing: FilledButton.tonal(
                          onPressed: () => onRestore(circle),
                          child: const Text('Restore'),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyCircleStage extends StatelessWidget {
  const _EmptyCircleStage({
    required this.name,
    required this.displayName,
    this.onInvite,
  });

  final String name;
  final String displayName;
  final VoidCallback? onInvite;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    final initial = displayName.trim().isEmpty
        ? 'YOU'
        : displayName.trim().characters.first.toUpperCase();

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: 30,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  width: 190,
                  height: 90,
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: colors.primary.withAlpha(38),
                      width: 1.3,
                    ),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                Container(
                  width: 112,
                  height: 112,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [
                        colors.primaryContainer,
                        colors.secondaryContainer,
                      ],
                    ),
                    border: Border.all(
                      color: colors.primary,
                      width: 2,
                    ),
                    boxShadow: [
                      BoxShadow(
                        blurRadius: 30,
                        spreadRadius: 3,
                        color: colors.primary.withAlpha(38),
                      ),
                    ],
                  ),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          initial,
                          style: Theme.of(
                            context,
                          ).textTheme.headlineMedium?.copyWith(
                                fontWeight: FontWeight.w900,
                                color: colors.onPrimaryContainer,
                              ),
                        ),
                        Text(
                          'YOU',
                          style: Theme.of(
                            context,
                          ).textTheme.labelSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                                letterSpacing: 1.2,
                                color: colors.onPrimaryContainer,
                              ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 28),
            Text(
              name,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
            ),
            const SizedBox(height: 8),
            Text(
              '$name is just you right now.',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 8),
            Text(
              'This Circle is private. '
              'People appear here only after '
              'they accept an invitation.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                    height: 1.45,
                  ),
            ),
            if (onInvite != null) ...[
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: onInvite,
                icon: const Icon(
                  Icons.person_add_alt_1_rounded,
                ),
                label: const Text(
                  'Invite people',
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _InviteCircleMemberSheet extends StatelessWidget {
  const _InviteCircleMemberSheet({
    required this.circleName,
    required this.connections,
  });

  final String circleName;
  final List<Map<String, dynamic>> connections;

  String _name(
    Map<String, dynamic> person,
  ) {
    final value = person['displayName']?.toString().trim() ?? '';

    return value.isEmpty ? 'Connection' : value;
  }

  String _detail(
    Map<String, dynamic> person,
  ) {
    final relationship = [
      person['relationshipStructure'],
      person['relationshipStatus'],
    ]
        .whereType<String>()
        .where(
          (value) => value.trim().isNotEmpty,
        )
        .join(' • ');

    final location = [
      person['city'],
      person['region'],
    ]
        .whereType<String>()
        .where(
          (value) => value.trim().isNotEmpty,
        )
        .join(', ');

    return [
      relationship,
      location,
    ]
        .where(
          (value) => value.isNotEmpty,
        )
        .join('  •  ');
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return Material(
      color: colors.surface,
      borderRadius: const BorderRadius.vertical(
        top: Radius.circular(32),
      ),
      clipBehavior: Clip.antiAlias,
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: .72,
        minChildSize: .48,
        maxChildSize: .92,
        builder: (
          context,
          scrollController,
        ) {
          return Column(
            children: [
              const SizedBox(height: 12),
              Container(
                width: 42,
                height: 5,
                decoration: BoxDecoration(
                  color: colors.outlineVariant,
                  borderRadius: BorderRadius.circular(
                    999,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  22,
                  22,
                  22,
                  12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: colors.primaryContainer,
                          ),
                          child: Icon(
                            Icons.person_add_alt_1_rounded,
                            color: colors.onPrimaryContainer,
                          ),
                        ),
                        const SizedBox(
                          width: 14,
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Invite into $circleName',
                                style: Theme.of(
                                  context,
                                ).textTheme.titleLarge?.copyWith(
                                      fontWeight: FontWeight.w800,
                                    ),
                              ),
                              const SizedBox(
                                height: 3,
                              ),
                              Text(
                                'Choose an existing connection.',
                                style: Theme.of(
                                  context,
                                ).textTheme.bodyMedium?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Container(
                      padding: const EdgeInsets.all(
                        13,
                      ),
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(
                          16,
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.verified_user_outlined,
                            size: 19,
                            color: colors.primary,
                          ),
                          const SizedBox(
                            width: 9,
                          ),
                          Expanded(
                            child: Text(
                              'Sending an invitation does not add them. '
                              'They become a member only after accepting.',
                              style: Theme.of(
                                context,
                              ).textTheme.bodySmall?.copyWith(
                                    color: colors.onSurfaceVariant,
                                    height: 1.35,
                                  ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: connections.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(
                            28,
                          ),
                          child: Text(
                            'You need an active connection '
                            'before inviting someone into a Circle.',
                            textAlign: TextAlign.center,
                            style: Theme.of(
                              context,
                            ).textTheme.bodyMedium?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                          ),
                        ),
                      )
                    : ListView.separated(
                        controller: scrollController,
                        padding: const EdgeInsets.fromLTRB(
                          12,
                          8,
                          12,
                          28,
                        ),
                        itemCount: connections.length,
                        separatorBuilder: (_, __) => const SizedBox(
                          height: 4,
                        ),
                        itemBuilder: (context, index) {
                          final person = connections[index];

                          final name = _name(person);

                          final detail = _detail(person);

                          return Card(
                            elevation: 0,
                            child: ListTile(
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 5,
                              ),
                              leading: CircleAvatar(
                                child: Text(
                                  name.characters.first.toUpperCase(),
                                ),
                              ),
                              title: Text(
                                name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              subtitle: detail.isEmpty
                                  ? null
                                  : Text(
                                      detail,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                              trailing: const Icon(
                                Icons.arrow_forward_rounded,
                              ),
                              onTap: () {
                                Navigator.of(
                                  context,
                                ).pop(
                                  person,
                                );
                              },
                            ),
                          );
                        },
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// The pinned invitation notice: directly under the My Circle
/// header, above the orbit, in every state and world. Each
/// invitation names its Circle and carries inline Accept / Decline
/// — no tap-through required to act. Multiple invitations stack
/// as a compact list capped at 3 rows, with "See all" expanding
/// in place.
class _CircleInvitationNotice extends StatefulWidget {
  const _CircleInvitationNotice({
    required this.invites,
    required this.connections,
    required this.onRespond,
    this.respondingInviteId,
  });

  final List<CircleInviteSummary> invites;
  final List<Map<String, dynamic>> connections;
  final String? respondingInviteId;
  final Future<void> Function(CircleInviteSummary invite, bool accept)
      onRespond;

  @override
  State<_CircleInvitationNotice> createState() =>
      _CircleInvitationNoticeState();
}

class _CircleInvitationNoticeState extends State<_CircleInvitationNotice> {
  bool _expanded = false;

  String _inviterName(CircleInviteSummary invite) {
    for (final person in widget.connections) {
      if (person['uid']?.toString() == invite.inviterUid) {
        final name = person['displayName']?.toString().trim() ?? '';
        if (name.isNotEmpty) return name;
      }
    }
    return 'A connection';
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final invites = widget.invites;
    final visible =
        _expanded ? invites : invites.take(3).toList(growable: false);

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
      child: Material(
        color: colors.secondaryContainer.withAlpha(170),
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final invite in visible) ...[
                Row(
                  children: [
                    Icon(
                      Icons.mark_email_unread_rounded,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            "You're invited to join ${invite.circleName}",
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            '${_inviterName(invite)} invited you',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: widget.respondingInviteId != null
                            ? null
                            : () => widget.onRespond(invite, false),
                        child: const Text('Decline'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: widget.respondingInviteId != null
                            ? null
                            : () => widget.onRespond(invite, true),
                        child: const Text('Accept'),
                      ),
                    ),
                  ],
                ),
                if (invite != visible.last) const SizedBox(height: 12),
              ],
              if (invites.length > 3 && !_expanded)
                TextButton(
                  onPressed: () => setState(() => _expanded = true),
                  child: const Text('See all'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _UniverseModel {
  const _UniverseModel({
    required this.uid,
    required this.profile,
    required this.connections,
    required this.circles,
    required this.invites,
    required this.archivedCircles,
  });

  final String uid;
  final Map<String, dynamic> profile;
  final List<Map<String, dynamic>> connections;
  final List<CircleSummary> circles;
  final List<CircleInviteSummary> invites;
  final List<ArchivedCircleSummary> archivedCircles;
}

class _CircleWorld {
  const _CircleWorld({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.icon,
    required this.people,
    this.memberCount,
  });

  final String id;
  final String name;
  final String subtitle;
  final IconData icon;
  final List<Map<String, dynamic>> people;
  final int? memberCount;
}

class _WorldCameraTravel extends StatelessWidget {
  const _WorldCameraTravel({
    required this.animation,
    required this.direction,
    required this.child,
  });

  final Animation<double> animation;
  final int direction;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: animation,

      // Keep the expensive spatial scene isolated while
      // only its transform changes frame-to-frame.
      child: RepaintBoundary(
        child: child,
      ),

      builder: (context, child) {
        final raw = animation.value.clamp(0.0, 1.0).toDouble();

        late final double x;
        late final double y;
        late final double z;
        late final double scale;
        late final double rotationY;

        if (raw < .5) {
          final phase = (raw / .5).clamp(0.0, 1.0).toDouble();

          final movement = Curves.easeInCubic.transform(phase);

          // Current universe retreats into space.
          x = -direction * 42 * movement;
          y = -10 * movement;
          z = -340 * movement;

          rotationY = direction * .14 * movement;

          scale = 1 - (.66 * movement);
        } else {
          final phase = ((raw - .5) / .5).clamp(0.0, 1.0).toDouble();

          final movement = Curves.easeOutCubic.transform(phase);

          // A tiny physical settle on arrival.
          final spatialOvershoot = Curves.easeOutBack.transform(phase);

          // New universe travels back toward camera.
          x = direction * 48 * (1 - movement);
          y = 12 * (1 - movement);
          z = -340 * (1 - movement);

          rotationY = -direction * .16 * (1 - movement);

          scale = .34 + (.66 * spatialOvershoot);
        }

        final matrix = Matrix4.identity()
          ..setEntry(
            3,
            2,
            -.0011,
          )
          ..translateByDouble(
            x,
            y,
            z,
            1,
          )
          ..rotateY(rotationY)
          ..scaleByDouble(
            scale,
            scale,
            1,
            1,
          );

        return IgnorePointer(
          ignoring: animation.value < 1,
          child: Transform(
            alignment: Alignment.center,
            transform: matrix,
            child: child,
          ),
        );
      },
    );
  }
}

class _SharedMemberMigrationLayer extends StatelessWidget {
  const _SharedMemberMigrationLayer({
    required this.animation,
    required this.direction,
    required this.people,
    required this.startPositions,
    required this.orbitController,
    required this.avatarBuilder,
    required this.labelBuilder,
    required this.orbitHeight,
  });

  final Animation<double> animation;
  final int direction;

  final List<Map<String, dynamic>> people;

  final Map<String, Offset> startPositions;

  final PolycircleSpatialOrbitController orbitController;

  final Widget Function(
    Map<String, dynamic> person,
  ) avatarBuilder;

  final String Function(
    Map<String, dynamic> person,
  ) labelBuilder;

  final double orbitHeight;

  Offset _resolve(
    Offset normalized,
    double width,
    double orbitTop,
  ) {
    return Offset(
      normalized.dx * width,
      orbitTop + normalized.dy * orbitHeight,
    );
  }

  Offset _quadratic(
    Offset start,
    Offset control,
    Offset end,
    double t,
  ) {
    final inverse = 1 - t;

    return Offset(
      inverse * inverse * start.dx +
          2 * inverse * t * control.dx +
          t * t * end.dx,
      inverse * inverse * start.dy +
          2 * inverse * t * control.dy +
          t * t * end.dy,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return LayoutBuilder(
      builder: (
        context,
        constraints,
      ) {
        final width = constraints.maxWidth;

        final height = constraints.maxHeight;

        final orbitTop = ((height - orbitHeight) / 2)
            .clamp(
              0.0,
              height,
            )
            .toDouble();

        return AnimatedBuilder(
          animation: animation,
          builder: (
            context,
            child,
          ) {
            final raw = animation.value.clamp(0.0, 1.0).toDouble();

            final targetPositions = orbitController.normalizedPositions;

            final middleStrength =
                (1 - ((raw - .5).abs() * 2)).clamp(0.0, 1.0).toDouble();

            final nodeScale = 1 +
                (.10 *
                    Curves.easeOutCubic.transform(
                      middleStrength,
                    ));

            final children = <Widget>[];

            for (var index = 0; index < people.length; index++) {
              final person = people[index];

              final id = person['uid']?.toString() ?? '';

              if (id.isEmpty) {
                continue;
              }

              final startNormalized = startPositions[id] ??
                  const Offset(
                    .5,
                    .43,
                  );

              final targetNormalized = targetPositions[id] ??
                  const Offset(
                    .5,
                    .43,
                  );

              final start = _resolve(
                startNormalized,
                width,
                orbitTop,
              );

              final target = _resolve(
                targetNormalized,
                width,
                orbitTop,
              );

              final lane = (index - ((people.length - 1) / 2)) * 52.0;

              final bridge = Offset(
                (width / 2) + lane,
                orbitTop + orbitHeight * .26,
              );

              late final Offset position;

              if (raw < .5) {
                final phase = Curves.easeInOutCubic.transform(
                  (raw / .5)
                      .clamp(
                        0.0,
                        1.0,
                      )
                      .toDouble(),
                );

                final highestY = start.dy < bridge.dy ? start.dy : bridge.dy;

                final control = Offset(
                  (start.dx + bridge.dx) / 2,
                  highestY - 22,
                );

                position = _quadratic(
                  start,
                  control,
                  bridge,
                  phase,
                );
              } else {
                final phase = Curves.easeInOutCubic.transform(
                  ((raw - .5) / .5)
                      .clamp(
                        0.0,
                        1.0,
                      )
                      .toDouble(),
                );

                final highestY = bridge.dy < target.dy ? bridge.dy : target.dy;

                final control = Offset(
                  (bridge.dx + target.dx) / 2,
                  highestY - 22,
                );

                position = _quadratic(
                  bridge,
                  control,
                  target,
                  phase,
                );
              }

              final firstHalf = (raw / .5)
                  .clamp(
                    0.0,
                    1.0,
                  )
                  .toDouble();

              final secondHalf = ((raw - .5) / .5)
                  .clamp(
                    0.0,
                    1.0,
                  )
                  .toDouble();

              final rotation = raw < .5
                  ? direction * -.055 * firstHalf
                  : direction * .055 * (1 - secondHalf);

              const size = 54.0;

              children.add(
                Positioned(
                  left: position.dx - size / 2,
                  top: position.dy - size / 2,
                  child: Transform.rotate(
                    angle: rotation,
                    child: Transform.scale(
                      scale: nodeScale,
                      child: RepaintBoundary(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: size,
                              height: size,
                              padding: const EdgeInsets.all(
                                2.5,
                              ),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    Colors.white,
                                    colors.secondaryContainer,
                                    colors.primary,
                                  ],
                                ),
                                border: Border.all(
                                  color: colors.primary,
                                  width: 2,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: colors.primary.withAlpha(
                                      82,
                                    ),
                                    blurRadius: 22 + (middleStrength * 14),
                                    spreadRadius: 2 + (middleStrength * 3),
                                  ),
                                ],
                              ),
                              child: ClipOval(
                                child: avatarBuilder(
                                  person,
                                ),
                              ),
                            ),
                            if (raw > .16 && raw < .84) ...[
                              const SizedBox(
                                height: 5,
                              ),
                              Container(
                                constraints: const BoxConstraints(
                                  maxWidth: 96,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: colors.surface.withAlpha(
                                    236,
                                  ),
                                  borderRadius: BorderRadius.circular(
                                    999,
                                  ),
                                  border: Border.all(
                                    color: colors.outlineVariant,
                                  ),
                                ),
                                child: Text(
                                  labelBuilder(
                                    person,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(
                                    context,
                                  ).textTheme.labelSmall?.copyWith(
                                        fontWeight: FontWeight.w700,
                                      ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }

            return Stack(
              clipBehavior: Clip.none,
              children: children,
            );
          },
        );
      },
    );
  }
}

class _SpatialHeader extends StatelessWidget {
  const _SpatialHeader({
    required this.world,
    required this.count,
    required this.onSafety,
    required this.onLearn,
    required this.onManage,
    this.onOpenCircleConversation,
    this.onInviteToCircle,
    this.onLeaveCircle,
    this.onArchiveCircle,
    this.onShowArchivedCircles,
  });

  final _CircleWorld world;
  final int count;
  final VoidCallback onSafety;
  final VoidCallback onLearn;
  final VoidCallback onManage;
  final VoidCallback? onOpenCircleConversation;
  final VoidCallback? onInviteToCircle;
  final VoidCallback? onLeaveCircle;
  final VoidCallback? onArchiveCircle;
  final VoidCallback? onShowArchivedCircles;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    final titleText = Text(
      world.id == 'mine' ? 'MY CIRCLE' : world.name.toUpperCase(),
      style: Theme.of(context).textTheme.labelLarge?.copyWith(
            color: colors.primary,
            fontWeight: FontWeight.w900,
            letterSpacing: 1.8,
          ),
    );
    final subtitleText = Text(
      world.subtitle,
      style: Theme.of(context).textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
    );
    final titleColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        titleText,
        const SizedBox(height: 3),
        subtitleText,
      ],
    );
    // The trailing controls wrap instead of overflowing:
    // with both entries labeled (founder, 2026-12-07) the
    // row no longer fits a 320px phone at 200% text scale
    // on one line.
    final countChip = Container(
      padding: const EdgeInsets.symmetric(
        horizontal: 10,
        vertical: 6,
      ),
      decoration: BoxDecoration(
        color: colors.primaryContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        '$count',
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w800,
            ),
      ),
    );
    // Founder direction + refinement, 2026-12-07: the
    // labeled Learn and Safety entries sit in this
    // header too, high-contrast in the scene theme's
    // onSurface (near-white) on the night sky — never
    // muted purple-on-purple.
    final learnEntry = LearnEntryButton(
      onPressed: onLearn,
      foregroundColor: colors.onSurface,
    );
    final safetyEntry = SafetyEntryButton(
      onPressed: onSafety,
      foregroundColor: colors.onSurface,
    );
    final entries = Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 4,
      runSpacing: 4,
      children: [
        countChip,
        learnEntry,
        safetyEntry,
      ],
    );
    // The narrow arrangement's right-hand stack: the same
    // three entries in a column beside the title, so the
    // subtitle below gets the full width on one or two
    // lines instead of wrapping beside a horizontal strip.
    final entriesColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        countChip,
        learnEntry,
        safetyEntry,
      ],
    );
    final menu = PopupMenuButton<String>(
      tooltip: 'Circle options',
      onSelected: (value) {
        if (value == 'conversation') {
          onOpenCircleConversation?.call();
        }

        if (value == 'invite') {
          onInviteToCircle?.call();
        }

        if (value == 'leave') {
          onLeaveCircle?.call();
        }

        if (value == 'archive') {
          onArchiveCircle?.call();
        }

        if (value == 'archived') {
          onShowArchivedCircles?.call();
        }

        if (value == 'manage') {
          onManage();
        }
      },
      itemBuilder: (_) => [
        if (onOpenCircleConversation != null)
          const PopupMenuItem(
            value: 'conversation',
            child: Row(
              children: [
                Icon(Icons.forum_outlined),
                SizedBox(width: 10),
                Expanded(
                  child: Text('Circle conversation'),
                ),
              ],
            ),
          ),
        if (onInviteToCircle != null)
          const PopupMenuItem(
            value: 'invite',
            child: Row(
              children: [
                Icon(Icons.person_add_rounded),
                SizedBox(width: 10),
                Expanded(
                  child: Text('Invite to this Circle'),
                ),
              ],
            ),
          ),
        if (onLeaveCircle != null)
          const PopupMenuItem(
            value: 'leave',
            child: Row(
              children: [
                Icon(Icons.logout_rounded),
                SizedBox(width: 10),
                Expanded(
                  child: Text('Leave this Circle'),
                ),
              ],
            ),
          ),
        if (onArchiveCircle != null)
          const PopupMenuItem(
            value: 'archive',
            child: Row(
              children: [
                Icon(Icons.archive_outlined),
                SizedBox(width: 10),
                Expanded(
                  child: Text('Archive this Circle'),
                ),
              ],
            ),
          ),
        if (onShowArchivedCircles != null)
          const PopupMenuItem(
            value: 'archived',
            child: Row(
              children: [
                Icon(Icons.inventory_2_outlined),
                SizedBox(width: 10),
                Expanded(
                  child: Text('Archived Circles'),
                ),
              ],
            ),
          ),
        const PopupMenuItem(
          value: 'manage',
          child: Row(
            children: [
              Icon(Icons.tune_rounded),
              SizedBox(width: 10),
              Expanded(
                child: Text('Manage relationships'),
              ),
            ],
          ),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 12, 4),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // The compact switch keys off the SCREEN width, not
          // this padded box: at a 360px screen the padding would
          // otherwise read ~328 and take the stacked path,
          // growing the header and starving the stage.
          if (MediaQuery.sizeOf(context).width >= 360) {
            return Row(
              children: [
                Expanded(child: titleColumn),
                Flexible(child: entries),
                menu,
              ],
            );
          }
          // Narrow phones: in the Row layout the entries and
          // the menu squeeze the title column until the
          // subtitle wraps to many lines, and the header alone
          // eats the body — at 320px wide inside the app shell
          // the header, controls and focus glass together are
          // taller than the body before any stage is counted,
          // so the focus panel's View action cannot fit above
          // the fold at any stage height (the checkpoint-04
          // failure at the Android acceptance geometry).
          // Stack instead: the title beside the entries
          // column and the menu, the subtitle at full width
          // beneath. Every element is unchanged; only the
          // arrangement below 360px differs.
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: titleText),
                  entriesColumn,
                  menu,
                ],
              ),
              const SizedBox(height: 3),
              subtitleText,
            ],
          );
        },
      ),
    );
  }
}

class _WorldDock extends StatelessWidget {
  const _WorldDock({
    required this.worlds,
    required this.activeWorldId,
    required this.onSelect,
    required this.onCreate,
  });

  final List<_CircleWorld> worlds;
  final String activeWorldId;
  final ValueChanged<_CircleWorld> onSelect;
  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    final label = TextPainter(
      text: TextSpan(
        text: 'Mg\nMg',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w800,
            ),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    // Selected world: 58dp planet, 5dp gap, up to two scaled lines.
    final height = math.max(102.0, 67 + label.height.ceilToDouble());
    label.dispose();
    return SizedBox(
      height: height,
      child: Row(
        children: [
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(
                left: 14,
                right: 6,
              ),
              children: [
                for (final world in worlds)
                  Padding(
                    padding: const EdgeInsets.only(
                      right: 9,
                    ),
                    child: _WorldButton(
                      world: world,
                      selected: world.id == activeWorldId,
                      onTap: () => onSelect(world),
                    ),
                  ),
              ],
            ),
          ),

          // Creating a Circle is a primary action,
          // so it never disappears into horizontal
          // world scrolling.
          Container(
            padding: const EdgeInsets.only(
              left: 4,
              right: 10,
            ),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: colors.outlineVariant.withAlpha(90),
                ),
              ),
            ),
            child: _CreateWorldButton(
              onTap: onCreate,
              colors: colors,
            ),
          ),
        ],
      ),
    );
  }
}

class _WorldButton extends StatelessWidget {
  const _WorldButton({
    required this.world,
    required this.selected,
    required this.onTap,
  });

  final _CircleWorld world;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 260),
        width: selected ? 104 : 92,
        child: Column(
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 260),
              width: selected ? 58 : 48,
              height: selected ? 58 : 48,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: selected
                      ? [
                          Colors.white,
                          colors.secondaryContainer,
                          colors.primary,
                        ]
                      : [
                          colors.surface,
                          colors.primaryContainer,
                        ],
                ),
                border: Border.all(
                  color: selected ? colors.primary : colors.outlineVariant,
                  width: selected ? 2.5 : 1,
                ),
                boxShadow: selected
                    ? [
                        BoxShadow(
                          color: colors.primary.withAlpha(55),
                          blurRadius: 18,
                          spreadRadius: 2,
                        ),
                      ]
                    : null,
              ),
              child: Icon(
                world.icon,
                color: selected ? colors.primary : colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              world.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CreateWorldButton extends StatelessWidget {
  const _CreateWorldButton({
    required this.onTap,
    required this.colors,
  });

  final VoidCallback onTap;
  final ColorScheme colors;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 70,
        child: Column(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: colors.surface.withAlpha(210),
                border: Border.all(
                  color: colors.outlineVariant,
                ),
              ),
              child: const Icon(Icons.add_rounded),
            ),
            const SizedBox(height: 5),
            Text(
              'New',
              style: Theme.of(context).textTheme.labelSmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _OwnerWorld extends StatelessWidget {
  const _OwnerWorld({
    required this.displayName,
    required this.photoFuture,
    required this.worldName,
  });

  final String displayName;
  final Future<List<VisibleProfilePhoto>> photoFuture;
  final String worldName;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return Stack(
      alignment: Alignment.center,
      children: [
        const SizedBox.square(dimension: 88),
        CelestialPortrait(
          diameter: 76,
          isOwner: true,
          child: FutureBuilder<List<VisibleProfilePhoto>>(
            future: photoFuture,
            builder: (context, snapshot) {
              final photos = snapshot.data ?? const <VisibleProfilePhoto>[];

              if (photos.isNotEmpty) {
                return Image.network(
                  photos.first.url.toString(),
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
        Positioned(
          top: 0,
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 8,
              vertical: 3,
            ),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: colors.primary.withAlpha(70),
              ),
            ),
            child: Text(
              'YOU',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w900,
                    letterSpacing: .8,
                  ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _fallback(
    BuildContext context,
  ) {
    final colors = Theme.of(context).colorScheme;

    return ColoredBox(
      color: colors.primaryContainer,
      child: Center(
        child: displayName.trim().isEmpty
            ? Icon(
                Icons.person_rounded,
                color: colors.onPrimaryContainer,
              )
            : Text(
                displayName.characters.first.toUpperCase(),
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w900,
                      color: colors.onPrimaryContainer,
                    ),
              ),
      ),
    );
  }
}

class _FocusedPersonGlass extends StatelessWidget {
  const _FocusedPersonGlass({
    super.key,
    required this.person,
    required this.name,
    required this.basis,
    required this.relationship,
    required this.location,
    required this.isConfirmedConnection,
    required this.onOpen,
    required this.onMessage,
    this.viewActionKey,
  });

  final Map<String, dynamic> person;
  final String name;
  final String basis;
  final String relationship;
  final String location;

  /// The caller-supplied confirmed-connection signal, derived
  /// from the same topology set as the basis line (§1.7). Only a
  /// confirmed connection gets the Message action; a co-member
  /// who is not connected gets View and nothing else — no route
  /// into chat from this panel.
  final bool isConfirmedConnection;
  final VoidCallback onOpen;
  final VoidCallback? onMessage;

  /// Key on the View action itself, so the screen's
  /// measured-scroll formula can clear exactly the glass
  /// height above View's bottom edge (see _reportStageHeight).
  final GlobalKey? viewActionKey;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    final age = person['age'];

    final headline = person['headline']?.toString().trim() ?? '';

    final largeText = MediaQuery.textScalerOf(context).scale(16) > 22;
    // In the side-by-side layout the details column shares the
    // panel with the actions, so the wrapping lines there are
    // bounded: an unbounded relationship style wraps to as many
    // lines as the narrowed column forces, and this panel — a
    // non-flex child of the screen's non-scrollable column —
    // grows until that column overflows (the Android live
    // acceptance failure at checkpoint 04, where the seeded
    // connection's panel carries the Message + View actions).
    // The basis line is the one exception: it is pinned uncut
    // (a long Circle name renders it in full), and for a
    // confirmed connection it is the short fixed 'Connected to
    // you', so bounding the remaining lines and capping the
    // actions width (below) is what bounds this panel. The
    // large-text layout stacks the actions below the details
    // inside the screen's scroll view, so its lines stay
    // unbounded there and keep wrapping in full.
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$name'
          '${age != null ? ', $age' : ''}',
          maxLines: largeText ? null : 2,
          overflow: largeText ? null : TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w800,
              ),
        ),
        Text(
          basis,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
        ),
        if (relationship.isNotEmpty)
          Text(
            relationship,
            maxLines: largeText ? null : 2,
            overflow: largeText ? null : TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
          ),
        if (location.isNotEmpty)
          Text(
            location,
            maxLines: largeText ? null : 1,
            overflow: largeText ? null : TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
          ),
        if (headline.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            headline,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ],
    );
    final view = FilledButton.tonalIcon(
      key: viewActionKey,
      onPressed: onOpen,
      icon: const Icon(
        Icons.arrow_outward_rounded,
        size: 17,
      ),
      label: const Text('View'),
    );
    // Message sits beside View for confirmed connections only
    // (§1.7); it is absent — not disabled — for everyone else.
    // A Wrap, not a Row: at 200% text the two buttons no longer
    // fit on one line inside the panel, and the pair must wrap
    // onto a second line instead of overflowing the glass.
    final actions = isConfirmedConnection
        ? Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonalIcon(
                onPressed: onMessage,
                icon: const Icon(
                  Icons.chat_bubble_outline_rounded,
                  size: 17,
                ),
                label: const Text('Message'),
              ),
              view,
            ],
          )
        : view;

    return Padding(
      padding: const EdgeInsets.fromLTRB(15, 0, 15, 6),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(25),
        child: BackdropFilter(
          filter: ImageFilter.blur(
            sigmaX: 20,
            sigmaY: 20,
          ),
          child: Container(
            padding: const EdgeInsets.fromLTRB(
              17,
              14,
              12,
              14,
            ),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color.alphaBlend(
                    colors.primary.withAlpha(28),
                    colors.surface,
                  ).withAlpha(237),
                  colors.surface.withAlpha(244),
                ],
              ),
              borderRadius: BorderRadius.circular(25),
              border: Border.all(color: colors.primary.withAlpha(69)),
            ),
            child: largeText
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [details, const SizedBox(height: 8), actions],
                  )
                : Row(
                    // Below 360px the details column runs tall
                    // and centering the stacked actions against
                    // it pushes View's tap point down by half
                    // the height difference — at the Android
                    // acceptance geometry (320px in the shell)
                    // that alone puts View below the fold at
                    // any stage height. Top-align the actions
                    // there; the panel's content is unchanged.
                    crossAxisAlignment: MediaQuery.sizeOf(context).width < 360
                        ? CrossAxisAlignment.start
                        : CrossAxisAlignment.center,
                    children: [
                      Expanded(child: details),
                      // The Wrap is a non-flex child of this Row,
                      // so without a cap it is measured at
                      // unbounded width and claims its full
                      // one-line width (Message + View side by
                      // side), starving the details column beside
                      // it. Capped, the pair wraps onto two lines
                      // — the same accommodation the large-text
                      // layout already makes — and the details
                      // keep the panel's remaining width.
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 148),
                        child: actions,
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

/// Non-orbit paths to every person in the active world: step
/// through the full roster, or open the searchable roster. The
/// orbit's render cap must never silently decide who exists.
class _OrbitFocusControls extends StatelessWidget {
  const _OrbitFocusControls({
    super.key,
    required this.totalCount,
    required this.canStep,
    required this.canOpenRoster,
    required this.onPrevious,
    required this.onNext,
    required this.onShowEveryone,
    this.onToggleSceneMotion,
    this.sceneMotionPaused = false,
    this.sceneMotionControlEnabled = true,
  });

  final int totalCount;
  final bool canStep;
  final bool canOpenRoster;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onShowEveryone;

  /// The scene-motion pause, when the scene offers one at all.
  /// Null removes the control entirely (idle orbit off, or
  /// reduced motion); a non-null callback with
  /// [sceneMotionControlEnabled] false renders it visible but
  /// disabled, so the strip never shifts during world travel.
  final VoidCallback? onToggleSceneMotion;
  final bool sceneMotionPaused;
  final bool sceneMotionControlEnabled;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Below 360px the strip's three controls no longer
        // fit on one line and the Wrap drops the Next button
        // to a second row, doubling the strip's height —
        // height the short-stage layout cannot spare at the
        // Android acceptance geometry (320px in the shell).
        // The Everyone chip takes compact horizontal padding
        // there so the strip stays on one row; every control
        // and label is unchanged.
        final compact = MediaQuery.sizeOf(context).width < 360;
        return Row(
          children: [
            Expanded(
              child: Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  IconButton(
                    tooltip: 'Previous person',
                    onPressed: canStep ? onPrevious : null,
                    icon: const Icon(
                      Icons.arrow_back_ios_new_rounded,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: canOpenRoster ? onShowEveryone : null,
                    style: compact
                        ? TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                            ),
                          )
                        : null,
                    icon: const Icon(
                      Icons.people_alt_rounded,
                    ),
                    label: Text(
                      'Everyone · $totalCount',
                    ),
                  ),
                  IconButton(
                    tooltip: 'Next person',
                    onPressed: canStep ? onNext : null,
                    icon: const Icon(
                      Icons.arrow_forward_ios_rounded,
                    ),
                  ),
                ],
              ),
            ),
            if (onToggleSceneMotion != null)
              Padding(
                padding: const EdgeInsets.only(right: 14),
                child: IconButton.filledTonal(
                  tooltip: sceneMotionPaused
                      ? 'Resume scene motion'
                      : 'Pause scene motion',
                  onPressed:
                      sceneMotionControlEnabled ? onToggleSceneMotion : null,
                  icon: Icon(
                    sceneMotionPaused
                        ? Icons.play_arrow_rounded
                        : Icons.pause_rounded,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Searchable roster of everyone in the active world. Lists the
/// FULL roster, not just the orbit's rendered window; choosing a
/// person focuses them in the orbit.
/// The Everyone roster: the grown-up connections list. Two
/// segmented views — "This Circle" (connections + co-members of
/// the world on stage) and "All connections" (confirmed
/// connections only, across worlds) — with the Invitations
/// section above the switcher and "Manage relationships" as the
/// header action. Search filters within the active view.
class _WorldPeopleSheet extends StatefulWidget {
  const _WorldPeopleSheet({
    required this.worldName,
    required this.people,
    required this.allConnections,
    required this.invites,
    required this.connections,
    required this.focusedUid,
    required this.initialAllConnections,
    required this.onViewChanged,
    required this.nameBuilder,
    required this.basisBuilder,
    required this.avatarBuilder,
    required this.onRespondInvite,
    required this.onManage,
    required this.onOpenProfile,
    this.onInvitePeople,
  });

  final String worldName;
  final List<Map<String, dynamic>> people;
  final List<Map<String, dynamic>> allConnections;
  final List<CircleInviteSummary> invites;
  final List<Map<String, dynamic>> connections;
  final String focusedUid;
  final bool initialAllConnections;
  final ValueChanged<bool> onViewChanged;
  final String Function(Map<String, dynamic>) nameBuilder;
  final String Function(Map<String, dynamic>) basisBuilder;
  final Widget Function(Map<String, dynamic>) avatarBuilder;
  final Future<bool> Function(CircleInviteSummary invite, bool accept)
      onRespondInvite;
  final VoidCallback onManage;
  final Future<String?> Function(Map<String, dynamic>) onOpenProfile;
  final VoidCallback? onInvitePeople;

  @override
  State<_WorldPeopleSheet> createState() => _WorldPeopleSheetState();
}

class _WorldPeopleSheetState extends State<_WorldPeopleSheet> {
  String _query = '';
  late bool _allConnections;
  late List<CircleInviteSummary> _invites;
  String? _respondingInviteId;

  @override
  void initState() {
    super.initState();
    _allConnections = widget.initialAllConnections;
    _invites = List<CircleInviteSummary>.of(widget.invites);
  }

  String get _viewName => _allConnections ? 'All connections' : 'This Circle';

  String _inviterName(CircleInviteSummary invite) {
    for (final person in widget.connections) {
      if (person['uid']?.toString() == invite.inviterUid) {
        final name = person['displayName']?.toString().trim() ?? '';
        if (name.isNotEmpty) return name;
      }
    }
    return 'A connection';
  }

  Future<void> _respond(CircleInviteSummary invite, bool accept) async {
    if (_respondingInviteId != null) return;
    setState(() => _respondingInviteId = invite.inviteId);
    try {
      final done = await widget.onRespondInvite(invite, accept);
      if (!mounted) return;
      if (done) {
        // One model, two renderings: the pinned notice re-renders
        // from the reloaded model, and this section drops the row
        // from its own copy in the same act.
        setState(() {
          _invites = _invites
              .where((item) => item.inviteId != invite.inviteId)
              .toList(growable: false);
        });
      }
    } finally {
      if (mounted) setState(() => _respondingInviteId = null);
    }
  }

  String _detail(
    Map<String, dynamic> person, {
    required bool allView,
  }) {
    final relationship = [
      person['relationshipStructure'],
      person['relationshipStatus'],
    ]
        .whereType<String>()
        .where(
          (value) => value.trim().isNotEmpty,
        )
        .join(' • ');

    final location = [
      person['city'],
      person['region'],
    ]
        .whereType<String>()
        .where(
          (value) => value.trim().isNotEmpty,
        )
        .join(', ');

    // Basis first: how this person is in your orbit, before how
    // they describe themselves (attributed to them, exactly as in
    // the focus panel) and where they are. Basis copy is identical
    // in both views: a confirmed connection reads "Connected to
    // you" everywhere; a co-member is named as one in This Circle.
    return [
      allView ? 'Connected to you' : widget.basisBuilder(person),
      relationship.isEmpty ? '' : 'Their relationship style: $relationship',
      location,
    ]
        .where(
          (value) => value.isNotEmpty,
        )
        .join('  •  ');
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    final query = _query.trim().toLowerCase();

    final source = _allConnections ? widget.allConnections : widget.people;

    final visible = source
        .where(
          (person) =>
              query.isEmpty ||
              widget.nameBuilder(person).toLowerCase().contains(query),
        )
        .toList(growable: false);

    return _CircleKeyboardInset(
      child: Material(
        color: colors.surface,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(32),
        ),
        clipBehavior: Clip.antiAlias,
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: .72,
          minChildSize: .48,
          maxChildSize: .92,
          builder: (
            context,
            scrollController,
          ) {
            return CustomScrollView(
              controller: scrollController,
              slivers: [
                SliverList.list(
                  children: [
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.center,
                      child: Container(
                        width: 42,
                        height: 5,
                        decoration: BoxDecoration(
                          color: colors.outlineVariant,
                          borderRadius: BorderRadius.circular(
                            999,
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        22,
                        22,
                        22,
                        12,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Text(
                                  'Everyone in ${widget.worldName}',
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleLarge
                                      ?.copyWith(
                                        fontWeight: FontWeight.w800,
                                      ),
                                ),
                              ),
                              TextButton.icon(
                                onPressed: widget.onManage,
                                icon: const Icon(Icons.tune_rounded),
                                label: const Text('Manage relationships'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'The orbit shows some people at a time, but '
                            'nobody is left out.',
                            style: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                          ),
                        ],
                      ),
                    ),
                    if (_invites.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(22, 4, 22, 4),
                        child: Text(
                          'Invitations',
                          style:
                              Theme.of(context).textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w800,
                                  ),
                        ),
                      ),
                      for (final invite in _invites)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                          child: Card(
                            elevation: 0,
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    "You're invited to join "
                                    '${invite.circleName}',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    '${_inviterName(invite)} invited you',
                                    style:
                                        Theme.of(context).textTheme.bodySmall,
                                  ),
                                  const SizedBox(height: 10),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: OutlinedButton(
                                          onPressed: _respondingInviteId != null
                                              ? null
                                              : () => _respond(invite, false),
                                          child: const Text('Decline'),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: FilledButton(
                                          onPressed: _respondingInviteId != null
                                              ? null
                                              : () => _respond(invite, true),
                                          child: const Text('Accept'),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                    Padding(
                      padding: const EdgeInsets.fromLTRB(22, 8, 22, 0),
                      child: SegmentedButton<bool>(
                        segments: [
                          ButtonSegment<bool>(
                            value: false,
                            label: Text(
                              'This Circle · ${widget.people.length}',
                            ),
                          ),
                          ButtonSegment<bool>(
                            value: true,
                            label: Text(
                              'All connections · '
                              '${widget.allConnections.length}',
                            ),
                          ),
                        ],
                        selected: {_allConnections},
                        onSelectionChanged: (selection) {
                          final all = selection.first;
                          setState(() => _allConnections = all);
                          widget.onViewChanged(all);
                        },
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(22, 14, 22, 12),
                      child: TextField(
                        decoration: const InputDecoration(
                          prefixIcon: Icon(
                            Icons.search_rounded,
                          ),
                          hintText: 'Search people',
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (value) {
                          setState(() {
                            _query = value;
                          });
                        },
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
                      child: Text(
                        'People',
                        style:
                            Theme.of(context).textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w800,
                                ),
                      ),
                    ),
                  ],
                ),
                if (visible.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              query.isNotEmpty
                                  ? 'No one matches in $_viewName'
                                  : _allConnections
                                      ? 'No connections yet.'
                                      : '${widget.worldName} is just you '
                                          'right now.',
                              textAlign: TextAlign.center,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                            ),
                            if (query.isEmpty &&
                                !_allConnections &&
                                widget.onInvitePeople != null) ...[
                              const SizedBox(height: 14),
                              FilledButton.icon(
                                onPressed: widget.onInvitePeople,
                                icon: const Icon(
                                  Icons.person_add_alt_1_rounded,
                                ),
                                label: const Text('Invite people'),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  )
                else
                  SliverList.builder(
                    itemCount: visible.length,
                    itemBuilder: (context, index) {
                      final person = visible[index];
                      final name = widget.nameBuilder(person);
                      final detail = _detail(
                        person,
                        allView: _allConnections,
                      );
                      final uid = person['uid']?.toString() ?? '';
                      final focused =
                          uid.isNotEmpty && uid == widget.focusedUid;

                      return ListTile(
                        leading: SizedBox(
                          width: 40,
                          height: 40,
                          child: ClipOval(
                            child: widget.avatarBuilder(person),
                          ),
                        ),
                        title: Text(name),
                        subtitle: detail.isEmpty
                            ? null
                            : Text(
                                detail,
                              ),
                        trailing: focused && !_allConnections
                            ? const Chip(
                                label: Text(
                                  'Focused',
                                ),
                                visualDensity: VisualDensity.compact,
                              )
                            : null,
                        onTap: () async {
                          if (_allConnections) {
                            final navigator = Navigator.of(context);
                            final result = await widget.onOpenProfile(person);
                            if (!mounted) return;
                            if (result == 'blocked' || result == 'ended') {
                              // The relationship just ended. This
                              // sheet renders snapshot lists, so the
                              // person would otherwise linger here as
                              // "Connected to you" with live Message /
                              // End actions. Dismiss the sheet onto
                              // the My Circle surface, which
                              // _openProfile has already reloaded
                              // without them.
                              navigator.pop();
                            }
                          } else {
                            Navigator.of(context).pop(person);
                          }
                        },
                      );
                    },
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _SpatialLoading extends StatelessWidget {
  const _SpatialLoading();

  @override
  Widget build(BuildContext context) {
    return const Stack(
      children: [
        Positioned.fill(
          child: OrbitNightSky(),
        ),
        Center(
          child: CircularProgressIndicator(),
        ),
      ],
    );
  }
}

class _UniverseError extends StatelessWidget {
  const _UniverseError({
    required this.onRetry,
  });

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: FilledButton.tonal(
        onPressed: onRetry,
        child: const Text('Reload My Circle'),
      ),
    );
  }
}

class _EmptyUniverse extends StatelessWidget {
  const _EmptyUniverse({
    required this.displayName,
    required this.photoFuture,
    required this.onManage,
    required this.onSafety,
    required this.onLearn,
    this.onFindPeople,
    this.onCreateCircle,
    this.worldDock,
    this.invites = const <CircleInviteSummary>[],
    this.inviteConnections = const <Map<String, dynamic>>[],
    this.respondingInviteId,
    this.onRespondInvite,
    this.onShowArchivedCircles,
  });

  final String displayName;
  final Future<List<VisibleProfilePhoto>> photoFuture;
  final VoidCallback onManage;
  final VoidCallback onSafety;
  final VoidCallback onLearn;
  final VoidCallback? onFindPeople;
  final VoidCallback? onCreateCircle;
  final Widget? worldDock;
  final List<CircleInviteSummary> invites;
  final List<Map<String, dynamic>> inviteConnections;
  final String? respondingInviteId;
  final Future<void> Function(CircleInviteSummary invite, bool accept)?
      onRespondInvite;
  final VoidCallback? onShowArchivedCircles;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final colorScheme = Theme.of(context).colorScheme;

    return Stack(
      children: [
        const Positioned.fill(
          child: OrbitNightSky(),
        ),
        SafeArea(
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  // Founder direction + refinement, 2026-12-07:
                  // the labeled Learn and Safety entries sit in
                  // this header too, high-contrast near-white
                  // (the scene theme's onSurface) on the night sky.
                  LearnEntryButton(
                    onPressed: onLearn,
                    foregroundColor: Theme.of(context).colorScheme.onSurface,
                  ),
                  SafetyEntryButton(
                    onPressed: onSafety,
                    foregroundColor: Theme.of(context).colorScheme.onSurface,
                  ),
                ],
              ),
              if (worldDock != null) worldDock!,
              if (invites.isNotEmpty && onRespondInvite != null)
                _CircleInvitationNotice(
                  invites: invites,
                  connections: inviteConnections,
                  respondingInviteId: respondingInviteId,
                  onRespond: onRespondInvite!,
                ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    return SingleChildScrollView(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: constraints.maxHeight,
                        ),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 125,
                                height: 125,
                                child: _OwnerWorld(
                                  displayName: displayName,
                                  photoFuture: photoFuture,
                                  worldName: 'My Circle',
                                ),
                              ),
                              const SizedBox(height: 24),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 34,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      'Your universe is waiting',
                                      textAlign: TextAlign.center,
                                      style: textTheme.headlineSmall?.copyWith(
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      'Your connections will appear here. '
                                      'Find people in Discover to start '
                                      'building your Circle.',
                                      textAlign: TextAlign.center,
                                      style: textTheme.bodyMedium?.copyWith(
                                        color: colorScheme.onSurfaceVariant,
                                        height: 1.4,
                                      ),
                                    ),
                                    const SizedBox(height: 18),
                                    FilledButton.icon(
                                      onPressed: onFindPeople,
                                      icon: const Icon(
                                        Icons.explore_outlined,
                                      ),
                                      label: const Text(
                                        'Find people',
                                      ),
                                    ),
                                    if (worldDock == null) ...[
                                      const SizedBox(height: 12),
                                      OutlinedButton.icon(
                                        onPressed: onCreateCircle,
                                        icon: const Icon(Icons.add),
                                        label: const Text('Create a Circle'),
                                      ),
                                    ],
                                    const SizedBox(height: 12),
                                    OutlinedButton.icon(
                                      onPressed: onManage,
                                      icon: const Icon(Icons.tune),
                                      label: const Text(
                                        'Manage relationships',
                                      ),
                                    ),
                                    if (onShowArchivedCircles != null) ...[
                                      const SizedBox(height: 12),
                                      TextButton.icon(
                                        onPressed: onShowArchivedCircles,
                                        icon: const Icon(
                                          Icons.inventory_2_outlined,
                                        ),
                                        label: const Text(
                                          'Archived Circles',
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
