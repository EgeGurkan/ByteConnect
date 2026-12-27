import 'package:flutter/services.dart';

/// The number that a key has on a PC keyboard ("scan code"), by its place. With E0 in front for the
/// keys that came later. The remote computer knows its own letters, so the place is all it needs.
int? rdpScancode(PhysicalKeyboardKey key) {
  final usage = key.usbHidUsage;
  return usage >> 16 == 7 ? _codes[usage & 0xffff] : null;
}

const rdpCtrl = 0x1d;
const rdpAlt = 0x38;
const rdpShift = 0x2a;
const rdpWin = 0xe05b;
const rdpTab = 0x0f;
const rdpEsc = 0x01;
const rdpDelete = 0xe053;
const rdpBackspace = 0x0e;
const rdpEnter = 0x1c;

const _codes = <int, int>{
  // a to z
  0x04: 0x1e, 0x05: 0x30, 0x06: 0x2e, 0x07: 0x20, 0x08: 0x12, 0x09: 0x21, 0x0a: 0x22, 0x0b: 0x23, 0x0c: 0x17, 0x0d: 0x24,
  0x0e: 0x25, 0x0f: 0x26, 0x10: 0x32, 0x11: 0x31, 0x12: 0x18, 0x13: 0x19, 0x14: 0x10, 0x15: 0x13, 0x16: 0x1f, 0x17: 0x14,
  0x18: 0x16, 0x19: 0x2f, 0x1a: 0x11, 0x1b: 0x2d, 0x1c: 0x15, 0x1d: 0x2c,
  // 1 to 0
  0x1e: 0x02, 0x1f: 0x03, 0x20: 0x04, 0x21: 0x05, 0x22: 0x06, 0x23: 0x07, 0x24: 0x08, 0x25: 0x09, 0x26: 0x0a, 0x27: 0x0b,
  // Enter, Esc, Backspace, Tab, Space, - = [ ] \ # ; ' ` , . / Caps Lock
  0x28: rdpEnter, 0x29: rdpEsc, 0x2a: rdpBackspace, 0x2b: rdpTab, 0x2c: 0x39, 0x2d: 0x0c, 0x2e: 0x0d, 0x2f: 0x1a, 0x30: 0x1b,
  0x31: 0x2b, 0x32: 0x2b, 0x33: 0x27, 0x34: 0x28, 0x35: 0x29, 0x36: 0x33, 0x37: 0x34, 0x38: 0x35, 0x39: 0x3a,
  // F1 to F12
  0x3a: 0x3b, 0x3b: 0x3c, 0x3c: 0x3d, 0x3d: 0x3e, 0x3e: 0x3f, 0x3f: 0x40, 0x40: 0x41, 0x41: 0x42, 0x42: 0x43, 0x43: 0x44,
  0x44: 0x57, 0x45: 0x58,
  // Print, Scroll Lock, Insert, Home, Page Up, Delete, End, Page Down, arrows
  0x46: 0xe037, 0x47: 0x46, 0x49: 0xe052, 0x4a: 0xe047, 0x4b: 0xe049, 0x4c: rdpDelete, 0x4d: 0xe04f, 0x4e: 0xe051,
  0x4f: 0xe04d, 0x50: 0xe04b, 0x51: 0xe050, 0x52: 0xe048,
  // Num Lock and the keys beside: / * - + Enter 1 to 0 .
  0x53: 0x45, 0x54: 0xe035, 0x55: 0x37, 0x56: 0x4a, 0x57: 0x4e, 0x58: 0xe01c, 0x59: 0x4f, 0x5a: 0x50, 0x5b: 0x51,
  0x5c: 0x4b, 0x5d: 0x4c, 0x5e: 0x4d, 0x5f: 0x47, 0x60: 0x48, 0x61: 0x49, 0x62: 0x52, 0x63: 0x53,
  // The key beside the left Shift, and the menu key
  0x64: 0x56, 0x65: 0xe05d,
  // Ctrl, Shift, Alt, Windows, left and right
  0xe0: rdpCtrl, 0xe1: rdpShift, 0xe2: rdpAlt, 0xe3: rdpWin, 0xe4: 0xe01d, 0xe5: 0x36, 0xe6: 0xe038, 0xe7: 0xe05c,
};

/// Keyboards that are only software send keys without a place. Then the name has to do.
final _named = <LogicalKeyboardKey, int>{
  LogicalKeyboardKey.enter: rdpEnter,
  LogicalKeyboardKey.numpadEnter: rdpEnter,
  LogicalKeyboardKey.backspace: rdpBackspace,
  LogicalKeyboardKey.tab: rdpTab,
  LogicalKeyboardKey.escape: rdpEsc,
  LogicalKeyboardKey.space: 0x39,
  LogicalKeyboardKey.delete: rdpDelete,
  LogicalKeyboardKey.insert: 0xe052,
  LogicalKeyboardKey.home: 0xe047,
  LogicalKeyboardKey.end: 0xe04f,
  LogicalKeyboardKey.pageUp: 0xe049,
  LogicalKeyboardKey.pageDown: 0xe051,
  LogicalKeyboardKey.arrowUp: 0xe048,
  LogicalKeyboardKey.arrowDown: 0xe050,
  LogicalKeyboardKey.arrowLeft: 0xe04b,
  LogicalKeyboardKey.arrowRight: 0xe04d,
  LogicalKeyboardKey.controlLeft: rdpCtrl,
  LogicalKeyboardKey.controlRight: 0xe01d,
  LogicalKeyboardKey.shiftLeft: rdpShift,
  LogicalKeyboardKey.shiftRight: 0x36,
  LogicalKeyboardKey.altLeft: rdpAlt,
  LogicalKeyboardKey.altRight: 0xe038,
  LogicalKeyboardKey.metaLeft: rdpWin,
  LogicalKeyboardKey.metaRight: 0xe05c,
};

int? rdpNamedKey(LogicalKeyboardKey key) => _named[key];

/// A letter as the key that has it on most keyboards, for Ctrl+C and the like.
List<List<Object>> rdpPress(String c) {
  final u = c.isEmpty ? 0 : c.toLowerCase().codeUnitAt(0);
  final int usage;
  if (u >= 0x61 && u <= 0x7a) {
    usage = 0x04 + u - 0x61;
  } else if (u >= 0x31 && u <= 0x39) {
    usage = 0x1e + u - 0x31;
  } else if (u == 0x30) {
    usage = 0x27;
  } else if (u == 0x20) {
    usage = 0x2c;
  } else {
    return [
      ['u', c]
    ];
  }
  return [
    ['k', _codes[usage]!, true],
    ['k', _codes[usage]!, false]
  ];
}

/// What the keyboard on the screen changed in its hidden text, as keys: letters come as letters, because
/// nobody knows where they are on a keyboard.
List<List<Object>> rdpTyped(String before, String after) {
  var same = 0;
  while (same < before.length &&
      same < after.length &&
      before.codeUnitAt(same) == after.codeUnitAt(same)) {
    same++;
  }
  press(int code) => [
        ['k', code, true],
        ['k', code, false]
      ];
  final out = <List<Object>>[];
  for (var i = before.substring(same).runes.length; i > 0; i--) {
    out.addAll(press(rdpBackspace));
  }
  var text = '';
  flush() {
    if (text.isNotEmpty) out.add(['u', text]);
    text = '';
  }

  for (final r in after.substring(same).runes) {
    if (r == 0x0a) {
      flush();
      out.addAll(press(rdpEnter));
    } else {
      text += String.fromCharCode(r);
    }
  }
  flush();
  return out;
}
