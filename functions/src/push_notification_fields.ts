// Push notification vocabulary, validation, gate logic, and payload
// construction for checklist X7 (founder direction, 2026-12-08:
// "So let's add notifications then").
//
// The callables and the send helper in push_notifications.ts own all
// Firestore/FCM access; this module owns the rules that must stay
// testable without a database or a messaging client: the per-category
// preference vocabulary and defaults, the device-token record shape,
// the send-time gate as a pure function of gathered facts, and the
// notification payloads.
//
// Payload discipline (pinned, tightened 2026-12-08 on independent
// review): the OS notification is FULLY GENERIC for every event
// type — title/body are fixed event text only ("You have a new
// message", "You have a new invitation"). NO personal names — sender,
// inviter, Circle, or group — ever enter the transport payload:
// those names are member-authored text, and in this app a Circle or
// group name can itself disclose something personal on a locked
// phone. Details live behind an authenticated open of the app. The
// data payload carries routing ids only (type + the ids the client
// needs to open the right screen) — ids are opaque, names are not
// carried at all. A detailed-preview opt-in is future work and is
// deliberately not built here.

import {createHash} from 'node:crypto';

// ---------------------------------------------------------------------------
// Categories and per-category preferences
// ---------------------------------------------------------------------------

export type PushCategory =
  | 'shootingStars'
  | 'invitations'
  | 'directMessages'
  | 'groupMessages';

export const PUSH_CATEGORIES: readonly PushCategory[] = [
  'shootingStars',
  'invitations',
  'directMessages',
  'groupMessages',
];

export interface NotificationSettings {
  // A Shooting Star arrived for the member.
  shootingStars: boolean;
  // Circle invitations, group-chat invitations, and reconnection
  // requests share one category: someone is asking to join or rejoin
  // the member's people.
  invitations: boolean;
  // A new 1:1 message arrived.
  directMessages: boolean;
  // Group conversation messages. The category exists from the start
  // so the preference is real, but no send is wired to it in the
  // first build (checklist X7): group messages stay in-app only
  // until a later wiring turns this on.
  groupMessages: boolean;
}

// Founder-pinned defaults (2026-12-08): the three wired, person-to-
// person categories default ON so the feature is alive when it
// ships; group messages default OFF — a busy group must never become
// a lock-screen flood by default.
export const DEFAULT_NOTIFICATION_SETTINGS: NotificationSettings = {
  shootingStars: true,
  invitations: true,
  directMessages: true,
  groupMessages: false,
};

const CATEGORY_SET: ReadonlySet<string> = new Set(PUSH_CATEGORIES);

export function isPushCategory(value: unknown): value is PushCategory {
  return typeof value === 'string' && CATEGORY_SET.has(value);
}

export function normalizeNotificationSettings(
  raw: unknown,
): NotificationSettings {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    return {...DEFAULT_NOTIFICATION_SETTINGS};
  }
  const data = raw as Record<string, unknown>;
  const flag = (key: PushCategory): boolean =>
    typeof data[key] === 'boolean'
      ? (data[key] as boolean)
      : DEFAULT_NOTIFICATION_SETTINGS[key];
  return {
    shootingStars: flag('shootingStars'),
    invitations: flag('invitations'),
    directMessages: flag('directMessages'),
    groupMessages: flag('groupMessages'),
  };
}

// Validates a partial settings update. Returns the sanitized patch,
// or throws a plain Error describing the invalid field (the callable
// layer converts it to an HttpsError). Unknown fields are rejected
// outright so a client cannot smuggle extra state into the settings
// document.
export function normalizeNotificationSettingsPatch(
  raw: unknown,
): Partial<NotificationSettings> {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error('Settings update must be an object.');
  }
  const data = raw as Record<string, unknown>;
  const patch: Partial<NotificationSettings> = {};
  for (const key of Object.keys(data)) {
    if (!isPushCategory(key)) {
      throw new Error(`Unknown notification setting: ${key}`);
    }
    const value = data[key];
    if (typeof value !== 'boolean') {
      throw new Error(`Invalid value for notification setting: ${key}`);
    }
    patch[key] = value;
  }
  if (Object.keys(patch).length === 0) {
    throw new Error('No notification settings to update.');
  }
  return patch;
}

export function isCategoryEnabled(
  settings: NotificationSettings,
  category: PushCategory,
): boolean {
  return settings[category] === true;
}

// ---------------------------------------------------------------------------
// Device tokens
// ---------------------------------------------------------------------------

export type PushDevicePlatform = 'ios' | 'android' | 'web';

const PLATFORM_SET: ReadonlySet<string> = new Set(['ios', 'android', 'web']);

// A member can be signed in on more than one device; the record caps
// how many tokens one account may hold so a leaked or scripted client
// cannot grow the fan-out without bound. Oldest registrations fall
// off first.
export const MAX_PUSH_TOKENS_PER_USER = 10;

export interface PushTokenRecord {
  token: string;
  platform: PushDevicePlatform;
  updatedAtMs: number;
}

// An FCM registration token is an opaque string. Accept only plausible
// shapes: bounded length, no whitespace or control characters. The
// exact token is never echoed back to any client.
export function normalizePushTokenValue(raw: unknown): string | null {
  if (typeof raw !== 'string') return null;
  const token = raw.trim();
  if (token.length < 10 || token.length > 512) return null;
  if (/[\s\u0000-\u001F\u007F]/.test(token)) return null;
  return token;
}

export function normalizeDevicePlatform(
  raw: unknown,
): PushDevicePlatform | null {
  return typeof raw === 'string' && PLATFORM_SET.has(raw)
    ? (raw as PushDevicePlatform)
    : null;
}

export function normalizePushTokenRecords(raw: unknown): PushTokenRecord[] {
  if (!Array.isArray(raw)) return [];
  const byToken = new Map<string, PushTokenRecord>();
  for (const entry of raw) {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) {
      continue;
    }
    const data = entry as Record<string, unknown>;
    const token = normalizePushTokenValue(data.token);
    const platform = normalizeDevicePlatform(data.platform);
    if (!token || !platform) continue;
    const updatedAtMs =
      typeof data.updatedAtMs === 'number'
      && Number.isFinite(data.updatedAtMs)
      && data.updatedAtMs >= 0
        ? data.updatedAtMs
        : 0;
    byToken.set(token, {token, platform, updatedAtMs});
  }
  return [...byToken.values()]
    .sort((a, b) => a.updatedAtMs - b.updatedAtMs)
    .slice(-MAX_PUSH_TOKENS_PER_USER);
}

// Registers (or refreshes) one device token. The same token string
// always maps to one record — a token refresh updates the existing
// record's platform and time instead of duplicating the device.
export function upsertPushToken(
  records: PushTokenRecord[],
  token: string,
  platform: PushDevicePlatform,
  nowMs: number,
): PushTokenRecord[] {
  const next = records.filter((record) => record.token !== token);
  next.push({token, platform, updatedAtMs: nowMs});
  return next.slice(-MAX_PUSH_TOKENS_PER_USER);
}

export function removePushToken(
  records: PushTokenRecord[],
  token: string,
): PushTokenRecord[] {
  return records.filter((record) => record.token !== token);
}

// FCM error codes that mean the token is permanently dead and must be
// pruned so later sends never fan out to it again. Any other error
// (quota, network, invalid argument in OUR payload) leaves the token
// in place — pruning on a transient failure would silently sign a
// member's live device out of notifications.
export function isPrunableTokenError(code: unknown): boolean {
  return code === 'messaging/registration-token-not-registered'
    || code === 'messaging/invalid-registration-token';
}

// ---------------------------------------------------------------------------
// The send-time gate
// ---------------------------------------------------------------------------

export type PushSkipReason =
  | 'emulator'
  | 'recipient_unavailable'
  | 'category_off'
  | 'blocked'
  | 'no_tokens';

export interface PushGateFacts {
  // The Functions emulator must never attempt a real FCM send: the
  // founder's home rig runs the whole backend in the emulator, and a
  // wired callable firing real pushes from a test rig would notify
  // real devices with fixture events.
  emulatorMode: boolean;
  // The recipient must be an active, compliant member at SEND time —
  // an event created while an account was healthy must not notify
  // after a suspension, ban, or compliance lapse.
  recipientIsActiveCompliantMember: boolean;
  // The recipient's own per-category preference.
  categoryEnabled: boolean;
  // A block in either direction, checked at SEND time: an event
  // created before the block must not notify after it.
  blockedEitherWay: boolean;
  // Sends to a member with no registered devices are a silent no-op.
  tokenCount: number;
}

// The whole send decision as one pure function, evaluated in a fixed
// order: emulator first (absolute), then the recipient's standing,
// their preference, the pair's block state, and finally whether any
// device exists to notify at all.
export function evaluatePushSend(
  facts: PushGateFacts,
): {send: true} | {send: false; reason: PushSkipReason} {
  if (facts.emulatorMode) return {send: false, reason: 'emulator'};
  if (!facts.recipientIsActiveCompliantMember) {
    return {send: false, reason: 'recipient_unavailable'};
  }
  if (!facts.categoryEnabled) return {send: false, reason: 'category_off'};
  if (facts.blockedEitherWay) return {send: false, reason: 'blocked'};
  if (facts.tokenCount <= 0) return {send: false, reason: 'no_tokens'};
  return {send: true};
}

// ---------------------------------------------------------------------------
// Exclusive token ownership
// ---------------------------------------------------------------------------

// A device token binds to exactly ONE account server-side. The
// binding lives in push_token_owners/{docId}, where the docId is a
// hash of the token (tokens are opaque and can contain characters
// that make poor document ids; the hash also keeps the raw token out
// of the index's key space). Registering a token under account B
// removes it from account A in the same transaction, and the send
// helper re-verifies the binding at send time — so a token can never
// deliver one account's notifications to a device now signed in as
// another account, even when a sign-out cleanup never reached the
// server (the client-side cleanup is best-effort by design; this
// server-side binding is the proof).
export function pushTokenOwnerDocId(token: string): string {
  return createHash('sha256').update(token, 'utf8').digest('hex');
}

export interface TokenOwnershipPartition {
  // Tokens whose binding names the recipient (or has no binding on
  // record — registered before the index existed; absence cannot
  // prove a misbinding, so the token stays usable).
  usable: PushTokenRecord[];
  // Tokens whose binding names a DIFFERENT account. These must never
  // be sent to for this recipient, and are pruned from the
  // recipient's record: the device now belongs to someone else.
  stale: PushTokenRecord[];
}

export function partitionTokensByOwnership(
  records: PushTokenRecord[],
  ownerUidFor: (token: string) => string | null | undefined,
  recipientUid: string,
): TokenOwnershipPartition {
  const usable: PushTokenRecord[] = [];
  const stale: PushTokenRecord[] = [];
  for (const record of records) {
    const owner = ownerUidFor(record.token);
    if (owner != null && owner !== recipientUid) {
      stale.push(record);
    } else {
      usable.push(record);
    }
  }
  return {usable, stale};
}

// ---------------------------------------------------------------------------
// Payload construction — fully generic (see the discipline note at
// the top of this module). The builders accept routing ids only;
// there is no name parameter anywhere, so a personal name cannot
// reach a transport payload through this module by construction.
// ---------------------------------------------------------------------------

export interface PushPayload {
  title: string;
  body: string;
  data: Record<string, string>;
}

export function buildShootingStarReceivedPayload(input: {
  starId: string;
  fromUid: string;
}): PushPayload {
  return {
    title: 'Shooting Star',
    body: 'You have a new Shooting Star',
    data: {
      type: 'shooting_star',
      starId: input.starId,
      fromUid: input.fromUid,
    },
  };
}

export function buildCircleInvitePayload(input: {
  circleId: string;
  inviteId: string;
}): PushPayload {
  return {
    title: 'Invitation',
    body: 'You have a new invitation',
    data: {
      type: 'circle_invite',
      circleId: input.circleId,
      inviteId: input.inviteId,
    },
  };
}

export function buildGroupInvitePayload(input: {
  groupId: string;
  inviteId: string;
}): PushPayload {
  return {
    title: 'Invitation',
    body: 'You have a new invitation',
    data: {
      type: 'group_invite',
      groupId: input.groupId,
      inviteId: input.inviteId,
    },
  };
}

export function buildReconnectRequestPayload(input: {
  fromUid: string;
}): PushPayload {
  return {
    title: 'Reconnection request',
    body: 'You have a new reconnection request',
    data: {
      type: 'reconnect_request',
      fromUid: input.fromUid,
    },
  };
}

export function buildDirectMessagePayload(input: {
  conversationId: string;
  fromUid: string;
}): PushPayload {
  return {
    title: 'New message',
    body: 'You have a new message',
    data: {
      type: 'direct_message',
      conversationId: input.conversationId,
      otherUid: input.fromUid,
    },
  };
}
