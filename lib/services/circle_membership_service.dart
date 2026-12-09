import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'callable_http.dart';

class CircleSummary {
  const CircleSummary({
    required this.circleId,
    required this.name,
    required this.ownerUid,
    required this.role,
    required this.memberCount,
    this.members = const <Map<String, dynamic>>[],
  });

  final String circleId;
  final String name;
  final String ownerUid;
  final String role;
  final int memberCount;
  final List<Map<String, dynamic>> members;

  bool get isOwner => role == 'owner';

  factory CircleSummary.fromMap(
    Map<String, dynamic> data,
  ) {
    final rawMembers = data['members'];

    final members = rawMembers is List
        ? rawMembers
            .whereType<Map>()
            .map(
              (item) => Map<String, dynamic>.from(
                item,
              ),
            )
            .where(
              (member) => member['uid']?.toString().isNotEmpty == true,
            )
            .toList(
              growable: false,
            )
        : const <Map<String, dynamic>>[];

    return CircleSummary(
      circleId: data['circleId']?.toString() ?? '',
      name: data['name']?.toString() ?? '',
      ownerUid: data['ownerUid']?.toString() ?? '',
      role: data['role']?.toString() ?? 'member',
      memberCount: int.tryParse(
            data['memberCount']?.toString() ?? '',
          ) ??
          1,
      members: members,
    );
  }
}

class CircleInviteSummary {
  const CircleInviteSummary({
    required this.inviteId,
    required this.circleId,
    required this.circleName,
    required this.inviterUid,
  });

  final String inviteId;
  final String circleId;
  final String circleName;
  final String inviterUid;

  factory CircleInviteSummary.fromMap(
    Map<String, dynamic> data,
  ) {
    return CircleInviteSummary(
      inviteId: data['inviteId']?.toString() ?? '',
      circleId: data['circleId']?.toString() ?? '',
      circleName: data['circleName']?.toString() ?? '',
      inviterUid: data['inviterUid']?.toString() ?? '',
    );
  }
}

class ArchivedCircleSummary {
  const ArchivedCircleSummary({
    required this.circleId,
    required this.name,
    required this.memberCount,
    this.archivedAt,
  });

  final String circleId;
  final String name;
  final int memberCount;
  final DateTime? archivedAt;

  factory ArchivedCircleSummary.fromMap(
    Map<String, dynamic> data,
  ) {
    final rawArchivedAt = data['archivedAt'];

    final DateTime? archivedAt;
    if (rawArchivedAt is String) {
      archivedAt = DateTime.tryParse(rawArchivedAt);
    } else if (rawArchivedAt is num) {
      archivedAt = DateTime.fromMillisecondsSinceEpoch(
        rawArchivedAt.toInt(),
      );
    } else {
      archivedAt = null;
    }

    return ArchivedCircleSummary(
      circleId: data['circleId']?.toString() ?? '',
      name: data['name']?.toString() ?? '',
      memberCount: int.tryParse(
            data['memberCount']?.toString() ?? '',
          ) ??
          1,
      archivedAt: archivedAt,
    );
  }
}

class CircleMembershipSnapshot {
  const CircleMembershipSnapshot({
    required this.circles,
    required this.invites,
    this.archivedCircles = const <ArchivedCircleSummary>[],
  });

  final List<CircleSummary> circles;
  final List<CircleInviteSummary> invites;
  final List<ArchivedCircleSummary> archivedCircles;
}

/// The server refused Circle creation because the caller already owns as
/// many Circles as their tier allows. This is a plan limit, not a failure:
/// the UI renders it as a plain limit state. There is no purchase path to
/// offer instead — billing is not enabled.
class CircleCreationLimitException implements Exception {
  const CircleCreationLimitException(this.limit);

  /// Maximum Circles the caller's tier may own (2 on the free tier).
  final int limit;

  @override
  String toString() => 'Free profiles can create $limit Circles.';
}

class CircleMembershipService {
  CircleMembershipService({FirebaseAuth? auth})
      : _auth = auth ?? FirebaseAuth.instance;

  final FirebaseAuth _auth;

  void _requireSignedIn() {
    if (_auth.currentUser == null) {
      throw StateError('No signed-in user.');
    }
  }

  Future<CircleSummary> createCircle(
    String name,
  ) async {
    _requireSignedIn();

    final cleanName = name.trim();

    if (cleanName.isEmpty) {
      throw ArgumentError('Circle name is required.');
    }

    final Map<String, dynamic> resultData;

    try {
      final data = await callFunction('createCircle', {
        'name': cleanName,
      });
      resultData = data is Map
          ? Map<String, dynamic>.from(data)
          : const <String, dynamic>{};
    } on FirebaseFunctionsException catch (error) {
      final details = error.details;
      final reason = details is Map ? details['reason'] : null;

      if (error.code == 'failed-precondition' &&
          reason == 'circle-creation-limit') {
        final rawLimit = details is Map ? details['limit'] : null;

        throw CircleCreationLimitException(
          rawLimit is num ? rawLimit.toInt() : 2,
        );
      }

      rethrow;
    }

    final circleId = resultData['circleId']?.toString() ?? '';

    if (circleId.isEmpty) {
      throw StateError(
        'Circle creation did not return an ID.',
      );
    }

    return CircleSummary(
      circleId: circleId,
      name: resultData['name']?.toString() ?? cleanName,
      ownerUid: _auth.currentUser?.uid ?? '',
      role: resultData['role']?.toString() ?? 'owner',
      memberCount: int.tryParse(
            resultData['memberCount']?.toString() ?? '',
          ) ??
          1,
    );
  }

  Future<CircleMembershipSnapshot> listMyCircles() async {
    _requireSignedIn();

    final data = await callFunction('listMyCircles');

    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};

    final rawCircles = resultData['circles'];
    final rawInvites = resultData['invites'];
    final rawArchived = resultData['archivedCircles'];

    final circles = rawCircles is List
        ? rawCircles
            .whereType<Map>()
            .map(
              (item) => CircleSummary.fromMap(
                Map<String, dynamic>.from(item),
              ),
            )
            .where(
              (circle) => circle.circleId.isNotEmpty,
            )
            .toList(growable: false)
        : const <CircleSummary>[];

    final invites = rawInvites is List
        ? rawInvites
            .whereType<Map>()
            .map(
              (item) => CircleInviteSummary.fromMap(
                Map<String, dynamic>.from(item),
              ),
            )
            .where(
              (invite) => invite.inviteId.isNotEmpty,
            )
            .toList(growable: false)
        : const <CircleInviteSummary>[];

    final archivedCircles = rawArchived is List
        ? rawArchived
            .whereType<Map>()
            .map(
              (item) => ArchivedCircleSummary.fromMap(
                Map<String, dynamic>.from(item),
              ),
            )
            .where(
              (circle) => circle.circleId.isNotEmpty,
            )
            .toList(growable: false)
        : const <ArchivedCircleSummary>[];

    return CircleMembershipSnapshot(
      circles: circles,
      invites: invites,
      archivedCircles: archivedCircles,
    );
  }

  Future<String> inviteMember({
    required String circleId,
    required String inviteeUid,
  }) async {
    _requireSignedIn();

    final data = await callFunction('inviteCircleMember', {
      'circleId': circleId,
      'inviteeUid': inviteeUid,
    });

    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};

    if (resultData['invited'] != true) {
      throw StateError(
        'Circle invitation was not created.',
      );
    }

    return resultData['inviteId']?.toString() ?? '';
  }

  Future<bool> respondToInvite({
    required String inviteId,
    required bool accept,
  }) async {
    _requireSignedIn();

    final data = await callFunction('respondToCircleInvite', {
      'inviteId': inviteId,
      'accept': accept,
    });

    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};

    return resultData['accepted'] == true;
  }

  Future<void> leaveCircle(
    String circleId,
  ) async {
    _requireSignedIn();

    final data = await callFunction('leaveCircle', {
      'circleId': circleId,
    });

    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};

    if (resultData['left'] != true) {
      throw StateError(
        'Circle was not left.',
      );
    }
  }

  Future<void> archiveCircle(
    String circleId,
  ) async {
    _requireSignedIn();

    final data = await callFunction('archiveCircle', {
      'circleId': circleId,
    });

    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};

    if (resultData['archived'] != true) {
      throw StateError(
        'Circle was not archived.',
      );
    }
  }

  Future<void> unarchiveCircle(
    String circleId,
  ) async {
    _requireSignedIn();

    final data = await callFunction('unarchiveCircle', {
      'circleId': circleId,
    });

    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};

    if (resultData['unarchived'] != true) {
      throw StateError(
        'Circle was not restored.',
      );
    }
  }
}
