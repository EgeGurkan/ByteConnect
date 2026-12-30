import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/rdp_keys.dart';
import '../../models/rdp_model.dart';

/// Where the picture lies in the window: whole, and in the middle.
Rect rdpPlace(Size window, Size picture) {
  if (picture.isEmpty || window.isEmpty) return Rect.zero;
  final scale =
      min(window.width / picture.width, window.height / picture.height);
  return Alignment.center.inscribe(picture * scale, Offset.zero & window);
}

/// The place in the remote picture under a place in the window. Beside the picture counts as its edge.
(int, int) rdpPoint(Offset at, Rect place, Size picture) {
  if (place.isEmpty) return (0, 0);
  int side(double at, double from, double length, double whole) =>
      ((at - from) / length * whole).floor().clamp(0, max(0, whole.toInt() - 1));
  return (
    side(at.dx, place.left, place.width, picture.width),
    side(at.dy, place.top, place.height, picture.height)
  );
}

/// The picture of a remote computer, which takes the mouse, the finger and the keyboard.
///
/// In touch mode, a finger works directly at the touched spot: tap clicks, drag drags, and holding still is the right button.
/// In mouse mode, a finger moves the remote cursor like a trackpad: tap left-clicks at the cursor, double-tap and drag drags,
/// holding still or a two-finger tap right-clicks, and two fingers scroll.
class RdpView extends StatefulWidget {
  final RdpSession session;
  final FocusNode focus;

  /// The place in the remote picture that was used last, for buttons beside it.
  final ValueNotifier<(int, int)?>? last;

  /// True for direct touch control, false for trackpad/mouse cursor control.
  final bool touchMode;

  /// While the on-screen keyboard is open, touching the picture must not steal focus from it.
  final bool keepKeyboardFocus;

  const RdpView(
      {super.key,
      required this.session,
      required this.focus,
      this.last,
      this.touchMode = true,
      this.keepKeyboardFocus = false});

  @override
  State<RdpView> createState() => _RdpViewState();
}

class _RdpViewState extends State<RdpView> {
  static const _hold = Duration(milliseconds: 550);
  static const _doubleTapGap = Duration(milliseconds: 300);

  /// How far the finger goes for one notch of the wheel.
  static const _notch = 22.0;

  /// Trackpad cursor gain in mouse mode.
  static const _mouseGain = 1.35;

  Rect _place = Rect.zero;
  Size _size = Size.zero;

  /// The pointer in the picture, so that it stays right when the window changes.
  final _at = ValueNotifier<(int, int)?>(null);
  bool _touch = false;
  double? _cursorX;
  double? _cursorY;

  int _buttons = 0;
  final _down = <int>{};

  final _fingers = <int, Offset>{};
  Offset _start = Offset.zero;
  Timer? _holding;
  DateTime? _lastTapUp;
  bool _pendingDrag = false;
  bool _mouseDragging = false;
  bool _twoFingerMoved = false;

  /// 0 nothing yet, 1 the finger drags/moves, 2 two fingers scroll, 3 done.
  int _what = 0;
  double _way = 0, _wayX = 0;

  RdpSession get _s => widget.session;

  @override
  void initState() {
    super.initState();
    widget.focus.addListener(_onFocus);
    widget.last?.addListener(_onExternalLast);
    if (!widget.touchMode) _touch = true;
    _onExternalLast();
  }

  @override
  void didUpdateWidget(covariant RdpView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focus != widget.focus) {
      oldWidget.focus.removeListener(_onFocus);
      widget.focus.addListener(_onFocus);
    }
    if (oldWidget.last != widget.last) {
      oldWidget.last?.removeListener(_onExternalLast);
      widget.last?.addListener(_onExternalLast);
      _onExternalLast();
    }
    if (oldWidget.touchMode != widget.touchMode && !widget.touchMode) {
      if (!_touch) setState(() => _touch = true);
      final p = _ensureCursor();
      _s.input([
        ['m', p.$1, p.$2]
      ]);
    }
  }

  @override
  void dispose() {
    widget.focus.removeListener(_onFocus);
    widget.last?.removeListener(_onExternalLast);
    _holding?.cancel();
    _at.dispose();
    super.dispose();
  }

  void _onExternalLast() {
    final p = widget.last?.value;
    if (p == null || p == _at.value) return;
    _cursorX = p.$1.toDouble();
    _cursorY = p.$2.toDouble();
    _at.value = p;
  }

  void _onFocus() {
    if (widget.focus.hasFocus) {
      final on = HardwareKeyboard.instance.lockModesEnabled;
      _s.locks(
          caps: on.contains(KeyboardLockMode.capsLock),
          num: on.contains(KeyboardLockMode.numLock),
          scroll: on.contains(KeyboardLockMode.scrollLock));
    } else {
      _down.clear();
      _s.release();
    }
    _s.grab(widget.focus.hasFocus);
  }

  void _setPointer((int, int) p) {
    _cursorX = p.$1.toDouble();
    _cursorY = p.$2.toDouble();
    _at.value = p;
    if (widget.last != null && widget.last!.value != p) {
      widget.last!.value = p;
    }
  }

  (int, int) _ensureCursor() {
    if (_cursorX == null || _cursorY == null) {
      final existing = _at.value ?? widget.last?.value;
      if (existing != null) {
        _cursorX = existing.$1.toDouble();
        _cursorY = existing.$2.toDouble();
      } else if (!_size.isEmpty) {
        _cursorX = _size.width / 2;
        _cursorY = _size.height / 2;
      } else {
        _cursorX = 0;
        _cursorY = 0;
      }
    }
    final maxX = max(0, _size.width.toInt() - 1);
    final maxY = max(0, _size.height.toInt() - 1);
    final p = (
      _size.isEmpty ? _cursorX!.round() : _cursorX!.round().clamp(0, maxX),
      _size.isEmpty ? _cursorY!.round() : _cursorY!.round().clamp(0, maxY),
    );
    _at.value = p;
    if (widget.last != null && widget.last!.value != p) {
      widget.last!.value = p;
    }
    return p;
  }

  List<Object> _move(Offset at) {
    final p = rdpPoint(at, _place, _size);
    _setPointer(p);
    return ['m', p.$1, p.$2];
  }

  List<Object> _moveCursorBy(Offset delta) {
    _ensureCursor();
    final scale = _place.width > 0 && _size.width > 0
        ? (_size.width / _place.width) * _mouseGain
        : _mouseGain;
    var nx = (_cursorX ?? 0) + delta.dx * scale;
    var ny = (_cursorY ?? 0) + delta.dy * scale;
    if (!_size.isEmpty) {
      nx = nx.clamp(0.0, max(0.0, _size.width - 1));
      ny = ny.clamp(0.0, max(0.0, _size.height - 1));
    }
    _cursorX = nx;
    _cursorY = ny;
    final p = (nx.round(), ny.round());
    _at.value = p;
    if (widget.last != null && widget.last!.value != p) {
      widget.last!.value = p;
    }
    return ['m', p.$1, p.$2];
  }

  // ---- mouse ----

  static bool _isMouse(PointerEvent e) =>
      e.kind == PointerDeviceKind.mouse || e.kind == PointerDeviceKind.trackpad;

  void _mouse(PointerEvent e) {
    if (_touch && widget.touchMode) setState(() => _touch = false);
    final events = [_move(e.localPosition)];
    // Bit of Flutter, number of the engine.
    for (final (bit, n) in const [
      (kPrimaryMouseButton, 0),
      (kMiddleMouseButton, 1),
      (kSecondaryMouseButton, 2),
      (kBackMouseButton, 3),
      (kForwardMouseButton, 4)
    ]) {
      final now = e.buttons & bit != 0;
      if (now != (_buttons & bit != 0)) events.add(['b', n, now]);
    }
    _buttons = e.buttons;
    _s.input(events);
  }

  void _wheel(double dy, double dx, {bool sendNotches = false}) {
    _way += dy;
    _wayX += dx;
    final events = <List<Object>>[];
    if (sendNotches) {
      // Standard Windows WHEEL_DELTA (120) per detent so every Windows app scrolls reliably.
      while (_way.abs() >= 120 - 1e-6) {
        final step = _way > 0 ? 120 : -120;
        events.add(['w', step, true]);
        _way -= step;
      }
      while (_wayX.abs() >= 120 - 1e-6) {
        final step = _wayX > 0 ? 120 : -120;
        events.add(['w', step, false]);
        _wayX -= step;
      }
    } else {
      void add(int way, bool vertical) {
        for (var left = way; left != 0;) {
          final part = left.clamp(-240, 240);
          events.add(['w', part, vertical]);
          left -= part;
        }
      }

      // Finer than a notch, so that a touchpad glides.
      // A little more, because parts of a number never add up exactly.
      final y = (_way + _way.sign * 1e-6).truncate();
      final x = (_wayX + _wayX.sign * 1e-6).truncate();
      add(y, true);
      add(x, false);
      _way -= y;
      _wayX -= x;
    }
    if (events.isNotEmpty) {
      if (!widget.touchMode || _at.value != null) {
        final p = _ensureCursor();
        _s.input([
          ['m', p.$1, p.$2],
          ...events
        ]);
      } else {
        _s.input(events);
      }
    }
  }

  void _signal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    // Flutter gives 100 for a notch on Windows and 64 on Android, Windows wants 120.
    final f = Theme.of(context).platform == TargetPlatform.android ? 1.875 : 1.2;
    _s.input([_move(e.localPosition)]);
    var dy = -e.scrollDelta.dy * f;
    var dx = e.scrollDelta.dx * f;
    if (e.kind == PointerDeviceKind.mouse) {
      if (dy != 0 && dy.abs() < 120) dy = dy.sign * 120;
      if (dx != 0 && dx.abs() < 120) dx = dx.sign * 120;
    }
    _wheel(dy, dx);
  }

  // ---- fingers ----

  void _fingerDown(PointerDownEvent e) {
    if (!widget.keepKeyboardFocus) widget.focus.requestFocus();
    if (_isMouse(e)) return _mouse(e);
    if (!_touch) setState(() => _touch = true);
    _fingers[e.pointer] = e.localPosition;
    _holding?.cancel();
    if (_fingers.length == 1) {
      _what = 0;
      _start = e.localPosition;
      _twoFingerMoved = false;
      _mouseDragging = false;
      if (widget.touchMode) {
        _pendingDrag = false;
        _s.input([_move(e.localPosition)]);
      } else {
        final now = DateTime.now();
        _pendingDrag =
            _lastTapUp != null && now.difference(_lastTapUp!) <= _doubleTapGap;
        final p = _ensureCursor();
        _s.input([
          ['m', p.$1, p.$2]
        ]);
      }
      _holding = Timer(_hold, () {
        if (_what != 0 || _fingers.length != 1) return;
        _what = 3;
        _pendingDrag = false;
        HapticFeedback.mediumImpact();
        final p = _ensureCursor();
        _s.input([
          if (!widget.touchMode) ['m', p.$1, p.$2],
          ['b', 2, true],
          ['b', 2, false]
        ]);
      });
    } else if (_fingers.length == 2 && _what == 0) {
      _what = 2;
      _pendingDrag = false;
      _twoFingerMoved = false;
      _way = _wayX = 0;
    }
  }

  void _fingerMove(PointerMoveEvent e) {
    if (_isMouse(e)) return _mouse(e);
    if (!_fingers.containsKey(e.pointer)) return;
    _fingers[e.pointer] = e.localPosition;
    if (_what == 2) {
      if (e.delta.distance > 0.5) _twoFingerMoved = true;
      // Each finger does its part of the way.
      final part = 120 / _notch / _fingers.length;
      _wheel(e.delta.dy * part, -e.delta.dx * part, sendNotches: true);
    } else if (widget.touchMode) {
      if (_what == 1) {
        _s.input([_move(e.localPosition)]);
      } else if (_what == 0 && (e.localPosition - _start).distance > 10) {
        _what = 1;
        _holding?.cancel();
        _s.input([
          _move(_start),
          ['b', 0, true],
          _move(e.localPosition)
        ]);
      }
    } else {
      // Mouse (trackpad) mode: 1 finger moves cursor relatively; double-tap & drag holds left button.
      if (_what == 1) {
        _s.input([_moveCursorBy(e.delta)]);
      } else if (_what == 0 && (e.localPosition - _start).distance > 6) {
        _what = 1;
        _holding?.cancel();
        final events = <List<Object>>[];
        if (_pendingDrag) {
          _mouseDragging = true;
          _pendingDrag = false;
          final p = _ensureCursor();
          events.add(['m', p.$1, p.$2]);
          events.add(['b', 0, true]);
        }
        events.add(_moveCursorBy(e.localPosition - _start));
        _s.input(events);
      }
    }
  }

  void _fingerUp(PointerEvent e) {
    if (_isMouse(e)) return _mouse(e);
    if (_fingers.remove(e.pointer) == null) return;
    _holding?.cancel();
    if (_fingers.isNotEmpty) return;
    if (widget.touchMode) {
      if (_what == 1) {
        _s.input([
          ['b', 0, false]
        ]);
      } else if (_what == 0 && e is PointerUpEvent) {
        _s.input([
          ['b', 0, true],
          ['b', 0, false]
        ]);
      }
    } else {
      if (_what == 1 && _mouseDragging) {
        _mouseDragging = false;
        _s.input([
          ['b', 0, false]
        ]);
      } else if (_what == 2 && !_twoFingerMoved && e is PointerUpEvent) {
        final p = _ensureCursor();
        _s.input([
          ['m', p.$1, p.$2],
          ['b', 2, true],
          ['b', 2, false]
        ]);
      } else if (_what == 0 && e is PointerUpEvent) {
        _lastTapUp = DateTime.now();
        final p = _ensureCursor();
        _s.input([
          ['m', p.$1, p.$2],
          ['b', 0, true],
          ['b', 0, false]
        ]);
      }
      _pendingDrag = false;
    }
    _what = 3;
  }

  // ---- keyboard ----

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    final code = rdpScancode(e.physicalKey) ?? rdpNamedKey(e.logicalKey);
    if (code == null) {
      final letter = e.character;
      if (e is KeyUpEvent || letter == null || letter.isEmpty) {
        return KeyEventResult.ignored;
      }
      // With Ctrl or Alt held it has to be a key, or nothing happens over there.
      final held = _down.any(const {rdpCtrl, 0xe01d, rdpAlt, rdpWin}.contains);
      _s.input(held
          ? rdpPress(letter)
          : [
              ['u', letter]
            ]);
      return KeyEventResult.handled;
    }
    if (e is KeyUpEvent) {
      // One that went down somewhere else does not go up here.
      if (_down.remove(code)) {
        _s.input([
          ['k', code, false]
        ]);
      }
    } else {
      _down.add(code);
      _s.input([
        ['k', code, true]
      ]);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
        focusNode: widget.focus,
        autofocus: true,
        onKeyEvent: _key,
        child: LayoutBuilder(
          builder: (context, box) => ValueListenableBuilder<ui.Image?>(
            valueListenable: _s.picture,
            builder: (context, image, _) {
              _size = image == null
                  ? Size.zero
                  : Size(image.width.toDouble(), image.height.toDouble());
              _place = rdpPlace(box.biggest, _size);
              if (!widget.touchMode && _at.value == null && !_size.isEmpty) {
                final cx = _size.width / 2, cy = _size.height / 2;
                _cursorX = cx;
                _cursorY = cy;
                _at.value = (cx.round(), cy.round());
              }
              return Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: _fingerDown,
                onPointerMove: _fingerMove,
                onPointerUp: _fingerUp,
                onPointerCancel: _fingerUp,
                onPointerHover: (e) {
                  if (_isMouse(e)) _mouse(e);
                },
                onPointerSignal: _signal,
                child: ValueListenableBuilder<RdpPointer>(
                  valueListenable: _s.pointer,
                  builder: (context, p, _) => MouseRegion(
                    cursor: p.hidden || p.picture != null
                        ? SystemMouseCursors.none
                        : SystemMouseCursors.basic,
                    onExit: (_) {
                      if (widget.touchMode) _at.value = null;
                    },
                    child: Stack(fit: StackFit.expand, children: [
                      RepaintBoundary(
                          child:
                              CustomPaint(painter: _Picture(image, _place))),
                      IgnorePointer(
                          child: CustomPaint(
                              painter: _Pointer(_at, p, _place, _size,
                                  _touch || !widget.touchMode))),
                    ]),
                  ),
                ),
              );
            },
          ),
        ),
      );
}

Size _sizeOf(ui.Image i) => Size(i.width.toDouble(), i.height.toDouble());

class _Picture extends CustomPainter {
  final ui.Image? image;
  final Rect place;
  const _Picture(this.image, this.place);

  @override
  void paint(Canvas canvas, Size size) {
    final i = image;
    if (i == null || place.isEmpty) return;
    canvas.drawImageRect(i, Offset.zero & _sizeOf(i), place,
        Paint()..filterQuality = FilterQuality.medium);
  }

  @override
  bool shouldRepaint(_Picture old) => old.image != image || old.place != place;
}

/// The pointer of the remote computer. A finger covers its place, so there it is an arrow at least.
class _Pointer extends CustomPainter {
  final ValueNotifier<(int, int)?> at;
  final RdpPointer pointer;
  final Rect place;
  final Size picture;
  final bool touch;
  _Pointer(this.at, this.pointer, this.place, this.picture, this.touch)
      : super(repaint: at);

  @override
  void paint(Canvas canvas, Size size) {
    final there = at.value, i = pointer.picture;
    if (there == null || pointer.hidden || place.isEmpty) return;
    final scale = place.width / picture.width;
    final p = place.topLeft +
        Offset(there.$1.toDouble(), there.$2.toDouble()) * scale;
    if (i != null) {
      canvas.drawImageRect(
          i,
          Offset.zero & _sizeOf(i),
          (p - pointer.hot * scale) & (_sizeOf(i) * scale),
          Paint()..filterQuality = FilterQuality.medium);
    } else if (touch) {
      final arrow = Path()
        ..moveTo(p.dx, p.dy)
        ..relativeLineTo(0, 16)
        ..relativeLineTo(4, -4)
        ..relativeLineTo(3, 6)
        ..relativeLineTo(2.5, -1.2)
        ..relativeLineTo(-3, -5.8)
        ..relativeLineTo(5.5, 0)
        ..close();
      canvas.drawPath(arrow, Paint()..color = Colors.white);
      canvas.drawPath(
          arrow,
          Paint()
            ..color = Colors.black
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1);
    }
  }

  @override
  bool shouldRepaint(_Pointer old) =>
      old.pointer != pointer || old.place != place || old.touch != touch;
}
