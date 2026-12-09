import fs from 'node:fs';
import path from 'node:path';
import {test} from 'node:test';
import assert from 'node:assert/strict';

// Pins for group/Circle thread paging (2026-12-08 observer audit
// P2): the backend list endpoints bounded their pages and returned
// hasMore, but no screen ever loaded an earlier page, so older
// in-scope messages were unreachable. The cursor is tie-broken by
// document id and computed from the RAW page — a fully filtered
// page must still advance it.

const root = path.resolve(import.meta.dirname, '../..');
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8');

const groupMessaging = read('functions/src/group_messaging.ts');
const fields = read('functions/src/group_messaging_fields.ts');
const service = read('lib/services/group_messaging_service.dart');
const circleScreen = read(
  'lib/screens/messages/circle_conversation_screen.dart',
);
const groupScreen = read('lib/screens/messages/group_chat_screen.dart');
const threadWidgets = read('lib/screens/messages/group_thread_widgets.dart');

function handler(source, name) {
  const start = source.indexOf(`export const ${name}`);
  assert.notEqual(start, -1, `${name} not found`);
  const rest = source.slice(start);
  const next = rest.indexOf('export const ', 10);
  return next === -1 ? rest : rest.slice(0, next);
}

const handlers = [
  ['listCircleConversationMessages', handler(groupMessaging, 'listCircleConversationMessages')],
  ['listGroupChatMessages', handler(groupMessaging, 'listGroupChatMessages')],
];

const screens = [
  ['circle_conversation_screen.dart', circleScreen],
  ['group_chat_screen.dart', groupScreen],
];

test('both list handlers order pages by a documentId tie-breaker', () => {
  for (const [label, source] of handlers) {
    assert.match(source, /\.orderBy\('createdAt', 'desc'\)/, label);
    assert.match(
      source,
      /\.orderBy\(FieldPath\.documentId\(\), 'desc'\)/,
      `${label}: pages must break same-timestamp ties by document id`,
    );
  }
});

test('both list handlers resume strictly after the cursor document', () => {
  for (const [label, source] of handlers) {
    assert.match(
      source,
      /const beforeId = String\(data\['beforeId'\] \?\? ''\);/,
      label,
    );
    assert.match(
      source,
      /query\.startAfter\(\s*new Timestamp\(beforeSec, beforeNanos\),\s*beforeId,\s*\)/,
      `${label}: a v2 cursor must resume via startAfter at full precision`,
    );
    assert.match(
      source,
      /query\.startAfter\(Timestamp\.fromMillis\(beforeMs\), beforeId\)/,
      `${label}: the legacy millisecond cursor path must remain`,
    );
  }
});

test('the next-page cursor is computed from the RAW page, before filtering', () => {
  for (const [label, source] of handlers) {
    assert.match(
      source,
      /const rawViews: GroupMessageView\[\] = pageDocs\.map\(/,
      label,
    );
    const cursorAt = source.indexOf('groupMessagePageCursor(lastRawKey');
    assert.notEqual(cursorAt, -1, `${label}: cursor helper not applied`);
    const filterAt = source.indexOf('filterMessagesFromJoinForward');
    assert.ok(
      filterAt > cursorAt,
      `${label}: cursor must be taken before join-forward filtering`,
    );
    assert.doesNotMatch(
      source,
      /groupMessagePageCursor\(visible\)/,
      `${label}: cursor must never come from the filtered messages`,
    );
    assert.match(
      source,
      /groupMessageRawKey\(lastDoc\.id, lastDoc\.data\(\)\)/,
      `${label}: the cursor key must come from the last RAW document`,
    );
  }
});

test('both list handlers return the cursor with the page', () => {
  for (const [label, source] of handlers) {
    assert.match(
      source,
      /nextBeforeMs,\n\s*nextBeforeSec,\n\s*nextBeforeNanos,\n\s*nextBeforeId,/,
      label,
    );
  }
});

test('the fields helper takes the cursor from the raw page tail', () => {
  assert.match(fields, /nextBeforeSec: lastRawKey\.sec/);
  assert.match(fields, /nextBeforeNanos: lastRawKey\.nanos/);
  assert.match(fields, /nextBeforeId: lastRawKey\.messageId/);
  assert.match(fields, /nextBeforeMs: lastRawMs/);
});

test('the raw key keeps sub-millisecond precision', () => {
  // The observer's reproduced skip: rows sharing a millisecond but
  // differing in nanoseconds must produce distinct resume keys, so
  // the raw key reads the stored timestamp's seconds + nanoseconds
  // and never derives the key from the truncated millisecond.
  assert.match(fields, /\.seconds/);
  assert.match(fields, /\.nanoseconds/);
  assert.match(fields, /nanos: \(createdAtMs % 1000\) \* 1000000/);
  assert.doesNotMatch(
    fields,
    /groupMessagePageCursor\(\s*rawPageViews/,
    'the cursor must not be rebuilt from millisecond views',
  );
});

test('service threads carry the cursor and forward it on request', () => {
  assert.match(service, /final int\? nextBeforeMs;/);
  assert.match(service, /final int\? nextBeforeSec;/);
  assert.match(service, /final int\? nextBeforeNanos;/);
  assert.match(service, /final String\? nextBeforeId;/);
  assert.match(service, /if \(beforeId != null\) 'beforeId': beforeId,/);
  assert.match(service, /if \(beforeSec != null\) 'beforeSec': beforeSec,/);
  assert.match(service, /result\.data\['nextBeforeId'\]/);
  assert.match(service, /result\.data\['nextBeforeMs'\]/);
  assert.match(service, /result\.data\['nextBeforeSec'\]/);
  assert.match(service, /result\.data\['nextBeforeNanos'\]/);
});

test('both screens seed and forward the full-precision cursor', () => {
  for (const [label, source] of screens) {
    assert.match(source, /_nextBeforeSec = thread\.nextBeforeSec;/, label);
    assert.match(source, /_nextBeforeSec = page\.nextBeforeSec;/, label);
    assert.match(source, /beforeSec: _nextBeforeSec,/, label);
    assert.match(source, /beforeNanos: _nextBeforeNanos,/, label);
  }
});

test('both screens reconcile paged history on a head refresh', () => {
  for (const [label, source] of screens) {
    assert.match(source, /_reconcilePagedHistory\(thread\);/, label);
    assert.match(
      source,
      /_mergeMessages\(_earlierMessages, retained\)/,
      `${label}: displaced head messages must move into paged history`,
    );
    assert.match(
      source,
      /filteredSenders/,
      `${label}: a sender filtered out of a quiet refresh must lose their paged messages too`,
    );
  }
});

test('both screens page earlier history on their own track', () => {
  for (const [label, source] of screens) {
    assert.match(source, /Future<void> _loadEarlier\(\) async/, label);
    assert.match(source, /bool _pagingSeeded = false;/, label);
    assert.match(
      source,
      /onLoadEarlier: \(\) => unawaited\(_loadEarlier\(\)\)/,
      `${label}: the list control must drive the page loader`,
    );
    assert.match(
      source,
      /_mergeMessages\(_earlierMessages, thread\.messages\)|_mergeMessages\(_earlierMessages, fresh\)/,
      `${label}: paged history must merge with the head by id`,
    );
  }
});

test('server revalidation judges retained history on both list paths', () => {
  for (const [label, source] of handlers) {
    assert.match(
      source,
      /visibleKnownSenderUids\(knownSenderUids, context\.blockedUids\)/,
      `${label}: visibility must be judged against the current blocked set`,
    );
    assert.match(
      source,
      /\.\.\.\(visibleSenderUids \? \{visibleSenderUids\} : \{\}\)/,
      `${label}: the answer is returned only when it was requested`,
    );
  }
  assert.match(fields, /export function visibleKnownSenderUids\(/);
  assert.match(service, /final List<String>\? visibleSenderUids;/);
  assert.match(service, /'knownSenderUids': knownSenderUids,/);
  assert.match(service, /result\.data\['visibleSenderUids'\]/);
});

test('both screens apply the server revalidation to retained history', () => {
  for (const [label, source] of screens) {
    assert.match(source, /knownSenderUids: _knownSenderUids\(\),/, label);
    assert.doesNotMatch(
      source,
      /_filterToVisibleSenders/,
      `${label}: the fresh page must never be re-filtered against the cached-sender answer`,
    );
    assert.match(
      source,
      /_dropInvisibleEarlier\(thread\.visibleSenderUids\)/,
      `${label}: cached history must be filtered by the server answer`,
    );
  }
});

test('the shared list renders the load-earlier control at the oldest end', () => {
  assert.match(threadWidgets, /'Load earlier messages'/);
  assert.match(threadWidgets, /index == messages\.length/);
  assert.match(threadWidgets, /'Could not load earlier messages'/);
});
