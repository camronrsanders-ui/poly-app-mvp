import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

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
    FirebaseFunctions? functions,
    FirebaseMessaging? messaging,
  })  : _auth = auth,
        _functions = functions,
        _messaging = messaging;

  FirebaseAuth? _auth;
  FirebaseFunctions? _functions;
  FirebaseMessaging? _messaging;

  FirebaseAuth get _authOrDefault => _auth ??= FirebaseAuth.instance;
  FirebaseFunctions get _functionsOrDefault =>
      _functions ??= FirebaseFunctions.instance;
  FirebaseMessaging get _messagingOrDefault =>
      _messaging ??= FirebaseMessaging.instance;

  StreamSubscription<String>? _tokenRefreshSubscription;

  bool get _signedIn => _authOrDefault.currentUser != null;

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
    final callable = _functionsOrDefault.httpsCallable(
      'getMyNotificationSettings',
    );
    final result = await callable.call<Map<String, dynamic>>();
    return MemberNotificationSettings.fromMap(result.data);
  }

  Future<MemberNotificationSettings> updateMySettings(
    Map<String, bool> patch,
  ) async {
    final callable = _functionsOrDefault.httpsCallable(
      'updateMyNotificationSettings',
    );
    final result = await callable.call<Map<String, dynamic>>(patch);
    return MemberNotificationSettings.fromMap(result.data);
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
      final token = await _messagingOrDefault.getToken();
      if (token != null && token.isNotEmpty) {
        await _registerToken(token);
      }
    } catch (_) {
      // Best-effort, as above.
    }
  }

  Future<void> _registerToken(String token) async {
    try {
      if (!_signedIn) return;
      final callable = _functionsOrDefault.httpsCallable('registerPushToken');
      await callable.call<Map<String, dynamic>>({
        'token': token,
        'platform': _platform,
      });
    } catch (_) {
      // Registration retries naturally on the next app start or
      // token refresh; never surface it.
    }
  }

  /// Sign-out hygiene: remove this device's token from the member's
  /// server-side record, then delete the device token itself so a
  /// different member signing in on this device can never receive the
  /// previous member's pushes. Fully self-guarding — it cannot throw
  /// into a sign-out flow.
  Future<void> unregisterCurrentDevice() async {
    try {
      String? token;
      try {
        token = await _messagingOrDefault.getToken();
      } catch (_) {
        token = null;
      }
      if (token != null && token.isNotEmpty && _signedIn) {
        try {
          final callable = _functionsOrDefault.httpsCallable(
            'unregisterPushToken',
          );
          await callable.call<Map<String, dynamic>>({'token': token});
        } catch (_) {
          // The server-side record also dies with sign-out's session;
          // deletion below still protects this device.
        }
      }
      try {
        await _messagingOrDefault.deleteToken();
      } catch (_) {
        // Nothing more can be done on this device; sign-out proceeds.
      }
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
