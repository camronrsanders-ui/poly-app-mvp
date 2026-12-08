import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';

const read = (filePath) => fs.readFileSync(filePath, 'utf8');

const entitlementLogic = read('functions/src/monetization_entitlements.ts');
const entitlementEnforcement = read('functions/src/entitlement_limits.ts');
const circleMembership = read('functions/src/circle_membership.ts');
const discoveryActions = read('functions/src/discovery_actions.ts');
const functionsIndex = read('functions/src/index.ts');
const firestoreRules = read('firestore.rules');
const circleService = read('lib/services/circle_membership_service.dart');
const myCircleScreen = read('lib/screens/circle/my_circle_screen.dart');
const connectionService = read('lib/services/connection_service.dart');
const discoverScreen = read('lib/screens/discover/discover_screen.dart');
const profileDetailScreen = read(
  'lib/screens/profile/profile_detail_screen.dart',
);

const srcDir = 'functions/src';
const srcFiles = fs
  .readdirSync(srcDir)
  .filter((name) => name.endsWith('.ts'));

test('tier limits resolve from one server-side source', () => {
  assert.match(entitlementLogic, /resolveTierLimits/);
  assert.match(entitlementLogic, /INTERIM_FREE_DISCOVER_DECISIONS_PER_24H = 50;/);
  assert.match(entitlementLogic, /maxOwnedCircles: 2/);
  assert.match(entitlementLogic, /shootingStarsPerWeek: 1/);
  assert.match(
    entitlementLogic,
    /discoverDecisionsPer24h: INTERIM_FREE_DISCOVER_DECISIONS_PER_24H/,
  );

  // No other backend file may hard-code its own limit numbers.
  for (const name of srcFiles) {
    if (name === 'monetization_entitlements.ts') continue;
    const source = read(path.join(srcDir, name));
    assert.doesNotMatch(
      source,
      /maxOwnedCircles: \d|discoverDecisionsPer24h: \d|shootingStarsPerWeek: \d/,
      `${name} hard-codes a tier limit`,
    );
  }
});

test('paid tiers are defined but unreachable: no self-upgrade path exists', () => {
  assert.match(entitlementLogic, /self-upgrade path exists/);
  assert.match(entitlementEnforcement, /no self-upgrade path/i);

  // Nothing in the backend writes billing state; the only references are
  // reads of the ops-owned document.
  for (const name of srcFiles) {
    const source = read(path.join(srcDir, name));
    if (!source.includes('_billing_entitlements')) continue;
    assert.doesNotMatch(
      source,
      /_billing_entitlements'\)\.doc\([^)]*\)\s*\.\s*(set|update)\(/,
      `${name} writes _billing_entitlements`,
    );
  }

  // Clients can neither read nor forge tier state or the decision counter.
  assert.match(
    firestoreRules,
    /match \/_billing_entitlements\/\{uid\} \{ allow read, write: if false; \}/,
  );
  assert.match(
    firestoreRules,
    /match \/_discover_decisions\/\{uid\} \{ allow read, write: if false; \}/,
  );
});

test('Circle creation enforces the owned-Circle cap inside its transaction', () => {
  assert.match(circleMembership, /loadCallerTierLimits/);
  assert.match(circleMembership, /assertOwnedCircleCountWithinLimit/);
  assert.match(circleMembership, /where\('ownerUid', '==', uid\)/);
  // Joined-by-invitation memberships are never the counted set: the cap
  // counts the circles collection by owner, not circle_memberships.
  assert.doesNotMatch(
    circleMembership,
    /assertOwnedCircleCountWithinLimit\(\s*membership/,
  );
  assert.match(entitlementEnforcement, /circle-creation-limit/);
  assert.match(entitlementEnforcement, /Free profiles can create/);
});

test('Pass and interest share one rolling Discover decision counter', () => {
  assert.match(discoveryActions, /consumeDiscoverDecision/);
  assert.match(functionsIndex, /consumeDiscoverDecision/);
  assert.match(entitlementEnforcement, /_discover_decisions/);
  assert.match(entitlementEnforcement, /discover-decision-limit/);
  assert.match(entitlementLogic, /evaluateDiscoverDecision/);
});

test('safety features are never tier-gated', () => {
  for (const name of [
    'safety.ts',
    'moderation.ts',
    'profile_media_moderation.ts',
    'data_access.ts',
  ]) {
    const source = read(path.join(srcDir, name));
    assert.doesNotMatch(
      source,
      /entitlement_limits|resolveTierLimits|consumeDiscoverDecision/,
      `${name} consults tier limits`,
    );
  }
});

test('clients render both limit states as limits, not errors or purchases', () => {
  assert.match(circleService, /circle-creation-limit/);
  assert.match(circleService, /CircleCreationLimitException/);
  assert.match(myCircleScreen, /CircleCreationLimitException/);

  assert.match(connectionService, /discover-decision-limit/);
  assert.match(connectionService, /DiscoverDecisionLimitException/);
  assert.match(discoverScreen, /DiscoverDecisionLimitException/);
  assert.match(discoverScreen, /discover-decision-limit/);
  assert.match(discoverScreen, /free Discover limit/);

  // The limit state recovers: the banner flag is cleared on a fresh
  // session and after any successful decision, not only ever set.
  const clears = discoverScreen.match(/_decisionLimitReached = false/g) ?? [];
  assert.ok(
    clears.length >= 3,
    'Discover clears the decision-limit state when it no longer applies',
  );

  // The profile-detail Connect flow names the same limit instead of
  // hiding it behind the generic send error.
  assert.match(profileDetailScreen, /on DiscoverDecisionLimitException/);
  assert.match(
    profileDetailScreen,
    /You have reached the free Discover limit for now\./,
  );
});
