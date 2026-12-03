import 'dart:math' as math;

import 'package:flutter/material.dart';

/// A lit rim and curved glass give portraits depth without obscuring faces.
/// The only emphases are the viewer's anchor and current focus.
class CelestialPortrait extends StatelessWidget {
  const CelestialPortrait({
    super.key,
    required this.diameter,
    required this.child,
    this.focused = false,
    this.isOwner = false,
    this.depth = .5,
    this.lightFrom = const Offset(-.38, -.42),
  });

  final double diameter;
  final Widget child;
  final bool focused;
  final bool isOwner;
  final double depth;
  final Offset lightFrom;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return SizedBox.square(
      dimension: diameter,
      child: CustomPaint(
        painter: _PortraitHalo(
          dark: dark,
          focused: focused,
          isOwner: isOwner,
          depth: depth,
          lightFrom: lightFrom,
        ),
        child: Padding(
          padding: EdgeInsets.all(isOwner ? 3.9 : 2.7),
          child: ClipOval(
            child: CustomPaint(
              foregroundPainter: _PortraitCurvature(lightFrom),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// Direction follows the orbit geometry; no glow or sizing uses person data.
class _PortraitCurvature extends CustomPainter {
  const _PortraitCurvature(this.lightFrom);

  final Offset lightFrom;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final paint = Paint()
      ..shader = RadialGradient(
        center: Alignment(lightFrom.dx * .86, lightFrom.dy * .86),
        radius: .72,
        colors: const [
          Color(0x00ffffff),
          Color(0x000a0d26),
          Color(0x160a1027),
          Color(0xa005081b),
        ],
        stops: const [.06, .46, .72, 1],
      ).createShader(bounds);
    canvas.drawOval(bounds, paint);

    // A narrow lens reflection near the edge, never over the eyes.
    final center = size.center(Offset.zero);
    final glass = Rect.fromCircle(
      center: center,
      radius: size.shortestSide * .464,
    );
    final direction = math.atan2(lightFrom.dy, lightFrom.dx);
    paint
      ..shader = null
      ..style = PaintingStyle.stroke
      ..strokeWidth = .8
      ..strokeCap = StrokeCap.round
      ..color = const Color(0x66ffffff);
    canvas.drawArc(glass, direction - .43, .73, false, paint);
  }

  @override
  bool shouldRepaint(_PortraitCurvature oldDelegate) =>
      oldDelegate.lightFrom != lightFrom;
}

class _PortraitHalo extends CustomPainter {
  const _PortraitHalo({
    required this.dark,
    required this.focused,
    required this.isOwner,
    required this.depth,
    required this.lightFrom,
  });

  final bool dark;
  final bool focused;
  final bool isOwner;
  final double depth;
  final Offset lightFrom;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    if (radius <= 2) return;

    final ice = dark ? const Color(0xffb8eeff) : const Color(0xff26558a);
    final violet = dark ? const Color(0xffb09bff) : const Color(0xff594297);
    final warm = dark ? const Color(0xffffdaa4) : const Color(0xff995b2b);
    final accent = isOwner ? warm : ice;
    final emphasized = isOwner || focused;
    final aura = Rect.fromCircle(
      center: center,
      radius: radius + (emphasized ? 18 : 8),
    );
    final halo = Paint()
      ..shader = RadialGradient(
        colors: [
          accent.withAlpha(dark ? 82 : 64),
          (isOwner ? warm : violet).withAlpha(emphasized ? 58 : 32),
          violet.withAlpha(0),
        ],
        stops: const [0, .68, 1],
      ).createShader(aura);
    canvas.drawOval(aura, halo);

    final shellDepth = isOwner ? 7.5 : 3.1 + depth * 3.1;
    final lowerShell = Rect.fromCircle(
      center: center + Offset(-lightFrom.dx * shellDepth, shellDepth * .78),
      radius: radius - .85,
    );
    final shadow = lowerShell.inflate(4.5);
    canvas.drawOval(
      shadow,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color(0xff030515).withAlpha(dark ? 160 : 80),
            const Color(0xff030515).withAlpha(0),
          ],
          stops: const [.53, 1],
        ).createShader(shadow),
    );
    canvas.drawOval(
      lowerShell,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            (isOwner ? warm : ice).withAlpha(dark ? 215 : 190),
            dark ? const Color(0xff151e45) : const Color(0xffb9c5e6),
            dark ? const Color(0xff070c22) : const Color(0xff526696),
            violet.withAlpha(dark ? 176 : 166),
          ],
          stops: const [0, .34, .72, 1],
        ).createShader(lowerShell),
    );
    // Opaque housing keeps the shifted shell from leaking through the face.
    canvas.drawCircle(
        center, radius - 1, Paint()..color = const Color(0xff0a1025));

    final rim = Rect.fromCircle(center: center, radius: radius - 1.25);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = emphasized ? 1.7 : 1.15
      ..strokeCap = StrokeCap.round
      ..shader = SweepGradient(
        transform: const GradientRotation(-math.pi / 4),
        colors: [
          accent.withAlpha(emphasized ? 250 : 168),
          violet.withAlpha(emphasized ? 168 : 96),
          ice.withAlpha(emphasized ? 210 : 110),
          accent.withAlpha(emphasized ? 250 : 168),
        ],
        stops: const [0, .38, .72, 1],
      ).createShader(rim);
    canvas.drawOval(rim, paint);

    // Two thin glints evoke a lit limb without crossing into the portrait.
    paint
      ..shader = null
      ..color = accent.withAlpha(emphasized ? 245 : 190)
      ..strokeWidth = emphasized ? 1.5 : .85;
    final glint = math.atan2(lightFrom.dy, lightFrom.dx);
    canvas.drawArc(rim, glint - .48, .96, false, paint);
    if (emphasized) {
      final outer = rim.inflate(isOwner ? 5 : 4.5);
      paint
        ..strokeWidth = 1
        ..color = accent.withAlpha(isOwner ? 145 : 112);
      canvas.drawArc(outer, -2.80, 1.40, false, paint);
      canvas.drawArc(outer, .35, .95, false, paint);
    }
  }

  @override
  bool shouldRepaint(_PortraitHalo oldDelegate) =>
      oldDelegate.dark != dark ||
      oldDelegate.focused != focused ||
      oldDelegate.isOwner != isOwner ||
      oldDelegate.depth != depth ||
      oldDelegate.lightFrom != lightFrom;
}
