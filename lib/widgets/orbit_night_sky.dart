import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'orbit_scene_motion.dart';

/// Which parallax layer of the night sky a star belongs to. The far
/// layer rides close to the nebula artwork; the near layer drifts
/// faster, which is what makes the sky read as alive against the
/// still portraits in front of it.
enum NightSkyLayer { far, near }

/// One deterministic star in the shared night sky. Positions are
/// normalized to the sky's box; the painter wraps them at the edges
/// as the layer drifts.
class NightSkyStar {
  const NightSkyStar({
    required this.layer,
    required this.x,
    required this.y,
    required this.radius,
    required this.baseAlpha,
    required this.color,
    this.twinklePeriodSeconds,
    this.twinklePhase = 0,
  });

  final NightSkyLayer layer;
  final double x;
  final double y;
  final double radius;
  final double baseAlpha;
  final Color color;

  /// Seconds per twinkle cycle, or null for a steady star. Every
  /// period divides the 66-second master loop a whole number of
  /// times, so the loop wraps seamlessly.
  final double? twinklePeriodSeconds;

  /// Twinkle phase offset in radians, varied per star so the sky
  /// never blinks in unison.
  final double twinklePhase;

  bool get twinkles => twinklePeriodSeconds != null;
}

/// A large, dim, distant body in the far background — a soft glow
/// disc with no face and no label, slower and dimmer than anything
/// in the orbit, so it can never be mistaken for a person's planet.
class NightSkyBody {
  const NightSkyBody({
    required this.x,
    required this.y,
    required this.radius,
    required this.peakAlpha,
    required this.color,
    required this.phaseOffset,
  });

  final double x;
  final double y;
  final double radius;
  final double peakAlpha;
  final Color color;

  /// Offset in the body's own slow drift cycle, in radians.
  final double phaseOffset;
}

/// A shared decorative scene for Discover and My Circle. The people and
/// connection indicators belong to the caller, never to this backdrop.
///
/// The sky is alive in three quiet ways, all driven by the one drift
/// controller: the nebula artwork and two star layers drift in
/// parallax (near faster than far, both slower than a glance), a
/// subset of the stars twinkle with varied periods, and a few dim
/// distant bodies hang in the far background. It renders no streak
/// of any kind: a shooting star in this app is a person reaching
/// out, and the ambient sky never borrows that signal. Reduce
/// Motion parks every animated property at once — the controller
/// simply never advances, so every frame is the same frame.
class OrbitNightSky extends StatefulWidget {
  const OrbitNightSky({super.key, this.driftEnabled = false});

  static const baseColor = Color(0xff070a18);
  static const artworkAsset = 'assets/circle/galaxy_dark.webp';
  static const driftKey = ValueKey('orbit-night-sky-drift');
  static const starfieldKey = ValueKey('orbit-night-sky-starfield');

  /// The master loop every sky cycle divides evenly, so the whole
  /// scene repeats seamlessly: artwork and far layer at one cycle
  /// per loop, near layer at two, twinkles at 6–20.
  static const loopDuration = Duration(seconds: 66);
  static const _loopSeconds = 66.0;

  final bool driftEnabled;

  /// The deterministic star scene: 90 far stars and 45 near stars,
  /// every third star twinkling. Capped by construction — the scene
  /// is generated once from a fixed seed, never per frame.
  static final List<NightSkyStar> stars = _generateStars();

  /// The distant bodies: four soft glows, dimmer than any star's
  /// peak and slower than the far layer.
  static const List<NightSkyBody> bodies = [
    NightSkyBody(
      x: 0.16,
      y: 0.22,
      radius: 48,
      peakAlpha: 0.08,
      color: Color(0xff8d43e4),
      phaseOffset: 0.0,
    ),
    NightSkyBody(
      x: 0.84,
      y: 0.16,
      radius: 34,
      peakAlpha: 0.10,
      color: Color(0xff4a6fa5),
      phaseOffset: 1.7,
    ),
    NightSkyBody(
      x: 0.72,
      y: 0.78,
      radius: 56,
      peakAlpha: 0.06,
      color: Color(0xff6e5a9e),
      phaseOffset: 3.4,
    ),
    NightSkyBody(
      x: 0.24,
      y: 0.86,
      radius: 30,
      peakAlpha: 0.09,
      color: Color(0xff35507a),
      phaseOffset: 5.1,
    ),
  ];

  /// The pixel offset of one star layer at [phase] (0..1 of the
  /// master loop). Both layers follow the artwork's Lissajous shape;
  /// the near layer runs at twice the frequency and a wider swing,
  /// which is the parallax the eye catches.
  static Offset layerOffset(NightSkyLayer layer, double phase) {
    final (frequency, ampX, ampY) = switch (layer) {
      NightSkyLayer.far => (1.0, 8.0, 5.0),
      NightSkyLayer.near => (2.0, 18.0, 10.0),
    };
    final theta = 2 * math.pi * frequency * phase;
    return Offset(
      ampX * math.sin(theta),
      ampY * 0.65 * math.sin(2 * theta),
    );
  }

  /// A star's alpha at [phase]: steady stars hold their base alpha;
  /// twinkling stars breathe between 70% and 100% of it.
  static double starAlpha(NightSkyStar star, double phase) {
    final period = star.twinklePeriodSeconds;
    if (period == null) return star.baseAlpha;
    final elapsed = phase * _loopSeconds;
    final wave = math.sin(2 * math.pi * elapsed / period + star.twinklePhase);
    return star.baseAlpha * (0.85 + 0.15 * wave);
  }

  /// A distant body's pixel offset at [phase]: it rides at half the
  /// far layer's drift plus a slow swing of its own, so it is always
  /// the slowest thing in the sky.
  static Offset bodyOffset(NightSkyBody body, double phase) {
    final far = layerOffset(NightSkyLayer.far, phase);
    final theta = 2 * math.pi * phase + body.phaseOffset;
    return Offset(
      far.dx * 0.5 + 4 * math.sin(theta),
      far.dy * 0.5 + 2.5 * 0.65 * math.sin(2 * theta),
    );
  }

  static List<NightSkyStar> _generateStars() {
    // A tiny linear congruential generator: the scene must be
    // identical on every run and every device, with no reliance on
    // platform random seeding.
    var state = 0x5eed;
    double next() {
      state = (state * 1103515245 + 12345) & 0x7fffffff;
      return state / 0x7fffffff;
    }

    const tints = [Color(0xffe8ecff), Color(0xffb6cdff), Color(0xfffff3d6)];
    const periods = [3.3, 4.125, 5.5, 6.6, 11.0];
    final generated = <NightSkyStar>[];
    void addLayer(NightSkyLayer layer, int count, double minRadius,
        double maxRadius, double minAlpha, double maxAlpha) {
      for (var i = 0; i < count; i++) {
        final twinkles = i % 3 == 0;
        generated.add(NightSkyStar(
          layer: layer,
          x: next(),
          y: next(),
          radius: minRadius + next() * (maxRadius - minRadius),
          baseAlpha: minAlpha + next() * (maxAlpha - minAlpha),
          color: tints[(next() * tints.length).floor() % tints.length],
          twinklePeriodSeconds: twinkles
              ? periods[(next() * periods.length).floor() % periods.length]
              : null,
          twinklePhase: twinkles ? next() * 2 * math.pi : 0,
        ));
      }
    }

    addLayer(NightSkyLayer.far, 90, 0.7, 1.2, 0.30, 0.55);
    addLayer(NightSkyLayer.near, 45, 1.0, 1.7, 0.45, 0.80);
    return List.unmodifiable(generated);
  }

  @override
  State<OrbitNightSky> createState() => _OrbitNightSkyState();
}

class _OrbitNightSkyState extends State<OrbitNightSky>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _drift;
  bool _foreground = true;
  bool _tickerEnabled = true;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    _foreground = binding.lifecycleState == null ||
        binding.lifecycleState == AppLifecycleState.resumed;
    _drift = AnimationController(
      vsync: this,
      duration: OrbitNightSky.loopDuration,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _syncDrift();
  }

  @override
  void didUpdateWidget(covariant OrbitNightSky oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.driftEnabled != widget.driftEnabled) _syncDrift();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncDrift();
  }

  void _syncDrift() {
    final canDrift = widget.driftEnabled &&
        _foreground &&
        _tickerEnabled &&
        !OrbitSceneMotion.reduceMotion(MediaQuery.maybeOf(context));
    if (canDrift) {
      // Repeat starts from the existing phase, so resume never jumps.
      if (!_drift.isAnimating) _drift.repeat();
    } else {
      _drift.stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _drift.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeSemantics(
        child: ColoredBox(
          color: OrbitNightSky.baseColor,
          child: ClipRect(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final horizontal = math.min(22.0, constraints.maxWidth * .047);
                final vertical = math.min(13.0, constraints.maxHeight * .034);
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    AnimatedBuilder(
                      animation: _drift,
                      child: Transform.scale(
                        scale: 1.10,
                        child: RepaintBoundary(
                          child: Image.asset(
                            OrbitNightSky.artworkAsset,
                            fit: BoxFit.cover,
                            excludeFromSemantics: true,
                          ),
                        ),
                      ),
                      builder: (context, artwork) {
                        final phase = 2 * math.pi * _drift.value;
                        return Transform.translate(
                          key: OrbitNightSky.driftKey,
                          offset: Offset(
                            horizontal * math.sin(phase),
                            vertical * math.sin(phase * 2) * .65,
                          ),
                          child: artwork,
                        );
                      },
                    ),
                    // The living layer: distant bodies, then the two
                    // star layers, all painted by the one painter from
                    // the same controller value as the artwork drift.
                    AnimatedBuilder(
                      animation: _drift,
                      builder: (context, _) {
                        return RepaintBoundary(
                          child: CustomPaint(
                            key: OrbitNightSky.starfieldKey,
                            painter:
                                OrbitNightSkyPainter(phase: _drift.value),
                            size: Size.infinite,
                          ),
                        );
                      },
                    ),
                    // Keep header and footer controls readable independent
                    // of crop and scroll position, not the system theme.
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color(0xaa070a18),
                            Color(0x59070a18),
                            Color(0x99070a18),
                          ],
                          stops: [0, .48, 1],
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Paints the living layer of [OrbitNightSky] for one phase of the
/// master loop: the distant bodies first (farthest away), then the
/// far stars, then the near stars. It draws circles and soft radial
/// glows only — by construction there is no line, path, or streak
/// primitive available to it, so the ambient sky can never imitate
/// a Shooting Star arrival.
class OrbitNightSkyPainter extends CustomPainter {
  OrbitNightSkyPainter({required this.phase});

  /// Position in the master loop, 0..1. Reduce Motion never lets
  /// the controller advance, so a parked sky repaints the identical
  /// frame forever.
  final double phase;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final bodyPaint = Paint();
    for (final body in OrbitNightSky.bodies) {
      final offset = OrbitNightSky.bodyOffset(body, phase);
      final center = Offset(
        _wrap(body.x * size.width + offset.dx, size.width),
        _wrap(body.y * size.height + offset.dy, size.height),
      );
      final rect = Rect.fromCircle(center: center, radius: body.radius);
      bodyPaint.shader = RadialGradient(
        colors: [
          body.color.withValues(alpha: body.peakAlpha),
          body.color.withValues(alpha: 0),
        ],
      ).createShader(rect);
      canvas.drawCircle(center, body.radius, bodyPaint);
    }

    final starPaint = Paint();
    for (final layer in NightSkyLayer.values) {
      final offset = OrbitNightSky.layerOffset(layer, phase);
      for (final star in OrbitNightSky.stars) {
        if (star.layer != layer) continue;
        final center = Offset(
          _wrap(star.x * size.width + offset.dx, size.width),
          _wrap(star.y * size.height + offset.dy, size.height),
        );
        starPaint.color = star.color
            .withValues(alpha: OrbitNightSky.starAlpha(star, phase));
        canvas.drawCircle(center, star.radius, starPaint);
      }
    }
  }

  /// Wrap a coordinate into the box with a small margin, so a star
  /// drifting off one edge re-enters from the other instead of
  /// piling up at the border.
  static double _wrap(double value, double extent) {
    const margin = 4.0;
    final span = extent + 2 * margin;
    return (value + margin) % span - margin;
  }

  @override
  bool shouldRepaint(OrbitNightSkyPainter oldDelegate) =>
      oldDelegate.phase != phase;
}
