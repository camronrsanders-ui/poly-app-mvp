import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'orbit_night_sky.dart';
import 'orbit_scene_motion.dart';

/// The shooting-star arrival treatment (checklist D9): on open, a star
/// dives through the night sky into a single localized Supernova pulse.
/// With reduced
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
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;
  bool _reduceMotion = false;
  bool _resolved = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = OrbitSceneMotion.reduceMotion(MediaQuery.maybeOf(context));
    final foreground = WidgetsBinding.instance.lifecycleState;
    if (_reduceMotion ||
        !TickerMode.valuesOf(context).enabled ||
        (foreground != null && foreground != AppLifecycleState.resumed)) {
      _settleWithoutReplay();
    } else if (!_resolved) {
      _resolved = true;
      _controller.forward();
    }
  }

  void _settleWithoutReplay() {
    _resolved = true;
    if (_controller.value < 1) _controller.value = 1;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _settleWithoutReplay();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeSemantics(
        child: SizedBox(
          height: widget.height,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const OrbitNightSky(),
              if (_reduceMotion)
                const Center(
                  child: _StaticStarBadge(
                      key: ValueKey('shooting-star-static-badge')),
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
        ),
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

  /// Progress is linear so phase boundaries stay at their design times.
  final double progress;

  static const _approachEnd = 780 / 1400;
  static const _violet = Color(0xFFCAA1FF);
  static const _blue = Color(0xFF9FC7FF);
  static const _warm = Color(0xFFFFEFDA);

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0 || size.isEmpty) return;
    final center = Offset(size.width * .5, size.height * .69);
    final unit = math.min(size.width / 380, size.height / 110);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    if (progress < _approachEnd) {
      _approach(canvas, size, center, unit);
    } else {
      _impact(canvas, center, unit, (progress - _approachEnd) * 1400);
    }
    canvas.restore();
  }

  void _approach(Canvas canvas, Size size, Offset end, double unit) {
    final start = Offset(size.width * 1.06, -size.height * .18);
    final control = Offset(size.width * .82, size.height * .07);
    final t = progress / _approachEnd;
    final phase = .35 * t + .65 * math.pow(t, 1.75).toDouble();
    final head = _pointOnCurve(start, control, end, phase);
    final depth = .24 + phase * .96;
    final paint = Paint()..strokeCap = StrokeCap.round;
    final tail = math.max(0.0, phase - .30);
    for (var i = 0; i < 18; i++) {
      final f = (i + 1) / 18;
      final p0 = tail + (phase - tail) * i / 18;
      final p1 = tail + (phase - tail) * f;
      final a = _pointOnCurve(start, control, end, p0);
      final b = _pointOnCurve(start, control, end, p1);
      paint
        ..color = _violet.withValues(alpha: .24 * f)
        ..strokeWidth = (2 + 8 * f) * unit * depth;
      canvas.drawLine(a, b, paint);
      paint
        ..color = _blue.withValues(alpha: .86 * f * f)
        ..strokeWidth = (1 + 2.4 * f) * unit * depth;
      canvas.drawLine(a, b, paint);
    }
    _bloom(canvas, head, 24 * unit * depth, .54, _blue);
    canvas.drawPath(
      _sparklePath(head, 13 * unit * depth),
      Paint()..color = _warm,
    );
  }

  void _impact(Canvas canvas, Offset center, double unit, double millis) {
    final q = (millis / 500).clamp(0.0, 1.0).toDouble();
    // A single rise and continuous decay. No full-screen tint, strobe,
    // periodic pulse, or repeated emission.
    final rise = math.sin(math.pi / 2 * (millis / 42).clamp(0.0, 1.0));
    final decay = math.exp(-math.max(0.0, millis - 42) / 96);
    final peak = millis < 500 ? rise * decay : 0.0;
    final paint = Paint()..strokeCap = StrokeCap.round;
    if (peak > 0) {
      _bloom(canvas, center, (63 + 19 * q) * unit, .83 * peak, _violet);
      _bloom(canvas, center, 31 * unit, .97 * peak, _warm);
      final beam = Offset(92 * unit, -16 * unit);
      paint
        ..shader = LinearGradient(
          colors: [
            Colors.transparent,
            _warm.withValues(alpha: .95 * peak),
            Colors.transparent
          ],
        ).createShader(Rect.fromPoints(center - beam, center + beam))
        ..strokeWidth = 1.6 * unit;
      canvas.drawLine(center - beam, center + beam, paint);
      paint.shader = null;
      final spread = Curves.easeOutCubic.transform(q);
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(-.17);
      paint
        ..style = PaintingStyle.stroke
        ..color = _blue.withValues(alpha: .6 * rise * (1 - q))
        ..strokeWidth = (1.7 - q) * unit;
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset.zero,
          width: (20 + 194 * spread) * unit,
          height: (9 + 65 * spread) * unit,
        ),
        paint,
      );
      canvas.restore();
      paint.style = PaintingStyle.fill;
      for (var i = 0; i < 18; i++) {
        final angle = i * math.pi / 9 + math.sin(i * 12.4) * .16;
        final ray = Offset(math.cos(angle), .59 * math.sin(angle));
        final speed = (28 + (i * 19 % 41)) * unit;
        final start = center + ray * (8 * unit + speed * spread);
        paint
          ..color = (i % 3 == 0
                  ? _warm
                  : i % 3 == 1
                      ? _blue
                      : _violet)
              .withValues(alpha: .82 * rise * math.pow(1 - q, 1.4).toDouble())
          ..strokeWidth = (i % 3 == 0 ? 1.8 : 1.2) * unit;
        canvas.drawLine(start, start + ray * (9 * unit * (1 - q)), paint);
      }
    }
    _bloom(canvas, center, 21 * unit, .23, _violet);
    canvas.drawPath(
      _sparklePath(center, (10 + 19 * peak) * unit),
      Paint()..color = _warm,
    );
  }

  void _bloom(
      Canvas canvas, Offset center, double radius, double alpha, Color color) {
    if (radius <= 0 || alpha <= 0) return;
    final bounds = Rect.fromCircle(center: center, radius: radius);
    canvas.drawCircle(
        center,
        radius,
        Paint()
          ..shader = RadialGradient(
            colors: [
              color.withValues(alpha: alpha),
              color.withValues(alpha: alpha * .3),
              color.withValues(alpha: 0)
            ],
            stops: const [0, .29, 1],
          ).createShader(bounds));
  }

  Offset _pointOnCurve(Offset start, Offset control, Offset end, double t) {
    final inverse = 1 - t;
    return start * (inverse * inverse) +
        control * (2 * inverse * t) +
        end * (t * t);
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
