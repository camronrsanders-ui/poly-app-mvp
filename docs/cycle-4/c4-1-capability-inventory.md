# C4-1 — Connections capability inventory

Cycle 4 spec §1.4 contract: before the Connections tab is removed,
every capability reachable from it is enumerated in code and checked
off against a named new home. This inventory was enumerated from
`lib/screens/connections/connections_screen.dart` as it stood on
main `7e654b21` (the file is deleted in this PR), and each row names
where the diff proves the capability now lives.

Result: **15 / 15 homed** — 13 carried to a named home, 1 removed
under a coordinator ruling (row 9), and the presentation-only parts
of rows 3 and 15 recorded as spec non-carryovers under §1.4.

| # | Capability (as it existed on the Connections tab) | New home | Proof in this diff |
|---|---|---|---|
| 1 | Browse my connections as a list | Everyone roster, **All connections** view (confirmed connections only, across worlds) + **This Circle** view (connections + co-members of the world on stage) | `my_circle_screen.dart` — `_WorldPeopleSheet` segmented views; widget tests pin both views' contents |
| 2 | Search people by name | Roster search, filtering within the active view; empty results name the view ("No one matches in This Circle" / "…in All connections") | `_WorldPeopleSheet` search field + empty states |
| 3 | Spotlight carousel; its "Celebrate" button opens the person's profile | **Presentation only — non-carryover** (§1.4 roster anatomy has no spotlight). Its one action, open-profile, is homed in row 4 | No spotlight code is carried into My Circle; open-profile paths in row 4 |
| 4 | Open a person's profile (Spotlight "Celebrate", card "Profile" quick action, card menu "View profile") | Roster row (This Circle: tap focuses, focus panel "View" opens the profile; All connections: tap opens the profile), focus panel "View", orbit tap — all unchanged paths | `my_circle_screen.dart` `_openProfile`; `profile_detail_screen.dart` |
| 5 | Message a connection (card "Message" quick action, card menu "Open chat") — the only conversation-start path in the app was `ConnectionsScreen._openChat`, sole call site of `MessagingService.ensureConversation` | **Ruling 1:** the person's **profile** — a Message action shown only for confirmed connections, reusing a trusted existing `conversationId` first, then the same `MessagingService.ensureConversation` path. The focus-panel "Message" button remains C4-3 (gated) and is **not** built here | `profile_detail_screen.dart` `_message()`; Ruling 1 widget-test matrix (connection with/without conversation sees it; co-member and Discover candidate see neither) |
| 6 | End / remove a connection (card menu "End connection", with its confirm dialog) | **Ruling 1:** the person's **profile** — an End connection action shown only for confirmed connections, with the same confirm-dialog words and the same `ConnectionService.endConnection` call. (ChatScreen's own menu entry is untouched.) | `profile_detail_screen.dart` `_endConnection()` |
| 7 | See how someone is connected to me | Roster row subtitle — basis first segment (Cycle 2 copy, identical in both views: "Connected to you" / "In {Circle name} with you · Not connected to you") + focus panel basis line | `_WorldPeopleSheet._detail`, `_basisLine` (unchanged Cycle 2 code) |
| 8 | Respond to Circle invitations | Pinned invitation notice directly under the My Circle header (every state and world, inline Accept/Decline, stack capped at 3 rows with "See all") + the roster's Invitations section with the same actions; one model, acting in either updates both | `_CircleInvitationNotice`, `_WorldPeopleSheet` Invitations section, `_respondToCircleInvitation` |
| 9 | "Check in" quick action on the card (routed to the chat) | **Ruling 2 — removed with the tab**, per §5.3.2: check-ins live in the conversation; out-of-conversation entry points are removed. The check-in card inside the chat is untouched. C4-7 keeps its remaining scope (card header copy + explainer) — not done here | No check-in action exists in My Circle or on the profile; `chat_screen.dart` / `check_in_card.dart` unchanged |
| 10 | Find people (header icon, "Build your circle with intention" banner button, empty-state "Discover people") | My Circle zero-connection state "Find people" primary (unchanged, §1.9) + Discover tab | `_EmptyUniverse`, shell `onFindPeople` wiring (unchanged) |
| 11 | Safety Center access (header shield) | My Circle header shield (unchanged) + shell app-bar shield on Messages/Profile | `_SpatialHeader`, `_EmptyUniverse`, `main_shell.dart` |
| 12 | Refresh the list (pull-to-refresh; reload after chat, after a block from profile, after ending a connection) | Shell entry-refresh now extends to My Circle: entering (or reselecting) My Circle rebuilds it, refreshing connections/invitations/Circles with PR #96's semantics; blocked/ended filtering is not weakened. My Circle's own reload paths are unchanged | `main_shell.dart` `_buildEntryPage` (My Circle keyed like Discover/Messages); `_openProfile` reloads on `blocked` and now also on `ended` |
| 13 | Error state with "Try again" | My Circle load error with "Reload My Circle" (unchanged) | `_UniverseError` |
| 14 | Empty state for a person with no connections | My Circle zero-connection state (unchanged structure, §1.9): "Your universe is waiting", Find people primary, "Create a Circle" outlined exactly as today, Manage relationships secondary, Archived Circles for owners, Safety shield — **plus** the pinned invitation notice above it when an invitation exists | `_EmptyUniverse` + `_CircleInvitationNotice` |
| 15 | Person facts on the card: photo, name, location, relationship status, interest/intention tags; relative-time ("… ago") and "Moment" text ("Your conversation is open" / "You chose each other"); "Most recent" ordering | Photo · wrapping name · subtitle = basis · their relationship style · location (empty segments omitted) in the roster row and the focus panel; full facts on the profile. **Non-carryovers under §1.4:** the relative-time/"Moment" text and activity ordering — the roster carries no presence/activity data and no activity ordering | `_WorldPeopleSheet._detail`, `_FocusedPersonGlass`, `profile_detail_screen.dart` |

## Rulings recorded

- **Ruling 1 (inventory gaps 1 + 2):** §1.4 assigned Message and
  End connection to "the profile (as today)", but the profile had
  neither action — both lived only on Connections. This build adds
  both to `ProfileDetailScreen`, shown **only** for confirmed
  connections. The confirmed-connection signal is never guessed
  from `conversationId` (a co-member's member record and a
  connection-without-conversation record are indistinguishable
  that way): callers that know it — My Circle, from the same
  connections list / Cycle 2 topology derivation the roster uses —
  pass `isConfirmedConnection` in.
- **Ruling 2 (inventory gap 3):** the Connections cards' "Check in"
  quick action is removed with the tab, per §5.3.2 (row 9).
- **Ruling 3 (copy):** the Messages empty-conversations copy no
  longer points at the removed tab: "When you connect with someone,
  start a chat from My Circle." (`messages_screen.dart`)

## Verify note (§1.9, shared world with no other members)

Today's build (main `7e654b21`) rendered a shared world with no
other members as the Circle name, the line "Just you for now", and
— for the owner — an "Invite people" button; there was no roster
entry point in that state. This build renders the spec copy
"{Circle name} is just you right now." in the stage, and adds an
"Everyone · 0" entry whose roster sheet shows the same line plus
"Invite people" for the owner.
