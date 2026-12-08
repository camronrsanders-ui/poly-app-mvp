import fs from 'node:fs';
import path from 'node:path';
import {test} from 'node:test';
import assert from 'node:assert/strict';

const root = path.resolve(import.meta.dirname, '../..');
const cleanup = fs.readFileSync(
  path.join(root, 'functions/src/group_account_cleanup.ts'),
  'utf8',
);
const fields = fs.readFileSync(
  path.join(root, 'functions/src/group_messaging_fields.ts'),
  'utf8',
);
const entry = fs.readFileSync(
  path.join(root, 'functions/src/entry.ts'),
  'utf8',
);

test('group account cleanup is exported and tied to deletion-pending state', () => {
  assert.match(entry, /cleanupGroupDataForDeletingAccount/);
  assert.match(cleanup, /onDocumentUpdated/);
  assert.match(cleanup, /document:\s*'users\/\{uid\}'/);
  assert.match(cleanup, /accountStatus'\) === 'paused'/);
  assert.match(cleanup, /deletionRequestedAt'\) != null/);
});

test('group account cleanup finds groups by creator and by membership', () => {
  assert.match(
    cleanup,
    /collection\('group_chats'\)\.where\('creatorUid',\s*'==',\s*uid\)/,
  );
  assert.match(
    cleanup,
    /collection\('group_chats'\)\s*\.where\('memberUids',\s*'array-contains',\s*uid\)/,
  );
});

test('group account cleanup sweeps invitations in both directions', () => {
  assert.match(
    cleanup,
    /collection\('group_chat_invites'\)\s*\.where\('inviteeUid',\s*'==',\s*uid\)/,
  );
  assert.match(
    cleanup,
    /collection\('group_chat_invites'\)\s*\.where\('inviterUid',\s*'==',\s*uid\)/,
  );
});

test('group removal is transactional and driven by the pure removal rule', () => {
  assert.match(cleanup, /runTransaction/);
  assert.match(cleanup, /transaction\.get\(groupRef\)/);
  assert.match(cleanup, /applyGroupAccountRemoval/);
  assert.match(cleanup, /transaction\.update\(groupRef/);
  // The transfer target is the longest-standing remaining member:
  // the pure rule exists and selects on join time, not roster order.
  assert.match(fields, /selectGroupOwnershipSuccessor/);
  assert.match(fields, /applyGroupAccountRemoval/);
});

test('a disbanded group sweeps its invites and messages by group id', () => {
  assert.match(
    cleanup,
    /collection\('group_chat_invites'\)\s*\.where\('groupId',\s*'==',\s*groupId\)/,
  );
  assert.match(
    cleanup,
    /collection\('group_messages'\)\s*\.where\('conversationId',\s*'==',\s*groupId\)/,
  );
});

test('disband is two-phase and the trigger retries failed events', () => {
  // A transient failure has no later user update to retrigger the
  // work once deleteMyAccount finishes, so the platform must retry.
  assert.match(cleanup, /retry:\s*true/);
  // The per-group transaction marks the group instead of deleting
  // it, so the group stays discoverable until its scoped sweep has
  // committed; the doc deletion comes after the sweep's flush.
  assert.match(cleanup, /disbandPending:\s*true/);
  assert.match(
    cleanup,
    /group\.get\('disbandPending'\) === true/,
    'a replay must finish a disband, never resurrect the group',
  );
  const sweepFlush = cleanup.indexOf('await writer.close()');
  const docDelete = cleanup.indexOf(
    "collection('group_chats').doc(groupId)",
    sweepFlush,
  );
  assert.ok(sweepFlush >= 0, 'the scoped sweep flush must exist');
  assert.ok(
    docDelete > sweepFlush,
    'group docs are deleted only after the scoped sweep commits',
  );
});

test('sweep write outcomes are collected and gate the group deletion', () => {
  // BulkWriter.close() never rejects in the Firestore client: a
  // permanently failed write rejects only its own promise. The
  // handler must collect those outcomes and fail the invocation
  // before any disbanded group doc (and its marker) is deleted.
  assert.match(cleanup, /sweepOutcomes/);
  assert.match(cleanup, /Promise\.all\(sweepOutcomes\)/);
  assert.match(cleanup, /sweep write\(s\) failed permanently/);
  assert.match(cleanup, /groupOutcomes/);
  assert.match(cleanup, /Promise\.all\(groupOutcomes\)/);
  const sweepGate = cleanup.indexOf('sweepFailures.length > 0');
  const groupDelete = cleanup.indexOf(
    "collection('group_chats').doc(groupId)",
    sweepGate,
  );
  assert.ok(sweepGate >= 0, 'the sweep failure gate must exist');
  assert.ok(
    groupDelete > sweepGate,
    'no group document may be deleted before the sweep outcomes check',
  );
});

test('group account cleanup removes every user-scoped group rate limit', () => {
  for (const action of [
    'list_conversations',
    'list_circle_messages',
    'send_circle_message',
    'create_group_chat',
    'respond_group_invite',
    'invite_group_chat',
    'list_group_messages',
    'send_group_message',
    'list_group_invites',
    'leave_group_chat',
  ]) {
    assert.match(
      cleanup,
      new RegExp(`'${action}'`),
      `group_${action} rate-limit state must be cleaned`,
    );
  }

  assert.match(cleanup, /`group_\$\{action\}_\$\{uid\}`/);
});
