import fs from 'node:fs';
import path from 'node:path';
import {test} from 'node:test';
import assert from 'node:assert/strict';

// Pins for the group/Circle thread reliability fixes (2026-12-08
// observer audit): an accepted send must never depend on the reload
// that follows it, refreshes must be generation-guarded and
// route-visible, invites must load independently of the thread, and
// sends carry a client-minted idempotency id the backend dedupes.

const root = path.resolve(import.meta.dirname, '../..');
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8');

const circleScreen = read(
  'lib/screens/messages/circle_conversation_screen.dart',
);
const groupScreen = read('lib/screens/messages/group_chat_screen.dart');
const threadWidgets = read('lib/screens/messages/group_thread_widgets.dart');
const service = read('lib/services/group_messaging_service.dart');
const groupMessaging = read('functions/src/group_messaging.ts');

const screens = [
  ['circle_conversation_screen.dart', circleScreen],
  ['group_chat_screen.dart', groupScreen],
];

test('an accepted send never awaits the refresh that follows it', () => {
  for (const [label, source] of screens) {
    // The send path returns success off the WRITE alone; the reload
    // is fire-and-forget through the guarded loader.
    assert.match(
      source,
      /unawaited\(_startLoad\(\)\);\s+return true;/,
      `${label}: _send must return true without awaiting the reload`,
    );
    assert.doesNotMatch(
      source,
      /await _refresh\(\);\s+return true;/,
      `${label}: _send must not await _refresh before reporting success`,
    );
  }
});

test('thread loads are generation-guarded so stale polls cannot apply', () => {
  for (const [label, source] of screens) {
    assert.match(source, /int _loadGeneration = 0;/, label);
    assert.match(source, /generation != _loadGeneration/, label);
    // The load entry point itself never throws: failures are
    // classified into state, not propagated to timer/send callers.
    assert.match(source, /Future<void> _startLoad\(\) async \{/, label);
    assert.match(source, /_applyLoadError\(error\)/, label);
  }
});

test('polls fire only on the visible route and never overlap a load', () => {
  for (const [label, source] of screens) {
    assert.match(source, /void _pollTick\(\)/, label);
    assert.match(source, /_loadInFlight\) return;/, label);
    assert.match(source, /route\.isCurrent/, label);
    assert.match(
      source,
      /AppLifecycleState\.resumed/,
      `${label}: polls must respect the app lifecycle`,
    );
  }
});

test('a failed refresh keeps the thread and shows the refresh banner', () => {
  assert.match(threadWidgets, /Could not refresh/);
  assert.match(threadWidgets, /class GroupThreadRefreshBanner/);
  for (const [label, source] of screens) {
    assert.match(source, /GroupThreadRefreshBanner\(/, label);
    assert.match(source, /_refreshFailed = true;/, label);
    // The state-driven body replaced the FutureBuilder whose error
    // state swallowed the composer.
    assert.doesNotMatch(source, /FutureBuilder</, label);
  }
});

test('access denial clears the thread instead of persisting stale data', () => {
  for (const [label, source] of screens) {
    assert.match(source, /bool _isAccessDenied\(Object error\)/, label);
    assert.match(source, /error\.code == 'permission-denied'/, label);
    assert.match(source, /error\.code == 'not-found'/, label);
    assert.match(source, /error\.code == 'failed-precondition'/, label);
    assert.match(source, /_thread = null;/, label);
  }
});

test('the composer survives a throwing send callback with its draft', () => {
  assert.match(threadWidgets, /final sent = await widget\.onSend\(text\);/);
  assert.match(
    threadWidgets,
    /catch \(_\) \{\s+\/\/ A send callback reports failure/,
  );
  // Draft invalidation hook for the idempotency id.
  assert.match(threadWidgets, /onDraftChanged/);
  for (const [label, source] of screens) {
    assert.match(source, /onDraftChanged: _handleDraftChanged/, label);
  }
});

test('group invites load independently of the group thread', () => {
  assert.match(groupScreen, /Future<void> _loadInvites\(\) async \{/);
  // The thread fetch no longer awaits the invites request.
  const fetchSection =
    groupScreen.match(
      /Future<GroupChatThread> _fetchThread\(\) \{[\s\S]*?\n  \}/,
    )?.[0] ?? '';
  assert.ok(fetchSection.length > 0, '_fetchThread section must be found');
  assert.doesNotMatch(fetchSection, /invites/i);
});

test('the service forwards the client message id to both send callables', () => {
  const forwards = service.match(/'clientMessageId': clientMessageId/g) ?? [];
  assert.equal(forwards.length, 2);
  assert.match(service, /sendCircleConversationMessage\(\{[^}]*clientMessageId/);
  assert.match(service, /sendGroupChatMessage\(\{[^}]*clientMessageId/);
});

test('a successful block hides the member locally before any refresh', () => {
  for (const [label, source] of screens) {
    assert.match(source, /void _forgetBlockedMember\(String uid\) \{/, label);
    assert.match(
      source,
      /message\.senderUid != uid/,
      `${label}: the local filter must drop the blocked member's messages`,
    );
    assert.match(
      source,
      /member\.uid != uid/,
      `${label}: the local filter must drop the blocked member's roster entry`,
    );
    // The filter runs on block success, before the follow-up refresh
    // whose transient failure would otherwise retain the member.
    const blockSection =
      source.match(
        /Future<void> _blockMember\(GroupMember member\) async \{[\s\S]*?\n  \}/,
      )?.[0] ?? '';
    assert.ok(blockSection.length > 0, `${label}: _blockMember must be found`);
    const forgetAt = blockSection.indexOf('_forgetBlockedMember(member.uid);');
    const refreshAt = blockSection.indexOf('await _refresh();');
    assert.ok(forgetAt >= 0, `${label}: _blockMember must apply the filter`);
    assert.ok(
      refreshAt > forgetAt,
      `${label}: the local filter must run before the refresh`,
    );
  }
});

test('the backend dedupes sends carrying a client message id', () => {
  assert.match(groupMessaging, /function parseClientMessageId/);
  assert.match(groupMessaging, /cm_\[A-Za-z0-9_-\]\{8,96\}/);
  assert.match(groupMessaging, /function dedupedCreatedAtMs/);
  assert.match(groupMessaging, /'already-exists'/);
  // Both send callables run the idempotent path in a transaction.
  const idempotentPaths =
    groupMessaging.match(/db\.runTransaction\(async \(tx\) => \{\s+const existing = await tx\.get\(messageRef\);/g) ??
    [];
  assert.equal(idempotentPaths.length, 2);
  // Sends without an id keep the pre-existing random-id batch write.
  assert.match(groupMessaging, /db\.collection\('group_messages'\)\.doc\(\);/);
});
