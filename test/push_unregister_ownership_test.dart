import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/services/push_notification_service.dart';

/// Fakes for the device and the server. [session] stands for the signed-in
/// session: a fresh sign-in is a fresh object, even for the same uid.
class _Rig {
  _Rig() {
    session = firstSession;
  }

  final Object firstSession = Object();
  Object? session;

  /// Sessions that were current when a server call or a token deletion ran.
  final List<Object?> callableSessions = [];
  final List<Object?> deleteSessions = [];

  Completer<String?>? heldToken;
  Completer<void>? heldCallable;
  Completer<void>? heldDelete;

  PushNotificationService service() => PushNotificationService(
        currentSessionOverride: () => session,
        tokenOverride: () => heldToken?.future ?? Future.value('tok-first'),
        callableOverride: (name, data) async {
          callableSessions.add(session);
          await heldCallable?.future;
        },
        deleteTokenOverride: () async {
          deleteSessions.add(session);
          await heldDelete?.future;
        },
      );
}

/// Lets queued microtasks and already-complete futures run.
Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 5));

void main() {
  test(
    'a token read that finishes after another member signs in calls no server '
    'function and deletes no token',
    () async {
      final rig = _Rig();
      rig.heldToken = Completer<String?>();
      final cleanup = rig.service().unregisterCurrentDevice();
      await _settle();

      rig.session = Object(); // the next member signs in
      rig.heldToken!.complete('tok-first');
      await cleanup;

      expect(rig.callableSessions, isEmpty);
      expect(rig.deleteSessions, isEmpty);
    },
  );

  test(
    'an unregister call that is still running when another member signs in '
    'cannot be followed by a token deletion under that member',
    () async {
      final rig = _Rig();
      rig.heldCallable = Completer<void>();
      final cleanup = rig.service().unregisterCurrentDevice();
      await _settle();
      expect(rig.callableSessions, hasLength(1));

      rig.session = Object(); // next member signs in while the call is held
      rig.heldCallable!.complete();
      await cleanup;

      // The call began while the first member still owned the device, and it
      // is the only server call. No deletion runs under the next member.
      expect(
        rig.callableSessions.every((s) => identical(s, rig.firstSession)),
        isTrue,
      );
      expect(rig.deleteSessions, isEmpty);
    },
  );

  test(
    'the same member signing back in is a new session, so the old cleanup '
    'deletes nothing',
    () async {
      final rig = _Rig();
      rig.heldToken = Completer<String?>();
      final cleanup = rig.service().unregisterCurrentDevice();
      await _settle();

      rig.session = Object(); // same uid, new sign-in
      rig.heldToken!.complete('tok-first');
      await cleanup;

      expect(rig.callableSessions, isEmpty);
      expect(rig.deleteSessions, isEmpty);
    },
  );

  test(
    'while the same member stays signed in, cleanup unregisters once and then '
    'deletes the device token',
    () async {
      final rig = _Rig();
      await rig.service().unregisterCurrentDevice();

      expect(rig.callableSessions, hasLength(1));
      expect(identical(rig.callableSessions.single, rig.firstSession), isTrue);
      expect(rig.deleteSessions, hasLength(1));
      expect(identical(rig.deleteSessions.single, rig.firstSession), isTrue);
    },
  );

  // Not expressed here: that a registration queued behind a held deletion runs
  // after it. Registration is reached only through syncTokenIfPermitted, which
  // needs a FirebaseMessaging permission fake this seam does not provide.
  // Against head that ordering is therefore unproven by test.
}
