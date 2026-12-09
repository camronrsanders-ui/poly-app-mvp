import 'dart:math';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'callable_http.dart';

/// The server refused to record a Discover decision (Pass or interest)
/// because the caller reached their tier's rolling-24-hour decision
/// limit. Browsing is unaffected — only recording further decisions
/// pauses until the window moves. The UI renders this as a plain limit
/// state, never as an error and never with a purchase prompt.
class DiscoverDecisionLimitException implements Exception {
  const DiscoverDecisionLimitException(this.limit);

  /// The tier's decision limit inside the rolling 24 hours (interim 50
  /// on the free tier; the server is the source of the number).
  final int limit;

  @override
  String toString() => 'Discover decision limit reached.';
}

class ConnectionService {
  ConnectionService({FirebaseAuth? auth})
      : _auth = auth ?? FirebaseAuth.instance;

  final FirebaseAuth _auth;

  /// Translates the server's decision-limit refusal into the typed
  /// exception the Discover UI renders as a limit state. Every other
  /// functions error is rethrown untouched.
  Never _throwForDecisionLimit(FirebaseFunctionsException error) {
    final details = error.details;
    final reason = details is Map ? details['reason'] : null;

    if (error.code == 'failed-precondition' &&
        reason == 'discover-decision-limit') {
      final rawLimit = details is Map ? details['limit'] : null;

      throw DiscoverDecisionLimitException(
        rawLimit is num ? rawLimit.toInt() : 0,
      );
    }

    throw error;
  }

  /// Generates the idempotency key for one Discover decision action.
  /// The server records the key on the decision document it creates,
  /// so every recorded decision carries the key of the request that
  /// created it. Independently of the key, the server never charges
  /// the decision allowance twice for an already-recorded decision.
  static String _newDecisionRequestId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40; // UUID version 4.
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // UUID variant 1.
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }

  Future<bool> likeUser(String toUid) async {
    final fromUid = _auth.currentUser?.uid;
    if (fromUid == null) throw StateError('No signed-in user.');
    if (fromUid == toUid) throw ArgumentError('You cannot like yourself.');

    try {
      final data = await callFunction('likeProfile', {
        'toUid': toUid,
        'requestId': _newDecisionRequestId(),
      });
      final resultData = data is Map
          ? Map<String, dynamic>.from(data)
          : const <String, dynamic>{};
      return resultData['matched'] == true;
    } on FirebaseFunctionsException catch (error) {
      _throwForDecisionLimit(error);
    }
  }

  Future<void> passUser(String toUid) async {
    final fromUid = _auth.currentUser?.uid;
    if (fromUid == null) throw StateError('No signed-in user.');
    if (fromUid == toUid) throw ArgumentError('You cannot pass yourself.');

    try {
      final data = await callFunction('passProfile', {
        'toUid': toUid,
        'requestId': _newDecisionRequestId(),
      });
      final resultData = data is Map
          ? Map<String, dynamic>.from(data)
          : const <String, dynamic>{};
      if (resultData['passed'] != true) {
        throw StateError('Profile was not passed.');
      }
    } on FirebaseFunctionsException catch (error) {
      _throwForDecisionLimit(error);
    }
  }

  Future<List<Map<String, dynamic>>> loadConnections() async {
    if (_auth.currentUser == null) return const [];
    final data = await callFunction('listMyConnections');
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    final raw = resultData['connections'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  Future<void> endConnection(String otherUid, {String? farewellNote}) async {
    final currentUid = _auth.currentUser?.uid;
    if (currentUid == null) throw StateError('No signed-in user.');
    if (currentUid == otherUid) throw ArgumentError('Invalid connection.');

    // The farewell note is sent only when it has content: an absent
    // or blank note ends the connection without a note (the backend
    // treats blank the same way, but the client never sends one).
    final trimmedNote = farewellNote?.trim() ?? '';
    final data = await callFunction('endConnection', {
      'otherUid': otherUid,
      if (trimmedNote.isNotEmpty) 'farewellNote': trimmedNote,
    });
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    if (resultData['ended'] != true) {
      throw StateError('Connection was not ended.');
    }
  }
}
