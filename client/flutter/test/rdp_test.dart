import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/widgets/rdp_page.dart';
import 'package:flutter_hbb/common/widgets/rdp_view.dart';
import 'package:flutter_hbb/models/rdp_keys.dart';
import 'package:flutter_hbb/models/rdp_model.dart';
import 'package:flutter_test/flutter_test.dart';

/// Notes what would go to the remote computer.
class _Session extends RdpSession {
  final sent = <List<Object>>[];
  int started = 0;
  final sizes = <int>[];
  _Session() : super(RdpDevice(key: 'k', host: 'pc'), '');

  /// Whatever the state is.
  bool live = false;
  @override
  void input(List<List<Object>> events) =>
      live ? super.input(events) : sent.addAll(events);
  @override
  void send(List<List<Object>> events) => sent.addAll(events);
  @override
  void start() {
    started++;
    super.start();
  }

  @override
  void sendSize(int width, int height, int scale) => sizes.add(width);
  @override
  void release() => sent.add(['release']);
  @override
  void locks({bool scroll = false, bool num = false, bool caps = false}) {}
  @override
  void grab(bool on) {}
}

void main() {
  test('keys have the numbers of a PC keyboard', () {
    for (final (key, code) in [
      (PhysicalKeyboardKey.keyA, 0x1e),
      (PhysicalKeyboardKey.keyQ, 0x10),
      (PhysicalKeyboardKey.digit0, 0x0b),
      (PhysicalKeyboardKey.tab, 0x0f),
      (PhysicalKeyboardKey.altLeft, 0x38),
      (PhysicalKeyboardKey.altRight, 0xe038),
      (PhysicalKeyboardKey.metaLeft, 0xe05b),
      (PhysicalKeyboardKey.controlRight, 0xe01d),
      (PhysicalKeyboardKey.arrowUp, 0xe048),
      (PhysicalKeyboardKey.numpad8, 0x48),
      (PhysicalKeyboardKey.numpadEnter, 0xe01c),
      (PhysicalKeyboardKey.delete, 0xe053),
      (PhysicalKeyboardKey.intlBackslash, 0x56),
      (PhysicalKeyboardKey.f12, 0x58),
    ]) {
      expect(rdpScancode(key), code, reason: key.debugName);
    }
    expect(rdpScancode(PhysicalKeyboardKey.audioVolumeUp), isNull);
  });

  test('typing on the screen becomes letters and keys', () {
    expect(rdpTyped('11', '11ş'), [
      ['u', 'ş']
    ]);
    expect(rdpTyped('11', '1'), [
      ['k', rdpBackspace, true],
      ['k', rdpBackspace, false]
    ]);
    // The keyboard corrects a word.
    expect(rdpTyped('11teh', '11the\n'), [
      for (var i = 0; i < 2; i++) ...[
        ['k', rdpBackspace, true],
        ['k', rdpBackspace, false]
      ],
      ['u', 'he'],
      ['k', rdpEnter, true],
      ['k', rdpEnter, false]
    ]);
    expect(rdpTyped('11', '11'), isEmpty);
    expect(rdpPress('C'), [
      ['k', 0x2e, true],
      ['k', 0x2e, false]
    ]);
    expect(rdpPress('ş'), [
      ['u', 'ş']
    ]);
  });

  test('a saved computer comes back, and a broken list is empty', () {
    final d = RdpDevice(
        key: 'a',
        host: 'pc-042',
        user: r'FIRMA\ali',
        secret: 'x',
        files: false,
        speaker: 'there',
        microphone: 'here',
        layout: 0x1041f);
    final again = readRdpDevices(jsonEncode([d])).single;
    expect(again.toJson(), d.toJson());
    expect((again.title, again.files, again.text), ('pc-042', false, true));
    // Not one of the places.
    final other = readRdpDevices(
            '[{"key":"a","host":"b","speaker":"headset|x","microphone":1}]')
        .single;
    expect((other.speaker, other.microphone), ('here', 'off'));
    for (final bad in [
      '',
      'x',
      '{}',
      '[1]',
      '[{"key":"a"}]',
      '[{"host":5,"key":"a"}]'
    ]) {
      expect(readRdpDevices(bad), isEmpty, reason: bad);
    }
    expect((defaultRdpLayout('tr_TR'), defaultRdpLayout('en_US')),
        (0x041f, 0x0409));
  });

  test('saved computers are found and sorted', () {
    final all = [
      RdpDevice(key: '1', name: 'Work', host: 'pc-9', user: 'zoe'),
      RdpDevice(key: '2', host: 'archive', user: 'Bob'),
      RdpDevice(key: '3', name: 'home', host: 'pc-10', user: 'ann'),
    ];
    String keys(String search, String sort) =>
        shownRdp(all, search, sort).map((d) => d.key).join();
    expect([for (final s in rdpSorts) keys('', s)], ['123', '231', '231', '321']);
    expect((keys('PC-', 'Default'), keys(' bob ', 'Name'), keys('x', 'Name')),
        ('13', '2', ''));
  });

  test('the size fits the screen and stays quick', () {
    final tablet = rdpScreen(const Size(1400, 876), 2);
    expect((tablet.width, tablet.height), (2560, 1602));
    expect(tablet.scale, 175);
    final pc = rdpScreen(const Size(1280, 720), 1);
    expect((pc.width, pc.height, pc.scale), (1280, 720, 100));
    // A bigger choice gives more room, and the size of the text can be chosen, too.
    double room(int h) {
      final r = rdpScreen(const Size(1400, 876), 2, h);
      return r.width * 100 / r.scale;
    }

    expect([for (final h in RdpDevice.screens.skip(1)) room(h)],
        [1920, 1920, 2048, 2048, 2560]);
    final laptop = rdpScreen(const Size(1400, 876), 2, 1200, 150);
    expect((laptop.width, laptop.height, laptop.scale), (1920, 1200, 150));
  });

  test('a place in the window is a place in the picture', () {
    const window = Size(1000, 500), picture = Size(800, 800);
    final place = rdpPlace(window, picture);
    expect(place, const Rect.fromLTWH(250, 0, 500, 500));
    expect(rdpPoint(const Offset(500, 250), place, picture), (400, 400));
    expect(rdpPoint(Offset.zero, place, picture), (0, 0));
    expect(rdpPoint(const Offset(999, 499.9), place, picture), (799, 799));
    expect(rdpPoint(const Offset(5, 5), Rect.zero, Size.zero), (0, 0));
  });

  test('every reason has a text', () {
    expect(rdpWhy('wrong-password'), 'rdp-wrong-password');
    expect(rdpWhy('something else'), 'rdp-failed');
  });

  testWidgets('a broken way is tried again, a refusal is not', (tester) async {
    void closed(_Session s, String why) => s.onNews({'e': 'closed', 'why': why});
    // It never ran: nothing to go back to.
    var s = _Session()..open(width: 800, height: 600, scale: 100);
    closed(s, 'unreachable');
    expect((s.state, s.started), (RdpState.closed, 1));

    s.onNews({'e': 'connected'});
    closed(s, 'lost');
    expect(s.state, RdpState.again);
    var n = 1;
    for (; s.state == RdpState.again && n < 50; n++) {
      await tester.pump(const Duration(seconds: 12));
      closed(s, 'lost');
    }
    expect((s.state, s.started, s.why), (RdpState.closed, 11, 'lost'));

    for (final why in ['ended', 'wrong-password', 'denied', 'failed']) {
      s = _Session()
        ..open(width: 800, height: 600, scale: 100)
        ..onNews({'e': 'connected'});
      closed(s, why);
      await tester.pump(const Duration(seconds: 12));
      expect((s.state, s.started), (RdpState.closed, 1), reason: why);
    }
  });

  test('a session behind the menu still keeps the remote computer awake', () {
    final s = _Session()..live = true;
    s.onNews({'e': 'connected'});
    s.away = true;
    s.sent.clear();
    s.stayAwake(DateTime.now().add(const Duration(seconds: 90)));
    expect(s.sent.where((e) => e[0] == 'm').length, 2);
    s.dispose();
  });

  test('a quiet session keeps the remote computer awake', () {
    final s = _Session()..live = true;
    DateTime after(int seconds) => DateTime.now().add(Duration(seconds: seconds));
    s.stayAwake(after(90));
    expect(s.sent, isEmpty, reason: 'nothing is open yet');
    s.onNews({'e': 'connected'});
    s.input([
      ['m', 300, 200]
    ]);
    s.sent.clear();
    s.stayAwake(after(30));
    expect(s.sent, isEmpty, reason: 'somebody works there');
    s.stayAwake(after(90));
    expect(s.sent, [
      ['m', 299, 200],
      ['m', 300, 200]
    ]);
    s.sent.clear();
    s.device.awake = false;
    s.stayAwake(after(90));
    expect(s.sent, isEmpty);
    expect(RdpDevice.fromJson({'key': 'a', 'host': 'b'})!.awake, isTrue);
    expect(RdpDevice.fromJson({'key': 'a', 'host': 'b', 'awake': false})!.awake,
        isFalse);
    s.dispose();
  });

  test('the size is asked for only when it is another one', () {
    final s = _Session()..open(width: 800, height: 600, scale: 100);
    s.onNews({'e': 'connected'});
    s.resize(800, 600, 100);
    expect(s.sizes, isEmpty);
    s.resize(900, 600, 100);
    s.resize(900, 600, 100);
    expect(s.sizes, [900]);
    // It changed while the way was broken.
    s.onNews({'e': 'again'});
    s.resize(1000, 600, 100);
    expect(s.sizes, [900]);
    s.onNews({'e': 'connected'});
    expect(s.sizes, [900, 1000]);
  });

  group('the picture', () {
    late _Session s;
    late FocusNode focus;

    Future<void> show(WidgetTester tester) async {
      s = _Session();
      focus = FocusNode();
      await tester
          .pumpWidget(MaterialApp(home: RdpView(session: s, focus: focus)));
      focus.requestFocus();
      await tester.pump();
      s.sent.clear();
    }

    List<Object?> buttons() =>
        [for (final e in s.sent) if (e[0] == 'b') '${e[1]} ${e[2]}'];

    testWidgets('a tap clicks and holding still is the right button',
        (tester) async {
      await show(tester);
      await tester.tap(find.byType(RdpView));
      expect(buttons(), ['0 true', '0 false']);
      s.sent.clear();
      final f = await tester.startGesture(const Offset(100, 100));
      await tester.pump(const Duration(seconds: 1));
      await f.up();
      expect(buttons(), ['2 true', '2 false']);
    });

    testWidgets('a finger drags and two fingers scroll', (tester) async {
      await show(tester);
      final f = await tester.startGesture(const Offset(100, 100));
      await f.moveBy(const Offset(40, 0));
      expect(buttons(), ['0 true']);
      await f.up();
      expect(buttons(), ['0 true', '0 false']);
      s.sent.clear();
      final a = await tester.startGesture(const Offset(100, 100), pointer: 7);
      final b = await tester.startGesture(const Offset(200, 100), pointer: 8);
      for (final x in [a, b]) {
        await x.moveBy(const Offset(0, 44));
      }
      await a.up();
      await b.up();
      expect(buttons(), isEmpty);
      final way = [for (final e in s.sent) if (e[0] == 'w') e[1] as int];
      expect(way.fold(0, (x, y) => x + y), 240);
      expect(way.every((w) => w.abs() == 120), isTrue);
    });

    testWidgets('mouse mode moves cursor relatively and clicks at cursor',
        (tester) async {
      s = _Session();
      focus = FocusNode();
      final last = ValueNotifier<(int, int)?>((100, 100));
      await tester.pumpWidget(MaterialApp(
        home: RdpView(
          session: s,
          focus: focus,
          last: last,
          touchMode: false,
        ),
      ));
      focus.requestFocus();
      await tester.pump();
      s.sent.clear();

      // 1-finger drag moves cursor without pressing left button.
      final drag = await tester.startGesture(const Offset(50, 50));
      await drag.moveBy(const Offset(40, 20));
      await drag.up();
      expect(buttons(), isEmpty);
      expect(last.value!.$1, greaterThan(100));
      expect(last.value!.$2, greaterThan(100));
      final cursorAfterMove = last.value!;

      // Quick tap left-clicks at the current cursor (does not jump).
      s.sent.clear();
      await tester.tapAt(const Offset(10, 10));
      expect(buttons(), ['0 true', '0 false']);
      expect(last.value, cursorAfterMove);

      // Two-finger tap right-clicks at the current cursor.
      s.sent.clear();
      final f1 = await tester.startGesture(const Offset(20, 20), pointer: 21);
      final f2 = await tester.startGesture(const Offset(60, 20), pointer: 22);
      await f1.up();
      await f2.up();
      expect(buttons(), ['2 true', '2 false']);
      expect(last.value, cursorAfterMove);
    });

    testWidgets('keepKeyboardFocus prevents stealing focus from soft keyboard',
        (tester) async {
      s = _Session();
      focus = FocusNode();
      final typing = FocusNode();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Stack(children: [
            RdpView(session: s, focus: focus, keepKeyboardFocus: true),
            SizedBox(
              width: 1,
              height: 1,
              child: TextField(
                focusNode: typing,
                onTapOutside: (_) {},
              ),
            ),
          ]),
        ),
      ));
      typing.requestFocus();
      await tester.pump();
      expect(typing.hasFocus, isTrue);

      await tester.tapAt(const Offset(150, 150));
      await tester.pump();
      expect(typing.hasFocus, isTrue);
      expect(focus.hasFocus, isFalse);
      expect(buttons(), ['0 true', '0 false']);
    });

    testWidgets('Alt+Tab goes there, and nothing stays pressed', (tester) async {
      await show(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      expect(s.sent, [
        ['k', rdpAlt, true],
        ['k', rdpTab, true],
        ['k', rdpTab, false]
      ]);
      s.sent.clear();
      focus.unfocus();
      await tester.pump();
      expect(s.sent, [
        ['release']
      ]);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    });
  });
}
