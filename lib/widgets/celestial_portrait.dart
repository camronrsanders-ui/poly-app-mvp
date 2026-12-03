import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The portrait stays in natural color. Light lives on the rim, not on
/// the face. The only emphases are the viewer's anchor and current focus.
class CelestialPortrait extends StatelessWidget {
  const CelestialPortrait({
    super.key,
    required this.diameter,
    required this.child,
    this.focused = false,
    this.isOwner = false,
  });

  final double diameter;
  final Widget child;
  final bool focused;
  final bool isOwner;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return SizedBox.square(
      dimension: diameter,
      child: CustomPaint(
        painter: _PortraitHalo(dark: dark, focused: focused, isOwner: isOwner),
        child: Padding(
          padding: EdgeInsets.all(isOwner ? 4 : 2.5),
          child: ClipOval(
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: const Color(0xff0b1026).withAlpha(dark ? 210 : 120),
                ),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

class _PortraitHalo extends CustomPainter {
  const _PortraitHalo({
    required this.dark,
    required this.focused,
    required this.isOwner,
  });

  final bool dark;
  final bool focused;
  final bool isOwner;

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
    canvas.drawArc(rim, -2.45, .96, false, paint);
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
      oldDelegate.isOwner != isOwner;
}
