import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import 'auth_session_generation.dart';
import 'callable_http.dart';

/// The member's own push notification preferences (X7), exactly as
/// the backend projects them. The defaults are the founder-pinned
/// ones — Shooting Stars, invitations, and direct messages on, group
/// messages off — and an absent settings document means the same
/// thing server-side, so these defaults are safe to apply before (or
/// instead of) a successful load.
class MemberNotificationSettings {
  const MemberNotificationSettings({
    this.shootingStars = true,
    this.invitations = true,
    this.directMessages = true,
    this.groupMessages = false,
  });

  final bool shootingStars;
  final bool invitations;
  final bool directMessages;
  final bool groupMessages;

  factory MemberNotificationSettings.fromMap(Map<String, dynamic> data) {
    return MemberNotificationSettings(
      // The three default-on categories are on unless explicitly off;
      // group messages are off unless explicitly on.
      shootingStars: data['shootingStars'] != false,
      invitations: data['invitations'] != false,
      directMessages: data['directMessages'] != false,
      groupMessages: data['groupMessages'] == true,
    );
  }

  MemberNotificationSettings withCategory(String key, bool value) {
    return MemberNotificationSettings(
      shootingStars: key == 'shootingStars' ? value : shootingStars,
      invitations: key == 'invitations' ? value : invitations,
      directMessages: key == 'directMessages' ? value : directMessages,
      groupMessages: key == 'groupMessages' ? value : groupMessages,
    );
  }

  bool valueFor(String key) {
    return switch (key) {
      'shootingStars' => shootingStars,
      'invitations' => invitations,
      'directMessages' => directMessages,
      'groupMessages' => groupMessages,
      _ => false,
    };
  }
}

/// The one lane for every device-token operation in this process: the token
/// read, the registration call, the unregister call and the token deletion.
///
/// Each operation starts only after the previous one has physically completed.
/// The lane never releases on a timeout. Sign-out's UI wait can give up, but it
/// cannot release the lane, so a deletion that is still running cannot overlap
/// the next member's registration.
///
/// The lane is top-level because sign-out builds its own
/// [PushNotificationService]. A per-instance lane would not order the two.
Future<void> _deviceTokenLane = Future<void>.value();

Future<T> _inDeviceTokenLane<T>(Future<T> Function() operation) {
  final run = _deviceTokenLane.then((_) => operation());
  // The stored tail never errors, so one failed operation cannot wedge the lane.
  _deviceTokenLane = run.then<void>((_) {}, onError: (_) {});
  return run;
}

/// Client for the X7 push notification callables plus the device-side
/// Firebase Messaging wiring.
///
/// Consent-first, matching the app's character: NOTHING in this
/// service ever prompts for the OS notification permission on its
/// own. The permission is requested only from
/// [requestPermissionAndSync], which only the notifications settings
/// screen's explicit Enable action calls. Token sync runs silently
/// only when the permission is ALREADY granted.
///
/// Firebase singletons are resolved lazily so constructing the
/// service is always safe (including in tests without Firebase);
/// every device operation is best-effort and swallows its own
/// errors — a push failure must never break sign-out, shell startup,
/// or any other flow that touches this service.
///
/// Session identity: every operation captures [AuthSessionGeneration] when it
/// is requested and re-checks it before each step. A session change means the
/// step is skipped. A step that is already in flight cannot be cancelled, so
/// its effects are ordered by the lane instead.
class PushNotificationService {
  PushNotificationService({
    FirebaseMessaging? messaging,
    @visibleForTesting this.tokenOverride,
    @visibleForTesting this.callableOverride,
    @visibleForTesting this.deleteTokenOverride,
  }) : _messaging = messaging;

  // Test seams. Production code leaves them null and uses Firebase directly.
  @visibleForTesting
  final Future<String?> Function()? tokenOverride;
  @visibleForTesting
  final Future<dynamic> Function(String name, Map<String, dynamic>? data)?
      callableOverride;
  @visibleForTesting
  final Future<void> Function()? deleteTokenOverride;

  FirebaseMessaging? _messaging;

  FirebaseMessaging get _messagingOrDefault =>
      _messaging ??= FirebaseMessaging.instance;

  StreamSubscription<String>? _tokenRefreshSubscription;

  static int get _generation => AuthSessionGeneration.instance.current;

  bool get _signedIn => AuthSessionGeneration.instance.signedIn;

  String get _platform {
    return switch (defaultTargetPlatform) {
      TargetPlatform.iOS => 'ios',
      TargetPlatform.android => 'android',
      _ => 'web',
    };
  }

  Future<String?> _readToken() =>
      tokenOverride != null ? tokenOverride!() : _messagingOrDefault.getToken();

  Future<void> _deleteToken() => deleteTokenOverride != null
      ? deleteTokenOverride!()
      : _messagingOrDefault.deleteToken();

  /// The test seam for the two token callables. Every `callFunction` site
  /// names its Functions export literally, as the callable-entry guard
  /// requires; the override receives the same name from the caller.
  Future<dynamic> _invoke(String name, Map<String, dynamic> data) {
    if (callableOverride != null) return callableOverride!(name, data);
    if (name == 'registerPushToken') {
      return callFunction('registerPushToken', data);
    }
    if (name == 'unregisterPushToken') {
      return callFunction('unregisterPushToken', data);
    }
    throw ArgumentError.value(name, 'name', 'not a push token callable');
  }

  // ---------------------------------------------------------------------
  // Preferences
  // ---------------------------------------------------------------------

  Future<MemberNotificationSettings> loadMySettings() async {
    final data = await callFunction('getMyNotificationSettings');
    final resultData = Map<String, dynamic>.from(data);
    return MemberNotificationSettings.fromMap(resultData);
  }

  Future<MemberNotificationSettings> updateMySettings(
    Map<String, bool> patch,
  ) async {
    final data = await callFunction('updateMyNotificationSettings', patch);
    final resultData = Map<String, dynamic>.from(data);
    return MemberNotificationSettings.fromMap(resultData);
  }

  // ---------------------------------------------------------------------
  // Permission (explicit, settings-screen only)
  // ---------------------------------------------------------------------

  /// The current OS permission state WITHOUT prompting. Safe to call
  /// anywhere; never shows a system dialog.
  Future<AuthorizationStatus> currentPermissionStatus() async {
    final settings = await _messagingOrDefault.getNotificationSettings();
    return settings.authorizationStatus;
  }

  /// THE permission request. Only the notifications settings screen's
  /// Enable action calls this — never app startup, never a tab, never
  /// a feature surface. When the member grants (or provisionally
  /// grants) permission, the current device token is registered so
  /// notifications start working immediately.
  Future<AuthorizationStatus> requestPermissionAndSync() async {
    final settings = await _messagingOrDefault.requestPermission();
    final status = settings.authorizationStatus;
    if (status == AuthorizationStatus.authorized ||
        status == AuthorizationStatus.provisional) {
      await _syncCurrentToken();
    }
    return status;
  }

  // ---------------------------------------------------------------------
  // Token lifecycle (silent, permission already granted)
  // ---------------------------------------------------------------------

  /// Registers the current device token when — and only when — the
  /// OS permission is already granted. Called at shell startup; a
  /// member who never granted permission is never prompted and never
  /// registered. Best-effort: every failure is swallowed.
  Future<void> syncTokenIfPermitted() async {
    try {
      if (!_signedIn) return;
      final status = await currentPermissionStatus();
      if (status != AuthorizationStatus.authorized &&
          status != AuthorizationStatus.provisional) {
        return;
      }
      await _syncCurrentToken();
    } catch (_) {
      // Push is additive; a sync failure only means this device is
      // not (yet) reachable, never an error worth surfacing.
    }
  }

  /// Keeps the server-side token record current across FCM token
  /// rotations. Idempotent; safe to call once at shell startup.
  void startTokenRefreshSync() {
    _tokenRefreshSubscription ??= _messagingOrDefault.onTokenRefresh.listen(
      // The refreshed value is not used directly: registration reads the
      // current token inside the lane, at the point it runs.
      (_) => unawaited(_registerCurrentToken()),
      onError: (_) {},
    );
  }

  Future<void> _syncCurrentToken() => _registerCurrentToken();

  /// Registers this device's token for the member who is signed in now.
  ///
  /// The token is read inside the lane, not before queueing. A token read
  /// queued earlier could be a token that a deletion ahead of it then removes.
  Future<void> _registerCurrentToken() async {
    if (!_signedIn) return;
    final generation = _generation;
    try {
      await _inDeviceTokenLane(() async {
        // Before reading the token: the session may have changed while queued.
        if (_generation != generation) return;
        final token = await _readToken();
        if (token == null || token.isEmpty) return;
        // Before the callable: a registration for a session that has ended
        // must not write its token.
        if (_generation != generation) return;
        // Cannot be cancelled once invoked. The lane keeps the next token
        // operation behind this write, so the write cannot land after it.
        await _invoke('registerPushToken', {
          'token': token,
          'platform': _platform,
        });
      });
    } catch (_) {
      // Registration retries naturally on the next app start or
      // token refresh; never surface it.
    }
  }

  /// Sign-out hygiene for the member who is signed in when this is called.
  /// Removes this device's token from that member's server-side record, then
  /// deletes the device token itself.
  ///
  /// Each step is fenced on the session that started it:
  /// - before the token read, if the session changed while queued, nothing runs;
  /// - before the unregister callable, a changed session skips it;
  /// - before the token deletion, a changed session skips it. The FCM token
  ///   belongs to the installation, so deleting it would drop the next member's
  ///   registration.
  ///
  /// The lane releases only when each step has physically completed. A
  /// callable that is already in flight cannot be cancelled. Its server write
  /// is ordered before the next lane operation, not stopped. This method does
  /// not bound the work, and it never throws into sign-out.
  Future<void> unregisterCurrentDevice() async {
    if (!_signedIn) return;
    final generation = _generation;
    try {
      await _inDeviceTokenLane(() async {
        if (_generation != generation) return;
        String? token;
        try {
          token = await _readToken();
        } catch (_) {
          token = null;
        }
        if (token == null || token.isEmpty) return;
        if (_generation != generation) return;

        try {
          await _invoke('unregisterPushToken', {'token': token});
        } catch (_) {
          // The server record is left as it is. Ownership still protects
          // the member: the send-time binding check excludes a token that
          // another account has since claimed.
        }

        if (_generation != generation) return;
        try {
          await _deleteToken();
        } catch (_) {
          // Nothing more can be done on this device; sign-out proceeds.
        }
      });
    } catch (_) {
      // Unregistering is hygiene, never a gate on signing out.
    }
  }

  /// Test-only: runs the registration path that token refresh and permission
  /// grant use, so the lane ordering can be tested without a messaging fake.
  @visibleForTesting
  Future<void> registerCurrentDeviceForTest() => _registerCurrentToken();

  // ---------------------------------------------------------------------
  // Tap handling
  // ---------------------------------------------------------------------

  /// The message that launched the app from a terminated state, if
  /// the launch came from a notification tap.
  Future<RemoteMessage?> initialMessage() =>
      _messagingOrDefault.getInitialMessage();
}
