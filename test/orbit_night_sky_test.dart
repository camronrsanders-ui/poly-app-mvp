import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/widgets/orbit_night_sky.dart';

/// Fix K — the living sky. Founder ruling, Dec 10: "Make the sky
/// visibly alive, keep shooting stars special." The pre-Fix-K sky
/// moved only the nebula artwork on a 66-second loop; on the
/// founder's phone it read as frozen. These tests pin the new
/// behavior: layered parallax drift a person can actually see,
/// twinkling stars, dim distant bodies — and the two things that
/// must never happen: an ambient streak, and any motion at all
/// under Reduce Motion.
void main() {
  // Five seconds of the 66-second master loop, as a loop fraction.
  const fiveSeconds = 5 / 66;

  double travelled(NightSkyLayer layer, double from, double to) =>
      (OrbitNightSky.layerOffset(layer, to) -
              OrbitNightSky.layerOffset(layer, from))
          .distance;

  group('layered drift', () {
    test('the near layer out-drifts the sky the founder called frozen',
        () {
      // The old sky's only motion: the artwork transform, a
      // 66-second Lissajous capped at 22 by 13 logical pixels,
      // reproduced here as the baseline the new sky must beat.
      Offset oldSky(double phase) {
        final theta = 2 * math.pi * phase;
        return Offset(
          22 * math.sin(theta),
          13 * 0.65 * math.sin(2 * theta),
        );
      }

      final oldTravel = (oldSky(fiveSeconds) - oldSky(0)).distance;
      final nearTravel = travelled(NightSkyLayer.near, 0, fiveSeconds);
      expect(nearTravel, greaterThan(oldTravel),
          reason: 'near layer $nearTravel must beat the old sky $oldTravel');
      expect(nearTravel, greaterThan(14),
          reason: 'crisp stars must plainly move within five seconds');
    });

    test('parallax: the near layer travels farther than the far layer',
        () {
      final farTravel = travelled(NightSkyLayer.far, 0, fiveSeconds);
      final nearTravel = travelled(NightSkyLayer.near, 0, fiveSeconds);
      expect(farTravel, greaterThan(0));
      expect(nearTravel, greaterThan(farTravel));
    });

    test('the master loop wraps seamlessly', () {
      for (final layer in NightSkyLayer.values) {
        expect(travelled(layer, 0, 1), lessThan(1e-9),
            reason: '$layer must end the loop where it began');
      }
      final twinkling =
          OrbitNightSky.stars.firstWhere((star) => star.twinkles);
      expect(
        OrbitNightSky.starAlpha(twinkling, 0),
        closeTo(OrbitNightSky.starAlpha(twinkling, 1), 1e-9),
      );
    });
  });

  group('twinkle', () {
    test('a twinkling star breathes; a steady star holds its alpha', () {
      final twinkling =
          OrbitNightSky.stars.firstWhere((star) => star.twinkles);
      var lowest = double.infinity;
      var highest = 0.0;
      for (var i = 0; i <= 40; i++) {
        final alpha = OrbitNightSky.starAlpha(twinkling, i / 40);
        if (alpha < lowest) lowest = alpha;
        if (alpha > highest) highest = alpha;
      }
      expect(highest - lowest, greaterThan(0.2 * twinkling.baseAlpha),
          reason: 'twinkle must be a real brightness change, not a '
              'shimmer only a test could see');

      final steady =
          OrbitNightSky.stars.firstWhere((star) => !star.twinkles);
      for (final phase in [0.0, 0.21, 0.5, 0.77, 1.0]) {
        expect(OrbitNightSky.starAlpha(steady, phase), steady.baseAlpha);
      }
    });

    test('twinklers are a subset, out of phase with each other', () {
      final twinkling =
          OrbitNightSky.stars.where((star) => star.twinkles).toList();
      expect(twinkling.length, greaterThan(0));
      expect(twinkling.length, lessThan(OrbitNightSky.stars.length));
      final phases = twinkling.map((star) => star.twinklePhase).toSet();
      expect(phases.length, greaterThan(1),
          reason: 'the sky must never blink in unison');
    });

    test('every twinkle period divides the master loop', () {
      for (final star in OrbitNightSky.stars) {
        final period = star.twinklePeriodSeconds;
        if (period == null) continue;
        final cycles = 66 / period;
        expect(cycles, closeTo(cycles.roundToDouble(), 1e-6),
            reason: 'period $period would jump at the loop wrap');
      }
    });
  });

  group('distant bodies', () {
    test('few, dim, and slower than the near stars', () {
      expect(OrbitNightSky.bodies.length, lessThanOrEqualTo(5));
      for (final body in OrbitNightSky.bodies) {
        expect(body.peakAlpha, lessThanOrEqualTo(0.10),
            reason: 'a background body must stay dimmer than the orbit');
      }
      for (final start in [0.0, 0.125, 0.3, 0.55, 0.8]) {
        final nearTravel =
            travelled(NightSkyLayer.near, start, start + fiveSeconds);
        for (final body in OrbitNightSky.bodies) {
          final bodyTravel =
              (OrbitNightSky.bodyOffset(body, start + fiveSeconds) -
                      OrbitNightSky.bodyOffset(body, start))
                  .distance;
          expect(bodyTravel, lessThan(nearTravel),
              reason: 'bodies hang in the far background; they must be '
                  'the slowest thing in the sky');
        }
      }
    });

    test('the scene is capped: one painter, bounded counts', () {
      expect(OrbitNightSky.stars.length, lessThanOrEqualTo(140));
      expect(OrbitNightSky.stars.length, greaterThan(100),
          reason: 'the sky still needs enough stars to read as a sky');
    });
  });

  group('shooting stars stay special', () {
    test('the ambient sky can only draw circles — no streak primitive',
        () {
      final source =
          File('lib/widgets/orbit_night_sky.dart').readAsStringSync();
      expect(source, contains('drawCircle'),
          reason: 'the starfield paints its stars as circles');
      for (final primitive in [
        'drawLine',
        'drawPath',
        'drawRect',
        'drawRRect',
        'drawArc',
        'drawOval',
        'Path(',
      ]) {
        expect(source, isNot(contains(primitive)),
            reason: 'the ambient sky must never gain a $primitive: a '
                'streak in this app means a person reached out');
      }
    });

    test('the painter repaints only when the phase advances', () {
      final parked = OrbitNightSkyPainter(phase: 0.25);
      expect(parked.shouldRepaint(OrbitNightSkyPainter(phase: 0.25)),
          isFalse);
      expect(parked.shouldRepaint(OrbitNightSkyPainter(phase: 0.5)), isTrue);
    });
  });

  group('the widget', () {
    Widget sky({required bool reduceMotion}) {
      return MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: const SizedBox(
            width: 400,
            height: 400,
            child: OrbitNightSky(driftEnabled: true),
          ),
        ),
      );
    }

    OrbitNightSkyPainter painter(WidgetTester tester) =>
        tester
            .widget<CustomPaint>(find.byKey(OrbitNightSky.starfieldKey))
            .painter! as OrbitNightSkyPainter;

    testWidgets('the sky animates when drift is enabled', (tester) async {
      await tester.pumpWidget(sky(reduceMotion: false));
      await tester.pump();
      final first = painter(tester).phase;
      await tester.pump(const Duration(seconds: 2));
      expect(painter(tester).phase, greaterThan(first),
          reason: 'the one animation driver must advance the painter');
      expect(tester.takeException(), isNull);
    });

    testWidgets('Reduce Motion parks every animated property',
        (tester) async {
      await tester.pumpWidget(sky(reduceMotion: true));
      await tester.pump();
      final parkedPhase = painter(tester).phase;
      await tester.pump(const Duration(seconds: 5));
      // The painter's phase never advances, so drift, twinkle, and
      // the distant bodies render the identical frame forever; the
      // artwork transform stays at rest exactly as before.
      expect(painter(tester).phase, parkedPhase);
      expect(parkedPhase, 0);
      final translation = tester
          .widget<Transform>(find.byKey(OrbitNightSky.driftKey))
          .transform
          .getTranslation();
      expect(Offset(translation.x, translation.y), Offset.zero);
      expect(tester.takeException(), isNull);
    });
  });
}
