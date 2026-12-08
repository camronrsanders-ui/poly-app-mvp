import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'celestial_portrait.dart';
import 'orbit_peek.dart';
import 'orbit_scene_motion.dart';

class PolycircleSpatialOrbitController {
  Map<String, Offset> _normalizedPositions = const <String, Offset>{};

  Map<String, Offset> get normalizedPositions => _normalizedPositions;

  void _replaceNormalizedPositions(
    Map<String, Offset> positions,
  ) {
    _normalizedPositions = Map<String, Offset>.unmodifiable(
      positions,
    );
  }

  void Function(String id)? _focusItemHandler;
  String? _pendingFocusId;

  /// An intentional focus destination that has not landed yet.
  String? get pendingFocusId => _pendingFocusId;

  /// Brings the person with [id] into focus, sliding the rendered
  /// window first when they are outside it. No-op when no orbit is
  /// attached or the id is not in the current roster.
  void focusItem(String id) {
    _focusItemHandler?.call(id);
  }
}

/// Presentation values for sparse Circle populations, kept pure so
/// the sparse-state rules stay testable without rendering the orbit.
///
/// One person is a portrait, not a system: their node renders larger.
/// Two people are a pair, not a ranking: neither may dominate through
/// projected depth, so depth emphasis is damped toward the middle.
class SpatialOrbitVisuals {
  const SpatialOrbitVisuals._();

  static double baseNodeSize(int renderedCount) {
    if (renderedCount <= 1) {
      return 108;
    }

    if (renderedCount == 2) {
      return 92;
    }

    return 76;
  }

  static double balancedDepth01({
    required int renderedCount,
    required double depth01,
  }) {
    if (renderedCount == 2) {
      return .5 + (depth01 - .5) * .35;
    }

    return depth01;
  }
}

/// The composition budget for one orbit layout, derived from the
/// worst case over the whole rotation cycle — never from the
/// positions of a single frame — so planet sizes and the ring
/// radius are fixed for a given box and roster count and never
/// pulse or drift as the scene turns.
///
/// Three budgets bind, each with a small clearance gap:
/// * the focused front planet must clear the center planet;
/// * every pair of planets must clear each other at every phase
///   (the binding pair is usually two neighbours at the back of
///   the ring in a dense world);
/// * the whole scene — back planets' headroom above, the front
///   planet plus its name pill below, and the widest projected
///   point sideways — must fit inside the orbit box, so the name
///   pill never has to spill out of the box to be seen.
///
/// The budgets are solved jointly, never sequentially: every
/// clearance need and every box cap is linear in the planet size
/// and the ring radius, so crossing each need with each cap
/// gives a closed-form upper bound on the size, and the radius
/// is then the smallest cap at that size. No clamp is applied
/// afterwards, so no solved value can silently break a budget
/// the way a minimum-size or minimum-radius floor would in a
/// box too small for the sparse portrait sizes.
///
/// When the reserve fit does not reach a viable portrait
/// size, the composition is the center alone (see
/// [hasPlanets]): no pass may paint planets that violate the
/// clearance budgets or spill the pill out of the box, so a
/// box too small for the scene gets no planets, never a
/// shrunken cluster around the center.
class OrbitComposition {
  const OrbitComposition({
    required this.radius,
    required this.baseSize,
    required this.center,
    required this.centerDiameter,
    required this.tilt,
  });

  final double radius;

  /// Effective node base diameter after the budget; never larger
  /// than [SpatialOrbitVisuals.baseNodeSize] for the roster count,
  /// so sparse worlds keep their portrait treatment whenever the
  /// budget allows it.
  final double baseSize;

  final Offset center;
  final double centerDiameter;
  final double tilt;

  /// Whether this composition paints any planets. A box too
  /// small for a viable portrait size composes to the center
  /// alone ([baseSize] and [radius] are zero), and the orbit
  /// builds no nodes for it.
  bool get hasPlanets => baseSize > 0;

  /// A deeper projected ellipse than the original .50 tilt: the
  /// front planet sits further below the center and neighbours
  /// at the back of the ring sit further apart.
  static const double compositionTilt = .8;

  /// Vertical stretch applied to the projected ellipse on top of
  /// the tilt. The back of the ring is perspective-shrunk toward
  /// the center (a planet directly behind YOU projected only
  /// .29 radii above the center at the old tilt), so tilt alone
  /// cannot clear the center at the back; stretching the
  /// projected Y separates the back pass as well as the front.
  static const double compositionVerticalStretch = 1.4;

  /// Half the center portrait's diameter (76). The composition
  /// box around it is 88, but the painted planet is the portrait.
  static const double _centerPortraitRadius = 38;

  /// The center planet's box. Smaller than the original 104 so
  /// the front planet has room to pass in front of it.
  static const double compositionCenterDiameter = 88;

  static const double _gap = 3;
  static const double _margin = 2;

  /// Room reserved below the front portrait for the focused
  /// person's name pill: the 7px gap plus the pill itself.
  static const double _pillReserve = 40;

  /// The smallest planet size that can carry a portrait at
  /// all: below it a node shows neither a recognizable face
  /// nor a legible initial. The fit is only ever solved WITH
  /// the pill reserve: a box whose reserve fit is smaller
  /// than this paints no planets (see [hasPlanets]) — never
  /// a shrunken cluster around the center, and never planets
  /// whose focused pill spills out of the box to reach the
  /// size (see compute).
  static const double _minViableSize = 12;

  /// The stage height below which My Circle routes its plain
  /// layout to the scroll layout (see _reportStageHeight
  /// there). The reserve fit reaches [_minViableSize] at a
  /// box height of about 177px for every roster count and
  /// phone width (the vertical cap binds, not the width), so
  /// below this height a plain stage cannot hold viable
  /// portraits with the pill inside the box at all — the
  /// screen takes its taller scroll stage instead, and the
  /// plain layout keeps only stages that paint real planets.
  static const double minViableHeight = 180;

  /// The scale a node renders at for a unit orbit angle, mirroring
  /// the emphasis math in the node builder exactly (balanced depth
  /// for pairs, cinematic damping, and the focused boost), so the
  /// budget is computed against the sizes actually painted.
  static double _scaleAt({
    required int count,
    required bool cinematic,
    required double theta,
    required bool focused,
  }) {
    final worldZ = math.sin(theta);
    final cameraZ = worldZ * math.cos(compositionTilt);
    final perspective = 3 / (3 - cameraZ);
    final rawDepth01 = ((cameraZ / math.cos(compositionTilt)) + 1) / 2;
    final depth01 = SpatialOrbitVisuals.balancedDepth01(
      renderedCount: count,
      depth01: rawDepth01.clamp(0.0, 1.0).toDouble(),
    );
    final rawScale = perspective * (.78 + depth01 * .20);
    final visualScale = (cinematic ? .86 + (rawScale - .86) * .39 : rawScale)
        .clamp(.53, 1.30)
        .toDouble();
    if (!focused) return visualScale;
    return visualScale * (cinematic ? 1.06 : 1.12);
  }

  /// Projected offset from the scene center for a unit radius.
  static Offset _unitOffset(double theta) {
    final worldX = math.cos(theta);
    final worldZ = math.sin(theta);
    final denominator = 3 - worldZ * math.cos(compositionTilt);
    return Offset(
      2.37 * worldX / denominator,
      2.37 *
          worldZ *
          math.sin(compositionTilt) *
          compositionVerticalStretch /
          denominator,
    );
  }

  static OrbitComposition compute({
    required int count,
    required double width,
    required double height,
    bool cinematic = true,
  }) {
    final fallback = OrbitComposition(
      radius: 0,
      baseSize: 0,
      center: Offset(width / 2, height * .43),
      centerDiameter: compositionCenterDiameter,
      tilt: compositionTilt,
    );
    if (count <= 0 || width <= 0 || height <= 0) return fallback;

    final base = SpatialOrbitVisuals.baseNodeSize(count);
    final frontScale = _scaleAt(
      count: count,
      cinematic: cinematic,
      theta: math.pi / 2,
      focused: true,
    );
    final backScaleFocused = _scaleAt(
      count: count,
      cinematic: cinematic,
      theta: -math.pi / 2,
      focused: true,
    );
    final frontUnit = _unitOffset(math.pi / 2).dy;
    final backUnit = -_unitOffset(-math.pi / 2).dy;
    var maxUnitX = 0.0;
    for (var step = 0; step < 360; step++) {
      final x = _unitOffset(step * math.pi / 180).dx.abs();
      if (x > maxUnitX) maxUnitX = x;
    }

    // Every planet pair at every rotation phase, recorded as
    // (projected distance per unit radius, combined painted
    // scale). At most one planet of a pair is the focused one,
    // so the larger scale of each pair takes the focused boost
    // and the smaller does not.
    final pairDistances = <double>[];
    final pairScales = <double>[];
    if (count >= 2) {
      final focusedBoost = cinematic ? 1.06 : 1.12;
      const phaseSteps = 360;
      for (var step = 0; step < phaseSteps; step++) {
        final phase = step * 2 * math.pi / phaseSteps;
        final offsets = <Offset>[];
        final scales = <double>[];
        for (var index = 0; index < count; index++) {
          final theta = phase + index * 2 * math.pi / count;
          offsets.add(_unitOffset(theta));
          scales.add(
            _scaleAt(
              count: count,
              cinematic: cinematic,
              theta: theta,
              focused: false,
            ),
          );
        }
        for (var i = 0; i < count; i++) {
          for (var j = i + 1; j < count; j++) {
            final larger = math.max(scales[i], scales[j]);
            final smaller = math.min(scales[i], scales[j]);
            pairDistances.add((offsets[i] - offsets[j]).distance);
            pairScales.add(larger * focusedBoost + smaller);
          }
        }
      }
    }

    // Solves the budgets jointly for one pill reserve. Every
    // radius cap has the form R <= (E - size * F) / D and every
    // clearance need the form R >= (A + size * B) / G:
    // * caps: the vertical span (back headroom + front planet +
    //   reserve) inside the height, the widest projected point
    //   plus a planet radius inside the width, and the design
    //   cap min(width * .48, 176) — spacing between planets is
    //   bought with radius, so the ring may grow past the old
    //   160 cap when the box allows it;
    // * needs: the focused planet clearing the center portrait
    //   at the front pass and at the BACK pass, where
    //   perspective pulls it closest to the center (a planet
    //   passing behind YOU still may not touch YOU), and every
    //   pair clearing each other at every phase.
    // Crossing each need with each cap bounds the size in
    // closed form; the fit size is the smallest bound (never
    // above the sparse base size), and the fit radius is the
    // smallest cap at that size, so every need still holds.
    _CompositionFit fit(double reserve) {
      final capSlopes = <double>[frontUnit + backUnit, maxUnitX, 1];
      final capIntercepts = <double>[
        height - reserve - 2 * _margin,
        width / 2 - _margin,
        math.min(width * .48, 176.0),
      ];
      final capCoefficients = <double>[
        (frontScale + backScaleFocused) / 2,
        frontScale / 2,
        0,
      ];
      final needIntercepts = <double>[
        _centerPortraitRadius + _gap,
        _centerPortraitRadius + _gap,
      ];
      final needCoefficients = <double>[
        frontScale / 2,
        backScaleFocused / 2,
      ];
      final needSlopes = <double>[frontUnit, backUnit];
      for (var i = 0; i < pairDistances.length; i++) {
        needIntercepts.add(_gap);
        needCoefficients.add(pairScales[i] / 2);
        needSlopes.add(pairDistances[i]);
      }
      var size = base;
      for (var n = 0; n < needSlopes.length; n++) {
        if (needSlopes[n] <= 0) continue;
        for (var c = 0; c < capSlopes.length; c++) {
          final left = needCoefficients[n] * capSlopes[c];
          final right = capCoefficients[c] * needSlopes[n];
          final denominator = left + right;
          if (denominator <= 0) continue;
          final headroom = capIntercepts[c] * needSlopes[n];
          final consumed = needIntercepts[n] * capSlopes[c];
          final bound = (headroom - consumed) / denominator;
          if (bound < size) size = bound;
        }
      }
      var radius = double.infinity;
      for (var c = 0; c < capSlopes.length; c++) {
        final used = size * capCoefficients[c];
        final cap = (capIntercepts[c] - used) / capSlopes[c];
        if (cap < radius) radius = cap;
      }
      return _CompositionFit(size, radius);
    }

    final fitted = fit(_pillReserve);
    if (fitted.size < _minViableSize) {
      // No fit WITH the pill reserve reaches a viable portrait
      // size in this box. Compose to the center alone. The
      // alternative — dropping the reserve so the planets fit
      // larger and letting the focused pill spill out of the
      // box — is never taken: the pill carries the focused
      // person's name and tap target, and a spilling pill can
      // cover whatever the host places below the orbit (on My
      // Circle, the focus-controls row and its Everyone roster
      // chip). Painting sub-viable planets would also put them
      // inside the center portrait's clearance — the overlap
      // this budget exists to prevent — so the ring is simply
      // not drawn.
      return OrbitComposition(
        radius: 0,
        baseSize: 0,
        center: Offset(width / 2, height / 2),
        centerDiameter: compositionCenterDiameter,
        tilt: compositionTilt,
      );
    }
    final size = fitted.size;
    final radius = fitted.radius;

    // Center the ring in the vertical space that remains after
    // the back planets' headroom and the front planet + pill.
    // The placement reserves the pill exactly as the fit did,
    // so a painted pill is inside the box by construction. The
    // focused planet may be the one
    // at the back (drift keeps the same person focused around
    // the whole ring), so the headroom uses the focused back
    // scale, not the plain one.
    final backSpan = backUnit * radius + size * backScaleFocused / 2;
    final topNeed = backSpan + _margin;
    final frontSpan = frontUnit * radius + size * frontScale / 2;
    final bottomNeed = frontSpan + _pillReserve + _margin;
    final centerY = (topNeed + (height - bottomNeed)) / 2;

    return OrbitComposition(
      radius: radius,
      baseSize: size,
      center: Offset(width / 2, centerY),
      centerDiameter: compositionCenterDiameter,
      tilt: compositionTilt,
    );
  }
}

/// One solved (planet size, ring radius) pair from
/// [OrbitComposition.compute]'s budget crossing.
class _CompositionFit {
  const _CompositionFit(this.size, this.radius);

  final double size;
  final double radius;
}

/// Pure focus and release motion, shared by taps and drag settles.
class OrbitFocusMotion {
  const OrbitFocusMotion._();

  static Duration duration(double correction) => Duration(
        milliseconds: (210 + correction.abs().clamp(0, math.pi) * 91).round(),
      );

  static Curve curve(double correction, double velocity, Duration duration) {
    final seconds = duration.inMicroseconds / Duration.microsecondsPerSecond;
    final slope = correction == 0
        ? 0.0
        : (velocity * seconds / correction).clamp(0.0, 2.4).toDouble();
    return _FocusHermiteCurve(slope);
  }
}

class _FocusHermiteCurve extends Curve {
  const _FocusHermiteCurve(this.slope);

  final double slope;

  @override
  double transformInternal(double t) =>
      t * t * (3 - 2 * t) + slope * t * (1 - t) * (1 - t);
}

/// A flick travels freely before landing on the nearest reachable slot
/// in its direction. One cubic matches the release speed and slows to
/// zero, so there is no separate brake or visible snap.
class OrbitSpinMotion {
  const OrbitSpinMotion._(this.destination, this.distance, this.duration);

  final int destination;
  final double distance;
  final Duration duration;

  static OrbitSpinMotion? plan({
    required double frontRelativeRotation,
    required double velocity,
    required int count,
  }) {
    final speed = velocity.abs();
    if (count < 2 || speed < 1.1) return null;

    final spacing = 2 * math.pi / count;
    final naturalTravel = velocity * (.43 + .064 * speed);
    final slot = ((frontRelativeRotation + naturalTravel) / spacing).round();
    final distance = slot * spacing - frontRelativeRotation;
    if (distance * velocity <= 0) return null;

    // 3 is the normalized curve's exact starting slope.
    final seconds = 3 * distance.abs() / speed;
    if (seconds < .42 || seconds > 3.85) return null;
    return OrbitSpinMotion._(
      (-slot) % count,
      distance,
      Duration(microseconds: (seconds * 1e6).round()),
    );
  }

  static const Curve curve = _SpinCoastCurve();
}

class _SpinCoastCurve extends Curve {
  const _SpinCoastCurve();

  @override
  double transformInternal(double t) => 1 - (1 - t) * (1 - t) * (1 - t);
}

class PolycircleTopologyLink {
  const PolycircleTopologyLink({
    required this.fromId,
    required this.toId,
    required this.label,
  });

  final String fromId;
  final String toId;
  final String label;
}

class PolycircleSpatialOrbit<T> extends StatefulWidget {
  const PolycircleSpatialOrbit({
    super.key,
    required this.items,
    required this.itemId,
    required this.avatarBuilder,
    required this.labelBuilder,
    this.semanticsLabelBuilder,
    required this.onFocused,
    required this.onOpen,
    this.peekContentBuilder,
    this.centerBuilder,
    this.controller,
    this.hiddenItemIds = const <String>{},
    this.topologyLinks = const <PolycircleTopologyLink>[],
    this.cinematic = false,
    this.allowCinematicEntry = true,
    this.continuousDrift = false,
    this.allowOpeningDrift = true,
    this.height = 380,
    this.maxVisibleItems = 12,
  });

  final List<T> items;

  final String Function(T item) itemId;

  final Widget Function(
    BuildContext context,
    T item,
    bool focused,
  ) avatarBuilder;

  final String Function(T item) labelBuilder;

  /// Optional richer label used ONLY for the node's semantics —
  /// what a screen reader announces. The visible name pill always
  /// shows [labelBuilder]'s output. When null, semantics fall back
  /// to the plain label: the right behaviour for transient surfaces
  /// (such as the shared-member migration layer) that have no basis
  /// to state and must not guess at one.
  final String Function(T item)? semanticsLabelBuilder;

  final ValueChanged<T> onFocused;
  final ValueChanged<T> onOpen;

  /// Builds the hold-to-peek quick-look content for a person
  /// (Cycle 4 spec §1.6). When null, peek is disabled entirely —
  /// surfaces without confirmed people (Discover uses its own
  /// browser and never passes this) get no peek. The content is
  /// rendered non-interactive and semantics-excluded by the
  /// orbit; it must be a strict subset of the focus panel.
  final Widget Function(BuildContext context, T item)? peekContentBuilder;

  final WidgetBuilder? centerBuilder;

  final PolycircleSpatialOrbitController? controller;

  final Set<String> hiddenItemIds;

  final List<PolycircleTopologyLink> topologyLinks;

  final bool cinematic;
  final bool allowCinematicEntry;
  final bool continuousDrift;
  final bool allowOpeningDrift;
  final double height;
  final int maxVisibleItems;

  @override
  State<PolycircleSpatialOrbit<T>> createState() =>
      _PolycircleSpatialOrbitState<T>();
}

enum _OrbitLayer { owner }

class _PolycircleSpatialOrbitState<T> extends State<PolycircleSpatialOrbit<T>>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const double _focusAngle = math.pi / 2;

  late final AnimationController _motion;
  late final AnimationController _entrance;
  late final AnimationController _ambient;
  bool _ambientEngaged = false;

  late final Ticker _idleDrift;
  Duration _lastDriftFrame = Duration.zero;
  final Set<int> _heldPointers = {};
  bool _foreground = true;
  bool _routeTicking = true;
  double _driftDirection = 1;

  // One lap in 76s with a smooth take-up after the thumb lets go.
  // Advances only the camera angle: it never chooses or ranks a person.
  double _idleDistance(Duration elapsed) {
    final t = math.max(0.0, elapsed.inMicroseconds / 1e6 - 1.1);
    const ramp = .82;
    return (t - ramp * (1 - math.exp(-t / ramp))) * (2 * math.pi / 76);
  }

  void _onIdleDrift(Duration elapsed) {
    // Slow drift needs fewer paint updates than a direct gesture.
    if (elapsed - _lastDriftFrame < const Duration(milliseconds: 32)) return;
    final step = _idleDistance(elapsed) - _idleDistance(_lastDriftFrame);
    _lastDriftFrame = elapsed;
    if (step == 0) return;
    setState(() {
      _rotation = _focusAngle +
          OrbitSceneMotion.normalizeAngle(
              _rotation - _focusAngle + _driftDirection * step);
    });
  }

  void _syncIdleDrift() {
    // A world holding a single person rotates too: the drift
    // advances only the camera angle, so one person circling the
    // center is the same quiet motion as twelve — and the world
    // that appears first is usually that one-person world. Only an
    // empty world has nothing to turn.
    final canDrift = widget.cinematic &&
        widget.continuousDrift &&
        widget.allowCinematicEntry &&
        widget.items.isNotEmpty &&
        _foreground &&
        _routeTicking &&
        !_reduceMotion &&
        _heldPointers.isEmpty &&
        !_dragging &&
        _targetIndex == null;
    if (canDrift) {
      if (_idleDrift.isActive) return;
      _lastDriftFrame = Duration.zero;
      _idleDrift.start();
    } else {
      _idleDrift.stop();
    }
  }

  // A short opening drift instead of an endless ticker: visual only.
  // It never makes a new person focused and pauses at the first touch.
  double get _ambientAngle {
    if (!_ambientEngaged) return 0;
    final t = ((_ambient.value - .13) / .87).clamp(0.0, 1.0).toDouble();
    return .08 * Curves.easeInOutSine.transform(t);
  }

  void _consumeAmbient({bool keepVisualPosition = true}) {
    if (!_ambientEngaged) return;
    if (keepVisualPosition) _rotation += _ambientAngle;
    _ambientEngaged = false;
    _ambient.stop();
  }

  bool? _previousReduceMotion;

  double _rotation = _focusAngle;
  double _angularVelocity = 0;

  double? _lastPointerAngle;

  int _focusedIndex = 0;

  String? _lastPublishedId;
  int? _targetIndex;
  bool _coasting = false;
  bool _caughtSpin = false;
  Duration? _lastPointerAt;

  void _cancelTravel() {
    _motion.stop();
    _coasting = false;
    _targetIndex = null;
    widget.controller?._pendingFocusId = null;
  }

  /// The focused person's stable identity. List positions shift as
  /// people are added, removed, or reordered; focus must follow the
  /// person, never the slot they happen to occupy.
  String? _focusedId;

  /// Start of the rendered window inside the full roster. The window
  /// bounds rendering only — every person stays reachable because
  /// focus can slide it (see [PolycircleSpatialOrbitController]).
  int _windowStart = 0;

  bool _dragging = false;

  // --- Hold-to-peek (spec §1.6) -----------------------------------
  // Peek is tracked from the scene's raw pointer stream, alongside
  // (never inside) the pan/tap arena: stillness for the hold
  // threshold shows the glance; early movement lets the pan win
  // untouched; movement after the peek shows kills the glance and
  // leaves the rest of that touch inert, so the sky never lurches
  // when a peek ends in a swipe. Peek never touches focus, travel,
  // or rotation state.
  Timer? _peekTimer;
  int? _peekPointer;
  Offset? _peekDownPosition;
  String? _peekCandidateId;
  String? _peekItemId;
  bool _peekInert = false;
  bool _suppressTap = false;

  /// Hit areas of the currently rendered planets, refreshed by
  /// [_buildNode] on every build: id → (center, radius, depth).
  final Map<String, (Offset, double, double)> _peekTargets = {};

  bool get _peekEnabled => widget.peekContentBuilder != null;

  void _peekPointerDown(PointerDownEvent event) {
    _catchSpin(event);
    if (!_peekEnabled) return;
    if (_heldPointers.length > 1) {
      // A second pointer cancels peek (and the gesture) outright:
      // no two-handed states, and the rest of this touch sequence
      // must not become a drag or a tap.
      _cancelPeekGesture(inert: true);
      return;
    }
    _peekPointer = event.pointer;
    _peekDownPosition = event.localPosition;
    _peekCandidateId = _peekTargetAt(event.localPosition);
    if (_peekCandidateId == null) return;
    _peekTimer?.cancel();
    _peekTimer = Timer(OrbitPeekGesture.holdThreshold, _showPeek);
  }

  String? _peekTargetAt(Offset position) {
    String? bestId;
    var bestDepth = double.negativeInfinity;
    for (final entry in _peekTargets.entries) {
      final (center, radius, depth) = entry.value;
      if ((position - center).distance <= radius && depth >= bestDepth) {
        bestId = entry.key;
        bestDepth = depth;
      }
    }
    return bestId;
  }

  void _showPeek() {
    _peekTimer = null;
    if (!mounted || _peekPointer == null) return;
    final id = _peekCandidateId;
    if (id == null) return;
    if (widget.hiddenItemIds.contains(id)) return;
    if (!_items.any((item) => widget.itemId(item) == id)) return;
    // Exactly one haptic for the whole gesture: the peek appearing.
    HapticFeedback.selectionClick();
    _suppressTap = true;
    // The open card freezes the world (founder spec): the pointer
    // being down already stopped the idle drift, and any entrance
    // sway still in flight is folded in at its current position —
    // nothing rotates or drifts behind a glance.
    _idleDrift.stop();
    setState(() {
      if (_ambientEngaged) _consumeAmbient();
      _peekItemId = id;
    });
  }

  void _peekPointerMove(PointerMoveEvent event) {
    if (!_peekEnabled || event.pointer != _peekPointer) return;
    final down = _peekDownPosition;
    if (down == null) return;
    if ((event.localPosition - down).distance <= OrbitPeekGesture.slop) {
      return;
    }
    if (_peekItemId != null) {
      // Cancel-on-move: the peek dismisses immediately and the
      // remainder of this touch is inert — it must not convert
      // into a drag mid-gesture.
      _cancelPeekGesture(inert: true);
    } else {
      // Movement beyond slop before the threshold: the gesture
      // becomes a drag; peek never fires for this touch.
      _peekTimer?.cancel();
      _peekTimer = null;
      _peekPointer = null;
      _peekDownPosition = null;
      _peekCandidateId = null;
    }
  }

  void _cancelPeekGesture({required bool inert}) {
    _peekTimer?.cancel();
    _peekTimer = null;
    _peekPointer = null;
    _peekDownPosition = null;
    _peekCandidateId = null;
    if (inert) {
      _peekInert = true;
      _suppressTap = true;
      // An inert gesture must not keep a live drag: clearing the
      // drag state here is what guarantees a cancelled touch can
      // never fling or snap the orbit on release — a drag already
      // in progress when the second pointer landed (or when a
      // shown peek was swiped away) ends right here, with its
      // velocity discarded.
      _dragging = false;
      _lastPointerAngle = null;
      _lastPointerAt = null;
      _angularVelocity = 0;
    }
    if (_peekItemId != null) {
      setState(() => _peekItemId = null);
    }
  }

  void _peekPointerEnd(PointerEvent event) {
    if (_peekEnabled && event.pointer == _peekPointer) {
      // Release anywhere dismisses. No action fires, no
      // navigation, focus unchanged.
      _peekTimer?.cancel();
      _peekTimer = null;
      _peekPointer = null;
      _peekDownPosition = null;
      _peekCandidateId = null;
      if (_peekItemId != null) {
        setState(() => _peekItemId = null);
      }
    }
    _releasePointer(event);
    if (_heldPointers.isEmpty) {
      _peekInert = false;
      if (_suppressTap) {
        // Tap callbacks for this touch sequence fire after the
        // raw pointer stream (arena sweep), so the suppression
        // must outlive the up event itself; it clears on the
        // next frame, before any new touch can begin.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _suppressTap = false;
        });
      }
    }
  }

  /// The composition budget is a function of the box, the roster
  /// count, and the cinematic mode only — never of the rotation —
  /// so it is computed once per distinct layout and reused across
  /// every animation frame of that layout.
  String? _compositionKey;
  OrbitComposition? _compositionCache;

  OrbitComposition _compositionFor({
    required int count,
    required double width,
    required double height,
  }) {
    final key = '$count|${width.toStringAsFixed(1)}|'
        '${height.toStringAsFixed(1)}|${widget.cinematic}';
    if (_compositionKey != key || _compositionCache == null) {
      _compositionKey = key;
      _compositionCache = OrbitComposition.compute(
        count: count,
        width: width,
        height: height,
        cinematic: widget.cinematic,
      );
    }
    return _compositionCache!;
  }

  /// Same reduced-motion standard as Discover's orbit: the platform
  /// accessibility signals decide, read the Flutter-idiomatic way.
  bool get _reduceMotion =>
      OrbitSceneMotion.reduceMotion(MediaQuery.maybeOf(context));

  /// The bounded window of the roster that is actually rendered.
  List<T> get _items {
    final roster = widget.items;

    if (roster.length <= widget.maxVisibleItems) {
      return List<T>.of(roster, growable: false);
    }

    final start = _windowStart.clamp(
      0,
      roster.length - widget.maxVisibleItems,
    );

    return roster.sublist(start, start + widget.maxVisibleItems);
  }

  int _rosterIndexOfId(String id) {
    for (var index = 0; index < widget.items.length; index++) {
      if (widget.itemId(widget.items[index]) == id) {
        return index;
      }
    }

    return -1;
  }

  void _clampWindowStart() {
    final maxStart = math.max(
      0,
      widget.items.length - widget.maxVisibleItems,
    );

    _windowStart = _windowStart.clamp(0, maxStart);
  }

  void _ensureWindowContains(int rosterIndex) {
    if (rosterIndex < _windowStart) {
      _windowStart = rosterIndex;
    } else if (rosterIndex >= _windowStart + widget.maxVisibleItems) {
      _windowStart = rosterIndex - widget.maxVisibleItems + 1;
    }

    _clampWindowStart();
  }

  void _attachController(PolycircleSpatialOrbitController? controller) {
    controller?._focusItemHandler = _focusById;
  }

  void _detachController(PolycircleSpatialOrbitController? controller) {
    if (controller?._focusItemHandler == _focusById) {
      controller?._focusItemHandler = null;
      controller?._pendingFocusId = null;
    }
  }

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addObserver(this);

    _motion = AnimationController.unbounded(
      vsync: this,
    )..addListener(_motionFrame);

    _entrance = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 660));

    _idleDrift = createTicker(_onIdleDrift);
    _foreground = WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

    _ambient = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 6500),
    )..addListener(() {
        if (_ambientEngaged && mounted) setState(() {});
      });

    _focusedId = widget.items.isEmpty
        ? null
        : widget.itemId(
            widget.items.first,
          );

    _attachController(widget.controller);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = _reduceMotion;
    _routeTicking = TickerMode.valuesOf(context).enabled;
    if (_previousReduceMotion == null) {
      if (widget.cinematic && widget.allowCinematicEntry && !reduced) {
        _entrance.forward();
        if (widget.items.length > 1 &&
            !widget.continuousDrift &&
            widget.allowOpeningDrift) {
          _ambientEngaged = true;
          _ambient.forward();
        }
      } else {
        _entrance.value = 1;
      }
    } else if (reduced && !_previousReduceMotion!) {
      _consumeAmbient(keepVisualPosition: false);
      _entrance.value = 1;
      final index = _targetIndex;
      if (index != null && index < _items.length) {
        _cancelTravel();
        _rotation += OrbitSceneMotion.normalizeAngle(
            _focusAngle - _angleForIndex(index));
        _focusedIndex = index;
        _setMotionValueSilently(_rotation);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _publishFocus(_focusedIndex, haptic: false);
        });
      }
    }
    _previousReduceMotion = reduced;
    _syncIdleDrift();
  }

  @override
  void dispose() {
    _peekTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);

    _detachController(widget.controller);
    _entrance.dispose();
    _ambient.dispose();
    _idleDrift.dispose();

    _motion
      ..removeListener(_motionFrame)
      ..dispose();

    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncIdleDrift();
    if (state != AppLifecycleState.paused &&
        state != AppLifecycleState.inactive) {
      return;
    }

    // Never leave a drag or a fling half-finished behind the app
    // switcher: on return the orbit must show a settled, truthful
    // focus rather than a ghost of an interrupted gesture.
    final destination = _targetIndex;
    final hadInteraction = _dragging || destination != null;
    _cancelPeekGesture(inert: false);
    _heldPointers.clear();
    // Ambient movement (including a paused angle) must not pick a
    // different person when backgrounded.
    _consumeAmbient();
    _entrance.value = 1;
    if (!hadInteraction) return;
    _cancelTravel();
    _dragging = false;
    _lastPointerAngle = null;
    _angularVelocity = 0;
    setState(() {
      final index = destination ?? _nearestIndexFor(_rotation);
      _rotation +=
          OrbitSceneMotion.normalizeAngle(_focusAngle - _angleForIndex(index));
      _focusedIndex = index;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _publishFocus(_focusedIndex, haptic: false);
    });
  }

  @override
  void didUpdateWidget(
    covariant PolycircleSpatialOrbit<T> oldWidget,
  ) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.controller != widget.controller) {
      _detachController(oldWidget.controller);
      _attachController(widget.controller);
    }

    final oldIds =
        oldWidget.items.map(oldWidget.itemId).toList(growable: false);

    final newIds = widget.items.map(widget.itemId).toList(growable: false);

    if (!widget.allowCinematicEntry && oldWidget.allowCinematicEntry) {
      // Freeze where the member positions were sampled for migration.
      if (_coasting) _cancelTravel();
      _consumeAmbient();
      _entrance.value = 1;
    }
    if (_sameIds(oldIds, newIds)) {
      _syncIdleDrift();
      return;
    }

    // The roster itself changed (people added, removed, reordered,
    // or a different world). Settle any in-flight gesture, then
    // re-anchor focus on the same PERSON — never silently on whoever
    // inherited their slot.
    _consumeAmbient(keepVisualPosition: false);
    _cancelPeekGesture(inert: false);
    _cancelTravel();
    _dragging = false;
    _lastPointerAngle = null;
    _angularVelocity = 0;

    if (widget.items.isEmpty) {
      _focusedIndex = 0;
      _focusedId = null;
      _windowStart = 0;
      _syncIdleDrift();
      return;
    }

    final previousId = _focusedId;

    var targetRosterIndex =
        previousId == null ? -1 : newIds.indexOf(previousId);

    if (targetRosterIndex < 0) {
      // The focused person is gone (removed or blocked). Fall back
      // to whoever now occupies their place in the roster, clamped
      // to the end — deterministic, and published below so the
      // focused panel can never keep showing the removed person.
      final previousRosterIndex =
          previousId == null ? 0 : math.max(0, oldIds.indexOf(previousId));

      targetRosterIndex = math.min(
        previousRosterIndex,
        newIds.length - 1,
      );
    }

    _clampWindowStart();
    _ensureWindowContains(targetRosterIndex);

    _focusedIndex = targetRosterIndex - _windowStart;
    _focusedId = newIds[targetRosterIndex];

    _rotation = _focusAngle -
        _baseAngle(
          _focusedIndex,
          _items.length,
        );

    _setMotionValueSilently(_rotation);
    _syncIdleDrift();

    if (_focusedId != _lastPublishedId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;

        _publishFocus(
          _focusedIndex,
          haptic: false,
        );
      });
    }
  }

  bool _sameIds(
    List<String> before,
    List<String> after,
  ) {
    if (before.length != after.length) return false;

    for (var index = 0; index < before.length; index++) {
      if (before[index] != after[index]) return false;
    }

    return true;
  }

  void _setMotionValueSilently(double value) {
    _motion
      ..removeListener(_motionFrame)
      ..value = value
      ..addListener(_motionFrame);
  }

  double _baseAngle(
    int index,
    int count,
  ) {
    return (math.pi * 2 * index) / count;
  }

  double _angleForIndex(
    int index, [
    double? rotation,
  ]) {
    if (_items.isEmpty) return 0;

    return _baseAngle(
          index,
          _items.length,
        ) +
        (rotation ?? _rotation);
  }

  int _nearestIndexFor(
    double rotation,
  ) {
    if (_items.isEmpty) return 0;

    var nearest = 0;
    var smallestDistance = double.infinity;

    for (var index = 0; index < _items.length; index++) {
      final angle = _angleForIndex(
        index,
        rotation,
      );

      final distance = OrbitSceneMotion.normalizeAngle(
        angle - _focusAngle,
      ).abs();

      if (distance < smallestDistance) {
        smallestDistance = distance;
        nearest = index;
      }
    }

    return nearest;
  }

  void _publishFocus(
    int index, {
    required bool haptic,
  }) {
    if (_items.isEmpty || index < 0 || index >= _items.length) {
      return;
    }

    final item = _items[index];
    final id = widget.itemId(item);

    final changed = _focusedId != id;
    _focusedId = id;
    if (haptic && changed) HapticFeedback.selectionClick();

    if (id == _lastPublishedId) return;

    _lastPublishedId = id;
    widget.onFocused(item);
  }

  void _motionFrame() {
    if (!mounted || _items.isEmpty) {
      return;
    }

    final next = _motion.value;
    // A deliberate destination owns the trip. Intermediate neighbors
    // never take over the panel or fire selection haptics.
    setState(() => _rotation = next);
  }

  void _catchSpin(PointerDownEvent event) {
    _heldPointers.add(event.pointer);
    _syncIdleDrift();
    _caughtSpin = _coasting;
    if (_coasting) setState(_cancelTravel);
  }

  void _releasePointer(PointerEvent event) {
    _heldPointers.remove(event.pointer);
    _syncIdleDrift();
  }

  void _beginDrag(
    Offset position,
    Offset center,
    Duration? timeStamp,
  ) {
    // A touch that showed the peek — or had it cancelled out from
    // under it — is inert: its pan must never start, so the sky
    // cannot lurch when a peek ends in a swipe and no fling can
    // escape from a peek-cancelled touch.
    if (_peekItemId != null || _peekInert) return;
    _consumeAmbient();
    _entrance.value = 1;
    setState(_cancelTravel);

    _dragging = true;
    _caughtSpin = false;
    _angularVelocity = 0;

    _lastPointerAt = timeStamp;
    _lastPointerAngle = (position - center).distance < 24
        ? null
        : OrbitSceneMotion.pointerAngle(position, center);

    HapticFeedback.lightImpact();
  }

  void _updateDrag(
    Offset position,
    Offset center,
    Duration? timeStamp,
  ) {
    if (!_dragging || _items.isEmpty) return;
    if (_peekItemId != null || _peekInert) return;
    if ((position - center).distance < 24) {
      _lastPointerAngle = null;
      _lastPointerAt = timeStamp;
      _angularVelocity = 0;
      return;
    }

    final current = OrbitSceneMotion.pointerAngle(
      position,
      center,
    );

    final previous = _lastPointerAngle;
    final previousAt = _lastPointerAt;
    _lastPointerAngle = current;
    _lastPointerAt = timeStamp;
    if (previous == null) return;

    final delta = OrbitSceneMotion.normalizeAngle(current - previous);
    final elapsed = timeStamp == null || previousAt == null
        ? 1 / 60
        : ((timeStamp - previousAt).inMicroseconds / 1e6)
            .clamp(1 / 240, .10)
            .toDouble();
    final measured = (delta / elapsed).clamp(-8.0, 8.0).toDouble();
    final blend = 1 - math.exp(-elapsed / .055);
    _angularVelocity += (measured - _angularVelocity) * blend;
    if (delta.abs() > .002) _driftDirection = delta.sign;

    final nextRotation = _rotation + delta;

    final nearest = _nearestIndexFor(
      nextRotation,
    );

    final changed = nearest != _focusedIndex;

    setState(() {
      _rotation = nextRotation;
      _focusedIndex = nearest;
    });

    if (changed) {
      _publishFocus(
        nearest,
        haptic: true,
      );
    }
  }

  Future<void> _endDrag({
    bool allowFling = true,
    DragEndDetails? details,
    Offset? center,
  }) async {
    if (_peekInert) {
      // A peek-cancelled touch never flings or snaps: discard the
      // drag state and leave focus and rotation exactly as they
      // were when the gesture was cancelled.
      _dragging = false;
      _lastPointerAngle = null;
      _lastPointerAt = null;
      _angularVelocity = 0;
      return;
    }
    if (!_dragging || _items.isEmpty) return;
    _dragging = false;
    final hadTangent = _lastPointerAngle != null;
    _lastPointerAngle = null;
    _lastPointerAt = null;
    var velocity = 0.0;
    if (!_reduceMotion && allowFling && details != null && center != null) {
      final ray = details.localPosition - center;
      final v = details.velocity.pixelsPerSecond;
      // Project Flutter's release velocity onto the ellipse's tangent.
      // A held release or a throw toward the center adds no spin.
      if (hadTangent && ray.distance >= 24 && v.distance > 0) {
        final y = ray.dy * 1.65;
        final tangent =
            (ray.dx * v.dy * 1.65 - y * v.dx) / (ray.dx * ray.dx + y * y);
        if (tangent.abs() > .08) {
          final filtered = tangent.sign == _angularVelocity.sign
              ? tangent * .75 + _angularVelocity * .25
              : tangent;
          velocity = filtered.clamp(-9.2, 9.2).toDouble();
        }
      }
    }
    if (!_reduceMotion) {
      final spin = OrbitSpinMotion.plan(
        frontRelativeRotation: _rotation - _focusAngle,
        velocity: velocity,
        count: _items.length,
      );
      if (spin != null) {
        _driftDirection = spin.distance.sign;
        await _travelToIndex(
          spin.destination,
          _rotation + spin.distance,
          spin.duration,
          OrbitSpinMotion.curve,
          coast: true,
        );
        return;
      }
    }
    final index = _nearestIndexFor(_rotation);
    await _focusIndex(index, entryVelocity: velocity);
  }

  Future<void> _focusIndex(
    int index, {
    bool openIfAlreadyFocused = false,
    double? entryVelocity,
  }) async {
    final items = _items;
    if (index < 0 || index >= items.length) return;
    final id = widget.itemId(items[index]);
    if (widget.hiddenItemIds.contains(id)) return;

    if (index == _focusedIndex &&
        openIfAlreadyFocused &&
        _targetIndex == null &&
        !_caughtSpin) {
      if (_ambientEngaged) setState(_consumeAmbient);
      _entrance.value = 1;
      HapticFeedback.mediumImpact();
      widget.onOpen(items[index]);
      return;
    }

    _caughtSpin = false;
    _idleDrift.stop();
    if (widget.continuousDrift) _consumeAmbient();
    final carriedVelocity =
        entryVelocity ?? (_targetIndex == null ? 0.0 : _motion.velocity);
    _entrance.value = 1;
    _cancelTravel();
    _dragging = false;
    final correction =
        OrbitSceneMotion.normalizeAngle(_focusAngle - _angleForIndex(index));
    final target = _rotation + correction;
    if (_reduceMotion || correction.abs() < .001) {
      setState(() {
        _rotation = target;
        _focusedIndex = index;
      });
      _setMotionValueSilently(target);
      _publishFocus(index, haptic: true);
      _syncIdleDrift();
      return;
    }

    final duration = OrbitFocusMotion.duration(correction);
    await _travelToIndex(
      index,
      target,
      duration,
      OrbitFocusMotion.curve(correction, carriedVelocity, duration),
    );
  }

  Future<void> _travelToIndex(
    int index,
    double target,
    Duration duration,
    Curve curve, {
    bool coast = false,
  }) async {
    final id = widget.itemId(_items[index]);
    if (widget.hiddenItemIds.contains(id)) return;
    _setMotionValueSilently(_rotation);
    setState(() {
      _coasting = coast;
      _targetIndex = index;
      // Previous/Next steps from the visible focus, not an inertial prediction.
      widget.controller?._pendingFocusId = coast ? null : id;
    });
    try {
      await _motion
          .animateTo(target, duration: duration, curve: curve)
          .orCancel;
    } on TickerCanceled {
      return;
    }

    if (!mounted || _targetIndex != index) return;
    setState(() {
      _rotation =
          _focusAngle + OrbitSceneMotion.normalizeAngle(target - _focusAngle);
      _focusedIndex = index;
      _coasting = false;
      _targetIndex = null;
      widget.controller?._pendingFocusId = null;
    });
    _publishFocus(index, haptic: true);
    _syncIdleDrift();
  }

  /// Focuses the person with [id] wherever they are in the roster,
  /// sliding the rendered window so they are inside it first. This
  /// is what keeps every authorized person reachable past the
  /// render cap.
  void _focusById(String id) {
    if (widget.controller?.pendingFocusId == id) return;
    final rosterIndex = _rosterIndexOfId(id);
    if (rosterIndex < 0) return;
    final localIndex = rosterIndex - _windowStart;
    final alreadyFront = localIndex >= 0 &&
        localIndex < _items.length &&
        OrbitSceneMotion.normalizeAngle(
                    _focusAngle - _angleForIndex(localIndex))
                .abs() <
            .001;
    if (_focusedId == id &&
        _targetIndex == null &&
        !_caughtSpin &&
        (alreadyFront || !widget.continuousDrift && widget.allowOpeningDrift)) {
      return;
    }

    final oldStart = _windowStart;
    _ensureWindowContains(rosterIndex);
    if (oldStart != _windowStart) {
      final previousIndex =
          _focusedId == null ? -1 : _rosterIndexOfId(_focusedId!);
      final local = previousIndex - _windowStart;
      _focusedIndex = local >= 0 && local < _items.length ? local : -1;
    }

    _focusIndex(rosterIndex - _windowStart);
  }

  @override
  Widget build(BuildContext context) {
    if (_items.isEmpty) {
      return SizedBox(
        height: widget.height,
      );
    }

    final colors = Theme.of(context).colorScheme;

    return RepaintBoundary(
      child: SizedBox(
        height: widget.height,
        child: LayoutBuilder(
          builder: (
            context,
            constraints,
          ) {
            final width = constraints.maxWidth;

            final height = constraints.maxHeight;

            final composition = _compositionFor(
              count: _items.length,
              width: width,
              height: height,
            );

            final center = composition.center;

            final radius = composition.radius;

            final cameraDistance = radius * 3.0;

            final focalLength = cameraDistance * .79;

            final tilt = composition.tilt;

            final projector = _OrbitProjector(
              center: center,
              radius: radius,
              cameraDistance: cameraDistance,
              focalLength: focalLength,
              tilt: tilt,
            );

            _peekTargets.clear();

            final projected = <_ProjectedNode>[];

            for (var index = 0; index < _items.length; index++) {
              projected.add(
                projector.project(
                  index: index,
                  angle: _angleForIndex(index, _rotation + _ambientAngle),
                ),
              );
            }

            if (composition.hasPlanets) {
              widget.controller?._replaceNormalizedPositions(
                <String, Offset>{
                  for (final node in projected)
                    widget.itemId(
                      _items[node.index],
                    ): Offset(
                      width <= 0 ? .5 : node.position.dx / width,
                      height <= 0 ? .43 : node.position.dy / height,
                    ),
                },
              );
            }

            final nodeById = <String, _ProjectedNode>{
              for (final node in projected)
                widget.itemId(
                  _items[node.index],
                ): node,
            };

            final focusedId =
                _focusedIndex >= 0 && _focusedIndex < _items.length
                    ? widget.itemId(
                        _items[_focusedIndex],
                      )
                    : '';

            T? peekItem;
            if (_peekItemId != null && widget.peekContentBuilder != null) {
              for (final item in _items) {
                if (widget.itemId(item) == _peekItemId) {
                  peekItem = item;
                  break;
                }
              }
            }

            final backNodes = projected
                .where(
                  (node) => node.depth < 0,
                )
                .toList()
              ..sort(
                (a, b) => a.depth.compareTo(
                  b.depth,
                ),
              );

            final frontNodes = projected
                .where(
                  (node) => node.depth >= 0,
                )
                .toList()
              ..sort(
                (a, b) => a.depth.compareTo(
                  b.depth,
                ),
              );

            return Listener(
              onPointerDown: _peekPointerDown,
              onPointerMove: _peekPointerMove,
              onPointerUp: _peekPointerEnd,
              onPointerCancel: _peekPointerEnd,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (details) {
                  _beginDrag(
                    details.localPosition,
                    center,
                    details.sourceTimeStamp,
                  );
                },
                onPanUpdate: (details) {
                  _updateDrag(
                    details.localPosition,
                    center,
                    details.sourceTimeStamp,
                  );
                },
                onPanEnd: (details) {
                  _endDrag(details: details, center: center);
                },
                onPanCancel: () {
                  _endDrag(allowFling: false);
                },
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    if (widget.cinematic)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(
                            painter: _OrbitParallaxStarsPainter(
                              rotation:
                                  _reduceMotion ? 0 : _rotation + _ambientAngle,
                              dark: colors.brightness == Brightness.dark,
                            ),
                          ),
                        ),
                      ),
                    Positioned.fill(
                      child: CustomPaint(
                        painter: _SpatialAtmospherePainter(
                          center: center,
                          radius: radius,
                          primary: colors.primary,
                        ),
                      ),
                    ),

                    if (composition.hasPlanets &&
                        widget.topologyLinks.isNotEmpty)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(
                            painter: _TopologyPainter(
                              links: widget.topologyLinks,
                              nodes: nodeById,
                              center: center,
                              focusedId: focusedId,
                              hiddenItemIds: widget.hiddenItemIds,
                              primary: colors.primary,
                              secondary: colors.secondary,
                            ),
                          ),
                        ),
                      ),

                    // Rear half of the actual
                    // projected orbital plane.
                    if (composition.hasPlanets)
                      Positioned.fill(
                        child: CustomPaint(
                          painter: _ProjectedRingPainter(
                            projector: projector,
                            front: false,
                            cinematic: widget.cinematic,
                            primary: colors.primary,
                            secondary: colors.secondary,
                          ),
                        ),
                      ),

                    // Members physically behind
                    // YOU are painted first.
                    if (composition.hasPlanets)
                      for (final node in backNodes)
                        _buildNode(
                          context: context,
                          node: node,
                          sceneCenter: center,
                          composition: composition,
                        ),

                    // Members cross the depth boundary and move between
                    // keyed siblings. Keep the owner subtree mounted so its
                    // completed photo Future cannot fall back to waiting.
                    Positioned(
                      key: const ValueKey(_OrbitLayer.owner),
                      left: center.dx - composition.centerDiameter / 2,
                      top: center.dy - composition.centerDiameter / 2,
                      child: SizedBox(
                        width: composition.centerDiameter,
                        height: composition.centerDiameter,
                        child: widget.centerBuilder?.call(
                              context,
                            ) ??
                            _SpatialCenter(
                              colors: colors,
                            ),
                      ),
                    ),

                    // Front orbital rail literally
                    // crosses in front of YOU.
                    if (composition.hasPlanets)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(
                            painter: _ProjectedRingPainter(
                              projector: projector,
                              front: true,
                              cinematic: widget.cinematic,
                              primary: colors.primary,
                              secondary: colors.secondary,
                            ),
                          ),
                        ),
                      ),

                    // Foreground members pass
                    // in front of the center.
                    if (composition.hasPlanets)
                      for (final node in frontNodes)
                        _buildNode(
                          context: context,
                          node: node,
                          sceneCenter: center,
                          composition: composition,
                        ),

                    // Relationship terminology belongs above
                    // the physical scene so avatars and the
                    // orbital rail cannot cover it.
                    // Hold-to-peek quick-look card (§1.6): above
                    // the scene, non-interactive, excluded from
                    // semantics (OrbitPeekCard carries both), and
                    // instant under Reduced Motion — peek is not
                    // a motion effect, so it still works there.
                    // Founder placement (Dec 8): the card anchors
                    // at ONE fixed spot at the top of the stage —
                    // the same rect whichever planet is held,
                    // below the screen's header band (never over
                    // its Safety entry), and never centered over
                    // the YOU planet at the scene's center.
                    if (peekItem != null)
                      Positioned(
                        top: 10,
                        left: 0,
                        right: 0,
                        child: Align(
                          alignment: Alignment.topCenter,
                          child: KeyedSubtree(
                            key: const ValueKey('orbit-peek-overlay'),
                            child: _reduceMotion
                                ? OrbitPeekCard(
                                    child: widget.peekContentBuilder!(
                                      context,
                                      peekItem,
                                    ),
                                  )
                                : TweenAnimationBuilder<double>(
                                    tween: Tween<double>(begin: 0, end: 1),
                                    duration: const Duration(milliseconds: 160),
                                    curve: Curves.easeOut,
                                    builder: (context, value, child) {
                                      return Opacity(
                                        opacity: value,
                                        child: Transform.scale(
                                          scale: .94 + .06 * value,
                                          child: child,
                                        ),
                                      );
                                    },
                                    child: OrbitPeekCard(
                                      child: widget.peekContentBuilder!(
                                        context,
                                        peekItem,
                                      ),
                                    ),
                                  ),
                          ),
                        ),
                      ),

                    if (composition.hasPlanets &&
                        widget.topologyLinks.isNotEmpty)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(
                            painter: _TopologyLabelPainter(
                              links: widget.topologyLinks,
                              nodes: nodeById,
                              center: center,
                              focusedId: focusedId,
                              hiddenItemIds: widget.hiddenItemIds,
                              primary: colors.primary,
                              secondary: colors.secondary,
                              surface: colors.surface,
                              onSurface: colors.onSurface,
                              fontFamily: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.fontFamily,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildNode({
    required BuildContext context,
    required _ProjectedNode node,
    required Offset sceneCenter,
    required OrbitComposition composition,
  }) {
    final colors = Theme.of(context).colorScheme;

    final focused = node.index == _focusedIndex;

    final item = _items[node.index];

    final label = widget.labelBuilder(
      item,
    );

    final semanticsLabel = widget.semanticsLabelBuilder?.call(
          item,
        ) ??
        label;

    if (widget.hiddenItemIds.contains(
      widget.itemId(item),
    )) {
      return const SizedBox.shrink();
    }

    // Sparse populations get portrait treatment (SpatialOrbitVisuals):
    // a single person renders larger, and a pair is depth-damped so
    // neither person reads as the "front", more important one. Depth
    // sorting above still uses the raw projection.
    final depth01 = SpatialOrbitVisuals.balancedDepth01(
      renderedCount: _items.length,
      depth01: node.depth01,
    );

    // Perspective already alters
    // scale. Depth adds another
    // controlled layer of emphasis.
    final rawScale = node.perspective * (.78 + depth01 * .20);
    final visualScale =
        (widget.cinematic ? .86 + (rawScale - .86) * .39 : rawScale)
            .clamp(
              .53,
              1.30,
            )
            .toDouble();

    final finalScale =
        focused ? visualScale * (widget.cinematic ? 1.06 : 1.12) : visualScale;

    final opacity = focused
        ? 1.0
        : (widget.cinematic ? .82 + depth01 * .18 : .36 + depth01 * .64)
            .clamp(
              0.0,
              1.0,
            )
            .toDouble();

    // The layout-time budget, not the sparse-population ideal:
    // the ideal is the ceiling the budget starts from.
    final baseSize = composition.baseSize;

    final displayedSize = baseSize * finalScale;

    if (_peekEnabled) {
      _peekTargets[widget.itemId(item)] =
          (node.position, displayedSize / 2, node.depth);
    }
    // The focused name pill (maxWidth pillMaxWidth, below) hangs
    // under the portrait inside this node's Column. The composition
    // budget guarantees clearance for a portrait centered exactly on
    // node.position, so the pill must never widen the portrait's
    // layout: a Column that sized itself to a pill wider than the
    // portrait would center the portrait inside the pill's width and
    // paint it (pillWidth - displayedSize) / 2 to the right of
    // node.position. The node therefore gets an explicit width at
    // least as wide as the pill can ever be, and the Column centers
    // the portrait inside THAT width — the portrait's center is
    // node.position by construction, focused or not.
    const pillMaxWidth = 112.0;

    final nodeWidth =
        focused ? math.max(displayedSize, pillMaxWidth) : displayedSize;

    final towardOwner = sceneCenter - node.position;
    final viewLight = towardOwner / math.max(towardOwner.distance, 36);
    final lightFrom =
        Offset(viewLight.dx * .48 - .11, viewLight.dy * .28 - .39);

    return Positioned(
      key: ValueKey(widget.itemId(item)),
      left: node.position.dx - nodeWidth / 2,
      top: node.position.dy - displayedSize / 2,
      width: nodeWidth,
      child: Semantics(
        button: true,
        selected: focused,
        label: semanticsLabel,
        hint: focused ? 'Tap to open' : 'Tap to bring into focus',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            // A touch that showed (or lost) the peek ends as a
            // glance: its release must not also land as a tap.
            // The flag is cleared post-frame by the pointer-end
            // handler, not here — several taps can belong to one
            // cancelled multi-touch sequence.
            if (_suppressTap) return;
            _focusIndex(
              node.index,
              openIfAlreadyFocused: true,
            );
          },
          child: AnimatedBuilder(
            animation: _entrance,
            builder: (context, child) {
              if (_reduceMotion || !widget.cinematic) {
                return Opacity(opacity: opacity, child: child);
              }
              // Render order supplies only a transient reveal delay, not rank.
              final delay = node.index / math.max(1, _items.length - 1) * .42;
              final t =
                  ((_entrance.value - delay) / .58).clamp(0.0, 1.0).toDouble();
              final reveal = .22 + .78 * Curves.easeOut.transform(t);
              return Opacity(opacity: opacity * reveal, child: child);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.cinematic)
                  CelestialPortrait(
                    diameter: displayedSize,
                    focused: focused,
                    depth: depth01,
                    lightFrom: lightFrom,
                    child: widget.avatarBuilder(context, item, focused),
                  )
                else
                  Container(
                    width: displayedSize,
                    height: displayedSize,
                    padding: EdgeInsets.all(
                      focused ? 3 : 2,
                    ),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,

                      // A highlight and a darker
                      // lower-right edge makes the
                      // photo frame read as a sphere.
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          Colors.white.withAlpha(
                            node.depth >= 0 ? 245 : 170,
                          ),
                          colors.secondaryContainer,
                          colors.primary.withAlpha(
                            focused ? 215 : 110,
                          ),
                        ],
                      ),

                      border: Border.all(
                        color: focused ? colors.primary : colors.outlineVariant,
                        width: focused ? 3 : 1.2,
                      ),

                      boxShadow: [
                        BoxShadow(
                          color: colors.primary.withAlpha(
                            focused ? 68 : (8 + depth01 * 32).round(),
                          ),
                          blurRadius: focused ? 28 : 8 + depth01 * 18,
                          spreadRadius: focused ? 4 : 0,
                          offset: Offset(
                            0,
                            4 + depth01 * 8,
                          ),
                        ),
                      ],
                    ),
                    child: ClipOval(
                      child: widget.avatarBuilder(
                        context,
                        item,
                        focused,
                      ),
                    ),
                  ),
                if (focused) ...[
                  const SizedBox(
                    height: 7,
                  ),
                  Container(
                    constraints: const BoxConstraints(
                      maxWidth: pillMaxWidth,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(
                        999,
                      ),
                      border: Border.all(
                        color: colors.primary.withAlpha(
                          50,
                        ),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withAlpha(
                            18,
                          ),
                          blurRadius: 12,
                        ),
                      ],
                    ),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: Theme.of(
                        context,
                      ).textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OrbitProjector {
  const _OrbitProjector({
    required this.center,
    required this.radius,
    required this.cameraDistance,
    required this.focalLength,
    required this.tilt,
  });

  final Offset center;

  final double radius;
  final double cameraDistance;
  final double focalLength;

  // Radians.
  final double tilt;

  _ProjectedNode project({
    required int index,
    required double angle,
  }) {
    // World space:
    //
    // X = side-to-side position.
    // Z = distance toward/away from camera.
    //
    // The orbit starts as a true circle
    // on the X/Z plane.
    final worldX = radius * math.cos(angle);

    final worldZ = radius * math.sin(angle);

    // Tilt that circular plane toward
    // the viewer. Positive Z becomes
    // both closer AND lower on-screen.
    final tiltedY = worldZ * math.sin(tilt);

    final cameraZ = worldZ * math.cos(tilt);

    final denominator = cameraDistance - cameraZ;

    final perspective = cameraDistance / denominator;

    final screenX = center.dx + focalLength * worldX / denominator;

    final screenY = center.dy +
        focalLength *
            tiltedY *
            OrbitComposition.compositionVerticalStretch /
            denominator;

    final maximumDepth = radius * math.cos(tilt);

    final depth01 = ((cameraZ / maximumDepth) + 1) / 2;

    return _ProjectedNode(
      index: index,
      position: Offset(
        screenX,
        screenY,
      ),
      depth: cameraZ,
      depth01: depth01.clamp(
        0.0,
        1.0,
      ),
      perspective: perspective,
    );
  }
}

class _ProjectedNode {
  const _ProjectedNode({
    required this.index,
    required this.position,
    required this.depth,
    required this.depth01,
    required this.perspective,
  });

  final int index;

  final Offset position;

  final double depth;
  final double depth01;
  final double perspective;
}

class _SpatialCenter extends StatelessWidget {
  const _SpatialCenter({
    required this.colors,
  });

  final ColorScheme colors;

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.center,
      children: [
        Container(
          width: 88,
          height: 88,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(
              colors: [
                colors.primary.withAlpha(
                  48,
                ),
                colors.secondary.withAlpha(
                  20,
                ),
                Colors.transparent,
              ],
            ),
          ),
        ),
        Container(
          width: 74,
          height: 74,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(
              center: const Alignment(
                -.32,
                -.38,
              ),
              radius: .95,
              colors: [
                Colors.white.withAlpha(
                  245,
                ),
                colors.secondaryContainer,
                colors.primaryContainer,
              ],
            ),
            border: Border.all(
              color: colors.primary.withAlpha(
                110,
              ),
              width: 2,
            ),
            boxShadow: [
              BoxShadow(
                color: colors.primary.withAlpha(
                  52,
                ),
                blurRadius: 30,
                spreadRadius: 4,
              ),
            ],
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.blur_circular_rounded,
                size: 29,
                color: colors.onPrimaryContainer,
              ),
              const SizedBox(
                height: 3,
              ),
              Text(
                'YOU',
                style: Theme.of(
                  context,
                ).textTheme.labelSmall?.copyWith(
                      color: colors.onPrimaryContainer,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.1,
                    ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TopologyPainter extends CustomPainter {
  const _TopologyPainter({
    required this.links,
    required this.nodes,
    required this.center,
    required this.focusedId,
    required this.hiddenItemIds,
    required this.primary,
    required this.secondary,
  });

  final List<PolycircleTopologyLink> links;
  final Map<String, _ProjectedNode> nodes;
  final Offset center;
  final String focusedId;
  final Set<String> hiddenItemIds;
  final Color primary;
  final Color secondary;

  Offset? _pointFor(String id) {
    if (id == '__owner__') {
      return center;
    }

    return nodes[id]?.position;
  }

  bool _hidden(String id) {
    return id != '__owner__' && hiddenItemIds.contains(id);
  }

  @override
  void paint(
    Canvas canvas,
    Size size,
  ) {
    for (final link in links) {
      if (_hidden(link.fromId) || _hidden(link.toId)) {
        continue;
      }

      final from = _pointFor(link.fromId);
      final to = _pointFor(link.toId);

      if (from == null || to == null) {
        continue;
      }

      final active = focusedId.isNotEmpty &&
          (link.fromId == focusedId || link.toId == focusedId);

      final dx = to.dx - from.dx;
      final dy = to.dy - from.dy;

      final length = math.max(
        1.0,
        math.sqrt(
          dx * dx + dy * dy,
        ),
      );

      final midpoint = Offset(
        (from.dx + to.dx) / 2,
        (from.dy + to.dy) / 2,
      );

      final bend = active ? 24.0 : 15.0;

      final control = Offset(
        midpoint.dx - (dy / length) * bend,
        midpoint.dy + (dx / length) * bend,
      );

      final path = Path()
        ..moveTo(
          from.dx,
          from.dy,
        )
        ..quadraticBezierTo(
          control.dx,
          control.dy,
          to.dx,
          to.dy,
        );

      if (active) {
        canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeWidth = 7
            ..color = secondary.withAlpha(22)
            ..maskFilter = const MaskFilter.blur(
              BlurStyle.normal,
              6,
            ),
        );
      }

      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = active ? 2.6 : 1.15
          ..color = primary.withAlpha(
            active ? 178 : 36,
          ),
      );

      final dotPaint = Paint()
        ..color = primary.withAlpha(
          active ? 180 : 44,
        );

      canvas.drawCircle(
        from,
        active ? 2.7 : 1.6,
        dotPaint,
      );

      canvas.drawCircle(
        to,
        active ? 2.7 : 1.6,
        dotPaint,
      );
    }
  }

  @override
  bool shouldRepaint(
    covariant _TopologyPainter oldDelegate,
  ) {
    return oldDelegate.links != links ||
        oldDelegate.nodes != nodes ||
        oldDelegate.center != center ||
        oldDelegate.focusedId != focusedId ||
        oldDelegate.hiddenItemIds != hiddenItemIds ||
        oldDelegate.primary != primary ||
        oldDelegate.secondary != secondary;
  }
}

class _TopologyLabelPainter extends CustomPainter {
  const _TopologyLabelPainter({
    required this.links,
    required this.nodes,
    required this.center,
    required this.focusedId,
    required this.hiddenItemIds,
    required this.primary,
    required this.secondary,
    required this.surface,
    required this.onSurface,
    required this.fontFamily,
  });

  final List<PolycircleTopologyLink> links;
  final Map<String, _ProjectedNode> nodes;

  final Offset center;
  final String focusedId;

  final Set<String> hiddenItemIds;

  final Color primary;
  final Color secondary;
  final Color surface;
  final Color onSurface;
  final String? fontFamily;

  Offset? _pointFor(String id) {
    if (id == '__owner__') {
      return center;
    }

    return nodes[id]?.position;
  }

  bool _hidden(String id) {
    return id != '__owner__' && hiddenItemIds.contains(id);
  }

  Offset _quadraticPoint(
    Offset start,
    Offset control,
    Offset end,
    double t,
  ) {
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

  @override
  void paint(
    Canvas canvas,
    Size size,
  ) {
    for (final link in links) {
      if (_hidden(link.fromId) || _hidden(link.toId)) {
        continue;
      }

      final active = focusedId.isNotEmpty &&
          (link.fromId == focusedId || link.toId == focusedId);

      if (!active || link.label.trim().isEmpty) {
        continue;
      }

      final from = _pointFor(link.fromId);
      final to = _pointFor(link.toId);

      if (from == null || to == null) {
        continue;
      }

      final dx = to.dx - from.dx;
      final dy = to.dy - from.dy;

      final length = math.max(
        1.0,
        math.sqrt(
          dx * dx + dy * dy,
        ),
      );

      final midpoint = Offset(
        (from.dx + to.dx) / 2,
        (from.dy + to.dy) / 2,
      );

      const bend = 27.0;

      final control = Offset(
        midpoint.dx - (dy / length) * bend,
        midpoint.dy + (dx / length) * bend,
      );

      final anchor = _quadraticPoint(
        from,
        control,
        to,
        .56,
      );

      final ownerRelationship =
          link.fromId == '__owner__' || link.toId == '__owner__';

      final accent = ownerRelationship ? secondary : primary;

      final textPainter = TextPainter(
        text: TextSpan(
          text: link.label,
          style: TextStyle(
            color: onSurface,
            fontFamily: fontFamily,
            fontSize: 10,
            fontWeight: FontWeight.w800,
            letterSpacing: .15,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(
          maxWidth: 112,
        );

      const horizontalPadding = 9.0;
      const verticalPadding = 4.5;

      final rect = Rect.fromCenter(
        center: Offset(
          anchor.dx,
          anchor.dy - 10,
        ),
        width: textPainter.width + horizontalPadding * 2,
        height: textPainter.height + verticalPadding * 2,
      );

      final pill = RRect.fromRectAndRadius(
        rect,
        const Radius.circular(999),
      );

      canvas.drawRRect(
        pill.shift(
          const Offset(0, 3),
        ),
        Paint()
          ..color = Colors.black.withAlpha(22)
          ..maskFilter = const MaskFilter.blur(
            BlurStyle.normal,
            6,
          ),
      );

      canvas.drawRRect(
        pill,
        Paint()..color = surface.withAlpha(248),
      );

      canvas.drawRRect(
        pill,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = accent.withAlpha(120),
      );

      // Small illuminated connection marker.
      canvas.drawCircle(
        Offset(
          rect.left + 7,
          rect.center.dy,
        ),
        2.2,
        Paint()..color = accent.withAlpha(210),
      );

      textPainter.paint(
        canvas,
        Offset(
          rect.left + horizontalPadding + 3,
          rect.top + verticalPadding,
        ),
      );
      textPainter.dispose();
    }
  }

  @override
  bool shouldRepaint(
    covariant _TopologyLabelPainter oldDelegate,
  ) {
    return oldDelegate.links != links ||
        oldDelegate.nodes != nodes ||
        oldDelegate.center != center ||
        oldDelegate.focusedId != focusedId ||
        oldDelegate.hiddenItemIds != hiddenItemIds ||
        oldDelegate.primary != primary ||
        oldDelegate.secondary != secondary ||
        oldDelegate.surface != surface ||
        oldDelegate.onSurface != onSurface ||
        oldDelegate.fontFamily != fontFamily;
  }
}

class _SpatialAtmospherePainter extends CustomPainter {
  const _SpatialAtmospherePainter({
    required this.center,
    required this.radius,
    required this.primary,
  });

  final Offset center;
  final double radius;
  final Color primary;

  @override
  void paint(
    Canvas canvas,
    Size size,
  ) {
    // Suspended shadow beneath the
    // relationship universe.
    final shadowCenter = Offset(
      center.dx,
      center.dy + radius * .82,
    );

    canvas.drawOval(
      Rect.fromCenter(
        center: shadowCenter,
        width: radius * 1.42,
        height: 20,
      ),
      Paint()
        ..color = primary.withAlpha(
          14,
        )
        ..maskFilter = const MaskFilter.blur(
          BlurStyle.normal,
          13,
        ),
    );

    // Very soft atmosphere around YOU.
    canvas.drawCircle(
      center,
      68,
      Paint()
        ..color = primary.withAlpha(
          9,
        )
        ..maskFilter = const MaskFilter.blur(
          BlurStyle.normal,
          18,
        ),
    );
  }

  @override
  bool shouldRepaint(
    covariant _SpatialAtmospherePainter oldDelegate,
  ) {
    return oldDelegate.center != center ||
        oldDelegate.radius != radius ||
        oldDelegate.primary != primary;
  }
}

class _ProjectedRingPainter extends CustomPainter {
  const _ProjectedRingPainter({
    required this.projector,
    required this.front,
    required this.cinematic,
    required this.primary,
    required this.secondary,
  });

  final _OrbitProjector projector;

  final bool front;
  final bool cinematic;

  final Color primary;
  final Color secondary;

  @override
  void paint(
    Canvas canvas,
    Size size,
  ) {
    if (cinematic) {
      // The orbit is a quiet guide, not a row of individually lit dashes.
      final path = Path();
      const segments = 66;
      final start = front ? 0.0 : math.pi;
      for (var i = 0; i <= segments; i++) {
        final angle = start + math.pi * i / segments;
        final point = projector.project(index: i, angle: angle).position;
        if (i == 0) {
          path.moveTo(point.dx, point.dy);
        } else {
          path.lineTo(point.dx, point.dy);
        }
      }
      final railBounds = Rect.fromCenter(
        center: projector.center,
        width: projector.radius * 2.25,
        height: projector.radius,
      );
      if (front) {
        canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 5
            ..color = const Color(0x215779ed),
        );
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = front ? 1.45 : .75
          ..shader = LinearGradient(
            colors: front
                ? const [
                    Color(0x35b6cdff),
                    Color(0x81bcdbff),
                    Color(0x5d9487ed)
                  ]
                : const [
                    Color(0x34b6cdff),
                    Color(0x16b6cdff),
                    Color(0x30a296ef)
                  ],
          ).createShader(railBounds),
      );
      return;
    }

    const segmentCount = 132;

    // Main physical orbital rail.
    for (var index = 0; index < segmentCount; index++) {
      final a = (math.pi * 2 * index) / segmentCount;

      final b = (math.pi * 2 * (index + 1)) / segmentCount;

      final first = projector.project(
        index: index,
        angle: a,
      );

      final second = projector.project(
        index: index + 1,
        angle: b,
      );

      final averageDepth = (first.depth + second.depth) / 2;

      final isFront = averageDepth >= 0;

      if (isFront != front) {
        continue;
      }

      final depth01 = ((first.depth01 + second.depth01) / 2);

      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = front ? 1.7 + depth01 * 2.0 : .8 + depth01 * .7
        ..color = primary.withAlpha(
          front ? (70 + depth01 * 90).round() : (24 + depth01 * 34).round(),
        );

      canvas.drawLine(
        first.position,
        second.position,
        paint,
      );

      // Luminous outer edge only on
      // the near side of the ring.
      if (front && depth01 > .60) {
        canvas.drawLine(
          first.position,
          second.position,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeWidth = 7
            ..color = primary.withAlpha(
              8,
            ),
        );
      }
    }

    // Secondary orbital plane.
    //
    // This is intentionally subtle:
    // it makes the space feel larger
    // without turning the UI into a
    // game HUD.
    final alternate = _OrbitProjector(
      center: projector.center,
      radius: projector.radius * .77,
      cameraDistance: projector.cameraDistance,
      focalLength: projector.focalLength,
      tilt: -.34,
    );

    for (var index = 0; index < segmentCount; index++) {
      final a = (math.pi * 2 * index) / segmentCount;

      final b = (math.pi * 2 * (index + 1)) / segmentCount;

      final first = alternate.project(
        index: index,
        angle: a,
      );

      final second = alternate.project(
        index: index + 1,
        angle: b,
      );

      final averageDepth = (first.depth + second.depth) / 2;

      if ((averageDepth >= 0) != front) {
        continue;
      }

      final depth01 = (first.depth01 + second.depth01) / 2;

      canvas.drawLine(
        first.position,
        second.position,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = front ? 1.1 : .6
          ..color = secondary.withAlpha(
            front ? (18 + depth01 * 26).round() : 12,
          ),
      );
    }
  }

  @override
  bool shouldRepaint(
    covariant _ProjectedRingPainter oldDelegate,
  ) {
    return oldDelegate.projector.center != projector.center ||
        oldDelegate.projector.radius != projector.radius ||
        oldDelegate.front != front ||
        oldDelegate.cinematic != cinematic ||
        oldDelegate.primary != primary ||
        oldDelegate.secondary != secondary;
  }
}

/// Stable stars are decorative, never derived from people or activity.
class _OrbitParallaxStarsPainter extends CustomPainter {
  const _OrbitParallaxStarsPainter({
    required this.rotation,
    required this.dark,
  });

  final double rotation;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final paint = Paint();
    final pan = math.sin(rotation);
    final lift = math.cos(rotation) - 1;
    for (var i = 1; i <= 35; i++) {
      final layer = (i % 3) + 1;
      final nx = .04 + .92 * ((i * 317) % 997) / 997;
      final ny = .10 + .80 * ((i * 463) % 991) / 991;
      // Fade the outer stars into the surrounding static sky without
      // drawing another background over the nebula.
      final fade = (1 - (ny - .5).abs() * 2).clamp(0.0, 1.0);
      final alpha = ((18 + layer * (dark ? 29 : 16)) * fade).round();
      paint.color = (dark ? const Color(0xffddeaff) : const Color(0xff546ca1))
          .withAlpha(alpha);
      canvas.drawCircle(
        Offset(nx * size.width + pan * layer * 3,
            ny * size.height + lift * layer * 2),
        i % 7 == 0 ? 1.15 : .60,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_OrbitParallaxStarsPainter oldDelegate) =>
      oldDelegate.rotation != rotation || oldDelegate.dark != dark;
}
