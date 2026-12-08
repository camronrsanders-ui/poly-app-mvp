import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/messages/chat_screen.dart';
import 'package:polycircle/screens/messages/messages_screen.dart';
import 'package:polycircle/screens/profile/profile_screen.dart';
import 'package:polycircle/services/message_state_service.dart';
import 'package:polycircle/widgets/conversation_space_header.dart';

// Cycle 4 §4 (C4-6) — presence + sent/delivered/read.
//
// The server matrices (every cell of §4.1 and §4.3) are pinned in the
// functions suite against the pure projection module. These widget tests
// pin the client half: presence renders only where §4.1 allows it and
// only as a positive signal, the status word follows the honesty rule,
// and the settings screen carries the plain-word options with the
// privacy defaults.

Map<String, dynamic> _conversation({
  required String uid,
  required String name,
  required String conversationId,
  required int lastMessageAtMs,
}) =>
    <String, dynamic>{
      'uid': uid,
      'displayName': name,
      'conversationId': conversationId,
      'lastMessageAtMs': lastMessageAtMs,
      'lastMessagePreview': 'Hello',
    };

Future<void> _pumpMessages(
  WidgetTester tester, {
  required ActiveNowLoader loadActiveNowUids,
}) async {
  tester.view.physicalSize = const Size(1000, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MessagesScreen(
          loadConnections: () async => [
            _conversation(
              uid: 'alex',
              name: 'Alex',
              conversationId: 'chat-alex',
              lastMessageAtMs: 400,
            ),
            _conversation(
              uid: 'bailey',
              name: 'Bailey',
              conversationId: 'chat-bailey',
              lastMessageAtMs: 300,
            ),
          ],
          loadBlockedUsers: () async => const [],
          openConversation: (
              {required conversationId,
              required otherUid,
              required otherDisplayName}) async {},
          loadActiveNowUids: loadActiveNowUids,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('§4.1 presence in the conversation list', () {
    testWidgets('an entitled-and-active peer shows dot plus the words',
        (tester) async {
      await _pumpMessages(
        tester,
        loadActiveNowUids: (uids) async => {'alex'},
      );
      expect(find.text('Active now'), findsOneWidget);
      // The words belong to Alex's row only: Bailey, absent from the
      // projection, gets no signal of any kind. Rows sort newest first,
      // so the presence line must sit between Alex's name and Bailey's.
      final activeNowY = tester.getCenter(find.text('Active now')).dy;
      final alexY = tester.getCenter(find.text('Alex')).dy;
      final baileyY = tester.getCenter(find.text('Bailey')).dy;
      expect(activeNowY, greaterThan(alexY));
      expect(activeNowY, lessThan(baileyY));
      // Never "Online", never a last-seen time.
      expect(find.textContaining('Online'), findsNothing);
      expect(find.textContaining('last seen'), findsNothing);
    });

    testWidgets('an empty projection shows no presence anywhere',
        (tester) async {
      await _pumpMessages(
        tester,
        loadActiveNowUids: (uids) async => const {},
      );
      expect(find.text('Active now'), findsNothing);
    });
  });

  group('§4.1 presence in the conversation header', () {
    testWidgets('active peer: dot plus words replace the tagline',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ConversationSpaceHeader(
              otherDisplayName: 'Alex',
              peerActiveNow: true,
            ),
          ),
        ),
      );
      expect(find.text('Active now'), findsOneWidget);
      expect(
        find.byKey(const Key('conversation-presence-dot')),
        findsOneWidget,
      );
    });

    testWidgets('inactive or non-entitled peer: the header says nothing',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ConversationSpaceHeader(otherDisplayName: 'Alex'),
          ),
        ),
      );
      expect(find.text('Active now'), findsNothing);
      expect(
        find.byKey(const Key('conversation-presence-dot')),
        findsNothing,
      );
      expect(find.textContaining('Create a world together'), findsOneWidget);
    });
  });

  group('§4.2 Sent/Delivered honesty', () {
    test('with no delivery verification the word is Sent, never Delivered', () {
      // No projection at all (peer state not loaded / nothing verified).
      expect(latestSentStatusWord(null), 'Sent');
      expect(latestSentStatusWord('sent'), 'Sent');
      // Junk from a future or faulty payload still cannot mint Delivered.
      expect(latestSentStatusWord(''), 'Sent');
      expect(latestSentStatusWord('delivered-ish'), 'Sent');
    });

    test('Delivered and Read appear only on an explicit projection', () {
      expect(latestSentStatusWord('delivered'), 'Delivered');
      expect(latestSentStatusWord('read'), 'Read');
    });

    test('peer state parsing fails closed', () {
      const empty = ConversationPeerState();
      expect(empty.peerActiveNow, isFalse);
      expect(empty.latestSentState, isNull);
      final junk = ConversationPeerState.fromMap(const {
        'peerActiveNow': 'yes',
        'latestSentState': 'seen',
      });
      expect(junk.peerActiveNow, isFalse);
      expect(junk.latestSentState, isNull);
    });
  });

  group('§4.4 a failed peer-state refresh clears the cached projection', () {
    testWidgets(
        'presence from a successful refresh is gone after a failing one',
        (tester) async {
      var loaderCalls = 0;
      Future<ConversationPeerState> loader(String conversationId) async {
        loaderCalls += 1;
        if (loaderCalls == 1) {
          return const ConversationPeerState(
            peerActiveNow: true,
            latestSentMessageId: 'own-message-1',
            latestSentState: 'read',
          );
        }
        // The server's post-block answer: permission-denied across the
        // block (§4.4). Any throw must fail the cache closed.
        throw StateError('permission-denied');
      }

      await tester.pumpWidget(
        MaterialApp(
          home: ChatScreen.test(
            conversationId: 'chat-alex',
            otherUid: 'alex',
            otherDisplayName: 'Alex',
            currentUid: 'member-1',
            sendAction: ({required conversationId, required text}) async {},
            endConnectionAction: (otherUid) async {},
            blockAction: (otherUid) async {},
            reportAction: ({
              required reportedUid,
              required reason,
              required details,
              required contentType,
              contentId,
              conversationId,
            }) async {},
            peerStateLoader: loader,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The successful refresh renders presence, and its projection
      // carries the elevated 'read' state for the latest sent message.
      expect(loaderCalls, 1);
      expect(find.text('Active now'), findsOneWidget);
      expect(
        find.byKey(const Key('conversation-presence-dot')),
        findsOneWidget,
      );

      // Sending triggers the next refresh (forced), which now fails.
      await tester.enterText(
        find.byKey(const Key('conversation-message-composer')),
        'Hello again',
      );
      await tester.pump();
      await tester.tap(find.byTooltip('Send message'));
      await tester.pumpAndSettle();

      expect(loaderCalls, greaterThanOrEqualTo(2));
      // The stale cache is gone: no presence signal of any kind, and no
      // elevated status word anywhere. Presence and the status line
      // read from the single _peerState, so its reset to the empty
      // floor is what removes both — the latest sent message can only
      // read "Sent" again.
      expect(find.text('Active now'), findsNothing);
      expect(
        find.byKey(const Key('conversation-presence-dot')),
        findsNothing,
      );
      expect(find.text('Read'), findsNothing);
      expect(find.text('Delivered'), findsNothing);
      // The failed projection never blocked the chat itself.
      expect(find.text('Start your conversation'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('§4 peer state refreshes while the chat sits open', () {
    testWidgets('the foreground timer re-reads the projection on the interval',
        (tester) async {
      var loaderCalls = 0;
      Future<ConversationPeerState> loader(String conversationId) async {
        loaderCalls += 1;
        if (loaderCalls == 1) {
          // Sent floor: no presence, no elevated status.
          return const ConversationPeerState();
        }
        // The peer's side has since acked / become active; only a
        // re-read can learn that — the receipts collection is not
        // client-listenable.
        return const ConversationPeerState(peerActiveNow: true);
      }

      await tester.pumpWidget(
        MaterialApp(
          home: ChatScreen.test(
            conversationId: 'chat-alex',
            otherUid: 'alex',
            otherDisplayName: 'Alex',
            currentUid: 'member-1',
            sendAction: ({required conversationId, required text}) async {},
            endConnectionAction: (otherUid) async {},
            blockAction: (otherUid) async {},
            reportAction: ({
              required reportedUid,
              required reason,
              required details,
              required contentType,
              contentId,
              conversationId,
            }) async {},
            peerStateLoader: loader,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(loaderCalls, 1);
      expect(find.text('Active now'), findsNothing);

      // No send, no navigation, no lifecycle event: advancing fake
      // time by the refresh interval alone must re-run the loader.
      // On the pre-fix code there is no timer, so the loader is never
      // called again and presence never appears.
      await tester.pump(const Duration(seconds: 20));
      await tester.pump();

      expect(loaderCalls, 2);
      expect(find.text('Active now'), findsOneWidget);
      expect(
        find.byKey(const Key('conversation-presence-dot')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('§4.4/§4.5 polling hygiene (observer audit, Dec 2026)', () {
    // The observer audit's corrections to the §4 client: a transient
    // refresh failure must NOT wipe the last good projection (only a
    // confirmed authorization change may — the §4.4 group above), and
    // the foreground timer may only poll while the chat route is the
    // visible one, never stacking fetches.

    Widget chatWithLoader(ChatPeerStateLoader loader) {
      return ChatScreen.test(
        conversationId: 'chat-alex',
        otherUid: 'alex',
        otherDisplayName: 'Alex',
        currentUid: 'member-1',
        sendAction: ({required conversationId, required text}) async {},
        endConnectionAction: (otherUid) async {},
        blockAction: (otherUid) async {},
        reportAction: ({
          required reportedUid,
          required reason,
          required details,
          required contentType,
          contentId,
          conversationId,
        }) async {},
        peerStateLoader: loader,
      );
    }

    Future<void> pumpChatWithLoader(
      WidgetTester tester, {
      required ChatPeerStateLoader loader,
    }) async {
      await tester.pumpWidget(
        MaterialApp(home: chatWithLoader(loader)),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('a transient failure keeps the last good projection',
        (tester) async {
      var loaderCalls = 0;
      Future<ConversationPeerState> loader(String conversationId) async {
        loaderCalls += 1;
        if (loaderCalls == 1) {
          return const ConversationPeerState(
            peerActiveNow: true,
            latestSentMessageId: 'own-message-1',
            latestSentState: 'read',
          );
        }
        // A network blip — not an authorization change.
        throw StateError('unavailable: connection reset');
      }

      await pumpChatWithLoader(tester, loader: loader);
      expect(loaderCalls, 1);
      expect(find.text('Active now'), findsOneWidget);

      // Sending triggers the next refresh (forced), which now fails
      // transiently. The truthful projection from the successful
      // read must survive it: no flicker of presence, no drop of a
      // verified status back to the floor.
      await tester.enterText(
        find.byKey(const Key('conversation-message-composer')),
        'Hello again',
      );
      await tester.pump();
      await tester.tap(find.byTooltip('Send message'));
      await tester.pumpAndSettle();

      expect(loaderCalls, greaterThanOrEqualTo(2));
      expect(find.text('Active now'), findsOneWidget);
      expect(
        find.byKey(const Key('conversation-presence-dot')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('polling pauses while the chat route is covered',
        (tester) async {
      var loaderCalls = 0;
      Future<ConversationPeerState> loader(String conversationId) async {
        loaderCalls += 1;
        return ConversationPeerState(peerActiveNow: loaderCalls > 1);
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => chatWithLoader(loader),
                    ),
                  ),
                  child: const Text('Open chat'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open chat'));
      await tester.pumpAndSettle();

      expect(loaderCalls, 1);
      expect(find.text('Active now'), findsNothing);

      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      final coverRoute = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(
          body: Center(child: Text('Cover')),
        ),
      );
      unawaited(nav.push(coverRoute));
      await tester.pumpAndSettle();
      expect(find.text('Cover'), findsOneWidget);

      // Two refresh intervals pass with the chat covered: the timer
      // may tick, but no fetch may run for a screen nobody is
      // looking at.
      await tester.pump(const Duration(seconds: 20));
      await tester.pump(const Duration(seconds: 20));
      await tester.pump();
      expect(loaderCalls, 1);

      // Back on the chat, the next interval fetches again.
      nav.pop();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 20));
      await tester.pump();
      expect(loaderCalls, 2);
      expect(find.text('Active now'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('peer-state fetches never overlap', (tester) async {
      var loaderCalls = 0;
      Completer<ConversationPeerState>? pending;
      Future<ConversationPeerState> loader(String conversationId) {
        loaderCalls += 1;
        if (loaderCalls == 1) {
          return Future.value(const ConversationPeerState());
        }
        pending = Completer<ConversationPeerState>();
        return pending!.future;
      }

      await pumpChatWithLoader(tester, loader: loader);
      expect(loaderCalls, 1);

      // The interval starts a fetch that stays in flight.
      await tester.pump(const Duration(seconds: 20));
      await tester.pump();
      expect(loaderCalls, 2);

      // Another interval while it is still running starts nothing.
      await tester.pump(const Duration(seconds: 20));
      await tester.pump();
      expect(loaderCalls, 2);

      // Once it lands, the next interval may fetch again.
      pending!.complete(const ConversationPeerState(peerActiveNow: true));
      await tester.pump();
      await tester.pump();
      expect(find.text('Active now'), findsOneWidget);
      await tester.pump(const Duration(seconds: 20));
      await tester.pump();
      expect(loaderCalls, 3);
      expect(tester.takeException(), isNull);
    });
  });

  group('§4 settings on the Profile screen', () {
    Future<void> pumpProfile(
      WidgetTester tester, {
      required MessagingSettings settings,
      MessagingSettingsSaver? saver,
    }) async {
      tester.view.physicalSize = const Size(1000, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProfileScreen.test(
              currentUid: 'member-1',
              loadProfile: (uid) async => <String, dynamic>{
                'displayName': 'Cam',
                'age': 30,
                'city': 'Somerville',
                'region': 'MA',
                'bio': 'Hello',
                'headline': 'Open connections',
                'genderIdentity': 'Man',
                'pronouns': 'he/him',
                'orientation': 'Gay',
                'relationshipStructure': 'Polyamorous',
                'relationshipStatus': 'Partnered',
                'partnered': true,
                'lookingForNote': 'Community',
                'interests': <String>[],
                'openToConnections': true,
                'profileVisibility': 'public',
                'mapVisibility': 'matches_only',
                'intentionTags': <String>[],
                'ageMin': 25,
                'ageMax': 45,
                'distanceRadius': 25,
                'preferredStructures': <String>[],
                'preferredIntentions': <String>[],
              },
              saveProfile: (uid, values) async {},
              managePhotosAction: () async {},
              signOutAction: () async {},
              deleteAccountAction: () async {},
              loadMessagingSettings: () async => settings,
              saveMessagingSettings: saver ??
                  ({presenceSharing, readReceiptsEnabled}) async =>
                      MessagingSettings(
                        presenceSharing:
                            presenceSharing ?? settings.presenceSharing,
                        readReceiptsEnabled:
                            readReceiptsEnabled ?? settings.readReceiptsEnabled,
                      ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text("Share when I'm active"),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
        'defaults: Nobody + receipts off, with the exact plain-word explainer',
        (tester) async {
      await pumpProfile(tester, settings: const MessagingSettings());
      expect(find.text("Share when I'm active"), findsOneWidget);
      expect(find.text('Nobody'), findsOneWidget);
      expect(find.text('Send read receipts'), findsOneWidget);
      expect(
        find.text(
          "When this is on, people you message can see when you've read "
          "their messages — and you can see when they've read yours. "
          "It's always both ways.",
        ),
        findsOneWidget,
      );
      final switchTile = tester.widget<SwitchListTile>(
        find.widgetWithText(SwitchListTile, 'Send read receipts'),
      );
      expect(switchTile.value, isFalse);
    });

    testWidgets('stored settings render: My connections + receipts on',
        (tester) async {
      await pumpProfile(
        tester,
        settings: const MessagingSettings(
          presenceSharing: 'connections',
          readReceiptsEnabled: true,
        ),
      );
      expect(find.text('My connections'), findsOneWidget);
      final switchTile = tester.widget<SwitchListTile>(
        find.widgetWithText(SwitchListTile, 'Send read receipts'),
      );
      expect(switchTile.value, isTrue);
    });

    testWidgets(
        'a failed settings load shows an unavailable state, not defaults',
        (tester) async {
      var loaderCalls = 0;
      tester.view.physicalSize = const Size(1000, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProfileScreen.test(
              currentUid: 'member-1',
              loadProfile: (uid) async => <String, dynamic>{
                'displayName': 'Cam',
                'age': 30,
              },
              saveProfile: (uid, values) async {},
              managePhotosAction: () async {},
              signOutAction: () async {},
              deleteAccountAction: () async {},
              loadMessagingSettings: () async {
                loaderCalls += 1;
                if (loaderCalls == 1) {
                  throw StateError('settings unavailable');
                }
                return const MessagingSettings(
                  presenceSharing: 'connections',
                  readReceiptsEnabled: true,
                );
              },
              saveMessagingSettings: (
                      {presenceSharing, readReceiptsEnabled}) async =>
                  const MessagingSettings(
                presenceSharing: 'connections',
                readReceiptsEnabled: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text("Couldn't load your messaging settings."),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      // The defaults are NOT presented as the member's settings:
      // neither selector value nor the receipts switch is on screen.
      expect(loaderCalls, 1);
      expect(
        find.text("Couldn't load your messaging settings."),
        findsOneWidget,
      );
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Nobody'), findsNothing);
      expect(find.text('My connections'), findsNothing);
      expect(
        find.widgetWithText(SwitchListTile, 'Send read receipts'),
        findsNothing,
      );

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      // The retry renders the member's real saved values.
      expect(loaderCalls, 2);
      expect(
        find.text("Couldn't load your messaging settings."),
        findsNothing,
      );
      expect(find.text('My connections'), findsOneWidget);
      final switchTile = tester.widget<SwitchListTile>(
        find.widgetWithText(SwitchListTile, 'Send read receipts'),
      );
      expect(switchTile.value, isTrue);
    });

    testWidgets('flipping the receipts switch saves through the seam',
        (tester) async {
      bool? savedReceipts;
      await pumpProfile(
        tester,
        settings: const MessagingSettings(),
        saver: ({presenceSharing, readReceiptsEnabled}) async {
          savedReceipts = readReceiptsEnabled;
          return MessagingSettings(
            readReceiptsEnabled: readReceiptsEnabled ?? false,
          );
        },
      );
      await tester.tap(
        find.widgetWithText(SwitchListTile, 'Send read receipts'),
      );
      await tester.pumpAndSettle();
      expect(savedReceipts, isTrue);
    });
  });
}
