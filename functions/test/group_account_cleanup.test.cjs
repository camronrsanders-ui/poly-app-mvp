const test = require('node:test');
const assert = require('node:assert/strict');
const {
  applyGroupAccountRemoval,
  selectGroupOwnershipSuccessor,
} = require('../lib/group_messaging_fields.js');

const ALICE = 'alice';
const BOB = 'bob';
const CAROL = 'carol';
const DAVE = 'dave';

test('ownership successor is the longest-standing member', () => {
  const successor = selectGroupOwnershipSuccessor(
    [ALICE, BOB, CAROL],
    {[ALICE]: 300, [BOB]: 100, [CAROL]: 200},
  );
  assert.equal(successor, BOB);
});

test('ownership successor is not the newest member', () => {
  const successor = selectGroupOwnershipSuccessor(
    [ALICE, BOB],
    {[ALICE]: 500, [BOB]: 900},
  );
  assert.equal(successor, ALICE);
});

test('ownership successor breaks a join-time tie by smallest uid', () => {
  const successor = selectGroupOwnershipSuccessor(
    [CAROL, BOB],
    {[CAROL]: 100, [BOB]: 100},
  );
  assert.equal(successor, BOB);
});

test('ownership successor treats a missing join entry as earliest', () => {
  // groupMemberJoinedAtMs guarantees a current member has an entry;
  // the fallback keeps the selection total if one is ever missing.
  const successor = selectGroupOwnershipSuccessor(
    [ALICE, BOB],
    {[ALICE]: 100},
  );
  assert.equal(successor, BOB);
});

test('ownership successor of an empty roster is null', () => {
  assert.equal(selectGroupOwnershipSuccessor([], {}), null);
});

test('creator deletion transfers ownership to the longest-standing remaining member', () => {
  const after = applyGroupAccountRemoval(
    [ALICE, BOB, CAROL, DAVE],
    {[ALICE]: 100, [BOB]: 400, [CAROL]: 200, [DAVE]: 300},
    ALICE,
    ALICE,
  );
  assert.deepEqual(after.memberUids, [BOB, CAROL, DAVE]);
  assert.deepEqual(after.memberJoinedAtMs, {
    [BOB]: 400,
    [CAROL]: 200,
    [DAVE]: 300,
  });
  // Carol joined at 200, before Dave (300) and Bob (400): she is the
  // longest-standing remaining member, not the newest and not the
  // first-listed.
  assert.equal(after.creatorUid, CAROL);
  assert.equal(after.active, true);
  assert.equal(after.disband, false);
});

test('creator deletion as sole member disbands the group', () => {
  const after = applyGroupAccountRemoval(
    [ALICE],
    {[ALICE]: 100},
    ALICE,
    ALICE,
  );
  assert.deepEqual(after.memberUids, []);
  assert.deepEqual(after.memberJoinedAtMs, {});
  assert.equal(after.active, false);
  assert.equal(after.disband, true);
});

test('ordinary member deletion keeps the creator and the group', () => {
  const after = applyGroupAccountRemoval(
    [ALICE, BOB, CAROL],
    {[ALICE]: 100, [BOB]: 200, [CAROL]: 300},
    ALICE,
    BOB,
  );
  assert.deepEqual(after.memberUids, [ALICE, CAROL]);
  assert.deepEqual(after.memberJoinedAtMs, {[ALICE]: 100, [CAROL]: 300});
  assert.equal(after.creatorUid, ALICE);
  assert.equal(after.active, true);
  assert.equal(after.disband, false);
});

test('last member deletion closes a group whose creator already left', () => {
  const after = applyGroupAccountRemoval(
    [BOB],
    {[BOB]: 200},
    ALICE,
    BOB,
  );
  assert.deepEqual(after.memberUids, []);
  assert.equal(after.creatorUid, ALICE);
  assert.equal(after.active, false);
  // Not a disband: the group was the (absent) creator's, and the
  // last-member-out close mirrors applyLeaveGroup. The group doc
  // stays, inactive and memberless.
  assert.equal(after.disband, false);
});

test('creator who already left still transfers ownership on deletion', () => {
  const after = applyGroupAccountRemoval(
    [BOB, CAROL],
    {[BOB]: 300, [CAROL]: 150},
    ALICE,
    ALICE,
  );
  assert.deepEqual(after.memberUids, [BOB, CAROL]);
  assert.equal(after.creatorUid, CAROL);
  assert.equal(after.active, true);
  assert.equal(after.disband, false);
});

test('creator deletion with no roster left behind disbands even if not a member', () => {
  const after = applyGroupAccountRemoval([], {}, ALICE, ALICE);
  assert.deepEqual(after.memberUids, []);
  assert.equal(after.active, false);
  assert.equal(after.disband, true);
});
