import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/onboarding/onboarding_screen.dart';

Future<void> pumpOnboarding(
  WidgetTester tester, {
  required VoidCallback onComplete,
  OnboardingSaveProfile? saveProfile,
  OnboardingCompleteProfile? completeOnboarding,
}) async {
  tester.view.physicalSize = const Size(1000, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MaterialApp(
      home: OnboardingScreen(
        onComplete: onComplete,
        uidProvider: () => 'member-1',
        saveProfile: saveProfile,
        completeOnboarding: completeOnboarding,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder field(String label) => find.widgetWithText(TextField, label);

Future<void> tapContinue(WidgetTester tester) async {
  await tester.tap(
    find.widgetWithText(FilledButton, 'Continue'),
  );
  await tester.pumpAndSettle();
}

Future<void> tapBack(WidgetTester tester) async {
  await tester.tap(
    find.widgetWithText(TextButton, 'Back'),
  );
  await tester.pumpAndSettle();
}

Future<void> reachStructureStep(WidgetTester tester) async {
  await tapContinue(tester);
  await tapContinue(tester);
}

Future<void> selectStructure(WidgetTester tester, String name) async {
  await tester.tap(find.widgetWithText(ChoiceChip, name));
  await tester.pumpAndSettle();
}

Future<void> reachIntentionsStep(WidgetTester tester) async {
  await reachStructureStep(tester);
  await selectStructure(tester, 'Solo poly');
  await tapContinue(tester);
}

Future<void> reachFinalStep(
  WidgetTester tester, {
  required String name,
  required String age,
}) async {
  await tester.enterText(field('Display name'), name);
  await tester.enterText(field('Age (18+)'), age);
  await reachIntentionsStep(tester);
  await tester.tap(
    find.widgetWithText(FilterChip, 'Friendship'),
  );
  await tester.pumpAndSettle();
  await tapContinue(tester);
}

Future<void> reachVisibilityStep(
  WidgetTester tester, {
  required String name,
  required String age,
}) async {
  await reachFinalStep(
    tester,
    name: name,
    age: age,
  );
  await tapContinue(tester);
}

Future<void> tapEnter(
  WidgetTester tester, {
  bool settle = true,
}) async {
  final button = find.widgetWithText(
    FilledButton,
    'Enter Polycircle',
  );
  await tester.ensureVisible(button);
  await tester.pump();
  await tester.tap(button);
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

void main() {
  const custom = 'Custom / self-described';
  const selfDescription = 'Your relationship structure';

  testWidgets('Custom structure reveals and requires a permitted description', (
    tester,
  ) async {
    await pumpOnboarding(tester, onComplete: () {});
    await reachStructureStep(tester);
    expect(field(selfDescription), findsNothing);

    await selectStructure(tester, custom);
    expect(tester.widget<TextField>(field(selfDescription)).maxLength, 120);
    await tester.enterText(field(selfDescription), '   ');
    await tapContinue(tester);
    expect(find.text('How do you connect?'), findsOneWidget);
    expect(
      find.text('Enter your relationship structure in your own words.'),
      findsOneWidget,
    );
  });

  testWidgets(
    'Custom structure applies the same prefilter as other profile text',
    (tester) async {
      await pumpOnboarding(tester, onComplete: () {});
      await reachStructureStep(tester);
      await selectStructure(tester, custom);
      await tester.enterText(field(selfDescription), 'I will hurt you');
      await tapContinue(tester);
      expect(find.text('How do you connect?'), findsOneWidget);
      expect(find.textContaining('direct threat'), findsOneWidget);
    },
  );

  for (final keepsCustom in [true, false]) {
    testWidgets(
      keepsCustom
          ? 'Custom structure saves trimmed words in the existing field'
          : 'Switching structure hides and does not save the custom draft',
      (tester) async {
        Map<String, dynamic>? saved;
        await pumpOnboarding(
          tester,
          onComplete: () {},
          saveProfile: (_, values) async => saved = values,
          completeOnboarding: (_) async {},
        );
        await tester.enterText(field('Display name'), 'Cam');
        await tester.enterText(field('Age (18+)'), '30');
        await reachStructureStep(tester);
        await selectStructure(tester, custom);
        await tester.enterText(field(selfDescription), '  Poly, no labels  ');

        await tapBack(tester);
        await tapContinue(tester);
        expect(
          tester.widget<TextField>(field(selfDescription)).controller?.text,
          '  Poly, no labels  ',
        );
        if (!keepsCustom) {
          await selectStructure(tester, 'Solo poly');
          expect(field(selfDescription), findsNothing);
        }

        await tapContinue(tester);
        await tester.tap(find.widgetWithText(FilterChip, 'Friendship'));
        await tester.pumpAndSettle();
        await tapContinue(tester);
        await tapContinue(tester);
        await tapEnter(tester);
        expect(
          saved?['relationshipStructure'],
          keepsCustom ? 'Poly, no labels' : 'Solo poly',
        );
        expect(saved?['profileVisibility'], 'hidden');
        expect(saved?['mapVisibility'], 'private');
      },
    );
  }

  testWidgets(
    'Continue and Back preserve typed answers',
    (tester) async {
      await pumpOnboarding(
        tester,
        onComplete: () {},
      );

      await tester.enterText(field('Display name'), 'Cam');
      await tester.enterText(field('Age (18+)'), '30');
      await tapContinue(tester);

      expect(find.text('How do you identify?'), findsOneWidget);

      await tapBack(tester);

      expect(find.text('Start with you'), findsOneWidget);
      expect(
        tester.widget<TextField>(field('Display name')).controller?.text,
        'Cam',
      );
      expect(
        tester.widget<TextField>(field('Age (18+)')).controller?.text,
        '30',
      );
    },
  );

  testWidgets(
    'Final submit requires core onboarding answers',
    (tester) async {
      var saves = 0;

      await pumpOnboarding(
        tester,
        onComplete: () {},
        saveProfile: (uid, values) async {
          saves += 1;
        },
      );

      for (var index = 0; index < 5; index += 1) {
        await tapContinue(tester);
      }
      await tapEnter(tester);

      expect(
        find.textContaining('Please complete your name, age'),
        findsOneWidget,
      );
      expect(saves, 0);
    },
  );

  testWidgets(
    'Under-18 age is blocked before persistence',
    (tester) async {
      var saves = 0;

      await pumpOnboarding(
        tester,
        onComplete: () {},
        saveProfile: (uid, values) async {
          saves += 1;
        },
      );

      await reachVisibilityStep(
        tester,
        name: 'Cam',
        age: '17',
      );
      await tapEnter(tester);

      expect(
        find.text('Polycircle is for adults age 18 and older.'),
        findsOneWidget,
      );
      expect(saves, 0);
    },
  );

  testWidgets(
    'Age above 120 is rejected before persistence',
    (tester) async {
      var saves = 0;

      await pumpOnboarding(
        tester,
        onComplete: () {},
        saveProfile: (uid, values) async {
          saves += 1;
        },
      );

      await reachVisibilityStep(
        tester,
        name: 'Cam',
        age: '121',
      );
      await tapEnter(tester);

      expect(find.text('Please enter a valid age.'), findsOneWidget);
      expect(saves, 0);
    },
  );

  testWidgets(
    'Successful onboarding persists exact profile choices in order',
    (tester) async {
      Map<String, dynamic>? savedValues;
      final calls = <String>[];

      await pumpOnboarding(
        tester,
        onComplete: () {
          calls.add('callback');
        },
        saveProfile: (uid, values) async {
          calls.add('save:$uid');
          savedValues = Map<String, dynamic>.from(values);
        },
        completeOnboarding: (uid) async {
          calls.add('complete:$uid');
        },
      );

      await tester.enterText(field('Display name'), ' Cam ');
      await tester.enterText(field('Age (18+)'), '30');
      await tester.enterText(field('City'), 'Somerville');
      await tester.enterText(field('State / region'), 'MA');
      await tapContinue(tester);

      await tester.enterText(field('Gender identity'), 'Man');
      await tester.enterText(field('Pronouns'), 'he/him');
      await tester.enterText(field('Orientation'), 'Gay');
      await tapContinue(tester);

      await tester.tap(
        find.widgetWithText(ChoiceChip, 'Solo poly'),
      );
      await tester.pumpAndSettle();
      await tapContinue(tester);

      await tester.tap(
        find.widgetWithText(FilterChip, 'Friendship'),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(FilterChip, 'Dating'),
      );
      await tester.pumpAndSettle();
      await tapContinue(tester);

      await tester.enterText(field('About me'), 'Community-minded.');
      await tester.enterText(
        field('What are you looking for?'),
        'Good connections.',
      );
      await tapContinue(tester);

      // The visibility step is pass-through: leaving every control
      // untouched must keep the private defaults.
      expect(find.text('Who can see you?'), findsOneWidget);
      expect(find.text('Hidden'), findsOneWidget);
      expect(find.text('Private'), findsOneWidget);
      final progress = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(progress.value, 1.0);
      await tapEnter(tester);

      expect(calls, <String>[
        'save:member-1',
        'complete:member-1',
        'callback',
      ]);
      expect(savedValues?['displayName'], 'Cam');
      expect(savedValues?['age'], 30);
      expect(savedValues?['city'], 'Somerville');
      expect(savedValues?['region'], 'MA');
      expect(savedValues?['genderIdentity'], 'Man');
      expect(savedValues?['pronouns'], 'he/him');
      expect(savedValues?['orientation'], 'Gay');
      expect(savedValues?['relationshipStructure'], 'Solo poly');
      expect(
        savedValues?['intentionTags'],
        containsAll(<String>['Friendship', 'Dating']),
      );
      expect(savedValues?['bio'], 'Community-minded.');
      expect(savedValues?['lookingForNote'], 'Good connections.');
      expect(savedValues?['distanceRadius'], 20);
      expect(savedValues?['openToConnections'], false);
      expect(savedValues?['profileVisibility'], 'hidden');
      expect(savedValues?['mapVisibility'], 'private');
    },
  );

  testWidgets(
    'Visibility step opt-in choices are saved',
    (tester) async {
      Map<String, dynamic>? savedValues;

      await pumpOnboarding(
        tester,
        onComplete: () {},
        saveProfile: (uid, values) async {
          savedValues = Map<String, dynamic>.from(values);
        },
        completeOnboarding: (uid) async {},
      );

      await reachVisibilityStep(
        tester,
        name: 'Cam',
        age: '30',
      );

      expect(find.text('Who can see you?'), findsOneWidget);

      final dropdowns = tester
          .widgetList<DropdownButtonFormField<String>>(
            find.byType(DropdownButtonFormField<String>),
          )
          .toList();
      expect(dropdowns[0].initialValue, 'hidden');
      expect(dropdowns[1].initialValue, 'private');

      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Public to signed-in members').last);
      await tester.pumpAndSettle();

      await tester.tap(
        find.widgetWithText(SwitchListTile, 'Open to new connections'),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byType(DropdownButtonFormField<String>).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Connections only').last);
      await tester.pumpAndSettle();

      await tapEnter(tester);

      expect(savedValues?['profileVisibility'], 'public');
      expect(savedValues?['openToConnections'], true);
      expect(savedValues?['mapVisibility'], 'matches_only');
    },
  );

  testWidgets(
    'Failed save preserves answers and allows retry',
    (tester) async {
      var attempts = 0;
      var completions = 0;

      await pumpOnboarding(
        tester,
        onComplete: () {
          completions += 1;
        },
        saveProfile: (uid, values) async {
          attempts += 1;
          if (attempts == 1) {
            throw StateError('temporary failure');
          }
        },
        completeOnboarding: (uid) async {},
      );

      await reachFinalStep(
        tester,
        name: 'Cam',
        age: '30',
      );
      await tester.enterText(field('About me'), 'Keep this answer.');
      await tapContinue(tester);
      await tapEnter(tester);

      expect(
        find.textContaining('Your answers are still here'),
        findsOneWidget,
      );
      expect(completions, 0);

      await tapBack(tester);

      expect(
        tester.widget<TextField>(field('About me')).controller?.text,
        'Keep this answer.',
      );

      await tapContinue(tester);
      await tapEnter(tester);

      expect(attempts, 2);
      expect(completions, 1);
    },
  );

  testWidgets(
    'Pending save disables duplicate onboarding submission',
    (tester) async {
      final gate = Completer<void>();
      var saves = 0;

      await pumpOnboarding(
        tester,
        onComplete: () {},
        saveProfile: (uid, values) {
          saves += 1;
          return gate.future;
        },
        completeOnboarding: (uid) async {},
      );

      await reachFinalStep(
        tester,
        name: 'Cam',
        age: '30',
      );
      await tapContinue(tester);
      await tapEnter(
        tester,
        settle: false,
      );

      final saving = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Saving…'),
      );
      expect(saving.onPressed, isNull);
      expect(saves, 1);

      gate.complete();
      await tester.pumpAndSettle();

      expect(saves, 1);
    },
  );
}
