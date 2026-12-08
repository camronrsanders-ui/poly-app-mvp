import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/circle/my_circle_screen.dart';
import 'package:polycircle/screens/main_shell.dart';
import 'package:polycircle/screens/messages/messages_screen.dart';
import 'package:polycircle/services/circle_membership_service.dart';
import 'package:polycircle/widgets/learn_entry_button.dart';
import 'package:polycircle/widgets/safety_entry_button.dart';

class _TestShellPage extends StatelessWidget {
  const _TestShellPage({
    required this.index,
    required this.onFindPeople,
  });

  final int index;
  final VoidCallback onFindPeople;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Test page $index'),
          if (index == 1) ...[
            const SizedBox(height: 12),
            FilledButton(
              onPressed: onFindPeople,
              child: const Text('Find people'),
            ),
          ],
        ],
      ),
    );
  }
}

class _DiscoverAttempts {
  int count = 0;
}

/// A Discover stand-in whose load behaves like the real screen's: the first
/// initState "load" fails and the failure stays rendered for the life of
/// that State; only a remount (a fresh initState) retries and succeeds.
class _FakeDiscoverPage extends StatefulWidget {
  const _FakeDiscoverPage({required this.attempts});

  final _DiscoverAttempts attempts;

  @override
  State<_FakeDiscoverPage> createState() => _FakeDiscoverPageState();
}

class _FakeDiscoverPageState extends State<_FakeDiscoverPage> {
  late final int _attempt;

  @override
  void initState() {
    super.initState();
    _attempt = ++widget.attempts.count;
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Text(
        _attempt == 1
            ? 'Discover could not load profiles'
            : 'Discover profiles loaded',
      ),
    );
  }
}

Future<void> _pumpShellWithFakeDiscover(
  WidgetTester tester, {
  required _DiscoverAttempts attempts,
  required Map<int, int> buildCounts,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: MainShell(
        pageBuilder: (index, onFindPeople) {
          buildCounts[index] = (buildCounts[index] ?? 0) + 1;
          if (index == 0) {
            return _FakeDiscoverPage(attempts: attempts);
          }
          return _TestShellPage(
            index: index,
            onFindPeople: onFindPeople,
          );
        },
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> pumpShell(
  WidgetTester tester, {
  required Map<int, int> buildCounts,
  MainShellSafetyAction? openSafety,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: MainShell(
        openSafety: openSafety,
        pageBuilder: (index, onFindPeople) {
          buildCounts[index] = (buildCounts[index] ?? 0) + 1;
          return _TestShellPage(
            index: index,
            onFindPeople: onFindPeople,
          );
        },
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> selectTab(
  WidgetTester tester,
  String label,
) async {
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Messages and My Circle load fresh rows on entry and reselect',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var connectionsLoads = 0;
    var messagesLoads = 0;
    var blockedLoads = 0;
    var connectionsName = 'Original connection';
    var messagesName = 'Original chat member';

    await tester.pumpWidget(MaterialApp(
      home: MainShell(pageBuilder: (index, onFindPeople) {
        return switch (index) {
          1 => MyCircleScreen(
              enableIdleOrbit: false,
              uidProvider: () => 'shell-owner',
              onFindPeople: onFindPeople,
              loadConnections: () async {
                connectionsLoads++;
                return [
                  {'uid': 'connection', 'displayName': connectionsName}
                ];
              },
              loadProfile: (_) async => {'displayName': 'Owner'},
              loadSnapshot: () async =>
                  const CircleMembershipSnapshot(circles: [], invites: []),
              loadVisiblePhotos: (_) async => [],
            ),
          2 => MessagesScreen(
              loadConnections: () async {
                messagesLoads++;
                return [
                  {
                    'uid': 'chat-member',
                    'displayName': messagesName,
                    'conversationId': 'test-chat',
                  }
                ];
              },
              loadBlockedUsers: () async {
                blockedLoads++;
                return [];
              },
            ),
          _ => _TestShellPage(index: index, onFindPeople: onFindPeople),
        };
      }),
    ));
    await tester.pumpAndSettle();
    await selectTab(tester, 'Messages');
    expect(find.text('Original chat member'), findsOneWidget);
    await selectTab(tester, 'My Circle');
    expect(find.text('Original connection'), findsWidgets);

    messagesName = 'Refreshed chat member';
    await selectTab(tester, 'Messages');
    expect(find.text('Original chat member'), findsNothing);
    expect(find.text('Refreshed chat member'), findsOneWidget);
    expect(messagesLoads, 2);
    expect(blockedLoads, 2);

    messagesName = 'Reselected chat member';
    await selectTab(tester, 'Messages');
    expect(find.text('Reselected chat member'), findsOneWidget);
    expect(messagesLoads, 3);
    expect(blockedLoads, 3);

    connectionsName = 'Refreshed connection';
    await selectTab(tester, 'My Circle');
    expect(find.text('Original connection'), findsNothing);
    expect(find.text('Refreshed connection'), findsWidgets);
    expect(connectionsLoads, 2);
  });

  testWidgets(
    'Discover starts lazy and keeps immersive navigation',
    (tester) async {
      final builds = <int, int>{};

      await pumpShell(
        tester,
        buildCounts: builds,
      );

      expect(find.text('Test page 0'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('discover-dark-navigation')),
        findsOneWidget,
      );
      expect(builds, <int, int>{0: 1});
    },
  );

  testWidgets(
    'Navigation reaches all four primary destinations',
    (tester) async {
      final builds = <int, int>{};

      await pumpShell(
        tester,
        buildCounts: builds,
      );

      await selectTab(tester, 'My Circle');
      expect(find.text('Test page 1'), findsOneWidget);

      await selectTab(tester, 'Messages');
      expect(find.text('Test page 2'), findsOneWidget);
      expect(find.byTooltip('Safety center'), findsOneWidget);

      await selectTab(tester, 'Profile');
      expect(find.text('Test page 3'), findsOneWidget);
      expect(find.byTooltip('Safety center'), findsOneWidget);
    },
  );

  testWidgets(
    'Tabs rebuild when reselected',
    (tester) async {
      final builds = <int, int>{};

      await pumpShell(
        tester,
        buildCounts: builds,
      );

      const tabs = <String, int>{
        'My Circle': 1,
        'Messages': 2,
        'Profile': 3,
      };

      for (final entry in tabs.entries) {
        await selectTab(tester, entry.key);
        expect(builds[entry.value], 1);

        await selectTab(tester, entry.key);
        expect(builds[entry.value], 2);
      }

      // Discover refreshes on entry and on reselect too. It used to be the
      // one tab that never rebuilt, which froze whatever its first load
      // produced — including a failure — for the whole session.
      await selectTab(tester, 'Discover');
      expect(builds[0], 2);

      await selectTab(tester, 'Discover');
      expect(builds[0], 3);
      expect(
        find.byKey(const ValueKey('discover-dark-navigation')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'My Circle Find people returns to refreshed Discover',
    (tester) async {
      final builds = <int, int>{};

      await pumpShell(
        tester,
        buildCounts: builds,
      );

      await selectTab(tester, 'My Circle');
      expect(find.text('Test page 1'), findsOneWidget);

      await tester.tap(find.text('Find people'));
      await tester.pumpAndSettle();

      expect(find.text('Test page 0'), findsOneWidget);
      expect(builds[0], 2);
      expect(
        find.byKey(const ValueKey('discover-dark-navigation')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Discover retries its load when re-entered after a failed first load',
    (tester) async {
      final attempts = _DiscoverAttempts();
      final builds = <int, int>{};

      await _pumpShellWithFakeDiscover(
        tester,
        attempts: attempts,
        buildCounts: builds,
      );

      // The shell-creation load failed and latched, exactly like a real
      // first-load failure on a fresh account.
      expect(attempts.count, 1);
      expect(find.text('Discover could not load profiles'), findsOneWidget);

      // The reported journey: a "Find people" tap must be a real retry, not
      // a reveal of the latched failure. The stub renders its Find people
      // button on the My Circle page; the real shell hands My Circle
      // the () => _selectTab(0) callback, so this exercises the same
      // path the My Circle button uses.
      await selectTab(tester, 'My Circle');
      await tester.tap(find.text('Find people'));
      await tester.pumpAndSettle();

      expect(attempts.count, 2);
      expect(find.text('Discover profiles loaded'), findsOneWidget);
      expect(find.text('Discover could not load profiles'), findsNothing);

      // Direct tab entry retries too: leave and come back via the nav bar.
      await selectTab(tester, 'My Circle');
      await selectTab(tester, 'Discover');

      expect(attempts.count, 3);
      expect(find.text('Discover profiles loaded'), findsOneWidget);
    },
  );

  testWidgets(
    'Empty My Circle reaches Discover on a compact phone at 200% text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(2),
            ),
            child: child!,
          ),
          home: MainShell(
            pageBuilder: (index, onFindPeople) {
              if (index != 1) return const Text('Discover route');
              return MyCircleScreen(
                uidProvider: () => 'fictional-new-member',
                loadConnections: () async => [],
                loadProfile: (_) async => {'displayName': 'New member'},
                loadSnapshot: () async => const CircleMembershipSnapshot(
                  circles: [],
                  invites: [],
                ),
                loadVisiblePhotos: (_) async => [],
                onFindPeople: onFindPeople,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await selectTab(tester, 'My Circle');
      expect(find.text('Your universe is waiting'), findsOneWidget);

      final findPeople = find.widgetWithText(FilledButton, 'Find people');
      await tester.ensureVisible(findPeople);
      await tester.pumpAndSettle();
      expect(findPeople.hitTestable(), findsOneWidget);
      await tester.tap(findPeople);
      await tester.pumpAndSettle();

      expect(find.text('Discover route'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('discover-dark-navigation')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Empty My Circle header carries the labeled Learn entry and it '
    'opens Learn',
    (tester) async {
      var learnCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: MainShell(
            pageBuilder: (index, onFindPeople) {
              if (index != 1) return Text('Shell page $index');
              return MyCircleScreen(
                enableIdleOrbit: false,
                uidProvider: () => 'shell-owner',
                onFindPeople: onFindPeople,
                loadConnections: () async => [],
                loadProfile: (_) async => {'displayName': 'Owner'},
                loadSnapshot: () async =>
                    const CircleMembershipSnapshot(circles: [], invites: []),
                loadVisiblePhotos: (_) async => [],
                openLearnAction: () async {
                  learnCalls += 1;
                },
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await selectTab(tester, 'My Circle');

      // Founder direction, 2026-12-07: My Circle owns its header, so
      // the labeled Learn entry (book icon + "Learn") lives in that
      // header frame, next to Safety — exactly one entry.
      final entry = find.byKey(const ValueKey('learn-entry-button'));
      expect(entry, findsOneWidget);
      expect(find.byIcon(Icons.menu_book_outlined), findsOneWidget);
      expect(
        find.descendant(of: entry, matching: find.text('Learn')),
        findsOneWidget,
      );

      // The Safety entry beside it is labeled too (shield +
      // "Safety"), and both entries are high-contrast near-white
      // (the dark scene theme's onSurface, 0xFFF8F1FF) on the night
      // sky — founder refinement, 2026-12-07.
      final safetyEntry = find.byKey(const ValueKey('safety-entry-button'));
      expect(safetyEntry, findsOneWidget);
      expect(
        find.descendant(of: safetyEntry, matching: find.text('Safety')),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.shield_outlined), findsOneWidget);
      expect(
        tester
            .widget<LearnEntryButton>(find.byType(LearnEntryButton))
            .foregroundColor,
        const Color(0xFFF8F1FF),
      );
      expect(
        tester
            .widget<SafetyEntryButton>(find.byType(SafetyEntryButton))
            .foregroundColor,
        const Color(0xFFF8F1FF),
      );

      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(learnCalls, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Empty My Circle Learn and Safety entries fit at 200% text on a '
    '320px phone',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(2),
            ),
            child: child!,
          ),
          home: MainShell(
            pageBuilder: (index, onFindPeople) {
              if (index != 1) return const Text('Discover route');
              return MyCircleScreen(
                enableIdleOrbit: false,
                uidProvider: () => 'fictional-new-member',
                loadConnections: () async => [],
                loadProfile: (_) async => {'displayName': 'New member'},
                loadSnapshot: () async => const CircleMembershipSnapshot(
                  circles: [],
                  invites: [],
                ),
                loadVisiblePhotos: (_) async => [],
                onFindPeople: onFindPeople,
                openLearnAction: () async {},
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await selectTab(tester, 'My Circle');

      for (final key in [
        const ValueKey('learn-entry-button'),
        const ValueKey('safety-entry-button'),
      ]) {
        final entry = find.byKey(key);
        expect(entry, findsOneWidget, reason: '$key');
        expect(tester.getRect(entry).right, lessThanOrEqualTo(320));
        expect(tester.getRect(entry).left, greaterThanOrEqualTo(0));
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Safety action is functional from non-immersive app bar',
    (tester) async {
      final builds = <int, int>{};
      var safetyCalls = 0;

      await pumpShell(
        tester,
        buildCounts: builds,
        openSafety: () async {
          safetyCalls += 1;
        },
      );

      await selectTab(tester, 'Messages');
      await tester.tap(find.byTooltip('Safety center'));
      await tester.pumpAndSettle();

      expect(safetyCalls, 1);
      expect(find.text('Test page 2'), findsOneWidget);
    },
  );
  testWidgets(
    'switching tabs removes feedback from the previous destination',
    (tester) async {
      await pumpShell(tester, buildCounts: <int, int>{});
      final context = tester.element(find.byType(MainShell));
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Discover feedback')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Discover feedback'), findsOneWidget);

      await selectTab(tester, 'My Circle');

      expect(find.text('Test page 1'), findsOneWidget);
      expect(find.text('Discover feedback'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'compact navigation does not wrap My Circle on 320px phones',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await pumpShell(tester, buildCounts: <int, int>{});

      expect(find.text('My Circle'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await selectTab(tester, 'My Circle');
      expect(find.text('Test page 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'My Circle wears the dark navigation treatment under its own key',
    (tester) async {
      final builds = <int, int>{};

      await pumpShell(
        tester,
        buildCounts: builds,
      );

      await selectTab(tester, 'My Circle');
      expect(find.text('Test page 1'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('circle-dark-navigation')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('discover-dark-navigation')),
        findsNothing,
      );

      // Messages keeps the plain themed bar: neither dark key.
      await selectTab(tester, 'Messages');
      expect(
        find.byKey(const ValueKey('circle-dark-navigation')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('discover-dark-navigation')),
        findsNothing,
      );

      // Discover keeps its established key.
      await selectTab(tester, 'Discover');
      expect(
        find.byKey(const ValueKey('discover-dark-navigation')),
        findsOneWidget,
      );
    },
  );
}
