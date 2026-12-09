// Group messaging vocabulary, validation, and pure document logic.
//
// The callables in group_messaging.ts own all Firestore access; this
// module owns the rules that must stay testable without a database: the
// UGC text policy mirror, the blocked-pair rule, join-forward history
// filtering, and the shapes returned to clients. Timestamps travel as
// epoch millis here; the callable layer converts to/from Firestore
// Timestamps at the boundary.

export const GROUP_MESSAGE_MAX_LENGTH = 2000;
export const GROUP_NAME_MAX_LENGTH = 80;
export const GROUP_MESSAGES_MAX_PAGE = 100;
export const GROUP_MESSAGE_PREVIEW_MAX_LENGTH = 140;

// The severe-content patterns below mirror ugcTextAllowed in
// firestore.rules exactly: the same five alternatives, applied to the
// lower-cased text. The rules remain the enforcement of last resort for
// client-written data; group messages are backend-only, so this mirror
// is the enforcement for them. Keep the two in step.
const severePatterns = [
  /(i will|i am going to) +(kill|rape|hurt) +(you|u)/,
  /kill +yourself/,
  /(looking +for|seeking|want +to +meet|dm +me +if).{0,32}(minor|underage|child|kid)/,
  /(sex|nudes?|naked|porn|explicit).{0,24}(with|from|of).{0,24}(minor|underage|child|kid)/,
  /(minor|underage|child|kid).{0,24}(sex|nudes?|naked|porn|explicit)/,
];

export function groupTextAllowed(text: string): boolean {
  const normalized = String(text ?? '').toLowerCase();
  return !severePatterns.some((pattern) => pattern.test(normalized));
}

export function normalizeGroupMessageText(raw: unknown): string {
  const text = String(raw ?? '').trim();
  if (!text || text.length > GROUP_MESSAGE_MAX_LENGTH) {
    throw new Error(
      `Messages must be between 1 and ${GROUP_MESSAGE_MAX_LENGTH} characters.`,
    );
  }
  if (!groupTextAllowed(text)) {
    throw new Error('Message contains prohibited content.');
  }
  return text;
}

export function normalizeGroupName(raw: unknown): string {
  const name = String(raw ?? '')
    .trim()
    .replace(/\s+/g, ' ');
  if (!name || name.length > GROUP_NAME_MAX_LENGTH) {
    throw new Error(
      `Group names must be between 1 and ${GROUP_NAME_MAX_LENGTH} characters.`,
    );
  }
  if (!groupTextAllowed(name)) {
    throw new Error('Group name contains prohibited content.');
  }
  return name;
}

// Converts a Firestore Timestamp, a Date, epoch millis, or a
// {toMillis()} / {_seconds} shaped value into epoch millis. Returns 0
// for anything unrecognized so missing timestamps fail closed (a
// membership with no join time sees no history).
export function timestampToMs(value: unknown): number {
  if (typeof value === 'number' && Number.isFinite(value)) return value;
  if (value instanceof Date) return value.getTime();
  if (value && typeof value === 'object') {
    const candidate = value as {
      toMillis?: unknown;
      _seconds?: unknown;
      seconds?: unknown;
    };
    if (typeof candidate.toMillis === 'function') {
      const ms = (candidate.toMillis as () => unknown).call(value);
      return typeof ms === 'number' && Number.isFinite(ms) ? ms : 0;
    }
    const seconds =
      typeof candidate._seconds === 'number'
        ? candidate._seconds
        : typeof candidate.seconds === 'number'
          ? candidate.seconds
          : null;
    if (seconds !== null) return seconds * 1000;
  }
  return 0;
}

// A member's history window starts at their most recent join: a rejoin
// (rejoinedAt) restarts the window, per the join-forward default.
export function membershipJoinedAtMs(
  membership: Record<string, unknown> | null | undefined,
): number {
  if (!membership) return 0;
  const rejoined = timestampToMs(membership['rejoinedAt']);
  if (rejoined > 0) return rejoined;
  return timestampToMs(membership['joinedAt']);
}

export interface BlockPairDoc {
  blockerUid?: unknown;
  blockedUid?: unknown;
}

// The set of uids that have a blocks doc in either direction with the
// viewer. Members in this set, and their messages, are invisible to the
// viewer (mutual invisibility).
export function blockedUidsForViewer(
  viewerUid: string,
  blockDocs: Iterable<BlockPairDoc | null | undefined>,
): Set<string> {
  const blocked = new Set<string>();
  for (const doc of blockDocs) {
    if (!doc) continue;
    const blockerUid = String(doc.blockerUid ?? '');
    const blockedUid = String(doc.blockedUid ?? '');
    if (blockerUid === viewerUid && blockedUid) blocked.add(blockedUid);
    if (blockedUid === viewerUid && blockerUid) blocked.add(blockerUid);
  }
  return blocked;
}

export function blockPairKey(a: string, b: string): string {
  return [a, b].sort().join('_');
}

// The set of unordered pair keys that have a blocks doc in either
// direction, built from raw blocks docs.
export function blockPairSet(
  blockDocs: Iterable<BlockPairDoc | null | undefined>,
): Set<string> {
  const pairs = new Set<string>();
  for (const doc of blockDocs) {
    if (!doc) continue;
    const blockerUid = String(doc.blockerUid ?? '');
    const blockedUid = String(doc.blockedUid ?? '');
    if (blockerUid && blockedUid && blockerUid !== blockedUid) {
      pairs.add(blockPairKey(blockerUid, blockedUid));
    }
  }
  return pairs;
}

// All-pairs block check over a uid set: true when any pair in the set
// has a block in either direction. Used at group create/invite/accept
// time so blocked pairs never share a group.
export function hasAnyBlockedPair(
  uids: Iterable<string>,
  blockedPairs: ReadonlySet<string>,
): boolean {
  const unique = [...new Set([...uids].filter((uid) => uid))];
  for (let i = 0; i < unique.length; i++) {
    for (let j = i + 1; j < unique.length; j++) {
      if (blockedPairs.has(blockPairKey(unique[i], unique[j]))) return true;
    }
  }
  return false;
}

export interface GroupMessageShape {
  senderUid?: unknown;
  createdAtMs?: unknown;
}

// Drops messages sent by members blocked with the viewer (either
// direction), preserving order.
export function filterBlockedMessages<T extends GroupMessageShape>(
  messages: readonly T[],
  blockedUids: ReadonlySet<string>,
): T[] {
  return messages.filter(
    (message) => !blockedUids.has(String(message.senderUid ?? '')),
  );
}

export interface GroupMemberShape {
  uid?: unknown;
}

// Drops members blocked with the viewer (either direction), preserving
// order. The viewer always sees themselves.
export function filterBlockedMembers<T extends GroupMemberShape>(
  members: readonly T[],
  viewerUid: string,
  blockedUids: ReadonlySet<string>,
): T[] {
  return members.filter((member) => {
    const uid = String(member.uid ?? '');
    return uid === viewerUid || !blockedUids.has(uid);
  });
}

// Join-forward history: a member sees messages from their own join
// forward, never earlier ones.
export function filterMessagesFromJoinForward<T extends GroupMessageShape>(
  messages: readonly T[],
  joinedAtMs: number,
): T[] {
  return messages.filter(
    (message) => Number(message.createdAtMs ?? 0) >= joinedAtMs,
  );
}

export interface GroupMessageView {
  messageId: string;
  senderUid: string;
  text: string;
  createdAtMs: number;
}

export function toGroupMessageView(
  messageId: string,
  data: Record<string, unknown>,
): GroupMessageView {
  return {
    messageId,
    senderUid: String(data['senderUid'] ?? ''),
    text: String(data['text'] ?? ''),
    createdAtMs: timestampToMs(data['createdAt'] ?? data['createdAtMs']),
  };
}

/// The full-precision sort key of one raw message document: the
/// Firestore timestamp's seconds + nanoseconds plus the document
/// id. The display timestamp (createdAtMs) truncates to
/// milliseconds, which is NOT precise enough to resume a page:
/// messages written inside the same millisecond can differ in
/// nanoseconds, and a cursor rebuilt from the truncated value
/// sorts differently from the stored documents, silently skipping
/// rows that share the millisecond.
export interface GroupMessageRawKey {
  sec: number;
  nanos: number;
  messageId: string;
}

/// Extracts the raw sort key from a message document's data. A
/// stored Firestore Timestamp keeps full seconds + nanoseconds; a
/// legacy document carrying only a numeric createdAtMs is exact to
/// the millisecond by construction, so its key derives from that.
export function groupMessageRawKey(
  messageId: string,
  data: Record<string, unknown>,
): GroupMessageRawKey | null {
  const createdAt = data['createdAt'];
  if (createdAt !== null && typeof createdAt === 'object') {
    const sec = (createdAt as {seconds?: unknown}).seconds;
    const nanos = (createdAt as {nanoseconds?: unknown}).nanoseconds;
    if (typeof sec === 'number' && typeof nanos === 'number') {
      return {sec, nanos, messageId};
    }
  }
  return groupMessageRawKeyFromMs(messageId, data['createdAtMs']);
}

/// The raw sort key for a document known only by its millisecond
/// timestamp (exact: the stored value has no sub-ms part).
export function groupMessageRawKeyFromMs(
  messageId: string,
  createdAtMs: unknown,
): GroupMessageRawKey | null {
  if (typeof createdAtMs !== 'number' || !Number.isFinite(createdAtMs)) {
    return null;
  }
  return {
    sec: Math.floor(createdAtMs / 1000),
    nanos: (createdAtMs % 1000) * 1000000,
    messageId,
  };
}

export interface GroupMessagePageCursor {
  nextBeforeMs: number | null;
  nextBeforeSec: number | null;
  nextBeforeNanos: number | null;
  nextBeforeId: string | null;
}

/// The cursor for the next older page of a thread (cursor v2),
/// taken from the last RAW document of the current page — before
/// join-forward and blocked filtering are applied. A page whose
/// messages all filter out must still advance the cursor: deriving
/// it from the visible messages instead would re-serve the same
/// filtered page forever (or end history early at a filtered
/// tail). The continuation carries the raw document's full
/// seconds + nanoseconds + id, so resuming with startAfter matches
/// the stored sort key exactly; nextBeforeMs is kept alongside for
/// the legacy millisecond-only resume path. All fields are null
/// when the page was empty.
export function groupMessagePageCursor(
  lastRawKey: GroupMessageRawKey | null,
  lastRawMs: number | null,
): GroupMessagePageCursor {
  if (!lastRawKey) {
    return {
      nextBeforeMs: null,
      nextBeforeSec: null,
      nextBeforeNanos: null,
      nextBeforeId: null,
    };
  }
  return {
    nextBeforeMs: lastRawMs,
    nextBeforeSec: lastRawKey.sec,
    nextBeforeNanos: lastRawKey.nanos,
    nextBeforeId: lastRawKey.messageId,
  };
}

/// The subset of the client's already-loaded sender uids whose
/// messages remain visible to the viewer, judged by the server
/// against the viewer's CURRENT blocked set (either direction).
/// The client sends the senders of every message it has retained
/// (head + paged history); any sender missing from this answer has
/// become invisible since those messages were fetched — a block
/// landed somewhere — and the client drops their retained
/// messages. The answer never says WHY a sender is missing, and
/// the blocked set itself is never returned. Input is deduped and
/// capped so a client cannot make the check unbounded.
export function visibleKnownSenderUids(
  knownSenderUids: readonly unknown[],
  blockedUids: ReadonlySet<string>,
): string[] {
  const seen = new Set<string>();
  const visible: string[] = [];
  for (const uid of knownSenderUids) {
    if (typeof uid !== 'string' || uid === '' || seen.has(uid)) continue;
    if (seen.size >= 200) break;
    seen.add(uid);
    if (!blockedUids.has(uid)) visible.push(uid);
  }
  return visible;
}

export interface GroupMemberView {
  uid: string;
  displayName?: string;
  role: string;
}

export function toGroupMemberView(
  uid: string,
  profile: Record<string, unknown> | null | undefined,
  role: unknown,
): GroupMemberView {
  const rawName =
    typeof profile?.['displayName'] === 'string'
      ? profile['displayName'].trim()
      : '';
  return {
    uid,
    ...(rawName ? {displayName: rawName.slice(0, 80)} : {}),
    role: String(role ?? 'member') || 'member',
  };
}

export interface CircleConversationListItem {
  kind: 'circle';
  conversationId: string;
  circleId: string;
  title: string;
  memberCount: number;
  lastMessageAtMs: number;
  lastMessagePreview: string;
}

export function toCircleConversationListItem(input: {
  circleId: string;
  circleName: unknown;
  memberCount: unknown;
  lastMessageAtMs: unknown;
  lastMessagePreview: unknown;
}): CircleConversationListItem {
  const preview = String(input.lastMessagePreview ?? '').trim();
  return {
    kind: 'circle',
    conversationId: input.circleId,
    circleId: input.circleId,
    title: String(input.circleName ?? '').trim() || 'Circle',
    memberCount:
      typeof input.memberCount === 'number' && input.memberCount > 0
        ? Math.floor(input.memberCount)
        : 1,
    lastMessageAtMs:
      typeof input.lastMessageAtMs === 'number' ? input.lastMessageAtMs : 0,
    lastMessagePreview: preview || 'No messages yet',
  };
}

export interface ConversationPreview {
  lastMessageAtMs: number;
  lastMessagePreview: string;
}

// Derives one viewer's conversation-list preview from the messages
// themselves: the latest message inside the viewer's join-forward
// window whose author is not in the viewer's blocked set. Shared
// conversation metadata must never supply preview text — it cannot
// know what a given viewer is allowed to see — so the list path
// always derives the preview through this visibility-filtered path.
// No visible message yields an empty preview and a zero timestamp.
export function selectVisibleConversationPreview(
  messages: readonly GroupMessageView[],
  joinedAtMs: number,
  blockedUids: ReadonlySet<string>,
): ConversationPreview {
  const visible = filterBlockedMessages(
    filterMessagesFromJoinForward(messages, joinedAtMs),
    blockedUids,
  );
  let latest: GroupMessageView | null = null;
  for (const message of visible) {
    if (latest === null || message.createdAtMs >= latest.createdAtMs) {
      latest = message;
    }
  }
  if (latest === null) {
    return {lastMessageAtMs: 0, lastMessagePreview: ''};
  }
  return {
    lastMessageAtMs: latest.createdAtMs,
    lastMessagePreview: groupMessagePreview(latest.text),
  };
}

export const GROUP_CHAT_MAX_INVITEES = 20;

// Normalizes the invitee list for group creation: it must be an
// array of 1..20 distinct uids, none of them the creator (the
// creator is a member from creation, never an invitee).
export function normalizeInviteeUids(
  raw: unknown,
  creatorUid: string,
): string[] {
  if (!Array.isArray(raw)) {
    throw new Error('Invitees must be a list of member ids.');
  }
  const inviteeUids: string[] = [];
  const seen = new Set<string>();
  for (const entry of raw) {
    const uid = String(entry ?? '').trim();
    if (!uid || seen.has(uid)) continue;
    seen.add(uid);
    inviteeUids.push(uid);
  }
  if (
    inviteeUids.length < 1 ||
    inviteeUids.length > GROUP_CHAT_MAX_INVITEES
  ) {
    throw new Error(
      `A group chat starts with between 1 and ${GROUP_CHAT_MAX_INVITEES} invitees.`,
    );
  }
  if (inviteeUids.includes(creatorUid)) {
    throw new Error('The creator cannot be their own invitee.');
  }
  return inviteeUids;
}

// The group_chats document as created: the creator is the ONLY
// member. Everyone else joins by accepting an invite — there are
// no silent adds, ever.
export function buildGroupChatDoc(
  name: string,
  creatorUid: string,
  joinedAtMs: number,
): {
  name: string;
  creatorUid: string;
  memberUids: string[];
  memberJoinedAtMs: Record<string, number>;
  active: boolean;
} {
  return {
    name,
    creatorUid,
    memberUids: [creatorUid],
    memberJoinedAtMs: {[creatorUid]: joinedAtMs},
    active: true,
  };
}

// The group_chat_invites document as created: always pending; the
// invitee decides membership by responding.
export function buildGroupChatInviteDoc(
  groupId: string,
  inviterUid: string,
  inviteeUid: string,
): {
  groupId: string;
  inviterUid: string;
  inviteeUid: string;
  status: 'pending';
} {
  return {groupId, inviterUid, inviteeUid, status: 'pending'};
}

export function groupInviteId(groupId: string, inviteeUid: string): string {
  return `${groupId}_${inviteeUid}`;
}

// A member's join time inside a group chat, from the group's
// memberJoinedAtMs map. A missing entry yields 0, and 0 as a
// join-forward cutoff does NOT fail closed: it admits all history
// (every message is at or after epoch 0). That is safe only
// because every membership-granting callable guarantees the entry
// exists — createGroupChat writes the creator's entry via
// buildGroupChatDoc, and the invite-accept path writes
// memberJoinedAtMs.<uid> in the same transaction that adds the
// member — so a current member always has an entry and the
// missing-entry case is unreachable for members.
export function groupMemberJoinedAtMs(
  group: Record<string, unknown> | null | undefined,
  uid: string,
): number {
  if (!group) return 0;
  const joinedMap = group['memberJoinedAtMs'];
  if (!joinedMap || typeof joinedMap !== 'object') return 0;
  return timestampToMs(
    (joinedMap as Record<string, unknown>)[uid],
  );
}

// Applies a leave to the group's membership shape: the member and
// their join entry are removed, and the last member out closes the
// group (active = false).
export function applyLeaveGroup(
  memberUids: readonly string[],
  memberJoinedAtMs: Readonly<Record<string, number>>,
  uid: string,
): {
  memberUids: string[];
  memberJoinedAtMs: Record<string, number>;
  active: boolean;
} {
  const remaining = memberUids.filter((memberUid) => memberUid !== uid);
  const joined: Record<string, number> = {};
  for (const memberUid of remaining) {
    const value = memberJoinedAtMs[memberUid];
    if (typeof value === 'number') joined[memberUid] = value;
  }
  return {
    memberUids: remaining,
    memberJoinedAtMs: joined,
    active: remaining.length > 0,
  };
}

export interface GroupAccountRemoval {
  memberUids: string[];
  memberJoinedAtMs: Record<string, number>;
  creatorUid: string;
  active: boolean;
  disband: boolean;
}

// The member who has been in the group the longest: the earliest
// join timestamp wins, and a tie breaks toward the lexicographically
// smallest uid, so the choice is deterministic for a given roster.
// A member with no join entry counts as joined at 0, matching
// groupMemberJoinedAtMs (whose contract guarantees a current member
// always has an entry). Returns null for an empty roster.
export function selectGroupOwnershipSuccessor(
  memberUids: readonly string[],
  memberJoinedAtMs: Readonly<Record<string, number>>,
): string | null {
  let successor: string | null = null;
  let successorJoinedAtMs = Number.POSITIVE_INFINITY;
  for (const memberUid of memberUids) {
    if (!memberUid) continue;
    const joinedAtMs =
      typeof memberJoinedAtMs[memberUid] === 'number'
        ? memberJoinedAtMs[memberUid]
        : 0;
    if (
      successor === null ||
      joinedAtMs < successorJoinedAtMs ||
      (joinedAtMs === successorJoinedAtMs && memberUid < successor)
    ) {
      successor = memberUid;
      successorJoinedAtMs = joinedAtMs;
    }
  }
  return successor;
}

// Applies an account deletion to a group's membership shape, under
// the founder's 2026-12-08 ruling: groups live on, and ownership
// passes to the longest-standing remaining member.
//
// - The departing account leaves the roster and the join map.
// - If the departing account created the group and members remain,
//   creatorUid moves to the longest-standing remaining member.
// - If the departing account created the group and nobody remains,
//   the group disbands (disband = true): the caller deletes the
//   group doc and everything scoped to it.
// - If the departing account was the last member of a group whose
//   creator already left, the group closes (active = false),
//   mirroring applyLeaveGroup's last-member-out rule.
// A group NAME is the group's own content: it never changes here,
// even when it happens to contain the creator's name.
export function applyGroupAccountRemoval(
  memberUids: readonly string[],
  memberJoinedAtMs: Readonly<Record<string, number>>,
  creatorUid: string,
  departingUid: string,
): GroupAccountRemoval {
  const remaining = memberUids.filter(
    (memberUid) => memberUid !== departingUid,
  );
  const joined: Record<string, number> = {};
  for (const memberUid of remaining) {
    const value = memberJoinedAtMs[memberUid];
    if (typeof value === 'number') joined[memberUid] = value;
  }
  if (remaining.length === 0) {
    return {
      memberUids: remaining,
      memberJoinedAtMs: joined,
      creatorUid,
      active: false,
      disband: creatorUid === departingUid,
    };
  }
  return {
    memberUids: remaining,
    memberJoinedAtMs: joined,
    creatorUid:
      creatorUid === departingUid
        ? selectGroupOwnershipSuccessor(remaining, joined) ?? creatorUid
        : creatorUid,
    active: true,
    disband: false,
  };
}

export interface GroupConversationListItem {
  kind: 'group';
  conversationId: string;
  groupId: string;
  title: string;
  memberCount: number;
  lastMessageAtMs: number;
  lastMessagePreview: string;
}

export function toGroupConversationListItem(input: {
  groupId: string;
  groupName: unknown;
  memberCount: unknown;
  lastMessageAtMs: unknown;
  lastMessagePreview: unknown;
}): GroupConversationListItem {
  // Unlike the Circle item, an empty group preview stays empty:
  // the value here is exactly what selectVisibleConversationPreview
  // derived for this viewer (''/0 when nothing is visible to them),
  // and the client renders its own honest empty label.
  return {
    kind: 'group',
    conversationId: input.groupId,
    groupId: input.groupId,
    title: String(input.groupName ?? '').trim() || 'Group chat',
    memberCount:
      typeof input.memberCount === 'number' && input.memberCount > 0
        ? Math.floor(input.memberCount)
        : 1,
    lastMessageAtMs:
      typeof input.lastMessageAtMs === 'number' ? input.lastMessageAtMs : 0,
    lastMessagePreview: String(input.lastMessagePreview ?? ''),
  };
}

export interface GroupChatInviteView {
  inviteId: string;
  groupId: string;
  inviterUid: string;
  inviteeUid: string;
  status: string;
  createdAtMs: number;
}

export function toGroupChatInviteView(
  inviteId: string,
  data: Record<string, unknown>,
): GroupChatInviteView {
  return {
    inviteId,
    groupId: String(data['groupId'] ?? ''),
    inviterUid: String(data['inviterUid'] ?? ''),
    inviteeUid: String(data['inviteeUid'] ?? ''),
    status: String(data['status'] ?? ''),
    createdAtMs: timestampToMs(data['createdAt'] ?? data['createdAtMs']),
  };
}

export interface PendingGroupInviteView {
  inviteId: string;
  groupId: string;
  groupName: string;
  inviterDisplayName: string;
  createdAtMs: number;
}

export interface GroupInviteShape {
  inviterUid?: unknown;
}

// Drops pending group invites whose inviter is in the viewer's
// blocked set. The set is bilateral (blockedUidsForViewer collects
// both directions), so this one check covers "viewer blocked the
// inviter" and "inviter blocked the viewer": in either case the pair
// is mutually invisible, and the group's name plus the inviter's
// display name must not surface to the invitee. Order is preserved.
export function filterGroupInvitesForViewer<T extends GroupInviteShape>(
  invites: readonly T[],
  blockedUids: ReadonlySet<string>,
): T[] {
  return invites.filter(
    (invite) => !blockedUids.has(String(invite.inviterUid ?? '')),
  );
}

export function toPendingGroupInviteView(input: {
  inviteId: string;
  groupId: string;
  groupName: unknown;
  inviterDisplayName: unknown;
  createdAtMs: unknown;
}): PendingGroupInviteView {
  return {
    inviteId: input.inviteId,
    groupId: input.groupId,
    groupName: String(input.groupName ?? '').trim() || 'Group chat',
    inviterDisplayName: String(input.inviterDisplayName ?? '').trim(),
    createdAtMs:
      typeof input.createdAtMs === 'number' ? input.createdAtMs : 0,
  };
}

export function groupMessagePreview(text: string): string {
  const trimmed = text.trim().replace(/\s+/g, ' ');
  return trimmed.length > GROUP_MESSAGE_PREVIEW_MAX_LENGTH
    ? trimmed.slice(0, GROUP_MESSAGE_PREVIEW_MAX_LENGTH)
    : trimmed;
}
