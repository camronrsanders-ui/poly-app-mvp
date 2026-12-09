import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'orbit_night_sky.dart';
import 'orbit_scene_motion.dart';
import 'shooting_star_mark.dart';

/// The phases of the Shooting Star arrival sequence (checklist D9,
/// founder mix 2026-12-09): a comet approaches, blooms once into
/// the supernova, and settles into the steady glint.
enum ShootingStarFlightPhase { approach, bloom, settle }

/// Which phase a linear [progress] (0–1 over the flight's 1900 ms)
/// falls in. The bloom is a single local event: no repeated flash,
/// no screen-wide brightening.
ShootingStarFlightPhase shootingStarFlightPhaseAt(double progress) {
  final millis = progress * _ShootingStarPainter.durationMs;
  if (millis < _ShootingStarPainter.approachMs) {
    return ShootingStarFlightPhase.approach;
  }
  if (millis < _ShootingStarPainter.bloomEndMs) {
    return ShootingStarFlightPhase.bloom;
  }
  return ShootingStarFlightPhase.settle;
}

/// The shooting-star arrival treatment (checklist D9): on open, a
/// comet with a truly tapered tail dives across the night sky,
/// blooms once into the supernova, and settles into the Starlight
/// Glint, which stays. With reduced motion there is no flight — a
/// static glint badge sits in the sky instead. The widget is
/// decorative: it carries no information the text of the screen
/// does not also carry.
///
/// Sequence (1900 ms, linear): approach 0–700 ms, bloom
/// 700–1250 ms, settle 1250–1900 ms.
class ShootingStarFlight extends StatefulWidget {
  const ShootingStarFlight({super.key, this.height = 110});

  final double height;

  @override
  State<ShootingStarFlight> createState() => _ShootingStarFlightState();
}

class _ShootingStarFlightState extends State<ShootingStarFlight>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;
  bool _reduceMotion = false;
  bool _started = false;

  /// True once the one-shot arrival has been interrupted before it
  /// could finish — Reduce Motion switched on, or the app left the
  /// foreground. An interrupted arrival is finished, not paused: when
  /// motion returns, the painter is pinned to its settled end state —
  /// never a frozen mid-bloom frame, and never a replayed burst.
  bool _interrupted = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: _ShootingStarPainter.durationMs),
    );
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = OrbitSceneMotion.reduceMotion(MediaQuery.maybeOf(context));
    _reduceMotion = reduce;
    if (reduce) {
      // Showing the static mark spends the arrival: a flight caught
      // mid-air is interrupted, and a flight that had not started yet
      // has missed its moment. Neither may play out late.
      if (!_controller.isCompleted) _interrupted = true;
      _controller.stop();
      return;
    }
    if (_interrupted) {
      // Motion is back after an interruption: show the settled mark.
      _settle();
      return;
    }
    // The flight plays once, when the band first appears with motion
    // allowed. It does not replay on later dependency changes.
    if (!_started) {
      _started = true;
      _controller.forward();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Backgrounding mid-arrival finishes the arrival: when the app
    // returns, the settled mark is on screen — not a frozen frame
    // from the moment the app left, and not a second burst.
    if (state != AppLifecycleState.resumed && !_controller.isCompleted) {
      _interrupted = true;
      _settle();
    }
  }

  /// Pin the painter to its settled end state (progress 1).
  void _settle() {
    if (!_controller.isCompleted) _controller.value = 1;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const OrbitNightSky(),
          if (_reduceMotion)
            const Center(
              child:
                  _StaticStarBadge(key: ValueKey('shooting-star-static-badge')),
            )
          else
            AnimatedBuilder(
              animation: _controller,
              builder: (context, _) {
                return CustomPaint(
                  painter: _ShootingStarPainter(_controller.value),
                );
              },
            ),
        ],
      ),
    );
  }
}

class _StaticStarBadge extends StatelessWidget {
  const _StaticStarBadge({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 54,
      height: 54,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: const Color(0x33FFD97A),
        border: Border.all(color: const Color(0xFFFFD97A), width: 1.4),
      ),
      child: const Center(child: ShootingStarGlint(size: 32)),
    );
  }
}

class _ShootingStarPainter extends CustomPainter {
  const _ShootingStarPainter(this.progress);

  /// Linear progress: 0 = the comet has not entered; 1 = the glint
  /// sits settled in the sky.
  final double progress;

  static const int durationMs = 1900;
  static const int approachMs = 700;
  static const int bloomEndMs = 1250;

  double get _millis => progress * durationMs;

  ShootingStarFlightPhase get phase => shootingStarFlightPhaseAt(progress);

  /// The supernova's single rise-and-decay envelope: a fast rise as
  /// the bloom opens, then one continuous decay — it never pulses
  /// twice.
  double get bloomEnvelope {
    final since = _millis - approachMs;
    if (since <= 0) return 0;
    final rise = math.sin(math.pi / 2 * math.min(1.0, since / 70));
    final decay = math.exp(-math.max(0.0, since - 70) / 260);
    return rise * decay;
  }

  /// How fully the settled glint has arrived: 0 until the settle
  /// phase, easing to 1 a third of a second into it, then steady.
  double get settleGlintOpacity {
    final raw = ((_millis - bloomEndMs) / 300).clamp(0.0, 1.0).toDouble();
    return raw * raw * (3 - 2 * raw);
  }

  /// The comet's presence: full during the approach, gone shortly
  /// after the bloom opens (its light becomes the supernova's).
  double get _cometAlpha {
    if (_millis <= approachMs) return 1;
    return (1 - (_millis - approachMs) / 150).clamp(0.0, 1.0).toDouble();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0 || size.isEmpty) return;
    final unit = math.min(size.width / 380, size.height / 110);
    if (unit <= 0) return;
    final center = Offset(size.width * 0.5, size.height * 0.58);

    final cometAlpha = _cometAlpha;
    if (cometAlpha > 0) _paintComet(canvas, size, center, unit, cometAlpha);

    final envelope = bloomEnvelope;
    if (envelope > 0.02) {
      final bloomQ = ((_millis - approachMs) / (bloomEndMs - approachMs))
          .clamp(0.0, 1.0)
          .toDouble();
      final growth = _easeOutCubic(bloomQ);
      final settleShrink = 1 - 0.08 * settleGlintOpacity;
      SupernovaArtwork.paint(
        canvas,
        center: center,
        radius: 44 * unit * (0.38 + 0.62 * growth) * settleShrink,
        opacity: envelope,
        ringScale: 1 + 0.5 * growth,
      );
      if (phase == ShootingStarFlightPhase.bloom) {
        _paintSparks(canvas, center, unit, bloomQ);
      }
    }

    final glintOpacity = settleGlintOpacity;
    if (glintOpacity > 0) {
      GlintArtwork.paint(
        canvas,
        center: center,
        size: 62 * unit * (0.85 + 0.15 * glintOpacity),
        opacity: glintOpacity,
      );
    }
  }

  void _paintComet(
    Canvas canvas,
    Size size,
    Offset end,
    double unit,
    double alpha,
  ) {
    final start = Offset(size.width * 1.04, -size.height * 0.16);
    final control = Offset(size.width * 0.80, size.height * 0.06);
    final a = (_millis / approachMs).clamp(0.0, 1.0).toDouble();
    // Accelerating dive, adapted from the Supernova Landing study:
    // a slow leave, then a fast fall into the bloom point.
    final headT = 0.35 * a + 0.65 * math.pow(a, 1.75).toDouble();
    final depth = 0.55 + 0.45 * headT;
    final head = _pointOnCurve(start, control, end, headT);
    final tailT = math.max(0.0, headT - 0.34);

    // The truly tapered tail: three layered ribbons that narrow to
    // a point at the tip and widen toward the nucleus.
    const layers = [
      (halfWidth: 11.0, opacity: 0.20),
      (halfWidth: 6.5, opacity: 0.38),
      (halfWidth: 3.2, opacity: 0.85),
    ];
    for (final layer in layers) {
      _paintTailRibbon(
        canvas,
        start,
        control,
        end,
        tailT,
        headT,
        layer.halfWidth * unit * depth,
        layer.opacity * alpha,
      );
    }

    // The nucleus: glow, gradient core, white highlight.
    final glowRadius = 23 * unit * depth;
    canvas.drawCircle(
      head,
      glowRadius,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color(0xFFFFE9A8).withValues(alpha: 0.6 * alpha),
            const Color(0xFFFFD97A).withValues(alpha: 0.22 * alpha),
            const Color(0xFFFFD97A).withValues(alpha: 0),
          ],
          stops: const [0, 0.55, 1],
        ).createShader(Rect.fromCircle(center: head, radius: glowRadius)),
    );
    final coreRadius = 10 * unit * depth;
    canvas.drawCircle(
      head,
      coreRadius,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color(0xFFFFFDF4).withValues(alpha: alpha),
            const Color(0xFFFFE9A8).withValues(alpha: alpha),
            const Color(0xFFFFD97A).withValues(alpha: alpha),
          ],
          stops: const [0, 0.6, 1],
        ).createShader(Rect.fromCircle(center: head, radius: coreRadius)),
    );
    canvas.drawCircle(
      head + const Offset(-2.5, -2.5) * unit * depth,
      4 * unit * depth,
      Paint()..color = const Color(0xFFFFFDF4).withValues(alpha: alpha),
    );
  }

  void _paintTailRibbon(
    Canvas canvas,
    Offset start,
    Offset control,
    Offset end,
    double tailT,
    double headT,
    double halfWidth,
    double opacity,
  ) {
    if (headT <= tailT || opacity <= 0) return;
    const samples = 22;
    final left = <Offset>[];
    final right = <Offset>[];
    for (var i = 0; i <= samples; i++) {
      final u = i / samples;
      final t = tailT + (headT - tailT) * u;
      final point = _pointOnCurve(start, control, end, t);
      final tangent = _tangentOnCurve(start, control, end, t);
      final length = tangent.distance;
      if (length == 0) continue;
      final normal = Offset(-tangent.dy / length, tangent.dx / length);
      // Zero at the tip, full width at the nucleus: a true taper.
      final w = halfWidth * math.pow(u, 1.6).toDouble();
      left.add(point + normal * w);
      right.add(point - normal * w);
    }
    if (left.length < 2) return;
    // One closed contour: the left edge followed by the reversed
    // right edge. (Separate addPolygon calls would start new
    // subpaths and fill as two slivers with a gap.)
    final path = Path()..addPolygon([...left, ...right.reversed], true);
    final tailPoint = _pointOnCurve(start, control, end, tailT);
    final headPoint = _pointOnCurve(start, control, end, headT);
    canvas.drawPath(
      path,
      Paint()
        ..shader = LinearGradient(
          colors: [
            const Color(0xFFD9A441).withValues(alpha: 0),
            const Color(0xFFFFD97A).withValues(alpha: 0.55 * opacity),
            const Color(0xFFFFE9A8).withValues(alpha: opacity),
          ],
          stops: const [0, 0.55, 1],
        ).createShader(Rect.fromPoints(tailPoint, headPoint)),
    );
  }

  /// One ring of sparks thrown off by the bloom — they travel
  /// outward once and fade; nothing repeats.
  void _paintSparks(Canvas canvas, Offset center, double unit, double bloomQ) {
    final since = _millis - approachMs;
    final rise = math.sin(math.pi / 2 * math.min(1.0, since / 70));
    final spread = _easeOutCubic(bloomQ);
    final fade = math.pow(1 - bloomQ, 1.4).toDouble();
    final paint = Paint()..strokeCap = StrokeCap.round;
    for (var i = 0; i < 18; i++) {
      final angle = i * math.pi / 9 + math.sin(i * 12.4) * 0.16;
      final ray = Offset(math.cos(angle), 0.59 * math.sin(angle));
      final speed = (28 + (i * 19 % 41)) * unit;
      final start = center + ray * (8 * unit + speed * spread);
      paint
        ..color = (i % 3 == 0
                ? const Color(0xFFFFE9A8)
                : i % 3 == 1
                    ? const Color(0xFFFFD97A)
                    : const Color(0xFFD9A441))
            .withValues(alpha: 0.82 * rise * fade)
        ..strokeWidth = (i % 3 == 0 ? 1.8 : 1.2) * unit;
      canvas.drawLine(start, start + ray * (9 * unit * (1 - bloomQ)), paint);
    }
  }

  double _easeOutCubic(double x) => 1 - math.pow(1 - x, 3).toDouble();

  Offset _pointOnCurve(Offset start, Offset control, Offset end, double t) {
    final inverse = 1 - t;
    return Offset(
      inverse * inverse * start.dx +
          2 * inverse * t * control.dx +
          t * t * end.dx,
      inverse * inverse * start.dy +
          2 * inverse * t * control.dy +
          t * t * end.dy,
    );
  }

  Offset _tangentOnCurve(Offset start, Offset control, Offset end, double t) {
    return Offset(
      2 * (1 - t) * (control.dx - start.dx) + 2 * t * (end.dx - control.dx),
      2 * (1 - t) * (control.dy - start.dy) + 2 * t * (end.dy - control.dy),
    );
  }

  @override
  bool shouldRepaint(_ShootingStarPainter oldDelegate) =>
      oldDelegate.progress != progress;
}
