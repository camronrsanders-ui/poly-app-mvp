import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import '../../config/compliance_policy.dart';
import '../../services/age_assurance_service.dart';
import '../../services/compliance_service.dart';
import '../../theme/app_theme.dart';
import 'compliance_recovery.dart';

typedef AdultSignalRequester = Future<AgeAssuranceResult> Function();

typedef PolicyAcceptanceRecorder = Future<void> Function({
  required String ageAssuranceMethod,
  required String ageSignalStatus,
});

typedef BirthDatePicker = Future<DateTime?> Function(
  BuildContext context,
  DateTime? currentBirthDate,
);

/// Reads the member's own account record from the server (not the local
/// cache) and reports whether it already carries current adult-access
/// compliance. Throws when the server cannot be reached.
typedef SavedComplianceChecker = Future<bool> Function();

/// How long the native age-signal request may run before the gate takes
/// control back. That call can show a system consent sheet and wait on the
/// member, so the bound is generous: it exists to end a hung bridge, not to
/// hurry a person who is reading the prompt.
const Duration complianceAgeSignalTimeout = Duration(seconds: 90);

/// How long the client waits for the acceptance callable before treating its
/// outcome as unknown. The server normally answers in well under a second.
const Duration complianceRecorderTimeout = Duration(seconds: 20);

/// How long a sign-out may take before the gate reports that it did not
/// finish. The session's own cleanup is bounded separately, so this only
/// stops a hung call from trapping the member on this screen.
const Duration complianceSignOutTimeout = Duration(seconds: 15);

const String _saveFailedMessage =
    'We could not save your age and policy confirmation. Nothing was stored from your date of birth. Please try again.';

const String _signOutFailedMessage =
    'We could not finish signing out, so you may still be signed in. Check your connection and tap Sign out again.';

/// Whether [error] means the server (or this app's own validation) definitively
/// refused the acceptance, so nothing was saved.
///
/// Anything else (a client-side timeout, a dropped connection, a deadline, an
/// internal error) leaves the outcome unknown: the server may have saved the
/// acceptance after the client stopped waiting, so the gate checks the saved
/// account instead of claiming that nothing was stored.
bool isDefiniteAcceptanceRejection(Object error) {
  if (error is ArgumentError) return true;
  if (error is FirebaseFunctionsException) {
    switch (error.code) {
      case 'invalid-argument':
      case 'failed-precondition':
      case 'permission-denied':
      case 'unauthenticated':
        return true;
    }
  }
  return false;
}

enum _GatePhase { form, submitting }

/// The adult-access and community-rules gate.
///
/// The account document is the only authority on whether a member may enter:
/// this screen never advances on the callable's answer alone. After a
/// successful acceptance the recovery state (held by [recovery], which the
/// session gate keeps for the whole session) waits a bounded time for the
/// account stream. If that update is missed or late, Retry reads the saved
/// account from the server. Sign out is always available.
class ComplianceGateScreen extends StatefulWidget {
  const ComplianceGateScreen({
    super.key,
    required this.onSignOut,
    this.requestAdultSignal,
    this.recordPolicyAcceptance,
    this.birthDatePicker,
    this.checkSavedCompliance,
    this.onAccountRefresh,
    this.recovery,
    this.ageSignalTimeout = complianceAgeSignalTimeout,
    this.recorderTimeout = complianceRecorderTimeout,
    this.signOutTimeout = complianceSignOutTimeout,
  });

  final Future<void> Function() onSignOut;
  final AdultSignalRequester? requestAdultSignal;
  final PolicyAcceptanceRecorder? recordPolicyAcceptance;
  final BirthDatePicker? birthDatePicker;

  /// Reads the saved account from the server. When null the gate cannot verify
  /// a saved confirmation and stays guarded.
  final SavedComplianceChecker? checkSavedCompliance;

  /// Asks the parent session gate to re-subscribe to the account stream.
  final VoidCallback? onAccountRefresh;

  /// Owns the bounded wait and the Retry check. The session gate passes its
  /// own, so the state survives the account watch being re-subscribed. When
  /// omitted, the screen keeps its own.
  final ComplianceRecovery? recovery;

  final Duration ageSignalTimeout;
  final Duration recorderTimeout;
  final Duration signOutTimeout;

  @override
  State<ComplianceGateScreen> createState() => _ComplianceGateScreenState();
}

class _ComplianceGateScreenState extends State<ComplianceGateScreen> {
  AgeAssuranceService? _ageAssurance;
  ComplianceService? _compliance;
  ComplianceRecovery? _ownRecovery;

  DateTime? _birthDate;
  bool _acceptTerms = false;
  bool _acceptGuidelines = false;
  bool _blocked = false;
  String? _message;

  _GatePhase _phase = _GatePhase.form;

  // The sign-out in flight, if any. A repeat tap while it is pending is a
  // no-op. The token tells an abandoned attempt apart from the current one.
  Future<void>? _exitFuture;
  Object? _exitToken;

  ComplianceRecovery get _recovery =>
      widget.recovery ?? (_ownRecovery ??= ComplianceRecovery());

  bool get _exiting => _exitFuture != null;

  bool get _working => _phase == _GatePhase.submitting;

  bool get _formBusy => _working || _exiting;

  /// Whether [owner]'s [epoch] is still this screen's live attempt.
  bool _stillOwns(ComplianceRecovery owner, int epoch) =>
      mounted && identical(owner, _recovery) && owner.epoch == epoch;

  @override
  void dispose() {
    _ownRecovery?.dispose();
    super.dispose();
  }

  Future<void> _chooseBirthDate() async {
    final injectedPicker = widget.birthDatePicker;
    final DateTime? selected;
    if (injectedPicker != null) {
      selected = await injectedPicker(context, _birthDate);
    } else {
      final now = DateTime.now();
      final initial = DateTime(now.year - 25, now.month, now.day);
      selected = await showDatePicker(
        context: context,
        builder: (context, child) => AppTheme.darkModal(child!),
        initialDate: _birthDate ?? initial,
        firstDate: DateTime(now.year - 120, 1, 1),
        lastDate: now,
        helpText: 'Confirm your date of birth',
      );
    }
    if (selected != null && mounted) {
      setState(() {
        _birthDate = selected;
        _message = null;
        _blocked = false;
      });
    }
  }

  String _recordableSignalStatus(AgeAssuranceResult signal) {
    if (signal.confirmsAdult) {
      final raw = signal.platformStatus?.trim() ?? '';
      final safePlatformStatus = raw.isNotEmpty &&
              raw.length <= 48 &&
              RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(raw)
          ? raw
          : 'platform_confirmed';
      return 'adult:$safePlatformStatus';
    }

    // Fallback records only the coarse decision. Native/system error details are
    // not useful evidence of age and should not become durable account metadata.
    return 'self_attested:${signal.decision.name}';
  }

  void _returnToForm(String message) {
    setState(() {
      _phase = _GatePhase.form;
      _message = message;
    });
  }

  Future<void> _continue() async {
    if (_phase != _GatePhase.form || _exiting) return;
    final birthDate = _birthDate;
    if (birthDate == null) {
      setState(() => _message = 'Choose your date of birth to continue.');
      return;
    }
    final age = ageOnDate(birthDate, DateTime.now());
    if (age < polycircleMinimumAge) {
      setState(() {
        _blocked = true;
        _message = 'Polycircle is only available to adults age 18 and older.';
      });
      return;
    }
    if (!_acceptTerms || !_acceptGuidelines) {
      setState(() {
        _message =
            'You must accept both the Terms of Use and Community Guidelines before creating or sharing content.';
      });
      return;
    }

    final owner = _recovery;
    final epoch = owner.epoch;
    setState(() {
      _phase = _GatePhase.submitting;
      _message = null;
    });

    final AgeAssuranceResult signal;
    try {
      final injectedSignal = widget.requestAdultSignal;
      final Future<AgeAssuranceResult> pendingSignal;
      if (injectedSignal != null) {
        pendingSignal = injectedSignal();
      } else {
        _ageAssurance ??= AgeAssuranceService();
        pendingSignal = _ageAssurance!.requestAdultSignal();
      }
      signal = await pendingSignal.timeout(widget.ageSignalTimeout);
    } on TimeoutException {
      // The age check never answered. Nothing was recorded, and a missing
      // signal is never downgraded to self-attestation: return to the guarded
      // form so the member can try again.
      if (!_stillOwns(owner, epoch)) return;
      _returnToForm(
        'The age check is taking too long to respond. Please try again.',
      );
      return;
    } catch (_) {
      if (!_stillOwns(owner, epoch)) return;
      _returnToForm(_saveFailedMessage);
      return;
    }
    if (!_stillOwns(owner, epoch)) return;

    if (signal.confirmsMinor) {
      setState(() {
        _phase = _GatePhase.form;
        _blocked = true;
        _message =
            'Your device or app-store age signal indicates that this account is under 18, so Polycircle access is blocked.';
      });
      return;
    }

    if (signal.decision == AgeAssuranceDecision.verificationRequired) {
      _returnToForm(
        'Your app store requires age verification before Polycircle can continue. Complete the age-verification step in your app-store account, then try again.',
      );
      return;
    }

    // In a regulated region, do not downgrade a required platform check to a
    // self-attested fallback merely because sharing failed or was declined.
    if (signal.regulatedRegion && !signal.confirmsAdult) {
      _returnToForm(
        'Age assurance is required for this account or region. Complete the device age-sharing/verification step, then try again.',
      );
      return;
    }

    final method =
        signal.confirmsAdult ? signal.method : 'self_attested_dob_fallback';
    final status = _recordableSignalStatus(signal);

    try {
      final injectedRecorder = widget.recordPolicyAcceptance;
      final Future<void> pendingRecord;
      if (injectedRecorder != null) {
        pendingRecord = injectedRecorder(
          ageAssuranceMethod: method,
          ageSignalStatus: status,
        );
      } else {
        _compliance ??= ComplianceService();
        pendingRecord = _compliance!.recordAdultPolicyAcceptance(
          ageAssuranceMethod: method,
          ageSignalStatus: status,
        );
      }
      await pendingRecord.timeout(widget.recorderTimeout);
    } catch (error) {
      if (!_stillOwns(owner, epoch)) return;
      if (isDefiniteAcceptanceRejection(error)) {
        _returnToForm(_saveFailedMessage);
        return;
      }
      // A timeout or transport failure does not say whether the server saved
      // the acceptance after the client stopped waiting. The recovery state
      // checks the saved account instead of claiming that nothing was stored
      // or asking the member to submit again blindly.
      setState(() => _phase = _GatePhase.form);
      owner.unknownOutcome(
        check: widget.checkSavedCompliance,
        requestRefresh: widget.onAccountRefresh,
      );
      return;
    }
    if (!_stillOwns(owner, epoch)) return;

    // The server accepted the confirmation. The account document is still the
    // authority: the session gate advances only when it delivers current
    // compliance, so the recovery state waits for that, but only for a bounded
    // time.
    setState(() => _phase = _GatePhase.form);
    owner.awaitAccount();
  }

  void _retry() {
    if (_exiting) return;
    unawaited(
      _recovery.checkSaved(
        check: widget.checkSavedCompliance,
        requestRefresh: widget.onAccountRefresh,
      ),
    );
  }

  void _confirmAgain() {
    if (_exiting) return;
    _recovery.invalidate();
    setState(() {
      _phase = _GatePhase.form;
      _message = null;
    });
  }

  /// Ends the session. Every attempt in flight is invalidated before anything
  /// is awaited, so a late answer cannot start acceptance, a check or a refresh
  /// for the session that is ending. A repeat tap while the first is pending
  /// is a no-op.
  Future<void> _signOut() {
    final pending = _exitFuture;
    if (pending != null) return pending;

    _recovery.invalidate();
    final token = Object();
    _exitToken = token;
    final exit = _runSignOut(token);
    _exitFuture = exit;
    setState(() {
      _phase = _GatePhase.form;
      _message = null;
    });
    return exit;
  }

  Future<void> _runSignOut(Object token) async {
    Object? failure;
    try {
      await widget.onSignOut().timeout(widget.signOutTimeout);
    } catch (error) {
      failure = error;
    }
    // An attempt that was abandoned (it timed out and the member tried again)
    // must not write its outcome over the current one.
    if (!identical(_exitToken, token)) return;
    _exitToken = null;
    _exitFuture = null;
    if (!mounted) return;
    setState(() {
      // A sign-out that did not finish is never presented as a success.
      _message = failure == null ? null : _signOutFailedMessage;
    });
  }

  String _formattedBirthDate(DateTime date) =>
      '${date.month.toString().padLeft(2, '0')}/'
      '${date.day.toString().padLeft(2, '0')}/'
      '${date.year}';

  String _recoveryTitle() {
    switch (_recovery.kind) {
      case ComplianceRecoveryKind.waiting:
      case ComplianceRecoveryKind.savedSlow:
        return 'Your confirmation was saved';
      case ComplianceRecoveryKind.unconfirmed:
        return 'Checking your confirmation';
      case ComplianceRecoveryKind.notFound:
        return 'We could not find your confirmation yet';
      case ComplianceRecoveryKind.checkFailed:
        return 'We could not check right now';
    }
  }

  String _recoveryBody() {
    switch (_recovery.kind) {
      case ComplianceRecoveryKind.waiting:
        return 'Confirming that your account has updated. This should only take a moment.';
      case ComplianceRecoveryKind.savedSlow:
        return 'The app is taking longer than expected to refresh. Tap Retry to check your account again.';
      case ComplianceRecoveryKind.unconfirmed:
        return 'We did not hear back in time, so we are checking whether your confirmation reached your account. You do not need to confirm again.';
      case ComplianceRecoveryKind.notFound:
        return 'Your account does not show a saved confirmation yet. If you just tapped Verify & continue it may still be arriving. Retry to check again, or confirm again.';
      case ComplianceRecoveryKind.checkFailed:
        return 'We could not reach Polycircle to check your account. Your confirmation may already be saved. Check your connection, then tap Retry.';
    }
  }

  AppBar _buildAppBar() {
    return AppBar(
      title: const Text('Adult access & community rules'),
      actions: [
        TextButton(
          onPressed: _signOut,
          child: const Text('Sign out'),
        ),
      ],
    );
  }

  Widget _buildRecovery(BuildContext context) {
    final recovery = _recovery;
    final waiting = recovery.kind == ComplianceRecoveryKind.waiting;
    final busy = recovery.checking || waiting;
    return Scaffold(
      appBar: _buildAppBar(),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Icon(Icons.sync_problem_outlined, size: 58),
            const SizedBox(height: 14),
            Semantics(
              liveRegion: true,
              child: Column(
                children: [
                  Text(
                    _recoveryTitle(),
                    style: Theme.of(context).textTheme.headlineSmall,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 10),
                  Text(_recoveryBody(), textAlign: TextAlign.center),
                ],
              ),
            ),
            const SizedBox(height: 22),
            FilledButton.icon(
              onPressed: busy || _exiting ? null : _retry,
              icon: busy
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
              label: Text(busy ? 'Checking…' : 'Retry'),
            ),
            if (recovery.kind == ComplianceRecoveryKind.notFound) ...[
              const SizedBox(height: 8),
              TextButton(
                onPressed: busy || _exiting ? null : _confirmAgain,
                child: const Text('Confirm again'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildForm(BuildContext context) {
    return Scaffold(
      appBar: _buildAppBar(),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Icon(
              _blocked
                  ? Icons.no_accounts_outlined
                  : Icons.verified_user_outlined,
              size: 58,
            ),
            const SizedBox(height: 14),
            Text(
              _blocked ? 'Adult-only access' : 'Before you enter Polycircle',
              style: Theme.of(context).textTheme.headlineSmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 10),
            const Text(
              'Polycircle is an 18+ dating and relationship community. We use your date of birth to check adult eligibility, but we do not save the exact date of birth to your Polycircle account.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 22),
            Card(
              child: ListTile(
                leading: const Icon(Icons.cake_outlined),
                title: const Text('Date of birth'),
                subtitle: Text(
                  _birthDate == null
                      ? 'Required for the 18+ check'
                      : _formattedBirthDate(_birthDate!),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: _formBusy ? null : _chooseBirthDate,
              ),
            ),
            const SizedBox(height: 14),
            const Card(
              child: ExpansionTile(
                leading: Icon(Icons.gavel_outlined),
                title: Text('Terms of Use — pre-release summary'),
                childrenPadding: EdgeInsets.fromLTRB(18, 0, 18, 18),
                children: [
                  Text(
                    'You must be 18 or older and provide truthful account information. You are responsible for content you post or send. Do not use Polycircle for illegal activity, exploitation, impersonation, scams, harassment, threats, hate, stalking, non-consensual sexual content, or content involving minors. Polycircle may review reports, restrict features, remove content, suspend accounts, preserve evidence when appropriate, and cooperate with lawful safety obligations. Blocking and reporting tools are available, but Polycircle is not an emergency service. Public release remains subject to final legal Terms and Privacy Policy review.',
                  ),
                ],
              ),
            ),
            const Card(
              child: ExpansionTile(
                leading: Icon(Icons.groups_outlined),
                title: Text('Community Guidelines'),
                childrenPadding: EdgeInsets.fromLTRB(18, 0, 18, 18),
                children: [
                  Text(
                    'Consent is required. A match is not consent to sexual messages, intimate media, meeting, or continued contact. No harassment, hate, threats, coercion, scams, impersonation, doxxing, exploitation, or sexual content involving minors. Respect blocks and ended connections. Report concerning users or content so the moderation process can review it.',
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              value: _acceptTerms,
              onChanged: _formBusy
                  ? null
                  : (value) => setState(() => _acceptTerms = value == true),
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('I am 18+ and accept the Terms of Use'),
              subtitle: const Text('Policy version $currentTermsVersion'),
            ),
            CheckboxListTile(
              value: _acceptGuidelines,
              onChanged: _formBusy
                  ? null
                  : (value) =>
                      setState(() => _acceptGuidelines = value == true),
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('I accept the Community Guidelines'),
              subtitle: const Text(
                  'Policy version $currentCommunityGuidelinesVersion'),
            ),
            if (_message != null) ...[
              const SizedBox(height: 10),
              Text(
                _message!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: _blocked ? Theme.of(context).colorScheme.error : null,
                ),
              ),
            ],
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: _formBusy || _blocked ? null : _continue,
              icon: _working
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.verified_outlined),
              label: Text(_working ? 'Checking…' : 'Verify & continue'),
            ),
            if (_blocked) ...[
              const SizedBox(height: 8),
              TextButton(
                onPressed: _signOut,
                child: const Text('Return to sign in'),
              ),
            ],
            const SizedBox(height: 12),
            const Text(
              'Platform age signals are privacy-preserving age ranges when supported. A fallback self-attestation may be used only where the platform does not require age sharing. Store-level minor restrictions and final legal/policy review remain separate release requirements.',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _recovery,
      builder: (context, _) {
        if (_recovery.active) return _buildRecovery(context);
        return _buildForm(context);
      },
    );
  }
}
