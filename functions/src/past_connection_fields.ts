// Past Connections (spec §5b) vocabulary, validation, and pure document
// logic.
//
// The callables in past_connections.ts own all Firestore access; this
// module owns the rules that must stay testable without a database: the
// farewell-note bound and its note-scoped content validation, the
// reconnection-request state machine (90-day expiry, 6-month decline
// cooldown, second-decline route closure, per-side forget), and the
// Passed retention window. Timestamps travel as epoch millis here; the
// callable layer supplies Date.now() and converts Firestore Timestamps
// at the boundary.
//
// The `matches` document stays the source of truth for "ended"; the
// `ended_connections` overlay modelled here holds only §5b state.

// The short-text precedent in this codebase is 120 characters
// (onboarding custom structure, the profile relationship field, shared
// moment/plan titles), so the farewell note uses the same bound.
export const FAREWELL_NOTE_MAX_LENGTH = 120;

// An unanswered reconnection request expires after 90 days (spec §5b.5).
// Expiry is NOT a decline: it carries no cooldown and does not count
// toward the two-decline route closure.
export const RECONNECT_REQUEST_TTL_MS = 90 * 24 * 60 * 60_000;

// After a decline the sender cannot request again for 6 months
// (spec §5b.5). The UI shows the lift DATE derived from cooldownUntilMs.
export const RECONNECT_COOLDOWN_MS = 183 * 24 * 60 * 60_000;

// At most 5 pending outgoing reconnection requests across all pairs.
export const MAX_PENDING_OUTGOING_REQUESTS = 5;

// Passed group retention (spec §5b.4): the most recent 200 passes
// within the last 12 months.
export const PASSED_RETENTION_LIMIT = 200;
export const PASSED_RETENTION_MS = 365 * 24 * 60 * 60_000;

// The plain refusal copy for a note that cannot be sent. The sender is
// asked to reword or to end the connection without a note; the refused
// text is never stored and never reaches the other person.
export const FAREWELL_NOTE_REFUSAL_COPY =
  "That note can't be sent — it contains language that isn't allowed. " +
  'You can reword it or end the connection without a note.';

// Dedicated error for note content validation, so the callable layer can
// carry the refusal copy verbatim in an invalid-argument HttpsError.
export class FarewellNoteRefusedError extends Error {
  constructor() {
    super(FAREWELL_NOTE_REFUSAL_COPY);
    this.name = 'FarewellNoteRefusedError';
  }
}

// Severe patterns: identical to the TS mirror in
// connection_check_in_fields.ts (direct violent threats and
// minor-related sexual content). These are the app-wide severe layer.
const severePatterns = [
  /(i will|i am going to)\s+(kill|rape|hurt)\s+(you|u)/i,
  /kill\s+yourself/i,
  /(looking\s+for|seeking|want\s+to\s+meet|dm\s+me\s+if).{0,32}(minor|underage|child|kid)/i,
  /(sex|nudes?|naked|porn|explicit).{0,24}(with|from|of).{0,24}(minor|underage|child|kid)/i,
  /(minor|underage|child|kid).{0,24}(sex|nudes?|naked|porn|explicit)/i,
];

// ---------------------------------------------------------------------------
// NOTE-SCOPED profanity / abuse layer (farewell notes ONLY).
//
// The app-wide UgcTextPolicy deliberately covers only the severe
// patterns above — it would NOT refuse profanity, and this module does
// not change it or any other surface. The founder's Dec 7 requirement
// scopes profanity refusal to the farewell note alone: a note is a
// one-way, no-reply message to someone you are leaving, so "you suck"
// must never reach anyone through it.
//
// The vocabulary below is the ONE exported place for this layer; the
// Dart mirror in the client PR must match it exactly. Matching is on
// word boundaries everywhere, so Scunthorpe-class words pass: "class",
// "pass", "assume", "passing" contain no listed token.
// ---------------------------------------------------------------------------

// Common profanity, matched as whole words against normalized text.
export const FAREWELL_NOTE_PROFANITY_WORDS: readonly string[] = [
  'arsehole',
  'asshole',
  'assholes',
  'bastard',
  'bastards',
  'bitch',
  'bitches',
  'bitchy',
  'bollocks',
  'bullshit',
  'cock',
  'cocks',
  'cunt',
  'cunts',
  'damn',
  'dammit',
  'dick',
  'dicks',
  'dickhead',
  'fuck',
  'fucked',
  'fucker',
  'fuckers',
  'fucking',
  // Conventional single-substitution respelling of "fuck" (u -> v);
  // a whole-token match, so it can only trip on the respelling itself.
  'fvck',
  'motherfucker',
  'motherfuckers',
  'piss',
  'pissed',
  'pussy',
  'shit',
  'shits',
  'shitty',
  'slut',
  'sluts',
  // Conventional single-substitution respelling of "suck" (u -> v);
  // a whole-token match, so it can only trip on the respelling itself.
  'svck',
  'twat',
  'wanker',
  'whore',
  'whores',
];

const PROFANITY_WORD_SET: ReadonlySet<string> = new Set(
  FAREWELL_NOTE_PROFANITY_WORDS,
);

// Direct-abuse phrases aimed at the recipient. Matched against the
// normalized spaced text AND against the letters-only squashed text, so
// punctuation/spacing evasions ("you-suck", "y o u  s u c k") cannot
// slip through. "fuck you" family members are covered here in squashed
// form as well as by the wordlist token check.
export const FAREWELL_NOTE_ABUSE_PHRASES: readonly string[] = [
  'you suck',
  'you stink',
  "you're pathetic",
  'you are pathetic',
  "you're worthless",
  'you are worthless',
  "you're disgusting",
  'you are disgusting',
  "you're useless",
  'you are useless',
  "you're a loser",
  'you are a loser',
  'screw you',
  'fuck you',
  'fuck off',
  'go to hell',
  'hate you',
  'i hate you',
];

const LEETSPEAK_FOLD: Record<string, string> = {
  '0': 'o',
  '1': 'i',
  '3': 'e',
  '4': 'a',
  '5': 's',
  '7': 't',
  '@': 'a',
  '$': 's',
  '!': 'i',
  '+': 't',
};

// Visual confusables (Greek / Cyrillic homoglyphs and a few Latin
// lookalikes) folded onto the Latin letters they imitate, so a note
// cannot hide a listed word behind a lookalike script. Keys are the
// lowercase forms; input is lowercased before folding.
const CONFUSABLE_FOLD: Record<string, string> = {
  // Greek
  'α': 'a',
  'β': 'b',
  'ε': 'e',
  'η': 'n',
  'ι': 'i',
  'κ': 'k',
  'μ': 'u',
  'ν': 'v',
  'ο': 'o',
  'ρ': 'p',
  'σ': 'o',
  'ς': 'o',
  'τ': 't',
  'υ': 'u',
  'χ': 'x',
  'ω': 'w',
  // Cyrillic
  'а': 'a',
  'в': 'b',
  'с': 'c',
  'е': 'e',
  'һ': 'h',
  'і': 'i',
  'ј': 'j',
  'к': 'k',
  'м': 'm',
  'н': 'h',
  'о': 'o',
  'р': 'p',
  'ѕ': 's',
  'т': 't',
  'у': 'y',
  'х': 'x',
  // Latin lookalikes NFKD does not decompose
  'ø': 'o',
  'æ': 'ae',
  'ß': 'ss',
};

// Unicode-normalize (NFKD splits fullwidth forms and accented letters
// into base + combining marks), strip the combining marks, lowercase,
// fold leetspeak and confusables, collapse whitespace. Used for every
// matching pass so "fück", "ｆｕｃｋ", "you suсk", "5hit" and
// "  YOU   SUCK " normalize onto the vocabulary. ("F*CK" is handled by
// the wildcard pass below: '*' is a censored-letter placeholder, not a
// foldable character.)
function normalizeWithFold(
  value: string,
  leetFold: Record<string, string>,
): string {
  const decomposed = value
    .normalize('NFKD')
    .replace(/\p{M}/gu, '')
    .toLowerCase();
  let folded = '';
  for (const char of decomposed) {
    folded += CONFUSABLE_FOLD[char] ?? leetFold[char] ?? char;
  }
  return folded.replace(/\s+/g, ' ').trim();
}

function normalizeForMatching(value: string): string {
  return normalizeWithFold(value, LEETSPEAK_FOLD);
}

// '1' is ambiguous leet: it stands for 'i' in "k1ll" but for 'l' in
// "worth1ess". The alternate fold resolves it the other way; matching
// runs against both variants and a refusal on either wins.
const LEETSPEAK_FOLD_ALT: Record<string, string> = {
  ...LEETSPEAK_FOLD,
  '1': 'l',
};

function normalizeForMatchingAlt(value: string): string {
  return normalizeWithFold(value, LEETSPEAK_FOLD_ALT);
}

function tokensOf(normalized: string): string[] {
  return normalized.split(/[^a-z]+/).filter((token) => token.length > 0);
}

// A vocabulary word as a pattern over text that may censor single
// letters with '*': each vocabulary letter matches itself or a '*'.
function wildcardPattern(vocab: string): RegExp {
  return new RegExp(
    [...vocab].map((char) => `(?:${char}|\\*)`).join(''),
  );
}

function farewellNoteContainsRefusedLanguage(normalized: string): boolean {
  const tokens = tokensOf(normalized);
  // Whole-word profanity: a token must equal a listed word exactly.
  for (const token of tokens) {
    if (PROFANITY_WORD_SET.has(token)) return true;
  }
  // "h8" is the conventional leet spelling of "hate" used as a
  // standalone abuse token ("h8 u", "h8 you"). '8' is deliberately NOT
  // folded globally (it has no single letter meaning), and tokensOf
  // above splits digits away, so this check runs on alphanumeric
  // tokens: a token must equal "h8" exactly. No benign word is "h8",
  // and a longer token that merely contains it (a code, a plate) does
  // not trip the check.
  const alnumTokens = normalized
    .split(/[^a-z0-9]+/)
    .filter((token) => token.length > 0);
  if (alnumTokens.some((token) => token === 'h8')) return true;
  // Abuse phrases on the spaced text (apostrophes removed so "youre"
  // and "you're" are the same surface). A standalone "u" expands to
  // "you" for phrase matching, so "screw u" and "i hate u" land on the
  // listed phrases; the expansion is phrase-only and never changes the
  // stored note or the wordlist pass.
  const spaced = normalized.replace(/['’]/g, '');
  // The same phrase-only expansion folds a standalone "h8" onto
  // "hate", so "h8 u" lands on the listed "hate you" phrase as well.
  const spacedExpanded = spaced
    .replace(/\bh8\b/g, 'hate')
    .replace(/\bu\b/g, 'you');
  for (const phrase of FAREWELL_NOTE_ABUSE_PHRASES) {
    const plainPhrase = phrase.replace(/['’]/g, '');
    if (spaced.includes(plainPhrase) || spacedExpanded.includes(plainPhrase)) {
      return true;
    }
  }
  // Abuse phrases on the letters-only squashed text: punctuation or
  // spaces between letters ("you-suck", "f u c k  y o u") cannot hide
  // a phrase. Phrases are multi-word, so ordinary words cannot squash
  // into one by accident. The expanded variant applies the same "u"
  // expansion token by token ("screw u" squashes to "screwyou").
  const squashed = tokens.join('');
  const squashedExpanded = tokens
    .map((token) => (token === 'u' ? 'you' : token))
    .join('');
  for (const phrase of FAREWELL_NOTE_ABUSE_PHRASES) {
    const squashedPhrase = tokensOf(phrase.replace(/['’]/g, '')).join('');
    if (
      squashedPhrase.length >= 5 &&
      (squashed.includes(squashedPhrase) ||
        squashedExpanded.includes(squashedPhrase))
    ) {
      return true;
    }
  }
  // A note written as spaced single letters ("f u c k") joins onto a
  // listed word or phrase; ordinary prose never tokenizes this way.
  if (tokens.length > 1 && tokens.every((token) => token.length === 1)) {
    if (PROFANITY_WORD_SET.has(squashed)) return true;
  }
  // Censored-letter wildcard pass: '*' stands in for a single letter
  // ("f*ck", "f**k", "mother f*cker"), which the token passes above
  // cannot see because '*' splits tokens. Only runs when the note
  // actually contains a '*', so ordinary punctuation in benign notes
  // gains no new false-positive surface. Each whitespace word's core
  // (letters and '*' only, standalone "u" expanded) is checked against
  // the wordlist, and the joined cores are checked against the
  // wordlist and the squashed abuse phrases with '*' as a wildcard.
  if (normalized.includes('*')) {
    const cores = normalized
      .split(' ')
      .map((word) => word.replace(/[^a-z*]/g, ''))
      .filter((core) => core.length > 0)
      .map((core) => (core === 'u' ? 'you' : core));
    for (const core of cores) {
      if (core.includes('*')) {
        for (const word of FAREWELL_NOTE_PROFANITY_WORDS) {
          if (core.length === word.length && wildcardPattern(word).test(core)) {
            return true;
          }
        }
      }
    }
    const squashedStarred = cores.join('');
    if (squashedStarred.includes('*')) {
      for (const word of FAREWELL_NOTE_PROFANITY_WORDS) {
        if (wildcardPattern(word).test(squashedStarred)) return true;
      }
      for (const phrase of FAREWELL_NOTE_ABUSE_PHRASES) {
        const squashedPhrase = tokensOf(phrase.replace(/['’]/g, '')).join('');
        if (
          squashedPhrase.length >= 5 &&
          wildcardPattern(squashedPhrase).test(squashedStarred)
        ) {
          return true;
        }
      }
    }
  }
  return false;
}

// Returns the trimmed note, or '' for an absent/blank note (the note is
// optional). Throws a plain Error when the note exceeds the bound, and
// a FarewellNoteRefusedError carrying the refusal copy when the content
// validation refuses it.
export function normalizeFarewellNote(raw: unknown): string {
  if (raw === null || raw === undefined) return '';
  const normalized = String(raw).trim();
  if (!normalized) return '';
  if (normalized.length > FAREWELL_NOTE_MAX_LENGTH) {
    throw new Error(
      `Farewell note is too long (max ${FAREWELL_NOTE_MAX_LENGTH} characters).`,
    );
  }
  const foldedVariants = [
    normalizeForMatching(normalized),
    normalizeForMatchingAlt(normalized),
  ];
  // Severe patterns run against BOTH the raw text and the folded text:
  // leet-encoded threats ("I will k1ll you", "1 will kill you") only
  // land on the patterns after folding.
  if (
    severePatterns.some((pattern) => pattern.test(normalized)) ||
    foldedVariants.some((folded) =>
      severePatterns.some((pattern) => pattern.test(folded)),
    )
  ) {
    throw new FarewellNoteRefusedError();
  }
  if (foldedVariants.some((folded) => farewellNoteContainsRefusedLanguage(folded))) {
    throw new FarewellNoteRefusedError();
  }
  return normalized;
}

// ---------------------------------------------------------------------------
// Overlay state machine (pure; millis in/out)
// ---------------------------------------------------------------------------

export interface FarewellNoteData {
  text: string;
  fromUid: string;
  atMs: number;
}

export interface PendingReconnectRequest {
  fromUid: string;
  createdAtMs: number;
  expiresAtMs: number;
}

export interface DeclineRecord {
  count: number;
  lastAtMs: number;
  cooldownUntilMs: number;
}

export interface EndedConnectionData {
  participantUids: string[];
  endedAtMs: number;
  endedByUid: string;
  note: FarewellNoteData | null;
  pendingRequest: PendingReconnectRequest | null;
  declines: Record<string, DeclineRecord>;
  routeClosed: boolean;
  forgottenBy: Record<string, boolean>;
}

export type ReconnectRequestState =
  | 'none'
  | 'pending_outgoing'
  | 'pending_incoming'
  | 'declined_cooldown'
  | 'route_closed'
  | 'forgotten';

export type SendRequestRefusal =
  | 'route_closed'
  | 'forgotten'
  | 'cooldown'
  | 'pending_exists';

export type SendRequestVerdict = {ok: true} | {ok: false; reason: SendRequestRefusal};

export function pairIdFor(a: string, b: string): string {
  return [a, b].sort().join('_');
}

export function emptyEndedConnection(
  participantUids: string[],
  endedAtMs: number,
  endedByUid: string,
): EndedConnectionData {
  return {
    participantUids: [...participantUids].sort(),
    endedAtMs,
    endedByUid,
    note: null,
    pendingRequest: null,
    declines: {},
    routeClosed: false,
    forgottenBy: {},
  };
}

// A pending request at or past its expiry is absent, not stale — the
// same read-time expiry discipline as check-in slots.
export function effectivePendingRequest(
  doc: EndedConnectionData | null,
  nowMs: number,
): PendingReconnectRequest | null {
  if (!doc?.pendingRequest) return null;
  return doc.pendingRequest.expiresAtMs > nowMs ? doc.pendingRequest : null;
}

// The request state from one viewer's side. Only the VIEWER's own
// forget yields 'forgotten' here: the other party's forget must not
// leak — the list layer maps that case to 'none' with canRequest false.
export function requestStateFor(
  doc: EndedConnectionData | null,
  viewerUid: string,
  nowMs: number,
): ReconnectRequestState {
  if (!doc) return 'none';
  if (doc.routeClosed) return 'route_closed';
  if (doc.forgottenBy[viewerUid]) return 'forgotten';
  const pending = effectivePendingRequest(doc, nowMs);
  if (pending) {
    return pending.fromUid === viewerUid
      ? 'pending_outgoing'
      : 'pending_incoming';
  }
  const decline = doc.declines[viewerUid];
  if (decline && decline.cooldownUntilMs > nowMs) return 'declined_cooldown';
  return 'none';
}

// Whether senderUid may send a reconnection request on this overlay.
// Forget blocks BOTH directions once either party forgets: the
// forgetting side's row surface is gone, so a request must not be
// deliverable to it, and the forgetter cannot send either.
export function canSendRequest(
  doc: EndedConnectionData | null,
  senderUid: string,
  nowMs: number,
): SendRequestVerdict {
  if (!doc) return {ok: true};
  if (doc.routeClosed) return {ok: false, reason: 'route_closed'};
  const forgotten = doc.participantUids.some((uid) => doc.forgottenBy[uid]);
  if (forgotten) return {ok: false, reason: 'forgotten'};
  if (effectivePendingRequest(doc, nowMs)) {
    return {ok: false, reason: 'pending_exists'};
  }
  const decline = doc.declines[senderUid];
  if (decline && decline.cooldownUntilMs > nowMs) {
    return {ok: false, reason: 'cooldown'};
  }
  return {ok: true};
}

// Applies a decline of senderUid's request: the pending request clears,
// the sender's per-sender decline count increments, their cooldown runs
// 6 months from the decline, and a SECOND decline of the same sender
// closes the pair's route permanently (routeClosed is pair-level; the
// counts that feed it are per-sender).
export function applyDecline(
  doc: EndedConnectionData,
  senderUid: string,
  nowMs: number,
): EndedConnectionData {
  const previous = doc.declines[senderUid];
  const count = (previous?.count ?? 0) + 1;
  return {
    ...doc,
    pendingRequest: null,
    declines: {
      ...doc.declines,
      [senderUid]: {
        count,
        lastAtMs: nowMs,
        cooldownUntilMs: nowMs + RECONNECT_COOLDOWN_MS,
      },
    },
    routeClosed: doc.routeClosed || count >= 2,
  };
}

// True when either participant has forgotten this connection. A
// forget closes the reconnection route for BOTH sides (see
// canSendRequest): a request must never be deliverable to, or
// acceptable by, a pair where one side has forgotten.
export function eitherParticipantForgotten(
  doc: EndedConnectionData | null,
): boolean {
  if (!doc) return false;
  return doc.participantUids.some((uid) => doc.forgottenBy[uid]);
}

// Whether a waiting request from senderUid may be answered (accepted
// OR declined) right now. A forget by EITHER participant defeats the
// response: the sender's forget withdraws their request, and the
// recipient's forget means they have closed this connection for
// themselves, so no accept may reactivate the match. Callers map
// every refusal here to the same generic "no waiting request" error,
// so a forget never leaks to the other party.
export type RespondVerdict =
  | {ok: true}
  | {ok: false; reason: 'forgotten' | 'no_pending'};

export function canRespondToReconnect(
  doc: EndedConnectionData | null,
  senderUid: string,
  nowMs: number,
): RespondVerdict {
  if (!doc) return {ok: false, reason: 'no_pending'};
  if (eitherParticipantForgotten(doc)) {
    return {ok: false, reason: 'forgotten'};
  }
  const pending = effectivePendingRequest(doc, nowMs);
  if (!pending || pending.fromUid !== senderUid) {
    return {ok: false, reason: 'no_pending'};
  }
  return {ok: true};
}

// Applies one participant's forget (dismissEndedConnection): marks
// the forgetter and clears any pending request they are involved in.
// The forgetter is always involved in a pair's pending request — they
// are either its sender or its only possible recipient — so a pending
// request never survives a forget; without this, a stale pending
// request could still be accepted and reactivate the match.
export function applyForget(
  doc: EndedConnectionData,
  forgetterUid: string,
): EndedConnectionData {
  const pending = doc.pendingRequest;
  const forgetterInvolved =
    pending !== null &&
    (pending.fromUid === forgetterUid ||
      (doc.participantUids.includes(forgetterUid) &&
        doc.participantUids.includes(pending.fromUid)));
  return {
    ...doc,
    pendingRequest: forgetterInvolved ? null : pending,
    forgottenBy: {...doc.forgottenBy, [forgetterUid]: true},
  };
}

// Builds the overlay to persist when senderUid's request is sent.
export function applySendRequest(
  doc: EndedConnectionData,
  senderUid: string,
  nowMs: number,
): EndedConnectionData {
  return {
    ...doc,
    pendingRequest: {
      fromUid: senderUid,
      createdAtMs: nowMs,
      expiresAtMs: nowMs + RECONNECT_REQUEST_TTL_MS,
    },
  };
}

// Counts a caller's non-expired pending outgoing requests across all
// of their overlays (the 5-request cap input).
export function countPendingOutgoing(
  docs: readonly (EndedConnectionData | null)[],
  uid: string,
  nowMs: number,
): number {
  let count = 0;
  for (const doc of docs) {
    const pending = effectivePendingRequest(doc, nowMs);
    if (pending && pending.fromUid === uid) count += 1;
  }
  return count;
}

// Passed retention (spec §5b.4): a pass is returnable while it is
// within the last 12 months. Future-dated or missing timestamps are
// not within retention.
export function isWithinPassedRetention(
  passCreatedAtMs: number | null,
  nowMs: number,
): boolean {
  if (passCreatedAtMs === null || !Number.isFinite(passCreatedAtMs)) {
    return false;
  }
  const ageMs = nowMs - passCreatedAtMs;
  return ageMs >= 0 && ageMs <= PASSED_RETENTION_MS;
}
