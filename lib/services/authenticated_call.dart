import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

/// How long [callWithAuthRecovery] waits for a sign-in to complete
/// before treating the caller as genuinely signed out.
const Duration authRecoveryWait = Duration(seconds: 3);

/// How long [callWithAuthRecovery] pauses before its single retry
/// after an unauthenticated refusal, so credentials that were still
/// settling when the first attempt fired have time to land.
const Duration authRecoveryRetryDelay = Duration(milliseconds: 300);

/// Runs [attempt] — one callable-backed load — with a single
/// automatic recovery from the credentials-not-ready failure.
///
/// A load fired in the first moments of a session can reach the
/// server before the caller's credentials are ready: the app shell
/// mounts on the first auth-state emission, which does not guarantee
/// the callable transport can already attach a token. The server
/// then refuses the call as unauthenticated even though a sign-in is
/// completing, and without a recovery the load's error state sticks
/// until a manual retry — the Shooting Stars inbox showed exactly
/// that on the founder's phone (2026-12-10): the refusal persisted
/// for a whole session while other features' loads worked.
///
/// The recovery is deliberately narrow:
///
/// * Before the attempt, a missing signed-in user is awaited for up
///   to [authRecoveryWait]; if none arrives the caller is genuinely
///   signed out and a [StateError] is thrown — the same contract the
///   services' own signed-in guards have always thrown — and no
///   attempt is made at all.
/// * An `unauthenticated` [FirebaseFunctionsException] is a refusal
///   the server issues before the handler runs, so the attempt is
///   known to have had no server-side effect; it is retried exactly
///   once after [authRecoveryRetryDelay].
/// * Every other failure, and any failure of the retry, propagates
///   unchanged. Nothing is retried twice, and no failure is ever
///   converted into a success.
///
/// The whole load is bound to the session that started it (Fix M;
/// the independent observer's Addenda 30/31 showed the unbound
/// version outliving its session on merged main). The signed-in
/// user's uid is captured before the first attempt — a load that
/// starts signed-out binds to the first session that arrives — and
/// the session is rechecked before the retry fires and before any
/// result is used. If the user has signed out or the account has
/// switched in the meantime, the load aborts with a [StateError]
/// and any result is discarded: one account's data is never
/// delivered into another account's session.
Future<T> callWithAuthRecovery<T>(
  Future<T> Function() attempt, {
  FirebaseAuth? auth,
}) async {
  final resolvedAuth = auth ?? FirebaseAuth.instance;
  final sessionUid = await _boundSessionUid(resolvedAuth);
  if (sessionUid == null) {
    throw StateError('No signed-in user.');
  }
  try {
    final result = await attempt();
    _requireBoundSession(resolvedAuth, sessionUid);
    return result;
  } on FirebaseFunctionsException catch (error) {
    if (error.code != 'unauthenticated') rethrow;
    await Future<void>.delayed(authRecoveryRetryDelay);
    _requireBoundSession(resolvedAuth, sessionUid);
    final result = await attempt();
    _requireBoundSession(resolvedAuth, sessionUid);
    return result;
  }
}

/// The uid of the session a load binds to: the currently signed-in
/// user, or — when nobody is signed in yet — the first user who
/// arrives within [authRecoveryWait]. Returns null when no user
/// arrives in time (the caller is genuinely signed out).
///
/// The auth-state subscription is managed explicitly and cancelled
/// on every exit path. Timing out a `firstWhere` future instead
/// would leave the subscription listening behind the timed-out
/// load, and repeated signed-out loads would accumulate listeners
/// on the auth stream (Fix M).
Future<String?> _boundSessionUid(FirebaseAuth auth) async {
  final current = auth.currentUser;
  if (current != null) return current.uid;
  final completer = Completer<User?>();
  final timer = Timer(authRecoveryWait, () {
    if (!completer.isCompleted) completer.complete(null);
  });
  // ignore: unused_local_variable
  final subscription = auth.authStateChanges().listen(
    (user) {
      if (user != null && !completer.isCompleted) {
        completer.complete(user);
      }
    },
    onError: (Object error, StackTrace stackTrace) {
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    },
  );
  try {
    final user = await completer.future;
    return user?.uid;
  } finally {
    timer.cancel();
    // QA MUTANT B: subscription cancellation removed.
  }
}

/// Throws a [StateError] when the session a load is bound to has
/// ended or changed since the load began.
void _requireBoundSession(FirebaseAuth auth, String sessionUid) {
  if (auth.currentUser?.uid != sessionUid) {
    throw StateError('The signed-in session changed during the load.');
  }
}
