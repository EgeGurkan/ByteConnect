import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

/// The recognizers of the remote picture, in the order of the session page.
Map<Type, GestureRecognizerFactory> gestures(List<String> log) => {
      TapGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
              () => TapGestureRecognizer(),
              (r) => r
                ..onTapDown = ((_) => log.add('down'))
                ..onTapUp = ((_) => log.add('up'))
                ..onTap = (() => log.add('tap'))),
      DoubleTapGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<DoubleTapGestureRecognizer>(
              () => DoubleTapGestureRecognizer(),
              (r) => r
                ..onDoubleTapDown = ((_) {})
                ..onDoubleTap = (() => log.add('double'))),
      LongPressGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
              () => LongPressGestureRecognizer(),
              (r) => r
                ..onLongPressDown = ((_) {})
                ..onLongPress = (() => log.add('long'))
                ..onLongPressUp = (() {})),
      HoldTapMoveGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<HoldTapMoveGestureRecognizer>(
              () => HoldTapMoveGestureRecognizer(),
              (r) => r
                ..onHoldDragStart = ((_) => log.add('hold'))
                ..onHoldDragUpdate = ((_) {})
                ..onHoldDragCancel = (() {})
                ..onHoldDragEnd = ((_) {})),
      DoubleFinerTapGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<DoubleFinerTapGestureRecognizer>(
              () => DoubleFinerTapGestureRecognizer(),
              (r) => r
                ..onDoubleFinerTap = ((_) => log.add('two fingers'))
                ..onDoubleFinerTapDown = ((_) {})),
      CustomTouchGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
              () => CustomTouchGestureRecognizer(),
              (r) => r
                ..onOneFingerPanStart = ((_) => log.add('pan'))
                ..onOneFingerPanUpdate = ((_) {})
                ..onOneFingerPanEnd = ((_) {})
                ..onOneFingerPanCancel = (() {})
                ..onTwoFingerScaleStart = ((_) {})
                ..onTwoFingerScaleUpdate = ((_) {})
                ..onTwoFingerScaleEnd = ((_) {})
                ..onThreeFingerVerticalDragUpdate = ((_) {})),
    };

void main() {
  Future<List<String>> show(WidgetTester tester) async {
    final log = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Stack(children: [
        Positioned.fill(
            child: RawGestureDetector(
                gestures: gestures(log),
                child: Container(color: Colors.black))),
      ]),
    ));
    return log;
  }

  testWidgets('a tap goes down and up again', (tester) async {
    final log = await show(tester);
    await tester.tapAt(const Offset(200, 300));
    await tester.pump(const Duration(milliseconds: 400));
    expect(log, ['down', 'up', 'tap']);
  });

  testWidgets('a finger that moves drags', (tester) async {
    final log = await show(tester);
    await tester.timedDragFrom(const Offset(200, 300), const Offset(0, -150),
        const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 600));
    expect(log, contains('pan'));
  });

  testWidgets('two quick taps are one double tap', (tester) async {
    final log = await show(tester);
    await tester.tapAt(const Offset(200, 300));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(const Offset(200, 300));
    await tester.pump(const Duration(milliseconds: 400));
    expect(log, contains('double'));
    expect(log, isNot(contains('tap')));
  });

  testWidgets('a resting finger is a long press', (tester) async {
    final log = await show(tester);
    await tester.longPressAt(const Offset(200, 300));
    expect(log, contains('long'));
    await tester.pump(const Duration(milliseconds: 400));
  });
}
