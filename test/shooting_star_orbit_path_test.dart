import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/widgets/shooting_star_celestial.dart';

void main() {
  const radius = 46.0;
  const center = Offset(160, 107);
  const path = ShootingStarOrbitPath(center, radius, Size(390, 210));

  test('the star follows the painted middle ring on send and receive', () {
    final rect = ShootingStarOrbitPath.ringRect(radius, 1);
    final tilt = -ShootingStarOrbitPath.tilt;
    for (final departing in [true, false]) {
      var back = 0;
      var front = 0;
      for (var n = 0; n <= 100; n++) {
        final t = n / 100;
        if (path.angleAt(t, departing: departing) == null) continue;
        final delta = path.at(t, departing: departing) - center;
        final x = (delta.dx * math.cos(tilt) - delta.dy * math.sin(tilt)) /
            (rect.width / 2);
        final y = (delta.dx * math.sin(tilt) + delta.dy * math.cos(tilt)) /
            (rect.height / 2);
        expect(x * x + y * y, closeTo(1, 1e-9));
        if (path.isBehind(t, departing: departing)) {
          back++;
        } else {
          front++;
        }
      }
      expect(back, greaterThan(10));
      expect(front, greaterThan(10));
    }
    expect(path.at(1, departing: true).dx, greaterThan(path.size.width));
    expect(path.at(0, departing: false).dx, greaterThan(path.size.width));
    expect((path.at(1, departing: false) - path.capturePoint).distance,
        lessThan(1e-9));
  });

  test('there is no velocity snap leaving or joining the ring', () {
    const h = .00001;
    for (final departing in [true, false]) {
      final t = departing
          ? ShootingStarOrbitPath.departureOffRing
          : ShootingStarOrbitPath.arrivalOnRing;
      Offset point(double time) => path.at(time, departing: departing);
      expect((point(t) - path.capturePoint).distance, lessThan(1e-9));
      final before = (point(t) - point(t - h)) / h;
      final after = (point(t + h) - point(t)) / h;
      expect((before - after).distance, lessThan(1));
    }
  });
}
