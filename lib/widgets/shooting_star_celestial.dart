import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'orbit_scene_motion.dart';
import 'shooting_star_mark.dart';

const _pink = Color(0xffff4ecb);
const _violet = Color(0xffa15aff);
const _blue = Color(0xff567aff);
const _mint = Color(0xff56f4ff);
const _gold = Color(0xffffd97a);
const _white = Color(0xfffff9e9);

double _clamp(double x) => x.clamp(0.0, 1.0).toDouble();
double _ease(double x) => 1 - math.pow(1 - _clamp(x), 3).toDouble();
Color _a(Color c, double a) => c.withValues(alpha: _clamp(a));

/// A short, non-interactive celebration attached only to a confirmed send.
/// Call the returned cleanup when leaving the owning screen.
VoidCallback? showShootingStarDeparture(BuildContext context) {
  final overlay = Overlay.maybeOf(context);
  final route = ModalRoute.of(context);
  if (overlay == null ||
      route?.isCurrent == false ||
      !TickerMode.valuesOf(context).enabled ||
      OrbitSceneMotion.reduceMotion(MediaQuery.maybeOf(context)) ||
      (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) !=
          AppLifecycleState.resumed) {
    return null;
  }
  var active = true;
  late final OverlayEntry entry;
  late final void Function(AnimationStatus) checkRoute;
  void close() {
    if (!active) return;
    active = false;
    route?.animation?.removeStatusListener(checkRoute);
    route?.secondaryAnimation?.removeStatusListener(checkRoute);
    entry.remove();
    entry.dispose();
  }

  checkRoute = (AnimationStatus _) {
    if (route?.isCurrent == false) close();
  };

  entry = OverlayEntry(
    builder: (context) =>
        Positioned.fill(child: ShootingStarDeparture(onFinished: close)),
  );
  overlay.insert(entry);
  route?.animation?.addStatusListener(checkRoute);
  route?.secondaryAnimation?.addStatusListener(checkRoute);
  return close;
}

class ShootingStarDeparture extends StatefulWidget {
  const ShootingStarDeparture({super.key, required this.onFinished});
  final VoidCallback onFinished;

  @override
  State<ShootingStarDeparture> createState() => _DepartureState();
}

class _DepartureState extends State<ShootingStarDeparture>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _clock;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _clock = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1450),
    )..addStatusListener(_onStatus);
    _clock.forward();
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) _finish();
  }

  void _finish() {
    _clock.stop();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onFinished();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!TickerMode.valuesOf(context).enabled ||
        OrbitSceneMotion.reduceMotion(MediaQuery.maybeOf(context))) {
      _finish();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _finish();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: ExcludeSemantics(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: ConstrainedBox(
                constraints:
                    const BoxConstraints(maxWidth: 460, maxHeight: 252),
                child: AspectRatio(
                  aspectRatio: 1.5,
                  child: AnimatedBuilder(
                    animation: _clock,
                    builder: (context, _) => Opacity(
                      opacity: math.min(
                        _ease(_clock.value / .12),
                        1 - _ease((_clock.value - .76) / .24),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(25),
                        child: CustomPaint(
                          key: const ValueKey('shooting-star-departure'),
                          painter: CelestialStarPainter(
                            departing: true,
                            progress: _clock.value,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

/// Flight and painted middle ring share one projected ellipse.
class ShootingStarOrbitPath {
  const ShootingStarOrbitPath(this.center, this.radius, this.size);
  final Offset center;
  final double radius;
  final Size size;

  static const tilt = -.36;
  static const departureOffRing = .58;
  static const arrivalOnRing = 700 / 1900;
  static const _release = .90;
  static const _lap = 2 * math.pi;

  static Rect ringRect(double radius, int index) => Rect.fromCenter(
        center: Offset.zero,
        width: 2 * radius * (1.48 + index * .15),
        height: radius * (.50 + index * .095),
      );

  Offset _rotate(Offset local) => Offset(
        local.dx * math.cos(tilt) - local.dy * math.sin(tilt),
        local.dx * math.sin(tilt) + local.dy * math.cos(tilt),
      );

  Offset _ring(double angle) {
    final rect = ringRect(radius, 1);
    return center +
        _rotate(Offset(
          rect.width / 2 * math.cos(angle),
          rect.height / 2 * math.sin(angle),
        ));
  }

  Offset _tangent(double angle) {
    final rect = ringRect(radius, 1);
    return _rotate(Offset(
      -rect.width / 2 * math.sin(angle),
      rect.height / 2 * math.cos(angle),
    ));
  }

  double? angleAt(double progress, {required bool departing}) {
    if (departing) {
      return progress <= departureOffRing
          ? _release + _lap * (1 - progress / departureOffRing)
          : null;
    }
    if (progress < arrivalOnRing) return null;
    final q = _clamp((progress - arrivalOnRing) / (1 - arrivalOnRing));
    return _release + _lap * q * (2 - q);
  }

  bool isBehind(double progress, {required bool departing}) {
    final angle = angleAt(progress, departing: departing);
    return angle != null && math.sin(angle) < 0;
  }

  Offset get capturePoint => _ring(_release);

  Offset at(double progress, {required bool departing}) {
    final angle = angleAt(progress, departing: departing);
    if (angle != null) return _ring(angle);
    final join = capturePoint;
    final tangent = _tangent(_release);
    final edge = Offset(size.width * 1.20, -size.height * .30);
    if (departing) {
      final t = (progress - departureOffRing) / (1 - departureOffRing);
      final exitControl = join -
          tangent * (_lap * (1 - departureOffRing) / departureOffRing / 3);
      return _curve(join, exitControl, edge + Offset(-radius, radius), edge, t);
    }
    final t = progress / arrivalOnRing;
    final entryControl =
        join - tangent * (2 * _lap * arrivalOnRing / (1 - arrivalOnRing) / 3);
    return _curve(edge, edge + Offset(-radius * .3, 0), entryControl, join, t);
  }

  static Offset _curve(Offset a, Offset b, Offset c, Offset d, double t) {
    final k = 1 - t;
    return a * (k * k * k) +
        b * (3 * k * k * t) +
        c * (3 * k * t * t) +
        d * (t * t * t);
  }
}

/// Shared native artwork. Paint-only, no assets or stored identity.
class CelestialStarPainter extends CustomPainter {
  const CelestialStarPainter({
    required this.departing,
    required this.progress,
    this.bloom = 0,
    this.settle = 0,
  });

  final bool departing;
  final double progress;
  final double bloom;
  final double settle;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final u = math.min(size.width / 390, size.height / 210);
    final c = Offset(size.width * (departing ? .42 : .5), size.height * .54);
    final bright = departing ? _pink : _mint;
    final accent = departing ? _violet : _blue;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xff08071c),
    );
    _glow(canvas, c, 156 * u, accent, .32);
    _glow(canvas, c + const Offset(99, -42) * u, 94 * u, bright, .15);
    final sky = math.Random(2907);
    for (var i = 0; i < 64; i++) {
      final x = sky.nextDouble(), y = sky.nextDouble(), v = sky.nextDouble();
      canvas.drawCircle(
        Offset(x * size.width, y * size.height),
        (.45 + .9 * v) * u,
        Paint()..color = _a(i % 6 == 0 ? bright : _white, .12 + .46 * v),
      );
    }

    final r = (departing ? 46 : 48) * u;
    final warm = departing ? _ease(progress / .25) : .32 + .68 * settle;
    _planet(canvas, c, r, bright, accent, warm);
    final orbit = ShootingStarOrbitPath(c, r, size);
    final surface = orbit.capturePoint;
    final rest = settle * _ease((progress - .94) / .06);
    final opacity = departing
        ? _ease(progress / .085) * (1 - _ease((progress - .90) / .10))
        : 1 - rest;
    _comet(canvas, orbit, u, bright, opacity);
    if (departing) {
      _glow(
        canvas,
        surface,
        27 * u,
        _gold,
        .53 * math.exp(-math.pow((progress - .58) / .059, 2)),
      );
    } else {
      if (bloom > .012) {
        final shock = _ease((progress * 1900 - 700) / 520);
        _glow(canvas, surface, (31 + 39 * shock) * u, _mint, .75 * bloom);
        _glow(canvas, surface, (17 + 19 * shock) * u, _gold, .94 * bloom);
        canvas.drawCircle(
          surface,
          (11 + 55 * shock) * u,
          Paint()
            ..color = _a(_mint, .78 * bloom)
            ..style = PaintingStyle.stroke
            ..strokeWidth = math.max(.7, 2.5 * u * (1 - shock)),
        );
        for (var i = 0; i < 13; i++) {
          final angle = i * 2.39996;
          final travel = (19 + (36 + (i % 4) * 10) * shock) * u;
          final mote =
              surface + Offset(math.cos(angle), math.sin(angle)) * travel;
          canvas.drawCircle(
            mote,
            (1.15 + (i % 3) * .5) * u,
            Paint()..color = _a(i.isEven ? _gold : _mint, bloom * .86),
          );
        }
      }
      if (rest > 0) {
        GlintArtwork.paint(
          canvas,
          center: surface,
          size: 26 * u,
          opacity: rest,
        );
      }
    }
    canvas.restore();
  }

  static void _glow(
    Canvas canvas,
    Offset c,
    double r,
    Color color,
    double amount,
  ) {
    if (r <= 0 || amount <= 0) return;
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = RadialGradient(
          colors: [_a(color, amount), _a(color, amount * .43), _a(color, 0)],
          stops: const [0, .42, 1],
        ).createShader(Rect.fromCircle(center: c, radius: r)),
    );
  }

  static void _planet(
    Canvas canvas,
    Offset c,
    double r,
    Color light,
    Color accent,
    double warm,
  ) {
    final disk = Rect.fromCircle(center: c, radius: r);
    _glow(canvas, c, r * 1.82, light, .23 + .16 * warm);
    void ring(bool front) {
      canvas.save();
      canvas.translate(c.dx, c.dy);
      canvas.rotate(ShootingStarOrbitPath.tilt);
      for (var i = 0; i < 3; i++) {
        final rect = ShootingStarOrbitPath.ringRect(r, i);
        canvas.drawArc(
          rect,
          front ? 0 : math.pi,
          math.pi,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = (i == 1 ? .032 : .014) * r
            ..shader = LinearGradient(
              colors: [
                _a(light, front ? .65 : .30),
                _a(_gold, front ? .63 : .23),
                _a(accent, front ? .82 : .45),
              ],
            ).createShader(rect),
        );
      }
      canvas.restore();
    }

    ring(false);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-.52, -.68),
          radius: 1.1,
          colors: [
            const Color(0xffc676e9),
            _a(accent, 1),
            const Color(0xff221243),
            const Color(0xff09081c),
          ],
          stops: const [0, .35, .68, 1],
        ).createShader(disk),
    );
    canvas.save();
    canvas.clipPath(Path()..addOval(disk));
    final texture = math.Random(318);
    for (var i = 0; i < 22; i++) {
      final y = (i / 21 * 2 - 1) * r;
      final jag = texture.nextDouble() * r * .67;
      final line = Path()
        ..moveTo(c.dx - r * 1.2, c.dy + y + r * .27)
        ..cubicTo(
          c.dx - r * .31,
          c.dy + y - jag,
          c.dx + r * .20,
          c.dy + y + jag * .7,
          c.dx + r * 1.2,
          c.dy + y - r * .29,
        );
      canvas.drawPath(
        line,
        Paint()
          ..color = _a(i % 4 == 0 ? _gold : light, i % 4 == 0 ? .52 : .18)
          ..style = PaintingStyle.stroke
          ..strokeWidth = r * (.011 + texture.nextDouble() * .057),
      );
    }
    for (var i = 0; i < 65; i++) {
      final pos = c +
          Offset(texture.nextDouble() * 2 - 1, texture.nextDouble() * 2 - 1) *
              r;
      canvas.drawCircle(
        pos,
        r * (.006 + texture.nextDouble() * .016),
        Paint()..color = _a(i.isEven ? light : _white, .22),
      );
    }
    canvas.restore();
    canvas.drawCircle(
      c,
      r - .55,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = r * .044
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [_white, light, _a(accent, .50), _a(accent, .12)],
          stops: const [0, .35, .67, 1],
        ).createShader(disk),
    );
    ring(true);
  }

  void _comet(
    Canvas canvas,
    ShootingStarOrbitPath orbit,
    double u,
    Color color,
    double opacity,
  ) {
    if (opacity <= 0) return;
    final skyMinusPlanet = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & orbit.size)
      ..addOval(Rect.fromCircle(center: orbit.center, radius: orbit.radius));
    void drawAt(double time, VoidCallback draw) {
      canvas.save();
      if (orbit.isBehind(time, departing: departing)) {
        canvas.clipPath(skyMinusPlanet);
      }
      draw();
      canvas.restore();
    }

    final depth = orbit.isBehind(progress, departing: departing) ? .70 : 1.0;
    for (var i = 1; i <= 26; i++) {
      final t = i / 26;
      const tail = .15;
      final t0 = math.max(0.0, progress - tail * (1 - (i - 1) / 26));
      final t1 = math.max(0.0, progress - tail * (1 - t));
      final a = orbit.at(t0, departing: departing);
      final b = orbit.at(t1, departing: departing);
      if ((a - b).distance < .05) continue;
      drawAt((t0 + t1) / 2, () {
        canvas.drawLine(
            a,
            b,
            Paint()
              ..strokeCap = StrokeCap.round
              ..strokeWidth = (1 + 13 * t) * u * depth
              ..color = _a(color, t * t * .32 * opacity));
        canvas.drawLine(
            a,
            b,
            Paint()
              ..strokeCap = StrokeCap.round
              ..strokeWidth = (.55 + 4 * t) * u * depth
              ..color = _a(
                  Color.lerp(color, _white, t * .82)!, t * t * .93 * opacity));
      });
    }
    final h = orbit.at(progress, departing: departing);
    drawAt(progress, () {
      _glow(canvas, h, 25 * u * depth, color, .78 * opacity);
      _glow(canvas, h, 12 * u * depth, _gold, .81 * opacity);
      GlintArtwork.paint(canvas,
          center: h, size: 25 * u * depth, opacity: opacity);
    });
  }

  @override
  bool shouldRepaint(CelestialStarPainter old) =>
      old.progress != progress ||
      old.departing != departing ||
      old.bloom != bloom ||
      old.settle != settle;
}
