import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'orbit_night_sky.dart';
import 'orbit_scene_motion.dart';

/// The shooting-star arrival treatment (checklist D9): on open, a star
/// streaks across the night sky and lights up the band. With reduced
/// motion there is no flight — a static star badge sits in the sky
/// instead. The widget is decorative: it carries no information the
/// text of the screen does not also carry.
class ShootingStarFlight extends StatefulWidget {
  const ShootingStarFlight({super.key, this.height = 110});

  final double height;

  @override
  State<ShootingStarFlight> createState() => _ShootingStarFlightState();
}

class _ShootingStarFlightState extends State<ShootingStarFlight>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _reduceMotion = false;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = OrbitSceneMotion.reduceMotion(MediaQuery.maybeOf(context));
    _reduceMotion = reduce;
    if (reduce) {
      _controller.stop();
      return;
    }
    // The flight plays once, when the band first appears with motion
    // allowed (including a mid-session toggle away from reduced
    // motion). It does not replay on later dependency changes.
    if (!_started) {
      _started = true;
      _controller.forward();
    }
  }

  @override
  void dispose() {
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
                  painter: _ShootingStarPainter(
                    Curves.easeOutCubic.transform(_controller.value),
                  ),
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
      child: const Icon(
        Icons.star_rounded,
        color: Color(0xFFFFD97A),
        size: 30,
      ),
    );
  }
}

class _ShootingStarPainter extends CustomPainter {
  const _ShootingStarPainter(this.progress);

  /// 0 = the star has not entered; 1 = it has crossed the band.
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0 || progress >= 1) return;
    final start = Offset(size.width * 0.86, size.height * 0.10);
    final control = Offset(size.width * 0.58, size.height * 0.16);
    final end = Offset(size.width * 0.14, size.height * 0.82);
    final head = _pointOnCurve(start, control, end, progress);
    // The whole streak fades as the flight completes.
    final fade = progress < 0.8 ? 1.0 : 1.0 - (progress - 0.8) / 0.2;

    const trailSpan = 0.34;
    final trailStart = math.max(0.0, progress - trailSpan);
    const segments = 14;
    for (var i = 0; i < segments; i++) {
      final t0 = trailStart + (progress - trailStart) * (i / segments);
      final t1 = trailStart + (progress - trailStart) * ((i + 1) / segments);
      final fraction = i / (segments - 1);
      final paint = Paint()
        ..color =
            const Color(0xFFFFE9A8).withValues(alpha: 0.55 * fraction * fade)
        ..strokeWidth = 0.8 + 2.2 * fraction
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(
        _pointOnCurve(start, control, end, t0),
        _pointOnCurve(start, control, end, t1),
        paint,
      );
    }

    final glow = Paint()
      ..color = const Color(0xFFFFD97A).withValues(alpha: 0.35 * fade)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7);
    canvas.drawCircle(head, 11, glow);
    canvas.drawPath(
      _sparklePath(head, 9),
      Paint()..color = const Color(0xFFFFF3C4).withValues(alpha: fade),
    );
  }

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

  Path _sparklePath(Offset center, double radius) {
    final path = Path();
    for (var i = 0; i < 8; i++) {
      final angle = -math.pi / 2 + i * math.pi / 4;
      final length = i.isEven ? radius : radius * 0.38;
      final point = Offset(
        center.dx + length * math.cos(angle),
        center.dy + length * math.sin(angle),
      );
      if (i == 0) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
    }
    path.close();
    return path;
  }

  @override
  bool shouldRepaint(_ShootingStarPainter oldDelegate) =>
      oldDelegate.progress != progress;
}
