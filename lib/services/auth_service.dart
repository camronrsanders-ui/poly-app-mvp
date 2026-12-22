import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'auth_session_generation.dart';
import 'push_notification_service.dart';

/// How long sign-out waits for the best-effort device unregister.
const Duration pushUnregisterDeadline = Duration(seconds: 5);

class AuthService {
  AuthService({
    FirebaseAuth? auth,
    FirebaseFirestore? firestore,
    PushNotificationService Function()? pushServiceFactory,
  })  : _auth = auth ?? FirebaseAuth.instance,
        _firestore = firestore ?? FirebaseFirestore.instance,
        _pushServiceFactory = pushServiceFactory ?? _defaultPushService;

  static PushNotificationService _defaultPushService() =>
      PushNotificationService();

  final FirebaseAuth _auth;
  final FirebaseFirestore _firestore;
  final PushNotificationService Function() _pushServiceFactory;

  /// Every transition is counted into the shared session generation. The
  /// session gate is the one subscriber, so each event is counted once.
  Stream<User?> get authStateChanges =>
      observedAuthStates(_auth.authStateChanges());
  User? get currentUser => _auth.currentUser;

  Future<UserCredential> signUp(
      {required String email, required String password}) async {
    final credential = await _auth.createUserWithEmailAndPassword(
      email: email.trim(),
      password: password,
    );
    final user = credential.user;
    if (user == null) return credential;

    try {
      await _firestore.collection('users').doc(user.uid).set({
        'uid': user.uid,
        'email': user.email ?? email.trim(),
        'createdAt': FieldValue.serverTimestamp(),
        'onboardingComplete': false,
        'lastActiveAt': FieldValue.serverTimestamp(),
        'accountStatus': 'active',
        // New accounts begin unable to create/read member content. The
        // pre-onboarding compliance gate must record current 18+ and UGC-policy
        // acceptance before Firestore member paths become available.
        'adultAccessApproved': false,
      }, SetOptions(merge: true));
    } catch (_) {
      // Account creation is two-system work (Auth + Firestore). If the account
      // record cannot be created, roll back the brand-new Auth user so the
      // person is not left signed into an unusable orphan account.
      try {
        await user.delete();
      } catch (_) {
        await _auth.signOut();
      }
      rethrow;
    }
    return credential;
  }

  Future<UserCredential> signIn(
      {required String email, required String password}) async {
    final credential = await _auth.signInWithEmailAndPassword(
      email: email.trim(),
      password: password,
    );
    final uid = credential.user?.uid;
    if (uid == null) return credential;

    try {
      final ref = _firestore.collection('users').doc(uid);
      final account = await ref.get();
      final data = account.data();
      final status = data?['accountStatus']?.toString() ?? '';
      final deletionPending =
          status == 'paused' && data?['deletionRequestedAt'] != null;

      if (!account.exists || (status != 'active' && !deletionPending)) {
        await _auth.signOut();
        throw StateError('This Polycircle account is unavailable.');
      }

      if (status == 'active') {
        await ref.update({
          'lastActiveAt': FieldValue.serverTimestamp(),
        });
      }
      // A paused account is allowed to remain authenticated only when a trusted
      // deleteMyAccount attempt previously recorded deletionRequestedAt. The
      // session gate routes it to deletion recovery, never back into the app.
    } catch (_) {
      // Fail closed when the trusted account record cannot be validated.
      if (_auth.currentUser?.uid == uid) {
        await _auth.signOut();
      }
      rethrow;
    }
    return credential;
  }

  Future<void> sendPasswordReset(String email) =>
      _auth.sendPasswordResetEmail(email: email.trim());

  Future<void> signOut() async {
    // The session this exit belongs to. Everything below is checked against it.
    final generation = AuthSessionGeneration.instance.current;

    // Stop pushes to this device before the session ends (X7). The unregister
    // is best-effort, and the UI does not wait on it forever. Future.timeout
    // never cancels the work it times out: the cleanup keeps running after the
    // wait gives up. Its own steps are fenced by the session generation, and
    // the device-token lane orders them, so the deadline only bounds how long
    // sign-out waits. It does not bound the cleanup or make it harmless.
    try {
      await _pushServiceFactory()
          .unregisterCurrentDevice()
          .timeout(pushUnregisterDeadline);
    } catch (_) {
      // Hygiene only: never a gate on signing out.
    }

    // Fence: if a newer session started while this exit waited, this exit must
    // not sign out that session. The check and the native call have no await
    // between them, so no transition can land between them. Once the native
    // sign-out is invoked, the SDK call cannot be cancelled. Its effect on the
    // platform is not fenced by this code.
    if (AuthSessionGeneration.instance.current != generation) return;
    await _auth.signOut();
  }
}
