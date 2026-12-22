import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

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

/// Longest a single device-token operation may hold the shared queue. Dart's
/// `Future.timeout` does not cancel the work it times out, so the queue moves on
/// after this bound while the abandoned call finishes in the background.
const Duration _deviceTokenDeadline = Duration(seconds: 5);

/// One queue for every registering or destructive device-token operation in
/// this process. Sign-out builds its own [PushNotificationService], so the queue
/// cannot live on the instance: otherwise a cleanup and the next member's
/// registration could run side by side.
Future<void> _deviceTokenQueue = Future<void>.value();

Future<T> _queuedDeviceToken<T>(Future<T> Function() operation) {
  final run = _deviceTokenQueue.then((_) => operation());
  _deviceTokenQueue = run.then<void>((_) {}, onError: (_) {});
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
class PushNotificationService {
  PushNotificationService({
    FirebaseAuth? auth,
    FirebaseMessaging? messaging,
    @visibleForTesting this.currentSessionOverride,
    @visibleForTesting this.tokenOverride,
    @visibleForTesting this.callableOverride,
    @visibleForTesting this.deleteTokenOverride,
  })  : _auth = auth,
        _messaging = messaging;

  // Test seams. Production code leaves them null and uses Firebase directly.
  @visibleForTesting
  final Object? Function()? currentSessionOverride;
  @visibleForTesting
  final Future<String?> Function()? tokenOverride;
  @visibleForTesting
  final Future<dynamic> Function(String name, Map<String, dynamic>? data)?
      callableOverride;
  @visibleForTesting
  final Future<void> Function()? deleteTokenOverride;

  FirebaseAuth? _auth;
  FirebaseMessaging? _messaging;

  FirebaseAuth get _authOrDefault => _auth ??= FirebaseAuth.instance;
  FirebaseMessaging get _messagingOrDefault =>
      _messaging ??= FirebaseMessaging.instance;

  StreamSubscription<String>? _tokenRefreshSubscription;

  /// The signed-in session right now. A fresh sign-in is a new object, so a
  /// member who signs out and straight back in is still a new session.
  Object? _session() =>
      currentSessionOverride != null
          ? currentSessionOverride!()
          : _authOrDefault.currentUser;

  bool get _signedIn => _session() != null;

  Future<String?> _readToken() => tokenOverride != null
      ? tokenOverride!()
      : _messagingOrDefault.getToken();

  Future<void> _deleteToken() => deleteTokenOverride != null
      ? deleteTokenOverride!()
      : _messagingOrDefault.deleteToken();

  Future<dynamic> _invoke(String name, Map<String, dynamic> data) =>
      callableOverride != null
          ? callableOverride!(name, data)
          : callFunction(name, data);

  /// Calls a token callable only while [owner] still signs in. Every token
  /// operation names the member it was started for, so a late answer for one
  /// member can never act under the next.
  Future<void> _invokeFor(
    Object owner,
    String name,
    Map<String, dynamic> data,
  ) async {
    if (!identical(_session(), owner)) return;
    await _invoke(name, data);
  }

  String get _platform {
    return switch (defaultTargetPlatform) {
      TargetPlatform.iOS => 'ios',
      TargetPlatform.android => 'android',
      _ => 'web',
    };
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
      (token) => unawaited(_registerToken(token)),
      onError: (_) {},
    );
  }

  Future<void> _syncCurrentToken() async {
    try {
      final token = await _readToken();
      if (token != null && token.isNotEmpty) {
        await _registerToken(token);
      }
    } catch (_) {
      // Best-effort, as above.
    }
  }

  Future<void> _registerToken(String token) async {
    final owner = _session();
    if (owner == null) return;
    try {
      // Queued behind any cleanup, so a registration can never land before a
      // previous member's device-token deletion and then be deleted by it.
      await _queuedDeviceToken(() => _invokeFor(owner, 'registerPushToken', {
            'token': token,
            'platform': _platform,
          }).timeout(_deviceTokenDeadline));
    } catch (_) {
      // Registration retries naturally on the next app start or
      // token refresh; never surface it.
    }
  }

  /// Sign-out hygiene for the member who is signed in when this is called.
  /// Removes this device's token from that member's server-side record, then
  /// deletes the device token itself.
  ///
  /// Every step is fenced on the member it started for. The unregister callable
  /// runs only while that member is still signed in. The token deletion never
  /// runs once another member is signed in, because the FCM token belongs to
  /// the installation and deleting it would drop the new member's registration.
  /// Both steps are bounded, and the call never throws into sign-out.
  Future<void> unregisterCurrentDevice() async {
    final owner = _session();
    if (owner == null) return;
    bool stillOwner() => identical(_session(), owner);
    try {
      String? token;
      try {
        token = await _readToken();
      } catch (_) {
        token = null;
      }
      if (token == null || token.isEmpty || !stillOwner()) return;

      try {
        await _invokeFor(owner, 'unregisterPushToken', {'token': token})
            .timeout(_deviceTokenDeadline);
      } catch (_) {
        // The server record is left as it is. Ownership still protects the
        // member: the send-time binding check excludes a token that another
        // account has since claimed.
      }

      await _queuedDeviceToken(() async {
        if (!stillOwner()) return;
        try {
          await _deleteToken().timeout(_deviceTokenDeadline);
        } catch (_) {
          // Nothing more can be done on this device; sign-out proceeds.
        }
      });
    } catch (_) {
      // Unregistering is hygiene, never a gate on signing out.
    }
  }

  // ---------------------------------------------------------------------
  // Tap handling
  // ---------------------------------------------------------------------

  /// The message that launched the app from a terminated state, if
  /// the launch came from a notification tap.
  Future<RemoteMessage?> initialMessage() =>
      _messagingOrDefault.getInitialMessage();
}
