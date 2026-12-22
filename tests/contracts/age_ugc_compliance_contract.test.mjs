import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';

const read = (path) => fs.readFileSync(path, 'utf8');

const app = read('lib/app.dart');
const gate = read('lib/screens/compliance/compliance_gate_screen.dart');
const policy = read('lib/config/compliance_policy.dart');
const complianceService = read('lib/services/compliance_service.dart');
const ugc = read('lib/services/ugc_text_policy.dart');
const messaging = read('lib/services/messaging_service.dart');
const profile = read('lib/services/profile_service.dart');
const circle = read('lib/services/relationship_card_service.dart');
const profileDetail = read('lib/screens/profile/profile_detail_screen.dart');
const chatScreen = read('lib/screens/messages/chat_screen.dart');
const safetyService = read('lib/services/safety_service.dart');
const safetyUi = read('lib/screens/safety/safety_center_screen.dart');
const safetyBackend = read('functions/src/safety.ts');
const moderationBackend = read('functions/src/moderation.ts');
const backendCompliance = read('functions/src/account_compliance.ts');
const complianceCallable = read('functions/src/compliance.ts');
const functionsEntry = read('functions/src/entry.ts');
const functionsPackage = read('functions/package.json');
const coreBackend = read('functions/src/index.ts');
const passBackend = read('functions/src/discovery_actions.ts');
const circleBackend = read('functions/src/circle_view.ts');
const connectionBackend = read('functions/src/profile_view.ts');
const profileAccessBackend = read('functions/src/profile_access.ts');
const profileMediaBackend = read('functions/src/profile_media.ts');
const profileMediaListingBackend = read('functions/src/profile_media_listing.ts');
const firestoreRules = read('firestore.rules');
const androidGradle = read('android/app/build.gradle.kts');
const androidActivity = read('android/app/src/main/kotlin/com/polycircle/app/MainActivity.kt');
const iosDelegate = read('ios/Runner/AppDelegate.swift');
const iosEntitlements = read('ios/Runner/Runner.entitlements');
const releaseGates = read('docs/release-gates.md');
const recovery = read('lib/screens/compliance/compliance_recovery.dart');
const authService = read('lib/services/auth_service.dart');

test('session routes through current adult and policy compliance before onboarding', () => {
  assert.match(app, /accountHasCurrentCompliance\(account\)/);
  assert.match(app, /ComplianceGateScreen/);
  assert.match(gate, /ageOnDate\(birthDate, DateTime\.now\(\)\)/);
  assert.match(gate, /I am 18\+ and accept the Terms of Use/);
  assert.match(gate, /I accept the Community Guidelines/);
  assert.match(gate, /signal\.confirmsMinor/);
  assert.match(gate, /verificationRequired/);
  assert.match(gate, /signal\.regulatedRegion && !signal\.confirmsAdult/);
});

test('policy versions and adult assurance methods are explicit', () => {
  assert.match(policy, /currentTermsVersion = '2026-08-alpha-v1'/);
  assert.match(policy, /currentCommunityGuidelinesVersion = '2026-08-v1'/);
  assert.match(policy, /apple_declared_age_range/);
  assert.match(policy, /play_age_signals/);
  assert.match(policy, /self_attested_dob_fallback/);
});

test('adult policy approval is recorded through an App-Check-protected trusted callable', () => {
  assert.match(complianceService, /callFunction\('recordAdultPolicyAcceptance'[,\)]/);
  assert.doesNotMatch(complianceService, /FirebaseFirestore/);
  assert.match(complianceCallable, /recordAdultPolicyAcceptance = onCall/);
  assert.match(complianceCallable, /enforceAppCheck: true/);
  assert.match(complianceCallable, /CURRENT_TERMS_VERSION/);
  assert.match(complianceCallable, /CURRENT_COMMUNITY_GUIDELINES_VERSION/);
  assert.match(complianceCallable, /method !== 'self_attested_dob_fallback'/);
  assert.match(complianceCallable, /signalStatus\.startsWith\('adult:'\)/);
  assert.match(functionsEntry, /recordAdultPolicyAcceptance/);
  assert.match(functionsPackage, /"main": "lib\/entry\.js"/);
  assert.match(firestoreRules, /backend-owned and can only be changed/);
  assert.match(firestoreRules, /affectedKeys\(\)\.hasOnly\(\[\s*'onboardingComplete', 'lastActiveAt'/);
});

test('Android integrates supported Play Age Signals 0.0.4 and native Flutter bridge', () => {
  assert.match(androidGradle, /com\.google\.android\.play:age-signals:0\.0\.4/);
  assert.match(androidActivity, /com\.polycircle\.app\/age_assurance/);
  assert.match(androidActivity, /requestAgeSignalsAccess/);
  assert.match(androidActivity, /AgeSignalsStatus\.VERIFICATION_REQUIRED/);
  assert.match(androidActivity, /checkAgeSignals/);
  assert.match(androidActivity, /ageResult\.ageRangeSource\(\)/);
  assert.match(androidActivity, /upper != null && upper < ADULT_AGE -> "minor"/);
  assert.match(androidActivity, /lower != null && lower >= ADULT_AGE -> "adult"/);
  assert.doesNotMatch(androidActivity, /AgeSignalsVerificationStatus/);
  assert.doesNotMatch(androidActivity, /ageResult\.userStatus\(\)/);
  assert.match(androidActivity, /"regulatedRegion" to true/);
});

test('iOS declares age range and fails closed when regulated eligibility is unknown', () => {
  assert.match(iosEntitlements, /com\.apple\.developer\.declared-age-range/);
  assert.match(iosDelegate, /canImport\(DeclaredAgeRange\)/);
  assert.match(iosDelegate, /requestAgeRange/);
  assert.match(iosDelegate, /ageGates: 18/);
  assert.match(iosDelegate, /declinedSharing/);
  assert.match(iosDelegate, /com\.polycircle\.app\/age_assurance/);
  assert.match(iosDelegate, /var regulatedRegion: Bool\?/);
  assert.match(iosDelegate, /"regulatedRegion": regulatedRegion \?\? true/);
});

test('high-risk UGC prefilter is wired to normal posting surfaces but not reports', () => {
  assert.match(ugc, /_directViolentThreat/);
  assert.match(ugc, /_sexualSolicitationOfMinor/);
  assert.match(messaging, /UgcTextPolicy\.ensureAllowed\(trimmed\)/);
  assert.match(profile, /UgcTextPolicy\.ensureAllowedValues/);
  assert.match(circle, /UgcTextPolicy\.ensureAllowedValues/);
  assert.doesNotMatch(safetyService, /UgcTextPolicy/);
});

test('Firestore independently rejects severe UGC on direct posting paths', () => {
  assert.match(firestoreRules, /function ugcTextAllowed\(text\)/);
  assert.match(firestoreRules, /ugcTextAllowed\(data\.bio\)/);
  assert.match(firestoreRules, /ugcTextAllowed\(data\.note\)/);
  assert.match(firestoreRules, /ugcTextAllowed\(request\.resource\.data\.text\)/);
});

test('core member callables use trusted adult and current-policy eligibility', () => {
  assert.match(backendCompliance, /CURRENT_TERMS_VERSION = '2026-08-alpha-v1'/);
  assert.match(backendCompliance, /CURRENT_COMMUNITY_GUIDELINES_VERSION = '2026-08-v1'/);
  assert.match(backendCompliance, /adultAccessApproved === true/);
  assert.match(coreBackend, /assertActiveCompliantMember/);
  assert.match(coreBackend, /isActiveCompliantMember/);
  assert.match(passBackend, /assertActiveCompliantMember/);
  assert.match(circleBackend, /assertActiveCompliantMember/);
  assert.match(connectionBackend, /assertActiveCompliantMember/);
  assert.match(safetyBackend, /assertActiveCompliantMember/);
  assert.match(profileAccessBackend, /assertActiveCompliantMember/);
  assert.match(profileMediaBackend, /assertActiveCompliantMember/);
  assert.match(profileMediaListingBackend, /assertActiveCompliantMember/);
});

test('reporting visibly includes child safety and threat categories', () => {
  assert.match(safetyBackend, /'child_safety'/);
  assert.match(safetyBackend, /'threats_violence'/);
  assert.match(safetyBackend, /'sexual_content'/);
  assert.match(safetyUi, /child-safety \/ underage/i);
  assert.match(safetyUi, /threats or violence/i);
});

test('profile reports identify the profile being reported', () => {
  assert.match(profileDetail, /final safety = _safety;/);
  assert.match(profileDetail, /return safety\.reportUser\(/);
  assert.match(profileDetail, /await _reportUser\(/);
  assert.match(profileDetail, /contentType: 'profile'/);
  assert.match(profileDetail, /contentId: _uid/);
  assert.match(safetyBackend, /Profile report does not match the reported account/);
});

test('message reports carry validated content context without copying message text', () => {
  assert.match(
    chatScreen,
    /final canLongPress = !isDeleted/,
  );
  assert.match(
    chatScreen,
    /if \(!FeatureFlags\.sharedMomentsEnabled\) \{[\s\S]{0,180}await _report\(messageId: messageId\)/,
  );
  assert.match(chatScreen, /contentType: reportingMessage \? 'message' : 'account'/);
  assert.match(
    chatScreen,
    /Future<void> showChatReportFlow\(/,
  );
  assert.match(chatScreen, /await showChatReportFlow\(/);
  assert.match(chatScreen, /reportedUid: widget\.otherUid/);
  assert.match(chatScreen, /conversationId: widget\.conversationId/);
  assert.match(chatScreen, /messageId: messageId/);
  assert.match(chatScreen, /return _safety\.reportUser\(/);
  assert.match(chatScreen, /bool _reporting = false;/);
  assert.match(
    chatScreen,
    /Future<void> _showMessageActions\([\s\S]{0,220}if \(_reporting\) return;/,
  );
  assert.match(
    chatScreen,
    /Future<void> _report\(\{String\? messageId\}\) async \{[\s\S]{0,160}if \(_reporting\) return;/,
  );
  assert.match(chatScreen, /enabled: !_reporting/);
  assert.match(safetyService, /Message reports require message context/);
  assert.match(safetyBackend, /String\(message\.get\('senderUid'\) \?\? ''\) !== reportedUid/);
  assert.match(safetyBackend, /participants\.includes\(reporterUid\)/);
  assert.match(safetyBackend, /participants\.includes\(reportedUid\)/);
  assert.match(moderationBackend, /contentType:/);
  assert.match(moderationBackend, /contentId:/);
  assert.match(moderationBackend, /conversationId:/);
  assert.doesNotMatch(safetyBackend, /message\.get\('text'\)/);
});

test('release gates keep manual store and trusted moderation work explicit', () => {
  assert.match(releaseGates, /Restrict Minor Access/);
  assert.match(releaseGates, /trusted callable/i);
  assert.match(releaseGates, /Trusted moderation\/enforcement/);
  assert.match(releaseGates, /published support\/contact/i);
  assert.match(releaseGates, /final public legal document/i);
});

test('adult gate recovers from a missed account update without weakening the gate', () => {
  // The account record stays the only authority. The saved-status read lives in
  // ProfileService (the compliance service must not touch Firestore) and asks
  // the server, not the local cache that may be repeating the stale answer.
  assert.match(profile, /Future<Map<String, dynamic>\?> getAccountFromServer\(String uid\)/);
  assert.match(profile, /\.get\(const GetOptions\(source: Source\.server\)\)/);
  assert.doesNotMatch(complianceService, /FirebaseFirestore/);

  // The parent decides with the same predicate it always used, and ignores a
  // refresh request that no longer belongs to the signed-in member.
  assert.match(
    app,
    /checkSavedCompliance: \(\) async \{[\s\S]{0,120}_profiles\.getAccountFromServer\(user\.uid\)[\s\S]{0,120}accountHasCurrentCompliance\(saved\)/,
  );
  assert.match(app, /onAccountRefresh: \(\) \{[\s\S]{0,120}_auth\.currentUser\?\.uid != user\.uid/);

  // The gate never advances the route or reads Firestore itself.
  assert.doesNotMatch(gate, /Navigator\./);
  assert.doesNotMatch(gate, /cloud_firestore/);

  // Both slow calls are bounded.
  assert.match(gate, /\.timeout\(widget\.ageSignalTimeout\)/);
  assert.match(gate, /\.timeout\(widget\.recorderTimeout\)/);

  // Only a definite refusal is reported as "nothing was stored"; a timeout or a
  // transport failure leaves the outcome unknown and goes to the saved check.
  const definite = gate.match(/bool isDefiniteAcceptanceRejection\(Object error\) \{[\s\S]*?\n\}/);
  assert.ok(definite, 'isDefiniteAcceptanceRejection must exist');
  assert.doesNotMatch(definite[0], /deadline-exceeded|unavailable|internal|TimeoutException/);

  // Retry reads saved state and never resubmits the acceptance or the date of birth.
  const statusCheck = recovery.match(/Future<void> checkSaved\(\{[\s\S]*?\n  \}\n/);
  assert.ok(statusCheck, 'checkSaved must exist');
  assert.doesNotMatch(statusCheck[0], /recordPolicyAcceptance|recordAdultPolicyAcceptance|_continue|_birthDate/);

  // Sign out is never disabled while the gate is working.
  assert.match(gate, /onPressed: _signOut,\s*child: const Text\('Sign out'\)/);
});

test('recovery is owned by the session gate, so a re-subscribed account watch cannot strand it', () => {
  // The session gate holds the recovery for its whole lifetime and passes it in.
  assert.match(app, /final ComplianceRecovery _recovery = ComplianceRecovery\(\);/);
  assert.match(app, /recovery: _recovery,/);
  // A re-subscribed account watch that is still waiting keeps the gate on screen.
  assert.match(app, /if \(_recovery\.active\) return _complianceGate\(user\);/);
  // The auth stream is created once, so refreshing the account does not re-subscribe it.
  assert.match(app, /late final Stream<User\?> _authChanges = _auth\.authStateChanges;/);
  assert.match(app, /stream: _authChanges,/);
  // Recovery ends on every branch that leaves the gate, after the frame.
  assert.match(app, /void _endRecoveryAfterFrame\(\) \{[\s\S]{0,200}addPostFrameCallback/);
  assert.match(app, /if \(deletionPending\) \{\s*_endRecoveryAfterFrame\(\);/);
  // Retry's positive result asks for a refresh and never opens the gate itself.
  const checkBody = recovery.match(/Future<void> checkSaved\(\{[\s\S]*?\n  \}\n/)[0];
  assert.match(checkBody, /saved == true[\s\S]{0,200}requestRefresh\?\.call\(\)/);
  assert.doesNotMatch(checkBody, /invalidate\(\)/);
});

test('sign-out ends in-flight attempts before awaiting anything and bounds its cleanup', () => {
  // Invalidate on tap, before the first await.
  const signOut = gate.match(/Future<void> _signOut\(\) \{[\s\S]*?\n  \}\n/);
  assert.ok(signOut, '_signOut must exist');
  assert.match(signOut[0], /_recovery\.invalidate\(\);/);
  assert.doesNotMatch(signOut[0], /await /);
  // Repeat taps while exit is pending return the same future; the attempt is serialized.
  assert.match(signOut[0], /final pending = _exitFuture;\s*if \(pending != null\) return pending;/);
  // The session exit itself is bounded and a failure is never reported as success.
  assert.match(gate, /\.timeout\(widget\.signOutTimeout\)/);
  assert.match(gate, /We could not finish signing out/);
  // Sign-out in the auth service bounds the best-effort device unregister and
  // still ends the session afterwards.
  assert.match(authService, /unregisterCurrentDevice\(\)\s*\.timeout\(pushUnregisterDeadline\)/);
  assert.match(authService, /await _auth\.signOut\(\);/);
});

test('the session gate owns the one sign-out and routes nothing while it is pending', () => {
  // Every sign-out entry in the session goes through the owned, single-flight path.
  assert.doesNotMatch(app, /onSignOut: _auth\.signOut/);
  assert.match(app, /Future<void> _requestSignOut\(\) async/);
  assert.match(app, /await _auth\.signOut\(\);/);
  // Pending or unconfirmed exits hold the screen before any member routing.
  assert.match(app, /final exit = _governingExit\(user\);\s*if \(exit != null && \(!exit\.finished \|\| exit\.unconfirmed\)\)/);
  // Session identity comes from the shared generation, not from a counter
  // mutated during build.
  assert.doesNotMatch(app, /_sessionEpoch\+\+/);
  assert.match(app, /AuthSessionGeneration\.instance\.current/);
  // A late sign-out result never overwrites a newer attempt.
  assert.match(app, /if \(!mounted \|\| !identical\(_exit, attempt\)\) return;/);
});

test('device-token operations are fenced by the shared generation and ordered by one lane', () => {
  const push = read('lib/services/push_notification_service.dart');
  const auth = read('lib/services/auth_service.dart');
  // The session identity is the shared generation; wrapper identity is never compared.
  assert.doesNotMatch(push, /identical\(_session/);
  assert.match(push, /static int get _generation => AuthSessionGeneration\.instance\.current;/);
  assert.match(push, /if \(_generation != generation\) return;\s*String\?|if \(_generation != generation\) return;\s*final token/);
  // One process-wide lane, released on completion, never on a timeout.
  assert.match(push, /Future<void> _deviceTokenLane = Future<void>\.value\(\);/);
  assert.doesNotMatch(push, /_deviceTokenDeadline/);
  // The token is read inside the lane, never before queueing.
  assert.match(push, /await _inDeviceTokenLane\(\(\) async \{\s*\/\/ Before reading the token[\s\S]*?final token = await _readToken\(\);/);
  // Native sign-out is fenced by the same generation, with no await between check and call.
  assert.match(auth, /if \(AuthSessionGeneration\.instance\.current != generation\) return;\s*await _auth\.signOut\(\);/);
});
