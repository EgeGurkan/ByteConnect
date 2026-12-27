import 'package:flutter_hbb/models/rdp_model.dart';
import 'package:flutter_hbb/common/widgets/rdp_page.dart';
import 'package:flutter_hbb/models/session_speed.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the menu shows what the other screen can do', () {
    expect(fpsChoices(60), [15, 30, 60]);
    expect(fpsChoices(59), [15, 30, 60]);
    expect(fpsChoices(144), [15, 30, 60, 120]);
    expect(fpsChoices(240), [15, 30, 60, 120, 240]);
    // An older version says nothing and refuses more than 120.
    expect(fpsChoices(0), [15, 30, 60, 120]);
    expect(fpsChoices(24), [15, 30]);
  });

  test('automatic is the speed of the other screen, and 30 without an answer', () {
    expect(automaticFps(60, 120), 60);
    expect(automaticFps(144, 60), 60);
    expect(automaticFps(144, 0), 144);
    expect(automaticFps(0, 120), 30);
    expect(automaticFps(24, 60), 30);
    expect(automaticFps(360, 0), 240);
  });

  test('a choice counts as long as the screen has it', () {
    expect(wantedFps('15', 60, 60), 15);
    expect(wantedFps('240', 60, 60), 60);
    expect(wantedFps('', 60, 60), 60);
    expect(wantedFps(null, 0, 60), 30);
    expect(wantedFps('120', 0, 60), 120);
  });

  test('sizes have their names', () {
    expect(sizeName(1920, 1080), '1080p (1920x1080)');
    expect(sizeName(2560, 1440), '2K (2560x1440)');
    expect(sizeName(3840, 2160), '4K (3840x2160)');
    expect(sizeName(1366, 768), '1366x768');
  });

  test('a slow connection is noticed, a far or a shaky one is not', () {
    int? after(Iterable<int> delays) {
      final s = SlowLink();
      var n = 0;
      for (final d in delays) {
        n++;
        if (s.add(d)) return n;
      }
      return null;
    }

    expect(after([20, 25, 300, 320, 400, 380]), 6);
    expect(after(List.filled(60, 280)), isNull);
    expect(after([for (var i = 0; i < 60; i++) i % 3 == 0 ? 300 : 20]), isNull);
    expect(after(List.filled(10, 900)), 4);
    expect(after([10, 2000, 10, 10]), isNull);
    expect(after([10, 2000, 2100]), 3);
    expect(after([]), isNull);
  });

  test('answers that do not come at all are a slow connection too', () {
    final s = SlowLink();
    // Nothing yet to compare with.
    expect([for (var i = 0; i < 9; i++) s.tick()], everyElement(isFalse));
    s.add(10);
    expect([for (var i = 0; i < 7; i++) s.tick()],
        [false, false, false, false, false, false, true]);
    s.reset();
    for (var i = 0; i < 30; i++) {
      expect(s.add(10) || s.tick(), isFalse);
    }
  });

  test('an RDP session has the size that was chosen', () {
    const window = Size(1400, 876);
    expect(rdpScreen(window, 2, 0).width, 2560);
    final hd = rdpScreen(window, 2, 1080);
    expect((hd.width, hd.height, hd.scale), (1920, 1080, 125));
    final uhd = rdpScreen(window, 2, 2160);
    expect((uhd.width, uhd.height, uhd.scale), (3840, 2160, 250));
    final d = RdpDevice.fromJson(
        {'key': 'a', 'host': 'b', 'screen': 1440, 'plain': true, 'used': 5})!;
    expect((d.screen, d.plain, d.used), (1440, true, 5));
    expect(RdpDevice.fromJson({'key': 'a', 'host': 'b', 'screen': 7})!.screen, 0);
  });
}
