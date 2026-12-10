import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'authenticated_call.dart';
import 'callable_http.dart';

/// Client for the Shooting Stars callables (checklist D8/D9).
///
/// A shooting star is Poly Circle's like / super-like. The backend
/// (functions/src/shooting_stars.ts) is the only surface for star
/// state: the `shooting_stars` and `shooting_star_senders` collections
/// are callable-only in Firestore rules, the quota (1 free star per
/// rolling 7 days) is enforced server-side, and a blocked pair has no
/// star surface at all.

enum ShootingStarSentState { pending, accepted, declined, expired, connected }

/// What the send action for one profile should look like right now.
enum ShootingStarButtonState { available, pending, spent }

class ShootingStarReceived {
  const ShootingStarReceived({
    required this.fromUid,
    required this.displayName,
    required this.createdAtMs,
    required this.expiresAtMs,
    required this.profile,
  });

  final String fromUid;
  final String displayName;
  final int createdAtMs;
  final int expiresAtMs;

  /// The sender's public profile projection (the same shape Discover
  /// candidates carry), for the review screen.
  final Map<String, dynamic> profile;
}

class ShootingStarSent {
  const ShootingStarSent({
    required this.toUid,
    required this.displayName,
    required this.state,
    required this.createdAtMs,
    required this.expiresAtMs,
  });

  final String toUid;
  final String displayName;
  final ShootingStarSentState state;
  final int createdAtMs;
  final int expiresAtMs;
}

class ShootingStarQuota {
  const ShootingStarQuota({
    required this.limit,
    required this.windowMs,
    required this.sentInWindow,
    required this.nextFreeStarAtMs,
  });

  final int limit;
  final int windowMs;
  final int sentInWindow;
  final int? nextFreeStarAtMs;

  bool get hasFreeStar => sentInWindow < limit;
}

class ShootingStarInbox {
  const ShootingStarInbox({
    required this.received,
    required this.sent,
    required this.quota,
  });

  final List<ShootingStarReceived> received;
  final List<ShootingStarSent> sent;
  final ShootingStarQuota quota;
}

class ShootingStarSendOutcome {
  const ShootingStarSendOutcome({
    required this.expiresAtMs,
    required this.nextFreeStarAtMs,
  });

  final int expiresAtMs;
  final int? nextFreeStarAtMs;
}

/// The send-button state for one profile, derived from an inbox.
class ShootingStarAvailability {
  const ShootingStarAvailability({
    required this.state,
    required this.nextFreeStarAtMs,
  });

  final ShootingStarButtonState state;
  final int? nextFreeStarAtMs;
}

/// Thrown when the server refuses a send because the free star for the
/// current window is already spent. Carries the honest return time —
/// the UI shows when the next free star arrives; there is no purchase
/// prompt (billing is locked).
class ShootingStarQuotaSpentException implements Exception {
  const ShootingStarQuotaSpentException(this.nextFreeStarAtMs);

  final int? nextFreeStarAtMs;

  @override
  String toString() => 'Your free shooting star for now is already sent.';
}

ShootingStarAvailability shootingStarAvailabilityFor(
  ShootingStarInbox inbox,
  String otherUid,
) {
  for (final sent in inbox.sent) {
    if (sent.toUid == otherUid && sent.state == ShootingStarSentState.pending) {
      return ShootingStarAvailability(
        state: ShootingStarButtonState.pending,
        nextFreeStarAtMs: inbox.quota.nextFreeStarAtMs,
      );
    }
  }
  if (!inbox.quota.hasFreeStar) {
    return ShootingStarAvailability(
      state: ShootingStarButtonState.spent,
      nextFreeStarAtMs: inbox.quota.nextFreeStarAtMs,
    );
  }
  return const ShootingStarAvailability(
    state: ShootingStarButtonState.available,
    nextFreeStarAtMs: null,
  );
}

const _monthAbbreviations = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// A short local date label like 'Dec 15' for quota return times.
String shootingStarDateLabel(int millisecondsSinceEpoch) {
  final date =
      DateTime.fromMillisecondsSinceEpoch(millisecondsSinceEpoch).toLocal();
  return '${_monthAbbreviations[date.month - 1]} ${date.day}';
}

abstract interface class ShootingStarRepository {
  Future<ShootingStarInbox> loadInbox();

  Future<ShootingStarSendOutcome> sendStar(String toUid);

  Future<void> respondToStar(String otherUid, {required bool accept});
}

class ShootingStarService implements ShootingStarRepository {
  ShootingStarService({FirebaseAuth? auth})
      : _auth = auth ?? FirebaseAuth.instance;

  final FirebaseAuth _auth;

  void _requireSignedIn() {
    if (_auth.currentUser == null) throw StateError('No signed-in user.');
  }

  String _requiredOtherUid(String otherUid) {
    final normalized = otherUid.trim();
    if (normalized.isEmpty || normalized.length > 128) {
      throw ArgumentError('Invalid member.');
    }
    if (normalized == _auth.currentUser?.uid) {
      throw ArgumentError('Invalid member.');
    }
    return normalized;
  }

  @override
  Future<ShootingStarInbox> loadInbox() async {
    // The inbox is the app's earliest callable load on two surfaces
    // (Discover fires it from initState; the profile surface reaches
    // it through loadAvailabilityFor), so it goes through the auth
    // recovery: a first attempt fired before the caller's
    // credentials are ready recovers in-session instead of wedging
    // the surface's error state until a manual retry.
    final data = await callWithAuthRecovery(
      () => callFunction('listMyShootingStars'),
      auth: _auth,
    );
    final resultData = Map<String, dynamic>.from(data);
    return _parseInbox(resultData);
  }

  @override
  Future<ShootingStarSendOutcome> sendStar(String toUid) async {
    _requireSignedIn();
    try {
      final data = await callFunction(
        'sendShootingStar',
        {'toUid': _requiredOtherUid(toUid)},
      );
      final resultData = Map<String, dynamic>.from(data);
      if (resultData['sent'] != true) {
        throw StateError('Shooting star was not sent.');
      }
      return ShootingStarSendOutcome(
        expiresAtMs: _asInt(resultData['expiresAtMs']),
        nextFreeStarAtMs: _asNullableInt(resultData['nextFreeStarAtMs']),
      );
    } on FirebaseFunctionsException catch (error) {
      if (error.code == 'resource-exhausted') {
        final details = error.details;
        final nextFree =
            details is Map ? _asNullableInt(details['nextFreeStarAtMs']) : null;
        throw ShootingStarQuotaSpentException(nextFree);
      }
      rethrow;
    }
  }

  @override
  Future<void> respondToStar(String otherUid, {required bool accept}) async {
    _requireSignedIn();
    final data = await callFunction(
      'respondToShootingStar',
      {'otherUid': _requiredOtherUid(otherUid), 'accept': accept},
    );
    final resultData = Map<String, dynamic>.from(data);
    if (resultData['responded'] != true) {
      throw StateError('Response was not recorded.');
    }
  }

  Future<ShootingStarAvailability> loadAvailabilityFor(String otherUid) async {
    final inbox = await loadInbox();
    return shootingStarAvailabilityFor(inbox, _requiredOtherUid(otherUid));
  }

  ShootingStarInbox _parseInbox(Map<String, dynamic> data) {
    final received = <ShootingStarReceived>[];
    final rawReceived = data['received'];
    if (rawReceived is List) {
      for (final item in rawReceived.whereType<Map>()) {
        final map = Map<String, dynamic>.from(item);
        final fromUid = map['fromUid']?.toString() ?? '';
        if (fromUid.isEmpty) continue;
        final rawProfile = map['profile'];
        received.add(
          ShootingStarReceived(
            fromUid: fromUid,
            displayName: map['displayName']?.toString() ?? 'Member',
            createdAtMs: _asInt(map['createdAtMs']),
            expiresAtMs: _asInt(map['expiresAtMs']),
            profile: rawProfile is Map
                ? Map<String, dynamic>.from(rawProfile)
                : <String, dynamic>{'uid': fromUid},
          ),
        );
      }
    }
    final sent = <ShootingStarSent>[];
    final rawSent = data['sent'];
    if (rawSent is List) {
      for (final item in rawSent.whereType<Map>()) {
        final map = Map<String, dynamic>.from(item);
        final toUid = map['toUid']?.toString() ?? '';
        if (toUid.isEmpty) continue;
        sent.add(
          ShootingStarSent(
            toUid: toUid,
            displayName: map['displayName']?.toString() ?? 'Member',
            state: _parseSentState(map['state']),
            createdAtMs: _asInt(map['createdAtMs']),
            expiresAtMs: _asInt(map['expiresAtMs']),
          ),
        );
      }
    }
    final rawQuota = data['quota'];
    final quotaMap =
        rawQuota is Map ? Map<String, dynamic>.from(rawQuota) : null;
    return ShootingStarInbox(
      received: received,
      sent: sent,
      quota: ShootingStarQuota(
        limit: quotaMap == null ? 1 : _asInt(quotaMap['limit']),
        windowMs: quotaMap == null ? 0 : _asInt(quotaMap['windowMs']),
        sentInWindow: quotaMap == null ? 0 : _asInt(quotaMap['sentInWindow']),
        nextFreeStarAtMs: quotaMap == null
            ? null
            : _asNullableInt(quotaMap['nextFreeStarAtMs']),
      ),
    );
  }

  ShootingStarSentState _parseSentState(Object? raw) {
    switch (raw) {
      case 'accepted':
        return ShootingStarSentState.accepted;
      case 'declined':
        return ShootingStarSentState.declined;
      case 'expired':
        return ShootingStarSentState.expired;
      case 'connected':
        return ShootingStarSentState.connected;
      default:
        return ShootingStarSentState.pending;
    }
  }

  int _asInt(Object? value) => value is num ? value.toInt() : 0;

  int? _asNullableInt(Object? value) => value is num ? value.toInt() : null;
}
