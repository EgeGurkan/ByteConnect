import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/widgets/gestures.dart';
import 'package:flutter_hbb/mobile/widgets/screen_turn.dart';
import 'package:flutter_hbb/mobile/widgets/session_mouse.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('mouse', () {
    late List<int> scrolled;
    late List<String> pressed;
    late int below;

    Future<void> show(WidgetTester tester) async {
      scrolled = [];
      pressed = [];
      below = 0;
      await tester.pumpWidget(MaterialApp(
        home: Stack(children: [
          Positioned.fill(
              child: Listener(
                  onPointerDown: (_) => below++,
                  child: Container(color: Colors.black))),
          Positioned(
            left: 100,
            top: 100,
            child: SessionMouse(
              labels: const ['L', 'M', 'R'],
              onScroll: scrolled.add,
              onButton: (b, down) => pressed.add('${b.name} $down'),
            ),
          ),
        ]),
      ));
    }

    int sum() => scrolled.fold(0, (a, b) => a + b);

    testWidgets('the strip scrolls with the finger, also outside of it',
        (tester) async {
      await show(tester);
      final strip = find.byKey(const ValueKey('session-mouse-strip'));
      final f = await tester.startGesture(tester.getCenter(strip));
      for (var i = 0; i < 60; i++) {
        await f.moveBy(const Offset(0, 4));
      }
      expect(sum(), -20);
      for (var i = 0; i < 60; i++) {
        await f.moveBy(const Offset(0, -4));
      }
      expect(sum(), 0);
      await f.up();
      expect(below, 0);
      expect(pressed, isEmpty);
    });

    testWidgets('tapping the top or bottom of the scroll strip scrolls one notch',
        (tester) async {
      await show(tester);
      final strip = find.byKey(const ValueKey('session-mouse-strip'));
      final rect = tester.getRect(strip);
      await tester.tapAt(Offset(rect.center.dx, rect.top + 16));
      await tester.tapAt(Offset(rect.center.dx, rect.bottom - 16));
      expect(scrolled, [1, -1]);
      expect(below, 0);
    });

    testWidgets('the buttons go down and up', (tester) async {
      await show(tester);
      for (final l in ['L', 'M', 'R']) {
        await tester.tap(find.text(l));
      }
      expect(pressed, [
        'left true',
        'left false',
        'wheel true',
        'wheel false',
        'right true',
        'right false'
      ]);
      expect(below, 0);
    });

    testWidgets('a button is let go when the mouse is closed', (tester) async {
      await show(tester);
      await tester.startGesture(tester.getCenter(find.text('L')));
      expect(pressed, ['left true']);
      await tester.pumpWidget(const SizedBox());
      expect(pressed, ['left true', 'left false']);
    });
  });

  testWidgets('the screen turns, stays and is given back', (tester) async {
    final asked = <List<dynamic>>[];
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') {
        asked.add(call.arguments as List);
      }
      return null;
    });
    const android = MethodChannel('mChannel');
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(android, (_) async => 'native');
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(android, null));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ScreenTurnButtons(
                turnLabel: 'turn',
                lockLabel: 'lock',
                unlockLabel: 'unlock',
                onRefused: () => fail('refused')))));
    // The window of the test lies on its side.
    await tester.tap(find.text('turn'));
    await tester.pump();
    expect(asked.last, ['DeviceOrientation.portraitUp']);
    await tester.tap(find.text('turn'));
    await tester.pump();
    expect(asked.last, [
      'DeviceOrientation.landscapeLeft',
      'DeviceOrientation.landscapeRight'
    ]);
    await tester.tap(find.text('unlock'));
    await tester.pump();
    expect(asked.last, isEmpty);
    expect(ScreenTurn.locked.value, isNull);
    await tester.tap(find.text('lock'));
    await tester.pump();
    expect(ScreenTurn.locked.value, Orientation.landscape);
    await ScreenTurn.lock(null);
  });

  testWidgets('a tablet turns by its own setting, once allowed',
      (tester) async {
    final native = <Object?>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') {
        native.add(call.arguments);
      }
      return null;
    });
    var allowed = false;
    final asked = <Object?>[];
    const android = MethodChannel('mChannel');
    messenger.setMockMethodCallHandler(android, (call) async {
      asked.add(call.arguments);
      return allowed || call.arguments == null ? 'ok' : 'permission';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(android, null));
    var refused = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ScreenTurnButtons(
                turnLabel: 'turn',
                lockLabel: 'lock',
                unlockLabel: 'unlock',
                onRefused: () => refused++))));
    await tester.tap(find.text('turn'));
    await tester.pump();
    expect(refused, 1);
    expect(ScreenTurn.locked.value, isNull);
    allowed = true;
    await tester.tap(find.text('turn'));
    await tester.pump();
    expect(ScreenTurn.locked.value, Orientation.portrait);
    expect(native, isEmpty);
    await tester.tap(find.text('unlock'));
    await tester.pump();
    expect(ScreenTurn.locked.value, isNull);
    expect(asked, ['portrait', 'portrait', null]);
    expect(refused, 1);
  });

  // People never put three fingers down at the same moment.
  for (final gap in [0, 60, 120]) {
    testWidgets('three fingers scroll, $gap ms apart', (tester) async {
      var way = 0.0;
      await tester.pumpWidget(MaterialApp(
        home: RawGestureDetector(gestures: {
          DoubleFinerTapGestureRecognizer: GestureRecognizerFactoryWithHandlers<
                  DoubleFinerTapGestureRecognizer>(
              () => DoubleFinerTapGestureRecognizer(),
              (r) => r.onDoubleFinerTap = (_) {}),
          CustomTouchGestureRecognizer: GestureRecognizerFactoryWithHandlers<
                  CustomTouchGestureRecognizer>(
              () => CustomTouchGestureRecognizer(),
              (r) => r
                ..onOneFingerPanStart = ((_) {})
                ..onOneFingerPanUpdate = ((_) {})
                ..onThreeFingerVerticalDragUpdate = ((d) => way += d.delta.dy)),
        }, child: Container(color: Colors.black)),
      ));
      final fingers = <TestGesture>[];
      for (var i = 0; i < 3; i++) {
        fingers.add(await tester.startGesture(Offset(200.0 + i * 100, 400),
            pointer: i + 1));
        await tester.pump(Duration(milliseconds: gap));
      }
      for (var n = 0; n < 40; n++) {
        for (final f in fingers) {
          await f.moveBy(const Offset(0, -6));
        }
        await tester.pump(const Duration(milliseconds: 8));
      }
      for (final f in fingers) {
        await f.up();
      }
      await tester.pump(const Duration(milliseconds: 700));
      expect(way, lessThan(-150));
    });
  }
}
