import {approvedAccount} from './approved_account_fixture.mjs';
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {after, before, beforeEach, test} from 'node:test';
import {
  assertFails,
  assertSucceeds,
  initializeTestEnvironment,
} from '@firebase/rules-unit-testing';
import {
  doc,
  getDoc,
  serverTimestamp,
  setDoc,
  updateDoc,
  writeBatch,
} from 'firebase/firestore';

// Cycle 4 §4 (C4-6) adversarial rules tests: the raw material of presence
// and read state — settings, heartbeats, and receipt markers — must be
// unreachable by every client, including the data's owner and the other
// conversation participant. Only the trusted callables (Admin SDK) may
// touch these collections, and projections are the only way out.

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rules = fs.readFileSync(path.join(__dirname, '../../firestore.rules'), 'utf8');
const projectId = 'polycircle-message-state-rules-test';
let env;

async function seed() {
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    await Promise.all([
      setDoc(doc(db, 'users', 'alice'), approvedAccount('alice')),
      setDoc(doc(db, 'users', 'bob'), approvedAccount('bob')),
      setDoc(doc(db, 'conversations', 'alice_bob'), {
        conversationId: 'alice_bob',
        participantUids: ['alice', 'bob'],
        active: true,
        createdAt: new Date(Date.now() - 60_000),
        lastMessageAt: new Date(Date.now() - 30_000),
        lastMessageId: null,
      }),
      setDoc(doc(db, 'messaging_settings', 'bob'), {
        presenceSharing: 'connections',
        readReceiptsEnabled: true,
      }),
      setDoc(doc(db, 'presence_heartbeats', 'bob'), {
        lastForegroundAt: new Date(),
      }),
      setDoc(doc(db, 'conversation_receipts', 'alice_bob'), {
        conversationId: 'alice_bob',
        byRecipient: {
          bob: {
            deliveredMessageId: 'm1',
            deliveredMessageCreatedAtMs: 100,
            readMessageId: 'm1',
            readMessageCreatedAtMs: 100,
          },
        },
      }),
    ]);
  });
}

before(async () => {
  env = await initializeTestEnvironment({projectId, firestore: {rules}});
});

beforeEach(async () => {
  await env.clearFirestore();
  await seed();
});

after(async () => env.cleanup());

test('nobody can read another member\'s messaging settings — not even a connection', async () => {
  const alice = env.authenticatedContext('alice').firestore();
  await assertFails(getDoc(doc(alice, 'messaging_settings', 'bob')));
});

test('nobody can read their OWN messaging settings directly either', async () => {
  const bob = env.authenticatedContext('bob').firestore();
  await assertFails(getDoc(doc(bob, 'messaging_settings', 'bob')));
});

test('nobody can write messaging settings directly', async () => {
  const bob = env.authenticatedContext('bob').firestore();
  await assertFails(
    setDoc(doc(bob, 'messaging_settings', 'bob'), {
      presenceSharing: 'connections',
      readReceiptsEnabled: true,
    }),
  );
  await assertFails(
    updateDoc(doc(bob, 'messaging_settings', 'bob'), {
      presenceSharing: 'nobody',
    }),
  );
});

test('presence heartbeats are unreadable and unwritable by every client', async () => {
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  await assertFails(getDoc(doc(alice, 'presence_heartbeats', 'bob')));
  await assertFails(getDoc(doc(bob, 'presence_heartbeats', 'bob')));
  await assertFails(
    setDoc(doc(bob, 'presence_heartbeats', 'bob'), {
      lastForegroundAt: new Date(),
    }),
  );
});

test('receipt markers are unreadable by the sender — the §4.3 leak path stays shut', async () => {
  // Alice sent m1; Bob read it. If Alice could read this document she
  // would hold Bob's raw read state regardless of either receipts
  // setting. The rules must deny it.
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  await assertFails(getDoc(doc(alice, 'conversation_receipts', 'alice_bob')));
  await assertFails(getDoc(doc(bob, 'conversation_receipts', 'alice_bob')));
  await assertFails(
    setDoc(doc(bob, 'conversation_receipts', 'alice_bob'), {byRecipient: {}}),
  );
});

test('unauthenticated clients get nothing from any §4 collection', async () => {
  const anon = env.unauthenticatedContext().firestore();
  await assertFails(getDoc(doc(anon, 'messaging_settings', 'bob')));
  await assertFails(getDoc(doc(anon, 'presence_heartbeats', 'bob')));
  await assertFails(getDoc(doc(anon, 'conversation_receipts', 'alice_bob')));
});

test('a client can no longer write read state onto a message document', async () => {
  const alice = env.authenticatedContext('alice').firestore();
  const bob = env.authenticatedContext('bob').firestore();
  const batch = writeBatch(alice);
  const messageRef = doc(alice, 'messages', 'm-receipt-rules');
  batch.set(messageRef, {
    conversationId: 'alice_bob',
    senderUid: 'alice',
    text: 'hello',
    createdAt: serverTimestamp(),
    isDeleted: false,
    messageType: 'text',
  });
  batch.update(doc(alice, 'conversations', 'alice_bob'), {
    lastMessageAt: serverTimestamp(),
    lastMessageId: messageRef.id,
  });
  await assertSucceeds(batch.commit());

  // The old readBy update path is closed in both directions.
  await assertFails(
    updateDoc(doc(bob, 'messages', 'm-receipt-rules'), {readBy: ['alice', 'bob']}),
  );
  await assertFails(
    updateDoc(doc(alice, 'messages', 'm-receipt-rules'), {readBy: ['alice']}),
  );
});

test('a message create cannot smuggle the other participant into readBy', async () => {
  const alice = env.authenticatedContext('alice').firestore();
  const batch = writeBatch(alice);
  const messageRef = doc(alice, 'messages', 'm-smuggled-readby');
  batch.set(messageRef, {
    conversationId: 'alice_bob',
    senderUid: 'alice',
    text: 'hello',
    createdAt: serverTimestamp(),
    isDeleted: false,
    messageType: 'text',
    readBy: ['alice', 'bob'],
  });
  batch.update(doc(alice, 'conversations', 'alice_bob'), {
    lastMessageAt: serverTimestamp(),
    lastMessageId: messageRef.id,
  });
  await assertFails(batch.commit());
});
