import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import assert from 'node:assert/strict';

const root = path.resolve(import.meta.dirname, '../..');
const read = (relativePath) =>
  fs.readFileSync(path.join(root, relativePath), 'utf8');

const messages = read('lib/screens/messages/messages_screen.dart');
const messagingService = read('lib/services/messaging_service.dart');

test('Messages tab carries a text-labelled New message entry', () => {
  assert.match(messages, /label: const Text\('New message'\)/);
  assert.match(messages, /FilledButton\.icon\(/);
  // The entry is rendered by the populated list and by the empty
  // conversation state, so a member with connections but no
  // conversations yet can still start one.
  const usages = messages.match(/_NewMessageAction\(/g) ?? [];
  assert.ok(usages.length >= 3);
});

test('compose picker is fed by the same confirmed-connection topology as the conversation list', () => {
  // Same loaders, same trusted connections view: the picker is
  // handed the screen's own connection and blocked-list loaders.
  assert.match(messages, /loadConnections: _loadConnectionMaps/);
  assert.match(messages, /loadBlockedUsers: _loadBlockedMaps/);
  assert.match(messages, /_connections\.loadConnections\(\)/);
  assert.match(messages, /_safety\.listBlockedUsers\(\)/);
  assert.match(messages, /messageableConnections\(connections, blockedUids\)/);
  // No second people source: Circle co-members who are not
  // connections are never loaded into this screen.
  assert.doesNotMatch(
    messages,
    /CircleMembershipService|listMyCircles|CircleViewService/,
  );
});

test('picker filters blocked members and ended connections', () => {
  assert.match(messages, /blockedUids\.contains\(uid\)/);
  assert.match(messages, /profile\['active'\] == false/);
});

test('selecting a person reuses an existing conversation before creating one', () => {
  const start = messages.indexOf('_startConversation');
  const existing = messages.indexOf("person['conversationId']", start);
  const ensure = messages.indexOf('ensureConversation(otherUid)', start);
  assert.notEqual(start, -1);
  assert.notEqual(existing, -1);
  assert.notEqual(ensure, -1);
  assert.ok(existing < ensure);
  assert.match(messages, /MessagingService\(\)\.ensureConversation\(otherUid\)/);
  assert.match(messagingService, /callFunction\('createConversation'[,\)]/);
});

test('picker states are honest about no connections and none available', () => {
  assert.match(messages, /'No connections yet'/);
  assert.match(messages, /Discover or My Circle/);
  assert.match(messages, /'No one available to message'/);
  assert.match(messages, /Blocked or ended connections do not appear here\./);
  assert.match(messages, /'Connected to you'/);
});

test('compose picker stays 1:1 only; group creation is a separate entry', () => {
  // C4-11 supersedes the compose change's "no group creation" pin:
  // Messages now carries a separate labelled New group entry, but
  // the 1:1 compose picker itself still offers no group creation.
  const pickerStart = messages.indexOf('class _NewMessagePicker');
  assert.notEqual(pickerStart, -1);
  const picker = messages.slice(pickerStart);
  assert.doesNotMatch(picker, /createGroup|New group|Group chat/);
  assert.match(messages, /label: const Text\('New group'\)/);
  assert.doesNotMatch(messages, /markRead|readBy/);
});
