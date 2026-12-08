import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  after,
  before,
  beforeEach,
  test,
} from 'node:test';

import {
  assertFails,
  initializeTestEnvironment,
} from '@firebase/rules-unit-testing';

import {
  collection,
  doc,
  getDoc,
  getDocs,
  setDoc,
} from 'firebase/firestore';

const __dirname = path.dirname(
  fileURLToPath(import.meta.url),
);

const rules = fs.readFileSync(
  path.join(
    __dirname,
    '../../firestore.rules',
  ),
  'utf8',
);

const projectId =
  'polycircle-group-messaging-test';

let env;

before(async () => {
  env = await initializeTestEnvironment({
    projectId,
    firestore: {rules},
  });
});

beforeEach(async () => {
  await env.clearFirestore();
});

after(async () => {
  await env.cleanup();
});

const collections = [
  'group_messages',
  'circle_conversations',
  'group_chats',
  'group_chat_invites',
];

test(
  'group messaging collections are not readable by signed-in clients',
  async () => {
    await env.withSecurityRulesDisabled(
      async (context) => {
        const db = context.firestore();

        for (const name of collections) {
          await setDoc(
            doc(db, name, 'doc-1'),
            {seeded: true},
          );
        }
      },
    );

    const alice = env
      .authenticatedContext('alice')
      .firestore();

    for (const name of collections) {
      await assertFails(
        getDoc(doc(alice, name, 'doc-1')),
      );
      await assertFails(
        getDocs(collection(alice, name)),
      );
    }
  },
);

test(
  'group messaging collections are not writable by signed-in clients',
  async () => {
    const alice = env
      .authenticatedContext('alice')
      .firestore();

    for (const name of collections) {
      await assertFails(
        setDoc(
          doc(alice, name, 'doc-1'),
          {senderUid: 'alice', text: 'hello'},
        ),
      );
    }
  },
);

test(
  'group messaging collections are closed to signed-out clients too',
  async () => {
    const anon = env
      .unauthenticatedContext()
      .firestore();

    for (const name of collections) {
      await assertFails(
        getDoc(doc(anon, name, 'doc-1')),
      );
      await assertFails(
        setDoc(
          doc(anon, name, 'doc-1'),
          {seeded: true},
        ),
      );
    }
  },
);

test(
  'the denied reads above are not vacuous: the documents exist',
  async () => {
    await env.withSecurityRulesDisabled(
      async (context) => {
        const db = context.firestore();

        await setDoc(
          doc(db, 'group_messages', 'doc-1'),
          {seeded: true},
        );

        const snap = await getDoc(
          doc(db, 'group_messages', 'doc-1'),
        );
        if (!snap.exists() || snap.data().seeded !== true) {
          throw new Error('Seed document missing; denial tests are vacuous.');
        }
      },
    );
  },
);
