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
/// A finger works like the left button: a tap clicks, a drag drags, and holding still is the right button.
/// Two fingers scroll.
class RdpView extends StatefulWidget {
  final RdpSession session;
  final FocusNode focus;

  /// The place in the remote picture that was used last, for buttons beside it.
  final ValueNotifier<(int, int)>? last;
  const RdpView(
      {super.key, required this.session, required this.focus, this.last});

  @override
  State<RdpView> createState() => _RdpViewState();
}

class _RdpViewState extends State<RdpView> {
  static const _hold = Duration(milliseconds: 550);

  /// How far the finger goes for one notch of the wheel.
  static const _notch = 22.0;

  Rect _place = Rect.zero;
  Size _size = Size.zero;

  /// The pointer in the picture, so that it stays right when the window changes.
  final _at = ValueNotifier<(int, int)?>(null);
  bool _touch = false;

  int _buttons = 0;
  final _down = <int>{};

  final _fingers = <int, Offset>{};
  Offset _start = Offset.zero;
  Timer? _holding;

  /// 0 nothing yet, 1 the finger drags, 2 two fingers scroll, 3 done.
  int _what = 0;
  double _way = 0, _wayX = 0;

  RdpSession get _s => widget.session;

  @override
  void initState() {
    super.initState();
    widget.focus.addListener(_onFocus);
  }

  @override
  void dispose() {
    widget.focus.removeListener(_onFocus);
    _holding?.cancel();
    _at.dispose();
    super.dispose();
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

  List<Object> _move(Offset at) {
    final p = rdpPoint(at, _place, _size);
    widget.last?.value = p;
    _at.value = p;
    return ['m', p.$1, p.$2];
  }

  // ---- mouse ----

  static bool _isMouse(PointerEvent e) =>
      e.kind == PointerDeviceKind.mouse || e.kind == PointerDeviceKind.trackpad;

  void _mouse(PointerEvent e) {
    if (_touch) setState(() => _touch = false);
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

  void _wheel(double dy, double dx) {
    _way += dy;
    _wayX += dx;
    final events = <List<Object>>[];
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
    _s.input(events);
  }

  void _signal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    // Flutter gives 100 for a notch on Windows and 64 on Android, Windows wants 120.
    final f = Theme.of(context).platform == TargetPlatform.android ? 1.875 : 1.2;
    _s.input([_move(e.localPosition)]);
    _wheel(-e.scrollDelta.dy * f, e.scrollDelta.dx * f);
  }

  // ---- fingers ----

  void _fingerDown(PointerDownEvent e) {
    widget.focus.requestFocus();
    if (_isMouse(e)) return _mouse(e);
    if (!_touch) setState(() => _touch = true);
    _fingers[e.pointer] = e.localPosition;
    _holding?.cancel();
    if (_fingers.length == 1) {
      _what = 0;
      _start = e.localPosition;
      _s.input([_move(e.localPosition)]);
      _holding = Timer(_hold, () {
        if (_what != 0 || _fingers.length != 1) return;
        _what = 3;
        HapticFeedback.mediumImpact();
        _s.input([
          ['b', 2, true],
          ['b', 2, false]
        ]);
      });
    } else if (_fingers.length == 2 && _what == 0) {
      _what = 2;
      _way = _wayX = 0;
    }
  }

  void _fingerMove(PointerMoveEvent e) {
    if (_isMouse(e)) return _mouse(e);
    if (!_fingers.containsKey(e.pointer)) return;
    _fingers[e.pointer] = e.localPosition;
    if (_what == 2) {
      // Each finger does its part of the way.
      final part = 120 / _notch / _fingers.length;
      _wheel(e.delta.dy * part, -e.delta.dx * part);
    } else if (_what == 1) {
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
  }

  void _fingerUp(PointerEvent e) {
    if (_isMouse(e)) return _mouse(e);
    if (_fingers.remove(e.pointer) == null) return;
    _holding?.cancel();
    if (_fingers.isNotEmpty) return;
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
                    onExit: (_) => _at.value = null,
                    child: Stack(fit: StackFit.expand, children: [
                      RepaintBoundary(
                          child:
                              CustomPaint(painter: _Picture(image, _place))),
                      IgnorePointer(
                          child: CustomPaint(
                              painter:
                                  _Pointer(_at, p, _place, _size, _touch))),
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
