import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/profile/profile_detail_screen.dart';
import 'package:polycircle/services/profile_media_service.dart';

const targetProfile = <String, dynamic>{
  'uid': 'target-1',
  'displayName': 'Alex',
};

Future<void> _ignoreReport({
  required String reportedUid,
  required String reason,
  required String details,
  required String contentType,
  String? contentId,
  String? conversationId,
}) async {}

Future<void> pumpProfile(
  WidgetTester tester,
  ProfileReportAction reportUser, {
  List<VisibleProfilePhoto> photos = const [],
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: ProfileDetailScreen.test(
        profile: targetProfile,
        reportUser: reportUser,
        loadCircle: (_) async => const [],
        loadVisiblePhotos: (_) async => photos,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> openReport(WidgetTester tester) async {
  await tester.tap(
    find.byType(PopupMenuButton<String>),
  );
  await tester.pumpAndSettle();

  await tester.tap(find.text('Report'));
  await tester.pumpAndSettle();

  expect(find.text('Report profile'), findsOneWidget);
}

void main() {
  testWidgets(
    'Authorized identity is readable on opening while gallery and Circle load independently',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final photos = Completer<List<VisibleProfilePhoto>>();
      final circle = Completer<List<Map<String, dynamic>>>();
      final photoRequests = <String>[];
      final circleRequests = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: ProfileDetailScreen.test(
            profile: const {
              ...targetProfile,
              'headline': 'Books, hiking, and good coffee',
              // A navigation payload is not a gallery or Circle grant.
              'photoUrl': 'https://example.test/untrusted-photo',
              'cards': [
                {'label': 'Untrusted Circle label'},
              ],
            },
            reportUser: _ignoreReport,
            loadCircle: (uid) {
              circleRequests.add(uid);
              return circle.future;
            },
            loadVisiblePhotos: (uid) {
              photoRequests.add(uid);
              return photos.future;
            },
          ),
        ),
      );

      final headline = find.text('Books, hiking, and good coffee');
      final loadingPhotos = find.byWidgetPredicate(
        (widget) =>
            widget is CircularProgressIndicator &&
            widget.semanticsLabel == 'Loading profile photos',
      );
      expect(headline.hitTestable(), findsOneWidget);
      expect(loadingPhotos, findsOneWidget);
      final initialPosition = tester.getTopLeft(headline);
      expect(initialPosition.dy, lessThan(tester.getTopLeft(loadingPhotos).dy));
      expect(find.byType(PageView), findsNothing);
      expect(photoRequests, ['target-1']);
      expect(circleRequests, ['target-1']);

      photos.complete([
        VisibleProfilePhoto(
          photoId: 'authorized-photo',
          url: Uri.parse('https://example.test/authorized-photo'),
        ),
      ]);
      await tester.pump();
      final gallery = find.byType(PageView);
      expect(gallery, findsOneWidget);
      expect(tester.getTopLeft(headline), initialPosition);
      expect(loadingPhotos, findsNothing);
      expect(find.text('Untrusted Circle label'), findsNothing);
      final galleryImage = tester.widget<Image>(
        find.descendant(of: gallery, matching: find.byType(Image)),
      );
      expect(
        (galleryImage.image as NetworkImage).url,
        'https://example.test/authorized-photo',
      );

      circle.complete([
        {'label': 'Authorized Circle label'},
      ]);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Authorized Circle label'),
        150,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text('Authorized Circle label'), findsOneWidget);
      expect(find.text('Untrusted Circle label'), findsNothing);
      expect(photoRequests, ['target-1']);
      expect(circleRequests, ['target-1']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Denied photos and empty Circle fall back without hiding the profile summary',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ProfileDetailScreen.test(
            profile: const {...targetProfile, 'headline': 'Still readable'},
            reportUser: _ignoreReport,
            loadCircle: (_) async => const [],
            loadVisiblePhotos: (_) async => throw StateError('denied'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Still readable').hitTestable(), findsOneWidget);
      expect(find.byType(CircleAvatar), findsOneWidget);
      expect(find.byType(PageView), findsNothing);
      expect(
        find.text('No Circle details are currently shared with you.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Missing target profile is unavailable and starts no requests', (
    tester,
  ) async {
    var requests = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileDetailScreen.test(
          profile: const {'displayName': 'Stale identity'},
          reportUser: _ignoreReport,
          loadCircle: (_) async {
            requests++;
            return const [];
          },
          loadVisiblePhotos: (_) async {
            requests++;
            return const [];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('This profile is unavailable.'), findsOneWidget);
    expect(find.text('Stale identity'), findsNothing);
    expect(find.byType(PopupMenuButton<String>), findsNothing);
    expect(requests, 0);
  });

  testWidgets(
    'Private member Circle stays hidden and does not re-fetch on rebuild',
    (tester) async {
      var circleRequests = 0;
      final screen = ProfileDetailScreen.test(
        profile: targetProfile,
        reportUser: ({
          required String reportedUid,
          required String reason,
          required String details,
          required String contentType,
          String? contentId,
          String? conversationId,
        }) async {},
        loadCircle: (_) async {
          circleRequests += 1;
          throw StateError('Circle is private');
        },
        loadVisiblePhotos: (_) async => const <VisibleProfilePhoto>[],
      );

      await tester.pumpWidget(MaterialApp(home: screen));
      await tester.pumpAndSettle();
      expect(find.text('This Circle is not shared with you.'), findsOneWidget);
      expect(circleRequests, 1);
      expect(tester.takeException(), isNull);

      // Theme changes rebuild the page while the same route stays open.
      await tester.pumpWidget(
        MaterialApp(theme: ThemeData(useMaterial3: false), home: screen),
      );
      await tester.pumpAndSettle();
      expect(circleRequests, 1);
      expect(find.text('This Circle is not shared with you.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Profile photo carousel exposes position semantics without personal description',
    (tester) async {
      final semanticsHandle = tester.ensureSemantics();

      await pumpProfile(
        tester,
        ({
          required String reportedUid,
          required String reason,
          required String details,
          required String contentType,
          String? contentId,
          String? conversationId,
        }) async {},
        photos: [
          VisibleProfilePhoto(
            photoId: 'photo-1',
            url: Uri.parse('https://example.test/photo-1'),
          ),
          VisibleProfilePhoto(
            photoId: 'photo-2',
            url: Uri.parse('https://example.test/photo-2'),
          ),
        ],
      );

      expect(
        find.bySemanticsLabel('Profile photo 1 of 2'),
        findsOneWidget,
      );

      await tester.drag(
        find.byType(PageView),
        const Offset(-400, 0),
      );
      await tester.pump(const Duration(milliseconds: 600));

      expect(
        find.bySemanticsLabel('Profile photo 2 of 2'),
        findsOneWidget,
      );

      semanticsHandle.dispose();
    },
  );

  testWidgets(
    'Profile report reason fits a phone viewport and Cancel has no effect',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var reportCalls = 0;
      await pumpProfile(
        tester,
        ({
          required String reportedUid,
          required String reason,
          required String details,
          required String contentType,
          String? contentId,
          String? conversationId,
        }) async {
          reportCalls += 1;
        },
      );

      await openReport(tester);
      expect(tester.takeException(), isNull);

      final reasonSelector = find.byType(DropdownButtonFormField<String>);
      expect(reasonSelector, findsOneWidget);
      final dropdown = find.descendant(
        of: reasonSelector,
        matching: find.byType(DropdownButton<String>),
      );
      expect(dropdown, findsOneWidget);
      expect(
          tester.widget<DropdownButton<String>>(dropdown).isExpanded, isTrue);

      await tester.tap(find.text('Harassment'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Child safety / underage concern'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(reportCalls, 0);
    },
  );

  testWidgets(
    'Profile report requires explicit submission',
    (tester) async {
      var reportCalls = 0;

      await pumpProfile(
        tester,
        ({
          required String reportedUid,
          required String reason,
          required String details,
          required String contentType,
          String? contentId,
          String? conversationId,
        }) async {
          reportCalls += 1;
        },
      );

      await openReport(tester);

      await tester.tap(find.text('Harassment'));
      await tester.pumpAndSettle();

      expect(
        find.text('Threats or violence'),
        findsOneWidget,
      );
      expect(
        find.text('Child safety / underage concern'),
        findsOneWidget,
      );

      await tester.tap(
        find.text('Child safety / underage concern'),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(reportCalls, 0);
      expect(find.text('Alex'), findsWidgets);
    },
  );

  testWidgets(
    'Profile report submits exact trusted profile context',
    (tester) async {
      var reportCalls = 0;
      String? capturedReportedUid;
      String? capturedReason;
      String? capturedDetails;
      String? capturedContentType;
      String? capturedContentId;
      String? capturedConversationId;

      await pumpProfile(
        tester,
        ({
          required String reportedUid,
          required String reason,
          required String details,
          required String contentType,
          String? contentId,
          String? conversationId,
        }) async {
          reportCalls += 1;
          capturedReportedUid = reportedUid;
          capturedReason = reason;
          capturedDetails = details;
          capturedContentType = contentType;
          capturedContentId = contentId;
          capturedConversationId = conversationId;
        },
      );

      await openReport(tester);

      await tester.tap(find.text('Harassment'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.text('Child safety / underage concern'),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byType(TextField),
        '  Safety details  ',
      );

      await tester.tap(find.text('Submit report'));
      await tester.pump();
      await tester.pump(
        const Duration(milliseconds: 350),
      );

      expect(reportCalls, 1);
      expect(capturedReportedUid, 'target-1');
      expect(capturedReason, 'child_safety');
      expect(capturedDetails, 'Safety details');
      expect(capturedContentType, 'profile');
      expect(capturedContentId, 'target-1');
      expect(capturedConversationId, isNull);
      expect(
        find.text(
          'Report submitted. Thank you for helping keep Polycircle safer.',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Failed profile report remains recoverable',
    (tester) async {
      var attempts = 0;

      await pumpProfile(
        tester,
        ({
          required String reportedUid,
          required String reason,
          required String details,
          required String contentType,
          String? contentId,
          String? conversationId,
        }) async {
          attempts += 1;
          if (attempts == 1) {
            throw StateError('temporary failure');
          }
        },
      );

      await openReport(tester);
      await tester.tap(find.text('Submit report'));
      await tester.pump();
      await tester.pump(
        const Duration(milliseconds: 350),
      );

      expect(attempts, 1);
      expect(
        find.text('Could not submit the report right now.'),
        findsOneWidget,
      );
      expect(
        find.text(
          'Report submitted. Thank you for helping keep Polycircle safer.',
        ),
        findsNothing,
      );

      var popup = tester.widget<PopupMenuButton<String>>(
        find.byType(PopupMenuButton<String>),
      );
      expect(popup.enabled, isTrue);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      await openReport(tester);
      await tester.tap(find.text('Submit report'));
      await tester.pump();
      await tester.pump(
        const Duration(milliseconds: 350),
      );

      expect(attempts, 2);
      expect(
        find.text(
          'Report submitted. Thank you for helping keep Polycircle safer.',
        ),
        findsOneWidget,
      );

      popup = tester.widget<PopupMenuButton<String>>(
        find.byType(PopupMenuButton<String>),
      );
      expect(popup.enabled, isTrue);
    },
  );

  testWidgets(
    'Pending profile report blocks duplicate submission',
    (tester) async {
      final pendingReport = Completer<void>();
      var reportCalls = 0;

      await pumpProfile(
        tester,
        ({
          required String reportedUid,
          required String reason,
          required String details,
          required String contentType,
          String? contentId,
          String? conversationId,
        }) {
          reportCalls += 1;
          return pendingReport.future;
        },
      );

      await openReport(tester);
      await tester.tap(find.text('Submit report'));
      await tester.pump();
      await tester.pump(
        const Duration(milliseconds: 350),
      );

      expect(reportCalls, 1);

      var popup = tester.widget<PopupMenuButton<String>>(
        find.byType(PopupMenuButton<String>),
      );
      expect(popup.enabled, isFalse);

      await tester.tap(
        find.byType(PopupMenuButton<String>),
        warnIfMissed: false,
      );
      await tester.pump();

      expect(reportCalls, 1);
      expect(find.text('Report profile'), findsNothing);

      pendingReport.complete();
      await tester.pump();
      await tester.pump(
        const Duration(milliseconds: 350),
      );

      popup = tester.widget<PopupMenuButton<String>>(
        find.byType(PopupMenuButton<String>),
      );
      expect(popup.enabled, isTrue);
      expect(reportCalls, 1);
    },
  );
}
