import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'callable_http.dart';

class AccountService {
  AccountService({FirebaseAuth? auth})
      : _auth = auth ?? FirebaseAuth.instance;

  final FirebaseAuth _auth;

  Future<void> deleteMyAccount() async {
    final user = _auth.currentUser;
    if (user == null) throw StateError('No signed-in user.');

    try {
      final data = await callFunction('deleteMyAccount', <String, dynamic>{
        'confirmation': 'DELETE',
      });
      final resultData = data is Map
          ? Map<String, dynamic>.from(data)
          : const <String, dynamic>{};
      if (resultData['deleted'] != true) {
        throw StateError('Account deletion did not complete.');
      }
    } on FirebaseFunctionsException catch (error) {
      // A failed-precondition means recent authentication is required. An
      // internal error from this callable means the backend has left the
      // account in a paused, retryable deletion state. In either case, sign out
      // so the next login produces a fresh credential and the session gate can
      // route a pending deletion directly to the recovery screen.
      if (error.code == 'failed-precondition' || error.code == 'internal') {
        await _auth.signOut();
      }
      rethrow;
    }
  }
}
