import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/content/learn_content.dart';
import 'package:polycircle/screens/learn/learn_screen.dart';
import 'package:polycircle/screens/main_shell.dart';
import 'package:polycircle/widgets/learn_entry_button.dart';
import 'package:polycircle/widgets/orbit_night_sky.dart';
import 'package:polycircle/widgets/safety_entry_button.dart';

Future<void> pumpLearn(WidgetTester tester) async {
  // Tall viewport: the Get Help card leads the page and, with its
  // call/text action buttons, runs ~1100px tall before the support
  // card and glossary, so a default 800x600 surface never reaches
  // the glossary.
  tester.view.physicalSize = const Size(800, 2600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    const MaterialApp(
      home: Scaffold(body: LearnScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Learn opens with the Get Help card first, above the glossary',
    (tester) async {
      await pumpLearn(tester);

      expect(find.text(LearnContent.helpCardHeading), findsOneWidget);
      for (final resource in LearnContent.crisisResources) {
        expect(find.text(resource.name), findsOneWidget);
        expect(find.text(resource.contact), findsOneWidget);
      }

      final helpTop =
          tester.getTopLeft(find.text(LearnContent.helpCardHeading)).dy;
      final searchTop = tester
          .getTopLeft(find.byKey(const ValueKey('learn-glossary-search')))
          .dy;
      expect(helpTop < searchTop, isTrue);
    },
  );

  testWidgets(
    'Glossary search filters terms live',
    (tester) async {
      await pumpLearn(tester);

      await tester.enterText(
        find.byKey(const ValueKey('learn-glossary-search')),
        'kitchen table',
      );
      await tester.pumpAndSettle();

      expect(find.text('Kitchen table polyamory'), findsOneWidget);
      expect(find.text('Compersion'), findsNothing);
      expect(find.text('Metamour'), findsNothing);

      await tester.enterText(
        find.byKey(const ValueKey('learn-glossary-search')),
        'zzzz-no-such-term',
      );
      await tester.pumpAndSettle();

      expect(find.text('Kitchen table polyamory'), findsNothing);
      expect(
        find.textContaining('No terms match yet'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Category chips narrow the glossary',
    (tester) async {
      await pumpLearn(tester);

      await tester.tap(find.widgetWithText(ChoiceChip, 'Feelings'));
      await tester.pumpAndSettle();

      expect(find.text('Compersion'), findsOneWidget);
      expect(find.text('New relationship energy (NRE)'), findsOneWidget);
      expect(find.text('Metamour'), findsNothing);
      expect(find.text('Polyamory'), findsNothing);
    },
  );

  testWidgets(
    'A term expands to show its definition and example',
    (tester) async {
      await pumpLearn(tester);

      final metamour = LearnContent.glossary.firstWhere(
        (term) => term.term == 'Metamour',
      );

      await tester.enterText(
        find.byKey(const ValueKey('learn-glossary-search')),
        'metamour',
      );
      await tester.pumpAndSettle();

      expect(find.text('Metamour'), findsOneWidget);
      expect(find.text(metamour.definition), findsNothing);

      await tester.scrollUntilVisible(
        find.text('Metamour'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Metamour'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Metamour'));
      await tester.pumpAndSettle();

      expect(find.text(metamour.definition), findsOneWidget);
      expect(find.text('Example: ${metamour.example}'), findsOneWidget);
    },
  );

  testWidgets(
    'Learning paths and the book shelf render their content',
    (tester) async {
      await pumpLearn(tester);

      final scrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('Working through jealousy'),
        300,
        scrollable: scrollable,
      );
      expect(find.text('Working through jealousy'), findsOneWidget);
      expect(find.text('Jealousy as a smoke detector'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Polysecure'),
        300,
        scrollable: scrollable,
      );
      expect(find.text('Polysecure'), findsOneWidget);
      expect(
        find.text(
          'Read this if… you want to understand attachment styles and '
          'build emotional safety across multiple bonds.',
        ),
        findsOneWidget,
      );
    },
  );

  // SUPERSEDED PIN — recorded honestly, 2026-12-07.
  // The PR #103-era pin asserted Learn had exactly ONE entry point:
  // the icon-only book action in the Profile header, with no Learn
  // entry on any other tab. That pin is superseded by the founder's
  // 2026-12-07 direction after his device test, where he could not
  // find Learn at all: every tab header now carries a LABELED Learn
  // entry (book icon + the word "Learn"), exactly one per header.
  // Discover and My Circle own their headers, so their entries live
  // in those screens' header frames and are pinned in their own
  // tests; this test pins the shell AppBar tabs (Messages, Profile),
  // the four-tab bar, and the no-heart rule. The founder also ruled
  // 2026-12-07 that Learn must NOT be reachable from the Safety
  // Center; that pin lives in test/safety_center_test.dart.
  testWidgets(
    'Main shell keeps four tabs and every AppBar header carries the '
    'labeled Learn entry',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MainShell(
            pageBuilder: (index, onFindPeople) => Center(
              child: Text('Shell page $index'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The bottom bar stays at four destinations: Learn is not a tab.
      expect(find.byType(NavigationDestination), findsNWidgets(4));
      expect(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.text('Learn'),
        ),
        findsNothing,
      );
      // No heart entry anywhere in the shell (founder pick,
      // 2026-12-06: the book stays, the heart goes — and the labeled
      // book now appears in every header instead of Profile only).
      expect(find.byIcon(Icons.favorite_outline), findsNothing);
      expect(find.byTooltip('Get help & learn'), findsNothing);

      // Messages and Profile are the shell-AppBar tabs: each header
      // carries exactly one labeled Learn entry — book icon AND the
      // word "Learn" — and one tap opens Learn as a full-screen route.
      for (final tab in ['Messages', 'Profile']) {
        await tester.tap(find.text(tab).last);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byKey(const ValueKey('learn-entry-button')),
          ),
          findsOneWidget,
          reason: '$tab header must carry exactly one Learn entry',
        );
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byIcon(Icons.menu_book_outlined),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.text('Learn'),
          ),
          findsOneWidget,
        );
        expect(find.byTooltip('Learn'), findsOneWidget);

        // Founder refinement, 2026-12-07: the Safety entry in the
        // same header is labeled too (shield + "Safety"), and BOTH
        // entries are high-contrast white on the night-sky band —
        // never muted purple-on-purple. A safety control that can't
        // be seen is a safety failure (founder's words).
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byKey(const ValueKey('safety-entry-button')),
          ),
          findsOneWidget,
          reason: '$tab header must carry exactly one Safety entry',
        );
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.text('Safety'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byIcon(Icons.shield_outlined),
          ),
          findsOneWidget,
        );
        final learnButton = tester.widget<LearnEntryButton>(
          find.byType(LearnEntryButton),
        );
        final safetyButton = tester.widget<SafetyEntryButton>(
          find.byType(SafetyEntryButton),
        );
        expect(learnButton.foregroundColor, Colors.white);
        expect(safetyButton.foregroundColor, Colors.white);
        const band = OrbitNightSky.baseColor;
        for (final fg in [
          learnButton.foregroundColor!,
          safetyButton.foregroundColor!,
        ]) {
          final ratio = (fg.computeLuminance() + 0.05) /
              (band.computeLuminance() + 0.05);
          expect(ratio, greaterThan(4.5));
        }

        await tester.tap(
          find.byKey(const ValueKey('learn-entry-button')),
        );
        await tester.pumpAndSettle();
        expect(find.text(LearnContent.helpCardHeading), findsOneWidget);

        await tester.pageBack();
        await tester.pumpAndSettle();
      }
    },
  );

  testWidgets(
    'Labeled Learn and Safety entries fit the AppBar headers at 200% '
    'text scale on a small surface',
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
            pageBuilder: (index, onFindPeople) => Center(
              child: Text('Shell page $index'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      for (final tab in ['Messages', 'Profile']) {
        await tester.tap(find.text(tab).last);
        await tester.pumpAndSettle();
        // Both labeled entries stay fully inside the small surface
        // at 200% text scale, with no overflow.
        for (final key in [
          const ValueKey('learn-entry-button'),
          const ValueKey('safety-entry-button'),
        ]) {
          final entry = find.byKey(key);
          expect(entry, findsOneWidget, reason: '$tab $key');
          expect(tester.getRect(entry).right, lessThanOrEqualTo(320));
          expect(tester.getRect(entry).left, greaterThanOrEqualTo(0));
        }
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.text('Learn'),
          ),
          findsOneWidget,
          reason: tab,
        );
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.text('Safety'),
          ),
          findsOneWidget,
          reason: tab,
        );
        expect(tester.takeException(), isNull, reason: tab);
      }
    },
  );

  group('Actionable resources', () {
    test('crisis resources carry the right call and text URIs', () {
      final byName = {
        for (final resource in LearnContent.crisisResources)
          resource.name: resource,
      };

      // 988 takes calls and texts, so it carries two buttons —
      // Call (tel:) and Text (sms:) — never one button labeled
      // "Call or text" that only dials (fixed 2026-11-11).
      final lifeline = byName['988 Suicide & Crisis Lifeline']!;
      expect(
        lifeline.actions.map((action) => action.uri),
        containsAll(['tel:988', 'sms:988']),
      );
      expect(
        lifeline.actions.map((action) => action.label),
        containsAll(['Call', 'Text']),
      );
      expect(
        byName['Crisis Text Line']!.actions.single.uri,
        'sms:741741?body=HOME',
      );
      expect(
        byName['The Trevor Project']!.actions.single.uri,
        'tel:+18664887386',
      );
      expect(
        byName['Trans Lifeline']!.actions.single.uri,
        'tel:+18775658860',
      );

      final hotline = byName['National Domestic Violence Hotline']!;
      expect(
        hotline.actions.map((action) => action.uri),
        containsAll(['tel:+18007997233', 'sms:88788?body=START']),
      );

      // Call BlackLine is call-or-text at one number — the same
      // two-button rule as 988 (fixed 2026-11-11).
      final blackLine = byName['Call BlackLine']!;
      expect(
        blackLine.actions.map((action) => action.uri),
        containsAll(['tel:+18006045841', 'sms:+18006045841']),
      );
      expect(
        blackLine.actions.map((action) => action.label),
        containsAll(['Call', 'Text']),
      );

      // Every crisis resource offers at least one tap-to-act action,
      // and the contact itself always stays visible as text.
      for (final resource in LearnContent.crisisResources) {
        expect(resource.actions, isNotEmpty, reason: resource.name);
        expect(resource.contact, isNotEmpty, reason: resource.name);
      }
    });

    test('books and support entries link out over https', () {
      for (final book in LearnContent.books) {
        expect(book.libraryUrl, startsWith('https://'), reason: book.title);
      }
      // Seven of the eight books resolve in the OverDrive catalog
      // (the three representation additions verified 2026-11-11).
      // The Relationship Escalator book is not carried there
      // (verified 2026-10-27), so its library action points at
      // WorldCat.
      expect(
        LearnContent.books
            .where((book) => book.libraryUrl.contains('overdrive.com'))
            .length,
        7,
      );
      expect(
        LearnContent.books
            .singleWhere(
              (book) => book.title.contains('Relationship Escalator'),
            )
            .libraryUrl,
        startsWith('https://search.worldcat.org/'),
      );

      for (final group in LearnContent.supportGroups) {
        for (final entry in group.entries) {
          expect(entry.url, startsWith('https://'), reason: entry.name);
        }
      }
    });
  });
}
