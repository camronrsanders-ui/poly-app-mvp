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
Future<T> callWithAuthRecovery<T>(
  Future<T> Function() attempt, {
  FirebaseAuth? auth,
}) async {
  final resolvedAuth = auth ?? FirebaseAuth.instance;
  if (resolvedAuth.currentUser == null) {
    final user = await _awaitSignedInUser(resolvedAuth);
    if (user == null) {
      throw StateError('No signed-in user.');
    }
  }
  try {
    return await attempt();
  } on FirebaseFunctionsException catch (error) {
    if (error.code != 'unauthenticated') rethrow;
    await Future<void>.delayed(authRecoveryRetryDelay);
    return attempt();
  }
}

Future<User?> _awaitSignedInUser(FirebaseAuth auth) async {
  try {
    return await auth
        .authStateChanges()
        .firstWhere((user) => user != null)
        .timeout(authRecoveryWait);
  } on TimeoutException {
    return null;
  }
}
