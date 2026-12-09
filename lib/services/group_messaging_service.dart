import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'ugc_text_policy.dart';

/// One row of the merged conversation list: a group conversation the
/// signed-in member belongs to — a Circle conversation or a free-form
/// group chat.
class GroupConversationSummary {
  const GroupConversationSummary({
    required this.kind,
    required this.conversationId,
    required this.circleId,
    required this.title,
    required this.memberCount,
    required this.lastMessageAtMs,
    required this.lastMessagePreview,
    this.groupId = '',
  });

  final String kind;
  final String conversationId;
  final String circleId;
  final String title;
  final int memberCount;
  final int lastMessageAtMs;
  final String lastMessagePreview;
  final String groupId;

  bool get isCircle => kind == 'circle';
  bool get isGroup => kind == 'group';

  factory GroupConversationSummary.fromMap(Map<String, dynamic> data) {
    return GroupConversationSummary(
      kind: data['kind']?.toString() ?? '',
      conversationId: data['conversationId']?.toString() ?? '',
      circleId: data['circleId']?.toString() ?? '',
      title: data['title']?.toString() ?? '',
      memberCount: (data['memberCount'] as num?)?.toInt() ?? 0,
      lastMessageAtMs: (data['lastMessageAtMs'] as num?)?.toInt() ?? 0,
      lastMessagePreview: data['lastMessagePreview']?.toString() ?? '',
      groupId: data['groupId']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toListRow() => <String, dynamic>{
        'kind': kind,
        'conversationId': conversationId,
        'circleId': circleId,
        'groupId': groupId,
        'title': title,
        'memberCount': memberCount,
        'lastMessageAtMs': lastMessageAtMs,
        'lastMessagePreview': lastMessagePreview,
      };
}

/// A pending invite to a free-form group chat, addressed to the
/// signed-in member. Only pending invites are ever shaped for the
/// invitee: declining one leaves the person with no trace of the
/// group at all.
class GroupChatInviteSummary {
  const GroupChatInviteSummary({
    required this.inviteId,
    required this.groupId,
    required this.groupName,
    required this.inviterDisplayName,
    required this.createdAtMs,
  });

  final String inviteId;
  final String groupId;
  final String groupName;
  final String inviterDisplayName;
  final int createdAtMs;

  factory GroupChatInviteSummary.fromMap(Map<String, dynamic> data) {
    return GroupChatInviteSummary(
      inviteId: data['inviteId']?.toString() ?? '',
      groupId: data['groupId']?.toString() ?? '',
      groupName: data['groupName']?.toString() ?? '',
      inviterDisplayName: data['inviterDisplayName']?.toString() ?? '',
      createdAtMs: (data['createdAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// One invite as a group's members see it: pending or declined,
/// with the invitee's display name where it resolves.
class GroupChatInvite {
  const GroupChatInvite({
    required this.inviteId,
    required this.groupId,
    required this.inviterUid,
    required this.inviteeUid,
    required this.inviteeDisplayName,
    required this.status,
    required this.createdAtMs,
  });

  final String inviteId;
  final String groupId;
  final String inviterUid;
  final String inviteeUid;
  final String inviteeDisplayName;
  final String status;
  final int createdAtMs;

  bool get isPending => status == 'pending';
  bool get isDeclined => status == 'declined';

  factory GroupChatInvite.fromMap(Map<String, dynamic> data) {
    return GroupChatInvite(
      inviteId: data['inviteId']?.toString() ?? '',
      groupId: data['groupId']?.toString() ?? '',
      inviterUid: data['inviterUid']?.toString() ?? '',
      inviteeUid: data['inviteeUid']?.toString() ?? '',
      inviteeDisplayName: data['inviteeDisplayName']?.toString() ?? '',
      status: data['status']?.toString() ?? '',
      createdAtMs: (data['createdAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// The full conversation-list payload: merged rows plus the
/// caller's pending group invites.
class GroupConversationData {
  const GroupConversationData({
    required this.conversations,
    required this.groupInvites,
  });

  final List<GroupConversationSummary> conversations;
  final List<GroupChatInviteSummary> groupInvites;
}

class GroupChatThread {
  const GroupChatThread({
    required this.groupId,
    required this.groupName,
    required this.memberCount,
    required this.messages,
    required this.members,
    required this.hasMore,
    this.nextBeforeMs,
    this.nextBeforeSec,
    this.nextBeforeNanos,
    this.nextBeforeId,
    this.visibleSenderUids,
  });

  final String groupId;
  final String groupName;
  final int memberCount;
  final List<GroupMessage> messages;
  final List<GroupMember> members;
  final bool hasMore;

  /// Cursor for the next older page: the creation time and document
  /// id of the last RAW message of this page, before the backend's
  /// join-forward and blocked filtering. Null when the page was
  /// empty. Passing both back as beforeMs/beforeId resumes strictly
  /// after that document, so same-timestamp messages are never
  /// skipped or repeated across pages.
  final int? nextBeforeMs;

  /// Full-precision half of the cursor (v2): the raw document's
  /// timestamp seconds + nanoseconds. Passing these back with
  /// nextBeforeId resumes at the exact stored sort key; the
  /// millisecond value alone cannot (it truncates sub-millisecond
  /// differences and can skip messages sharing a millisecond).
  final int? nextBeforeSec;
  final int? nextBeforeNanos;
  final String? nextBeforeId;

  /// Server-authoritative visibility for retained history: when
  /// the request supplied the senders of the messages this client
  /// already holds, the response names the subset still visible to
  /// the viewer under the current blocked set. Null when the
  /// server did not revalidate (the field was not requested).
  final List<String>? visibleSenderUids;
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
    this.nextBeforeMs,
    this.nextBeforeSec,
    this.nextBeforeNanos,
    this.nextBeforeId,
    this.visibleSenderUids,
  });

  final String circleId;
  final String circleName;
  final List<GroupMessage> messages;
  final List<GroupMember> members;
  final bool hasMore;

  /// Cursor for the next older page — see [GroupChatThread].
  final int? nextBeforeMs;

  /// Full-precision half of the cursor (v2): the raw document's
  /// timestamp seconds + nanoseconds. Passing these back with
  /// nextBeforeId resumes at the exact stored sort key; the
  /// millisecond value alone cannot (it truncates sub-millisecond
  /// differences and can skip messages sharing a millisecond).
  final int? nextBeforeSec;
  final int? nextBeforeNanos;
  final String? nextBeforeId;

  /// Server-authoritative visibility for retained history: when
  /// the request supplied the senders of the messages this client
  /// already holds, the response names the subset still visible to
  /// the viewer under the current blocked set. Null when the
  /// server did not revalidate (the field was not requested).
  final List<String>? visibleSenderUids;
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
    final data = await listMyGroupConversationData();
    return data.conversations;
  }

  Future<GroupConversationData> listMyGroupConversationData() async {
    _requireUid();
    final callable = _functions.httpsCallable('listMyGroupConversations');
    final result = await callable.call<Map<String, dynamic>>();
    final raw = result.data['conversations'];
    final rawInvites = result.data['groupInvites'];
    return GroupConversationData(
      conversations: raw is List
          ? raw
              .whereType<Map>()
              .map((item) => GroupConversationSummary.fromMap(
                  Map<String, dynamic>.from(item)))
              .where((item) => item.conversationId.isNotEmpty)
              .toList(growable: false)
          : const [],
      groupInvites: rawInvites is List
          ? rawInvites
              .whereType<Map>()
              .map((item) => GroupChatInviteSummary.fromMap(
                  Map<String, dynamic>.from(item)))
              .where((item) => item.inviteId.isNotEmpty)
              .toList(growable: false)
          : const [],
    );
  }

  Future<CircleConversationThread> listCircleConversationMessages(
    String circleId, {
    int? beforeMs,
    int? beforeSec,
    int? beforeNanos,
    String? beforeId,
    int? limit,
    List<String>? knownSenderUids,
  }) async {
    _requireUid();
    final callable = _functions.httpsCallable('listCircleConversationMessages');
    final result = await callable.call<Map<String, dynamic>>({
      'circleId': circleId,
      if (beforeMs != null) 'beforeMs': beforeMs,
      if (beforeSec != null) 'beforeSec': beforeSec,
      if (beforeNanos != null) 'beforeNanos': beforeNanos,
      if (beforeId != null) 'beforeId': beforeId,
      if (limit != null) 'limit': limit,
      if (knownSenderUids != null) 'knownSenderUids': knownSenderUids,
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
      nextBeforeMs: (result.data['nextBeforeMs'] as num?)?.toInt(),
      nextBeforeSec: (result.data['nextBeforeSec'] as num?)?.toInt(),
      nextBeforeNanos: (result.data['nextBeforeNanos'] as num?)?.toInt(),
      nextBeforeId: result.data['nextBeforeId']?.toString(),
      visibleSenderUids: result.data['visibleSenderUids'] is List
          ? (result.data['visibleSenderUids'] as List)
              .map((uid) => uid.toString())
              .where((uid) => uid.isNotEmpty)
              .toList(growable: false)
          : null,
    );
  }

  Future<void> sendCircleConversationMessage({
    required String circleId,
    required String text,
    String? clientMessageId,
  }) async {
    _requireUid();
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    if (trimmed.length > 2000) throw ArgumentError('Message is too long.');
    UgcTextPolicy.ensureAllowed(trimmed);

    final callable = _functions.httpsCallable('sendCircleConversationMessage');
    await callable.call<Map<String, dynamic>>({
      'circleId': circleId,
      'text': trimmed,
      // Idempotency: the screen mints one id per draft and reuses it
      // on a retry, so the backend can dedupe a send whose response
      // was lost after the write landed.
      if (clientMessageId != null) 'clientMessageId': clientMessageId,
    });
  }

  /// Creates a group chat with the caller as its only member and
  /// one pending invite per invitee. Invitees join the group only
  /// by accepting; there are no silent adds.
  Future<String> createGroupChat({
    required String name,
    required List<String> inviteeUids,
  }) async {
    _requireUid();
    final trimmed = name.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (trimmed.isEmpty || trimmed.length > 80) {
      throw ArgumentError('Group names must be between 1 and 80 characters.');
    }
    UgcTextPolicy.ensureAllowed(trimmed);
    if (inviteeUids.isEmpty || inviteeUids.length > 20) {
      throw ArgumentError('Choose between 1 and 20 connections to invite.');
    }

    final callable = _functions.httpsCallable('createGroupChat');
    final result = await callable.call<Map<String, dynamic>>({
      'name': trimmed,
      'inviteeUids': inviteeUids,
    });
    return result.data['groupId']?.toString() ?? '';
  }

  Future<void> respondToGroupChatInvite({
    required String inviteId,
    required bool accept,
  }) async {
    _requireUid();
    final callable = _functions.httpsCallable('respondToGroupChatInvite');
    await callable.call<Map<String, dynamic>>({
      'inviteId': inviteId,
      'accept': accept,
    });
  }

  Future<void> inviteToGroupChat({
    required String groupId,
    required String inviteeUid,
  }) async {
    _requireUid();
    final callable = _functions.httpsCallable('inviteToGroupChat');
    await callable.call<Map<String, dynamic>>({
      'groupId': groupId,
      'inviteeUid': inviteeUid,
    });
  }

  Future<GroupChatThread> listGroupChatMessages(
    String groupId, {
    int? beforeMs,
    int? beforeSec,
    int? beforeNanos,
    String? beforeId,
    int? limit,
    List<String>? knownSenderUids,
  }) async {
    _requireUid();
    final callable = _functions.httpsCallable('listGroupChatMessages');
    final result = await callable.call<Map<String, dynamic>>({
      'groupId': groupId,
      if (beforeMs != null) 'beforeMs': beforeMs,
      if (beforeSec != null) 'beforeSec': beforeSec,
      if (beforeNanos != null) 'beforeNanos': beforeNanos,
      if (beforeId != null) 'beforeId': beforeId,
      if (limit != null) 'limit': limit,
      if (knownSenderUids != null) 'knownSenderUids': knownSenderUids,
    });
    final rawMessages = result.data['messages'];
    final rawMembers = result.data['members'];
    return GroupChatThread(
      groupId: result.data['groupId']?.toString() ?? groupId,
      groupName: result.data['groupName']?.toString() ?? '',
      memberCount: (result.data['memberCount'] as num?)?.toInt() ?? 0,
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
      nextBeforeMs: (result.data['nextBeforeMs'] as num?)?.toInt(),
      nextBeforeSec: (result.data['nextBeforeSec'] as num?)?.toInt(),
      nextBeforeNanos: (result.data['nextBeforeNanos'] as num?)?.toInt(),
      nextBeforeId: result.data['nextBeforeId']?.toString(),
      visibleSenderUids: result.data['visibleSenderUids'] is List
          ? (result.data['visibleSenderUids'] as List)
              .map((uid) => uid.toString())
              .where((uid) => uid.isNotEmpty)
              .toList(growable: false)
          : null,
    );
  }

  Future<void> sendGroupChatMessage({
    required String groupId,
    required String text,
    String? clientMessageId,
  }) async {
    _requireUid();
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    if (trimmed.length > 2000) throw ArgumentError('Message is too long.');
    UgcTextPolicy.ensureAllowed(trimmed);

    final callable = _functions.httpsCallable('sendGroupChatMessage');
    await callable.call<Map<String, dynamic>>({
      'groupId': groupId,
      'text': trimmed,
      // Idempotency: see sendCircleConversationMessage.
      if (clientMessageId != null) 'clientMessageId': clientMessageId,
    });
  }

  Future<List<GroupChatInvite>> listGroupChatInvites(String groupId) async {
    _requireUid();
    final callable = _functions.httpsCallable('listGroupChatInvites');
    final result = await callable.call<Map<String, dynamic>>({
      'groupId': groupId,
    });
    final raw = result.data['invites'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((item) => GroupChatInvite.fromMap(Map<String, dynamic>.from(item)))
        .where((item) => item.inviteId.isNotEmpty)
        .toList(growable: false);
  }

  Future<void> leaveGroupChat({required String groupId}) async {
    _requireUid();
    final callable = _functions.httpsCallable('leaveGroupChat');
    await callable.call<Map<String, dynamic>>({
      'groupId': groupId,
    });
  }
}
