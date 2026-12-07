// Presence and message-state vocabulary, validation, and pure projection
// logic for Cycle 4 §4 (presence + sent/delivered/read).
//
// The callables in message_state.ts own all Firestore access; this module
// owns the rules that must stay testable without a database: the settings
// vocabulary and defaults, the §4.1 presence visibility matrix, the §4.3
// reciprocal read-receipt matrix, and the §4.2 Sent/Delivered honesty rule.
//
// Privacy shape (the §4.4 bar): raw activity heartbeats and raw receipt
// markers live only in functions-only collections. Everything another user
// can ever see is produced by the projection functions below, and a
// projection for a non-entitled viewer contains NO field for the person at
// all — never `active: false`, never a timestamp. There is no "last seen"
// anywhere in this module by design: presence is binary and present-tense,
// or it is absent.

// ---------------------------------------------------------------------------
// Presence (§4.1)
// ---------------------------------------------------------------------------

// "Active now" means the subject's app was in the foreground within this
// window. Named constant per §4.1: the copy never claims "online"
// precision, and the window never exceeds five minutes.
export const PRESENCE_ACTIVE_WINDOW_MS = 5 * 60_000;

export type PresenceSharing = 'nobody' | 'connections';

export const PRESENCE_SHARING_NOBODY: PresenceSharing = 'nobody';
export const PRESENCE_SHARING_CONNECTIONS: PresenceSharing = 'connections';

const PRESENCE_SHARING_VALUES: ReadonlySet<string> = new Set([
  PRESENCE_SHARING_NOBODY,
  PRESENCE_SHARING_CONNECTIONS,
]);

// ---------------------------------------------------------------------------
// Messaging settings (presence sharing + read receipts)
// ---------------------------------------------------------------------------

export interface MessagingSettings {
  // §4.1: default is 'nobody'. An absent or unrecognized stored value is
  // Nobody — no migration and no default may ever flip a member on.
  presenceSharing: PresenceSharing;
  // §4.3: default is false (absent = off). Reciprocal: read state is
  // visible only when BOTH parties have this on.
  readReceiptsEnabled: boolean;
}

export const DEFAULT_MESSAGING_SETTINGS: MessagingSettings = {
  presenceSharing: PRESENCE_SHARING_NOBODY,
  readReceiptsEnabled: false,
};

export function normalizeMessagingSettings(raw: unknown): MessagingSettings {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    return {...DEFAULT_MESSAGING_SETTINGS};
  }
  const data = raw as Record<string, unknown>;
  const sharing = typeof data.presenceSharing === 'string'
    && PRESENCE_SHARING_VALUES.has(data.presenceSharing)
    ? (data.presenceSharing as PresenceSharing)
    : PRESENCE_SHARING_NOBODY;
  return {
    presenceSharing: sharing,
    readReceiptsEnabled: data.readReceiptsEnabled === true,
  };
}

// Validates a partial settings update. Returns the sanitized patch, or
// throws a plain Error describing the invalid field (the callable layer
// converts it to an HttpsError). Unknown fields are rejected outright so a
// client cannot smuggle extra state into the settings document.
export function normalizeMessagingSettingsPatch(
  raw: unknown,
): Partial<MessagingSettings> {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error('Settings update must be an object.');
  }
  const data = raw as Record<string, unknown>;
  const patch: Partial<MessagingSettings> = {};
  for (const key of Object.keys(data)) {
    if (key === 'presenceSharing') {
      const value = data.presenceSharing;
      if (typeof value !== 'string' || !PRESENCE_SHARING_VALUES.has(value)) {
        throw new Error('Invalid presence sharing option.');
      }
      patch.presenceSharing = value as PresenceSharing;
    } else if (key === 'readReceiptsEnabled') {
      const value = data.readReceiptsEnabled;
      if (typeof value !== 'boolean') {
        throw new Error('Invalid read receipts value.');
      }
      patch.readReceiptsEnabled = value;
    } else {
      throw new Error(`Unknown messaging setting: ${key}`);
    }
  }
  if (Object.keys(patch).length === 0) {
    throw new Error('No messaging settings to update.');
  }
  return patch;
}

// ---------------------------------------------------------------------------
// §4.1 presence projection — every cell of the matrix
// ---------------------------------------------------------------------------

export interface PresenceProjectionInput {
  // The viewer must be a confirmed connection of the subject. Co-members,
  // Discover candidates, and everyone else are not connections.
  viewerIsConfirmedConnection: boolean;
  // A block in either direction removes the pair from each other's
  // presence computation entirely (§4.4).
  blockedEitherWay: boolean;
  // The SUBJECT's setting. The viewer's own setting never grants the
  // viewer anything about anyone else.
  subjectSettings: MessagingSettings;
  // The subject's last foreground heartbeat, epoch millis; null when the
  // subject has never heartbeated.
  subjectLastForegroundMs: number | null;
  nowMs: number;
}

// Returns {activeNow: true} when the viewer is entitled to see the subject
// as active, and an EMPTY object otherwise. The empty object is the
// contract: a non-entitled response carries no presence field for the
// person at all — not false, not a timestamp, not a "last seen".
export function projectPresence(
  input: PresenceProjectionInput,
): {activeNow: true} | Record<string, never> {
  if (input.blockedEitherWay) return {};
  if (!input.viewerIsConfirmedConnection) return {};
  if (input.subjectSettings.presenceSharing !== PRESENCE_SHARING_CONNECTIONS) {
    return {};
  }
  if (input.subjectLastForegroundMs === null) return {};
  const ageMs = input.nowMs - input.subjectLastForegroundMs;
  if (ageMs < 0 || ageMs > PRESENCE_ACTIVE_WINDOW_MS) return {};
  return {activeNow: true};
}

export function isPresenceEntitledAndActive(
  input: PresenceProjectionInput,
): boolean {
  return projectPresence(input).activeNow === true;
}

// ---------------------------------------------------------------------------
// §4.2 / §4.3 latest-sent-message state projection
// ---------------------------------------------------------------------------

export type LatestSentState = 'sent' | 'delivered' | 'read';

// The recipient-side receipt markers for one conversation, as recorded by
// ackConversationReceipt. A marker names the newest message (by id) the
// recipient's client confirmed, plus that message's createdAt millis so
// projections can compare chronology without a second read.
export interface ConversationReceiptData {
  deliveredMessageId: string | null;
  deliveredMessageCreatedAtMs: number | null;
  readMessageId: string | null;
  readMessageCreatedAtMs: number | null;
}

export const EMPTY_CONVERSATION_RECEIPT: ConversationReceiptData = {
  deliveredMessageId: null,
  deliveredMessageCreatedAtMs: null,
  readMessageId: null,
  readMessageCreatedAtMs: null,
};

export function normalizeConversationReceipt(raw: unknown): ConversationReceiptData {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    return {...EMPTY_CONVERSATION_RECEIPT};
  }
  const data = raw as Record<string, unknown>;
  const id = (value: unknown): string | null =>
    typeof value === 'string' && value.length > 0 ? value : null;
  const ms = (value: unknown): number | null =>
    typeof value === 'number' && Number.isFinite(value) && value >= 0
      ? value
      : null;
  return {
    deliveredMessageId: id(data.deliveredMessageId),
    deliveredMessageCreatedAtMs: ms(data.deliveredMessageCreatedAtMs),
    readMessageId: id(data.readMessageId),
    readMessageCreatedAtMs: ms(data.readMessageCreatedAtMs),
  };
}

// Applies one recipient ack to the receipt record. Monotonic: an ack for
// an older message never moves a marker backwards, and a read ack also
// records delivery (a message cannot be read before it was delivered).
// `messageCreatedAtMs` is the acked message's server createdAt, read by
// the callable layer from the message document — never client-supplied.
export function applyReceiptAck(
  current: ConversationReceiptData,
  kind: 'delivered' | 'read',
  messageId: string,
  messageCreatedAtMs: number,
): ConversationReceiptData {
  const next = {...current};
  const deliveredCovers = next.deliveredMessageCreatedAtMs !== null
    && next.deliveredMessageCreatedAtMs >= messageCreatedAtMs;
  if (!deliveredCovers) {
    next.deliveredMessageId = messageId;
    next.deliveredMessageCreatedAtMs = messageCreatedAtMs;
  }
  if (kind === 'read') {
    const readCovers = next.readMessageCreatedAtMs !== null
      && next.readMessageCreatedAtMs >= messageCreatedAtMs;
    if (!readCovers) {
      next.readMessageId = messageId;
      next.readMessageCreatedAtMs = messageCreatedAtMs;
    }
  }
  return next;
}

export interface LatestSentProjectionInput {
  // The sender's latest sent message in the conversation.
  latestMessageId: string;
  latestMessageCreatedAtMs: number;
  // The recipient's receipt markers for this conversation.
  receipt: ConversationReceiptData;
  // §4.3 reciprocity: read state is visible only when BOTH parties have
  // read receipts on. Either party off → neither sees read state.
  senderReadReceiptsEnabled: boolean;
  recipientReadReceiptsEnabled: boolean;
}

// Whether a receipt marker covers the latest sent message. A marker
// covers the message it names, by id. A marker timestamped strictly
// after the latest message also covers it: the recipient confirmed a
// newer message, so this one reached them first. A marker with the
// SAME timestamp as the latest message but a DIFFERENT id does not
// cover it: two messages can share a millisecond, and claiming
// delivery/read for a message the marker may not name would over-claim
// against the §4.2 honesty rule.
function receiptMarkerCovers(
  markerMessageId: string | null,
  markerMessageCreatedAtMs: number | null,
  latestMessageId: string,
  latestMessageCreatedAtMs: number,
): boolean {
  if (markerMessageId !== null && markerMessageId === latestMessageId) {
    return true;
  }
  return markerMessageCreatedAtMs !== null
    && markerMessageCreatedAtMs > latestMessageCreatedAtMs;
}

// The §4.2 honesty rule, as a function: the state is 'delivered' ONLY when
// the recipient's side actually confirmed receipt of this message (a
// delivery marker covering it, per receiptMarkerCovers), and 'read' only
// on a read confirmation AND the §4.3 both-on matrix. With no confirmation
// the state is 'sent' — Sent is the ceiling wherever verification does
// not exist, and nothing here ever upgrades on a timer or a guess.
export function projectLatestSentState(
  input: LatestSentProjectionInput,
): LatestSentState {
  const {receipt, latestMessageId, latestMessageCreatedAtMs} = input;
  const readCovers = receiptMarkerCovers(
    receipt.readMessageId,
    receipt.readMessageCreatedAtMs,
    latestMessageId,
    latestMessageCreatedAtMs,
  );
  if (
    readCovers
    && input.senderReadReceiptsEnabled
    && input.recipientReadReceiptsEnabled
  ) {
    return 'read';
  }
  const deliveredCovers = receiptMarkerCovers(
    receipt.deliveredMessageId,
    receipt.deliveredMessageCreatedAtMs,
    latestMessageId,
    latestMessageCreatedAtMs,
  );
  // A read confirmation is itself proof of delivery: if the recipient read
  // the message, it reached them, even when the receipt matrix hides the
  // read state itself.
  if (deliveredCovers || readCovers) return 'delivered';
  return 'sent';
}

// ---------------------------------------------------------------------------
// Callable input validation shared by message_state.ts
// ---------------------------------------------------------------------------

export function normalizeUidList(raw: unknown, max: number): string[] {
  if (!Array.isArray(raw)) throw new Error('Expected a list of user ids.');
  const seen = new Set<string>();
  const output: string[] = [];
  for (const value of raw) {
    if (typeof value !== 'string') continue;
    const uid = value.trim();
    if (!uid || uid.length > 128 || seen.has(uid)) continue;
    seen.add(uid);
    output.push(uid);
    if (output.length >= max) break;
  }
  return output;
}
