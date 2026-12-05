import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/widgets/orbit_scene_motion.dart';

void main() {
  test('angle wraps to the shortest turn and keeps half-turn direction', () {
    expect(OrbitSceneMotion.normalizeAngle(math.pi), math.pi);
    expect(OrbitSceneMotion.normalizeAngle(-math.pi), -math.pi);
    expect(
        OrbitSceneMotion.normalizeAngle(3.5), closeTo(3.5 - 2 * math.pi, 1e-9));
    expect(OrbitSceneMotion.normalizeAngle(-3.5),
        closeTo(2 * math.pi - 3.5, 1e-9));
  });

  test('pointer correction matches the projected orbit ellipse', () {
    const center = Offset(100, 100);
    expect(
      OrbitSceneMotion.pointerAngle(const Offset(133, 120), center),
      closeTo(math.pi / 4, 1e-9),
    );
  });

  test('either accessibility signal independently prevents ambient motion', () {
    expect(OrbitSceneMotion.reduceMotion(null), isFalse);
    expect(OrbitSceneMotion.reduceMotion(const MediaQueryData()), isFalse);
    expect(
      OrbitSceneMotion.reduceMotion(
        const MediaQueryData(disableAnimations: true),
      ),
      isTrue,
    );
    expect(
      OrbitSceneMotion.reduceMotion(
        const MediaQueryData(accessibleNavigation: true),
      ),
      isTrue,
    );
  });
}
