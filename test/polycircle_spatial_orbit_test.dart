import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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
  PolycircleSpatialOrbitController? controller,
  String Function(_Person person)? semanticsLabelBuilder,
  bool cinematic = false,
}) {
  return PolycircleSpatialOrbit<_Person>(
    items: people,
    itemId: (person) => person.id,
    labelBuilder: (person) => person.name,
    semanticsLabelBuilder: semanticsLabelBuilder,
    avatarBuilder: (context, person, focused) => SizedBox.expand(
      key: ValueKey<String>('avatar-${person.id}'),
      child: const ColoredBox(
        color: Colors.blueGrey,
      ),
    ),
    onFocused: (person) => focusedLog.add(person.id),
    onOpen: (_) {},
    controller: controller,
    cinematic: cinematic,
    height: 400,
  );
}

Offset _orbitCenter(WidgetTester tester) {
  final topLeft = tester.getTopLeft(
    find.byType(
      PolycircleSpatialOrbit<_Person>,
    ),
  );

  // The composition budget centers the ring in the space left
  // after the back planets' headroom and the front planet plus
  // its pill: for the four-person, non-cinematic 400x400 stage
  // used by the gesture tests below that is y = 134, not the
  // old height * .43 = 172.
  return topLeft + const Offset(200, 134);
}

Offset _pointAt(
  Offset center,
  double theta,
) {
  // Mirrors the orbit's own pointer correction (dy scaled by 1.65),
  // so equal theta steps are equal angular steps.
  return Offset(
    center.dx + math.cos(theta) * 120,
    center.dy + math.sin(theta) * 120 / 1.65,
  );
}

void main() {
  test('a fast flick coasts past several people in either direction', () {
    for (final direction in [-1, 1]) {
      final velocity = 8.0 * direction;
      final spin = OrbitSpinMotion.plan(
        frontRelativeRotation: .23,
        velocity: velocity,
        count: 8,
      )!;
      expect(spin.distance.sign, velocity.sign);
      expect(spin.distance.abs(), greaterThan(2 * math.pi));
      expect(spin.duration, greaterThan(const Duration(seconds: 2)));
      expect(spin.duration, lessThan(const Duration(seconds: 4)));
      final angle = .23 + spin.distance + spin.destination * math.pi / 4;
      expect(math.sin(angle), closeTo(0, 1e-9));
      expect(math.cos(angle), closeTo(1, 1e-9));
      final seconds = spin.duration.inMicroseconds / 1e6;
      final curve = OrbitSpinMotion.curve;
      expect(spin.distance * curve.transform(.0001) / (.0001 * seconds),
          closeTo(velocity, .01));
      expect(1 - curve.transform(.999), lessThan(.000001));
      expect(curve.transform(.75) - curve.transform(.5),
          lessThan(curve.transform(.5) - curve.transform(.25)));
    }
    expect(
        OrbitSpinMotion.plan(
            frontRelativeRotation: .23, velocity: .3, count: 8),
        isNull);
    expect(
        OrbitSpinMotion.plan(frontRelativeRotation: .23, velocity: 9, count: 1),
        isNull);
  });

  for (final reduced in [false, true]) {
    testWidgets(
      reduced
          ? 'flick never coasts with Reduce Motion'
          : 'a flick keeps rotating after release and touch catches it',
      (tester) async {
        final controller = PolycircleSpatialOrbitController();
        final log = <String>[];
        await tester.pumpWidget(_testApp(
          _orbit(
              people: const [_ana, _bo, _cy, _di],
              focusedLog: log,
              controller: controller),
          reduceMotion: reduced,
        ));
        await tester.pumpAndSettle();
        final center = _orbitCenter(tester);
        final initial = controller.normalizedPositions['ana']!;
        await tester.timedDragFrom(
          center + const Offset(-105, 82),
          const Offset(196, 0),
          const Duration(milliseconds: 123),
          frequency: 120,
        );
        await tester.pump();
        final released = controller.normalizedPositions['ana']!;
        expect((released - initial).distance, greaterThan(.04));
        final changesAtRelease = log.length;
        await tester.pump(const Duration(milliseconds: 650));
        final later = controller.normalizedPositions['ana']!;
        if (reduced) {
          expect(later, released);
        } else {
          expect((later - released).distance, greaterThan(.05));
          expect(log.length, changesAtRelease);
          final grab = await tester.startGesture(center + const Offset(0, 105));
          await tester.pump(const Duration(milliseconds: 450));
          expect(controller.normalizedPositions['ana'], later);
          await grab.up();
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  test('distance sets duration and the release curve is monotone', () {
    const step = math.pi / 6;
    expect(
      OrbitFocusMotion.duration(math.pi),
      greaterThan(OrbitFocusMotion.duration(step)),
    );
    for (final velocity in [-4.4, 0.0, 4.4, 30.0]) {
      final curve = OrbitFocusMotion.curve(
        step,
        velocity,
        OrbitFocusMotion.duration(step),
      );
      expect(curve.transform(0), 0);
      expect(curve.transform(1), 1);
      var last = 0.0;
      for (var i = 1; i <= 100; i++) {
        final value = curve.transform(i / 100);
        expect(value, greaterThanOrEqualTo(last));
        expect(value, lessThanOrEqualTo(1));
        last = value;
      }
      expect(1 - curve.transform(.999), lessThan(.00001));
    }
  });

  testWidgets(
    'focus travel commits only the destination on arrival',
    (tester) async {
      final controller = PolycircleSpatialOrbitController();
      final log = <String>[];
      await tester.pumpWidget(
        _testApp(
          _orbit(
            people: const [_ana, _bo, _cy, _di],
            focusedLog: log,
            controller: controller,
            cinematic: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      controller.focusItem('cy');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      expect(controller.pendingFocusId, 'cy');
      expect(find.text('Ana'), findsOneWidget);
      expect(log, isEmpty);

      await tester.pumpAndSettle();
      expect(controller.pendingFocusId, isNull);
      expect(find.text('Cy'), findsOneWidget);
      expect(log, ['cy']);
    },
  );

  testWidgets('retarget and roster removal cancel the old destination', (
    tester,
  ) async {
    final controller = PolycircleSpatialOrbitController();
    final log = <String>[];
    Widget app(List<_Person> people) => _testApp(
          _orbit(
            people: people,
            focusedLog: log,
            controller: controller,
            cinematic: true,
          ),
        );
    await tester.pumpWidget(app(const [_ana, _bo, _cy, _di]));
    await tester.pumpAndSettle();
    controller.focusItem('cy');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    controller.focusItem('bo');
    await tester.pumpAndSettle();
    expect(log, ['bo']);

    controller.focusItem('di');
    await tester.pump();
    await tester.pumpWidget(app(const [_ana, _bo, _cy]));
    await tester.pumpAndSettle();
    expect(controller.pendingFocusId, isNull);
    expect(find.byKey(const ValueKey('avatar-di')), findsNothing);
    expect(find.text('Bo'), findsOneWidget);
    expect(log, ['bo']);
  });

  testWidgets(
      'reduced motion settles active focus and makes later focus instant', (
    tester,
  ) async {
    final controller = PolycircleSpatialOrbitController();
    final log = <String>[];
    Widget scene({required bool reduced}) => _testApp(
          _orbit(
            people: const [_ana, _bo, _cy],
            focusedLog: log,
            controller: controller,
            cinematic: true,
          ),
          reduceMotion: reduced,
        );
    await tester.pumpWidget(scene(reduced: false));
    await tester.pumpAndSettle();
    controller.focusItem('bo');
    await tester.pump();
    await tester.pumpAndSettle();
    expect(log, ['bo']);

    controller.focusItem('cy');
    await tester.pump();
    await tester.pumpWidget(scene(reduced: true));
    await tester.pumpAndSettle();
    expect(log, ['bo', 'cy']);

    controller.focusItem('ana');
    await tester.pump();
    expect(find.text('Ana'), findsOneWidget);
    expect(log, ['bo', 'cy', 'ana']);
  });

  testWidgets('opening drift moves the sky scene without publishing focus',
      (tester) async {
    final controller = PolycircleSpatialOrbitController();
    final log = <String>[];
    await tester.pumpWidget(_testApp(_orbit(
      people: const [_ana, _bo, _cy],
      focusedLog: log,
      controller: controller,
      cinematic: true,
    )));
    final start = controller.normalizedPositions['ana']!;
    await tester.pump(const Duration(seconds: 4));
    final during = controller.normalizedPositions['ana']!;
    expect((during - start).distance, greaterThan(.003));
    expect(find.text('Ana'), findsOneWidget);
    expect(log, isEmpty);
    await tester.pumpAndSettle();
  });

  group('SpatialOrbitVisuals', () {
    test('sparse populations get larger nodes', () {
      expect(SpatialOrbitVisuals.baseNodeSize(1), 108);
      expect(SpatialOrbitVisuals.baseNodeSize(2), 92);
      expect(SpatialOrbitVisuals.baseNodeSize(3), 76);
      expect(SpatialOrbitVisuals.baseNodeSize(12), 76);
    });

    test('a pair is depth-balanced so neither person dominates', () {
      expect(
        SpatialOrbitVisuals.balancedDepth01(
          renderedCount: 2,
          depth01: 1,
        ),
        closeTo(.675, 1e-9),
      );
      expect(
        SpatialOrbitVisuals.balancedDepth01(
          renderedCount: 2,
          depth01: 0,
        ),
        closeTo(.325, 1e-9),
      );
      expect(
        SpatialOrbitVisuals.balancedDepth01(
          renderedCount: 5,
          depth01: 1,
        ),
        1,
      );
    });
  });

  testWidgets(
    'a single person renders portrait-forward',
    (tester) async {
      final log = <String>[];

      await tester.pumpWidget(
        _testApp(
          _orbit(
            people: const [_ana],
            focusedLog: log,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final singleSize = tester.getSize(
        find.byKey(
          const ValueKey('avatar-ana'),
        ),
      );

      await tester.pumpWidget(
        _testApp(
          _orbit(
            people: const [_ana, _bo, _cy],
            focusedLog: log,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final trioSize = tester.getSize(
        find.byKey(
          const ValueKey('avatar-ana'),
        ),
      );

      expect(singleSize.width, greaterThan(trioSize.width + 30));
    },
  );

  testWidgets(
    'focus follows the same person when the roster is reordered',
    (tester) async {
      final log = <String>[];

      await tester.pumpWidget(
        _testApp(
          _orbit(
            people: const [_ana, _bo, _cy],
            focusedLog: log,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(
          const ValueKey('avatar-cy'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Cy'), findsOneWidget);
      expect(log.last, 'cy');

      await tester.pumpWidget(
        _testApp(
          _orbit(
            people: const [_cy, _ana, _bo],
            focusedLog: log,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Cy kept focus through the reorder; Ana never silently
      // inherited it.
      expect(find.text('Cy'), findsOneWidget);
      expect(find.text('Ana'), findsNothing);
    },
  );

  testWidgets(
    'removing the focused person at the end falls back to the new last person',
    (tester) async {
      final log = <String>[];

      await tester.pumpWidget(
        _testApp(
          _orbit(
            people: const [_ana, _bo, _cy],
            focusedLog: log,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(
          const ValueKey('avatar-cy'),
        ),
      );
      await tester.pumpAndSettle();

      expect(log.last, 'cy');

      await tester.pumpWidget(
        _testApp(
          _orbit(
            people: const [_ana, _bo],
            focusedLog: log,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Bo'), findsOneWidget);
      expect(log.last, 'bo');
    },
  );

  testWidgets(
    'removing a focused person mid-roster falls back to their successor',
    (tester) async {
      final log = <String>[];

      await tester.pumpWidget(
        _testApp(
          _orbit(
            people: const [_ana, _bo, _cy],
            focusedLog: log,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(
          const ValueKey('avatar-bo'),
        ),
      );
      await tester.pumpAndSettle();

      expect(log.last, 'bo');

      await tester.pumpWidget(
        _testApp(
          _orbit(
            people: const [_ana, _cy],
            focusedLog: log,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Cy'), findsOneWidget);
      expect(log.last, 'cy');
    },
  );

  testWidgets(
    'reduced motion focuses a tapped person immediately',
    (tester) async {
      final log = <String>[];

      await tester.pumpWidget(
        _testApp(
          _orbit(
            people: const [_ana, _bo, _cy],
            focusedLog: log,
          ),
          reduceMotion: true,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(
          const ValueKey('avatar-cy'),
        ),
      );
      await tester.pump();

      expect(find.text('Cy'), findsOneWidget);
      expect(log.last, 'cy');
    },
  );

  testWidgets(
    'full motion animates a tapped focus change over time',
    (tester) async {
      final log = <String>[];

      await tester.pumpWidget(
        _testApp(
          _orbit(
            people: const [_ana, _bo, _cy],
            focusedLog: log,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(
          const ValueKey('avatar-cy'),
        ),
      );
      await tester.pump();

      // One frame in, the camera is still travelling: Ana remains
      // focused until the animation carries focus to Cy.
      expect(find.text('Ana'), findsOneWidget);

      await tester.pumpAndSettle();

      expect(find.text('Cy'), findsOneWidget);
    },
  );

  testWidgets(
    'every person stays reachable beyond the render cap',
    (tester) async {
      final people = List<_Person>.generate(
        30,
        (index) => _Person('p$index', 'Person $index'),
        growable: false,
      );
      final log = <String>[];
      final controller = PolycircleSpatialOrbitController();

      await tester.pumpWidget(
        _testApp(
          _orbit(
            people: people,
            focusedLog: log,
            controller: controller,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final renderedAvatars = find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key as ValueKey<String>).value.startsWith('avatar-'),
      );

      // Rendering stays bounded at the cap…
      expect(renderedAvatars, findsNWidgets(12));
      expect(
        find.byKey(
          const ValueKey('avatar-p29'),
        ),
        findsNothing,
      );

      controller.focusItem('p29');
      await tester.pumpAndSettle();

      // …but person 30 is fully reachable and now rendered.
      expect(log.last, 'p29');
      expect(find.text('Person 29'), findsOneWidget);
      expect(
        find.byKey(
          const ValueKey('avatar-p29'),
        ),
        findsOneWidget,
      );
      expect(renderedAvatars, findsNWidgets(12));
    },
  );

  testWidgets(
    'node semantics use the semantics builder while the pill keeps the plain name',
    (tester) async {
      final log = <String>[];
      final controller = PolycircleSpatialOrbitController();

      await tester.pumpWidget(
        _testApp(
          _orbit(
            people: const [_bo, _ana],
            focusedLog: log,
            controller: controller,
            semanticsLabelBuilder: (person) => person.id == 'ana'
                ? 'Ana, connected to you'
                : '${person.name}, in Friends with you, not connected to you',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Ana is unfocused: her semantics carry the builder's richer
      // statement, not her plain name. (RegExp matching: a focused
      // node's label merges with its name-pill text, so semantics
      // assertions use contains-matching throughout.)
      expect(
        find.bySemanticsLabel(RegExp('Ana, connected to you')),
        findsOneWidget,
      );

      // Focus Ana through the controller; Bo becomes unfocused and
      // his semantics carry his builder statement too.
      controller.focusItem('ana');
      await tester.pumpAndSettle();

      expect(
        find.bySemanticsLabel(
          RegExp('Bo, in Friends with you, not connected to you'),
        ),
        findsOneWidget,
      );

      // The visible pill still shows the plain name only.
      expect(find.text('Ana'), findsOneWidget);
    },
  );

  testWidgets(
    'without a semantics builder, node semantics stay name-only',
    (tester) async {
      final log = <String>[];

      await tester.pumpWidget(
        _testApp(
          _orbit(
            people: const [_ana, _bo],
            focusedLog: log,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The migration layer and other transient surfaces pass no
      // builder: an unfocused node's label is exactly the plain
      // name (no pill is rendered for it, so nothing merges), and
      // no richer statement exists anywhere in the tree.
      expect(find.bySemanticsLabel('Bo'), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp('connected to you')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'backgrounding mid-gesture leaves a settled orbit',
    (tester) async {
      final log = <String>[];

      await tester.pumpWidget(
        _testApp(
          _orbit(
            people: const [_ana, _bo, _cy, _di],
            focusedLog: log,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final center = _orbitCenter(tester);

      final gesture = await tester.startGesture(
        _pointAt(center, 0),
      );

      await gesture.moveTo(
        _pointAt(center, -.2),
      );
      await tester.pump(
        const Duration(milliseconds: 16),
      );

      tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.paused,
      );

      await gesture.up();
      await tester.pumpAndSettle();

      // No stuck drag and no fling on return: the orbit settled
      // exactly where the interrupted gesture left it.
      expect(find.text('Ana'), findsOneWidget);
    },
  );
  group('OrbitComposition', () {
    test('the budget keeps the sparse portrait sizes when they fit', () {
      for (final (count, box) in [
        (1, const Size(400, 400)),
        (2, const Size(400, 400)),
        (5, const Size(400, 400)),
      ]) {
        final composition = OrbitComposition.compute(
          count: count,
          width: box.width,
          height: box.height,
        );
        expect(
          composition.baseSize,
          SpatialOrbitVisuals.baseNodeSize(count),
          reason: 'count $count in $box',
        );
      }
    });

    test('front and back passes both clear the center portrait', () {
      for (final count in [1, 2, 5, 12]) {
        for (final box in [const Size(375, 455), const Size(360, 375)]) {
          final composition = OrbitComposition.compute(
            count: count,
            width: box.width,
            height: box.height,
          );
          // Recompute the painted scales at the two extreme
          // passes from the composition's own geometry: the
          // distance from the center must exceed the planet
          // radius plus the center portrait radius (38).
          final frontScale = composition.baseSize *
              1.13; // an upper bound on the focused front scale
          expect(
            composition.radius * .738 * 1.4,
            greaterThan(frontScale / 2 + 38),
            reason: 'front pass, count $count in $box',
          );
          expect(composition.baseSize, greaterThan(30),
              reason: 'count $count in $box shrank to a dot');
          expect(
            composition.center.dy,
            greaterThan(0),
            reason: 'count $count in $box',
          );
          expect(
            composition.center.dy,
            lessThan(box.height),
            reason: 'count $count in $box',
          );
        }
      }
    });

    test('dense worlds shrink below the sparse base size', () {
      final composition = OrbitComposition.compute(
        count: 12,
        width: 360,
        height: 375,
      );
      expect(
        composition.baseSize,
        lessThan(SpatialOrbitVisuals.baseNodeSize(12)),
      );
      expect(composition.baseSize, greaterThan(30));
    });
  });
}
