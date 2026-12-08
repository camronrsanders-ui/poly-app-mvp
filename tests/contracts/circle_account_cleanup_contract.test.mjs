import fs from 'node:fs';
import path from 'node:path';
import {test} from 'node:test';
import assert from 'node:assert/strict';

const root = path.resolve(import.meta.dirname, '../..');
const cleanup = fs.readFileSync(
  path.join(root, 'functions/src/circle_account_cleanup.ts'),
  'utf8',
);
const entry = fs.readFileSync(
  path.join(root, 'functions/src/entry.ts'),
  'utf8',
);

test('Circle account cleanup is exported and tied to deletion-pending state', () => {
  assert.match(entry, /cleanupCircleDataForDeletingAccount/);
  assert.match(cleanup, /onDocumentUpdated/);
  assert.match(cleanup, /document:\s*'users\/\{uid\}'/);
  assert.match(cleanup, /accountStatus'\) === 'paused'/);
  assert.match(cleanup, /deletionRequestedAt'\) != null/);
});

test('Circle account cleanup covers ownership, membership and invitations', () => {
  for (const collection of [
    'circles',
    'circle_memberships',
    'circle_invites',
  ]) {
    assert.match(
      cleanup,
      new RegExp(`collection\\('${collection}'\\)`),
      `${collection} must participate in account deletion cleanup`,
    );
  }

  assert.match(cleanup, /where\('ownerUid',\s*'==',\s*uid\)/);
  assert.match(cleanup, /where\('uid',\s*'==',\s*uid\)/);
  assert.match(cleanup, /where\('inviteeUid',\s*'==',\s*uid\)/);
  assert.match(cleanup, /where\('inviterUid',\s*'==',\s*uid\)/);
  assert.match(cleanup, /FieldValue\.increment\(-1\)/);
});

test('active non-owner membership deletion and count adjustment are atomic', () => {
  assert.match(cleanup, /runTransaction/);
  assert.match(cleanup, /transaction\.get\(membershipRef\)/);
  assert.match(cleanup, /transaction\.delete\(membershipRef\)/);
  assert.match(cleanup, /transaction\.update\(circleRef/);
  assert.match(cleanup, /atomicallyRemovedMembershipPaths/);

  assert.doesNotMatch(
    cleanup,
    /writer\.update\([\s\S]*memberCount:\s*FieldValue\.increment\(-1\)/,
    'memberCount must not be decremented separately from membership deletion',
  );
});

test('Circle account cleanup removes every user-scoped Circle rate limit', () => {
  for (const action of ['create', 'invite', 'respond', 'leave', 'list']) {
    assert.match(
      cleanup,
      new RegExp(`'${action}'`),
      `circle_${action} rate-limit state must be cleaned`,
    );
  }

  assert.match(cleanup, /`circle_\$\{action\}_\$\{uid\}`/);
});

test('Circle sweep is two-phase, gated on write outcomes, and the trigger retries failed events', () => {
  // A transient failure has no later user update to retrigger the
  // work once deleteMyAccount finishes, so the platform must retry.
  assert.match(cleanup, /retry:\s*true/);
  // BulkWriter.close() never rejects in the Firestore client: a
  // permanently failed write rejects only its own promise. The
  // handler must collect those outcomes and fail the invocation
  // before any owned Circle document (the rediscovery anchor for
  // the Circle-scoped sweep) is deleted.
  assert.match(cleanup, /sweepOutcomes/);
  assert.match(cleanup, /Promise\.all\(sweepOutcomes\)/);
  assert.match(cleanup, /sweep write\(s\) failed permanently/);
  assert.match(cleanup, /metadataOutcomes/);
  assert.match(cleanup, /Promise\.all\(metadataOutcomes\)/);
  assert.match(cleanup, /conversation metadata/);
  assert.match(cleanup, /deletion\(s\) failed permanently/);
  assert.match(cleanup, /finalOutcomes/);
  assert.match(cleanup, /Promise\.all\(finalOutcomes\)/);
  const sweepGate = cleanup.indexOf('sweepFailures.length > 0');
  const metadataDelete = cleanup.indexOf(
    "collection('circle_conversations').doc(",
    sweepGate,
  );
  const metadataGate = cleanup.indexOf(
    'metadataFailures.length > 0',
    sweepGate,
  );
  const circleDelete = cleanup.indexOf(
    "collection('circles').doc(",
    metadataGate,
  );
  assert.ok(sweepGate >= 0, 'the sweep failure gate must exist');
  assert.ok(
    metadataDelete > sweepGate,
    'no Circle metadata may be deleted before the sweep outcomes check',
  );
  assert.ok(
    metadataGate > metadataDelete,
    'the metadata outcomes check must follow the metadata deletions',
  );
  assert.ok(
    circleDelete > metadataGate,
    'no Circle document may be deleted before the metadata outcomes check',
  );
});
