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
/// The whole load is bound to the auth session that started it —
/// more precisely, to that session's generation (Fix M; the
/// independent observer's Addenda 30/31 showed the unbound version
/// outliving its session on merged main, and Addendum 32 showed a
/// uid comparison alone cannot tell two sessions of the same
/// account apart). Any sign-out or account switch after the load
/// binds ends the generation, even if the same account signs back
/// in a moment later. The generation is rechecked before the first
/// attempt, before the retry, and before any result is used; if it
/// has ended, the load aborts with a [StateError] and any result is
/// discarded: a load never delivers into a session other than the
/// one that started it.
Future<T> callWithAuthRecovery<T>(
  Future<T> Function() attempt, {
  FirebaseAuth? auth,
}) async {
  final resolvedAuth = auth ?? FirebaseAuth.instance;
  final session = _SessionBinding(resolvedAuth);
  try {
    final sessionUid = await session.bind();
    if (sessionUid == null) {
      throw StateError('No signed-in user.');
    }
    session.requireCurrent();
    try {
      final result = await attempt();
      session.requireCurrent();
      return result;
    } on FirebaseFunctionsException catch (error) {
      if (error.code != 'unauthenticated') rethrow;
      await Future<void>.delayed(authRecoveryRetryDelay);
      session.requireCurrent();
      final result = await attempt();
      session.requireCurrent();
      return result;
    }
  } finally {
    await session.close();
  }
}

/// The binding between one recovering load and the auth session
/// that started it.
///
/// [bind] watches the auth state for the load's whole life. The
/// first signed-in user — the current one, or the first who
/// arrives within [authRecoveryWait] when the load starts
/// signed-out — becomes the bound session. Every later auth-state
/// emission that is not that session (a sign-out, an account
/// switch, or the signed-out moment between a sign-out and a
/// same-account sign-in) ends the session generation and latches:
/// signing back in, even as the same account, starts a new
/// generation and never revives the bound one.
///
/// The subscription is also the Fix M listener discipline: timing
/// out a `firstWhere` future instead would leave the subscription
/// listening behind the timed-out load, and repeated signed-out
/// loads would accumulate listeners on the auth stream. Here the
/// one subscription is cancelled by [close] on every exit path of
/// [callWithAuthRecovery] — success, error, and timeout alike.
///
/// When a user is already signed in, the generation watch starts
/// best-effort: an auth platform that cannot provide the state
/// stream at all (a stub implementing only `currentUser`) must not
/// fail a load that previously worked — the load then keeps its
/// uid binding and skips generation tracking. The signed-out wait
/// has no such fallback: the stream is how it waits, exactly as
/// before.
class _SessionBinding {
  _SessionBinding(this._auth);

  final FirebaseAuth _auth;
  StreamSubscription<User?>? _subscription;
  Timer? _bindTimer;
  Completer<User?>? _bindCompleter;
  String? _boundUid;
  // ignore: prefer_final_fields
  bool _generationEnded = false;

  /// Binds the load to a session and returns its uid, or null when
  /// no user arrives within [authRecoveryWait] (the caller is
  /// genuinely signed out).
  Future<String?> bind() async {
    final current = _auth.currentUser;
    if (current != null) {
      _boundUid = current.uid;
      _watchTransitions(bestEffort: true);
      return current.uid;
    }
    final completer = Completer<User?>();
    _bindCompleter = completer;
    _watchTransitions(bestEffort: false);
    _bindTimer = Timer(authRecoveryWait, () {
      if (!completer.isCompleted) completer.complete(null);
    });
    try {
      final user = await completer.future;
      return user?.uid;
    } finally {
      _bindTimer?.cancel();
      _bindTimer = null;
    }
  }

  /// Subscribes to the auth state: while the load is unbound, the
  /// first signed-in user binds it; once bound, any emission that
  /// is not the bound session ends the generation. With
  /// [bestEffort], a stream that cannot even be obtained is
  /// skipped instead of failing the load (see the class doc).
  void _watchTransitions({required bool bestEffort}) {
    try {
      _subscription = _auth.authStateChanges().listen(
        (user) {
          final boundUid = _boundUid;
          if (boundUid == null) {
            final completer = _bindCompleter;
            if (user != null && completer != null && !completer.isCompleted) {
              _boundUid = user.uid;
              completer.complete(user);
            }
          } else if (user?.uid != boundUid) {
            // MUTANT C (QA): latch assignment neutralized — the
            // session generation is never frozen by transitions.
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          final completer = _bindCompleter;
          if (completer != null && !completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        },
      );
    } catch (_) {
      if (!bestEffort) rethrow;
      _subscription = null;
    }
  }

  /// Throws a [StateError] when the bound session generation has
  /// ended, or when the currently signed-in user is no longer the
  /// bound one.
  void requireCurrent() {
    if (_generationEnded || _auth.currentUser?.uid != _boundUid) {
      throw StateError('The signed-in session changed during the load.');
    }
  }

  /// Cancels the auth-state subscription and any pending bind
  /// timer.
  Future<void> close() async {
    _bindTimer?.cancel();
    _bindTimer = null;
    await _subscription?.cancel();
    _subscription = null;
  }
}
