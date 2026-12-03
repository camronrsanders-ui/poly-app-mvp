import 'package:flutter/material.dart';

import '../config/feature_flags.dart';
import 'circle/my_circle_screen.dart';
import 'connections/connections_screen.dart';
import 'discover/discover_screen.dart';
import 'learn/learn_screen.dart';
import 'messages/messages_screen.dart';
import 'profile/self_profile_screen.dart';
import 'safety/safety_center_screen.dart';

typedef MainShellPageBuilder = Widget Function(
  int index,
  VoidCallback onFindPeople,
);

typedef MainShellSafetyAction = Future<void> Function();

class MainShell extends StatefulWidget {
  const MainShell({
    super.key,
    this.pageBuilder,
    this.openSafety,
  });

  final MainShellPageBuilder? pageBuilder;
  final MainShellSafetyAction? openSafety;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _index = 0;
  int _discoverEntries = 0;
  late final List<Widget?> _pages;

  static const _titles = [
    'Discover',
    'Connections',
    'Circle',
    'Messages',
    'Profile',
  ];

  @override
  void initState() {
    super.initState();
    _pages = List<Widget?>.filled(_titles.length, null, growable: false);
    _pages[0] = _buildPage(0);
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
      1 => ConnectionsScreen(onFindPeople: () => _selectTab(0)),
      2 => MyCircleScreen(onFindPeople: () => _selectTab(0)),
      3 => const MessagesScreen(),
      4 => const SelfProfileScreen(),
      _ => const SizedBox.shrink(),
    };
  }

  bool _refreshOnEntry(int index) =>
      index == 0 || index == 1 || index == 2 || index == 3 || index == 4;

  /// Builds the page stored for [index] when its tab is (re-)entered.
  ///
  /// Discover runs its location and candidate load exactly once, from
  /// initState, and latches the outcome: a failed first load stays on screen
  /// until the page is remounted, and Discover has no reload of its own.
  /// A same-type widget swap cannot fix that — Flutter keeps the existing
  /// State, so initState never re-runs. Keying each Discover entry forces a
  /// remount, which re-runs the initialization and clears a latched
  /// first-load failure. Every other tab keeps the plain rebuild it has
  /// always had.
  Widget _buildEntryPage(int index) {
    final page = _buildPage(index);
    if (index != 0) {
      return page;
    }
    _discoverEntries += 1;
    return KeyedSubtree(
      key: ValueKey<int>(_discoverEntries),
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

    // A Discover Pass/Connect snackbar belongs to the section that created
    // it. Never carry it over a Circle, Connections or Messages tap target.
    ScaffoldMessenger.maybeOf(context)?.removeCurrentSnackBar();

    setState(() {
      _index = value;

      // Connections and Messages reflect security-sensitive relationship state.
      // Rebuild them whenever the user enters the tab so an ended/blocked
      // connection cannot remain visible from an IndexedStack cache after the
      // trusted backend has already revoked access. Discover is rebuilt the
      // same way so entering it retries a first load that failed when the
      // shell was created.
      if (_refreshOnEntry(value)) {
        _pages[value] = _buildEntryPage(value);
      } else {
        _pages[value] ??= _buildPage(value);
      }
    });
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
    final ownsItsHeader = discoverSelected || _index == 1 || _index == 2;

    return Scaffold(
      backgroundColor: discoverSelected ? const Color(0xFF05030B) : null,
      appBar: ownsItsHeader
          ? null
          : AppBar(
              title: Text(_titles[_index]),
              actions: [
                if (_index == 4 && FeatureFlags.learnEnabled)
                  IconButton(
                    tooltip: 'Learn',
                    icon: const Icon(Icons.menu_book_outlined),
                    onPressed: _openLearn,
                  ),
                if (FeatureFlags.learnEnabled)
                  IconButton(
                    tooltip: 'Get help & learn',
                    icon: const Icon(Icons.favorite_outline),
                    onPressed: _openLearn,
                  ),
                IconButton(
                  tooltip: 'Safety center',
                  icon: const Icon(Icons.shield_outlined),
                  onPressed: _openSafety,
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
        immersive: discoverSelected,
        onDestinationSelected: _selectTab,
      ),
    );
  }
}

class _MainNavigation extends StatelessWidget {
  const _MainNavigation({
    required this.selectedIndex,
    required this.immersive,
    required this.onDestinationSelected,
  });

  final int selectedIndex;
  final bool immersive;
  final ValueChanged<int> onDestinationSelected;

  @override
  Widget build(BuildContext context) {
    const destinations = [
      NavigationDestination(
        icon: Icon(Icons.explore_outlined),
        selectedIcon: Icon(Icons.explore),
        label: 'Discover',
      ),
      // Preserve the full destination name in its tooltip and page header,
      // but avoid wrapping a 11-character tab label on compact phones.
      NavigationDestination(
        icon: Icon(Icons.people_alt_outlined),
        selectedIcon: Icon(Icons.people_alt),
        label: 'Connect',
        tooltip: 'Connections',
      ),
      NavigationDestination(
        icon: Icon(Icons.hub_outlined),
        selectedIcon: Icon(Icons.hub),
        label: 'Circle',
      ),
      NavigationDestination(
        icon: Icon(Icons.chat_bubble_outline),
        selectedIcon: Icon(Icons.chat_bubble),
        label: 'Messages',
      ),
      NavigationDestination(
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
      key: const ValueKey('discover-dark-navigation'),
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
