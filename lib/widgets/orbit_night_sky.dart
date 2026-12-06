import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'orbit_scene_motion.dart';

/// A shared decorative scene for Discover and My Circle. The people and
/// connection indicators belong to the caller, never to this backdrop.
class OrbitNightSky extends StatefulWidget {
  const OrbitNightSky({super.key, this.driftEnabled = false});

  static const baseColor = Color(0xff070a18);
  static const artworkAsset = 'assets/circle/galaxy_dark.webp';
  static const driftKey = ValueKey('orbit-night-sky-drift');

  final bool driftEnabled;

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
      duration: const Duration(seconds: 66),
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
