import 'package:firebase_auth/firebase_auth.dart';

import 'callable_http.dart';

class SharedPlan {
  const SharedPlan({
    required this.planId,
    required this.creatorUid,
    required this.title,
    required this.note,
    required this.placeLabel,
    required this.plannedForMs,
    required this.cancelledAtMs,
    required this.status,
  });

  static const int _maxSupportedEpochMillis = 253402300799999;

  final String planId;
  final String creatorUid;
  final String title;
  final String note;
  final String placeLabel;
  final int? plannedForMs;
  final int? cancelledAtMs;
  final String status;

  static int? _trustedEpochMillis(dynamic value) {
    if (value is! int || value < 0 || value > _maxSupportedEpochMillis) {
      return null;
    }
    return value;
  }

  factory SharedPlan.fromMap(Map<String, dynamic> data) {
    return SharedPlan(
      planId: data['planId']?.toString() ?? '',
      creatorUid: data['creatorUid']?.toString() ?? '',
      title: data['title']?.toString() ?? '',
      note: data['note']?.toString() ?? '',
      placeLabel: data['placeLabel']?.toString() ?? '',
      plannedForMs: _trustedEpochMillis(data['plannedForMs']),
      cancelledAtMs: _trustedEpochMillis(data['cancelledAtMs']),
      status: data['status']?.toString() ?? '',
    );
  }
}

class SharedPlansService {
  SharedPlansService({FirebaseAuth? auth})
      : _auth = auth ?? FirebaseAuth.instance;

  static const Set<String> _displayableStatuses = {'active', 'cancelled'};

  final FirebaseAuth _auth;

  void _requireSignedIn() {
    if (_auth.currentUser == null) throw StateError('No signed-in user.');
  }

  String _requiredText(String value, String label, int maxLength) {
    final normalized = value.trim();
    if (normalized.isEmpty || normalized.length > maxLength) {
      throw ArgumentError('Invalid $label.');
    }
    return normalized;
  }

  String _optionalText(String value, String label, int maxLength) {
    final normalized = value.trim();
    if (normalized.length > maxLength) throw ArgumentError('Invalid $label.');
    return normalized;
  }

  Map<String, dynamic> _planPayload({
    required String conversationId,
    required String title,
    required DateTime plannedFor,
    required String placeLabel,
    required String note,
  }) {
    return {
      'conversationId': _requiredText(conversationId, 'conversation', 128),
      'title': _requiredText(title, 'title', 120),
      'plannedForMs': plannedFor.millisecondsSinceEpoch,
      'placeLabel': _optionalText(placeLabel, 'place label', 160),
      'note': _optionalText(note, 'note', 1200),
    };
  }

  Future<String> create({
    required String conversationId,
    required String title,
    required DateTime plannedFor,
    String placeLabel = '',
    String note = '',
  }) async {
    _requireSignedIn();
    final data = await callFunction(
      'createSharedPlan',
      _planPayload(
        conversationId: conversationId,
        title: title,
        plannedFor: plannedFor,
        placeLabel: placeLabel,
        note: note,
      ),
    );
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    return resultData['planId']?.toString() ?? '';
  }

  Future<List<SharedPlan>> list({required String conversationId}) async {
    _requireSignedIn();
    final data = await callFunction('listSharedPlans', {
      'conversationId': _requiredText(conversationId, 'conversation', 128),
    });
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    final raw = resultData['plans'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((item) => SharedPlan.fromMap(Map<String, dynamic>.from(item)))
        .where(
          (plan) =>
              plan.planId.isNotEmpty &&
              plan.creatorUid.isNotEmpty &&
              plan.title.trim().isNotEmpty &&
              plan.title.length <= 120 &&
              plan.plannedForMs != null &&
              _displayableStatuses.contains(plan.status),
        )
        .toList(growable: false);
  }

  Future<void> update({
    required String conversationId,
    required String planId,
    required String title,
    required DateTime plannedFor,
    String placeLabel = '',
    String note = '',
  }) async {
    _requireSignedIn();
    await callFunction('updateSharedPlan', {
      ..._planPayload(
        conversationId: conversationId,
        title: title,
        plannedFor: plannedFor,
        placeLabel: placeLabel,
        note: note,
      ),
      'planId': _requiredText(planId, 'plan', 128),
    });
  }

  Future<void> cancel({
    required String conversationId,
    required String planId,
  }) async {
    _requireSignedIn();
    await callFunction('cancelSharedPlan', {
      'conversationId': _requiredText(conversationId, 'conversation', 128),
      'planId': _requiredText(planId, 'plan', 128),
    });
  }
}
