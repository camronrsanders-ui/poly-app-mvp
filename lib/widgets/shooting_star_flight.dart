import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'shooting_star_celestial.dart';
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
          const ColoredBox(color: Color(0xff090812)),
          if (_reduceMotion)
            const Center(
              child: _StaticStarBadge(
                key: ValueKey('shooting-star-static-badge'),
              ),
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

  @override
  void paint(Canvas canvas, Size size) {
    CelestialStarPainter(
      departing: false,
      progress: progress,
      bloom: bloomEnvelope,
      settle: settleGlintOpacity,
    ).paint(canvas, size);
  }

  @override
  bool shouldRepaint(_ShootingStarPainter oldDelegate) =>
      oldDelegate.progress != progress;
}
