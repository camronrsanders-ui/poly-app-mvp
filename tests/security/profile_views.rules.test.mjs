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
  setDoc,
  updateDoc,
} from 'firebase/firestore';

// Who-viewed-your-planet (checklist P10) adversarial rules tests: the
// raw material of the feature — the views-sharing setting and the view
// records themselves — must be unreachable by every client, including
// the record's owner and its viewer. Only the trusted callables
// (Admin SDK) may touch these collections, and the gated projections
// in listMyProfileViewers are the only way out. A client that could
// read profile_views directly would hold exact view timestamps and
// the identities of viewers who never opted in — the two things the
// feature's ruling exists to prevent.

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rules = fs.readFileSync(path.join(__dirname, '../../firestore.rules'), 'utf8');
const projectId = 'polycircle-profile-views-rules-test';
let env;

async function seed() {
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    await Promise.all([
      setDoc(doc(db, 'users', 'alice'), approvedAccount('alice')),
      setDoc(doc(db, 'users', 'bob'), approvedAccount('bob')),
      setDoc(doc(db, 'profile_view_settings', 'bob'), {
        viewsSharingEnabled: true,
      }),
      setDoc(doc(db, 'profile_views', 'bob_alice'), {
        ownerUid: 'bob',
        viewerUid: 'alice',
        lastViewedAt: new Date(),
        firstViewedAt: new Date(),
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

test('nobody can read another member\'s view settings', async () => {
  const alice = env.authenticatedContext('alice').firestore();
  await assertFails(getDoc(doc(alice, 'profile_view_settings', 'bob')));
});

test('nobody can read their OWN view settings directly either', async () => {
  const bob = env.authenticatedContext('bob').firestore();
  await assertFails(getDoc(doc(bob, 'profile_view_settings', 'bob')));
});

test('nobody can write view settings directly', async () => {
  const bob = env.authenticatedContext('bob').firestore();
  await assertFails(
    setDoc(doc(bob, 'profile_view_settings', 'bob'), {
      viewsSharingEnabled: false,
    }),
  );
  await assertFails(
    updateDoc(doc(bob, 'profile_view_settings', 'bob'), {
      viewsSharingEnabled: true,
    }),
  );
});

test('the owner cannot read the raw record of who viewed them', async () => {
  // Bob is the record's owner: the projected list is his only path.
  // The raw document would hand him the exact timestamp, which the
  // feature never shows anyone.
  const bob = env.authenticatedContext('bob').firestore();
  await assertFails(getDoc(doc(bob, 'profile_views', 'bob_alice')));
});

test('the viewer cannot read or erase the record of their own view', async () => {
  // Alice is the record's viewer: she cannot audit or scrub the raw
  // record directly — turning her setting off hides her through the
  // projection instead, which is the sanctioned path.
  const alice = env.authenticatedContext('alice').firestore();
  await assertFails(getDoc(doc(alice, 'profile_views', 'bob_alice')));
  await assertFails(
    setDoc(doc(alice, 'profile_views', 'bob_alice'), {
      ownerUid: 'bob',
      viewerUid: 'alice',
      lastViewedAt: new Date(),
    }),
  );
});

test('nobody can forge a view record directly', async () => {
  const alice = env.authenticatedContext('alice').firestore();
  await assertFails(
    setDoc(doc(alice, 'profile_views', 'alice_bob'), {
      ownerUid: 'alice',
      viewerUid: 'bob',
      lastViewedAt: new Date(),
    }),
  );
});

test('unauthenticated clients get nothing from either P10 collection', async () => {
  const anon = env.unauthenticatedContext().firestore();
  await assertFails(getDoc(doc(anon, 'profile_view_settings', 'bob')));
  await assertFails(getDoc(doc(anon, 'profile_views', 'bob_alice')));
});

test('the harness itself is alive: an unrelated permitted read succeeds', async () => {
  // Guards against a broken harness making every assertFails pass
  // vacuously: alice can still read her own user document under the
  // ordinary rules.
  const alice = env.authenticatedContext('alice').firestore();
  await assertSucceeds(getDoc(doc(alice, 'users', 'alice')));
});
