import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/widgets/shooting_star_flight.dart';

const _boundary = ValueKey('capture-flight');

Widget _host({bool reduced = false}) => MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
        child: child!,
      ),
      home: const Scaffold(
        body: Center(
          child: RepaintBoundary(
            key: _boundary,
            child: SizedBox(width: 320, child: ShootingStarFlight()),
          ),
        ),
      ),
    );

Finder _painter() => find.byWidgetPredicate(
      (widget) =>
          widget is CustomPaint &&
          widget.painter.runtimeType.toString() == '_ShootingStarPainter',
    );

double _progress(WidgetTester tester) {
  final painter = tester.widget<CustomPaint>(_painter()).painter as dynamic;
  return painter.progress as double;
}

Future<ByteData> _pixels(WidgetTester tester) async {
  final boundary =
      tester.renderObject<RenderRepaintBoundary>(find.byKey(_boundary));
  final frame = await boundary.toImage();
  try {
    return (await frame.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  } finally {
    frame.dispose();
  }
}

int _lightAt(ByteData pixels, int x, int y) {
  final p = (y * 320 + x) * 4;
  return pixels.getUint8(p) + pixels.getUint8(p + 1) + pixels.getUint8(p + 2);
}

void main() {
  testWidgets('arrival lights one local area and settles without replay',
      (tester) async {
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle(const Duration(milliseconds: 16),
        EnginePhase.sendSemanticsUpdate, const Duration(seconds: 3));
    // First allow the galaxy asset to finish decoding; remount just the
    // animation so stable background pixels can be compared exactly.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_host());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 550));
    final before = (await tester.runAsync(() => _pixels(tester)))!;
    await tester.pump(const Duration(milliseconds: 272)); // 42 ms after impact
    final impact = (await tester.runAsync(() => _pixels(tester)))!;
    await tester.pump(const Duration(milliseconds: 650));
    final settled = (await tester.runAsync(() => _pixels(tester)))!;
    expect(
        _lightAt(impact, 174, 82), greaterThan(_lightAt(before, 174, 82) + 70));
    expect(_lightAt(impact, 174, 82),
        greaterThan(_lightAt(settled, 174, 82) + 70));
    expect(_lightAt(impact, 4, 4), _lightAt(settled, 4, 4));
    expect(_progress(tester), 1);
    await tester.pump(const Duration(seconds: 1));
    expect(_progress(tester), 1);
  });

  testWidgets('Reduce Motion interrupts the burst and does not replay',
      (tester) async {
    await tester.pumpWidget(_host());
    await tester.pump(const Duration(milliseconds: 820));
    expect(_progress(tester), greaterThan(.5));
    await tester.pumpWidget(_host(reduced: true));
    expect(find.byKey(const ValueKey('shooting-star-static-badge')), findsOne);
    expect(_painter(), findsNothing);
    await tester.pumpWidget(_host());
    expect(_progress(tester), 1);
  });

  testWidgets('backgrounding settles the arrival before returning',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(_host());
    await tester.pump(const Duration(milliseconds: 500));
    expect(_progress(tester), greaterThan(0));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(_progress(tester), 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 800));
    expect(_progress(tester), 1);
  });
}
