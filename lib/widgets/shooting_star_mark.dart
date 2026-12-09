import 'package:flutter/material.dart';

/// The Shooting Star's own marks (checklist D8/D9, founder mix
/// 2026-12-09): the feature never wears the stock Material star
/// glyph. The everyday mark is the Starlight Glint — a four-point
/// starlight jewel with a blue companion glint, drawn from the
/// design exploration's geometry (a 120-unit box, layered gradients
/// and plain paths only). The Supernova artwork lives here too; it
/// appears only inside the arrival flight on the review screen.
///
/// Gold is this feature's alone in the app's sky: #FFE9A8 pale,
/// #FFD97A bright, #D9A441 antique, with the starfield's blue
/// #B6CDFF as the glint's companion note.

/// The Starlight Glint as a widget, for buttons, the banner, and
/// badges. [muted] draws only the silhouette in a single color —
/// the load-error stand-ins keep their existing quiet style, in
/// glint form. [color] is the muted silhouette color; when omitted
/// it resolves from the ambient icon theme, like the icon it
/// replaces. [opacity] lets button states dim the mark the way the
/// old glyph dimmed with the button's disabled foreground.
class ShootingStarGlint extends StatelessWidget {
  const ShootingStarGlint({
    super.key,
    this.size = 18,
    this.opacity = 1,
    this.muted = false,
    this.color,
  });

  final double size;
  final double opacity;
  final bool muted;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final mutedColor =
        color ?? IconTheme.of(context).color ?? const Color(0xFFCFC2DB);
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _GlintPainter(
          opacity: opacity,
          muted: muted,
          mutedColor: mutedColor,
        ),
      ),
    );
  }
}

class _GlintPainter extends CustomPainter {
  const _GlintPainter({
    required this.opacity,
    required this.muted,
    required this.mutedColor,
  });

  final double opacity;
  final bool muted;
  final Color mutedColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || opacity <= 0) return;
    GlintArtwork.paint(
      canvas,
      center: Offset(size.width / 2, size.height / 2),
      size: size.width,
      opacity: opacity,
      muted: muted,
      mutedColor: mutedColor,
    );
  }

  @override
  bool shouldRepaint(_GlintPainter oldDelegate) =>
      oldDelegate.opacity != opacity ||
      oldDelegate.muted != muted ||
      oldDelegate.mutedColor != mutedColor;
}

/// The glint's vector artwork in its 120-unit design box, drawn
/// around [center] at [size] px. Shared by the widget above and by
/// the arrival flight, where the glint is the star the flight
/// settles into.
class GlintArtwork {
  const GlintArtwork._();

  static void paint(
    Canvas canvas, {
    required Offset center,
    required double size,
    required double opacity,
    bool muted = false,
    Color mutedColor = const Color(0xFFCFC2DB),
  }) {
    if (size <= 0 || opacity <= 0) return;
    canvas.save();
    canvas.translate(center.dx - size / 2, center.dy - size / 2);
    canvas.scale(size / 120);
    if (muted) {
      canvas.drawPath(
        _bodyPath,
        Paint()
          ..color = mutedColor.withValues(
            alpha: (mutedColor.a * opacity).clamp(0.0, 1.0),
          ),
      );
      canvas.restore();
      return;
    }
    // Halo.
    canvas.drawCircle(
      const Offset(60, 60),
      30,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color(0xFFFFE9A8).withValues(alpha: 0.5 * opacity),
            const Color(0xFFFFD97A).withValues(alpha: 0.16 * opacity),
            const Color(0xFFFFD97A).withValues(alpha: 0),
          ],
          stops: const [0, 0.55, 1],
        ).createShader(const Rect.fromLTWH(30, 30, 60, 60)),
    );
    // Body: a four-point glint with a pinched waist.
    canvas.drawPath(
      _bodyPath,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color(0xFFFFFDF4).withValues(alpha: opacity),
            const Color(0xFFFFE9A8).withValues(alpha: opacity),
            const Color(0xFFFFD97A).withValues(alpha: opacity),
            const Color(0xFFD9A441).withValues(alpha: opacity),
          ],
          stops: const [0, 0.38, 0.78, 1],
        ).createShader(
          Rect.fromCircle(center: const Offset(60, 60), radius: 48),
        ),
    );
    // White-gold heart.
    canvas.drawCircle(
      const Offset(60, 60),
      5.2,
      Paint()..color = const Color(0xFFFFFDF4).withValues(alpha: opacity),
    );
    // The companion glint, in the starfield's own blue.
    canvas.drawPath(
      _companionPath,
      Paint()..color = const Color(0xFFB6CDFF).withValues(alpha: 0.9 * opacity),
    );
    // Micro-dots.
    canvas.drawCircle(
      const Offset(27, 90),
      2.1,
      Paint()
        ..color = const Color(0xFFFFE9A8).withValues(alpha: 0.85 * opacity),
    );
    canvas.drawCircle(
      const Offset(88, 97),
      1.5,
      Paint()..color = const Color(0xFFB6CDFF).withValues(alpha: 0.6 * opacity),
    );
    canvas.restore();
  }

  static final Path _bodyPath = Path()
    ..moveTo(60, 8)
    ..quadraticBezierTo(65.4, 53.8, 94, 60)
    ..quadraticBezierTo(65.4, 66.2, 60, 112)
    ..quadraticBezierTo(54.6, 66.2, 26, 60)
    ..quadraticBezierTo(54.6, 53.8, 60, 8)
    ..close();

  static final Path _companionPath = Path()
    ..moveTo(94, 16)
    ..quadraticBezierTo(95.2, 25.7, 101.5, 27)
    ..quadraticBezierTo(95.2, 28.3, 94, 38)
    ..quadraticBezierTo(92.8, 28.3, 86.5, 27)
    ..quadraticBezierTo(92.8, 25.7, 94, 16)
    ..close();
}

/// The supernova's vector artwork in its 120-unit design box:
/// twelve antique rays, eight brighter inner rays, a corona ring,
/// and a white-gold core with three satellite sparks. [radius] is
/// the glow's radius in px (57 units in the design box);
/// [ringScale] lets the arrival flight expand the corona ring once
/// during the bloom.
class SupernovaArtwork {
  const SupernovaArtwork._();

  static void paint(
    Canvas canvas, {
    required Offset center,
    required double radius,
    required double opacity,
    double ringScale = 1,
  }) {
    if (radius <= 0 || opacity <= 0) return;
    final scale = radius / 57;
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.scale(scale);
    canvas.translate(-60, -60);
    // Glow.
    canvas.drawCircle(
      const Offset(60, 60),
      57,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color(0xFFFFD97A).withValues(alpha: 0.55 * opacity),
            const Color(0xFFD9A441).withValues(alpha: 0.22 * opacity),
            const Color(0xFFD9A441).withValues(alpha: 0),
          ],
          stops: const [0, 0.45, 1],
        ).createShader(const Rect.fromLTWH(3, 3, 114, 114)),
    );
    // Outer rays (antique), alternating presence.
    for (var i = 0; i < _outerRays.length; i++) {
      canvas.drawPath(
        _outerRays[i],
        Paint()
          ..color = const Color(0xFFD9A441).withValues(
            alpha: (i.isEven ? 0.85 : 0.6) * opacity,
          ),
      );
    }
    // Inner rays (bright).
    for (final ray in _innerRays) {
      canvas.drawPath(
        ray,
        Paint()
          ..color = const Color(0xFFFFD97A).withValues(alpha: 0.95 * opacity),
      );
    }
    // Corona ring.
    canvas.drawCircle(
      const Offset(60, 60),
      16.5 * ringScale,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = const Color(0xFFFFE9A8).withValues(alpha: 0.55 * opacity),
    );
    // Core and its white heart.
    canvas.drawCircle(
      const Offset(60, 60),
      12.5,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color(0xFFFFFDF4).withValues(alpha: opacity),
            const Color(0xFFFFE9A8).withValues(alpha: opacity),
            const Color(0xFFFFD97A).withValues(alpha: opacity),
            const Color(0xFFD9A441).withValues(alpha: opacity),
          ],
          stops: const [0, 0.55, 0.85, 1],
        ).createShader(
          Rect.fromCircle(center: const Offset(60, 60), radius: 12.5),
        ),
    );
    canvas.drawCircle(
      const Offset(60, 60),
      6,
      Paint()..color = const Color(0xFFFFFDF4).withValues(alpha: opacity),
    );
    // Satellite sparks.
    for (var i = 0; i < _satellites.length; i++) {
      canvas.drawPath(
        _satellites[i],
        Paint()
          ..color = const Color(0xFFFFE9A8).withValues(
            alpha: const [0.9, 0.8, 0.7][i] * opacity,
          ),
      );
    }
    canvas.restore();
  }

  static Path _ray(List<double> points) {
    final path = Path()
      ..moveTo(points[0], points[1])
      ..lineTo(points[2], points[3])
      ..lineTo(points[4], points[5])
      ..close();
    return path;
  }

  static final List<Path> _outerRays = [
    _ray(const [64.6, 52.0, 60.0, 10.0, 55.4, 52.0]),
    _ray(const [66.8, 54.7, 78.0, 28.8, 61.2, 51.5]),
    _ray(const [69.2, 60.0, 103.3, 35.0, 64.6, 52.0]),
    _ray(const [68.0, 63.2, 96.0, 60.0, 68.0, 56.8]),
    _ray(const [64.6, 68.0, 103.3, 85.0, 69.2, 60.0]),
    _ray(const [61.2, 68.5, 78.0, 91.2, 66.8, 65.3]),
    _ray(const [55.4, 68.0, 60.0, 110.0, 64.6, 68.0]),
    _ray(const [53.2, 65.3, 42.0, 91.2, 58.8, 68.5]),
    _ray(const [50.8, 60.0, 16.7, 85.0, 55.4, 68.0]),
    _ray(const [52.0, 56.8, 24.0, 60.0, 52.0, 63.2]),
    _ray(const [55.4, 52.0, 16.7, 35.0, 50.8, 60.0]),
    _ray(const [58.8, 51.5, 42.0, 28.8, 53.2, 54.7]),
  ];

  static final List<Path> _innerRays = [
    _ray(const [65.5, 54.7, 72.6, 29.5, 59.9, 52.4]),
    _ray(const [67.6, 60.1, 90.5, 47.4, 65.3, 54.5]),
    _ray(const [65.3, 65.5, 90.5, 72.6, 67.6, 59.9]),
    _ray(const [59.9, 67.6, 72.6, 90.5, 65.5, 65.3]),
    _ray(const [54.5, 65.3, 47.4, 90.5, 60.1, 67.6]),
    _ray(const [52.4, 59.9, 29.5, 72.6, 54.7, 65.5]),
    _ray(const [54.7, 54.5, 29.5, 47.4, 52.4, 60.1]),
    _ray(const [60.1, 52.4, 47.4, 29.5, 54.5, 54.7]),
  ];

  static Path _satellite(List<double> points) {
    final path = Path()..moveTo(points[0], points[1]);
    for (var i = 2; i < points.length; i += 4) {
      path.quadraticBezierTo(
        points[i],
        points[i + 1],
        points[i + 2],
        points[i + 3],
      );
    }
    path.close();
    return path;
  }

  static final List<Path> _satellites = [
    _satellite(const [
      24.0, 22.8, 24.4, 26.5, 26.7, 27.0, 24.4, 27.5, 24.0, 31.2, //
      23.6, 27.5, 21.3, 27.0, 23.6, 26.5, 24.0, 22.8,
    ]),
    _satellite(const [
      97.0, 86.9, 97.3, 89.6, 99.0, 90.0, 97.3, 90.4, 97.0, 93.1, //
      96.7, 90.4, 95.0, 90.0, 96.7, 89.6, 97.0, 86.9,
    ]),
    _satellite(const [
      99.0, 19.8, 99.2, 21.7, 100.4, 22.0, 99.2, 22.3, 99.0, 24.2, //
      98.8, 22.3, 97.6, 22.0, 98.8, 21.7, 99.0, 19.8,
    ]),
  ];
}
