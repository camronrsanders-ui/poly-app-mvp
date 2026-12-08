import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

class ConnectionService {
  ConnectionService({
    FirebaseAuth? auth,
    FirebaseFunctions? functions,
  })  : _auth = auth ?? FirebaseAuth.instance,
        _functions = functions ?? FirebaseFunctions.instance;

  final FirebaseAuth _auth;
  final FirebaseFunctions _functions;

  Future<bool> likeUser(String toUid) async {
    final fromUid = _auth.currentUser?.uid;
    if (fromUid == null) throw StateError('No signed-in user.');
    if (fromUid == toUid) throw ArgumentError('You cannot like yourself.');

    final callable = _functions.httpsCallable('likeProfile');
    final result = await callable.call<Map<String, dynamic>>({'toUid': toUid});
    return result.data['matched'] == true;
  }

  Future<void> passUser(String toUid) async {
    final fromUid = _auth.currentUser?.uid;
    if (fromUid == null) throw StateError('No signed-in user.');
    if (fromUid == toUid) throw ArgumentError('You cannot pass yourself.');

    final callable = _functions.httpsCallable('passProfile');
    final result = await callable.call<Map<String, dynamic>>({'toUid': toUid});
    if (result.data['passed'] != true) {
      throw StateError('Profile was not passed.');
    }
  }

  Future<List<Map<String, dynamic>>> loadConnections() async {
    if (_auth.currentUser == null) return const [];
    final callable = _functions.httpsCallable('listMyConnections');
    final result = await callable.call<Map<String, dynamic>>();
    final raw = result.data['connections'];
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
    final callable = _functions.httpsCallable('endConnection');
    final result = await callable.call<Map<String, dynamic>>({
      'otherUid': otherUid,
      if (trimmedNote.isNotEmpty) 'farewellNote': trimmedNote,
    });
    if (result.data['ended'] != true) {
      throw StateError('Connection was not ended.');
    }
  }
}
