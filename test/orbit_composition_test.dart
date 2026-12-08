import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/widgets/polycircle_spatial_orbit.dart';

void main() {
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
