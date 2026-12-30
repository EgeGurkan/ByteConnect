import 'package:flutter/material.dart';

import '../../models/input_model.dart';

/// The mouse beside the small buttons of a session: a strip to scroll with, and the three buttons.
/// It lies above the picture, so a finger on it never moves or presses anything there.
class SessionMouse extends StatefulWidget {
  static const buttonSize = 56.0;
  static const width = buttonSize * 2;
  static const height = buttonSize * 3;

  /// How far the finger goes for one notch of the wheel.
  static const notch = 12.0;

  /// Notches of the wheel, above zero for up.
  final void Function(int) onScroll;
  final void Function(MouseButtons button, bool down) onButton;

  /// Left, middle and right.
  final List<String> labels;

  const SessionMouse(
      {super.key,
      required this.onScroll,
      required this.onButton,
      required this.labels});

  @override
  State<SessionMouse> createState() => _SessionMouseState();
}

class _SessionMouseState extends State<SessionMouse> {
  /// Which finger holds which button. A button that is held while another finger moves on the picture
  /// drags there.
  final _held = <int, MouseButtons>{};
  int? _scrolling;
  double _way = 0;
  bool _stripMoved = false;

  @override
  void dispose() {
    for (final b in _held.values) {
      widget.onButton(b, false);
    }
    super.dispose();
  }

  void _press(PointerDownEvent e, MouseButtons button) {
    if (_held.containsValue(button)) return;
    setState(() => _held[e.pointer] = button);
    widget.onButton(button, true);
  }

  void _release(PointerEvent e) {
    final button = _held[e.pointer];
    if (button == null) return;
    setState(() => _held.remove(e.pointer));
    widget.onButton(button, false);
  }

  void _scroll(PointerMoveEvent e) {
    if (e.pointer != _scrolling) return;
    _way += e.delta.dy;
    final notches = (_way / SessionMouse.notch).truncate();
    if (notches == 0) return;
    _stripMoved = true;
    _way -= notches * SessionMouse.notch;
    // Like a wheel and a scroll bar: down shows what is below.
    widget.onScroll(-notches);
  }

  void _endScroll(PointerEvent e) {
    if (e.pointer != _scrolling) return;
    final tap = !_stripMoved && e is PointerUpEvent;
    final y = e.localPosition.dy;
    setState(() => _scrolling = null);
    if (tap) {
      widget.onScroll(y < SessionMouse.height / 2 ? 1 : -1);
    }
  }

  Widget _button(MouseButtons button, String label) => Semantics(
        button: true,
        label: label,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) => _press(e, button),
          onPointerUp: _release,
          onPointerCancel: _release,
          child: Container(
            width: SessionMouse.buttonSize,
            height: SessionMouse.buttonSize,
            alignment: Alignment.center,
            color: _held.containsValue(button)
                ? Colors.blue.withOpacity(0.7)
                : Colors.transparent,
            child: ExcludeSemantics(
              child: Text(label,
                  maxLines: 1,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600)),
            ),
          ),
        ),
      );

  Widget _strip() => Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          if (_scrolling != null) return;
          _way = 0;
          _stripMoved = false;
          setState(() => _scrolling = e.pointer);
        },
        onPointerMove: _scroll,
        onPointerUp: _endScroll,
        onPointerCancel: _endScroll,
        child: Container(
          key: const ValueKey('session-mouse-strip'),
          width: SessionMouse.buttonSize,
          height: SessionMouse.height,
          color: _scrolling != null
              ? Colors.blue.withOpacity(0.7)
              : Colors.white.withOpacity(0.14),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Icon(Icons.keyboard_arrow_up,
                  color: Colors.white, size: 28),
              for (var i = 0; i < 3; i++)
                Container(width: 22, height: 2, color: Colors.white70),
              const Icon(Icons.keyboard_arrow_down,
                  color: Colors.white, size: 28),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Material(
        color: Colors.black.withOpacity(0.45),
        borderRadius: BorderRadius.circular(22),
        clipBehavior: Clip.antiAlias,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Column(mainAxisSize: MainAxisSize.min, children: [
            _button(MouseButtons.left, widget.labels[0]),
            _button(MouseButtons.wheel, widget.labels[1]),
            _button(MouseButtons.right, widget.labels[2]),
          ]),
          _strip(),
        ]),
      );
}
