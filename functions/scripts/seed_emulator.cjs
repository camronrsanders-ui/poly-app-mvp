const {initializeApp} = require('firebase-admin/app');
const {getAuth} = require('firebase-admin/auth');
const {FieldValue, Timestamp, getFirestore} = require('firebase-admin/firestore');
const {getStorage} = require('firebase-admin/storage');
const {readFile} = require('node:fs/promises');
const path = require('node:path');
const {profileMediaBucketNames} = require('./profile_media_buckets.cjs');

const nativeFirebaseProjectIds = new Set([
  'poly-circle-j5v6dy',
  'polycircle-staging-82204f',
]);

function isLoopbackEmulatorHost(value) {
  if (typeof value !== 'string') return false;
  return /^(?:127\.0\.0\.1|localhost|\[?::1\]?):\d+$/.test(value.trim());
}

function requireEmulatorEnvironment() {
  const firestoreHost = process.env.FIRESTORE_EMULATOR_HOST;
  const authHost = process.env.FIREBASE_AUTH_EMULATOR_HOST;
  const storageHost = process.env.FIREBASE_STORAGE_EMULATOR_HOST;
  if (!firestoreHost || !authHost) {
    throw new Error(
      'Refusing to seed: FIRESTORE_EMULATOR_HOST and FIREBASE_AUTH_EMULATOR_HOST must both be set.',
    );
  }
  if (!storageHost) {
    throw new Error(
      'Refusing to seed profile photos: FIREBASE_STORAGE_EMULATOR_HOST must be set.',
    );
  }
  if (
    !isLoopbackEmulatorHost(firestoreHost)
    || !isLoopbackEmulatorHost(authHost)
    || !isLoopbackEmulatorHost(storageHost)
  ) {
    throw new Error(
      'Refusing to seed: emulator hosts must be loopback addresses (127.0.0.1, localhost, or ::1).',
    );
  }

  let firebaseConfig = {};
  try {
    firebaseConfig = process.env.FIREBASE_CONFIG
      ? JSON.parse(process.env.FIREBASE_CONFIG)
      : {};
  } catch (_) {
    // A malformed config should never make the production guard less strict.
  }
  const projectId = process.env.GCLOUD_PROJECT
    || process.env.GOOGLE_CLOUD_PROJECT
    || firebaseConfig.projectId
    || '';

  const demoProject = projectId.startsWith('demo-');
  const explicitlyApprovedNativeProject = nativeFirebaseProjectIds.has(projectId)
    && process.env.POLYCIRCLE_ALLOW_REAL_PROJECT_EMULATOR === 'true';
  if (!demoProject && !explicitlyApprovedNativeProject) {
    throw new Error(
      `Refusing to seed project "${projectId || '[unknown]'}". Use a demo-* project, or use the guarded Polycircle local runner for an approved native project.`,
    );
  }
  return projectId;
}

const projectId = requireEmulatorEnvironment();
initializeApp({projectId});

const auth = getAuth();
const db = getFirestore();
const storage = getStorage();
const password = 'LocalOnly123!';
const allowedDiscoverFixtureCounts = new Set([2, 5, 10, 15, 45]);
const allowedDiscoverFixtureRadii = new Set([5, 10, 20, 30, 50, 100]);

function readDiscoverFixtureCount() {
  // Default 15: the founder's local rig starts with the full demo cast
  // (Alex, Riley, and the 13 cast members below) so Discover and My Circle
  // look like a living app on first open. CI pins 2 explicitly for the
  // acceptance journeys, so the default only shapes local visual testing.
  const raw = process.env.POLYCIRCLE_DISCOVER_FIXTURE_COUNT ?? '15';
  const count = Number(raw);
  if (!Number.isInteger(count) || !allowedDiscoverFixtureCounts.has(count)) {
    throw new Error(
      `POLYCIRCLE_DISCOVER_FIXTURE_COUNT must be one of 2, 5, 10, 15, or 45; received "${raw}".`,
    );
  }
  return count;
}

function readDiscoverFixtureRadius() {
  const raw = process.env.POLYCIRCLE_DISCOVER_FIXTURE_RADIUS ?? '20';
  const radius = Number(raw);
  if (!Number.isInteger(radius) || !allowedDiscoverFixtureRadii.has(radius)) {
    throw new Error(
      `POLYCIRCLE_DISCOVER_FIXTURE_RADIUS must be 5, 10, 20, 30, 50, or 100; received "${raw}".`,
    );
  }
  return radius;
}

const discoverFixtureCount = readDiscoverFixtureCount();
const discoverFixtureRadius = readDiscoverFixtureRadius();
const discoverPortraitDirectory = path.join(
  __dirname,
  '..',
  'fixtures',
  'discover_portraits',
);
// Fictional point in the North Atlantic, used only by guarded local emulators.
// No real member or founder coordinates belong in fixture data.
const localDiscoverOrigin = {latitude: 12.3456, longitude: -45.6789};
const discoverFixtureDistancesMiles = [
  2, 7, 15, 3, 18, 9, 4, 12, 6, 19, 11, 5, 14, 8, 17,
  1, 6, 14, 27, 58, 3.5, 8, 19, 38, 78, 4.5, 11, 23, 48, 92,
  2.5, 7.5, 16, 30, 62, 4, 10, 21, 42, 82, 5, 13, 26, 50, 95,
];

const people = [
  {
    uid: 'local-cam',
    email: 'cam@local.polycircle.test',
    displayName: 'Cam',
    age: 29,
    city: 'Boston',
    region: 'MA',
    headline: 'Building an honest, connected circle',
    bio: 'Local emulator account for testing the Polycircle owner experience.',
    genderIdentity: 'Man',
    pronouns: 'he/him',
    orientation: 'Gay',
    relationshipStructure: 'Polyamorous',
    relationshipStatus: 'Open to connections',
    partnered: false,
    openToConnections: true,
    intentionTags: ['Dating', 'Friendship'],
    interests: ['Travel', 'Food', 'Community'],
    lookingForNote: 'Open communication and genuine connection.',
  },
  {
    uid: 'local-alex',
    email: 'alex@local.polycircle.test',
    displayName: 'Alex',
    age: 31,
    city: 'Cambridge',
    region: 'MA',
    headline: 'Good conversation, good boundaries',
    bio: 'A seeded Discover profile for local testing.',
    genderIdentity: 'Nonbinary',
    pronouns: 'they/them',
    orientation: 'Queer',
    relationshipStructure: 'Relationship anarchy',
    relationshipStatus: 'Dating',
    partnered: true,
    openToConnections: true,
    intentionTags: ['Dating', 'Friendship'],
    interests: ['Art', 'Cooking', 'Live music'],
    lookingForNote: 'Kind people who communicate clearly.',
  },
  {
    uid: 'local-riley',
    email: 'riley@local.polycircle.test',
    displayName: 'Riley',
    age: 27,
    city: 'Somerville',
    region: 'MA',
    headline: 'Friends first, chemistry welcome',
    bio: 'A second seeded Discover profile for Pass and filtering tests.',
    genderIdentity: 'Woman',
    pronouns: 'she/her',
    orientation: 'Bisexual',
    relationshipStructure: 'Open relationship',
    relationshipStatus: 'Partnered',
    partnered: true,
    openToConnections: true,
    intentionTags: ['Friendship', 'Dating'],
    interests: ['Kickball', 'Movies', 'Coffee'],
    lookingForNote: 'Community, friendship, and respectful dating.',
  },
  {
    uid: 'local-jordan',
    email: 'jordan@local.polycircle.test',
    displayName: 'Jordan',
    age: 33,
    city: 'Medford',
    region: 'MA',
    headline: 'Existing connection for messaging tests',
    bio: 'A seeded matched profile with an active conversation.',
    genderIdentity: 'Man',
    pronouns: 'he/him',
    orientation: 'Queer',
    relationshipStructure: 'Polyamorous',
    relationshipStatus: 'Partnered',
    partnered: true,
    openToConnections: false,
    intentionTags: ['Friendship'],
    interests: ['Games', 'Photography', 'Travel'],
    lookingForNote: 'Already connected in this local fixture.',
  },
  {
    uid: 'local-moderator',
    email: 'moderator@local.polycircle.test',
    displayName: 'Local Moderator',
    age: 30,
    city: 'Boston',
    region: 'MA',
    headline: 'Local moderation QA only',
    bio: 'Hidden emulator-only staff fixture for trusted moderation testing.',
    genderIdentity: '',
    pronouns: '',
    orientation: '',
    relationshipStructure: '',
    relationshipStatus: '',
    partnered: false,
    openToConnections: false,
    intentionTags: [],
    interests: [],
    lookingForNote: '',
    profileVisibility: 'hidden',
    authClaims: {moderator: true},
  },
];

// These people exist only inside the guarded emulator seed. They are never
// referenced by production code and allow realistic Orbit density checks
// without weakening profile, discovery, or protected-media behavior.
// The demo cast: the first 13 Discover stress slots are fully written
// people — real names, ages, bios, and a real portrait photograph each
// (see fixtures/discover_portraits/README.md for photo sources). They are
// fictional local fixtures, seeded only inside the guarded emulator, and
// they carry the app's representation standard into the local rig: Black,
// Latino, Asian, and white members in genuine proportion, never tokens.
// Slots 14+ remain lightweight stress profiles for density testing.
const discoverCastDetails = [
  {displayName: 'Marcus', age: 34, city: 'Boston', region: 'MA', genderIdentity: 'Man', pronouns: 'he/him', orientation: 'Gay', relationshipStructure: 'Polyamorous', relationshipStatus: 'Partnered', partnered: true, headline: 'Good food, honest talk, room for everybody', bio: 'Kitchen-table person. I host Sunday dinners that run long, mentor two engineering students, and believe a polycule runs on clear words and full plates.', interests: ['Cooking', 'Live music', 'Community'], intentionTags: ['Dating', 'Friendship'], lookingForNote: 'People who say what they mean and feed their friends.', portraitFile: 'cast-01.jpg'},
  {displayName: 'Deja', age: 29, city: 'Somerville', region: 'MA', genderIdentity: 'Woman', pronouns: 'she/her', orientation: 'Bisexual', relationshipStructure: 'Solo poly', relationshipStatus: 'Dating', partnered: false, headline: 'Plant mom, brunch enthusiast, direct communicator', bio: 'Dance teacher by weeknight, community-garden devotee by weekend. I date on my own terms and I am upfront about all of them.', interests: ['Dance', 'Gardens', 'Film'], intentionTags: ['Dating', 'Friendship'], lookingForNote: 'Kind, curious people who text back and mean it.', portraitFile: 'cast-02.jpg'},
  {displayName: 'Terrence', age: 38, city: 'Cambridge', region: 'MA', genderIdentity: 'Man', pronouns: 'he/him', orientation: 'Queer', relationshipStructure: 'Non-hierarchical poly', relationshipStatus: 'Partnered', partnered: true, headline: 'Vinyl, chess, and conversations that go somewhere', bio: 'Librarian, record collector, decent chess player. Two long-term partners, a lot of love, and a standing Friday game night.', interests: ['Jazz', 'Books', 'Cooking'], intentionTags: ['Friendship', 'Dating'], lookingForNote: 'Unhurried connection with people who read the group chat.', portraitFile: 'cast-03.jpg'},
  {displayName: 'Amara', age: 31, city: 'Jamaica Plain', region: 'MA', genderIdentity: 'Woman', pronouns: 'she/her', orientation: 'Pansexual', relationshipStructure: 'Polyamorous', relationshipStatus: 'Open to connections', partnered: false, headline: 'Golden-hour photographer chasing light and good people', bio: 'I shoot portraits around the city at dusk and collect people the way I collect light — carefully, and for keeps. New to poly, learning out loud.', interests: ['Photography', 'Travel', 'Poetry'], intentionTags: ['Dating', 'Community'], lookingForNote: 'Patient, warm people who like being seen clearly.', portraitFile: 'cast-04.jpg'},
  {displayName: 'Kwame', age: 33, city: 'Boston', region: 'MA', genderIdentity: 'Man', pronouns: 'he/him', orientation: 'Gay', relationshipStructure: 'Open relationship', relationshipStatus: 'Partnered', partnered: true, headline: 'Runner, strategist, softie at game night', bio: 'Marathon training at dawn, board-game strategy by night. Partnered eight years; we are open, honest, and very calendar-driven.', interests: ['Running', 'Games', 'Architecture'], intentionTags: ['Friendship', 'Dating'], lookingForNote: 'Friends first — and people who respect a shared calendar.', portraitFile: 'cast-05.jpg'},
  {displayName: 'Diego', age: 32, city: 'Somerville', region: 'MA', genderIdentity: 'Man', pronouns: 'he/him', orientation: 'Gay', relationshipStructure: 'Polyamorous', relationshipStatus: 'Dating', partnered: true, headline: 'Smiles first, salsa second, communication always', bio: 'Born in San Juan, raised on Boston winters. I teach beginner salsa on Thursdays and believe most problems shrink after a good meal and a straight answer.', interests: ['Dance', 'Cooking', 'Live music'], intentionTags: ['Dating', 'Community'], lookingForNote: 'Joyful people who are honest about their capacity.', portraitFile: 'cast-06.jpg'},
  {displayName: 'Lucía', age: 30, city: 'Cambridge', region: 'MA', genderIdentity: 'Woman', pronouns: 'she/her', orientation: 'Bisexual', relationshipStructure: 'Relationship anarchy', relationshipStatus: 'Open to connections', partnered: false, headline: 'Big laugh, bigger heart, clear about what she wants', bio: 'Stand-up open mics, abuela-approved empanadas, and relationships that get to define themselves. I will always tell you where you stand with me.', interests: ['Comedy', 'Food', 'Travel'], intentionTags: ['Dating', 'Friendship'], lookingForNote: 'People who laugh easily and label nothing before its time.', portraitFile: 'cast-07.jpg'},
  {displayName: 'Rafael', age: 36, city: 'Boston', region: 'MA', genderIdentity: 'Man', pronouns: 'he/him', orientation: 'Queer', relationshipStructure: 'Solo poly', relationshipStatus: 'Dating', partnered: false, headline: "If I'm laughing, I'm interested", bio: 'Theater kid grown into a set designer. Solo poly, close to my people, and happiest building something — a show, a meal, a connection — with my hands.', interests: ['Theater', 'Comedy', 'Hiking'], intentionTags: ['Dating', 'Friendship'], lookingForNote: 'Playful, self-aware people with their own full lives.', portraitFile: 'cast-08.jpg'},
  {displayName: 'Carmen', age: 35, city: 'Jamaica Plain', region: 'MA', genderIdentity: 'Woman', pronouns: 'she/her', orientation: 'Bisexual', relationshipStructure: 'Open relationship', relationshipStatus: 'Partnered', partnered: true, headline: 'Warm, grounded, and always planning the next gathering', bio: 'Social worker, mutual-aid volunteer, and the friend who remembers everyone\u2019s milestones. Partnered a decade; our door and our table are open.', interests: ['Volunteering', 'Cooking', 'Music'], intentionTags: ['Community', 'Friendship'], lookingForNote: 'Community-minded people who show up for each other.', portraitFile: 'cast-09.jpg'},
  {displayName: 'Mateo', age: 28, city: 'Medford', region: 'MA', genderIdentity: 'Man', pronouns: 'he/him', orientation: 'Bisexual', relationshipStructure: 'Exploring', relationshipStatus: 'Open to connections', partnered: false, headline: "Quiet at first, all-in once the conversation's real", bio: 'Film projectionist and bouldering regular. New to non-monogamy and reading everything — ask me what I have learned so far.', interests: ['Film', 'Coffee', 'Climbing'], intentionTags: ['Friendship', 'Dating'], lookingForNote: 'Patient people who enjoy a slow start.', portraitFile: 'cast-10.jpg'},
  {displayName: 'Mei', age: 30, city: 'Cambridge', region: 'MA', genderIdentity: 'Nonbinary', pronouns: 'they/them', orientation: 'Queer', relationshipStructure: 'Solo poly', relationshipStatus: 'Dating', partnered: false, headline: 'Ceramics, night markets, and unhurried connection', bio: 'Potter and night-market wanderer. I keep my own studio, my own schedule, and my word. Looking for people who find independence attractive.', interests: ['Ceramics', 'Podcasts', 'Nature'], intentionTags: ['Dating', 'Friendship'], lookingForNote: 'Gentle, direct people who savor the slow build.', portraitFile: 'cast-11.jpg'},
  {displayName: 'Kenji', age: 27, city: 'Somerville', region: 'MA', genderIdentity: 'Man', pronouns: 'he/him', orientation: 'Gay', relationshipStructure: 'Polyamorous', relationshipStatus: 'Open to connections', partnered: true, headline: 'Design nerd, noodle enthusiast, earnest texter', bio: 'Product designer who judges ramen shops professionally (unpaid, unasked). One partner, a metamour I adore, and room for the right person.', interests: ['Design', 'Food', 'Gaming'], intentionTags: ['Dating', 'Community'], lookingForNote: 'Thoughtful people who communicate early and often.', portraitFile: 'cast-12.jpg'},
  {displayName: 'Owen', age: 34, city: 'Boston', region: 'MA', genderIdentity: 'Man', pronouns: 'he/him', orientation: 'Bisexual', relationshipStructure: 'Open relationship', relationshipStatus: 'Partnered', partnered: true, headline: 'Spreadsheet brain, campfire heart', bio: 'Architect who plans group trips like military campaigns and then naps through half of them. Partnered, open, and big on follow-through.', interests: ['Architecture', 'Coffee', 'Jazz'], intentionTags: ['Friendship', 'Dating'], lookingForNote: 'Dependable, playful people who keep their promises.', portraitFile: 'cast-13.jpg'},
];

// Portrait files for the people who predate the cast list. Kept out of the
// person objects on purpose: seedPerson writes person objects into the
// production profile schema, and fixture bookkeeping must never leak into
// a profile document.
const fixturePortraitFiles = {
  'local-alex': 'cast-alex.jpg',
  'local-riley': 'cast-riley.jpg',
  'local-jordan': 'cast-jordan.jpg',
};

const discoverStressDetails = [
  ['Remy', 34, 'Watertown', 'MA', 'they/them', 'Solo poly', 'Making space for care and good questions', ['Poetry', 'Hiking', 'Food']],
  ['Noa', 30, 'Arlington', 'MA', 'she/her', 'Polyamorous', 'A little wonder goes a long way', ['Science', 'Dance', 'Travel']],
  ['Mika', 37, 'Boston', 'MA', 'he/him', 'Open relationship', 'Thoughtful plans and spontaneous detours', ['Music', 'Running', 'Cooking']],
  ['Lane', 28, 'Somerville', 'MA', 'they/she', 'Relationship anarchy', 'Here for sincerity and shared delight', ['Theater', 'Books', 'Coffee']],
  ['Kit', 33, 'Cambridge', 'MA', 'they/he', 'Non-hierarchical poly', 'Learning, laughing, and showing up', ['Design', 'Games', 'Community']],
  ['Jamie', 31, 'Medford', 'MA', 'she/her', 'Exploring', 'Kind company for everyday adventures', ['Cycling', 'Film', 'Gardens']],
  ['Ari', 35, 'Brookline', 'MA', 'he/they', 'Polyamorous', 'Clear communication and curious weekends', ['Art', 'Travel', 'Food']],
  ['Robin', 29, 'Boston', 'MA', 'they/them', 'Solo poly', 'Warm conversation and room to grow', ['Books', 'Yoga', 'Podcasts']],
  ['Marin', 36, 'Quincy', 'MA', 'she/they', 'Open relationship', 'Community care with a playful streak', ['Volunteering', 'Music', 'Cooking']],
  ['Shiloh', 32, 'Cambridge', 'MA', 'he/him', 'Relationship anarchy', 'Slow mornings and bright ideas', ['Coffee', 'Architecture', 'Running']],
  ['Emery', 27, 'Somerville', 'MA', 'they/she', 'Exploring', 'Friendship, chemistry, and honest pacing', ['Dance', 'Film', 'Climbing']],
  ['Finley', 39, 'Newton', 'MA', 'they/them', 'Polyamorous', 'Grounded connection and joyful curiosity', ['Gardening', 'Jazz', 'Travel']],
  ['Cameron', 30, 'Malden', 'MA', 'he/they', 'Solo poly', 'Making meaningful room for one another', ['Gaming', 'Community', 'Art']],
  ['Dakota', 34, 'Boston', 'MA', 'she/her', 'Open relationship', 'Good food and direct communication', ['Cooking', 'Museums', 'Cycling']],
  ['Charlie', 28, 'Arlington', 'MA', 'they/them', 'Relationship anarchy', 'Delightfully earnest about connection', ['Poetry', 'Nature', 'Theater']],
  ['Frankie', 37, 'Watertown', 'MA', 'she/they', 'Non-hierarchical poly', 'Seeking warmth without shortcuts', ['Books', 'Food', 'Design']],
  ['Kai', 31, 'Cambridge', 'MA', 'he/him', 'Polyamorous', 'Care, humor, and the occasional road trip', ['Travel', 'Comedy', 'Music']],
  ['Sam', 33, 'Medford', 'MA', 'they/he', 'Solo poly', 'Independent lives, intentional connection', ['Photography', 'Running', 'Games']],
  ['Micah', 29, 'Boston', 'MA', 'they/them', 'Exploring', 'Curiosity with clear boundaries', ['Science', 'Coffee', 'Film']],
  ['Lennon', 35, 'Brookline', 'MA', 'she/her', 'Open relationship', 'Creative days and honest nights', ['Ceramics', 'Dance', 'Gardens']],
  ['Tatum', 32, 'Somerville', 'MA', 'they/she', 'Relationship anarchy', 'Building trust one conversation at a time', ['Community', 'Books', 'Hiking']],
  ['River', 38, 'Quincy', 'MA', 'he/they', 'Polyamorous', 'Playful spirit, practical communicator', ['Cooking', 'Music', 'Travel']],
  ['Casey', 27, 'Boston', 'MA', 'they/them', 'Solo poly', 'Friendship is a wonderful beginning', ['Art', 'Cycling', 'Movies']],
  ['Bailey', 36, 'Newton', 'MA', 'she/they', 'Non-hierarchical poly', 'Present, curious, and community-minded', ['Volunteering', 'Gardening', 'Jazz']],
  ['Hayden', 30, 'Cambridge', 'MA', 'he/him', 'Open relationship', 'Coffee walks and thoughtful follow-through', ['Coffee', 'Architecture', 'Podcasts']],
  ['Arden', 34, 'Malden', 'MA', 'they/she', 'Relationship anarchy', 'Tenderness, candor, and room to roam', ['Poetry', 'Travel', 'Nature']],
  ['Blake', 28, 'Medford', 'MA', 'he/they', 'Exploring', 'Making friends and seeing what unfolds', ['Games', 'Film', 'Food']],
  ['Wren', 31, 'Boston', 'MA', 'they/them', 'Solo poly', 'Here for people who mean what they say', ['Books', 'Music', 'Community']],
  ['Sydney', 37, 'Arlington', 'MA', 'she/her', 'Polyamorous', 'Big-hearted, well-boundaried, and curious', ['Dance', 'Cooking', 'Museums']],
  ['Rory', 33, 'Watertown', 'MA', 'they/he', 'Open relationship', 'Good questions and unhurried connection', ['Hiking', 'Photography', 'Coffee']],
];

const discoverCastPeople = discoverCastDetails.map((details, index) => {
  const ordinal = String(index + 1).padStart(2, '0');
  const {portraitFile, ...person} = details;
  fixturePortraitFiles[`local-discover-${ordinal}`] = portraitFile;
  return {
    uid: `local-discover-${ordinal}`,
    email: `discover-${ordinal}@local.polycircle.test`,
    openToConnections: true,
    ...person,
  };
});

const discoverStressPeople = [
  ...discoverCastPeople,
  ...discoverStressDetails.map((details, index) => {
    const [displayName, age, city, region, pronouns, relationshipStructure, headline, interests] = details;
    const ordinal = String(index + discoverCastPeople.length + 1).padStart(2, '0');
    return {
      uid: `local-discover-${ordinal}`,
      email: `discover-${ordinal}@local.polycircle.test`,
      displayName,
      age,
      city,
      region,
      headline,
      bio: 'Emulator-only Orbit stress profile for local visual testing.',
      genderIdentity: 'Self-described',
      pronouns,
      orientation: 'Queer',
      relationshipStructure,
      relationshipStatus: 'Open to connections',
      partnered: index % 3 !== 0,
      openToConnections: true,
      intentionTags: index % 2 === 0 ? ['Friendship', 'Dating'] : ['Community', 'Dating'],
      interests,
      lookingForNote: 'Intentional connection with room for people to be themselves.',
    };
  }),
];

const baselineDiscoverPeople = people.filter(
  (person) => person.uid === 'local-alex' || person.uid === 'local-riley',
);
const allDiscoverPeople = [...baselineDiscoverPeople, ...discoverStressPeople];
const selectedStressPeople = discoverStressPeople.slice(0, discoverFixtureCount - 2);
const selectedDiscoverPeople = [...baselineDiscoverPeople, ...selectedStressPeople];
const seededPeople = [...people, ...selectedStressPeople];

async function upsertAuthUser(person) {
  try {
    await auth.getUser(person.uid);
    await auth.updateUser(person.uid, {
      email: person.email,
      password,
      emailVerified: true,
      disabled: false,
    });
  } catch (error) {
    if (error?.code !== 'auth/user-not-found') throw error;
    await auth.createUser({
      uid: person.uid,
      email: person.email,
      password,
      emailVerified: true,
      disabled: false,
    });
  }
  // Explicitly set (or clear) claims on every seed so stale local privileges
  // cannot survive between fixture revisions.
  await auth.setCustomUserClaims(person.uid, person.authClaims ?? {});
}

async function seedPerson(person) {
  await upsertAuthUser(person);
  // Emulator-only fake accounts deliberately arrive with complete approved
  // fixtures — EXCEPT the acceptance-journey driver (local-cam), who must
  // pass the real compliance gate on camera so the journey's 02-compliance
  // evidence exists. For the driver, any stale approval written by an
  // earlier seed revision is deleted instead, mirroring how upsertAuthUser
  // explicitly clears claims on every seed. Never copy this synthetic
  // approval into a real-user migration.
  const approvalFixture = person.uid === 'local-cam'
    ? {
        adultAccessApproved: FieldValue.delete(),
        termsAcceptedVersion: FieldValue.delete(),
        communityGuidelinesAcceptedVersion: FieldValue.delete(),
        ageAssuranceMethod: FieldValue.delete(),
        ageSignalStatus: FieldValue.delete(),
        ageAssuranceCheckedAt: FieldValue.delete(),
        ugcPolicyAcceptedAt: FieldValue.delete(),
      }
    : {
        adultAccessApproved: true,
        termsAcceptedVersion: '2026-08-alpha-v1',
        communityGuidelinesAcceptedVersion: '2026-08-v1',
        ageAssuranceMethod: 'emulator_fixture',
        ageSignalStatus: 'adult:emulator_fixture',
        ageAssuranceCheckedAt: FieldValue.serverTimestamp(),
        ugcPolicyAcceptedAt: FieldValue.serverTimestamp(),
      };
  await db.collection('users').doc(person.uid).set({
    uid: person.uid,
    email: person.email,
    createdAt: FieldValue.serverTimestamp(),
    onboardingComplete: true,
    lastActiveAt: FieldValue.serverTimestamp(),
    accountStatus: 'active',
    ...approvalFixture,
  }, {merge: true});

  // Auth-only fields such as email and staff claims must never be copied into
  // profiles. Keeping local fixtures inside the production profile schema
  // ensures owner edits are still accepted by the real Firestore rules.
  const {email: _email, authClaims: _authClaims, ...profile} = person;
  await db.collection('profiles').doc(person.uid).set({
    ...profile,
    customIdentityTags: [],
    ageMin: 18,
    ageMax: 99,
    distanceRadius: person.uid === 'local-cam' ? discoverFixtureRadius : 100,
    preferredStructures: [],
    preferredIntentions: [],
    profileVisibility: person.profileVisibility ?? 'public',
    mapVisibility: 'private',
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  }, {merge: true});
}

function fictionalCoordinateAtDistance(distanceMiles) {
  const longitudeMilesPerDegree = 69.172
    * Math.cos(localDiscoverOrigin.latitude * Math.PI / 180);
  return {
    latitude: localDiscoverOrigin.latitude,
    longitude: localDiscoverOrigin.longitude + distanceMiles / longitudeMilesPerDegree,
  };
}

const waitForLocalEmulator = (milliseconds) => new Promise(
  (resolve) => setTimeout(resolve, milliseconds),
);
let localMediaFunctionsWarmed = false;

async function saveDiscoverFixturePhoto(file, bytes, metadata) {
  const maximumAttempts = 4;
  for (let attempt = 1; attempt <= maximumAttempts; attempt += 1) {
    try {
      await file.save(bytes, {
        resumable: false,
        metadata,
      });
      // Storage finalize events are asynchronous. A small local-only pause
      // prevents the Functions/Storage emulators from receiving all 45
      // protected-photo events in one burst on modest development machines.
      // Give both media trigger workers one cold-start window after the first
      // upload; subsequent uploads then remain deliberately serialized.
      const settleDelayMs = localMediaFunctionsWarmed ? 600 : 10_000;
      localMediaFunctionsWarmed = true;
      await waitForLocalEmulator(settleDelayMs);
      return;
    } catch (error) {
      const retryable = ['ECONNRESET', 'ECONNREFUSED', 'ETIMEDOUT']
        .includes(error?.code);
      if (!retryable || attempt === maximumAttempts) throw error;
      await waitForLocalEmulator(attempt * 400);
    }
  }
}

async function seedDiscoverLocations() {
  const batch = db.batch();
  const now = Timestamp.now();
  batch.set(db.collection('member_locations').doc('local-cam'), {
    uid: 'local-cam',
    ...localDiscoverOrigin,
    accuracyMeters: 250,
    source: 'emulator_fixture',
    observedAt: now,
    updatedAt: now,
  });
  selectedDiscoverPeople.forEach((person, index) => {
    batch.set(db.collection('member_locations').doc(person.uid), {
      uid: person.uid,
      ...fictionalCoordinateAtDistance(discoverFixtureDistancesMiles[index]),
      accuracyMeters: 250,
      source: 'emulator_fixture',
      observedAt: now,
      updatedAt: now,
    });
  });
  await batch.commit();
}

// Every profile-photo consumer (listMyProfilePhotos,
// getProfilePhotoAccess, and the moderation review path) resolves photos
// through the Admin SDK's DEFAULT bucket in the Functions runtime. That
// default comes from the FIREBASE_CONFIG the Firebase CLI injects, which
// this standalone script cannot see — and the project's registered
// bucket name is not guessable from the project id alone (this project's
// staging config registers "<projectId>.firebasestorage.app", not the
// "<projectId>.appspot.com" fallback a previous revision of this seed
// used, which left every seeded portrait invisible on the founder's
// 2026-12-07 rig run). profile_media_buckets.cjs therefore returns
// every bucket name the runtime could resolve, and the seed writes each
// fixture object to all of them: an object in a bucket the callables
// never read is a photo that silently never renders, and the extra
// copies cost nothing inside the Storage emulator.
function resolveProfileMediaBuckets() {
  return profileMediaBucketNames(projectId, process.env.FIREBASE_CONFIG)
    .map((name) => storage.bucket(name));
}

async function seedDiscoverPhotos() {
  const selectedUids = new Set(selectedDiscoverPeople.map((person) => person.uid));
  const buckets = resolveProfileMediaBuckets();
  console.log(
    `Profile-photo fixture buckets: ${buckets.map((bucket) => bucket.name).join(', ')}`,
  );
  const now = Timestamp.now();

  for (let index = 0; index < allDiscoverPeople.length; index += 1) {
    const person = allDiscoverPeople[index];
    const ordinal = String(index + 1).padStart(2, '0');
    const photoId = `local-discover-photo-${ordinal}`;
    const storagePath = `users/${person.uid}/profile/${photoId}.jpg`;
    const mediaRef = db.collection('profile_media').doc(photoId);

    if (!selectedUids.has(person.uid)) {
      await mediaRef.delete();
      for (const bucket of buckets) {
        await bucket.file(storagePath).delete({ignoreNotFound: true});
      }
      continue;
    }

    const portraitFileName = fixturePortraitFiles[person.uid]
      ?? `profile-${String((index % 15) + 1).padStart(2, '0')}.jpg`;
    const bytes = await readFile(
      path.join(discoverPortraitDirectory, portraitFileName),
    );
    // Fail loudly, like the moderation fixtures do: a Discover photo the
    // callable cannot see would render as a silent initial on every card,
    // so the object must land in every bucket the callable could read.
    for (const bucket of buckets) {
      const file = bucket.file(storagePath);
      await saveDiscoverFixturePhoto(file, bytes, {
        contentType: 'image/jpeg',
        metadata: {
          ownerUid: person.uid,
          photoId,
          processed: 'true',
          emulatorFixture: 'true',
        },
      });
      const [objectExists] = await file.exists();
      if (!objectExists) {
        throw new Error(
          `Discover fixture ${photoId} did not land in bucket ${bucket.name} `
          + `at ${storagePath}; refusing to seed an invisible portrait.`,
        );
      }
    }
    await mediaRef.set({
      photoId,
      ownerUid: person.uid,
      status: 'active',
      contentType: 'image/jpeg',
      storagePath,
      createdAt: now,
      processedAt: now,
      reviewedAt: now,
      emulatorFixture: true,
    });
  }

  // Jordan is the seeded existing connection, not a Discover candidate,
  // so the loop above never gives him a photo — yet his face is the one
  // the founder sees most: the conversation, the connection list, and the
  // Circle orbit. Seed his portrait through the same path.
  const jordanPhotoId = 'local-jordan-photo-01';
  const jordanPath = `users/local-jordan/profile/${jordanPhotoId}.jpg`;
  const jordanBytes = await readFile(
    path.join(discoverPortraitDirectory, fixturePortraitFiles['local-jordan']),
  );
  for (const bucket of buckets) {
    const jordanFile = bucket.file(jordanPath);
    await saveDiscoverFixturePhoto(jordanFile, jordanBytes, {
      contentType: 'image/jpeg',
      metadata: {
        ownerUid: 'local-jordan',
        photoId: jordanPhotoId,
        processed: 'true',
        emulatorFixture: 'true',
      },
    });
    const [jordanExists] = await jordanFile.exists();
    if (!jordanExists) {
      throw new Error(
        `Jordan fixture ${jordanPhotoId} did not land in bucket ${bucket.name} `
        + `at ${jordanPath}; refusing to seed an invisible portrait.`,
      );
    }
  }
  await db.collection('profile_media').doc(jordanPhotoId).set({
    photoId: jordanPhotoId,
    ownerUid: 'local-jordan',
    status: 'active',
    contentType: 'image/jpeg',
    storagePath: jordanPath,
    createdAt: now,
    processedAt: now,
    reviewedAt: now,
    emulatorFixture: true,
  });
}

async function seedModerationFixtures() {
  // UI-17: deterministic pending-review fixtures for the emulator-only
  // moderator queue. The acceptance journey mutates these fixtures —
  // approving flips a doc to active and rejecting deletes its Storage
  // object — and CI re-seeds before attempt 2, so each fixture is deleted
  // and recreated on every run. Owners are never the moderator (the
  // review callable bans self-review) and never Cam (his member gallery
  // evidence stays empty), and every doc id is a fixed string.
  //
  // These objects must land in every bucket the review callables could
  // read: profile_media_moderation.ts resolves photos through the Admin
  // SDK's DEFAULT bucket (getStorage().bucket()), whose name comes from
  // the FIREBASE_CONFIG the CLI injects into the Functions runtime —
  // not reliably "<projectId>.appspot.com" (this project's registered
  // staging bucket is the ".firebasestorage.app" spelling). An object
  // written to a bucket the review path never reads is invisible: its
  // preview download 404s and the rejected list call leaves the
  // moderator queue empty. resolveProfileMediaBuckets returns every
  // candidate name (see profile_media_buckets.cjs), so the fixtures are
  // written to all of them.
  const buckets = resolveProfileMediaBuckets();
  const now = Date.now();
  const fixtures = [
    {
      photoId: 'local-moderation-photo-approve',
      ownerUid: 'local-jordan',
      portrait: 'profile-07.jpg',
      status: 'processed_pending_review',
      createdAt: Timestamp.fromMillis(now - 30 * 60 * 1000),
      processedAt: Timestamp.fromMillis(now - 25 * 60 * 1000),
    },
    {
      photoId: 'local-moderation-photo-reject',
      ownerUid: 'local-alex',
      portrait: 'profile-08.jpg',
      status: 'processed_pending_review',
      createdAt: Timestamp.fromMillis(now - 20 * 60 * 1000),
      processedAt: Timestamp.fromMillis(now - 15 * 60 * 1000),
    },
    {
      // Pending but deliberately malformed: the storagePath is not the
      // canonical processed path, so listProfilePhotosForReview filters
      // the doc out before any download. No Storage object is created.
      photoId: 'local-moderation-photo-invalid',
      ownerUid: 'local-riley',
      portrait: null,
      storagePath:
        'users/local-riley/profile_quarantine/'
        + 'local-moderation-photo-invalid.jpg',
      status: 'processed_pending_review',
      createdAt: Timestamp.fromMillis(now - 10 * 60 * 1000),
      processedAt: Timestamp.fromMillis(now - 5 * 60 * 1000),
    },
    {
      // Already decided before the journey starts: proves non-pending
      // statuses are excluded from the queue. Like a real rejection, its
      // processed Storage object is gone.
      photoId: 'local-moderation-photo-decided',
      ownerUid: 'local-jordan',
      portrait: null,
      status: 'rejected',
      createdAt: Timestamp.fromMillis(now - 40 * 60 * 1000),
      processedAt: Timestamp.fromMillis(now - 35 * 60 * 1000),
      reviewedAt: Timestamp.fromMillis(now - 5 * 60 * 1000),
    },
  ];

  for (const fixture of fixtures) {
    const storagePath = fixture.storagePath
      ?? `users/${fixture.ownerUid}/profile/${fixture.photoId}.jpg`;
    const mediaRef = db.collection('profile_media').doc(fixture.photoId);
    await mediaRef.delete();
    for (const bucket of buckets) {
      await bucket.file(storagePath).delete({ignoreNotFound: true});
    }

    const doc = {
      photoId: fixture.photoId,
      ownerUid: fixture.ownerUid,
      status: fixture.status,
      contentType: 'image/jpeg',
      storagePath,
      createdAt: fixture.createdAt,
      processedAt: fixture.processedAt,
      updatedAt: fixture.processedAt,
      emulatorFixture: true,
    };
    if (fixture.portrait !== null) {
      const bytes = await readFile(
        path.join(discoverPortraitDirectory, fixture.portrait),
      );
      // Fail the seed loudly rather than silently producing an empty
      // moderation queue: the review list downloads each pending object
      // from the runtime's default bucket, and one missing object
      // rejects the whole call — so the object must land in every
      // candidate bucket.
      for (const bucket of buckets) {
        await saveDiscoverFixturePhoto(bucket.file(storagePath), bytes, {
          contentType: 'image/jpeg',
          metadata: {
            ownerUid: fixture.ownerUid,
            photoId: fixture.photoId,
            processed: 'true',
            emulatorFixture: 'true',
          },
        });
        const [objectExists] = await bucket.file(storagePath).exists();
        if (!objectExists) {
          throw new Error(
            `Moderation fixture ${fixture.photoId} did not land in bucket `
            + `${bucket.name} at ${storagePath}; refusing to seed an `
            + 'unreviewable queue.',
          );
        }
      }
      doc.processedSizeBytes = bytes.length;
    }
    if (fixture.status === 'rejected') {
      doc.rejectionReason = 'local_moderation_qa';
      doc.reviewedAt = fixture.reviewedAt;
      doc.reviewedByUid = 'local-moderator';
    }
    await mediaRef.set(doc);
  }
}

async function seedIncomingInterest() {
  // Emulator-only deterministic mutual-match fixture.
  // Alex has already expressed interest in Cam, but Cam must still
  // explicitly Send interest before a match can exist.
  await db.collection('likes').doc('local-alex_local-cam').set({
    likeId: 'local-alex_local-cam',
    fromUid: 'local-alex',
    toUid: 'local-cam',
    createdAt: FieldValue.serverTimestamp(),
    emulatorFixture: true,
  });
}

async function seedExistingConnection() {
  const userAUid = 'local-cam';
  const userBUid = 'local-jordan';
  const pairId = [userAUid, userBUid].sort().join('_');
  const now = Date.now();

  await db.collection('matches').doc(pairId).set({
    matchId: pairId,
    userAUid,
    userBUid,
    active: true,
    createdAt: Timestamp.fromMillis(now - 60 * 60 * 1000),
  });

  await db.collection('conversations').doc(pairId).set({
    conversationId: pairId,
    participantUids: [userAUid, userBUid].sort(),
    active: true,
    createdAt: Timestamp.fromMillis(now - 55 * 60 * 1000),
    lastMessageAt: Timestamp.fromMillis(now - 5 * 60 * 1000),
  });

  await Promise.all([
    db.collection('messages').doc('local-message-1').set({
      conversationId: pairId,
      senderUid: 'local-jordan',
      text: 'Hey! This is a seeded local conversation.',
      createdAt: Timestamp.fromMillis(now - 10 * 60 * 1000),
      isDeleted: false,
      messageType: 'text',
      readBy: ['local-jordan'],
    }),
    db.collection('messages').doc('local-message-2').set({
      conversationId: pairId,
      senderUid: 'local-cam',
      text: 'Perfect — messaging is connected to the emulator.',
      createdAt: Timestamp.fromMillis(now - 5 * 60 * 1000),
      isDeleted: false,
      messageType: 'text',
      readBy: ['local-cam'],
    }),
  ]);
}

async function seedRelationshipCards() {
  await db.collection('relationship_cards').doc('local-cam-card-1').set({
    ownerUid: 'local-cam',
    label: 'Long-term partner',
    connectionType: 'romantic_partner',
    displayNameOptional: '',
    status: 'active',
    note: 'Local-only relationship card used to exercise Circle privacy.',
    visibility: 'unnamed_public',
    sortOrder: 0,
    isActive: true,
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  });
}

const castCircleId = 'local-cast-circle';
const castCircleMemberUids = [
  'local-jordan',
  'local-discover-01',
  'local-discover-02',
  'local-discover-06',
  'local-discover-07',
];

async function resetCastCircleState() {
  const memberships = await db.collection('circle_memberships')
    .where('circleId', '==', castCircleId)
    .get();
  const batch = db.batch();
  for (const doc of memberships.docs) batch.delete(doc.ref);
  batch.delete(db.collection('circles').doc(castCircleId));
  await batch.commit();
}

async function seedCastCircle() {
  // A living Circle for the local rig: Cam owns it; Jordan (his existing
  // connection) and four cast members are in it, so My Circle renders a
  // populated orbit with faces instead of an empty state. Memberships
  // mirror the exact documents createCircle and the invite-accept path
  // write — same fields, same statuses — so every Circle read path treats
  // the fixture as real. Members who are not selected Discover fixtures
  // in a smaller run are skipped rather than seeded as ghosts.
  const seededUids = new Set(seededPeople.map((person) => person.uid));
  const memberUids = castCircleMemberUids.filter((uid) => seededUids.has(uid));
  const now = FieldValue.serverTimestamp();

  await db.collection('circles').doc(castCircleId).set({
    circleId: castCircleId,
    ownerUid: 'local-cam',
    name: 'Chosen Family',
    status: 'active',
    visibility: 'private',
    memberCount: memberUids.length + 1,
    createdAt: now,
    updatedAt: now,
  });

  await db.collection('circle_memberships')
    .doc(`${castCircleId}_local-cam`)
    .set({
      circleId: castCircleId,
      uid: 'local-cam',
      role: 'owner',
      status: 'active',
      joinedAt: now,
      acceptedAt: now,
      createdAt: now,
      updatedAt: now,
    });

  for (const uid of memberUids) {
    await db.collection('circle_memberships')
      .doc(`${castCircleId}_${uid}`)
      .set({
        circleId: castCircleId,
        uid,
        role: 'member',
        status: 'active',
        invitedByUid: 'local-cam',
        joinedAt: now,
        acceptedAt: now,
        createdAt: now,
        updatedAt: now,
      });
  }
}

async function resetDiscoverFixtureState() {
  const ownerUid = 'local-cam';
  const selectedUids = new Set(selectedDiscoverPeople.map((person) => person.uid));
  const allCandidateUids = allDiscoverPeople.map((person) => person.uid);
  const batch = db.batch();

  for (const candidateUid of allCandidateUids) {
    const pair = [ownerUid, candidateUid].sort().join('_');
    batch.delete(db.collection('profile_passes').doc(`${ownerUid}_${candidateUid}`));
    batch.delete(db.collection('likes').doc(`${ownerUid}_${candidateUid}`));
    batch.delete(db.collection('likes').doc(`${candidateUid}_${ownerUid}`));
    batch.delete(db.collection('matches').doc(pair));
    batch.delete(db.collection('conversations').doc(pair));
    batch.delete(db.collection('blocks').doc(`${ownerUid}_${candidateUid}`));
    batch.delete(db.collection('blocks').doc(`${candidateUid}_${ownerUid}`));

    if (!selectedUids.has(candidateUid) && candidateUid.startsWith('local-discover-')) {
      batch.delete(db.collection('profiles').doc(candidateUid));
      batch.delete(db.collection('users').doc(candidateUid));
    }
    batch.delete(db.collection('member_locations').doc(candidateUid));
  }

  batch.delete(db.collection('member_locations').doc(ownerUid));
  batch.delete(db.collection('_discover_sessions').doc(ownerUid));
  for (const action of ['discover', 'discover_location', 'like', 'pass']) {
    batch.delete(db.collection('_rate_limits').doc(`${action}_${ownerUid}`));
  }

  // The seeded existing connection (Cam + Jordan) is not a Discover
  // pair, so the loop above never resets it. Without an explicit reset,
  // messages a previous acceptance attempt sent in that conversation
  // survive the re-seed and poison the retry: the journey sends a fixed
  // message text and asserts exactly one matching bubble, so a leftover
  // copy makes the retry unpassable. seedExistingConnection recreates
  // the match, the conversation, and its two fixture messages.
  const connectionPair = [ownerUid, 'local-jordan'].sort().join('_');
  batch.delete(db.collection('conversations').doc(connectionPair));
  batch.delete(db.collection('matches').doc(connectionPair));

  // Jordan is likewise not a Discover candidate, so the loop above never
  // clears a Cam+Jordan block. The UI-16 acceptance segment blocks and
  // unblocks Jordan against the live backend; a block left behind by a
  // previous attempt would survive the re-seed and poison the retry:
  // Jordan would start attempt 2 already blocked, and blocked filtering
  // could hide the connection the retry asserts on.
  batch.delete(db.collection('blocks').doc(`${ownerUid}_local-jordan`));
  batch.delete(db.collection('blocks').doc(`local-jordan_${ownerUid}`));
  await batch.commit();

  const messagePairIds = allCandidateUids.map((candidateUid) =>
    [ownerUid, candidateUid].sort().join('_'),
  );
  messagePairIds.push(connectionPair);
  const messageSnapshots = await Promise.all(
    messagePairIds.map((pair) =>
      db.collection('messages').where('conversationId', '==', pair).get(),
    ),
  );
  const messageBatch = db.batch();
  for (const snapshot of messageSnapshots) {
    for (const document of snapshot.docs) messageBatch.delete(document.ref);
  }
  await messageBatch.commit();

  for (const person of discoverStressPeople) {
    if (selectedUids.has(person.uid)) continue;
    try {
      await auth.deleteUser(person.uid);
    } catch (error) {
      if (error?.code !== 'auth/user-not-found') throw error;
    }
  }
}

async function main() {
  await resetDiscoverFixtureState();
  await resetCastCircleState();
  for (const person of seededPeople) await seedPerson(person);
  await seedDiscoverLocations();
  await seedDiscoverPhotos();
  await seedModerationFixtures();
  await seedIncomingInterest();
  await seedExistingConnection();
  await seedRelationshipCards();
  await seedCastCircle();

  console.log(`Seeded Polycircle Firebase emulators only for project ${projectId}.`);
  console.log('Member login: cam@local.polycircle.test');
  console.log('Moderator login: moderator@local.polycircle.test');
  console.log(`Local-only password: ${password}`);
  console.log(
    `Discover fixtures (${discoverFixtureCount}): ${selectedDiscoverPeople.map((person) => person.displayName).join(', ')}.`,
  );
  console.log(
    `Discover distances (miles): ${discoverFixtureDistancesMiles.slice(0, discoverFixtureCount).join(', ')}.`,
  );
  console.log(`Discover fixture radius: ${discoverFixtureRadius} miles.`);
  console.log(
    `Discover protected portrait fixtures: ${discoverFixtureCount} fictional emulator-only photos.`,
  );
  console.log('Existing connection: Jordan.');
  console.log(
    'Cast Circle: "Chosen Family" — Cam (owner), Jordan, Marcus, Deja, '
    + 'Diego, Lucía (fewer in smaller fixture runs).',
  );
  console.log(
    'Moderation queue fixtures: Jordan (approve), Alex (reject), '
    + 'Riley (invalid path), Jordan (already rejected).',
  );
}

main().then(() => process.exit(0)).catch((error) => {
  console.error(error);
  process.exit(1);
});
