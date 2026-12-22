import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/compliance/compliance_gate_screen.dart';
import 'package:polycircle/services/age_assurance_service.dart';

Future<void> pumpCompliance(
  WidgetTester tester, {
  required Future<void> Function() onSignOut,
  AdultSignalRequester? requestAdultSignal,
  PolicyAcceptanceRecorder? recordPolicyAcceptance,
  BirthDatePicker? birthDatePicker,
  SavedComplianceChecker? checkSavedCompliance,
  VoidCallback? onAccountRefresh,
}) async {
  tester.view.physicalSize = const Size(1000, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MaterialApp(
      home: ComplianceGateScreen(
        onSignOut: onSignOut,
        requestAdultSignal: requestAdultSignal,
        recordPolicyAcceptance: recordPolicyAcceptance,
        birthDatePicker: birthDatePicker,
        checkSavedCompliance: checkSavedCompliance,
        onAccountRefresh: onAccountRefresh,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

DateTime adultBirthDate() {
  final now = DateTime.now();
  return DateTime(now.year - 25, now.month, now.day);
}

DateTime minorBirthDate() {
  final now = DateTime.now();
  return DateTime(now.year - 17, now.month, now.day);
}

Future<DateTime?> pickAdult(
  BuildContext context,
  DateTime? currentBirthDate,
) async {
  return adultBirthDate();
}

Future<AgeAssuranceResult> adultSignal() async {
  return const AgeAssuranceResult(
    decision: AgeAssuranceDecision.adult,
    method: 'play_age_signals',
    platformStatus: 'adult_range',
  );
}

Future<void> recordSucceeds({
  required String ageAssuranceMethod,
  required String ageSignalStatus,
}) async {}

Future<void> tapVisibleText(
  WidgetTester tester,
  String label, {
  bool settle = true,
}) async {
  final finder = find.text(label);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

Future<void> chooseBirthDate(WidgetTester tester) async {
  await tapVisibleText(tester, 'Date of birth');
}

Future<void> acceptPolicies(WidgetTester tester) async {
  await tapVisibleText(
    tester,
    'I am 18+ and accept the Terms of Use',
  );
  await tapVisibleText(
    tester,
    'I accept the Community Guidelines',
  );
}

/// Fills the form as an adult and taps Verify & continue without settling:
/// the screen may legitimately be animating a spinner afterwards.
Future<void> submitAdultForm(WidgetTester tester) async {
  await chooseBirthDate(tester);
  await acceptPolicies(tester);
  await tapVisibleText(
    tester,
    'Verify & continue',
    settle: false,
  );
}

/// Submits successfully and waits past the post-success bound, so the gate is
/// showing its "saved, but slow to refresh" recovery state.
Future<void> reachSlowRecovery(WidgetTester tester) async {
  await submitAdultForm(tester);
  await tester.pump(const Duration(seconds: 11));
}

/// `FilledButton.icon` builds a private subclass, so match by subtype rather
/// than by exact runtime type.
Finder filledButtonWithText(String label) => find.ancestor(
      of: find.text(label),
      matching: find.bySubtype<FilledButton>(),
    );

Finder retryButton() => filledButtonWithText('Retry');

Finder signOutButton() => find.widgetWithText(TextButton, 'Sign out');

void main() {
  testWidgets(
    'Sign out uses the supplied session action',
    (tester) async {
      var calls = 0;

      await pumpCompliance(
        tester,
        onSignOut: () async {
          calls += 1;
        },
      );

      await tapVisibleText(tester, 'Sign out');

      expect(calls, 1);
    },
  );

  testWidgets(
    'Continue requires a date of birth',
    (tester) async {
      await pumpCompliance(
        tester,
        onSignOut: () async {},
      );

      await tapVisibleText(tester, 'Verify & continue');

      expect(
        find.text('Choose your date of birth to continue.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Under-18 date blocks access and offers sign-in return',
    (tester) async {
      var signOutCalls = 0;

      await pumpCompliance(
        tester,
        onSignOut: () async {
          signOutCalls += 1;
        },
        birthDatePicker: (context, currentBirthDate) async {
          return minorBirthDate();
        },
      );

      await chooseBirthDate(tester);
      await tapVisibleText(tester, 'Verify & continue');

      expect(find.text('Adult-only access'), findsOneWidget);
      expect(
        find.text(
          'Polycircle is only available to adults age 18 and older.',
        ),
        findsOneWidget,
      );

      await tapVisibleText(tester, 'Return to sign in');

      expect(signOutCalls, 1);
    },
  );

  testWidgets(
    'Adult date still requires both policy acceptances',
    (tester) async {
      await pumpCompliance(
        tester,
        onSignOut: () async {},
        birthDatePicker: (context, currentBirthDate) async {
          return adultBirthDate();
        },
      );

      await chooseBirthDate(tester);
      await tapVisibleText(tester, 'Verify & continue');

      expect(
        find.text(
          'You must accept both the Terms of Use and Community Guidelines '
          'before creating or sharing content.',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Confirmed adult records exact bounded assurance status',
    (tester) async {
      String? method;
      String? status;

      await pumpCompliance(
        tester,
        onSignOut: () async {},
        birthDatePicker: (context, currentBirthDate) async {
          return adultBirthDate();
        },
        requestAdultSignal: () async {
          return const AgeAssuranceResult(
            decision: AgeAssuranceDecision.adult,
            method: 'play_age_signals',
            platformStatus: 'adult_range',
          );
        },
        recordPolicyAcceptance: ({
          required ageAssuranceMethod,
          required ageSignalStatus,
        }) async {
          method = ageAssuranceMethod;
          status = ageSignalStatus;
        },
      );

      await chooseBirthDate(tester);
      await acceptPolicies(tester);
      await tapVisibleText(
        tester,
        'Verify & continue',
        settle: false,
      );
      await tester.pump();

      expect(method, 'play_age_signals');
      expect(status, 'adult:adult_range');
    },
  );

  testWidgets(
    'Verification-required signal does not record acceptance',
    (tester) async {
      var records = 0;

      await pumpCompliance(
        tester,
        onSignOut: () async {},
        birthDatePicker: (context, currentBirthDate) async {
          return adultBirthDate();
        },
        requestAdultSignal: () async {
          return const AgeAssuranceResult(
            decision: AgeAssuranceDecision.verificationRequired,
            method: 'play_age_signals',
            regulatedRegion: true,
          );
        },
        recordPolicyAcceptance: ({
          required ageAssuranceMethod,
          required ageSignalStatus,
        }) async {
          records += 1;
        },
      );

      await chooseBirthDate(tester);
      await acceptPolicies(tester);
      await tapVisibleText(tester, 'Verify & continue');

      expect(records, 0);
      expect(
        find.textContaining('requires age verification'),
        findsOneWidget,
      );
    },
  );

  group('after the server accepts the confirmation', () {
    testWidgets(
      'waits a bounded time for the account stream, then offers Retry and '
      'an enabled Sign out instead of an endless spinner',
      (tester) async {
        var signOutCalls = 0;

        await pumpCompliance(
          tester,
          onSignOut: () async {
            signOutCalls += 1;
          },
          birthDatePicker: pickAdult,
          requestAdultSignal: adultSignal,
          recordPolicyAcceptance: recordSucceeds,
        );

        await submitAdultForm(tester);

        // Inside the bound the gate stays guarded and says it is working.
        await tester.pump(const Duration(seconds: 9));
        expect(filledButtonWithText('Checking…'), findsOneWidget);
        expect(retryButton(), findsNothing);
        // Sign out is available even while waiting.
        expect(tester.widget<TextButton>(signOutButton()).onPressed, isNotNull);

        // Past the bound the member gets an honest way forward.
        await tester.pump(const Duration(seconds: 2));
        expect(
          find.textContaining('taking longer than expected'),
          findsOneWidget,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(tester.widget<FilledButton>(retryButton()).onPressed, isNotNull);
        expect(tester.widget<TextButton>(signOutButton()).onPressed, isNotNull);

        await tester.tap(signOutButton());
        await tester.pump();
        expect(signOutCalls, 1);
      },
    );

    testWidgets(
      'Retry reads the saved account and hands over to the account gate '
      'without resubmitting',
      (tester) async {
        var records = 0;
        var checks = 0;
        var refreshes = 0;

        await pumpCompliance(
          tester,
          onSignOut: () async {},
          birthDatePicker: pickAdult,
          requestAdultSignal: adultSignal,
          recordPolicyAcceptance: ({
            required ageAssuranceMethod,
            required ageSignalStatus,
          }) async {
            records += 1;
          },
          checkSavedCompliance: () async {
            checks += 1;
            return true;
          },
          onAccountRefresh: () {
            refreshes += 1;
          },
        );

        await reachSlowRecovery(tester);
        await tester.tap(retryButton());
        await tester.pump();

        expect(checks, 1);
        expect(refreshes, 1);
        expect(records, 1);
        // The gate never opens the app itself: it stays guarded while the
        // account gate re-reads the account...
        expect(filledButtonWithText('Checking…'), findsOneWidget);

        // ...and that wait is bounded too, if the account gate never advances.
        await tester.pump(const Duration(seconds: 11));
        expect(retryButton(), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
      },
    );

    testWidgets(
      'Retry that finds no saved confirmation keeps the member guarded '
      'with an honest next action',
      (tester) async {
        var records = 0;
        var refreshes = 0;

        await pumpCompliance(
          tester,
          onSignOut: () async {},
          birthDatePicker: pickAdult,
          requestAdultSignal: adultSignal,
          recordPolicyAcceptance: ({
            required ageAssuranceMethod,
            required ageSignalStatus,
          }) async {
            records += 1;
          },
          checkSavedCompliance: () async => false,
          onAccountRefresh: () {
            refreshes += 1;
          },
        );

        await reachSlowRecovery(tester);
        await tester.tap(retryButton());
        await tester.pump();

        expect(
          find.text('We could not find your confirmation yet'),
          findsOneWidget,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(tester.widget<FilledButton>(retryButton()).onPressed, isNotNull);
        expect(refreshes, 0);
        // Nothing was resubmitted behind the member's back.
        expect(records, 1);

        // Only after a check that found nothing may the member confirm again;
        // the form comes back usable.
        await tester.tap(find.text('Confirm again'));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<FilledButton>(
                filledButtonWithText('Verify & continue'),
              )
              .onPressed,
          isNotNull,
        );
        expect(records, 1);
      },
    );

    testWidgets(
      'Retry that cannot reach the server stays guarded and never offers '
      'a blind resubmit',
      (tester) async {
        await pumpCompliance(
          tester,
          onSignOut: () async {},
          birthDatePicker: pickAdult,
          requestAdultSignal: adultSignal,
          recordPolicyAcceptance: recordSucceeds,
          checkSavedCompliance: () async {
            throw StateError('offline');
          },
        );

        await reachSlowRecovery(tester);
        await tester.tap(retryButton());
        await tester.pump();

        expect(find.text('We could not check right now'), findsOneWidget);
        expect(find.text('Confirm again'), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(tester.widget<FilledButton>(retryButton()).onPressed, isNotNull);
      },
    );

    testWidgets(
      'repeated Retry taps start only one status check',
      (tester) async {
        final check = Completer<bool>();
        var checks = 0;

        await pumpCompliance(
          tester,
          onSignOut: () async {},
          birthDatePicker: pickAdult,
          requestAdultSignal: adultSignal,
          recordPolicyAcceptance: recordSucceeds,
          checkSavedCompliance: () {
            checks += 1;
            return check.future;
          },
        );

        await reachSlowRecovery(tester);
        await tester.tap(retryButton());
        await tester.tap(retryButton(), warnIfMissed: false);
        await tester.pump();

        expect(checks, 1);

        check.complete(false);
        await tester.pump();
        expect(
          find.text('We could not find your confirmation yet'),
          findsOneWidget,
        );
      },
    );
  });

  group('when the acceptance call does not answer', () {
    testWidgets(
      'a timeout checks the saved account instead of claiming nothing '
      'was stored',
      (tester) async {
        final never = Completer<void>();
        var checks = 0;

        await pumpCompliance(
          tester,
          onSignOut: () async {},
          birthDatePicker: pickAdult,
          requestAdultSignal: adultSignal,
          recordPolicyAcceptance: ({
            required ageAssuranceMethod,
            required ageSignalStatus,
          }) {
            return never.future;
          },
          checkSavedCompliance: () async {
            checks += 1;
            return false;
          },
        );

        await submitAdultForm(tester);

        await tester.pump(const Duration(seconds: 19));
        expect(filledButtonWithText('Checking…'), findsOneWidget);
        expect(checks, 0);

        await tester.pump(const Duration(seconds: 2));
        await tester.pump();

        expect(checks, 1);
        expect(
          find.textContaining('We could not save your age and policy'),
          findsNothing,
        );
        expect(
          find.text('We could not find your confirmation yet'),
          findsOneWidget,
        );
        expect(tester.widget<TextButton>(signOutButton()).onPressed, isNotNull);

        // A late answer to the abandoned call is ignored.
        never.complete();
        await tester.pump();
        expect(
          find.text('We could not find your confirmation yet'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'a timeout whose acceptance did land hands over to the account gate',
      (tester) async {
        final never = Completer<void>();
        var refreshes = 0;

        await pumpCompliance(
          tester,
          onSignOut: () async {},
          birthDatePicker: pickAdult,
          requestAdultSignal: adultSignal,
          recordPolicyAcceptance: ({
            required ageAssuranceMethod,
            required ageSignalStatus,
          }) {
            return never.future;
          },
          checkSavedCompliance: () async => true,
          onAccountRefresh: () {
            refreshes += 1;
          },
        );

        await submitAdultForm(tester);
        await tester.pump(const Duration(seconds: 21));
        await tester.pump();

        expect(refreshes, 1);
        never.complete();
        await tester.pump();
      },
    );

    testWidgets(
      'a transport failure is treated as an unknown outcome, not a refusal',
      (tester) async {
        var checks = 0;

        await pumpCompliance(
          tester,
          onSignOut: () async {},
          birthDatePicker: pickAdult,
          requestAdultSignal: adultSignal,
          recordPolicyAcceptance: ({
            required ageAssuranceMethod,
            required ageSignalStatus,
          }) async {
            throw FirebaseFunctionsException(
              message: 'connection dropped',
              code: 'unavailable',
            );
          },
          checkSavedCompliance: () async {
            checks += 1;
            return false;
          },
        );

        await submitAdultForm(tester);
        await tester.pump();

        expect(checks, 1);
        expect(
          find.textContaining('We could not save your age and policy'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'a definite server refusal keeps the existing failure copy and form',
      (tester) async {
        var checks = 0;

        await pumpCompliance(
          tester,
          onSignOut: () async {},
          birthDatePicker: pickAdult,
          requestAdultSignal: adultSignal,
          recordPolicyAcceptance: ({
            required ageAssuranceMethod,
            required ageSignalStatus,
          }) async {
            throw FirebaseFunctionsException(
              message: 'not allowed',
              code: 'permission-denied',
            );
          },
          checkSavedCompliance: () async {
            checks += 1;
            return false;
          },
        );

        await submitAdultForm(tester);
        await tester.pump();

        expect(
          find.textContaining('We could not save your age and policy'),
          findsOneWidget,
        );
        expect(checks, 0);
        expect(
          tester
              .widget<FilledButton>(
                filledButtonWithText('Verify & continue'),
              )
              .onPressed,
          isNotNull,
        );
      },
    );

    test('only definite refusals are classified as such', () {
      expect(
        isDefiniteAcceptanceRejection(
          FirebaseFunctionsException(message: 'x', code: 'permission-denied'),
        ),
        isTrue,
      );
      expect(
        isDefiniteAcceptanceRejection(
          FirebaseFunctionsException(message: 'x', code: 'invalid-argument'),
        ),
        isTrue,
      );
      expect(isDefiniteAcceptanceRejection(ArgumentError('bad')), isTrue);
      expect(
        isDefiniteAcceptanceRejection(
          FirebaseFunctionsException(message: 'x', code: 'deadline-exceeded'),
        ),
        isFalse,
      );
      expect(
        isDefiniteAcceptanceRejection(
          FirebaseFunctionsException(message: 'x', code: 'unavailable'),
        ),
        isFalse,
      );
      expect(
        isDefiniteAcceptanceRejection(TimeoutException('slow')),
        isFalse,
      );
      expect(isDefiniteAcceptanceRejection(StateError('odd')), isFalse);
    });
  });

  group('age signal', () {
    testWidgets(
      'a native call that never answers returns to a usable guarded form',
      (tester) async {
        final never = Completer<AgeAssuranceResult>();
        var records = 0;

        await pumpCompliance(
          tester,
          onSignOut: () async {},
          birthDatePicker: pickAdult,
          requestAdultSignal: () => never.future,
          recordPolicyAcceptance: ({
            required ageAssuranceMethod,
            required ageSignalStatus,
          }) async {
            records += 1;
          },
        );

        await submitAdultForm(tester);

        // The bound is generous: the platform may be showing a consent sheet.
        await tester.pump(const Duration(seconds: 89));
        expect(filledButtonWithText('Checking…'), findsOneWidget);

        await tester.pump(const Duration(seconds: 2));
        expect(
          find.text(
            'The age check is taking too long to respond. Please try again.',
          ),
          findsOneWidget,
        );
        // A missing signal is never downgraded to self-attestation.
        expect(records, 0);
        expect(
          tester
              .widget<FilledButton>(
                filledButtonWithText('Verify & continue'),
              )
              .onPressed,
          isNotNull,
        );
        expect(tester.widget<TextButton>(signOutButton()).onPressed, isNotNull);
      },
    );

    testWidgets(
      'a minor signal stays blocked and records nothing',
      (tester) async {
        var records = 0;

        await pumpCompliance(
          tester,
          onSignOut: () async {},
          birthDatePicker: pickAdult,
          requestAdultSignal: () async {
            return const AgeAssuranceResult(
              decision: AgeAssuranceDecision.minor,
              method: 'play_age_signals',
            );
          },
          recordPolicyAcceptance: ({
            required ageAssuranceMethod,
            required ageSignalStatus,
          }) async {
            records += 1;
          },
        );

        await submitAdultForm(tester);
        await tester.pumpAndSettle();

        expect(find.text('Adult-only access'), findsOneWidget);
        expect(find.textContaining('under 18'), findsOneWidget);
        expect(records, 0);
        expect(
          tester
              .widget<FilledButton>(
                filledButtonWithText('Verify & continue'),
              )
              .onPressed,
          isNull,
        );
      },
    );

    testWidgets(
      'a regulated-region signal that is not an adult confirmation stays '
      'blocked from self-attestation',
      (tester) async {
        var records = 0;

        await pumpCompliance(
          tester,
          onSignOut: () async {},
          birthDatePicker: pickAdult,
          requestAdultSignal: () async {
            return const AgeAssuranceResult(
              decision: AgeAssuranceDecision.notShared,
              method: 'apple_declared_age_range',
              regulatedRegion: true,
            );
          },
          recordPolicyAcceptance: ({
            required ageAssuranceMethod,
            required ageSignalStatus,
          }) async {
            records += 1;
          },
        );

        await submitAdultForm(tester);
        await tester.pumpAndSettle();

        expect(
          find.textContaining('Age assurance is required'),
          findsOneWidget,
        );
        expect(records, 0);
      },
    );
  });

  group('overlapping work and sign-out', () {
    testWidgets(
      'a duplicate tap does not start a second submission',
      (tester) async {
        final release = Completer<void>();
        var records = 0;

        await pumpCompliance(
          tester,
          onSignOut: () async {},
          birthDatePicker: pickAdult,
          requestAdultSignal: adultSignal,
          recordPolicyAcceptance: ({
            required ageAssuranceMethod,
            required ageSignalStatus,
          }) {
            records += 1;
            return release.future;
          },
        );

        await chooseBirthDate(tester);
        await acceptPolicies(tester);
        final verify = filledButtonWithText('Verify & continue');
        await tester.ensureVisible(verify);
        await tester.pumpAndSettle();
        await tester.tap(verify);
        await tester.tap(verify, warnIfMissed: false);
        await tester.pump();

        expect(records, 1);

        release.complete();
        await tester.pump();
      },
    );

    testWidgets(
      'signing out during submission ends it: a late success cannot open '
      'recovery or hand over',
      (tester) async {
        final release = Completer<void>();
        var signOutCalls = 0;
        var checks = 0;
        var refreshes = 0;

        await pumpCompliance(
          tester,
          onSignOut: () async {
            signOutCalls += 1;
          },
          birthDatePicker: pickAdult,
          requestAdultSignal: adultSignal,
          recordPolicyAcceptance: ({
            required ageAssuranceMethod,
            required ageSignalStatus,
          }) {
            return release.future;
          },
          checkSavedCompliance: () async {
            checks += 1;
            return true;
          },
          onAccountRefresh: () {
            refreshes += 1;
          },
        );

        await submitAdultForm(tester);
        expect(tester.widget<TextButton>(signOutButton()).onPressed, isNotNull);

        await tester.tap(signOutButton());
        await tester.pump();
        expect(signOutCalls, 1);

        // The screen is usable again, not stuck on the ended session's work.
        expect(
          filledButtonWithText('Verify & continue'),
          findsOneWidget,
        );

        // The ended session's answer arrives late and changes nothing.
        release.complete();
        await tester.pump();
        await tester.pump(const Duration(seconds: 30));

        expect(
          filledButtonWithText('Verify & continue'),
          findsOneWidget,
        );
        expect(retryButton(), findsNothing);
        expect(checks, 0);
        expect(refreshes, 0);
      },
    );

    testWidgets(
      'signing out while waiting for the account cancels the wait',
      (tester) async {
        var refreshes = 0;

        await pumpCompliance(
          tester,
          onSignOut: () async {},
          birthDatePicker: pickAdult,
          requestAdultSignal: adultSignal,
          recordPolicyAcceptance: recordSucceeds,
          onAccountRefresh: () {
            refreshes += 1;
          },
        );

        await submitAdultForm(tester);
        await tester.pump(const Duration(seconds: 5));

        await tester.tap(signOutButton());
        await tester.pump();
        await tester.pump(const Duration(seconds: 30));

        expect(
          filledButtonWithText('Verify & continue'),
          findsOneWidget,
        );
        expect(
          find.textContaining('taking longer than expected'),
          findsNothing,
        );
        expect(retryButton(), findsNothing);
        expect(refreshes, 0);
      },
    );
  });

  group('sign-out is final for the attempts in flight', () {
    testWidgets(
      'a Retry check that answers after sign-out requests no refresh',
      (tester) async {
        final check = Completer<bool>();
        var checks = 0;
        var refreshes = 0;

        await pumpCompliance(
          tester,
          onSignOut: () async {},
          birthDatePicker: pickAdult,
          requestAdultSignal: adultSignal,
          recordPolicyAcceptance: recordSucceeds,
          checkSavedCompliance: () {
            checks += 1;
            return check.future;
          },
          onAccountRefresh: () {
            refreshes += 1;
          },
        );

        await reachSlowRecovery(tester);
        await tester.tap(retryButton());
        await tester.pump();
        expect(checks, 1);

        await tester.tap(find.widgetWithText(TextButton, 'Sign out'));
        await tester.pump();

        check.complete(true);
        await tester.pump();
        await tester.pump(const Duration(seconds: 30));

        expect(refreshes, 0);
        expect(
          find.textContaining('taking longer than expected'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'an age signal that arrives during sign-out starts no acceptance, and '
      'sign-out runs once under repeated taps',
      (tester) async {
        final signal = Completer<AgeAssuranceResult>();
        final exit = Completer<void>();
        var records = 0;
        var signOutCalls = 0;

        await pumpCompliance(
          tester,
          onSignOut: () {
            signOutCalls += 1;
            return exit.future;
          },
          birthDatePicker: pickAdult,
          requestAdultSignal: () => signal.future,
          recordPolicyAcceptance: ({
            required ageAssuranceMethod,
            required ageSignalStatus,
          }) async {
            records += 1;
          },
        );

        await submitAdultForm(tester);
        await tester.tap(find.widgetWithText(TextButton, 'Sign out'));
        await tester.pump();
        await tester.tap(
          find.widgetWithText(TextButton, 'Sign out'),
          warnIfMissed: false,
        );
        await tester.pump();

        signal.complete(
          const AgeAssuranceResult(
            decision: AgeAssuranceDecision.adult,
            method: 'play_age_signals',
            platformStatus: 'adult_range',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 30));

        expect(records, 0);
        expect(signOutCalls, 1);

        exit.complete();
        await tester.pump();
        expect(
          find.textContaining('We could not finish signing out'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'a sign-out that hangs ends in an actionable message, never a spinner, '
      'and a deliberate second attempt is allowed',
      (tester) async {
        final first = Completer<void>();
        final second = Completer<void>();
        var attempts = 0;

        await pumpCompliance(
          tester,
          onSignOut: () {
            attempts += 1;
            return attempts == 1 ? first.future : second.future;
          },
        );

        await tester.tap(find.widgetWithText(TextButton, 'Sign out'));
        await tester.pump(const Duration(seconds: 14));
        expect(
          find.textContaining('We could not finish signing out'),
          findsNothing,
        );

        await tester.pump(const Duration(seconds: 2));
        expect(
          find.textContaining('We could not finish signing out'),
          findsOneWidget,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, 'Sign out'))
              .onPressed,
          isNotNull,
        );

        await tester.tap(find.widgetWithText(TextButton, 'Sign out'));
        await tester.pump();
        expect(attempts, 2);

        second.complete();
        await tester.pump();
        expect(
          find.textContaining('We could not finish signing out'),
          findsNothing,
        );

        // The abandoned attempt finishing now cannot write its outcome.
        first.complete();
        await tester.pump();
        expect(
          find.textContaining('We could not finish signing out'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'a rejected sign-out is never presented as success',
      (tester) async {
        var attempts = 0;

        await pumpCompliance(
          tester,
          onSignOut: () async {
            attempts += 1;
            throw StateError('offline');
          },
        );

        await tester.tap(find.widgetWithText(TextButton, 'Sign out'));
        await tester.pump();

        expect(
          find.textContaining('We could not finish signing out'),
          findsOneWidget,
        );
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, 'Sign out'))
              .onPressed,
          isNotNull,
        );

        await tester.tap(find.widgetWithText(TextButton, 'Sign out'));
        await tester.pump();
        expect(attempts, 2);
      },
    );
  });
}
