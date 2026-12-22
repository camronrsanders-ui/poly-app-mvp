import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart' show User;
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/services/auth_session_generation.dart';
import 'package:polycircle/services/push_notification_service.dart';

/// One member's user object. Each read of the adapter builds a new one, as
/// firebase_auth 6.5.7 does, so the tests never rely on wrapper identity.
class _FakeUser implements User {
  _FakeUser(this.uid);

  @override
  final String uid;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The auth adapter. Transitions go through [observedAuthStates], the same path
/// the app uses, so the shared generation advances the way it does in production.
class _Auth {
  _Auth() {
    _subscription = observedAuthStates(_changes.stream).listen((_) {});
  }

  final StreamController<User?> _changes = StreamController<User?>.broadcast();
  late final StreamSubscription<User?> _subscription;
  String? _uid;

  /// A new wrapper on every read: the model of firebase_auth 6.5.7.
  User? get currentUser => _uid == null ? null : _FakeUser(_uid!);

  void signIn(String uid) {
    _uid = uid;
    _changes.add(currentUser);
  }

  void signOut() {
    _uid = null;
    _changes.add(null);
  }

  Future<void> dispose() async {
    await _subscription.cancel();
    await _changes.close();
  }
}

/// The device and the server: the installation token, the callables, and the
/// deletion. A deletion rotates the installation token when it completes.
class _Device {
  String installationToken = 'tok-1';
  int _rotations = 1;

  final List<String> registered = [];
  final List<String> unregistered = [];
  int deletes = 0;

  Completer<String?>? heldToken;
  Completer<void>? heldDelete;

  PushNotificationService service() => PushNotificationService(
        tokenOverride: () async {
          await heldToken?.future;
          return installationToken;
        },
        callableOverride: (name, data) async {
          final token = data?['token'] as String?;
          if (name == 'registerPushToken' && token != null) {
            registered.add(token);
          }
          if (name == 'unregisterPushToken' && token != null) {
            unregistered.add(token);
          }
        },
        deleteTokenOverride: () async {
          deletes += 1;
          await heldDelete?.future;
          // The old token dies when the deletion completes, not when it starts.
          _rotations += 1;
          installationToken = 'tok-$_rotations';
        },
      );
}

/// Lets queued microtasks and already-complete futures run.
Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 5));

void main() {
  test(
    'positive control: the generation is stable across fresh wrapper reads, '
    'and A to null to A advances it each time',
    () async {
      final auth = _Auth();
      addTearDown(auth.dispose);
      auth.signIn('uid-a');
      await _settle();
      final start = AuthSessionGeneration.instance.current;

      final first = auth.currentUser;
      final second = auth.currentUser;
      expect(identical(first, second), isFalse);
      for (var i = 0; i < 5; i++) {
        auth.currentUser;
      }
      expect(AuthSessionGeneration.instance.current, start);

      auth.signOut();
      await _settle();
      auth.signIn('uid-a');
      await _settle();
      expect(AuthSessionGeneration.instance.current, start + 2);
      expect(AuthSessionGeneration.instance.signedIn, isTrue);
    },
  );

  test(
    'positive control: registration invokes the register callable under the '
    'same session, despite fresh wrappers on every read',
    () async {
      final auth = _Auth();
      addTearDown(auth.dispose);
      final device = _Device();
      auth.signIn('uid-a');
      await _settle();

      await device.service().registerCurrentDeviceForTest();

      expect(device.registered, ['tok-1']);
    },
  );

  test(
    'positive control: logout cleanup unregisters once and then deletes the '
    'device token',
    () async {
      final auth = _Auth();
      addTearDown(auth.dispose);
      final device = _Device();
      auth.signIn('uid-a');
      await _settle();

      await device.service().unregisterCurrentDevice();

      expect(device.unregistered, ['tok-1']);
      expect(device.deletes, 1);
    },
  );

  test(
    'a token read held past sign-out that finishes after another member signs '
    'in calls no server function and deletes no token',
    () async {
      final auth = _Auth();
      addTearDown(auth.dispose);
      final device = _Device()..heldToken = Completer<String?>();
      auth.signIn('uid-a');
      await _settle();

      final cleanup = device.service().unregisterCurrentDevice();
      await _settle();
      auth.signIn('uid-b');
      await _settle();
      device.heldToken!.complete();
      await cleanup;

      expect(device.unregistered, isEmpty);
      expect(device.deletes, 0);
    },
  );

  test(
    'the same member signing out and back in is a new session, so the old '
    'cleanup unregisters and deletes nothing',
    () async {
      final auth = _Auth();
      addTearDown(auth.dispose);
      final device = _Device()..heldToken = Completer<String?>();
      auth.signIn('uid-a');
      await _settle();

      final cleanup = device.service().unregisterCurrentDevice();
      await _settle();
      auth.signOut();
      await _settle();
      auth.signIn('uid-a');
      await _settle();
      device.heldToken!.complete();
      await cleanup;

      expect(device.unregistered, isEmpty);
      expect(device.deletes, 0);
    },
  );

  test(
    'a deletion held past the UI deadline: a different member registers only '
    'after the deletion completes, and receives the post-deletion token',
    () async {
      final auth = _Auth();
      addTearDown(auth.dispose);
      final device = _Device()..heldDelete = Completer<void>();
      auth.signIn('uid-a');
      await _settle();

      final cleanup = device.service().unregisterCurrentDevice();
      await _settle();
      expect(device.deletes, 1);

      auth.signOut();
      auth.signIn('uid-b');
      await _settle();
      final registration = device.service().registerCurrentDeviceForTest();
      await _settle();
      // Still held: the registration waits behind the deletion's lane slot.
      expect(device.registered, isEmpty);

      device.heldDelete!.complete();
      await cleanup;
      await registration;

      expect(device.unregistered, ['tok-1']);
      expect(device.registered, ['tok-2']);
      expect(device.registered, isNot(contains('tok-1')));
    },
  );

  test(
    'the same held deletion with the same member signing back in: the newer '
    'registration survives, and no stale token is registered',
    () async {
      final auth = _Auth();
      addTearDown(auth.dispose);
      final device = _Device()..heldDelete = Completer<void>();
      auth.signIn('uid-a');
      await _settle();

      final cleanup = device.service().unregisterCurrentDevice();
      await _settle();
      auth.signOut();
      auth.signIn('uid-a');
      await _settle();
      final registration = device.service().registerCurrentDeviceForTest();
      await _settle();
      expect(device.registered, isEmpty);

      device.heldDelete!.complete();
      await cleanup;
      await registration;

      expect(device.registered, ['tok-2']);
      expect(device.registered, isNot(contains('tok-1')));
    },
  );
}
