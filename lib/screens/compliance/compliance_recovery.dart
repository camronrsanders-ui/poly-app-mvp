import 'dart:async';

import 'package:flutter/foundation.dart';

/// How long, after the server accepts a confirmation, the gate waits for the
/// account stream to deliver current compliance before it offers Retry.
const Duration complianceRefreshWait = Duration(seconds: 10);

/// How long a saved-status check (the Retry read) may take.
const Duration complianceStatusCheckTimeout = Duration(seconds: 15);

/// What the member is told while the gate waits on the account record.
enum ComplianceRecoveryKind {
  /// The server accepted the confirmation; the account stream is expected to
  /// catch up within the bounded wait.
  waiting,

  /// The bounded wait ended without the account stream delivering compliance.
  savedSlow,

  /// The acceptance outcome is unknown (a timeout or a transport failure). The
  /// saved account is being checked, and the member does not confirm again.
  unconfirmed,

  /// The saved account was read and holds no current confirmation.
  notFound,

  /// The saved account could not be read.
  checkFailed,
}

/// Owns the bounded wait after a successful acceptance and the saved-status
/// check behind Retry.
///
/// The session gate holds one of these for its whole lifetime, not the
/// compliance gate screen. Re-subscribing the account watch rebuilds that
/// screen, which would otherwise cancel the wait and lose the recovery state.
/// This object holds no member data and never decides access: the session
/// gate's own checks do that. A positive Retry result only asks the session
/// gate to re-subscribe.
class ComplianceRecovery extends ChangeNotifier {
  ComplianceRecovery({
    this.refreshWait = complianceRefreshWait,
    this.statusCheckTimeout = complianceStatusCheckTimeout,
  });

  final Duration refreshWait;
  final Duration statusCheckTimeout;

  Timer? _timer;
  int _epoch = 0;
  String? _owner;
  bool _active = false;
  bool _checking = false;
  ComplianceRecoveryKind _kind = ComplianceRecoveryKind.waiting;
  bool _disposed = false;

  /// Whether the recovery view should replace the acceptance form.
  bool get active => _active;

  /// Whether a saved-status check is in flight.
  bool get checking => _checking;

  ComplianceRecoveryKind get kind => _kind;

  /// Changes whenever work started earlier must be ignored. Every [invalidate]
  /// and every change of member advances it.
  int get epoch => _epoch;

  /// Binds this object to the signed-in member [uid], or to no member when
  /// null. Work left from another member's session is ended here, silently:
  /// this runs while the session gate is building, when no listener may be
  /// notified.
  void bindTo(String? uid) {
    if (_owner == uid) return;
    _owner = uid;
    _end();
  }

  /// The server accepted the confirmation. Waits a bounded time for the account
  /// stream to deliver current compliance, then offers Retry.
  void awaitAccount() {
    _begin(ComplianceRecoveryKind.waiting);
    notifyListeners();
  }

  /// The acceptance outcome is unknown: the server may have saved it after the
  /// client stopped waiting. Checks the saved account at once. Never resubmits.
  void unknownOutcome({
    required Future<bool> Function()? check,
    required VoidCallback? requestRefresh,
  }) {
    _begin(ComplianceRecoveryKind.unconfirmed);
    notifyListeners();
    unawaited(checkSaved(check: check, requestRefresh: requestRefresh));
  }

  /// Reads the saved account. A current confirmation starts another bounded
  /// wait and asks the session gate to re-subscribe. Anything else keeps the
  /// member guarded with an honest next action.
  Future<void> checkSaved({
    required Future<bool> Function()? check,
    required VoidCallback? requestRefresh,
  }) async {
    if (_checking || _disposed) return;
    final epoch = _epoch;
    _checking = true;
    notifyListeners();

    bool? saved;
    try {
      saved = check == null ? false : await check().timeout(statusCheckTimeout);
    } catch (_) {
      saved = null;
    }
    if (epoch != _epoch || _disposed) return;

    _checking = false;
    if (saved == true) {
      _begin(ComplianceRecoveryKind.waiting);
      notifyListeners();
      requestRefresh?.call();
      return;
    }
    _timer?.cancel();
    _kind = saved == null
        ? ComplianceRecoveryKind.checkFailed
        : ComplianceRecoveryKind.notFound;
    notifyListeners();
  }

  /// Ends any wait or check in flight and leaves the recovery view. Used on
  /// sign-out and before a fresh confirmation.
  void invalidate() {
    _end();
    notifyListeners();
  }

  void _begin(ComplianceRecoveryKind kind) {
    _timer?.cancel();
    _active = true;
    _checking = false;
    _kind = kind;
    if (kind != ComplianceRecoveryKind.waiting) return;
    final epoch = _epoch;
    _timer = Timer(refreshWait, () {
      if (epoch != _epoch || _disposed) return;
      _kind = ComplianceRecoveryKind.savedSlow;
      notifyListeners();
    });
  }

  void _end() {
    _epoch++;
    _timer?.cancel();
    _timer = null;
    _active = false;
    _checking = false;
    _kind = ComplianceRecoveryKind.waiting;
  }

  @override
  void dispose() {
    _disposed = true;
    _end();
    super.dispose();
  }
}
