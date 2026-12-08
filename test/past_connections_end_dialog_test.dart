import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/profile/profile_detail_screen.dart';
import 'package:polycircle/services/farewell_note_policy.dart';
import 'package:polycircle/services/profile_media_service.dart';

Future<void> _pump(
  WidgetTester tester, {
  required ProfileEndConnectionAction endConnection,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: ProfileDetailScreen.test(
        profile: const {'uid': 'target-1', 'displayName': 'Alex'},
        isConfirmedConnection: true,
        reportUser: ({
          required String reportedUid,
          required String reason,
          required String details,
          required String contentType,
          String? contentId,
          String? conversationId,
        }) async {},
        loadCircle: (_) async => const [],
        loadVisiblePhotos: (_) async => const <VisibleProfilePhoto>[],
        endConnection: endConnection,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openDialog(WidgetTester tester) async {
  await tester.tap(find.text('End connection'));
  await tester.pumpAndSettle();
  expect(find.text('End connection?'), findsOneWidget);
}

void main() {
  testWidgets('dialog offers an optional note with a 120-char counter',
      (tester) async {
    String? endedUid;
    String? sentNote = 'unset';
    await _pump(
      tester,
      endConnection: (uid, {farewellNote}) async {
        endedUid = uid;
        sentNote = farewellNote;
      },
    );
    await _openDialog(tester);

    expect(
      find.text('Leave a note for Alex? — optional'),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField), 'Take care.');
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.maxLength, FarewellNotePolicy.maxLength);
    expect(field.controller!.text, 'Take care.');

    await tester.tap(find.text('End connection').last);
    await tester.pumpAndSettle();
    expect(endedUid, 'target-1');
    expect(sentNote, 'Take care.');
  });

  testWidgets('skip path: End with no note ends without a note',
      (tester) async {
    String? sentNote = 'unset';
    await _pump(
      tester,
      endConnection: (uid, {farewellNote}) async {
        sentNote = farewellNote;
      },
    );
    await _openDialog(tester);

    await tester.tap(find.text('End connection').last);
    await tester.pumpAndSettle();
    expect(sentNote, isNull);
  });

  testWidgets('"you suck" is refused inline and the connection does NOT end',
      (tester) async {
    var endCalls = 0;
    await _pump(
      tester,
      endConnection: (uid, {farewellNote}) async {
        endCalls += 1;
      },
    );
    await _openDialog(tester);

    await tester.enterText(find.byType(TextField), 'you suck');
    await tester.pumpAndSettle();
    await tester.tap(find.text('End connection').last);
    await tester.pumpAndSettle();

    expect(find.text(FarewellNotePolicy.refusalCopy), findsOneWidget);
    expect(find.text('End connection?'), findsOneWidget);
    expect(endCalls, 0);

    // Rewording clears the refusal and the End proceeds.
    await tester.enterText(find.byType(TextField), 'Wishing you well.');
    await tester.pumpAndSettle();
    await tester.tap(find.text('End connection').last);
    await tester.pumpAndSettle();
    expect(endCalls, 1);
  });

  testWidgets('Cancel closes the dialog and ends nothing', (tester) async {
    var endCalls = 0;
    await _pump(
      tester,
      endConnection: (uid, {farewellNote}) async {
        endCalls += 1;
      },
    );
    await _openDialog(tester);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('End connection?'), findsNothing);
    expect(endCalls, 0);
  });
}
