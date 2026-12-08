# Push Notifications (checklist X7)

Founder direction, 2026-12-08: "So let's add notifications then" —
the app previously had no push system at all (Shooting Stars'
"notification" was only an in-app Discover banner; that banner and
every other in-app surface are unchanged — push complements them).

## Architecture

- **Server** — `functions/src/push_notifications.ts` holds the four
  callables, the single send helper, the per-event notify wrappers,
  and the 1:1 message trigger. `functions/src/push_notification_fields.ts`
  holds the pure logic: category vocabulary and defaults, token
  record shape, the send gate as a pure function, and every payload
  builder. Pure logic is unit-tested in
  `functions/test/push_notification_fields.test.cjs`; the structural
  pins live in `tests/contracts/push_notifications_contract.test.mjs`.
- **Client** — `lib/services/push_notification_service.dart` (callable
  client + device wiring), `lib/services/push_notification_router.dart`
  (the pure deep-link routing table), and
  `lib/screens/profile/notification_settings_screen.dart` (the
  preferences screen, reached from Profile → Notifications).

## Data

Both collections are functions-only in `firestore.rules`:

| Collection | Shape | Written by |
| --- | --- | --- |
| `push_tokens/{uid}` | `{uid, tokens: [{token, platform, updatedAtMs}], updatedAt}` — capped at 10 devices, oldest fall off | `registerPushToken`, `unregisterPushToken`, the send helper's pruning |
| `push_notification_settings/{uid}` | `{shootingStars, invitations, directMessages, groupMessages, updatedAt}` (partial docs allowed; absence means defaults) | `updateMyNotificationSettings` |

Account deletion (`deleteMyAccount`) sweeps both collections and the
four `push_*` rate-limit docs.

## Categories and defaults

| Category | Covers | Default |
| --- | --- | --- |
| Shooting Stars | A Shooting Star arrived | **On** |
| Invitations | Circle invitations, group-chat invitations, reconnection requests | **On** |
| Direct messages | A new 1:1 message | **On** |
| Group messages | New group-chat messages — **not wired in this build**; the preference exists so a later wiring has a real, default-off gate to check | **Off** |

## Wired events

| Event | Hook point | Category |
| --- | --- | --- |
| Shooting Star received | `sendShootingStar` (after its transaction commits) | Shooting Stars |
| Circle invitation received | `inviteCircleMember` (after commit) | Invitations |
| Group-chat invitation received | `createGroupChat` (each invitee) and `inviteToGroupChat` | Invitations |
| Reconnection request received | `requestReconnect` (after commit) | Invitations |
| New 1:1 message | Firestore trigger `notifyNewDirectMessage` on `messages/{messageId}` | Direct messages |

1:1 messages are written by clients directly under Firestore rules
(there is no send callable), which is why that one event rides a
trigger. The trigger is deliberately narrow: only `messageType ==
'text'`, unsent (`isDeleted != true`), from a real member (never
`senderUid == 'system'`) of an active two-person conversation.
Declines never notify anywhere: `respondToReconnect` has no hook, by
design (§5b silence).

## Send-time gates (all server-side, in the send helper)

Every send evaluates, in order:

1. **Emulator mode** — see below. Absolute: nothing sends.
2. **Recipient standing** — the recipient's `users/{uid}` must be an
   active, compliant member *at send time*.
3. **Preference** — the recipient's category toggle must be on.
4. **Live blocks** — no `blocks/{a}_{b}` or `blocks/{b}_{a}` doc may
   exist for the pair *at send time*. An event created before a
   block therefore never notifies after it (this matters most on the
   asynchronous message-trigger path).
5. **Devices** — a member with no registered tokens is a silent
   no-op.

On FCM errors, tokens failing with
`messaging/registration-token-not-registered` or
`messaging/invalid-registration-token` are pruned from the record;
any other error leaves the token in place. The helper never throws —
a push failure can never fail the user action that caused the event.

## Emulator safety (mandatory)

The send helper checks `process.env.FUNCTIONS_EMULATOR === 'true'`
as its first gate, before any FCM call exists. In the emulator the
send is logged (`[push] emulator mode: skipped …`) and skipped. The
founder's home rig runs the whole backend in the emulator, so no
wired callable can break there or fire a real push from a fixture
event. The ordering is pinned by the contract test.

## Payload discipline

Title/body carry the sender's **name plus what happened** —
"{Name} sent you a Shooting Star", "{Name} invited you to {Circle}",
"New message from {Name}" — and **never a message body or any other
user-generated text**. The direct-message payload builder has no text
parameter at all, so message content cannot reach a lock screen by
construction. The data payload carries routing ids only (`type` +
the ids the client needs to open the right screen). One disclosed
exception: the direct-message data payload also carries
`otherDisplayName` — the chat screen's constructor requires the
peer's name for its header, and it is the same name the notification
itself displays, so it discloses nothing beyond the lock screen.
Nothing in any payload carries relationship structure, linkedUid, or
third-party information (§2D).

## Client behavior

- **Permission is consent-first.** Nothing prompts on first launch
  or on any feature surface. The only request path is the
  notifications settings screen's **Enable notifications** action
  (`PushNotificationService.requestPermissionAndSync`). Token sync at
  shell startup happens only when permission is *already* granted;
  token rotations are followed via `onTokenRefresh`.
- **Taps deep-link.** Background taps (`onMessageOpenedApp`) and
  terminated launches (`getInitialMessage`) resolve through
  `routeForPushData`: Shooting Star → Discover; Circle invite → My
  Circle; group invite → Messages; reconnection request → Profile +
  Past Connections; direct message → Messages + the conversation.
  Unknown or incomplete payloads simply open the app.
- **Foreground arrivals display nothing.** While the member is in
  the app, the existing in-app banners already surface these events;
  there is deliberately no foreground push UI and no background
  message handler (all sends carry a notification payload, so the OS
  presents them; taps route through the main isolate).
- **Sign-out unregisters.** Both sign-out paths (AuthService and the
  Profile screen) call `unregisterCurrentDevice` first: the callable
  removes the token from the member's record and the device token is
  deleted, so a different member signing in on the same device never
  receives the previous member's pushes. The unregister callable is
  intentionally not gated on member standing — a member must always
  be able to stop notifications to their own device.

## Platform configuration

- **iOS (committed):** `Runner.entitlements` carries
  `aps-environment = development`; `Info.plist` carries the
  `remote-notification` background mode. No AppDelegate change is
  needed — the plugin registrant wires FCM.
- **Android:** no manifest change — firebase_messaging's library
  manifest supplies the FCM service and the POST_NOTIFICATIONS
  permission; the runtime permission is requested in-app on Android
  13+ through the same settings-screen flow.

## Founder-side steps (outside the code)

1. **APNs key (required for iPhone delivery).** Firebase Console →
   Project Settings → Cloud Messaging → Apple app configuration:
   upload an APNs authentication key (.p8) with its Key ID and the
   Apple Team ID. Until this is done the code is complete but
   **iPhone pushes will not deliver** (Android is unaffected).
   The Apple Developer App ID must also have the Push Notifications
   capability, which the committed entitlement + signing provides.
2. **Local rig caveat.** The founder's test rig carries uncommitted
   emptied iOS entitlements, so a rig-built app may not register for
   remote notifications at all. Restore the committed
   `Runner.entitlements` for any on-device push test. Independently,
   the rig's emulator backend never sends real pushes (by design,
   above) — end-to-end delivery can only be proven against a deployed
   backend with the APNs key in place.
