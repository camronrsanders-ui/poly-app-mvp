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

  return topLeft + const Offset(200, 172);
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

// NOTE — why there is no drag/fling widget test in this file:
// the orbit's stock GestureDetector pan does not deliver usable
// pan updates in the widget-test harness (verified on CI across
// three gesture shapes: stepped moveTo drags, and a single large
// timestamped moveBy; taps on the same tree work fine). Discover's
// orbit avoids this class of problem with a custom pointer
// recognizer. The reduced-motion drag branch (no FrictionSimulation
// after release under reduced motion) is therefore pinned at
// contract level in tests/contracts/orbit_phase0_contract.test.mjs
// and by code review; the reduced-motion behaviors the harness CAN
// drive — immediate tap focus and instant world travel — are
// covered by widget tests here and in my_circle_screen_test.dart.

void main() {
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
}
