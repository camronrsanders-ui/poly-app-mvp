// Drives the real session gate (parent) together with the adult-access gate.
//
// The adult-gate screen tests cover the screen alone. These tests cover the
// seam that broke on a real phone: the acceptance callable succeeds, and the
// route then depends entirely on the account stream delivering current
// compliance. The fakes below model that stream and the server's saved record
// separately, so a test can make them disagree.
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseFirestore;
import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuth, User;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/app.dart';
import 'package:polycircle/config/compliance_policy.dart';
import 'package:polycircle/screens/auth/login_screen.dart';
import 'package:polycircle/screens/compliance/compliance_gate_screen.dart';
import 'package:polycircle/services/age_assurance_service.dart';
import 'package:polycircle/services/auth_service.dart';
import 'package:polycircle/services/auth_session_generation.dart';
import 'package:polycircle/services/profile_service.dart';
import 'package:polycircle/services/push_notification_service.dart';

const String _shellText = 'APP SHELL';

class _FakeUser implements User {
  _FakeUser(this.uid);

  @override
  final String uid;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Like the real service, every read of [authStateChanges] returns a new
/// stream that replays the current user first, so a rebuild of the session
/// gate re-subscribes the same way it does in production.
class _FakeAuthService implements AuthService {
  _FakeAuthService(String uid) : _current = _FakeUser(uid);

  User? _current;
  final StreamController<User?> _changes = StreamController<User?>.broadcast();
  int signOutCalls = 0;

  /// When set, [signOut] waits on it before ending the session, the way the
  /// real sign-out waits on its device cleanup.
  Completer<void>? holdSignOut;

  @override
  User? get currentUser => _current;

  // Like AuthService, every transition goes through the shared generation.
  @override
  Stream<User?> get authStateChanges => observedAuthStates(_transitions());

  Stream<User?> _transitions() async* {
    yield _current;
    yield* _changes.stream;
  }

  /// When set, [signOut] fails with this error after any hold.
  Object? signOutError;

  // Unconditional, like firebase_auth: the native sign-out ends whichever
  // session is current when it runs. The fence against a stale exit lives in
  // AuthService.signOut, and the real-service group below tests that fence.
  @override
  Future<void> signOut() async {
    signOutCalls += 1;
    final hold = holdSignOut;
    if (hold != null) await hold.future;
    final error = signOutError;
    if (error != null) throw error;
    _current = null;
    _changes.add(null);
  }

  /// Another member signs in on the same device, replacing the current user.
  void switchTo(String uid) {
    _current = _FakeUser(uid);
    _changes.add(_current);
  }

  void dispose() {
    unawaited(_changes.close());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Models two things a real device keeps separate: the record the server holds
/// ([server]) and what a freshly opened account listener replays first
/// ([cache]). A live listener hears about a change only when a test calls
/// [emit], so a test can leave the listener silent after the server has saved.
class _FakeProfileService implements ProfileService {
  final Map<String, Map<String, dynamic>> server = {};
  final Map<String, Map<String, dynamic>> cache = {};
  final Map<String, List<StreamController<Map<String, dynamic>?>>> _live = {};

  final Map<String, int> serverReads = {};
  Completer<void>? holdServerRead;
  bool serverReadFails = false;

  /// When true, listeners opened from now on deliver nothing: the replacement
  /// account watch is silent.
  bool muteNewListeners = false;

  /// When set, the next listener replays this record instead of the cache:
  /// a replacement watch that delivers stale data.
  Map<String, dynamic>? staleReplay;

  int get totalServerReads =>
      serverReads.values.fold<int>(0, (sum, reads) => sum + reads);

  void seed(String uid, Map<String, dynamic> account) {
    server[uid] = account;
    cache[uid] = account;
  }

  /// The server's record changes and the live listener is told.
  void emit(String uid, Map<String, dynamic> account) {
    server[uid] = account;
    cache[uid] = account;
    for (final controller in List.of(_live[uid] ?? const [])) {
      controller.add(account);
    }
  }

  @override
  Stream<Map<String, dynamic>?> watchAccount(String uid) {
    late final StreamController<Map<String, dynamic>?> controller;
    controller = StreamController<Map<String, dynamic>?>(
      onListen: () {
        (_live[uid] ??= []).add(controller);
        final replay = staleReplay ?? cache[uid];
        staleReplay = null;
        if (!muteNewListeners && replay != null) controller.add(replay);
      },
      onCancel: () {
        _live[uid]?.remove(controller);
      },
    );
    return controller.stream;
  }

  @override
  Future<Map<String, dynamic>?> getAccountFromServer(String uid) async {
    serverReads[uid] = (serverReads[uid] ?? 0) + 1;
    final hold = holdServerRead;
    if (hold != null) await hold.future;
    if (serverReadFails) throw StateError('offline');
    // A server read also refreshes the local cache, as Firestore does.
    final record = server[uid];
    if (record != null) cache[uid] = record;
    return record;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _account({
  bool compliant = false,
  String? termsVersion,
}) {
  return {
    'accountStatus': 'active',
    'onboardingComplete': true,
    'adultAccessApproved': compliant,
    'termsAcceptedVersion':
        compliant ? (termsVersion ?? currentTermsVersion) : null,
    'communityGuidelinesAcceptedVersion':
        compliant ? currentCommunityGuidelinesVersion : null,
  };
}

DateTime _adultBirthDate() {
  final now = DateTime.now();
  return DateTime(now.year - 25, now.month, now.day);
}

Future<AgeAssuranceResult> _adultSignal() async {
  return const AgeAssuranceResult(
    decision: AgeAssuranceDecision.adult,
    method: 'play_age_signals',
    platformStatus: 'adult_range',
  );
}

class _Rig {
  _Rig({required this.auth, required this.profiles});

  final _FakeAuthService auth;
  final _FakeProfileService profiles;

  /// Records every acceptance the gate submits. Like production, the callable
  /// only reaches the server: it does not itself change what the account
  /// listener delivers.
  int recorderCalls = 0;
  void Function()? onRecord;
}

Future<_Rig> _pumpSession(
  WidgetTester tester, {
  String uid = 'uid-a',
  Map<String, dynamic>? initialAccount,
  PolicyAcceptanceRecorder? recorder,
  Duration? signOutTimeout,
}) async {
  tester.view.physicalSize = const Size(1000, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final auth = _FakeAuthService(uid);
  final profiles = _FakeProfileService()
    ..seed(uid, initialAccount ?? _account());
  addTearDown(auth.dispose);
  final rig = _Rig(auth: auth, profiles: profiles);
  Future<void> countingRecorder({
    required String ageAssuranceMethod,
    required String ageSignalStatus,
  }) async {
    rig.recorderCalls += 1;
    rig.onRecord?.call();
  }

  await tester.pumpWidget(
    MaterialApp(
      home: SessionGate(
        authService: auth,
        profileService: profiles,
        shellBuilder: (context) => const Scaffold(body: Text(_shellText)),
        onboardingBuilder: (context) =>
            const Scaffold(body: Text('ONBOARDING')),
        requestAdultSignal: _adultSignal,
        birthDatePicker: (context, current) async => _adultBirthDate(),
        recordPolicyAcceptance: recorder ?? countingRecorder,
        signOutTimeout: signOutTimeout ?? complianceSignOutTimeout,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return rig;
}

Finder _filledButtonWithText(String label) => find.ancestor(
      of: find.text(label),
      matching: find.bySubtype<FilledButton>(),
    );

Future<void> _tapText(WidgetTester tester, String label) async {
  final finder = find.text(label);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// Fills in the adult form and taps Verify & continue. Does not settle: the
/// screen may legitimately be animating a spinner afterwards.
Future<void> _submitAdultForm(WidgetTester tester) async {
  await _tapText(tester, 'Date of birth');
  await _tapText(tester, 'I am 18+ and accept the Terms of Use');
  await _tapText(tester, 'I accept the Community Guidelines');
  final verify = find.text('Verify & continue');
  await tester.ensureVisible(verify);
  await tester.pumpAndSettle();
  await tester.tap(verify);
  await tester.pump();
}

void main() {
  testWidgets(
    'a member without current compliance is held at the adult gate',
    (tester) async {
      await _pumpSession(tester);

      expect(find.text('Before you enter Polycircle'), findsOneWidget);
      expect(find.text(_shellText), findsNothing);
    },
  );

  testWidgets(
    'the callable succeeding does not open the app: the account stream '
    'does, once it delivers current compliance',
    (tester) async {
      final rig = await _pumpSession(tester);
      rig.onRecord = () {
        // The server saves the acceptance. The listener is not told yet.
        rig.profiles.server['uid-a'] = _account(compliant: true);
      };

      await _submitAdultForm(tester);
      await tester.pump(const Duration(seconds: 1));

      expect(rig.recorderCalls, 1);
      // The callable has answered, but the account record the route depends on
      // has not changed: the member stays guarded.
      expect(find.text(_shellText), findsNothing);
      expect(_filledButtonWithText('Checking…'), findsOneWidget);

      // The authoritative update arrives and the route advances as before.
      rig.profiles.emit('uid-a', _account(compliant: true));
      await tester.pumpAndSettle();

      expect(find.text(_shellText), findsOneWidget);
      expect(find.text('Before you enter Polycircle'), findsNothing);
    },
  );

  testWidgets(
    'a silent account stream ends in recovery, and Retry reads the server, '
    're-subscribes and advances through the normal parent gate',
    (tester) async {
      final rig = await _pumpSession(tester);
      rig.onRecord = () {
        rig.profiles.server['uid-a'] = _account(compliant: true);
      };

      await _submitAdultForm(tester);
      await tester.pump(const Duration(seconds: 11));

      // Bounded wait over: honest recovery, no endless spinner, and the member
      // can still leave.
      expect(find.text('Your confirmation was saved'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text(_shellText), findsNothing);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Sign out'))
            .onPressed,
        isNotNull,
      );
      expect(rig.profiles.totalServerReads, 0);

      await tester.tap(_filledButtonWithText('Retry'));
      await tester.pumpAndSettle();

      expect(rig.profiles.serverReads['uid-a'], 1);
      expect(find.text(_shellText), findsOneWidget);
      // Nothing was submitted a second time to get there.
      expect(rig.recorderCalls, 1);
    },
  );

  testWidgets(
    'an account update that arrives after recovery is shown still advances',
    (tester) async {
      final rig = await _pumpSession(tester);

      await _submitAdultForm(tester);
      await tester.pump(const Duration(seconds: 11));
      expect(find.text('Your confirmation was saved'), findsOneWidget);

      rig.profiles.emit('uid-a', _account(compliant: true));
      await tester.pumpAndSettle();

      expect(find.text(_shellText), findsOneWidget);
    },
  );

  testWidgets(
    'Retry that finds no current confirmation on the server stays guarded',
    (tester) async {
      final rig = await _pumpSession(tester);
      // The recorder "succeeds" but the saved record is still not compliant.

      await _submitAdultForm(tester);
      await tester.pump(const Duration(seconds: 11));
      await tester.tap(_filledButtonWithText('Retry'));
      await tester.pumpAndSettle();

      expect(rig.profiles.serverReads['uid-a'], 1);
      expect(
        find.text('We could not find your confirmation yet'),
        findsOneWidget,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text(_shellText), findsNothing);
    },
  );

  testWidgets(
    'Retry does not accept an out-of-date policy version as compliance',
    (tester) async {
      final rig = await _pumpSession(tester);
      rig.onRecord = () {
        rig.profiles.server['uid-a'] = _account(
          compliant: true,
          termsVersion: 'an-older-terms-version',
        );
      };

      await _submitAdultForm(tester);
      await tester.pump(const Duration(seconds: 11));
      await tester.tap(_filledButtonWithText('Retry'));
      await tester.pumpAndSettle();

      expect(
        find.text('We could not find your confirmation yet'),
        findsOneWidget,
      );
      expect(find.text(_shellText), findsNothing);
    },
  );

  testWidgets(
    'Retry that cannot reach the server stays guarded and says so',
    (tester) async {
      final rig = await _pumpSession(tester);
      rig.profiles.serverReadFails = true;

      await _submitAdultForm(tester);
      await tester.pump(const Duration(seconds: 11));
      await tester.tap(_filledButtonWithText('Retry'));
      await tester.pumpAndSettle();

      expect(find.text('We could not check right now'), findsOneWidget);
      expect(find.text('Confirm again'), findsNothing);
      expect(find.text(_shellText), findsNothing);
    },
  );

  testWidgets(
    'switching to another member while a check is in flight cannot advance '
    'or disturb the new session',
    (tester) async {
      final rig = await _pumpSession(tester);
      rig.profiles.seed('uid-b', _account());
      rig.onRecord = () {
        rig.profiles.server['uid-a'] = _account(compliant: true);
      };

      await _submitAdultForm(tester);
      await tester.pump(const Duration(seconds: 11));

      // Member A taps Retry; the server read is held open.
      final hold = Completer<void>();
      rig.profiles.holdServerRead = hold;
      await tester.tap(_filledButtonWithText('Retry'));
      await tester.pump();
      expect(rig.profiles.serverReads['uid-a'], 1);

      // Another member signs in on the device before A's read answers.
      rig.auth.switchTo('uid-b');
      await tester.pumpAndSettle();
      expect(find.text('Before you enter Polycircle'), findsOneWidget);

      // A's late answer arrives. It must not advance or refresh B.
      rig.profiles.holdServerRead = null;
      hold.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 30));

      expect(find.text(_shellText), findsNothing);
      expect(find.text('Before you enter Polycircle'), findsOneWidget);
      expect(rig.profiles.serverReads['uid-b'], isNull);
      expect(rig.profiles.totalServerReads, 1);
    },
  );

  testWidgets(
    'a late acceptance answer from the previous member cannot advance '
    'the next member',
    (tester) async {
      final release = Completer<void>();
      var calls = 0;
      final rig = await _pumpSession(
        tester,
        recorder: ({
          required ageAssuranceMethod,
          required ageSignalStatus,
        }) {
          calls += 1;
          return release.future;
        },
      );
      rig.profiles.seed('uid-b', _account());

      // A submits and the callable has not answered when B takes over.
      await _submitAdultForm(tester);
      expect(calls, 1);

      rig.auth.switchTo('uid-b');
      await tester.pumpAndSettle();
      expect(find.text('Before you enter Polycircle'), findsOneWidget);

      release.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 30));

      // B is still at the gate, on a clean form, with no recovery state and no
      // reads started on their behalf.
      expect(find.text('Before you enter Polycircle'), findsOneWidget);
      expect(find.text(_shellText), findsNothing);
      expect(find.text('Your confirmation was saved'), findsNothing);
      expect(rig.profiles.totalServerReads, 0);
    },
  );

  testWidgets(
    'a late acceptance from a signed-out session cannot advance the next '
    'sign-in of the same member',
    (tester) async {
      final release = Completer<void>();
      var recorderCalls = 0;
      final rig = await _pumpSession(
        tester,
        recorder: ({
          required ageAssuranceMethod,
          required ageSignalStatus,
        }) {
          recorderCalls += 1;
          return release.future;
        },
      );

      await _submitAdultForm(tester);
      expect(recorderCalls, 1);

      // Sign out while the acceptance is still pending, then sign in again.
      await tester.tap(find.widgetWithText(TextButton, 'Sign out'));
      await tester.pump();
      await tester.pump();
      expect(rig.auth.signOutCalls, 1);
      rig.auth.switchTo('uid-a');
      await tester.pumpAndSettle();
      expect(find.text('Before you enter Polycircle'), findsOneWidget);

      // The first session's acceptance answers late, and the server saved it.
      rig.profiles.server['uid-a'] = _account(compliant: true);
      release.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 30));

      expect(find.text(_shellText), findsNothing);
      expect(find.text('Before you enter Polycircle'), findsOneWidget);
      expect(find.text('Your confirmation was saved'), findsNothing);
      expect(rig.profiles.totalServerReads, 0);
    },
  );

  group('when the replacement account watch is silent or stale', () {
    testWidgets(
      'a frozen replacement watch keeps Retry and Sign out reachable, with no '
      'shell and no second acceptance',
      (tester) async {
        final rig = await _pumpSession(tester);
        rig.onRecord = () {
          rig.profiles.server['uid-a'] = _account(compliant: true);
        };
        await _submitAdultForm(tester);
        await tester.pump(const Duration(seconds: 11));

        rig.profiles.muteNewListeners = true;
        await tester.tap(_filledButtonWithText('Retry'));
        await tester.pump();
        // The replacement watch is subscribed but silent: the wait is bounded.
        expect(_filledButtonWithText('Checking…'), findsOneWidget);
        await tester.pump(const Duration(seconds: 11));

        expect(find.text(_shellText), findsNothing);
        expect(
            find.textContaining('taking longer than expected'), findsOneWidget);
        expect(
          tester.widget<FilledButton>(_filledButtonWithText('Retry')).onPressed,
          isNotNull,
        );
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, 'Sign out'))
              .onPressed,
          isNotNull,
        );
        expect(rig.recorderCalls, 1);
        expect(rig.profiles.serverReads['uid-a'], 1);
      },
    );

    testWidgets(
      'a replacement watch that replays stale data keeps the saved '
      'confirmation on screen, then advances on the compliant update',
      (tester) async {
        final rig = await _pumpSession(tester);
        rig.onRecord = () {
          rig.profiles.server['uid-a'] = _account(compliant: true);
        };
        await _submitAdultForm(tester);
        await tester.pump(const Duration(seconds: 11));

        rig.profiles.staleReplay = _account();
        await tester.tap(_filledButtonWithText('Retry'));
        await tester.pump();
        await tester.pump();

        // Stale data must not bring back a fresh form or drop the saved state.
        expect(find.text('Verify & continue'), findsNothing);
        expect(find.text('Your confirmation was saved'), findsOneWidget);
        expect(find.text(_shellText), findsNothing);
        expect(rig.recorderCalls, 1);

        rig.profiles.emit('uid-a', _account(compliant: true));
        await tester.pumpAndSettle();
        expect(find.text(_shellText), findsOneWidget);
      },
    );

    testWidgets(
      'a suspended account reached through Retry is refused by the parent '
      'checks',
      (tester) async {
        final rig = await _pumpSession(tester);
        rig.onRecord = () {
          rig.profiles.server['uid-a'] = {
            ..._account(compliant: true),
            'accountStatus': 'suspended',
          };
        };
        await _submitAdultForm(tester);
        await tester.pump(const Duration(seconds: 11));

        await tester.tap(_filledButtonWithText('Retry'));
        await tester.pumpAndSettle();

        expect(find.text('This account is unavailable'), findsOneWidget);
        expect(find.text(_shellText), findsNothing);
        expect(rig.recorderCalls, 1);
      },
    );

    testWidgets(
      'an outdated policy version on the saved account is not treated as '
      'confirmation',
      (tester) async {
        final rig = await _pumpSession(tester);
        rig.onRecord = () {
          rig.profiles.server['uid-a'] = _account(
            compliant: true,
            termsVersion: 'an-older-terms-version',
          );
        };
        await _submitAdultForm(tester);
        await tester.pump(const Duration(seconds: 11));

        await tester.tap(_filledButtonWithText('Retry'));
        await tester.pumpAndSettle();

        expect(
          find.text('We could not find your confirmation yet'),
          findsOneWidget,
        );
        expect(find.text(_shellText), findsNothing);
      },
    );
  });

  group('the session owns the one sign-out', () {
    const unconfirmed =
        'We could not finish signing out, so you may still be signed in. '
        'Check your connection and tap Sign out again.';

    testWidgets(
      'a compliant emission during a held exit reaches neither onboarding nor '
      'the shell, starts no recorder call, and signs out once',
      (tester) async {
        final rig = await _pumpSession(tester);
        rig.auth.holdSignOut = Completer<void>();
        await tester.tap(find.text('Sign out').first);
        await tester.pump();

        rig.profiles.emit('uid-a', _account(compliant: true));
        await tester.pump();

        expect(find.text('ONBOARDING'), findsNothing);
        expect(find.text(_shellText), findsNothing);
        expect(rig.recorderCalls, 0);
        expect(rig.auth.signOutCalls, 1);

        rig.auth.holdSignOut!.complete();
        await tester.pumpAndSettle();
        expect(find.byType(LoginScreen), findsOneWidget);
        expect(find.text(_shellText), findsNothing);
      },
    );

    testWidgets(
      'an exit that is not confirmed in time shows the honest message from the '
      'session, and a second tap joins the same underlying call',
      (tester) async {
        final rig = await _pumpSession(
          tester,
          signOutTimeout: const Duration(seconds: 2),
        );
        rig.auth.holdSignOut = Completer<void>();
        await tester.tap(find.text('Sign out').first);
        await tester.pump(const Duration(seconds: 3));

        expect(find.text(unconfirmed), findsOneWidget);
        expect(find.text(_shellText), findsNothing);

        await tester.tap(find.text('Sign out'));
        await tester.pump(const Duration(seconds: 3));
        expect(rig.auth.signOutCalls, 1);
        expect(find.text(unconfirmed), findsOneWidget);

        rig.auth.holdSignOut!.complete();
        await tester.pumpAndSettle();
        expect(find.text(unconfirmed), findsNothing);
        expect(find.byType(LoginScreen), findsOneWidget);
      },
    );

    testWidgets(
      'a failed exit is never shown as a success, and a deliberate retry after '
      'the failure starts a new attempt',
      (tester) async {
        final rig = await _pumpSession(tester);
        rig.auth.signOutError = StateError('network');
        await tester.tap(find.text('Sign out').first);
        await tester.pumpAndSettle();

        expect(find.text(unconfirmed), findsOneWidget);
        expect(find.text(_shellText), findsNothing);

        rig.auth.signOutError = null;
        await tester.tap(find.text('Sign out'));
        await tester.pumpAndSettle();
        expect(rig.auth.signOutCalls, 2);
        expect(find.byType(LoginScreen), findsOneWidget);
      },
    );

    testWidgets(
      'the same member signing back in while an exit is held does not route '
      'past the exit',
      (tester) async {
        final rig = await _pumpSession(tester);
        rig.profiles.seed('uid-a', _account(compliant: true));
        rig.auth.holdSignOut = Completer<void>();
        await tester.tap(find.text('Sign out').first);
        await tester.pump();

        rig.auth.switchTo('uid-a');
        await tester.pump();
        expect(find.text(_shellText), findsNothing);
        expect(rig.auth.signOutCalls, 1);

        rig.auth.holdSignOut!.complete();
        await tester.pumpAndSettle();
        expect(find.byType(LoginScreen), findsOneWidget);
        expect(find.text(_shellText), findsNothing);
      },
    );

    testWidgets(
      'a failed exit after a frozen replacement watch is shown as unconfirmed, '
      'never as success',
      (tester) async {
        final rig = await _pumpSession(tester);
        await _submitAdultForm(tester);
        // The replacement watch stays silent, so the recovery runs out.
        await tester.pump(const Duration(seconds: 11));

        rig.auth.signOutError = StateError('network');
        await tester.tap(find.text('Sign out').first);
        await tester.pumpAndSettle();

        expect(find.text(unconfirmed), findsOneWidget);
        expect(find.text(_shellText), findsNothing);
        expect(find.byType(LoginScreen), findsNothing);
      },
    );

    testWidgets(
      'a non-active account while an exit is held stays on the hold screen, '
      'and is not routed to the unavailable screen',
      (tester) async {
        final rig = await _pumpSession(tester);
        rig.auth.holdSignOut = Completer<void>();
        await tester.tap(find.text('Sign out').first);
        await tester.pump();

        rig.profiles.emit('uid-a', {
          'accountStatus': 'suspended',
          'onboardingComplete': true,
        });
        await tester.pump();

        expect(find.text('Signing out…'), findsOneWidget);
        expect(find.text(_shellText), findsNothing);

        rig.auth.holdSignOut!.complete();
        await tester.pumpAndSettle();
        expect(find.byType(LoginScreen), findsOneWidget);
      },
    );
  });

  group('the real AuthService fences the native sign-out', () {
    testWidgets(
      'a held cleanup for A does not sign out B when B signs in first, and A '
      'never invokes the native sign-out',
      (tester) async {
        final rig = await _pumpRealSession(tester);
        rig.profiles.seed('uid-b', _account(compliant: true));
        rig.heldCleanup = Completer<void>();
        await tester.tap(find.text('Sign out').first);
        await tester.pump();

        rig.fb.signIn('uid-b');
        await tester.pump();
        await tester.pump();
        expect(find.text(_shellText), findsOneWidget);

        rig.heldCleanup!.complete();
        await tester.pump(const Duration(seconds: 6));
        await tester.pump();

        expect(rig.fb.signOutCalls, 0);
        expect(rig.fb.currentUser?.uid, 'uid-b');
        expect(find.text(_shellText), findsOneWidget);
      },
    );

    testWidgets(
      'a same-UID sign-out and sign-in during a held cleanup is a new session, '
      'and the old exit does not sign it out',
      (tester) async {
        final rig = await _pumpRealSession(tester);
        rig.profiles.seed('uid-a', _account(compliant: true));
        rig.heldCleanup = Completer<void>();
        await tester.tap(find.text('Sign out').first);
        await tester.pump();

        rig.fb.endExternally();
        await tester.pump();
        rig.fb.signIn('uid-a');
        await tester.pump();
        await tester.pump();

        rig.heldCleanup!.complete();
        await tester.pump(const Duration(seconds: 6));
        await tester.pump();

        expect(rig.fb.signOutCalls, 0);
        expect(rig.fb.currentUser?.uid, 'uid-a');
        expect(find.text(_shellText), findsOneWidget);
      },
    );

    testWidgets(
      'positive control: with no session change, the exit signs out once and '
      'reaches the login screen',
      (tester) async {
        final rig = await _pumpRealSession(tester);
        await tester.tap(find.text('Sign out').first);
        await tester.pumpAndSettle();

        expect(rig.fb.signOutCalls, 1);
        expect(rig.fb.currentUser, isNull);
        expect(find.byType(LoginScreen), findsOneWidget);
      },
    );
  });
}

class _FakeFirebaseAuth implements FirebaseAuth {
  _FakeFirebaseAuth(this._uid);

  String? _uid;
  final StreamController<User?> _changes = StreamController<User?>.broadcast();
  int signOutCalls = 0;

  /// firebase_auth 6.5.7 builds a new wrapper on every non-null read, so each
  /// read returns a different object for the same session.
  @override
  User? get currentUser => _uid == null ? null : _FakeUser(_uid!);

  @override
  Stream<User?> authStateChanges() async* {
    yield currentUser;
    yield* _changes.stream;
  }

  /// Unconditional, like firebase_auth: ends whichever session is current.
  @override
  Future<void> signOut() async {
    signOutCalls += 1;
    _uid = null;
    _changes.add(null);
  }

  void signIn(String uid) {
    _uid = uid;
    _changes.add(currentUser);
  }

  /// A sign-out that did not come from the app, such as a revoked session.
  void endExternally() {
    _uid = null;
    _changes.add(null);
  }

  void dispose() {
    unawaited(_changes.close());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeFirestore implements FirebaseFirestore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RealRig {
  _RealRig({required this.fb, required this.profiles});

  final _FakeFirebaseAuth fb;
  final _FakeProfileService profiles;

  /// When set, the push cleanup waits here before reading the token.
  Completer<void>? heldCleanup;
}

Future<void> _noRecorder({
  required String ageAssuranceMethod,
  required String ageSignalStatus,
}) async {}

Future<_RealRig> _pumpRealSession(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1000, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final fb = _FakeFirebaseAuth('uid-a');
  addTearDown(fb.dispose);
  final profiles = _FakeProfileService()..seed('uid-a', _account());
  final rig = _RealRig(fb: fb, profiles: profiles);
  final auth = AuthService(
    auth: fb,
    firestore: _FakeFirestore(),
    pushServiceFactory: () => PushNotificationService(
      tokenOverride: () async {
        await rig.heldCleanup?.future;
        return 'tok-installation';
      },
      callableOverride: (name, data) async {},
      deleteTokenOverride: () async {},
    ),
  );

  await tester.pumpWidget(
    MaterialApp(
      home: SessionGate(
        authService: auth,
        profileService: profiles,
        shellBuilder: (context) => const Scaffold(body: Text(_shellText)),
        onboardingBuilder: (context) =>
            const Scaffold(body: Text('ONBOARDING')),
        requestAdultSignal: _adultSignal,
        birthDatePicker: (context, current) async => _adultBirthDate(),
        recordPolicyAcceptance: _noRecorder,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return rig;
}
