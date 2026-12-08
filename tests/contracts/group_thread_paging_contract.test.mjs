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
      /query\.startAfter\(Timestamp\.fromMillis\(beforeMs\), beforeId\)/,
      `${label}: a full cursor must resume via startAfter, not a bare timestamp`,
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
    const cursorAt = source.indexOf('groupMessagePageCursor(rawViews)');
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
  }
});

test('both list handlers return the cursor with the page', () => {
  for (const [label, source] of handlers) {
    assert.match(source, /nextBeforeMs,\n\s*nextBeforeId,/, label);
  }
});

test('the fields helper takes the cursor from the raw page tail', () => {
  assert.match(fields, /rawPageViews\[rawPageViews\.length - 1\]/);
  assert.match(fields, /nextBeforeId: last\.messageId/);
  assert.match(fields, /nextBeforeMs: last\.createdAtMs/);
});

test('service threads carry the cursor and forward it on request', () => {
  assert.match(service, /final int\? nextBeforeMs;/);
  assert.match(service, /final String\? nextBeforeId;/);
  assert.match(service, /if \(beforeId != null\) 'beforeId': beforeId,/);
  assert.match(service, /result\.data\['nextBeforeId'\]/);
  assert.match(service, /result\.data\['nextBeforeMs'\]/);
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

test('the shared list renders the load-earlier control at the oldest end', () => {
  assert.match(threadWidgets, /'Load earlier messages'/);
  assert.match(threadWidgets, /index == messages\.length/);
  assert.match(threadWidgets, /'Could not load earlier messages'/);
});
