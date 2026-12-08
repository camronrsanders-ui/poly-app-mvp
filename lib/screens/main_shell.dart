import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';

import '../config/feature_flags.dart';
import '../services/circle_membership_service.dart';
import '../services/message_state_service.dart';
import '../services/push_notification_router.dart';
import '../services/push_notification_service.dart';
import '../widgets/learn_entry_button.dart';
import '../widgets/orbit_night_sky.dart';
import '../widgets/safety_entry_button.dart';
import 'circle/my_circle_screen.dart';
import 'discover/discover_screen.dart';
import 'learn/learn_screen.dart';
import 'messages/chat_screen.dart';
import 'messages/messages_screen.dart';
import 'profile/past_connections_screen.dart';
import 'profile/self_profile_screen.dart';
import 'safety/safety_center_screen.dart';

typedef MainShellPageBuilder = Widget Function(
  int index,
  VoidCallback onFindPeople,
);

typedef MainShellSafetyAction = Future<void> Function();

typedef MainShellInvitationCountLoader = Future<int> Function();

typedef MainShellPresenceHeartbeat = Future<void> Function();

typedef MainShellPushRouteHandler = void Function(PushNotificationRoute route);

class MainShell extends StatefulWidget {
  const MainShell({
    super.key,
    this.pageBuilder,
    this.openSafety,
    this.loadInvitationCount,
    this.initialRoute,
    this.presenceHeartbeat,
    this.pushService,
    this.onPushRoute,
  });

  final MainShellPageBuilder? pageBuilder;
  final MainShellSafetyAction? openSafety;
  final MainShellInvitationCountLoader? loadInvitationCount;

  /// Push notifications (X7) seams. Production constructs a default
  /// [PushNotificationService]; tests inject one (or leave both seams
  /// null with a page builder, which disables push wiring — an
  /// injected page builder stands in for the whole backend).
  final PushNotificationService? pushService;

  /// Observes each resolved push route instead of navigating (tests).
  final MainShellPushRouteHandler? onPushRoute;

  /// Cycle 4 §4.1 foreground heartbeat seam. Production defaults to
  /// [MessageStateService.touchPresence]; tests inject a counter (or
  /// leave it null with a page builder, which disables heartbeats).
  final MainShellPresenceHeartbeat? presenceHeartbeat;

  /// A route the app was opened with. The removed Connections route
  /// (and any deep link to it) resolves to My Circle — see
  /// [tabIndexForRoute]. Saved tab state from the five-tab shell is
  /// dropped silently: indices are interpreted in the four-tab set.
  final String? initialRoute;

  /// Resolves a route name to a tab index in the four-tab shell.
  /// Connections no longer exists as a destination; its route and
  /// deep links redirect to My Circle (index 1).
  static int tabIndexForRoute(String? route) {
    final normalized = (route ?? '').trim().toLowerCase();
    return switch (normalized) {
      '/connections' || 'connections' || '/connect' || 'connect' => 1,
      '/my-circle' || 'my-circle' || '/circle' || 'circle' => 1,
      '/messages' || 'messages' => 2,
      '/profile' || 'profile' => 3,
      _ => 0,
    };
  }

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> with WidgetsBindingObserver {
  late int _index;
  int _entryRevision = 0;
  int _invitationCount = 0;
  late final List<Widget?> _pages;

  Timer? _presenceTimer;
  bool _appForegrounded = true;

  PushNotificationService? _pushService;
  StreamSubscription<RemoteMessage>? _pushOpenedSubscription;

  static const _titles = [
    'Discover',
    'My Circle',
    'Messages',
    'Profile',
  ];

  /// Heartbeats run in production and when a test injects one. An
  /// injected page builder without a heartbeat stands in for the whole
  /// backend in tests, so Firebase stays out of those trees.
  bool get _heartbeatEnabled =>
      widget.presenceHeartbeat != null || widget.pageBuilder == null;

  /// Push wiring follows the same rule as heartbeats: live in
  /// production (or when a service is injected), absent when an
  /// injected page builder stands in for the backend.
  bool get _pushEnabled =>
      widget.pushService != null || widget.pageBuilder == null;

  @override
  void initState() {
    super.initState();
    _index = MainShell.tabIndexForRoute(widget.initialRoute);
    _pages = List<Widget?>.filled(_titles.length, null, growable: false);
    _pages[_index] = _buildPage(_index);
    _refreshInvitationCount();
    if (_pushEnabled) _initPush();
    if (_heartbeatEnabled) {
      WidgetsBinding.instance.addObserver(this);
      _touchPresence();
      // While the app stays foregrounded, re-stamp once a minute so the
      // backend's five-minute "Active now" window reflects reality. The
      // stamp is server time in a functions-only collection; nothing
      // about it is ever shown to anyone but entitled connections, and
      // only as the binary "Active now" (§4.1).
      _presenceTimer = Timer.periodic(const Duration(minutes: 1), (_) {
        if (_appForegrounded) _touchPresence();
      });
    }
  }

  @override
  void dispose() {
    _presenceTimer?.cancel();
    _pushOpenedSubscription?.cancel();
    if (_heartbeatEnabled) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Push wiring (X7). Startup NEVER prompts for permission: the
  /// token syncs only when the member already granted it (they grant
  /// it from the notifications settings screen), token rotations keep
  /// the server record current, and taps — background or terminated —
  /// resolve through the routing table. Foreground arrivals need no
  /// handling here: the in-app banners already surface these events
  /// while the member is looking at the app, and push complements
  /// them rather than duplicating them.
  void _initPush() {
    final service = widget.pushService ?? PushNotificationService();
    _pushService = service;
    unawaited(service.syncTokenIfPermitted());
    try {
      service.startTokenRefreshSync();
    } catch (_) {
      // Token refresh is additive; startup proceeds without it.
    }
    _pushOpenedSubscription =
        FirebaseMessaging.onMessageOpenedApp.listen(_handlePushMessage);
    unawaited(() async {
      try {
        final initial = await service.initialMessage();
        if (initial != null) _handlePushMessage(initial);
      } catch (_) {
        // A failed initial-message read only means no deep link.
      }
    }());
  }

  void _handlePushMessage(RemoteMessage message) {
    final route = routeForPushData(message.data);
    if (route == null) return;
    final injected = widget.onPushRoute;
    if (injected != null) {
      injected(route);
      return;
    }
    if (!mounted) return;
    _selectTab(route.tabIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (route.openPastConnections) {
        unawaited(openPastConnectionsRoute(context));
      } else if (route.conversationId != null) {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ChatScreen(
              conversationId: route.conversationId!,
              otherUid: route.otherUid ?? '',
              otherDisplayName: route.otherDisplayName ?? 'Member',
            ),
          ),
        );
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appForegrounded = state == AppLifecycleState.resumed;
    if (_appForegrounded) _touchPresence();
  }

  void _touchPresence() {
    unawaited(() async {
      try {
        final injected = widget.presenceHeartbeat;
        if (injected != null) {
          await injected();
        } else {
          await MessageStateService().touchPresence();
        }
      } catch (_) {
        // Presence is best-effort: a failed heartbeat only means this
        // member does not appear active, the absence-of-signal state.
      }
    }());
  }

  Future<void> _refreshInvitationCount() async {
    final injected = widget.loadInvitationCount;
    // Injected page builders stand in for the whole backend in
    // tests; only count invitations there when a loader is given.
    if (injected == null && widget.pageBuilder != null) return;
    try {
      final count = injected != null
          ? await injected()
          : (await CircleMembershipService().listMyCircles()).invites.length;
      if (mounted && count != _invitationCount) {
        setState(() => _invitationCount = count);
      }
    } catch (_) {
      // The badge is a convenience; a failed count never blocks
      // the shell. My Circle itself still shows the invitations.
    }
  }

  Widget _buildPage(int index) {
    final injectedBuilder = widget.pageBuilder;
    if (injectedBuilder != null) {
      return injectedBuilder(
        index,
        () => _selectTab(0),
      );
    }

    return switch (index) {
      0 => const DiscoverScreen(),
      1 => MyCircleScreen(onFindPeople: () => _selectTab(0)),
      2 => const MessagesScreen(),
      3 => const SelfProfileScreen(),
      _ => const SizedBox.shrink(),
    };
  }

  bool _refreshOnEntry(int index) =>
      index == 0 || index == 1 || index == 2 || index == 3;

  /// Re-entering Discover, My Circle, or Messages starts a fresh
  /// request. Replacing a widget of the same type in the IndexedStack
  /// does not rerun its State's initState. Give these entries fresh
  /// keys to retry Discover and avoid reusing relationship lists
  /// after a change — entering My Circle refreshes connections,
  /// invitations, and Circles, so an ended or blocked relationship
  /// never lingers on the people's surface.
  /// Profile keeps its existing state when switching tabs.
  Widget _buildEntryPage(int index) {
    final page = _buildPage(index);
    if (index == 3) {
      return page;
    }
    _entryRevision += 1;
    return KeyedSubtree(
      key: ValueKey<int>(_entryRevision),
      child: page,
    );
  }

  void _selectTab(int value) {
    if (value == _index) {
      if (_refreshOnEntry(value)) {
        setState(() => _pages[value] = _buildEntryPage(value));
      }
      return;
    }

    // A Discover Pass/Connect snackbar belongs to the section that
    // created it. Never carry it over a My Circle or Messages tap
    // target.
    ScaffoldMessenger.maybeOf(context)?.removeCurrentSnackBar();

    setState(() {
      _index = value;

      if (_refreshOnEntry(value)) {
        _pages[value] = _buildEntryPage(value);
      } else {
        _pages[value] ??= _buildPage(value);
      }
    });

    _refreshInvitationCount();
  }

  Future<void> _openSafety() async {
    final injectedAction = widget.openSafety;
    if (injectedAction != null) {
      await injectedAction();
      return;
    }

    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const SafetyCenterScreen(),
      ),
    );
  }

  Future<void> _openLearn() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const LearnPage(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final discoverSelected = _index == 0;
    final ownsItsHeader = discoverSelected || _index == 1;

    return Scaffold(
      backgroundColor: discoverSelected ? const Color(0xFF05030B) : null,
      appBar: ownsItsHeader
          ? null
          : AppBar(
              title: Text(
                _titles[_index],
                overflow: TextOverflow.ellipsis,
              ),
              // The shell's app bars wear the dark sky header band
              // in both themes (Cycle 4 §3, shell scope): the shared
              // OrbitNightSky treatment as the band, light text on
              // its established readability gradient, and plain
              // surface content below it.
              foregroundColor: Colors.white,
              iconTheme: const IconThemeData(color: Colors.white),
              titleTextStyle: Theme.of(context)
                  .textTheme
                  .titleLarge
                  ?.copyWith(color: Colors.white),
              flexibleSpace: const OrbitNightSky(),
              actions: [
                // Founder direction, 2026-12-07: the labeled Learn
                // entry (book icon + "Learn") sits in EVERY tab's
                // header — the icon-only Profile book from PR #103
                // could not be found on the founder's device test.
                // Discover and My Circle own their headers, so they
                // render the same LearnEntryButton in their own
                // header frames; this AppBar covers Messages and
                // Profile. Exactly one entry per header.
                if (FeatureFlags.learnEnabled)
                  LearnEntryButton(
                    onPressed: _openLearn,
                    foregroundColor: Colors.white,
                  ),
                // Founder refinement, 2026-12-07: the Safety entry
                // is labeled and high-contrast too — white on the
                // night-sky band. A safety control that can't be
                // seen is a safety failure (founder's words).
                SafetyEntryButton(
                  onPressed: _openSafety,
                  foregroundColor: Colors.white,
                ),
              ],
            ),
      body: IndexedStack(
        index: _index,
        children: List<Widget>.generate(
          _pages.length,
          (index) => _pages[index] ?? const SizedBox.shrink(),
          growable: false,
        ),
      ),
      bottomNavigationBar: _MainNavigation(
        selectedIndex: _index,
        immersive: discoverSelected || _index == 1,
        invitationCount: _invitationCount,
        onDestinationSelected: _selectTab,
      ),
    );
  }
}

class _MainNavigation extends StatelessWidget {
  const _MainNavigation({
    required this.selectedIndex,
    required this.immersive,
    required this.invitationCount,
    required this.onDestinationSelected,
  });

  final int selectedIndex;
  final bool immersive;
  final int invitationCount;
  final ValueChanged<int> onDestinationSelected;

  @override
  Widget build(BuildContext context) {
    final hasInvitations = invitationCount > 0;
    final destinations = [
      const NavigationDestination(
        icon: Icon(Icons.explore_outlined),
        selectedIcon: Icon(Icons.explore),
        label: 'Discover',
      ),
      NavigationDestination(
        icon: Badge(
          isLabelVisible: hasInvitations,
          label: Text('$invitationCount'),
          child: const Icon(Icons.hub_outlined),
        ),
        selectedIcon: Badge(
          isLabelVisible: hasInvitations,
          label: Text('$invitationCount'),
          child: const Icon(Icons.hub),
        ),
        label: 'My Circle',
        tooltip: hasInvitations
            ? 'My Circle, $invitationCount invitations waiting'
            : 'My Circle',
      ),
      const NavigationDestination(
        icon: Icon(Icons.chat_bubble_outline),
        selectedIcon: Icon(Icons.chat_bubble),
        label: 'Messages',
      ),
      const NavigationDestination(
        icon: Icon(Icons.person_outline),
        selectedIcon: Icon(Icons.person),
        label: 'Profile',
      ),
    ];

    if (!immersive) {
      return NavigationBar(
        // Match the immersive Discover bar's height so the bottom
        // navigation does not shift vertically when switching tabs.
        height: 72,
        selectedIndex: selectedIndex,
        onDestinationSelected: onDestinationSelected,
        destinations: destinations,
      );
    }

    final baseTheme = Theme.of(context);

    return DecoratedBox(
      // Discover keeps its established key; My Circle wears the
      // same dark treatment under its own key.
      key: ValueKey(
        selectedIndex == 1
            ? 'circle-dark-navigation'
            : 'discover-dark-navigation',
      ),
      decoration: const BoxDecoration(
        color: Color(0xFF0A0712),
        border: Border(
          top: BorderSide(color: Color(0xFF2B183E)),
        ),
      ),
      child: Theme(
        data: baseTheme.copyWith(
          navigationBarTheme: NavigationBarThemeData(
            height: 72,
            elevation: 0,
            backgroundColor: const Color(0xFF0A0712),
            surfaceTintColor: Colors.transparent,
            indicatorColor: const Color(0xFF54247E),
            iconTheme: WidgetStateProperty.resolveWith((states) {
              final selected = states.contains(WidgetState.selected);
              return IconThemeData(
                color: selected
                    ? const Color(0xFFF0DFFF)
                    : const Color(0xFF93889F),
                size: selected ? 25 : 23,
              );
            }),
            labelTextStyle: WidgetStateProperty.resolveWith((states) {
              final selected = states.contains(WidgetState.selected);
              return baseTheme.textTheme.labelSmall?.copyWith(
                color: selected
                    ? const Color(0xFFF0DFFF)
                    : const Color(0xFF93889F),
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              );
            }),
          ),
        ),
        child: NavigationBar(
          selectedIndex: selectedIndex,
          onDestinationSelected: onDestinationSelected,
          destinations: destinations,
        ),
      ),
    );
  }
}
