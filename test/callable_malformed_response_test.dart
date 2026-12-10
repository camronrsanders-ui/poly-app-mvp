// Malformed-response regression tests for the shared callable transport
// (PR #142; independent observer Addendum 25).
//
// Every callable in the app answers with a JSON object. If the transport
// ever delivers a successful reply that is not an object — the observer's
// case was an empty List returned for listMyShootingStars — the client
// must throw, exactly as the typed SDK result did before the transport
// refactor. Turning a malformed success into an empty result would fake
// a successful load: the Shooting Stars inbox would render as honestly
// empty instead of surfacing the error state and Retry that PRs #133
// and #137 established. These tests pin the strict behavior for the
// star inbox and for representative list and settings loaders, with
// well-formed replies as controls.
//
// The platform-interface packages below are transitive dependencies of
// the app (through cloud_functions, firebase_auth and firebase_core).
// They are imported here only to install the platform stubs that stand
// in for the Firebase SDK during these tests.
// ignore: depend_on_referenced_packages
import 'package:cloud_functions_platform_interface/cloud_functions_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/services/connection_service.dart';
import 'package:polycircle/services/profile_views_service.dart';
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

/// An Auth platform stub with one signed-in fake user, so services that
/// require a signed-in member still reach the transport.
class _FakeAuthPlatform extends FirebaseAuthPlatform {
  _FakeAuthPlatform() {
    currentUser = _FakeUserPlatform(this);
  }

  @override
  UserPlatform? currentUser;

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
class _FakeHttpsCallablePlatform extends HttpsCallablePlatform {
  _FakeHttpsCallablePlatform(
    FirebaseFunctionsPlatform functions,
    String? origin,
    String? name,
    HttpsCallableOptions options,
    this._responder,
  ) : super(functions, origin, name, options, null);

  final Object? Function() _responder;

  @override
  Future<dynamic> call([dynamic parameters]) async => _responder();
}

/// A Functions platform stub that routes every callable to [responder].
class _FakeFunctionsPlatform extends FirebaseFunctionsPlatform {
  _FakeFunctionsPlatform() : super(null, 'us-central1');

  Object? Function(String name)? responder;

  @override
  FirebaseFunctionsPlatform delegateFor({
    FirebaseApp? app,
    required String region,
  }) =>
      this;

  @override
  HttpsCallablePlatform httpsCallable(
    String? origin,
    String name,
    HttpsCallableOptions options,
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

/// The observer's malformed case: a successful reply of the wrong shape.
Object? _emptyListReply(String name) => <Object?>[];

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

Object? _connectionsReply(String name) {
  return <String, dynamic>{
    'connections': <Object?>[
      <String, dynamic>{'otherUid': 'member-2'},
    ],
  };
}

Object? _settingsReply(String name) {
  return <String, dynamic>{'viewsSharingEnabled': true};
}

Object? _quotaSpentReply(String name) {
  throw FirebaseFunctionsException(
    code: 'resource-exhausted',
    message: 'Free star already spent.',
    details: <String, dynamic>{'nextFreeStarAtMs': 123},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final functionsPlatform = _FakeFunctionsPlatform();

  setUpAll(() {
    FirebasePlatform.instance = _FakeFirebasePlatform();
    FirebaseAuthPlatform.instance = _FakeAuthPlatform();
    FirebaseFunctionsPlatform.instance = functionsPlatform;
  });

  group('a malformed callable reply throws instead of faking success', () {
    test('ShootingStarService.loadInbox rejects an empty List reply', () async {
      functionsPlatform.responder = _emptyListReply;
      await expectLater(
        ShootingStarService().loadInbox(),
        throwsA(isA<TypeError>()),
      );
    });

    test('ShootingStarService.loadInbox parses a well-formed reply', () async {
      functionsPlatform.responder = _starInboxReply;
      final inbox = await ShootingStarService().loadInbox();
      expect(inbox.received, isEmpty);
      expect(inbox.sent, isEmpty);
      expect(inbox.quota.limit, 1);
      expect(inbox.quota.sentInWindow, 0);
    });

    test('ConnectionService.loadConnections rejects an empty List reply',
        () async {
      functionsPlatform.responder = _emptyListReply;
      await expectLater(
        ConnectionService().loadConnections(),
        throwsA(isA<TypeError>()),
      );
    });

    test('ConnectionService.loadConnections parses a well-formed reply',
        () async {
      functionsPlatform.responder = _connectionsReply;
      final connections = await ConnectionService().loadConnections();
      expect(connections, hasLength(1));
      expect(connections.single['otherUid'], 'member-2');
    });

    test('ProfileViewsService.loadMySettings rejects an empty List reply',
        () async {
      functionsPlatform.responder = _emptyListReply;
      await expectLater(
        ProfileViewsService().loadMySettings(),
        throwsA(isA<TypeError>()),
      );
    });

    test('ProfileViewsService.loadMySettings parses a well-formed reply',
        () async {
      functionsPlatform.responder = _settingsReply;
      final settings = await ProfileViewsService().loadMySettings();
      expect(settings.viewsSharingEnabled, isTrue);
    });

    test('a functions error still maps to the quota exception', () async {
      functionsPlatform.responder = _quotaSpentReply;
      await expectLater(
        ShootingStarService().sendStar('member-2'),
        throwsA(
          isA<ShootingStarQuotaSpentException>().having(
            (error) => error.nextFreeStarAtMs,
            'nextFreeStarAtMs',
            123,
          ),
        ),
      );
    });
  });
}
