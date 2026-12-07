import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'ugc_text_policy.dart';

/// One row of the merged conversation list: a group conversation the
/// signed-in member belongs to. In this build every row is a Circle
/// conversation; free-form group chats join the same shape later.
class GroupConversationSummary {
  const GroupConversationSummary({
    required this.kind,
    required this.conversationId,
    required this.circleId,
    required this.title,
    required this.memberCount,
    required this.lastMessageAtMs,
    required this.lastMessagePreview,
  });

  final String kind;
  final String conversationId;
  final String circleId;
  final String title;
  final int memberCount;
  final int lastMessageAtMs;
  final String lastMessagePreview;

  bool get isCircle => kind == 'circle';

  factory GroupConversationSummary.fromMap(Map<String, dynamic> data) {
    return GroupConversationSummary(
      kind: data['kind']?.toString() ?? '',
      conversationId: data['conversationId']?.toString() ?? '',
      circleId: data['circleId']?.toString() ?? '',
      title: data['title']?.toString() ?? '',
      memberCount: (data['memberCount'] as num?)?.toInt() ?? 0,
      lastMessageAtMs: (data['lastMessageAtMs'] as num?)?.toInt() ?? 0,
      lastMessagePreview: data['lastMessagePreview']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toListRow() => <String, dynamic>{
        'kind': kind,
        'conversationId': conversationId,
        'circleId': circleId,
        'title': title,
        'memberCount': memberCount,
        'lastMessageAtMs': lastMessageAtMs,
        'lastMessagePreview': lastMessagePreview,
      };
}

class GroupMessage {
  const GroupMessage({
    required this.messageId,
    required this.senderUid,
    required this.text,
    required this.createdAtMs,
  });

  final String messageId;
  final String senderUid;
  final String text;
  final int createdAtMs;

  factory GroupMessage.fromMap(Map<String, dynamic> data) {
    return GroupMessage(
      messageId: data['messageId']?.toString() ?? '',
      senderUid: data['senderUid']?.toString() ?? '',
      text: data['text']?.toString() ?? '',
      createdAtMs: (data['createdAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class GroupMember {
  const GroupMember({
    required this.uid,
    required this.displayName,
    required this.role,
  });

  final String uid;
  final String displayName;
  final String role;

  factory GroupMember.fromMap(Map<String, dynamic> data) {
    return GroupMember(
      uid: data['uid']?.toString() ?? '',
      displayName: data['displayName']?.toString() ?? '',
      role: data['role']?.toString() ?? 'member',
    );
  }
}

class CircleConversationThread {
  const CircleConversationThread({
    required this.circleId,
    required this.circleName,
    required this.messages,
    required this.members,
    required this.hasMore,
  });

  final String circleId;
  final String circleName;
  final List<GroupMessage> messages;
  final List<GroupMember> members;
  final bool hasMore;
}

/// Client for the backend-only group messaging callables. Like the
/// Circles client, this service never touches Firestore directly:
/// membership, block, and history rules are enforced by the trusted
/// backend on every call.
class GroupMessagingService {
  GroupMessagingService({
    FirebaseFunctions? functions,
    FirebaseAuth? auth,
  })  : _functions = functions ?? FirebaseFunctions.instance,
        _auth = auth ?? FirebaseAuth.instance;

  final FirebaseFunctions _functions;
  final FirebaseAuth _auth;

  String _requireUid() {
    final uid = _auth.currentUser?.uid;
    if (uid == null) throw StateError('No signed-in user.');
    return uid;
  }

  Future<List<GroupConversationSummary>> listMyGroupConversations() async {
    _requireUid();
    final callable = _functions.httpsCallable('listMyGroupConversations');
    final result = await callable.call<Map<String, dynamic>>();
    final raw = result.data['conversations'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((item) =>
            GroupConversationSummary.fromMap(Map<String, dynamic>.from(item)))
        .where((item) => item.conversationId.isNotEmpty)
        .toList(growable: false);
  }

  Future<CircleConversationThread> listCircleConversationMessages(
    String circleId, {
    int? beforeMs,
    int? limit,
  }) async {
    _requireUid();
    final callable =
        _functions.httpsCallable('listCircleConversationMessages');
    final result = await callable.call<Map<String, dynamic>>({
      'circleId': circleId,
      if (beforeMs != null) 'beforeMs': beforeMs,
      if (limit != null) 'limit': limit,
    });
    final rawMessages = result.data['messages'];
    final rawMembers = result.data['members'];
    return CircleConversationThread(
      circleId: result.data['circleId']?.toString() ?? circleId,
      circleName: result.data['circleName']?.toString() ?? '',
      messages: rawMessages is List
          ? rawMessages
              .whereType<Map>()
              .map((item) =>
                  GroupMessage.fromMap(Map<String, dynamic>.from(item)))
              .toList(growable: false)
          : const [],
      members: rawMembers is List
          ? rawMembers
              .whereType<Map>()
              .map((item) =>
                  GroupMember.fromMap(Map<String, dynamic>.from(item)))
              .where((member) => member.uid.isNotEmpty)
              .toList(growable: false)
          : const [],
      hasMore: result.data['hasMore'] == true,
    );
  }

  Future<void> sendCircleConversationMessage({
    required String circleId,
    required String text,
  }) async {
    _requireUid();
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    if (trimmed.length > 2000) throw ArgumentError('Message is too long.');
    UgcTextPolicy.ensureAllowed(trimmed);

    final callable =
        _functions.httpsCallable('sendCircleConversationMessage');
    await callable.call<Map<String, dynamic>>({
      'circleId': circleId,
      'text': trimmed,
    });
  }
}
