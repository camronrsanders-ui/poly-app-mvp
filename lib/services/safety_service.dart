import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'callable_http.dart';

class SafetyService {
  SafetyService({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
  })  : _firestore = firestore ?? FirebaseFirestore.instance,
        _auth = auth ?? FirebaseAuth.instance;

  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;

  String blockId(String blockerUid, String blockedUid) =>
      '${blockerUid}_$blockedUid';

  String _requireUid() {
    final uid = _auth.currentUser?.uid;
    if (uid == null) throw StateError('No signed-in user.');
    return uid;
  }

  Future<void> blockUser(String blockedUid) async {
    final blockerUid = _requireUid();
    if (blockerUid == blockedUid) {
      throw ArgumentError('You cannot block yourself.');
    }

    await callFunction('blockUser', <String, dynamic>{
      'blockedUid': blockedUid,
    });
  }

  Future<void> unblockUser(String blockedUid) async {
    final blockerUid = _requireUid();
    if (blockerUid == blockedUid) {
      throw ArgumentError('You cannot unblock yourself.');
    }

    await callFunction('unblockUser', <String, dynamic>{
      'blockedUid': blockedUid,
    });
  }

  Future<List<Map<String, dynamic>>> listBlockedUsers() async {
    _requireUid();
    final data = await callFunction('listMyBlocks');
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    final raw = resultData['blocks'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .where((item) => (item['blockedUid']?.toString() ?? '').isNotEmpty)
        .toList(growable: false);
  }

  Future<void> reportUser({
    required String reportedUid,
    required String reason,
    String details = '',
    String contentType = 'account',
    String? contentId,
    String? conversationId,
  }) async {
    final reporterUid = _requireUid();
    if (reporterUid == reportedUid) {
      throw ArgumentError('You cannot report yourself.');
    }
    final safeReason = reason.trim();
    final safeDetails = details.trim();
    final safeContentType = contentType.trim();
    final safeContentId = contentId?.trim();
    final safeConversationId = conversationId?.trim();
    if (safeReason.isEmpty ||
        safeReason.length > 80 ||
        safeDetails.length > 2000 ||
        !const {'account', 'profile', 'message'}.contains(safeContentType) ||
        (safeContentId != null && safeContentId.length > 128) ||
        (safeConversationId != null && safeConversationId.length > 128)) {
      throw ArgumentError('Invalid report content.');
    }
    if (safeContentType == 'message' &&
        ((safeContentId?.isEmpty ?? true) ||
            (safeConversationId?.isEmpty ?? true))) {
      throw ArgumentError('Message reports require message context.');
    }

    await callFunction('submitReport', <String, dynamic>{
      'reportedUid': reportedUid,
      'reason': safeReason,
      'details': safeDetails,
      'contentType': safeContentType,
      if (safeContentId != null && safeContentId.isNotEmpty)
        'contentId': safeContentId,
      if (safeConversationId != null && safeConversationId.isNotEmpty)
        'conversationId': safeConversationId,
    });
  }

  Future<Set<String>> getBlockedUserIds() async {
    final uid = _requireUid();
    final outgoing = await _firestore
        .collection('blocks')
        .where('blockerUid', isEqualTo: uid)
        .get();
    return outgoing.docs
        .map((d) => d.data()['blockedUid'])
        .whereType<String>()
        .toSet();
  }
}
