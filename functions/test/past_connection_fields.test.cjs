const test = require('node:test');
const assert = require('node:assert/strict');
const {
  FAREWELL_NOTE_MAX_LENGTH,
  FAREWELL_NOTE_PROFANITY_WORDS,
  FAREWELL_NOTE_REFUSAL_COPY,
  MAX_PENDING_OUTGOING_REQUESTS,
  PASSED_RETENTION_LIMIT,
  PASSED_RETENTION_MS,
  RECONNECT_COOLDOWN_MS,
  RECONNECT_REQUEST_TTL_MS,
  FarewellNoteRefusedError,
  applyDecline,
  applyForget,
  applySendRequest,
  canRespondToReconnect,
  canSendRequest,
  countPendingOutgoing,
  effectivePendingRequest,
  emptyEndedConnection,
  isWithinPassedRetention,
  normalizeFarewellNote,
  pairIdFor,
  requestStateFor,
} = require('../lib/past_connection_fields.js');

const ALICE = 'alice';
const BOB = 'bob';
const NOW = 1_760_000_000_000;
const PARTICIPANTS = [ALICE, BOB];

function freshDoc() {
  return emptyEndedConnection(PARTICIPANTS, NOW - 86_400_000, ALICE);
}

function refused(raw) {
  assert.throws(
    () => normalizeFarewellNote(raw),
    (error) =>
      error instanceof FarewellNoteRefusedError &&
      error.message === FAREWELL_NOTE_REFUSAL_COPY,
    `expected refusal for ${JSON.stringify(raw)}`,
  );
}

test('constants carry the spec §5b numbers', () => {
  assert.equal(FAREWELL_NOTE_MAX_LENGTH, 120);
  assert.equal(RECONNECT_REQUEST_TTL_MS, 90 * 24 * 60 * 60_000);
  assert.equal(RECONNECT_COOLDOWN_MS, 183 * 24 * 60 * 60_000);
  assert.equal(MAX_PENDING_OUTGOING_REQUESTS, 5);
  assert.equal(PASSED_RETENTION_LIMIT, 200);
  assert.equal(PASSED_RETENTION_MS, 365 * 24 * 60 * 60_000);
  assert.equal(pairIdFor(BOB, ALICE), 'alice_bob');
});

test('absent and blank notes normalize to empty (the note is optional)', () => {
  assert.equal(normalizeFarewellNote(undefined), '');
  assert.equal(normalizeFarewellNote(null), '');
  assert.equal(normalizeFarewellNote(''), '');
  assert.equal(normalizeFarewellNote('   '), '');
});

test('clean notes pass, trimmed', () => {
  assert.equal(
    normalizeFarewellNote('  Take care of yourself  '),
    'Take care of yourself',
  );
  assert.equal(
    normalizeFarewellNote('We grew apart — wishing you well'),
    'We grew apart — wishing you well',
  );
  assert.equal(normalizeFarewellNote('x'.repeat(120)), 'x'.repeat(120));
});

test('notes over 120 characters are refused', () => {
  assert.throws(() => normalizeFarewellNote('x'.repeat(121)), /too long/);
});

test("the founder's example is refused: profanity never reaches anyone", () => {
  refused('you suck');
  refused('You suck.');
  refused('YOU   SUCK');
});

test('profanity wordlist is refused as whole words', () => {
  for (const word of ['fuck', 'shit', 'bitch', 'asshole', 'bastard']) {
    assert.ok(FAREWELL_NOTE_PROFANITY_WORDS.includes(word));
    refused(`well ${word} this`);
  }
  refused('fuck you');
  refused('screw you');
  refused("you're pathetic");
  refused('you are pathetic');
  refused("you're worthless");
});

test('leetspeak and punctuation evasions are refused', () => {
  refused('5hit');
  refused('sh1t');
  refused('f.u.c.k');
  refused('you-suck');
  refused('y o u  s u c k');
  refused('f u c k');
  refused('$crew you');
  refused('you’re pathetic');
});

test('word boundaries protect Scunthorpe-class words', () => {
  assert.equal(normalizeFarewellNote('class'), 'class');
  assert.equal(
    normalizeFarewellNote('Passing this along'),
    'Passing this along',
  );
  assert.equal(normalizeFarewellNote('assume'), 'assume');
  assert.equal(
    normalizeFarewellNote('We had a classy run, thank you'),
    'We had a classy run, thank you',
  );
});

test('severe patterns are refused with the same refusal copy', () => {
  refused('I will kill you');
  refused('kill yourself');
});

// --- QA bypass regressions (PR #115): every string below was verified
// to PASS the original filter and must be refused now. ---

test('QA bypass: asterisk-censored profanity is refused', () => {
  refused('f*ck you');
  refused('f*ck off');
  refused('f*ck');
  refused('f**k');
  refused('mother f*cker');
});

test('QA bypass: exclamation-mark leet (! for i) is refused', () => {
  refused('sh!t');
  refused('d!ck');
  refused('d!ckhead');
  refused('b!tch');
  refused('b!tch please');
  refused('p!ss off');
  refused('sh!tty');
});

test('QA bypass: standalone "u" expands to "you" for abuse phrases', () => {
  refused('screw u');
  refused('hate u');
  refused('i hate u');
});

test('QA bypass: unicode and confusable evasions are refused', () => {
  refused('fück');
  refused('fυck'); // Greek upsilon for u
  refused('ｆｕｃｋ'); // fullwidth
  refused('you suсk'); // Cyrillic с for c
});

test('QA bypass: leet-encoded severe and abuse text is refused', () => {
  refused('I will k1ll you');
  refused('1 will kill you');
  refused('you are worth1ess'); // 1 stands for l here, not i
});

test('canonical evasions stay refused', () => {
  refused('you suck');
  refused('YOU SUCK');
  refused('y0u suck');
  refused('you 5uck');
  refused('you-suck');
  refused('y o u s u c k');
  refused('f.u.c.k');
  refused('5h1t');
  refused('$crew you');
  refused('a$$hole');
  refused('@sshole');
  refused("you're pathetic");
});

test('QA re-check: conventional u->v respellings are refused', () => {
  assert.ok(FAREWELL_NOTE_PROFANITY_WORDS.includes('fvck'));
  assert.ok(FAREWELL_NOTE_PROFANITY_WORDS.includes('svck'));
  refused('fvck');
  refused('fvck you');
  refused('you fvck');
  refused('svck');
  refused('you svck');
});

test('QA re-check: standalone "h8" abuse token is refused', () => {
  refused('h8 u');
  refused('h8 you');
  refused('h8 u so much');
  refused('h8');
});

test('QA re-check: benign notes stay allowed (no fvck/svck/h8 false positives)', () => {
  for (const note of [
    'class',
    'pass',
    'assume',
    'Wishing you well',
    'Thank u, take care',
    '*hugs* Take care',
    'We had a classy run, thank you',
    'Our café chats were lovely',
  ]) {
    assert.equal(normalizeFarewellNote(note), note);
  }
});

test('benign notes stay allowed, punctuation and all', () => {
  for (const note of [
    'Wishing you well',
    'We wanted different things',
    'Take care',
    'Thanks for everything!',
    'You were kind — thank you.',
    '*hugs* Take care',
    'Thank u, take care',
    'We had a classy run, thank you',
  ]) {
    assert.equal(normalizeFarewellNote(note), note);
  }
});

test('a fresh overlay has no request state', () => {
  const doc = freshDoc();
  assert.equal(requestStateFor(doc, ALICE, NOW), 'none');
  assert.equal(requestStateFor(doc, BOB, NOW), 'none');
  assert.deepEqual(canSendRequest(doc, ALICE, NOW), {ok: true});
  assert.equal(effectivePendingRequest(doc, NOW), null);
  assert.equal(requestStateFor(null, ALICE, NOW), 'none');
  assert.deepEqual(canSendRequest(null, ALICE, NOW), {ok: true});
});

test('sending a request sets a 90-day pending window for both sides', () => {
  const doc = applySendRequest(freshDoc(), ALICE, NOW);
  assert.deepEqual(doc.pendingRequest, {
    fromUid: ALICE,
    createdAtMs: NOW,
    expiresAtMs: NOW + RECONNECT_REQUEST_TTL_MS,
  });
  assert.equal(requestStateFor(doc, ALICE, NOW), 'pending_outgoing');
  assert.equal(requestStateFor(doc, BOB, NOW), 'pending_incoming');
  // A second send in either direction is refused while one is pending:
  // the other party's request must be ANSWERED, not counter-sent.
  assert.deepEqual(canSendRequest(doc, ALICE, NOW), {
    ok: false,
    reason: 'pending_exists',
  });
  assert.deepEqual(canSendRequest(doc, BOB, NOW), {
    ok: false,
    reason: 'pending_exists',
  });
});

test('expiry is not a decline: no cooldown, no decline count', () => {
  const doc = applySendRequest(freshDoc(), ALICE, NOW);
  const afterExpiry = NOW + RECONNECT_REQUEST_TTL_MS;
  assert.equal(effectivePendingRequest(doc, afterExpiry), null);
  assert.equal(requestStateFor(doc, ALICE, afterExpiry), 'none');
  assert.deepEqual(doc.declines, {});
  assert.deepEqual(canSendRequest(doc, ALICE, afterExpiry), {ok: true});
});

test('a decline starts the 6-month cooldown with a lift date', () => {
  const sent = applySendRequest(freshDoc(), ALICE, NOW);
  const declined = applyDecline(sent, ALICE, NOW + 1_000);
  assert.equal(declined.pendingRequest, null);
  assert.deepEqual(declined.declines[ALICE], {
    count: 1,
    lastAtMs: NOW + 1_000,
    cooldownUntilMs: NOW + 1_000 + RECONNECT_COOLDOWN_MS,
  });
  assert.equal(declined.routeClosed, false);
  assert.equal(
    requestStateFor(declined, ALICE, NOW + 2_000),
    'declined_cooldown',
  );
  assert.deepEqual(canSendRequest(declined, ALICE, NOW + 2_000), {
    ok: false,
    reason: 'cooldown',
  });
  // The cooldown binds only the declined sender; the other party may
  // still send, and the sender may send again once the date lifts.
  assert.deepEqual(canSendRequest(declined, BOB, NOW + 2_000), {ok: true});
  const lifted = NOW + 1_000 + RECONNECT_COOLDOWN_MS;
  assert.equal(requestStateFor(declined, ALICE, lifted), 'none');
  assert.deepEqual(canSendRequest(declined, ALICE, lifted), {ok: true});
});

test('a second decline of the same sender closes the route permanently', () => {
  let doc = applySendRequest(freshDoc(), ALICE, NOW);
  doc = applyDecline(doc, ALICE, NOW);
  const lifted = NOW + RECONNECT_COOLDOWN_MS;
  doc = applySendRequest(doc, ALICE, lifted);
  doc = applyDecline(doc, ALICE, lifted);
  assert.equal(doc.declines[ALICE].count, 2);
  assert.equal(doc.routeClosed, true);
  assert.equal(requestStateFor(doc, ALICE, lifted), 'route_closed');
  assert.equal(requestStateFor(doc, BOB, lifted), 'route_closed');
  assert.deepEqual(canSendRequest(doc, ALICE, lifted), {
    ok: false,
    reason: 'route_closed',
  });
  assert.deepEqual(canSendRequest(doc, BOB, lifted), {
    ok: false,
    reason: 'route_closed',
  });
});

test('decline counts are per-sender', () => {
  let doc = applySendRequest(freshDoc(), ALICE, NOW);
  doc = applyDecline(doc, ALICE, NOW);
  doc = applySendRequest(doc, BOB, NOW);
  doc = applyDecline(doc, BOB, NOW);
  assert.equal(doc.declines[ALICE].count, 1);
  assert.equal(doc.declines[BOB].count, 1);
  assert.equal(doc.routeClosed, false);
});

test('forget blocks sending in both directions', () => {
  const doc = freshDoc();
  doc.forgottenBy[ALICE] = true;
  assert.equal(requestStateFor(doc, ALICE, NOW), 'forgotten');
  assert.deepEqual(canSendRequest(doc, ALICE, NOW), {
    ok: false,
    reason: 'forgotten',
  });
  assert.deepEqual(canSendRequest(doc, BOB, NOW), {
    ok: false,
    reason: 'forgotten',
  });
});

test('forget clears a pending request the forgetter is involved in', () => {
  // Sender forgets: their own outgoing request is withdrawn.
  const sentByAlice = applySendRequest(freshDoc(), ALICE, NOW);
  const aliceForgot = applyForget(sentByAlice, ALICE);
  assert.equal(aliceForgot.forgottenBy[ALICE], true);
  assert.equal(aliceForgot.pendingRequest, null);
  // Recipient forgets: the incoming request is cleared too.
  const sentToBob = applySendRequest(freshDoc(), ALICE, NOW);
  const bobForgot = applyForget(sentToBob, BOB);
  assert.equal(bobForgot.forgottenBy[BOB], true);
  assert.equal(bobForgot.pendingRequest, null);
  // No pending request: forget only marks the forgetter.
  const noPending = applyForget(freshDoc(), ALICE);
  assert.equal(noPending.pendingRequest, null);
  assert.equal(noPending.forgottenBy[ALICE], true);
});

test('sender forgets then other accepts -> rejected, no reactivation', () => {
  // Even on a stale overlay where the pending request survived the
  // sender's forget (pre-fix data), acceptance must be refused.
  const doc = applySendRequest(freshDoc(), ALICE, NOW);
  doc.forgottenBy[ALICE] = true;
  assert.deepEqual(canRespondToReconnect(doc, ALICE, NOW), {
    ok: false,
    reason: 'forgotten',
  });
  // And after applyForget the request is gone entirely.
  const forgotten = applyForget(
    applySendRequest(freshDoc(), ALICE, NOW),
    ALICE,
  );
  assert.equal(canRespondToReconnect(forgotten, ALICE, NOW).ok, false);
});

test('recipient forgets then accept -> rejected', () => {
  const doc = applySendRequest(freshDoc(), ALICE, NOW);
  doc.forgottenBy[BOB] = true;
  assert.deepEqual(canRespondToReconnect(doc, ALICE, NOW), {
    ok: false,
    reason: 'forgotten',
  });
  const forgotten = applyForget(
    applySendRequest(freshDoc(), ALICE, NOW),
    BOB,
  );
  assert.equal(canRespondToReconnect(forgotten, ALICE, NOW).ok, false);
});

test('an unforgotten waiting request can still be responded to', () => {
  const doc = applySendRequest(freshDoc(), ALICE, NOW);
  assert.deepEqual(canRespondToReconnect(doc, ALICE, NOW), {ok: true});
  assert.deepEqual(canRespondToReconnect(doc, BOB, NOW), {
    ok: false,
    reason: 'no_pending',
  });
  assert.deepEqual(canRespondToReconnect(null, ALICE, NOW), {
    ok: false,
    reason: 'no_pending',
  });
});

test('pending-outgoing counting feeds the 5-request cap', () => {
  const mine = applySendRequest(freshDoc(), ALICE, NOW);
  const theirs = applySendRequest(freshDoc(), BOB, NOW);
  const expired = applySendRequest(freshDoc(), ALICE, NOW);
  expired.pendingRequest.expiresAtMs = NOW - 1;
  assert.equal(countPendingOutgoing([mine, theirs, expired, null], ALICE, NOW), 1);
  assert.equal(countPendingOutgoing([mine, theirs], BOB, NOW), 1);
});

test('passed retention is the last 12 months', () => {
  assert.equal(isWithinPassedRetention(NOW, NOW), true);
  assert.equal(isWithinPassedRetention(NOW - PASSED_RETENTION_MS, NOW), true);
  assert.equal(
    isWithinPassedRetention(NOW - PASSED_RETENTION_MS - 1, NOW),
    false,
  );
  assert.equal(isWithinPassedRetention(NOW + 1, NOW), false);
  assert.equal(isWithinPassedRetention(null, NOW), false);
});
