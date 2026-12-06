import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// Geometry and accessibility rules shared by the distinct orbit surfaces.
abstract final class OrbitSceneMotion {
  static bool reduceMotion(MediaQueryData? media) =>
      media?.disableAnimations == true || media?.accessibleNavigation == true;

  /// Return the shortest signed turn, preserving the sign at an exact half
  /// turn so the existing approach direction remains stable.
  static double normalizeAngle(double angle) {
    while (angle > math.pi) {
      angle -= math.pi * 2;
    }
    while (angle < -math.pi) {
      angle += math.pi * 2;
    }
    return angle;
  }

  /// Undo the projection's vertical flattening for the touch vector.
  static double pointerAngle(Offset position, Offset center) =>
      math.atan2((position.dy - center.dy) * 1.65, position.dx - center.dx);
}
