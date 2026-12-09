import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/messages/messages_screen.dart';
import 'package:polycircle/services/group_messaging_service.dart';
import 'package:polycircle/services/profile_media_service.dart';

Future<void> pumpMessages(
  WidgetTester tester, {
  required ConversationListLoader loadConnections,
  required ConversationListLoader loadBlockedUsers,
  OpenConversationAction? openConversation,
  EnsureConversationAction? ensureConversation,
  PickerPhotoLoader? loadVisiblePhotos,
  GroupConversationListLoader? loadGroupConversations,
}) async {
  tester.view.physicalSize = const Size(1000, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MessagesScreen(
          loadConnections: loadConnections,
          loadBlockedUsers: loadBlockedUsers,
          openConversation: openConversation,
          ensureConversation: ensureConversation,
          loadVisiblePhotos:
              loadVisiblePhotos ?? (_) async => const <VisibleProfilePhoto>[],
          loadGroupConversations: loadGroupConversations,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Map<String, dynamic> connection({
  required String uid,
  required String name,
  String? conversationId,
  bool? active,
}) =>
    <String, dynamic>{
      'uid': uid,
      'displayName': name,
      if (conversationId != null) 'conversationId': conversationId,
      if (active != null) 'active': active,
    };

Map<String, dynamic> conversation({
  required String uid,
  required String name,
  required String conversationId,
  required int lastMessageAtMs,
  String preview = 'Hello',
}) =>
    <String, dynamic>{
      'uid': uid,
      'displayName': name,
      'conversationId': conversationId,
      'lastMessageAtMs': lastMessageAtMs,
      'lastMessagePreview': preview,
    };

/// The photo URL rendered inside the conversation row for [name], or
/// null when that row currently shows its initial fallback instead of
/// a photo. The row's semantics label (`Conversation with <name>, …`)
/// scopes the search to exactly one row, so a photo carried by a
/// reused row element is attributed to the name it sits beside.
String? photoUrlBeside(WidgetTester tester, String name) {
  final row = find.byWidgetPredicate(
    (widget) =>
        widget is Semantics &&
        (widget.properties.label?.startsWith('Conversation with $name') ??
            false),
  );
  final images = find.descendant(of: row, matching: find.byType(Image));
  if (images.evaluate().isEmpty) return null;
  final image = tester.widget<Image>(images.first);
  final provider = image.image;
  final networkImage = provider is ResizeImage
      ? provider.imageProvider as NetworkImage
      : provider as NetworkImage;
  return networkImage.url;
}

/// Pulls the conversation list to refresh and pumps until [landed]
/// reports the reload has swapped the list. The old list stays on
/// screen while the reload is in flight, so the condition must be
/// one only the new list can satisfy — a name that was already
/// visible proves nothing.
Future<void> pullToRefreshUntil(
  WidgetTester tester, {
  required bool Function() landed,
  required String description,
}) async {
  await tester.drag(find.byType(ListView), const Offset(0, 500));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  for (var i = 0; i < 20; i++) {
    if (landed()) return;
    await tester.pump(const Duration(milliseconds: 100));
  }
  fail('Timed out waiting for $description after pull-to-refresh');
}

void main() {
  testWidgets(
    'conversation list filters blocked or malformed rows and sorts newest first',
    (tester) async {
      await pumpMessages(
        tester,
        loadConnections: () async => [
          conversation(
            uid: 'alex',
            name: 'Alex',
            conversationId: 'chat-alex',
            lastMessageAtMs: 100,
          ),
          conversation(
            uid: 'bailey',
            name: 'Bailey',
            conversationId: 'chat-bailey',
            lastMessageAtMs: 400,
          ),
          conversation(
            uid: 'devon',
            name: 'Devon',
            conversationId: 'chat-devon',
            lastMessageAtMs: 300,
          ),
          <String, dynamic>{
            'uid': 'casey',
            'displayName': 'Casey',
            'lastMessageAtMs': 500,
          },
        ],
        loadBlockedUsers: () async => [
          <String, dynamic>{'blockedUid': 'bailey'},
        ],
      );

      expect(find.text('Bailey'), findsNothing);
      expect(find.text('Casey'), findsNothing);
      expect(find.text('Alex'), findsOneWidget);
      expect(find.text('Devon'), findsOneWidget);

      final devonY = tester.getTopLeft(find.text('Devon')).dy;
      final alexY = tester.getTopLeft(find.text('Alex')).dy;
      expect(devonY, lessThan(alexY));
    },
  );

  testWidgets(
    'tapping a conversation opens the exact target and refreshes on return',
    (tester) async {
      var loadCalls = 0;
      String? openedConversationId;
      String? openedUid;
      String? openedName;

      await pumpMessages(
        tester,
        loadConnections: () async {
          loadCalls += 1;
          return [
            conversation(
              uid: 'alex',
              name: 'Alex',
              conversationId: 'chat-alex',
              lastMessageAtMs: 100,
            ),
          ];
        },
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
        openConversation: ({
          required conversationId,
          required otherUid,
          required otherDisplayName,
        }) async {
          openedConversationId = conversationId;
          openedUid = otherUid;
          openedName = otherDisplayName;
        },
      );

      await tester.tap(find.text('Alex'));
      await tester.pumpAndSettle();

      expect(openedConversationId, 'chat-alex');
      expect(openedUid, 'alex');
      expect(openedName, 'Alex');
      expect(loadCalls, 2);
    },
  );

  testWidgets(
    'failed load exposes a working retry action',
    (tester) async {
      var attempts = 0;

      await pumpMessages(
        tester,
        loadConnections: () async {
          attempts += 1;
          if (attempts == 1) {
            throw StateError('temporary load failure');
          }
          return [
            conversation(
              uid: 'alex',
              name: 'Alex',
              conversationId: 'chat-alex',
              lastMessageAtMs: 100,
            ),
          ];
        },
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
      );

      expect(find.text('Could not load conversations'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);

      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();

      expect(attempts, 2);
      expect(find.text('Alex'), findsOneWidget);
      expect(find.text('Could not load conversations'), findsNothing);
    },
  );

  testWidgets(
    'empty conversation state remains refreshable',
    (tester) async {
      var loads = 0;

      await pumpMessages(
        tester,
        loadConnections: () async {
          loads += 1;
          return const <Map<String, dynamic>>[];
        },
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
      );

      expect(find.text('No conversations yet'), findsOneWidget);

      await tester.drag(find.byType(ListView), const Offset(0, 500));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(loads, greaterThanOrEqualTo(2));
    },
  );

  testWidgets(
    'new message entry is labelled and visible with existing conversations',
    (tester) async {
      await pumpMessages(
        tester,
        loadConnections: () async => [
          conversation(
            uid: 'alex',
            name: 'Alex',
            conversationId: 'chat-alex',
            lastMessageAtMs: 100,
          ),
        ],
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
      );

      expect(find.text('New message'), findsOneWidget);
      expect(find.byIcon(Icons.edit_rounded), findsOneWidget);
    },
  );

  testWidgets(
    'new message entry is reachable when the conversation list is empty',
    (tester) async {
      await pumpMessages(
        tester,
        loadConnections: () async => [
          connection(uid: 'alex', name: 'Alex'),
        ],
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
      );

      expect(find.text('No conversations yet'), findsOneWidget);
      expect(find.text('New message'), findsOneWidget);
    },
  );

  testWidgets(
    'picker lists a confirmed connection and creates its conversation once',
    (tester) async {
      final ensured = <String>[];
      String? openedConversationId;
      String? openedUid;

      await pumpMessages(
        tester,
        loadConnections: () async => [
          connection(uid: 'alex', name: 'Alex'),
        ],
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
        ensureConversation: (otherUid) async {
          ensured.add(otherUid);
          return 'chat-new';
        },
        openConversation: ({
          required conversationId,
          required otherUid,
          required otherDisplayName,
        }) async {
          openedConversationId = conversationId;
          openedUid = otherUid;
        },
      );

      await tester.tap(find.text('New message'));
      await tester.pumpAndSettle();

      expect(find.text('Alex'), findsOneWidget);
      expect(find.text('Connected to you'), findsOneWidget);

      await tester.tap(find.text('Alex'));
      await tester.pumpAndSettle();

      expect(ensured, ['alex']);
      expect(openedConversationId, 'chat-new');
      expect(openedUid, 'alex');
    },
  );

  testWidgets(
    'picker reuses an existing conversation instead of creating a duplicate',
    (tester) async {
      var ensureCalls = 0;
      final opened = <String>[];

      await pumpMessages(
        tester,
        loadConnections: () async => [
          connection(uid: 'alex', name: 'Alex', conversationId: 'chat-alex'),
        ],
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
        ensureConversation: (otherUid) async {
          ensureCalls += 1;
          return 'chat-duplicate';
        },
        openConversation: ({
          required conversationId,
          required otherUid,
          required otherDisplayName,
        }) async {
          opened.add(conversationId);
        },
      );

      await tester.tap(find.text('New message'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Alex').last);
      await tester.pumpAndSettle();

      expect(ensureCalls, 0);
      expect(opened, ['chat-alex']);
    },
  );

  testWidgets(
    'picker hides blocked and ended connections',
    (tester) async {
      await pumpMessages(
        tester,
        loadConnections: () async => [
          connection(uid: 'alex', name: 'Alex'),
          connection(uid: 'bailey', name: 'Bailey'),
          connection(uid: 'casey', name: 'Casey', active: false),
        ],
        loadBlockedUsers: () async => [
          <String, dynamic>{'blockedUid': 'bailey'},
        ],
      );

      await tester.tap(find.text('New message'));
      await tester.pumpAndSettle();

      expect(find.text('Alex'), findsOneWidget);
      expect(find.text('Bailey'), findsNothing);
      expect(find.text('Casey'), findsNothing);
    },
  );

  testWidgets(
    'picker says so honestly when there are no connections yet',
    (tester) async {
      await pumpMessages(
        tester,
        loadConnections: () async => const <Map<String, dynamic>>[],
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
      );

      await tester.tap(find.text('New message'));
      await tester.pumpAndSettle();

      expect(find.text('No connections yet'), findsOneWidget);
      expect(find.textContaining('Discover or My Circle'), findsOneWidget);
    },
  );

  testWidgets(
    'picker says so honestly when every connection is blocked or ended',
    (tester) async {
      await pumpMessages(
        tester,
        loadConnections: () async => [
          connection(uid: 'bailey', name: 'Bailey'),
          connection(uid: 'casey', name: 'Casey', active: false),
        ],
        loadBlockedUsers: () async => [
          <String, dynamic>{'blockedUid': 'bailey'},
        ],
      );

      await tester.tap(find.text('New message'));
      await tester.pumpAndSettle();

      expect(find.text('No one available to message'), findsOneWidget);
      expect(
        find.text('Blocked or ended connections do not appear here.'),
        findsOneWidget,
      );
      expect(find.text('Bailey'), findsNothing);
      expect(find.text('Casey'), findsNothing);
    },
  );

  testWidgets(
    'picker load failure exposes a working retry action',
    (tester) async {
      var attempts = 0;

      await pumpMessages(
        tester,
        loadConnections: () async {
          attempts += 1;
          // Call 1 feeds the conversation list and succeeds. Call 2
          // feeds the picker and fails; its retry (call 3) succeeds.
          if (attempts == 2) {
            throw StateError('temporary load failure');
          }
          return [
            connection(uid: 'alex', name: 'Alex'),
          ];
        },
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
      );

      await tester.tap(find.text('New message'));
      await tester.pumpAndSettle();

      expect(find.text('Could not load your connections'), findsOneWidget);
      expect(find.text('Alex'), findsNothing);

      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();

      expect(attempts, 3);
      expect(find.text('Alex'), findsOneWidget);
    },
  );

  testWidgets(
    'one-to-one conversation row shows the other member\'s photo',
    (tester) async {
      final photoRequests = <String>[];

      await pumpMessages(
        tester,
        loadConnections: () async => [
          conversation(
            uid: 'alex',
            name: 'Alex',
            conversationId: 'chat-alex',
            lastMessageAtMs: 100,
          ),
        ],
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
        loadVisiblePhotos: (ownerUid) async {
          photoRequests.add(ownerUid);
          return [
            VisibleProfilePhoto(
              photoId: 'photo-alex',
              url: Uri.parse('https://example.com/alex.jpg'),
            ),
          ];
        },
      );

      // The row asked the photo loader for the other member, and
      // renders that photo as the row's face. The row's cacheWidth
      // wraps the network provider in a ResizeImage, so unwrap it.
      expect(photoRequests, ['alex']);
      final image = tester.widget<Image>(find.byType(Image));
      final provider = image.image;
      final networkImage = provider is ResizeImage
          ? provider.imageProvider as NetworkImage
          : provider as NetworkImage;
      expect(networkImage.url, 'https://example.com/alex.jpg');
    },
  );

  testWidgets(
    'one-to-one conversation row keeps the initial when there is no photo',
    (tester) async {
      final photoRequests = <String>[];

      await pumpMessages(
        tester,
        loadConnections: () async => [
          conversation(
            uid: 'alex',
            name: 'Alex',
            conversationId: 'chat-alex',
            lastMessageAtMs: 100,
          ),
        ],
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
        loadVisiblePhotos: (ownerUid) async {
          photoRequests.add(ownerUid);
          return const <VisibleProfilePhoto>[];
        },
      );

      // The lookup still happens; an empty result keeps the
      // initial-letter gradient rather than a blank or broken face.
      expect(photoRequests, ['alex']);
      expect(find.byType(Image), findsNothing);
      expect(find.text('A'), findsOneWidget);
    },
  );

  testWidgets(
    'refreshing the conversation list re-resolves row photos',
    (tester) async {
      final photoRequests = <String>[];

      await pumpMessages(
        tester,
        loadConnections: () async => [
          conversation(
            uid: 'alex',
            name: 'Alex',
            conversationId: 'chat-alex',
            lastMessageAtMs: 100,
          ),
        ],
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
        loadVisiblePhotos: (ownerUid) async {
          photoRequests.add(ownerUid);
          return [
            VisibleProfilePhoto(
              photoId: 'photo-alex',
              url: Uri.parse('https://example.com/alex.jpg'),
            ),
          ];
        },
      );

      expect(photoRequests, ['alex']);

      // Pull to refresh. The reload must not reuse the first load's
      // photo lookup: the backend signs photo URLs for 120 seconds,
      // so a cached lookup would leave the row holding a dead URL.
      await tester.drag(find.byType(ListView), const Offset(0, 500));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(photoRequests, ['alex', 'alex']);
    },
  );

  testWidgets(
    'group conversation rows never look up a photo',
    (tester) async {
      final photoRequests = <String>[];

      await pumpMessages(
        tester,
        loadConnections: () async => const <Map<String, dynamic>>[],
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
        loadVisiblePhotos: (ownerUid) async {
          photoRequests.add(ownerUid);
          return [
            VisibleProfilePhoto(
              photoId: 'photo-group',
              url: Uri.parse('https://example.com/group.jpg'),
            ),
          ];
        },
        loadGroupConversations: () async => const [
          GroupConversationSummary(
            kind: 'group',
            conversationId: '',
            circleId: '',
            groupId: 'group-1',
            title: 'Weekend Crew',
            memberCount: 3,
            lastMessageAtMs: 200,
            lastMessagePreview: 'See you Saturday',
          ),
        ],
      );

      // No single face stands for a group: the row keeps its
      // initial and the photo loader is never consulted for it.
      expect(find.text('Weekend Crew'), findsOneWidget);
      expect(photoRequests, isEmpty);
      expect(find.byType(Image), findsNothing);
      expect(find.text('W'), findsOneWidget);
    },
  );

  testWidgets(
    'refresh replacing a conversation never shows the previous '
    'member\'s photo beside the new name',
    (tester) async {
      var loadCount = 0;
      final photoRequests = <String>[];
      final baileyPhoto = Completer<List<VisibleProfilePhoto>>();

      await pumpMessages(
        tester,
        loadConnections: () async {
          loadCount += 1;
          if (loadCount == 1) {
            return [
              conversation(
                uid: 'alex',
                name: 'Alex',
                conversationId: 'chat-alex',
                lastMessageAtMs: 100,
              ),
            ];
          }
          return [
            conversation(
              uid: 'bailey',
              name: 'Bailey',
              conversationId: 'chat-bailey',
              lastMessageAtMs: 200,
            ),
          ];
        },
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
        loadVisiblePhotos: (ownerUid) {
          photoRequests.add(ownerUid);
          if (ownerUid == 'bailey') return baileyPhoto.future;
          return Future.value([
            VisibleProfilePhoto(
              photoId: 'photo-alex',
              url: Uri.parse('https://example.com/alex.jpg'),
            ),
          ]);
        },
      );

      expect(photoUrlBeside(tester, 'Alex'), 'https://example.com/alex.jpg');

      // The refresh replaces Alex's conversation with Bailey's while
      // Bailey's photo lookup is still in flight. Bailey's row must
      // show Bailey's own initial while it loads — never the photo
      // the reused row element was still holding for Alex.
      await pullToRefreshUntil(
        tester,
        landed: () => find.text('Bailey').evaluate().isNotEmpty,
        description: 'Bailey to appear',
      );

      expect(photoRequests, contains('bailey'));
      expect(photoUrlBeside(tester, 'Bailey'), isNull);
      expect(find.text('B'), findsOneWidget);

      // When Bailey's photo arrives, Bailey's row shows Bailey's own
      // photo.
      baileyPhoto.complete([
        VisibleProfilePhoto(
          photoId: 'photo-bailey',
          url: Uri.parse('https://example.com/bailey.jpg'),
        ),
      ]);
      await tester.pumpAndSettle();
      expect(
        photoUrlBeside(tester, 'Bailey'),
        'https://example.com/bailey.jpg',
      );
    },
  );

  testWidgets(
    'refresh reordering conversations never shows a photo beside '
    'the wrong name while the new lookups are in flight',
    (tester) async {
      var loadCount = 0;
      var delayPhotos = false;
      final pendingPhotos = <String, Completer<List<VisibleProfilePhoto>>>{};

      await pumpMessages(
        tester,
        loadConnections: () async {
          loadCount += 1;
          if (loadCount == 1) {
            return [
              conversation(
                uid: 'alex',
                name: 'Alex',
                conversationId: 'chat-alex',
                lastMessageAtMs: 400,
              ),
              conversation(
                uid: 'bailey',
                name: 'Bailey',
                conversationId: 'chat-bailey',
                lastMessageAtMs: 300,
              ),
            ];
          }
          return [
            conversation(
              uid: 'bailey',
              name: 'Bailey',
              conversationId: 'chat-bailey',
              lastMessageAtMs: 500,
            ),
            conversation(
              uid: 'alex',
              name: 'Alex',
              conversationId: 'chat-alex',
              lastMessageAtMs: 100,
            ),
          ];
        },
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
        loadVisiblePhotos: (ownerUid) {
          if (delayPhotos) {
            return pendingPhotos
                .putIfAbsent(
                  ownerUid,
                  () => Completer<List<VisibleProfilePhoto>>(),
                )
                .future;
          }
          return Future.value([
            VisibleProfilePhoto(
              photoId: 'photo-$ownerUid',
              url: Uri.parse('https://example.com/$ownerUid.jpg'),
            ),
          ]);
        },
      );

      expect(photoUrlBeside(tester, 'Alex'), 'https://example.com/alex.jpg');
      expect(
        photoUrlBeside(tester, 'Bailey'),
        'https://example.com/bailey.jpg',
      );

      // The refresh swaps the order. While the new lookups are in
      // flight, each row shows its own member's photo or its own
      // initial — never the other member's photo. (Before the fix,
      // the reused row elements carried the photos across the swap:
      // Bailey's photo sat beside Alex's name and vice versa.)
      delayPhotos = true;
      await pullToRefreshUntil(
        tester,
        landed: () =>
            tester.getTopLeft(find.text('Bailey')).dy <
            tester.getTopLeft(find.text('Alex')).dy,
        description: 'Bailey to move above Alex',
      );

      expect(
        photoUrlBeside(tester, 'Alex'),
        anyOf(isNull, equals('https://example.com/alex.jpg')),
      );
      expect(
        photoUrlBeside(tester, 'Bailey'),
        anyOf(isNull, equals('https://example.com/bailey.jpg')),
      );

      pendingPhotos.forEach((ownerUid, completer) {
        completer.complete([
          VisibleProfilePhoto(
            photoId: 'photo-$ownerUid',
            url: Uri.parse('https://example.com/$ownerUid.jpg'),
          ),
        ]);
      });
      await tester.pumpAndSettle();
      expect(photoUrlBeside(tester, 'Alex'), 'https://example.com/alex.jpg');
      expect(
        photoUrlBeside(tester, 'Bailey'),
        'https://example.com/bailey.jpg',
      );
    },
  );

  testWidgets(
    'refresh removing a conversation never shows the removed '
    'member\'s photo beside the remaining name',
    (tester) async {
      var loadCount = 0;
      var delayPhotos = false;
      final pendingPhotos = <String, Completer<List<VisibleProfilePhoto>>>{};

      await pumpMessages(
        tester,
        loadConnections: () async {
          loadCount += 1;
          if (loadCount == 1) {
            return [
              conversation(
                uid: 'alex',
                name: 'Alex',
                conversationId: 'chat-alex',
                lastMessageAtMs: 400,
              ),
              conversation(
                uid: 'bailey',
                name: 'Bailey',
                conversationId: 'chat-bailey',
                lastMessageAtMs: 300,
              ),
            ];
          }
          return [
            conversation(
              uid: 'bailey',
              name: 'Bailey',
              conversationId: 'chat-bailey',
              lastMessageAtMs: 300,
            ),
          ];
        },
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
        loadVisiblePhotos: (ownerUid) {
          if (delayPhotos) {
            return pendingPhotos
                .putIfAbsent(
                  ownerUid,
                  () => Completer<List<VisibleProfilePhoto>>(),
                )
                .future;
          }
          return Future.value([
            VisibleProfilePhoto(
              photoId: 'photo-$ownerUid',
              url: Uri.parse('https://example.com/$ownerUid.jpg'),
            ),
          ]);
        },
      );

      expect(
        photoUrlBeside(tester, 'Bailey'),
        'https://example.com/bailey.jpg',
      );

      // Alex's conversation disappears. Bailey's row moves up;
      // while Bailey's new lookup is in flight it shows Bailey's
      // own photo or Bailey's own initial — it must never inherit
      // Alex's photo. (Before the fix, it did exactly that.)
      delayPhotos = true;
      await pullToRefreshUntil(
        tester,
        landed: () => find.text('Alex').evaluate().isEmpty,
        description: 'Alex to disappear',
      );

      expect(find.text('Alex'), findsNothing);
      expect(
        photoUrlBeside(tester, 'Bailey'),
        anyOf(isNull, equals('https://example.com/bailey.jpg')),
      );

      pendingPhotos.forEach((ownerUid, completer) {
        completer.complete([
          VisibleProfilePhoto(
            photoId: 'photo-$ownerUid',
            url: Uri.parse('https://example.com/$ownerUid.jpg'),
          ),
        ]);
      });
      await tester.pumpAndSettle();
      expect(
        photoUrlBeside(tester, 'Bailey'),
        'https://example.com/bailey.jpg',
      );
    },
  );

  testWidgets(
    'row photo lookup failure falls back to the member\'s own initial',
    (tester) async {
      await pumpMessages(
        tester,
        loadConnections: () async => [
          conversation(
            uid: 'alex',
            name: 'Alex',
            conversationId: 'chat-alex',
            lastMessageAtMs: 100,
          ),
        ],
        loadBlockedUsers: () async => const <Map<String, dynamic>>[],
        loadVisiblePhotos: (ownerUid) async =>
            throw StateError('photo lookup failed'),
      );

      // A failed lookup renders the member's own initial, exactly
      // like having no photo: at row scale the fallback is the
      // person's own identity mark, never a broken-image glyph or
      // someone else's face, and the next list load re-resolves the
      // lookup on its own.
      expect(find.byType(Image), findsNothing);
      expect(find.text('A'), findsOneWidget);
    },
  );
}
