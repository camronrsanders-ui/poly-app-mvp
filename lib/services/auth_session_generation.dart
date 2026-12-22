import 'package:firebase_auth/firebase_auth.dart' show User;

/// The app's one notion of "which signed-in session is this".
///
/// The generation advances once per auth state transition: each event that the
/// auth state stream delivers (sign-in, sign-out, member switch, and a sign-out
/// followed by a sign-in of the same uid). It is never advanced by reading
/// `currentUser`. firebase_auth 6.5.7 builds a fresh `User` wrapper on every
/// non-null read, so a wrapper's identity says nothing about the session, but
/// the generation stays the same across any number of reads.
///
/// Every session-scoped check in the app reads this one source: the session
/// gate's exit, the push service's token operations and the native sign-out
/// fence in `AuthService.signOut`.
///
/// Wiring: the generation is driven by [observedAuthStates]. `AuthService`
/// applies it to its auth stream, and the session gate subscribes to that
/// stream for the life of the app. Keep a single subscriber per auth stream,
/// or each delivered event is counted more than once.
class AuthSessionGeneration {
  AuthSessionGeneration._();

  static final AuthSessionGeneration instance = AuthSessionGeneration._();

  int _current = 0;
  bool _signedIn = false;

  /// The generation of the session that is current now.
  int get current => _current;

  /// Whether the last delivered transition left someone signed in.
  bool get signedIn => _signedIn;

  /// Called once for each auth state transition, and only from
  /// [observedAuthStates]. Tests drive transitions through that same path.
  void observeTransition({required bool signedIn}) {
    _current += 1;
    _signedIn = signedIn;
  }
}

/// Passes [source] through unchanged, and advances the generation once for
/// each event it delivers. The generation therefore moves before any listener
/// sees the transition.
Stream<User?> observedAuthStates(Stream<User?> source) {
  return source.map((user) {
    AuthSessionGeneration.instance.observeTransition(signedIn: user != null);
    return user;
  });
}
