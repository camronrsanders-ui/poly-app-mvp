import 'package:firebase_auth/firebase_auth.dart';

import 'callable_http.dart';

/// Client for the Past Connections callables (spec §5b).
///
/// The backend (functions/src/past_connections.ts) is the only surface
/// for §5b state: the `ended_connections` and `pair_block_history`
/// collections are callable-only in Firestore rules, and a blocked pair
/// has no Past Connections surface at all. This service is the thin
/// callable client; the Past Connections UI lands in the client PR.
class PastConnectionsService {
  PastConnectionsService({FirebaseAuth? auth})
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

  Future<Map<String, dynamic>> loadPastConnections() async {
    _requireSignedIn();
    final data = await callFunction('listMyPastConnections');
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    return resultData;
  }

  Future<void> returnPassedProfile(String toUid) async {
    _requireSignedIn();
    final data = await callFunction(
      'returnPassedProfile',
      {'toUid': _requiredOtherUid(toUid)},
    );
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    if (resultData['returned'] != true) {
      throw StateError('Profile was not returned.');
    }
  }

  Future<void> dismissPassedProfile(String toUid) async {
    _requireSignedIn();
    final data = await callFunction(
      'dismissPassedProfile',
      {'toUid': _requiredOtherUid(toUid)},
    );
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    if (resultData['dismissed'] != true) {
      throw StateError('Profile was not dismissed.');
    }
  }

  Future<void> requestReconnect(String otherUid) async {
    _requireSignedIn();
    final data = await callFunction(
      'requestReconnect',
      {'otherUid': _requiredOtherUid(otherUid)},
    );
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    if (resultData['requested'] != true) {
      throw StateError('Request was not sent.');
    }
  }

  Future<void> respondToReconnect(String otherUid, bool accept) async {
    _requireSignedIn();
    final data = await callFunction(
      'respondToReconnect',
      {'otherUid': _requiredOtherUid(otherUid), 'accept': accept},
    );
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    if (resultData['responded'] != true) {
      throw StateError('Response was not recorded.');
    }
  }

  Future<void> dismissEndedConnection(String otherUid) async {
    _requireSignedIn();
    final data = await callFunction(
      'dismissEndedConnection',
      {'otherUid': _requiredOtherUid(otherUid)},
    );
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    if (resultData['forgotten'] != true) {
      throw StateError('Connection was not forgotten.');
    }
  }
}
