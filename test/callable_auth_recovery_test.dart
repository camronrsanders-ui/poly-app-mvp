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
  _FakeUserPlatform(FirebaseAuthPlatform auth)
      : super(
          auth,
          _FakeMultiFactorPlatform(auth),
          InternalUserDetails(
            providerData: [],
            userInfo: InternalUserInfo(
              uid: 'fake-test-uid',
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

  void signOut() {
    currentUser = null;
  }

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
    functions_platform.FirebaseFunctionsPlatform.instance =
        functionsPlatform;
  });

  setUp(() {
    authPlatform.signOut();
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
      authPlatform.signOut();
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
    test('a signed-out load still fails honestly and makes no call',
        () async {
      authPlatform.signOut();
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
}
