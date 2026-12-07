import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

/// Client for the Past Connections callables (spec §5b).
///
/// The backend (functions/src/past_connections.ts) is the only surface
/// for §5b state: the `ended_connections` and `pair_block_history`
/// collections are callable-only in Firestore rules, and a blocked pair
/// has no Past Connections surface at all. This service is the thin
/// callable client; the Past Connections UI lands in the client PR.
class PastConnectionsService {
  PastConnectionsService({
    FirebaseAuth? auth,
    FirebaseFunctions? functions,
  })  : _auth = auth ?? FirebaseAuth.instance,
        _functions = functions ?? FirebaseFunctions.instance;

  final FirebaseAuth _auth;
  final FirebaseFunctions _functions;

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
    final callable = _functions.httpsCallable('listMyPastConnections');
    final result = await callable.call<Map<String, dynamic>>();
    return result.data;
  }

  Future<void> returnPassedProfile(String toUid) async {
    _requireSignedIn();
    final callable = _functions.httpsCallable('returnPassedProfile');
    final result = await callable.call<Map<String, dynamic>>(
      {'toUid': _requiredOtherUid(toUid)},
    );
    if (result.data['returned'] != true) {
      throw StateError('Profile was not returned.');
    }
  }

  Future<void> dismissPassedProfile(String toUid) async {
    _requireSignedIn();
    final callable = _functions.httpsCallable('dismissPassedProfile');
    final result = await callable.call<Map<String, dynamic>>(
      {'toUid': _requiredOtherUid(toUid)},
    );
    if (result.data['dismissed'] != true) {
      throw StateError('Profile was not dismissed.');
    }
  }

  Future<void> requestReconnect(String otherUid) async {
    _requireSignedIn();
    final callable = _functions.httpsCallable('requestReconnect');
    final result = await callable.call<Map<String, dynamic>>(
      {'otherUid': _requiredOtherUid(otherUid)},
    );
    if (result.data['requested'] != true) {
      throw StateError('Request was not sent.');
    }
  }

  Future<void> respondToReconnect(String otherUid, bool accept) async {
    _requireSignedIn();
    final callable = _functions.httpsCallable('respondToReconnect');
    final result = await callable.call<Map<String, dynamic>>(
      {'otherUid': _requiredOtherUid(otherUid), 'accept': accept},
    );
    if (result.data['responded'] != true) {
      throw StateError('Response was not recorded.');
    }
  }

  Future<void> dismissEndedConnection(String otherUid) async {
    _requireSignedIn();
    final callable = _functions.httpsCallable('dismissEndedConnection');
    final result = await callable.call<Map<String, dynamic>>(
      {'otherUid': _requiredOtherUid(otherUid)},
    );
    if (result.data['forgotten'] != true) {
      throw StateError('Connection was not forgotten.');
    }
  }
}
