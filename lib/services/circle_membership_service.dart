import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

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
  CircleMembershipService({
    FirebaseAuth? auth,
    FirebaseFunctions? functions,
  })  : _auth = auth ?? FirebaseAuth.instance,
        _functions = functions ?? FirebaseFunctions.instance;

  final FirebaseAuth _auth;
  final FirebaseFunctions _functions;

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

    final callable = _functions.httpsCallable('createCircle');

    final HttpsCallableResult<Map<String, dynamic>> result;

    try {
      result = await callable.call<Map<String, dynamic>>({
        'name': cleanName,
      });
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

    final circleId = result.data['circleId']?.toString() ?? '';

    if (circleId.isEmpty) {
      throw StateError(
        'Circle creation did not return an ID.',
      );
    }

    return CircleSummary(
      circleId: circleId,
      name: result.data['name']?.toString() ?? cleanName,
      ownerUid: _auth.currentUser?.uid ?? '',
      role: result.data['role']?.toString() ?? 'owner',
      memberCount: int.tryParse(
            result.data['memberCount']?.toString() ?? '',
          ) ??
          1,
    );
  }

  Future<CircleMembershipSnapshot> listMyCircles() async {
    _requireSignedIn();

    final callable = _functions.httpsCallable('listMyCircles');

    final result = await callable.call<Map<String, dynamic>>();

    final rawCircles = result.data['circles'];
    final rawInvites = result.data['invites'];
    final rawArchived = result.data['archivedCircles'];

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

    final callable = _functions.httpsCallable(
      'inviteCircleMember',
    );

    final result = await callable.call<Map<String, dynamic>>({
      'circleId': circleId,
      'inviteeUid': inviteeUid,
    });

    if (result.data['invited'] != true) {
      throw StateError(
        'Circle invitation was not created.',
      );
    }

    return result.data['inviteId']?.toString() ?? '';
  }

  Future<bool> respondToInvite({
    required String inviteId,
    required bool accept,
  }) async {
    _requireSignedIn();

    final callable = _functions.httpsCallable(
      'respondToCircleInvite',
    );

    final result = await callable.call<Map<String, dynamic>>({
      'inviteId': inviteId,
      'accept': accept,
    });

    return result.data['accepted'] == true;
  }

  Future<void> leaveCircle(
    String circleId,
  ) async {
    _requireSignedIn();

    final callable = _functions.httpsCallable('leaveCircle');

    final result = await callable.call<Map<String, dynamic>>({
      'circleId': circleId,
    });

    if (result.data['left'] != true) {
      throw StateError(
        'Circle was not left.',
      );
    }
  }

  Future<void> archiveCircle(
    String circleId,
  ) async {
    _requireSignedIn();

    final callable = _functions.httpsCallable('archiveCircle');

    final result = await callable.call<Map<String, dynamic>>({
      'circleId': circleId,
    });

    if (result.data['archived'] != true) {
      throw StateError(
        'Circle was not archived.',
      );
    }
  }

  Future<void> unarchiveCircle(
    String circleId,
  ) async {
    _requireSignedIn();

    final callable = _functions.httpsCallable('unarchiveCircle');

    final result = await callable.call<Map<String, dynamic>>({
      'circleId': circleId,
    });

    if (result.data['unarchived'] != true) {
      throw StateError(
        'Circle was not restored.',
      );
    }
  }
}
