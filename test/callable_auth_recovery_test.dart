// Auth-recovery regression tests for the Shooting Stars inbox load
// (Fix L; founder device session 2026-12-10).
//
// On the founder's phone, Discover's star panel showed "Couldn't
// load star options" for a whole session: the inbox load reached the
// server before the caller's credentials were ready and was refused
// as unauthenticated, and nothing in the client recovered the load —
// the error state stuck until a manual Retry, and even Retry kept
// landing inside the not-ready window. A load fired before sign-in
// completes must recover on its own once a signed-in user is there,
// exactly once, and a genuinely signed-out load must still fail
// honestly (the error state and Retry of PRs #133/#137 stay the
// contract; a refusal is never converted into a fake success — the
// Addendum 25 standard of PR #142).
//
// Fix M adds the session-binding group below: the independent
// observer (Addenda 30/31) showed on merged main that a sign-out or
// account switch during the recovery's retry pause did not stop
// the retry — the load could complete with the ended session's
// result — and that a signed-out load's timed-out wait left its
// auth-state subscription behind. The recovery now binds to the
// session that started it and cancels that subscription on every
// exit path.
//
// The platform-interface packages below are transitive dependencies
// of the app (through cloud_functions, firebase_auth and
// firebase_core). They are imported here only to install the
// platform stubs that stand in for the Firebase SDK during these
// tests, the same pattern as callable_malformed_response_test.dart.
import 'dart:async';

// ignore: depend_on_referenced_packages
import 'package:cloud_functions/cloud_functions.dart';
// ignore: depend_on_referenced_packages
import 'package:cloud_functions_platform_interface/cloud_functions_platform_interface.dart'
    as functions_platform;
// ignore: depend_on_referenced_packages
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/services/shooting_star_service.dart';

/// A Core platform stub holding a single fake default app.
class _FakeFirebasePlatform extends FirebasePlatform {
  final FirebaseAppPlatform _app = FirebaseAppPlatform(
    '[DEFAULT]',
    const FirebaseOptions(
      apiKey: 'fake-api-key',
      appId: '1:0:ios:fakeappid',
      messagingSenderId: '0',
      projectId: 'fake-project',
    ),
  );

  @override
  Future<FirebaseAppPlatform> initializeApp({
    String? name,
    FirebaseOptions? options,
  }) async =>
      _app;

  @override
  FirebaseAppPlatform app([String name = '[DEFAULT]']) => _app;

  @override
  List<FirebaseAppPlatform> get apps => <FirebaseAppPlatform>[_app];
}

class _FakeMultiFactorPlatform extends MultiFactorPlatform {
  _FakeMultiFactorPlatform(super.auth);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeUserPlatform extends UserPlatform {
  _FakeUserPlatform(FirebaseAuthPlatform auth, {String uid = 'fake-test-uid'})
      : super(
          auth,
          _FakeMultiFactorPlatform(auth),
          InternalUserDetails(
            providerData: [],
            userInfo: InternalUserInfo(
              uid: uid,
              isAnonymous: false,
              isEmailVerified: true,
            ),
          ),
        );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// An Auth platform stub whose signed-in user each test controls, so
/// a test can fire a load before sign-in completes and then have the
/// user arrive, the way a session's persisted sign-in lands just
/// after the first screens mount.
class _FakeAuthPlatform extends FirebaseAuthPlatform {
  final StreamController<UserPlatform?> _changes =
      StreamController<UserPlatform?>.broadcast();

  @override
  UserPlatform? currentUser;

  void signIn() {
    currentUser ??= _FakeUserPlatform(this);
    _changes.add(currentUser);
  }

  /// Signs in as a different account, the way an account switch
  /// replaces the current user mid-session.
  void signInAs(String uid) {
    currentUser = _FakeUserPlatform(this, uid: uid);
    _changes.add(currentUser);
  }

  /// Signs out and announces it on the auth stream, the way a real
  /// sign-out reaches listeners while a load is still in flight.
  /// (Named to not collide with the platform's own `signOut`.)
  void endSession() {
    currentUser = null;
    _changes.add(null);
  }

  void dropUser() {
    currentUser = null;
  }

  /// Whether anything is still listening to the auth-state stream —
  /// a load that finished must leave no listener behind.
  bool get hasAuthStateListener => _changes.hasListener;

  @override
  Stream<UserPlatform?> authStateChanges() async* {
    yield currentUser;
    yield* _changes.stream;
  }

  @override
  FirebaseAuthPlatform delegateFor({required FirebaseApp app}) => this;

  @override
  FirebaseAuthPlatform setInitialValues({
    InternalUserDetails? currentUser,
    String? languageCode,
  }) =>
      this;
}

/// A callable platform stub whose reply each test controls.
class _FakeHttpsCallablePlatform
    extends functions_platform.HttpsCallablePlatform {
  _FakeHttpsCallablePlatform(
    functions_platform.FirebaseFunctionsPlatform functions,
    String? origin,
    String? name,
    functions_platform.HttpsCallableOptions options,
    this._responder,
  ) : super(functions, origin, name, options, null);

  final Object? Function() _responder;

  @override
  Future<dynamic> call([dynamic parameters]) async => _responder();
}

/// A Functions platform stub that routes every callable to
/// [responder].
class _FakeFunctionsPlatform
    extends functions_platform.FirebaseFunctionsPlatform {
  _FakeFunctionsPlatform() : super(null, 'us-central1');

  Object? Function(String name)? responder;

  @override
  functions_platform.FirebaseFunctionsPlatform delegateFor({
    FirebaseApp? app,
    required String region,
  }) =>
      this;

  @override
  functions_platform.HttpsCallablePlatform httpsCallable(
    String? origin,
    String name,
    functions_platform.HttpsCallableOptions options,
  ) {
    final current = responder;
    if (current == null) {
      throw StateError('No responder installed for $name.');
    }
    return _FakeHttpsCallablePlatform(
      this,
      origin,
      name,
      options,
      () => current(name),
    );
  }
}

Object? _starInboxReply(String name) {
  return <String, dynamic>{
    'received': <Object?>[],
    'sent': <Object?>[],
    'quota': <String, dynamic>{
      'limit': 1,
      'windowMs': 604800000,
      'sentInWindow': 0,
      'nextFreeStarAtMs': null,
    },
  };
}

FirebaseFunctionsException _unauthenticated(String name) {
  return FirebaseFunctionsException(
    code: 'unauthenticated',
    message: 'Sign in required.',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final functionsPlatform = _FakeFunctionsPlatform();
  final authPlatform = _FakeAuthPlatform();

  setUpAll(() {
    FirebasePlatform.instance = _FakeFirebasePlatform();
    FirebaseAuthPlatform.instance = authPlatform;
    functions_platform.FirebaseFunctionsPlatform.instance = functionsPlatform;
  });

  setUp(() {
    authPlatform.dropUser();
    authPlatform.signIn();
    functionsPlatform.responder = null;
  });

  group('the star inbox load recovers when credentials become ready', () {
    test('a routine first load makes exactly one call', () async {
      var calls = 0;
      functionsPlatform.responder = (name) {
        calls++;
        return _starInboxReply(name);
      };
      final inbox = await ShootingStarService().loadInbox();
      expect(inbox.quota.limit, 1);
      expect(inbox.received, isEmpty);
      expect(calls, 1);
    });

    test(
        'a load refused as unauthenticated recovers without a manual '
        'retry', () async {
      var calls = 0;
      functionsPlatform.responder = (name) {
        calls++;
        if (calls == 1) throw _unauthenticated(name);
        return _starInboxReply(name);
      };
      final inbox = await ShootingStarService().loadInbox();
      expect(inbox.quota.limit, 1);
      expect(calls, 2);
    });

    test(
        'a load fired before sign-in completes recovers when the user '
        'arrives', () async {
      authPlatform.dropUser();
      var calls = 0;
      functionsPlatform.responder = (name) {
        calls++;
        return _starInboxReply(name);
      };
      final load = ShootingStarService().loadInbox();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      authPlatform.signIn();
      final inbox = await load;
      expect(inbox.quota.limit, 1);
      expect(calls, 1);
    });

    test('an unauthenticated refusal is retried exactly once, never more',
        () async {
      var calls = 0;
      functionsPlatform.responder = (name) {
        calls++;
        throw _unauthenticated(name);
      };
      await expectLater(
        ShootingStarService().loadInbox(),
        throwsA(
          isA<FirebaseFunctionsException>()
              .having((error) => error.code, 'code', 'unauthenticated'),
        ),
      );
      expect(calls, 2);
    });

    test('a malformed reply after the recovery still throws', () async {
      var calls = 0;
      functionsPlatform.responder = (name) {
        calls++;
        if (calls == 1) throw _unauthenticated(name);
        return <Object?>[];
      };
      await expectLater(
        ShootingStarService().loadInbox(),
        throwsA(isA<TypeError>()),
      );
      expect(calls, 2);
    });
  });

  group('the recovery never fakes or repeats a load', () {
    test('a signed-out load still fails honestly and makes no call', () async {
      authPlatform.dropUser();
      var calls = 0;
      functionsPlatform.responder = (name) {
        calls++;
        return _starInboxReply(name);
      };
      await expectLater(
        ShootingStarService().loadInbox(),
        throwsA(isA<StateError>()),
      );
      expect(calls, 0);
    });

    test('a non-auth refusal is never retried', () async {
      var calls = 0;
      functionsPlatform.responder = (name) {
        calls++;
        throw FirebaseFunctionsException(
          code: 'resource-exhausted',
          message: 'Slow down.',
        );
      };
      await expectLater(
        ShootingStarService().loadInbox(),
        throwsA(
          isA<FirebaseFunctionsException>()
              .having((error) => error.code, 'code', 'resource-exhausted'),
        ),
      );
      expect(calls, 1);
    });
  });

  // Fix M (observer Addenda 30/31): the recovery must stay bound to
  // the session that started the load, and the signed-out wait must
  // not leave its auth listener behind. A load that outlives its
  // session can deliver one account's inbox into another's, and a
  // leaked listener accumulates on every signed-out attempt.
  // Addendum 32 adds the same-account case: signing out and back in
  // as the SAME account during the retry pause starts a new
  // session, so the load is bound to a session generation that any
  // sign-out or account switch advances — not to the uid alone.
  group('the recovery stays bound to its session', () {
    test(
        'a sign-out during the retry pause stops the retry and '
        'discards the load', () async {
      var calls = 0;
      functionsPlatform.responder = (name) {
        calls++;
        if (calls == 1) throw _unauthenticated(name);
        return _starInboxReply(name);
      };
      final load = ShootingStarService().loadInbox();
      // The first attempt is refused at once; the retry pause is
      // 300 ms, so signing out at 100 ms lands inside it.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      authPlatform.endSession();
      await expectLater(load, throwsA(isA<StateError>()));
      expect(calls, 1);
    });

    test(
        'an account switch during the retry pause stops the retry '
        'and discards the load', () async {
      var calls = 0;
      functionsPlatform.responder = (name) {
        calls++;
        if (calls == 1) throw _unauthenticated(name);
        return _starInboxReply(name);
      };
      final load = ShootingStarService().loadInbox();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      authPlatform.signInAs('other-test-uid');
      await expectLater(load, throwsA(isA<StateError>()));
      expect(calls, 1);
    });

    test(
        'a same-account re-sign-in during the retry pause still '
        'stops the retry', () async {
      var calls = 0;
      functionsPlatform.responder = (name) {
        calls++;
        if (calls == 1) throw _unauthenticated(name);
        return _starInboxReply(name);
      };
      final load = ShootingStarService().loadInbox();
      // Inside the 300 ms retry pause: sign out, then sign back in
      // as the same account (the fake's default uid). The uid is
      // unchanged, but the session that was refused has ended — a
      // new session must not inherit its pending retry.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      authPlatform.endSession();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      authPlatform.signIn();
      await expectLater(load, throwsA(isA<StateError>()));
      expect(calls, 1);
    });

    test(
        'a load that bound to the first arriving session does not '
        'outlive it', () async {
      authPlatform.dropUser();
      var calls = 0;
      functionsPlatform.responder = (name) {
        calls++;
        if (calls == 1) throw _unauthenticated(name);
        return _starInboxReply(name);
      };
      final load = ShootingStarService().loadInbox();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      authPlatform.signIn();
      // The attempt fires as the session binds and is refused; its
      // retry pause runs to about 400 ms, so the sign-out at
      // 250 ms lands inside it.
      await Future<void>.delayed(const Duration(milliseconds: 150));
      authPlatform.endSession();
      await expectLater(load, throwsA(isA<StateError>()));
      expect(calls, 1);
    });

    test('a signed-out load leaves no auth listener behind', () async {
      authPlatform.dropUser();
      var calls = 0;
      functionsPlatform.responder = (name) {
        calls++;
        return _starInboxReply(name);
      };
      await expectLater(
        ShootingStarService().loadInbox(),
        throwsA(isA<StateError>()),
      );
      expect(calls, 0);
      // Give a cancellation a moment to reach the auth stream, then
      // the timed-out wait must have taken its listener with it.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(authPlatform.hasAuthStateListener, isFalse);
    });

    test('repeated signed-out loads leave no auth listeners behind', () async {
      authPlatform.dropUser();
      var calls = 0;
      functionsPlatform.responder = (name) {
        calls++;
        return _starInboxReply(name);
      };
      final loads = <Future<ShootingStarInbox>>[
        ShootingStarService().loadInbox(),
        ShootingStarService().loadInbox(),
        ShootingStarService().loadInbox(),
      ];
      // Attach every expectation before awaiting any of them, so
      // no load's error ever sits unhandled.
      final expectations = <Future<void>>[
        for (final load in loads) expectLater(load, throwsA(isA<StateError>())),
      ];
      await Future.wait(expectations);
      expect(calls, 0);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(authPlatform.hasAuthStateListener, isFalse);
    });
  });
}
