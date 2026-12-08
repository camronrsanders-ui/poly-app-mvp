import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/services/profile_media_service.dart';
import 'package:polycircle/widgets/orbit_peek.dart';
import 'package:polycircle/widgets/polycircle_spatial_orbit.dart';

class _Person {
  const _Person(this.id, this.name);

  final String id;
  final String name;
}

const _ana = _Person('ana', 'Ana');
const _bo = _Person('bo', 'Bo');
const _cy = _Person('cy', 'Cy');
const _di = _Person('di', 'Di');

Widget _testApp(
  Widget child, {
  bool reduceMotion = false,
}) {
  return MaterialApp(
    builder: (context, appChild) {
      final media = MediaQuery.of(context);
      return MediaQuery(
        data: media.copyWith(
          disableAnimations: reduceMotion,
          accessibleNavigation: reduceMotion,
        ),
        child: appChild!,
      );
    },
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 400,
          child: child,
        ),
      ),
    ),
  );
}

PolycircleSpatialOrbit<_Person> _orbit({
  required List<_Person> people,
  required List<String> focusedLog,
  required List<String> openedLog,
  PolycircleSpatialOrbitController? controller,
  bool cinematic = false,
  bool continuousDrift = false,
  bool peek = true,
}) {
  return PolycircleSpatialOrbit<_Person>(
    items: people,
    itemId: (person) => person.id,
    labelBuilder: (person) => person.name,
    avatarBuilder: (context, person, focused) => SizedBox.expand(
      key: ValueKey<String>('avatar-${person.id}'),
      child: const ColoredBox(
        color: Colors.blueGrey,
      ),
    ),
    onFocused: (person) => focusedLog.add(person.id),
    onOpen: (person) => openedLog.add(person.id),
    peekContentBuilder: peek
        ? (context, person) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Peek ${person.name}'),
                const Text('Connected to you'),
                const Text('Their relationship style: Solo poly'),
              ],
            )
        : null,
    controller: controller,
    cinematic: cinematic,
    continuousDrift: continuousDrift,
    height: 400,
  );
}

Offset _planetCenter(WidgetTester tester, String id) {
  return tester.getCenter(find.byKey(ValueKey<String>('avatar-$id')));
}

Finder _peekOverlay() => find.byKey(const ValueKey('orbit-peek-overlay'));

void main() {
  test('peek gesture contract numbers are the spec values', () {
    expect(OrbitPeekGesture.holdThreshold, const Duration(milliseconds: 300));
    expect(OrbitPeekGesture.slop, 18.0);
  });

  testWidgets(
    'still hold shows the peek; release dismisses with no focus change '
    'and no navigation',
    (tester) async {
      final focusedLog = <String>[];
      final openedLog = <String>[];
      await tester.pumpWidget(_testApp(
        _orbit(
          people: const [_ana, _bo, _cy, _di],
          focusedLog: focusedLog,
          openedLog: openedLog,
        ),
      ));
      await tester.pumpAndSettle();

      final gesture = await tester.startGesture(_planetCenter(tester, 'bo'));
      await tester.pump(const Duration(milliseconds: 299));
      expect(_peekOverlay(), findsNothing);
      await tester.pump(const Duration(milliseconds: 2));
      expect(_peekOverlay(), findsOneWidget);
      expect(find.text('Peek Bo'), findsOneWidget);
      expect(find.text('Connected to you'), findsOneWidget);
      expect(
        find.text('Their relationship style: Solo poly'),
        findsOneWidget,
      );
      // The peek is a glance: nothing in it is a hit target.
      expect(
        find.descendant(
          of: _peekOverlay(),
          matching: find.byType(GestureDetector),
        ),
        findsNothing,
      );
      expect(focusedLog, isEmpty);
      expect(openedLog, isEmpty);

      await gesture.up();
      await tester.pump();
      expect(_peekOverlay(), findsNothing);
      expect(focusedLog, isEmpty);
      expect(openedLog, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'release on the focused planet after a peek does not open it',
    (tester) async {
      final focusedLog = <String>[];
      final openedLog = <String>[];
      await tester.pumpWidget(_testApp(
        _orbit(
          people: const [_ana, _bo, _cy, _di],
          focusedLog: focusedLog,
          openedLog: openedLog,
        ),
      ));
      await tester.pumpAndSettle();

      // Ana starts focused; a tap on her would open her. A peek
      // release must not.
      final gesture = await tester.startGesture(_planetCenter(tester, 'ana'));
      await tester.pump(const Duration(milliseconds: 350));
      expect(_peekOverlay(), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(_peekOverlay(), findsNothing);
      expect(openedLog, isEmpty);
      expect(focusedLog, isEmpty);
    },
  );

  testWidgets(
    'movement beyond slop before the threshold becomes a drag and '
    'peek never fires',
    (tester) async {
      final controller = PolycircleSpatialOrbitController();
      final focusedLog = <String>[];
      final openedLog = <String>[];
      await tester.pumpWidget(_testApp(
        _orbit(
          people: const [_ana, _bo, _cy, _di],
          focusedLog: focusedLog,
          openedLog: openedLog,
          controller: controller,
        ),
      ));
      await tester.pumpAndSettle();
      final before = controller.normalizedPositions['bo']!;

      final gesture = await tester.startGesture(_planetCenter(tester, 'bo'));
      await tester.pump(const Duration(milliseconds: 100));
      // Bo sits on the ring's horizontal axis (left of center), so
      // a horizontal pull there is radial — toward/away from the
      // center — and correctly produces no rotation. The drag must
      // move tangentially: vertically for Bo's position.
      await gesture.moveBy(const Offset(0, 40));
      await tester.pump(const Duration(milliseconds: 250));
      expect(_peekOverlay(), findsNothing);
      await gesture.moveBy(const Offset(0, 80));
      await tester.pump();
      expect(_peekOverlay(), findsNothing);
      // The touch became a drag: the ring moved.
      final during = controller.normalizedPositions['bo']!;
      expect((during - before).distance, greaterThan(.01));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(_peekOverlay(), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'moving beyond slop while the peek is shown dismisses it and the '
    'rest of the touch is inert',
    (tester) async {
      final controller = PolycircleSpatialOrbitController();
      final focusedLog = <String>[];
      final openedLog = <String>[];
      await tester.pumpWidget(_testApp(
        _orbit(
          people: const [_ana, _bo, _cy, _di],
          focusedLog: focusedLog,
          openedLog: openedLog,
          controller: controller,
        ),
      ));
      await tester.pumpAndSettle();

      final gesture = await tester.startGesture(_planetCenter(tester, 'bo'));
      await tester.pump(const Duration(milliseconds: 350));
      expect(_peekOverlay(), findsOneWidget);
      final atPeek = Map<String, Offset>.of(controller.normalizedPositions);

      await gesture.moveBy(const Offset(30, 0));
      await tester.pump();
      expect(_peekOverlay(), findsNothing);

      // The remainder of the touch must not drag the scene.
      await gesture.moveBy(const Offset(140, 0));
      await tester.pump();
      expect(controller.normalizedPositions, atPeek);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(controller.normalizedPositions, atPeek);
      expect(focusedLog, isEmpty);
      expect(openedLog, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a second pointer down cancels the peek and the gesture outright',
    (tester) async {
      final focusedLog = <String>[];
      final openedLog = <String>[];
      await tester.pumpWidget(_testApp(
        _orbit(
          people: const [_ana, _bo, _cy, _di],
          focusedLog: focusedLog,
          openedLog: openedLog,
        ),
      ));
      await tester.pumpAndSettle();

      final first = await tester.startGesture(_planetCenter(tester, 'bo'));
      await tester.pump(const Duration(milliseconds: 350));
      expect(_peekOverlay(), findsOneWidget);

      final second = await tester.startGesture(_planetCenter(tester, 'cy'));
      await tester.pump();
      expect(_peekOverlay(), findsNothing);

      await second.up();
      await first.up();
      await tester.pumpAndSettle();
      expect(_peekOverlay(), findsNothing);
      expect(focusedLog, isEmpty);
      expect(openedLog, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a second pointer down during an active drag cancels the drag: '
    'release neither flings nor snaps the orbit',
    (tester) async {
      final controller = PolycircleSpatialOrbitController();
      final focusedLog = <String>[];
      final openedLog = <String>[];
      await tester.pumpWidget(_testApp(
        _orbit(
          people: const [_ana, _bo, _cy, _di],
          focusedLog: focusedLog,
          openedLog: openedLog,
          controller: controller,
        ),
      ));
      await tester.pumpAndSettle();

      // Start a real drag: movement beyond slop before the hold
      // threshold makes the touch a drag (tangential at Bo's
      // position, as in the drag test above), so the ring rotates
      // and the drag carries angular velocity.
      final first = await tester.startGesture(_planetCenter(tester, 'bo'));
      await tester.pump(const Duration(milliseconds: 100));
      await first.moveBy(const Offset(0, 40));
      await tester.pump(const Duration(milliseconds: 100));
      await first.moveBy(const Offset(0, 80));
      await tester.pump();
      final atCancel = Map<String, Offset>.of(controller.normalizedPositions);
      final focusedAtCancel = List<String>.of(focusedLog);

      // The second finger cancels the whole gesture outright.
      final second = await tester.startGesture(_planetCenter(tester, 'cy'));
      await tester.pump();
      expect(_peekOverlay(), findsNothing);
      expect(controller.normalizedPositions, atCancel);

      // The rest of the first touch is inert, and releasing both
      // fingers must not fling or snap the orbit or change focus.
      await first.moveBy(const Offset(0, 80));
      await tester.pump();
      expect(controller.normalizedPositions, atCancel);
      await second.up();
      await first.up();
      await tester.pumpAndSettle();
      expect(controller.normalizedPositions, atCancel);
      expect(focusedLog, focusedAtCancel);
      expect(openedLog, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'holding during active drift shows the peek without rotating the '
    'ring or changing focus',
    (tester) async {
      final controller = PolycircleSpatialOrbitController();
      final focusedLog = <String>[];
      final openedLog = <String>[];
      await tester.pumpWidget(_testApp(
        _orbit(
          people: const [_ana, _bo, _cy, _di],
          focusedLog: focusedLog,
          openedLog: openedLog,
          controller: controller,
          cinematic: true,
          continuousDrift: true,
        ),
      ));
      // No pumpAndSettle here: the drift ticker never settles.
      // Pump past the entrance, then let the drift actually run
      // so the hold interrupts real motion.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump(const Duration(milliseconds: 500));

      final gesture = await tester.startGesture(_planetCenter(tester, 'bo'));
      await tester.pump(const Duration(milliseconds: 50));
      final atDown = Map<String, Offset>.of(controller.normalizedPositions);
      await tester.pump(const Duration(milliseconds: 300));
      expect(_peekOverlay(), findsOneWidget);
      expect(controller.normalizedPositions, atDown);
      expect(focusedLog, isEmpty);
      await gesture.up();
      await tester.pump();
      expect(_peekOverlay(), findsNothing);
      expect(openedLog, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'reduced motion: the peek appears and dismisses instantly, with '
    'no animation, and still works',
    (tester) async {
      final focusedLog = <String>[];
      final openedLog = <String>[];
      await tester.pumpWidget(_testApp(
        _orbit(
          people: const [_ana, _bo, _cy, _di],
          focusedLog: focusedLog,
          openedLog: openedLog,
        ),
        reduceMotion: true,
      ));
      await tester.pumpAndSettle();

      final gesture = await tester.startGesture(_planetCenter(tester, 'bo'));
      await tester.pump(const Duration(milliseconds: 350));
      expect(_peekOverlay(), findsOneWidget);
      expect(find.text('Peek Bo'), findsOneWidget);
      expect(
        find.descendant(
          of: _peekOverlay(),
          matching: find.byType(TweenAnimationBuilder<double>),
        ),
        findsNothing,
      );
      await gesture.up();
      await tester.pump();
      expect(_peekOverlay(), findsNothing);
      expect(focusedLog, isEmpty);
      expect(openedLog, isEmpty);
    },
  );

  testWidgets(
    'without a peek content builder there is no peek at all',
    (tester) async {
      final focusedLog = <String>[];
      final openedLog = <String>[];
      await tester.pumpWidget(_testApp(
        _orbit(
          people: const [_ana, _bo, _cy, _di],
          focusedLog: focusedLog,
          openedLog: openedLog,
          peek: false,
        ),
      ));
      await tester.pumpAndSettle();

      final gesture = await tester.startGesture(_planetCenter(tester, 'ana'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(_peekOverlay(), findsNothing);
      await gesture.up();
      await tester.pumpAndSettle();
      // The plain tap path is untouched: a press on the focused
      // planet still opens it.
      expect(openedLog, ['ana']);
    },
  );

  testWidgets(
    'peek card anchors at the top of the stage: the same rect for '
    'any held planet, clear of the scene center (founder Dec 8)',
    (tester) async {
      final focusedLog = <String>[];
      final openedLog = <String>[];
      await tester.pumpWidget(_testApp(
        _orbit(
          people: const [_ana, _bo, _cy, _di],
          focusedLog: focusedLog,
          openedLog: openedLog,
        ),
        reduceMotion: true,
      ));
      await tester.pumpAndSettle();

      final orbitBox = find.byWidgetPredicate(
        (widget) => widget.runtimeType.toString().startsWith(
              'PolycircleSpatialOrbit',
            ),
      );
      final orbitRect = tester.getRect(orbitBox);

      Future<Rect> holdAndMeasure(String id) async {
        final gesture = await tester.startGesture(_planetCenter(tester, id));
        await tester.pump(const Duration(milliseconds: 350));
        expect(_peekOverlay(), findsOneWidget);
        final rect = tester.getRect(_peekOverlay());
        await gesture.up();
        await tester.pumpAndSettle();
        expect(_peekOverlay(), findsNothing);
        return rect;
      }

      final boRect = await holdAndMeasure('bo');
      final diRect = await holdAndMeasure('di');
      // One consistent spot, whichever planet is held.
      expect(diRect, boRect);
      // Anchored at the top of the stage — below where a screen
      // header would sit, never centered over the YOU planet at
      // the scene's center: the card's top hugs the stage top,
      // its bottom stays above the center point, and it stays
      // horizontally centered as a glance card.
      expect(boRect.top, orbitRect.top + 10);
      expect(boRect.bottom, lessThan(orbitRect.center.dy));
      expect(boRect.center.dx, orbitRect.center.dx);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'the world stays still behind an open peek card',
    (tester) async {
      final focusedLog = <String>[];
      final openedLog = <String>[];
      await tester.pumpWidget(_testApp(
        _orbit(
          people: const [_ana, _bo, _cy, _di],
          focusedLog: focusedLog,
          openedLog: openedLog,
          cinematic: true,
          continuousDrift: true,
        ),
      ));
      await tester.pump(const Duration(seconds: 2));

      final gesture = await tester.startGesture(_planetCenter(tester, 'bo'));
      await tester.pump(const Duration(milliseconds: 350));
      expect(_peekOverlay(), findsOneWidget);
      final cyBefore = _planetCenter(tester, 'cy');
      final anaBefore = _planetCenter(tester, 'ana');
      await tester.pump(const Duration(milliseconds: 900));
      expect(_peekOverlay(), findsOneWidget);
      expect(_planetCenter(tester, 'cy'), cyBefore);
      expect(_planetCenter(tester, 'ana'), anaBefore);
      await gesture.up();
      // No pumpAndSettle: with continuous drift the world never
      // settles by design once the finger lifts.
      await tester.pump(const Duration(milliseconds: 300));
      expect(_peekOverlay(), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  group('ThreeStatePersonPhoto (spec §6.1 states, as used by the peek)', () {
    Widget photoApp(Future<List<VisibleProfilePhoto>> future) {
      return MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox.square(
              dimension: 132,
              child: ThreeStatePersonPhoto(
                photoFuture: future,
                displayName: 'Bo',
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('photo state renders the image', (tester) async {
      final completer = Completer<List<VisibleProfilePhoto>>();
      await tester.pumpWidget(photoApp(completer.future));
      completer.complete([
        VisibleProfilePhoto(
          photoId: 'p1',
          url: Uri.parse('https://example.test/bo.jpg'),
        ),
      ]);
      await tester.pump();
      final image = find.byKey(const ValueKey('person-photo-image'));
      expect(image, findsOneWidget);
      final provider = tester.widget<Image>(image).image;
      final url = provider is ResizeImage
          ? (provider.imageProvider as NetworkImage).url
          : (provider as NetworkImage).url;
      expect(url, 'https://example.test/bo.jpg');
      expect(find.byKey(const ValueKey('person-photo-none')), findsNothing);
      expect(find.byKey(const ValueKey('person-photo-failed')), findsNothing);
    });

    testWidgets('no-photo state is the honest initial fallback',
        (tester) async {
      await tester.pumpWidget(
        photoApp(Future.value(const <VisibleProfilePhoto>[])),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('person-photo-none')), findsOneWidget);
      expect(find.text('B'), findsOneWidget);
      expect(find.byKey(const ValueKey('person-photo-failed')), findsNothing);
      expect(find.text('Photo unavailable'), findsNothing);
    });

    testWidgets(
      'failed state is visually distinct and exposes no retry control',
      (tester) async {
        // Deliver the error through a completer AFTER the widget
        // has subscribed (the pattern profile_photos_screen_test
        // uses): a bare Future.error created before pumpWidget is
        // reported by the test zone as an uncaught async error
        // before FutureBuilder can surface it as the failed state.
        final completer = Completer<List<VisibleProfilePhoto>>();
        await tester.pumpWidget(photoApp(completer.future));
        completer.completeError(StateError('denied'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('person-photo-failed')),
          findsOneWidget,
        );
        expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
        expect(find.text('Photo unavailable'), findsOneWidget);
        expect(find.byKey(const ValueKey('person-photo-none')), findsNothing);
        // No retry — and no control of any kind — on the glance.
        expect(find.text('Retry photos'), findsNothing);
        expect(find.byType(TextButton), findsNothing);
        expect(find.byType(FilledButton), findsNothing);
        expect(find.byType(IconButton), findsNothing);
      },
    );

    testWidgets(
      'an image that fails to decode lands in the same failed state',
      (tester) async {
        await tester.pumpWidget(
          photoApp(Future.value([
            VisibleProfilePhoto(
              photoId: 'p1',
              url: Uri.parse('https://example.test/bo.jpg'),
            ),
          ])),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('person-photo-failed')),
          findsOneWidget,
        );
        expect(find.text('Retry photos'), findsNothing);
        expect(find.byType(TextButton), findsNothing);
      },
    );
  });
}
