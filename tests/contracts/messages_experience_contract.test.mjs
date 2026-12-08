import fs from 'node:fs';
import path from 'node:path';
import {test} from 'node:test';
import assert from 'node:assert/strict';

const root = path.resolve(import.meta.dirname, '../..');
const read = (relativePath) => fs.readFileSync(path.join(root, relativePath), 'utf8');

const chat = read('lib/screens/messages/chat_screen.dart');
const header = read('lib/widgets/conversation_space_header.dart');
const flags = read('lib/config/feature_flags.dart');

test('Conversation Space keeps relationship identity compact and inside the app bar', () => {
  assert.match(chat, /title:\s*ConversationSpaceHeader\(/);
  assert.match(chat, /titleSpacing:\s*0/);
  assert.match(header, /conversation-space-identity/);
  assert.match(header, /height:\s*52/);
  assert.match(header, /Create a world together/);
  assert.doesNotMatch(header, /A private space for you and/);
});

test('Conversation Space preserves authoritative messaging and safety controls', () => {
  assert.match(chat, /watchMessages\(widget\.conversationId\)/);
  assert.match(chat, /sendMessage\(/);
  // Read state is acked through the trusted callable path (Cycle 4 §4),
  // never written onto the message document by the client.
  assert.match(chat, /_queueMarkRead\(doc\.id\)/);
  assert.match(chat, /_ackReceipt\(messageId, 'read'\)/);
  assert.match(
    chat,
    /_showMessageActions\([\s\S]{0,100}messageId:\s*doc\.id/,
  );
  assert.match(chat, /_report\(messageId:\s*messageId\)/);
  assert.match(chat, /blockUser\(widget\.otherUid\)/);
  assert.match(chat, /UgcPolicyViolation/);
  assert.match(chat, /conversation-message-composer/);
});

test('Read acks are queued only from the visibility gate (observer audit)', () => {
  // _queueMarkRead must be invoked only by MessageReadVisibilityGate's
  // onBecameVisible callback: the two `_queueMarkRead(` occurrences in
  // chat_screen.dart are the method definition and that single call site.
  // A direct builder-path call — the regression the read-truthfulness fix
  // removed — would add a third occurrence and a second doc.id call.
  assert.equal((chat.match(/_queueMarkRead\(/g) ?? []).length, 2);
  assert.equal((chat.match(/_queueMarkRead\(doc\.id\)/g) ?? []).length, 1);
});

test('Moments and Plans remain hidden until their explicit client gates are enabled', () => {
  assert.match(flags, /sharedMomentsEnabled = false/);
  assert.match(flags, /sharedPlansEnabled = false/);
  assert.match(
    chat,
    /if \(FeatureFlags\.sharedMomentsEnabled\)[\s\S]{0,220}conversation-shared-moments/,
  );
  assert.match(
    chat,
    /if \(FeatureFlags\.sharedPlansEnabled\)[\s\S]{0,220}conversation-shared-plans/,
  );
  assert.doesNotMatch(header, /Shared Moments|Save (?:a )?moment|Make (?:a )?plan/i);
});

test('Conversation safety blocks duplicate in-flight block requests', () => {
  assert.match(chat, /bool _blocking = false/);
  assert.match(chat, /if \(_blocking\) return;/);
  assert.match(chat, /setState\(\(\) => _blocking = true\)/);
  assert.match(
    chat,
    /enabled:\s*!_reporting && !_endingConnection && !_blocking/,
  );
  assert.match(
    chat,
    /finally \{[\s\S]{0,140}setState\(\(\) => _blocking = false\)/,
  );
});
