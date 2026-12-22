import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'config/compliance_policy.dart';
import 'config/firebase_runtime.dart';
import 'screens/auth/login_screen.dart';
import 'screens/auth/signup_screen.dart';
import 'screens/compliance/compliance_gate_screen.dart';
import 'screens/compliance/compliance_recovery.dart';
import 'screens/main_shell.dart';
import 'screens/onboarding/onboarding_screen.dart';
import 'services/account_service.dart';
import 'services/auth_service.dart';
import 'services/auth_session_generation.dart';
import 'services/age_assurance_service.dart';
import 'services/profile_service.dart';
import 'theme/app_theme.dart';

typedef DeleteAccountAction = Future<void> Function();

const bool _acceptanceAdultSignalEnabled = bool.fromEnvironment(
  'POLYCIRCLE_ACCEPTANCE_ADULT_SIGNAL',
  defaultValue: false,
);

Future<AgeAssuranceResult> _requestAcceptanceAdultSignal() async {
  final method = defaultTargetPlatform == TargetPlatform.android
      ? 'play_age_signals'
      : 'apple_declared_age_range';
  return AgeAssuranceResult(
    decision: AgeAssuranceDecision.adult,
    method: method,
    lowerBound: polycircleMinimumAge,
    platformStatus: 'shared',
    platformSource: 'local_emulator',
    regulatedRegion: false,
  );
}

class PolycircleApp extends StatelessWidget {
  const PolycircleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Polycircle',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: ThemeMode.system,
      builder: (context, child) {
        final content = child ?? const SizedBox.shrink();
        if (!kDebugMode || !useFirebaseEmulators) return content;
        return Banner(
          message: 'LOCAL FIREBASE',
          location: BannerLocation.topEnd,
          child: content,
        );
      },
      home: const SessionGate(),
    );
  }
}

/// Routes a signed-in session by its trusted account record.
///
/// Public only so tests can drive it with fakes. Production builds it with no
/// arguments (see [PolycircleApp]); every parameter defaults to the real
/// service or screen, so behaviour without them is unchanged.
@visibleForTesting
class SessionGate extends StatefulWidget {
  const SessionGate({
    super.key,
    this.authService,
    this.profileService,
    this.onboardingBuilder,
    this.shellBuilder,
    this.requestAdultSignal,
    this.recordPolicyAcceptance,
    this.birthDatePicker,
    this.signOutTimeout = complianceSignOutTimeout,
  });

  final AuthService? authService;
  final ProfileService? profileService;
  final WidgetBuilder? onboardingBuilder;
  final WidgetBuilder? shellBuilder;
  final AdultSignalRequester? requestAdultSignal;
  final PolicyAcceptanceRecorder? recordPolicyAcceptance;
  final BirthDatePicker? birthDatePicker;
  final Duration signOutTimeout;

  @override
  State<SessionGate> createState() => _SessionGateState();
}

/// Shown while the sign-out is pending or unconfirmed. Never a success message.
const String _signOutUnconfirmedMessage =
    'We could not finish signing out, so you may still be signed in. Check your connection and tap Sign out again.';

/// One underlying `AuthService.signOut()` call, owned by the session gate.
/// Joining an attempt never starts a second underlying call.
class _SignOutAttempt {
  _SignOutAttempt({required this.uid, required this.generation});

  /// The member who was signed in when the exit started.
  final String? uid;

  /// The shared session generation when the exit started. Its own sign-out
  /// adds one transition; any later transition belongs to a newer session.
  final int generation;
  Future<void>? underlying;
  bool finished = false;
  bool timedOut = false;
  Object? failure;

  /// True while the exit must not be shown as a success.
  bool get unconfirmed => timedOut || failure != null;
}

class _SessionGateState extends State<SessionGate> {
  late final AuthService _auth = widget.authService ?? AuthService();
  late final ProfileService _profiles =
      widget.profileService ?? ProfileService();
  bool _showSignUp = false;
  int _refresh = 0;

  // The session's one sign-out, if any. Member routing is suppressed while it
  // is pending, so a compliant emission cannot reach onboarding or the shell.
  _SignOutAttempt? _exit;

  // One auth stream for the life of this gate. Re-subscribing it on every
  // rebuild would show the loading screen and tear down the compliance gate
  // whenever the account watch is refreshed.
  late final Stream<User?> _authChanges = _auth.authStateChanges;

  // Compliance recovery is owned here, not by the gate screen, so the bounded
  // wait and any Retry survive the account watch being re-subscribed.
  final ComplianceRecovery _recovery = ComplianceRecovery();

  @override
  void dispose() {
    _recovery.dispose();
    super.dispose();
  }

  /// Ends any open compliance recovery once this frame is done. Only the
  /// compliance gate shows recovery, so a branch that leaves the gate must not
  /// keep a wait running. Done after the frame, never while building.
  void _endRecoveryAfterFrame() {
    if (!_recovery.active) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _recovery.invalidate();
    });
  }

  /// Starts, or joins, the one underlying sign-out for the current session.
  /// Throws when the exit is not confirmed in time or fails, so the gate can
  /// show its own message. The exit itself stays owned here.
  Future<void> _requestSignOut() async {
    final uid = _auth.currentUser?.uid;
    var attempt = _exit;
    // A null user inside the same-session window is this exit's own
    // sign-out, not a different member, so a retry joins it. A different
    // member's transition moves the generation past that window.
    final reusable = attempt != null &&
        attempt.failure == null &&
        (uid == null || uid == attempt.uid) &&
        _stillSameSession(attempt);
    if (!reusable) {
      // Any recovery still running belongs to the session that is ending.
      _recovery.invalidate();
      attempt = _SignOutAttempt(
        uid: uid,
        generation: AuthSessionGeneration.instance.current,
      );
      _exit = attempt;
      attempt.underlying = _runSignOut(attempt);
    }
    attempt.timedOut = false;
    if (mounted) setState(() {});
    try {
      await attempt.underlying!.timeout(widget.signOutTimeout);
    } on TimeoutException {
      // The underlying call is not cancelled. It stays the one exit in flight,
      // and the next tap joins it rather than starting a second one.
      attempt.timedOut = true;
      if (mounted) setState(() {});
      rethrow;
    }
    final failure = attempt.failure;
    if (failure != null) throw failure;
  }

  Future<void> _runSignOut(_SignOutAttempt attempt) async {
    try {
      await _auth.signOut();
    } catch (error) {
      attempt.failure = error;
    }
    attempt.finished = true;
    // An attempt superseded by a newer one must not write over it.
    if (!mounted || !identical(_exit, attempt)) return;
    if (attempt.failure == null) _exit = null;
    setState(() {});
  }

  /// Sign-out entry for screens that report their own failure. A failed exit
  /// is shown by the session, so this never throws into a button handler.
  Future<void> _signOutFromScreen() async {
    try {
      await _requestSignOut();
    } catch (_) {
      // The unconfirmed-exit screen carries the message and the retry.
    }
  }

  /// True while no transition has happened since [attempt] started, apart from
  /// the one its own sign-out causes. Any other transition is a newer session.
  bool _stillSameSession(_SignOutAttempt attempt) =>
      AuthSessionGeneration.instance.current <= attempt.generation + 1;

  /// The exit that governs what is shown for [user], or null when none does.
  _SignOutAttempt? _governingExit(User? user) {
    final exit = _exit;
    if (exit == null || !_stillSameSession(exit)) return null;
    if (user != null && user.uid != exit.uid) return null;
    return exit;
  }

  Widget _complianceGate(User user) {
    final useAcceptanceAdultSignal =
        kDebugMode && useFirebaseEmulators && _acceptanceAdultSignalEnabled;
    AdultSignalRequester? adultSignal = widget.requestAdultSignal;
    if (adultSignal == null && useAcceptanceAdultSignal) {
      adultSignal = _requestAcceptanceAdultSignal;
    }
    return ComplianceGateScreen(
      onSignOut: _requestSignOut,
      requestAdultSignal: adultSignal,
      recordPolicyAcceptance: widget.recordPolicyAcceptance,
      birthDatePicker: widget.birthDatePicker,
      recovery: _recovery,
      // If the live account stream is late or silent after a successful
      // acceptance, the gate reads the saved account from the server and asks
      // this session gate to re-subscribe. The callable's answer alone never
      // advances the member: the account record stays the only authority.
      checkSavedCompliance: () async {
        final saved = await _profiles.getAccountFromServer(user.uid);
        return accountHasCurrentCompliance(saved);
      },
      onAccountRefresh: () {
        if (!mounted || _auth.currentUser?.uid != user.uid) return;
        setState(() => _refresh++);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: _authChanges,
      builder: (context, authSnapshot) {
        if (authSnapshot.connectionState == ConnectionState.waiting) {
          return const _LoadingScreen();
        }
        if (authSnapshot.hasError) {
          return _SessionErrorScreen(
            onRetry: () => setState(() => _refresh++),
            onSignOut: _signOutFromScreen,
            debugError: authSnapshot.error,
          );
        }
        final user = authSnapshot.data;
        _recovery.bindTo(user?.uid);
        final exit = _governingExit(user);
        if (exit != null && (!exit.finished || exit.unconfirmed)) {
          // No member routing while the exit is pending. A compliant emission
          // during the hold must not reach onboarding or the shell.
          return _SignOutHoldScreen(
            unconfirmed: exit.unconfirmed,
            onRetry: () => unawaited(_signOutFromScreen()),
          );
        }
        if (user == null) {
          return _showSignUp
              ? SignUpScreen(
                  onShowLogin: () => setState(() => _showSignUp = false))
              : LoginScreen(
                  onShowSignUp: () => setState(() => _showSignUp = true));
        }

        // Watch the trusted account document rather than checking it only once
        // at login. A suspension, ban, deletion pause, compliance change, or
        // onboarding completion therefore removes or advances the app shell as
        // soon as Firestore delivers the authoritative change. Backend rules
        // remain the final enforcement boundary if the device is offline.
        return StreamBuilder<Map<String, dynamic>?>(
          key: ValueKey('${user.uid}-$_refresh'),
          stream: _profiles.watchAccount(user.uid),
          builder: (context, accountSnapshot) {
            if (accountSnapshot.connectionState == ConnectionState.waiting) {
              // A re-subscribed account watch starts out waiting. Keep the
              // compliance recovery on screen rather than a spinner with no
              // exit.
              if (_recovery.active) return _complianceGate(user);
              return const _LoadingScreen();
            }
            if (accountSnapshot.hasError) {
              _endRecoveryAfterFrame();
              return _SessionErrorScreen(
                onRetry: () => setState(() => _refresh++),
                onSignOut: _signOutFromScreen,
                debugError: accountSnapshot.error,
              );
            }

            final account = accountSnapshot.data;
            if (account == null && _recovery.active) {
              return _complianceGate(user);
            }
            if (account == null) {
              return _SessionErrorScreen(
                onRetry: () => setState(() => _refresh++),
                onSignOut: _signOutFromScreen,
                debugError: StateError('Account record is unavailable.'),
              );
            }

            final status = account['accountStatus']?.toString() ?? '';
            final deletionPending =
                status == 'paused' && account['deletionRequestedAt'] != null;
            if (deletionPending) {
              _endRecoveryAfterFrame();
              return DeletionRecoveryScreen(
                onFinished: _signOutFromScreen,
                onSignOut: _signOutFromScreen,
              );
            }
            if (status != 'active') {
              _endRecoveryAfterFrame();
              return _AccountUnavailableScreen(onSignOut: _signOutFromScreen);
            }
            if (!accountHasCurrentCompliance(account)) {
              return _complianceGate(user);
            }
            // Compliance has arrived, so any recovery still open is finished.
            _endRecoveryAfterFrame();
            if (account['onboardingComplete'] != true) {
              final onboardingBuilder = widget.onboardingBuilder;
              if (onboardingBuilder != null) return onboardingBuilder(context);
              return const OnboardingScreen(onComplete: _noop);
            }
            final shellBuilder = widget.shellBuilder;
            if (shellBuilder != null) return shellBuilder(context);
            return const MainShell();
          },
        );
      },
    );
  }
}

void _noop() {}

/// Holds the screen while the session's sign-out is pending, or after it could
/// not be confirmed. Shows no member content and no success.
class _SignOutHoldScreen extends StatelessWidget {
  const _SignOutHoldScreen({required this.unconfirmed, required this.onRetry});

  final bool unconfirmed;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: unconfirmed
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(_signOutUnconfirmedMessage,
                        textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: onRetry,
                      child: const Text('Sign out'),
                    ),
                  ],
                )
              : const Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 16),
                    Text('Signing out…'),
                  ],
                ),
        ),
      ),
    );
  }
}

class _LoadingScreen extends StatelessWidget {
  const _LoadingScreen();
  @override
  Widget build(BuildContext context) => const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
}

@visibleForTesting
class DeletionRecoveryScreen extends StatefulWidget {
  const DeletionRecoveryScreen({
    super.key,
    required this.onFinished,
    required this.onSignOut,
    this.deleteAccount,
  });

  final Future<void> Function() onFinished;
  final Future<void> Function() onSignOut;
  final DeleteAccountAction? deleteAccount;

  @override
  State<DeletionRecoveryScreen> createState() => _DeletionRecoveryScreenState();
}

class _DeletionRecoveryScreenState extends State<DeletionRecoveryScreen> {
  late final DeleteAccountAction _deleteAccount;
  bool _working = false;
  String? _error;

  @override
  void initState() {
    super.initState();

    final injectedDelete = widget.deleteAccount;
    if (injectedDelete != null) {
      _deleteAccount = injectedDelete;
    } else {
      final account = AccountService();
      _deleteAccount = account.deleteMyAccount;
    }
  }

  Future<void> _finishDeletion() async {
    if (_working) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await _deleteAccount();
      await widget.onFinished();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _working = false;
        _error =
            'Deletion is still pending. Please try again. If your sign-in is no longer recent, sign out and sign back in first.';
      });
      if (kDebugMode) {
        debugPrint('Pending account deletion retry failed: $error');
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.delete_forever_outlined, size: 60),
                  const SizedBox(height: 16),
                  Text('Account deletion is pending',
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 10),
                  const Text(
                    'Your account is paused and cannot use Polycircle while deletion cleanup is unfinished. Finish the cleanup below or sign out and sign back in to refresh your security check.',
                    textAlign: TextAlign.center,
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 14),
                    Text(_error!, textAlign: TextAlign.center),
                  ],
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: _working ? null : _finishDeletion,
                    child: _working
                        ? const SizedBox.square(
                            dimension: 20,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('Finish deleting my account'),
                  ),
                  TextButton(
                    onPressed: _working ? null : () async => widget.onSignOut(),
                    child: const Text('Sign out'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
}

class _AccountUnavailableScreen extends StatelessWidget {
  const _AccountUnavailableScreen({required this.onSignOut});
  final Future<void> Function() onSignOut;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.lock_outline, size: 56),
                  const SizedBox(height: 16),
                  Text('This account is unavailable',
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 8),
                  const Text(
                    'This account cannot use Polycircle in its current state.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 18),
                  FilledButton(
                    onPressed: () async => onSignOut(),
                    child: const Text('Sign out'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
}

class _SessionErrorScreen extends StatelessWidget {
  const _SessionErrorScreen({
    required this.onRetry,
    required this.onSignOut,
    this.debugError,
  });

  final VoidCallback onRetry;
  final Future<void> Function() onSignOut;
  final Object? debugError;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.cloud_off_outlined, size: 56),
                const SizedBox(height: 16),
                Text(
                  'We could not load your account right now.',
                  style: Theme.of(context).textTheme.titleMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                const Text(
                  'Check your connection and try again. You can also sign out and return to the login screen.',
                  textAlign: TextAlign.center,
                ),
                if (kDebugMode && debugError != null) ...[
                  const SizedBox(height: 12),
                  SelectableText(
                    debugError.toString(),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: 20),
                FilledButton(
                    onPressed: onRetry, child: const Text('Try again')),
                TextButton(
                  onPressed: () async => onSignOut(),
                  child: const Text('Sign out'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
