import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../common.dart';
import '../../common/widgets/look_switches.dart';
import '../../consts.dart';
import '../../models/platform_model.dart';

enum PcMod { ctrl, alt, shift, win, altGr }

enum ModState { off, once, locked }

/// One key. A key with [base] types a character, one with [name] is a named key of the remote side.
class PcKey {
  final String label;
  final String? base, shifted, third, name;
  final PcMod? mod;
  final double width;
  final IconData? icon;
  final bool repeats;

  const PcKey.char(this.base, this.shifted, [this.third])
      : label = '',
        name = null,
        mod = null,
        width = 1,
        icon = null,
        repeats = true;

  const PcKey.named(this.label, this.name,
      {this.width = 1, this.icon, this.repeats = false})
      : base = null,
        shifted = null,
        third = null,
        mod = null;

  const PcKey.mod(this.label, PcMod this.mod, {this.width = 1})
      : base = null,
        shifted = null,
        third = null,
        name = null,
        icon = null,
        repeats = false;

  bool get isLetter =>
      base != null && RegExp(r'^[a-zçğıiöşü]$').hasMatch(base!);
}

const capsName = 'caps';

/// What a tap on the keyboard sends. Without a widget, so that it can be tested.
class PcKeyboardLogic {
  /// (name, ctrl, alt, shift, win)
  final void Function(String, bool, bool, bool, bool) send;

  /// Tells the session which modifiers count for the mouse.
  final void Function() changed;

  PcKeyboardLogic({required this.send, required this.changed});

  final _states = {for (final m in PcMod.values) m: ModState.off};
  final _held = <PcMod>{};
  final _used = <PcMod>{};
  bool caps = false;

  ModState state(PcMod m) => _states[m]!;
  bool active(PcMod m) => _held.contains(m) || _states[m] != ModState.off;

  void modDown(PcMod m) {
    _held.add(m);
    _used.remove(m);
    changed();
  }

  /// [long]: the finger rested on the key without pressing another one.
  void modUp(PcMod m, {bool long = false}) {
    if (!_held.remove(m)) return;
    if (_used.remove(m)) {
      // It was held like on a real keyboard.
      _states[m] = ModState.off;
    } else if (m == PcMod.win && !long) {
      // Alone it opens the start menu, unless it was waiting for another key.
      if (_states[m] == ModState.off) {
        send('Meta', false, false, false, false);
      }
      _states[m] = ModState.off;
    } else {
      _states[m] = switch (_states[m]!) {
        ModState.off => ModState.once,
        ModState.once => ModState.locked,
        ModState.locked => ModState.off,
      };
    }
    changed();
  }

  String charOf(PcKey k) {
    if (active(PcMod.altGr)) return k.third ?? k.base!;
    final shift = active(PcMod.shift) != (caps && k.isLetter);
    return shift ? k.shifted! : k.base!;
  }

  void press(PcKey k) {
    if (k.name == capsName) {
      caps = !caps;
      changed();
      return;
    }
    final ctrl = active(PcMod.ctrl),
        alt = active(PcMod.alt),
        shift = active(PcMod.shift),
        win = active(PcMod.win);
    if (k.base == null) {
      send(k.name!, ctrl, alt, shift, win);
    } else if (ctrl || alt || win) {
      // A shortcut goes by the key.
      final latin = RegExp(r'^[a-z0-9]$').hasMatch(k.base!);
      send(latin ? 'VK_${k.base!.toUpperCase()}' : k.base!, ctrl, alt, shift,
          win);
    } else {
      // The character already contains Shift and AltGr.
      send(charOf(k), false, false, false, false);
    }
    _afterPress();
  }

  void shortcut(String name,
      {bool ctrl = false,
      bool alt = false,
      bool shift = false,
      bool win = false}) {
    send(name, ctrl, alt, shift, win);
    _afterPress();
  }

  void _afterPress() {
    _used.addAll(_held);
    for (final m in PcMod.values) {
      if (_states[m] == ModState.once) _states[m] = ModState.off;
    }
    changed();
  }

  void releaseAll() {
    _held.clear();
    _used.clear();
    for (final m in PcMod.values) {
      _states[m] = ModState.off;
    }
    changed();
  }
}

class PcKeyboardLayout {
  static const _functionRow = [
    PcKey.named('Esc', 'VK_ESCAPE'),
    PcKey.named('F1', 'VK_F1'),
    PcKey.named('F2', 'VK_F2'),
    PcKey.named('F3', 'VK_F3'),
    PcKey.named('F4', 'VK_F4'),
    PcKey.named('F5', 'VK_F5'),
    PcKey.named('F6', 'VK_F6'),
    PcKey.named('F7', 'VK_F7'),
    PcKey.named('F8', 'VK_F8'),
    PcKey.named('F9', 'VK_F9'),
    PcKey.named('F10', 'VK_F10'),
    PcKey.named('F11', 'VK_F11'),
    PcKey.named('F12', 'VK_F12'),
  ];

  static const _back = PcKey.named('', 'VK_BACK',
      width: 2, icon: Icons.backspace_outlined, repeats: true);
  static const _tab = PcKey.named('Tab', 'VK_TAB', width: 1.5);
  static const _caps = PcKey.named('Caps', capsName, width: 1.5);
  static const _up =
      PcKey.named('', 'VK_UP', icon: Icons.keyboard_arrow_up, repeats: true);

  static const _insert = PcKey.named('Insert', 'VK_INSERT');
  static const _home = PcKey.named('Home', 'VK_HOME');
  static const _pageUp = PcKey.named('PgUp', 'VK_PRIOR', repeats: true);
  static const _delete = PcKey.named('Del', 'VK_DELETE', repeats: true);
  static const _end = PcKey.named('End', 'VK_END');
  static const _pageDown = PcKey.named('PgDn', 'VK_NEXT', repeats: true);
  static const _print = PcKey.named('PrtSc', 'VK_SNAPSHOT');
  static const _scroll = PcKey.named('ScrLk', 'VK_SCROLL');
  static const _pause = PcKey.named('Pause', 'VK_PAUSE');

  /// Beside the keys on a wide screen, below the function keys on a narrow one.
  static const navigationBlock = [
    [_print, _scroll, _pause],
    [_insert, _home, _pageUp],
    [_delete, _end, _pageDown],
  ];
  static const navigationRow = [
    _insert,
    _delete,
    _home,
    _end,
    _pageUp,
    _pageDown,
    _print,
    _scroll,
    _pause,
  ];

  static const _turkish = [
    [
      PcKey.char('"', 'é', '<'),
      PcKey.char('1', '!', '>'),
      PcKey.char('2', "'", '£'),
      PcKey.char('3', '^', '#'),
      PcKey.char('4', '+', r'$'),
      PcKey.char('5', '%', '½'),
      PcKey.char('6', '&'),
      PcKey.char('7', '/', '{'),
      PcKey.char('8', '(', '['),
      PcKey.char('9', ')', ']'),
      PcKey.char('0', '=', '}'),
      PcKey.char('*', '?', r'\'),
      PcKey.char('-', '_', '|'),
      _back,
    ],
    [
      _tab,
      PcKey.char('q', 'Q', '@'),
      PcKey.char('w', 'W'),
      PcKey.char('e', 'E', '€'),
      PcKey.char('r', 'R'),
      PcKey.char('t', 'T', '₺'),
      PcKey.char('y', 'Y'),
      PcKey.char('u', 'U'),
      PcKey.char('ı', 'I'),
      PcKey.char('o', 'O'),
      PcKey.char('p', 'P'),
      PcKey.char('ğ', 'Ğ', '¨'),
      PcKey.char('ü', 'Ü', '~'),
      PcKey.named('Del', 'VK_DELETE', width: 1.5, repeats: true),
    ],
    [
      _caps,
      PcKey.char('a', 'A', 'æ'),
      PcKey.char('s', 'S', 'ß'),
      PcKey.char('d', 'D'),
      PcKey.char('f', 'F'),
      PcKey.char('g', 'G'),
      PcKey.char('h', 'H'),
      PcKey.char('j', 'J'),
      PcKey.char('k', 'K'),
      PcKey.char('l', 'L'),
      PcKey.char('ş', 'Ş', '´'),
      PcKey.char('i', 'İ'),
      PcKey.char(',', ';', '`'),
      PcKey.named('Enter', 'VK_RETURN', width: 1.5),
    ],
    [
      PcKey.mod('Shift', PcMod.shift, width: 2),
      PcKey.char('<', '>', '|'),
      PcKey.char('z', 'Z'),
      PcKey.char('x', 'X'),
      PcKey.char('c', 'C'),
      PcKey.char('v', 'V'),
      PcKey.char('b', 'B'),
      PcKey.char('n', 'N'),
      PcKey.char('m', 'M'),
      PcKey.char('ö', 'Ö'),
      PcKey.char('ç', 'Ç'),
      PcKey.char('.', ':'),
      _up,
      PcKey.mod('Shift', PcMod.shift),
    ],
  ];

  static const _english = [
    [
      PcKey.char('`', '~'),
      PcKey.char('1', '!'),
      PcKey.char('2', '@'),
      PcKey.char('3', '#'),
      PcKey.char('4', r'$'),
      PcKey.char('5', '%', '€'),
      PcKey.char('6', '^'),
      PcKey.char('7', '&'),
      PcKey.char('8', '*'),
      PcKey.char('9', '('),
      PcKey.char('0', ')'),
      PcKey.char('-', '_'),
      PcKey.char('=', '+'),
      _back,
    ],
    [
      _tab,
      PcKey.char('q', 'Q'),
      PcKey.char('w', 'W'),
      PcKey.char('e', 'E', '€'),
      PcKey.char('r', 'R'),
      PcKey.char('t', 'T'),
      PcKey.char('y', 'Y'),
      PcKey.char('u', 'U'),
      PcKey.char('i', 'I'),
      PcKey.char('o', 'O'),
      PcKey.char('p', 'P'),
      PcKey.char('[', '{'),
      PcKey.char(']', '}'),
      PcKey.named('Del', 'VK_DELETE', width: 1.5, repeats: true),
    ],
    [
      _caps,
      PcKey.char('a', 'A'),
      PcKey.char('s', 'S'),
      PcKey.char('d', 'D'),
      PcKey.char('f', 'F'),
      PcKey.char('g', 'G'),
      PcKey.char('h', 'H'),
      PcKey.char('j', 'J'),
      PcKey.char('k', 'K'),
      PcKey.char('l', 'L'),
      PcKey.char(';', ':'),
      PcKey.char("'", '"'),
      PcKey.char(r'\', '|'),
      PcKey.named('Enter', 'VK_RETURN', width: 1.5),
    ],
    [
      PcKey.mod('Shift', PcMod.shift, width: 2),
      PcKey.char('<', '>'),
      PcKey.char('z', 'Z'),
      PcKey.char('x', 'X'),
      PcKey.char('c', 'C'),
      PcKey.char('v', 'V'),
      PcKey.char('b', 'B'),
      PcKey.char('n', 'N'),
      PcKey.char('m', 'M'),
      PcKey.char(',', '<'),
      PcKey.char('.', '>'),
      PcKey.char('/', '?'),
      _up,
      PcKey.mod('Shift', PcMod.shift),
    ],
  ];

  static List<PcKey> _bottomRow(bool mac) => [
        const PcKey.mod('Ctrl', PcMod.ctrl, width: 1.5),
        PcKey.mod(mac ? 'Cmd' : 'Win', PcMod.win, width: 1.25),
        PcKey.mod(mac ? 'Option' : 'Alt', PcMod.alt, width: 1.25),
        const PcKey.named('', 'VK_SPACE',
            width: 5.5, icon: Icons.space_bar, repeats: true),
        const PcKey.mod('AltGr', PcMod.altGr, width: 1.5),
        const PcKey.named('Menu', 'Apps'),
        const PcKey.named('', 'VK_LEFT',
            icon: Icons.keyboard_arrow_left, repeats: true),
        const PcKey.named('', 'VK_DOWN',
            icon: Icons.keyboard_arrow_down, repeats: true),
        const PcKey.named('', 'VK_RIGHT',
            icon: Icons.keyboard_arrow_right, repeats: true),
      ];

  static List<List<PcKey>> rows(
          {required bool turkish, required bool wide, bool mac = false}) =>
      [
        _functionRow,
        if (!wide) navigationRow,
        ...(turkish ? _turkish : _english),
        _bottomRow(mac),
      ];
}

/// A whole PC keyboard for phones and tablets.
class PcKeyboard extends StatefulWidget {
  final VoidCallback onClose;

  /// Gets the height that the remote picture has to leave free.
  final ValueChanged<double> onHeight;

  const PcKeyboard({super.key, required this.onClose, required this.onHeight});

  static double _barHeight(Size s) => _isLow(s) ? 34 : 40;

  /// A phone on its side: every line counts for the picture.
  static bool _isLow(Size s) => s.height < 500;

  static bool isWide(Size s) => s.width >= 700;

  static double heightFor(Size s) {
    final wide = isWide(s);
    final rows = wide ? 6 : 7;
    final key = s.shortestSide >= 600 ? 52.0 : (wide ? 31.0 : 44.0);
    return min(rows * key + _barHeight(s) + 6, s.height * (wide ? 0.62 : 0.6));
  }

  @override
  State<PcKeyboard> createState() => _PcKeyboardState();
}

class _PcKeyboardState extends State<PcKeyboard> {
  late final PcKeyboardLogic _logic;
  double _height = 0;

  @override
  void initState() {
    super.initState();
    final input = gFFI.inputModel;
    _logic = PcKeyboardLogic(send: (name, ctrl, alt, shift, win) {
      final old = (input.ctrl, input.alt, input.shift, input.command);
      input
        ..ctrl = ctrl
        ..alt = alt
        ..shift = shift
        ..command = win;
      input.inputKey(name);
      input
        ..ctrl = old.$1
        ..alt = old.$2
        ..shift = old.$3
        ..command = old.$4;
    }, changed: () {
      // Ctrl + click and Shift + click work with the keyboard too.
      input
        ..ctrl = _logic.active(PcMod.ctrl)
        ..alt = _logic.active(PcMod.alt)
        ..shift = _logic.active(PcMod.shift)
        ..command = _logic.active(PcMod.win);
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    gFFI.inputModel
      ..ctrl = false
      ..alt = false
      ..shift = false
      ..command = false;
    super.dispose();
  }

  Widget _shortcut(String label, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
        child: Material(
          color: const Color(0xFF343B48),
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () {
              HapticFeedback.selectionClick();
              onTap();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Center(
                  child: Text(label,
                      style:
                          const TextStyle(color: Colors.white, fontSize: 12))),
            ),
          ),
        ),
      );

  Widget _bar() {
    final platform = gFFI.ffiModel.pi.platform;
    final isMac = platform == kPeerPlatformMacOS;
    final isAndroidPeer = platform == kPeerPlatformAndroid;
    void edit(String k) => _logic.shortcut(k, ctrl: !isMac, win: isMac);
    final c = isMac ? 'Cmd' : 'Ctrl';
    return SizedBox(
      height: PcKeyboard._barHeight(MediaQuery.of(context).size),
      child: Row(children: [
        Expanded(
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(left: 3),
            children: [
              if (isAndroidPeer) ...[
                _shortcut(translate('Back'), gFFI.inputModel.onMobileBack),
                _shortcut(translate('home-screen'), gFFI.inputModel.onMobileHome),
                _shortcut(translate('Apps'), gFFI.inputModel.onMobileApps),
              ],
              if (!isMac && !isAndroidPeer) ...[
                _shortcut('Ctrl+Alt+Del',
                    () => bind.sessionCtrlAltDel(sessionId: gFFI.sessionId)),
                _shortcut(
                    'Alt+Tab', () => _logic.shortcut('VK_TAB', alt: true)),
                _shortcut('Win+D', () => _logic.shortcut('VK_D', win: true)),
                _shortcut('Win+E', () => _logic.shortcut('VK_E', win: true)),
              ],
              _shortcut('$c+C', () => edit('VK_C')),
              _shortcut('$c+V', () => edit('VK_V')),
              _shortcut('$c+X', () => edit('VK_X')),
              _shortcut('$c+Z', () => edit('VK_Z')),
              _shortcut('$c+A', () => edit('VK_A')),
              if (!isMac && !isAndroidPeer) ...[
                _shortcut('Alt+F4', () => _logic.shortcut('VK_F4', alt: true)),
                _shortcut(
                    'Ctrl+Shift+Esc',
                    () =>
                        _logic.shortcut('VK_ESCAPE', ctrl: true, shift: true)),
              ],
            ],
          ),
        ),
        IconButton(
          tooltip: translate('Close'),
          padding: EdgeInsets.zero,
          icon: const Icon(Icons.keyboard_hide, color: Colors.white),
          onPressed: widget.onClose,
        ),
      ]),
    );
  }

  Widget _row(List<PcKey> keys) => Expanded(
        child: Row(children: [
          for (final k in keys)
            Expanded(
              flex: (k.width * 100).round(),
              child: _KeyCap(k: k, logic: _logic),
            ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final wide = PcKeyboard.isWide(size);
    final height = PcKeyboard.heightFor(size);
    if (height != _height) {
      _height = height;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onHeight(height);
      });
    }
    final rows = PcKeyboardLayout.rows(
        turkish: currentLanguage() == 'tr',
        wide: wide,
        mac: gFFI.ffiModel.pi.platform == kPeerPlatformMacOS);
    final main = Column(children: [for (final r in rows) _row(r)]);
    return Container(
      height: height,
      color: const Color(0xFF1B1F27),
      // Not outside the screen on a device with rounded corners or a gesture bar.
      padding: const EdgeInsets.fromLTRB(3, 0, 3, 6),
      child: Column(children: [
        _bar(),
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1200),
              child: !wide
                  ? main
                  : Row(children: [
                      Expanded(flex: 15, child: main),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 3,
                        child: Column(children: [
                          for (final r in PcKeyboardLayout.navigationBlock)
                            _row(r),
                          const Spacer(flex: 3),
                        ]),
                      ),
                    ]),
            ),
          ),
        ),
      ]),
    );
  }
}

class _KeyCap extends StatefulWidget {
  final PcKey k;
  final PcKeyboardLogic logic;
  const _KeyCap({required this.k, required this.logic});

  @override
  State<_KeyCap> createState() => _KeyCapState();
}

class _KeyCapState extends State<_KeyCap> {
  Timer? _timer;
  int? _pointer;
  bool _long = false;

  void _down(PointerDownEvent e) {
    if (_pointer != null) return;
    _pointer = e.pointer;
    HapticFeedback.selectionClick();
    final k = widget.k;
    if (k.mod != null) {
      _long = false;
      widget.logic.modDown(k.mod!);
      _timer = Timer(const Duration(milliseconds: 450), () {
        _long = true;
        HapticFeedback.mediumImpact();
      });
    } else {
      widget.logic.press(k);
      if (k.repeats) {
        _timer = Timer(const Duration(milliseconds: 450), () {
          _timer = Timer.periodic(
              const Duration(milliseconds: 55), (_) => widget.logic.press(k));
        });
      }
    }
    setState(() {});
  }

  void _up(PointerEvent e) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    _timer?.cancel();
    if (widget.k.mod != null) widget.logic.modUp(widget.k.mod!, long: _long);
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final k = widget.k, logic = widget.logic;
    final isChar = k.base != null;
    final on = (k.mod != null && logic.active(k.mod!)) ||
        (k.name == capsName && logic.caps);
    final locked = k.mod != null && logic.state(k.mod!) == ModState.locked;
    final color = _pointer != null || on
        ? MyTheme.accent
        : (isChar ? const Color(0xFF444C5B) : const Color(0xFF303642));
    final label = isChar ? logic.charOf(k) : k.label;
    return Semantics(
      button: true,
      label: label.isEmpty ? k.name : label,
      excludeSemantics: true,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _down,
        onPointerUp: _up,
        onPointerCancel: _up,
        child: Padding(
          padding: const EdgeInsets.all(1.5),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(6),
              // A locked key stays on until it is tapped again.
              border: locked ? Border.all(color: Colors.white, width: 2) : null,
            ),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: k.icon != null
                    ? Icon(k.icon, color: Colors.white, size: 18)
                    : FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(label,
                            maxLines: 1,
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: isChar ? 18 : 12)),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
