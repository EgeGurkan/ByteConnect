import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/mobile/widgets/pc_keyboard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<String> sent;
  late PcKeyboardLogic logic;

  setUp(() {
    sent = [];
    logic = PcKeyboardLogic(
        send: (name, ctrl, alt, shift, win) => sent.add([
              if (ctrl) 'ctrl',
              if (alt) 'alt',
              if (shift) 'shift',
              if (win) 'win',
              name
            ].join('+')),
        changed: () {});
  });

  void tap(PcMod m, {bool long = false}) {
    logic.modDown(m);
    logic.modUp(m, long: long);
  }

  const a = PcKey.char('a', 'A');
  const e = PcKey.char('e', 'E', '€');
  const one = PcKey.char('1', '!', '>');
  const dotted = PcKey.char('i', 'İ');
  const del = PcKey.named('Del', 'VK_DELETE');
  const caps = PcKey.named('Caps', capsName);

  test('Shift counts for one key, twice locks it, a third tap ends it', () {
    logic.press(a);
    tap(PcMod.shift);
    logic.press(a);
    logic.press(a);
    tap(PcMod.shift);
    tap(PcMod.shift);
    logic.press(a);
    logic.press(one);
    tap(PcMod.shift);
    logic.press(one);
    expect(sent, ['a', 'A', 'a', 'A', '!', '1']);
  });

  test('Caps Lock is for letters only and Shift turns it around', () {
    logic.press(caps);
    logic.press(dotted);
    logic.press(one);
    tap(PcMod.shift);
    logic.press(a);
    logic.press(caps);
    logic.press(dotted);
    expect(sent, ['İ', '1', 'a', 'i']);
  });

  test('AltGr gives the third character', () {
    tap(PcMod.altGr);
    logic.press(e);
    logic.press(e);
    expect(sent, ['€', 'e']);
  });

  test('a shortcut goes by the key and keeps every modifier', () {
    tap(PcMod.ctrl);
    tap(PcMod.shift);
    logic.press(e);
    tap(PcMod.ctrl);
    tap(PcMod.alt);
    logic.press(del);
    logic.press(del);
    expect(sent, ['ctrl+shift+VK_E', 'ctrl+alt+VK_DELETE', 'VK_DELETE']);
  });

  test('Win alone opens the menu, held or rested on it waits for a key', () {
    tap(PcMod.win);
    logic.modDown(PcMod.win);
    logic.press(e);
    logic.modUp(PcMod.win);
    tap(PcMod.win, long: true);
    logic.press(e);
    tap(PcMod.win, long: true);
    tap(PcMod.win);
    logic.press(e);
    expect(sent, ['Meta', 'win+VK_E', 'win+VK_E', 'e']);
  });

  test('a modifier held with another finger ends with that finger', () {
    logic.modDown(PcMod.ctrl);
    logic.press(a);
    logic.press(e);
    logic.modUp(PcMod.ctrl);
    logic.press(a);
    expect(sent, ['ctrl+VK_A', 'ctrl+VK_E', 'a']);
  });

  test('rows are even and hold every key of a PC', () {
    for (final turkish in [true, false]) {
      for (final wide in [true, false]) {
        final rows = PcKeyboardLayout.rows(turkish: turkish, wide: wide);
        // The four rows of letters and the bottom row line up.
        for (final r in rows.skip(wide ? 1 : 2)) {
          expect(r.fold<double>(0, (s, k) => s + k.width), 15,
              reason: '${r.map((k) => k.label + (k.base ?? '')).toList()}');
        }
        final all = [
          ...rows.expand((r) => r),
          if (wide) ...PcKeyboardLayout.navigationBlock.expand((r) => r)
        ];
        final names = all.map((k) => k.name).toSet();
        for (final n in [
          'VK_INSERT', 'VK_DELETE', 'VK_BACK', 'VK_HOME', 'VK_END', //
          'VK_PRIOR', 'VK_NEXT', 'VK_SNAPSHOT', 'VK_TAB', 'VK_ESCAPE',
          'VK_RETURN', 'VK_SPACE', 'VK_LEFT', 'VK_RIGHT', 'VK_UP', 'VK_DOWN',
          'Apps', 'VK_PAUSE', 'VK_SCROLL', capsName,
          for (var i = 1; i <= 12; i++) 'VK_F$i'
        ]) {
          expect(names, contains(n));
        }
        expect(all.map((k) => k.mod).toSet(), containsAll(PcMod.values));
        final chars = all.map((k) => k.base).toSet();
        for (final c in 'abcdefghijklmnopqrstuvwxyz0123456789'.split('')) {
          expect(chars, contains(c));
        }
        if (turkish) {
          for (final c in 'çğıöşü'.split('')) {
            expect(chars, contains(c));
          }
        }
      }
    }
  });

  test('the picture keeps room on every screen', () {
    for (final s in const [
      Size(360, 640),
      Size(411, 914),
      Size(914, 411),
      Size(1280, 800),
      Size(800, 1280)
    ]) {
      expect(PcKeyboard.heightFor(s), lessThanOrEqualTo(s.height * 0.68));
    }
  });
}
