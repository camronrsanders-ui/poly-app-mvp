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
  });

  final AuthService? authService;
  final ProfileService? profileService;
  final WidgetBuilder? onboardingBuilder;
  final WidgetBuilder? shellBuilder;
  final AdultSignalRequester? requestAdultSignal;
  final PolicyAcceptanceRecorder? recordPolicyAcceptance;
  final BirthDatePicker? birthDatePicker;

  @override
  State<SessionGate> createState() => _SessionGateState();
}

class _SessionGateState extends State<SessionGate> {
  late final AuthService _auth = widget.authService ?? AuthService();
  late final ProfileService _profiles =
      widget.profileService ?? ProfileService();
  bool _showSignUp = false;
  int _refresh = 0;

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

  Widget _complianceGate(User user) {
    final useAcceptanceAdultSignal =
        kDebugMode && useFirebaseEmulators && _acceptanceAdultSignalEnabled;
    AdultSignalRequester? adultSignal = widget.requestAdultSignal;
    if (adultSignal == null && useAcceptanceAdultSignal) {
      adultSignal = _requestAcceptanceAdultSignal;
    }
    return ComplianceGateScreen(
      onSignOut: _auth.signOut,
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
            onSignOut: _auth.signOut,
            debugError: authSnapshot.error,
          );
        }
        final user = authSnapshot.data;
        _recovery.bindTo(user?.uid);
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
                onSignOut: _auth.signOut,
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
                onSignOut: _auth.signOut,
                debugError: StateError('Account record is unavailable.'),
              );
            }

            final status = account['accountStatus']?.toString() ?? '';
            final deletionPending =
                status == 'paused' && account['deletionRequestedAt'] != null;
            if (deletionPending) {
              _endRecoveryAfterFrame();
              return DeletionRecoveryScreen(
                onFinished: _auth.signOut,
                onSignOut: _auth.signOut,
              );
            }
            if (status != 'active') {
              _endRecoveryAfterFrame();
              return _AccountUnavailableScreen(onSignOut: _auth.signOut);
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
