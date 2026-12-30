import 'package:flutter/material.dart';

import '../../common.dart';
import '../../models/input_model.dart';
import 'session_mouse.dart';

/// The small buttons on the full-screen picture. They can be dragged away from what they cover.
class SessionButtons extends StatefulWidget {
  final VoidCallback? onKeyboard;
  final VoidCallback onMenu;

  /// Null while this device may not control the other one.
  final void Function(int)? onScroll;
  final void Function(MouseButtons button, bool down)? onMouse;

  /// Optional quick switch between direct touch mode and trackpad/mouse cursor mode (used by RDP).
  final bool? touchMode;
  final VoidCallback? onToggleTouchMode;

  const SessionButtons(
      {super.key,
      this.onKeyboard,
      this.onScroll,
      this.onMouse,
      this.touchMode,
      this.onToggleTouchMode,
      required this.onMenu});

  @override
  State<SessionButtons> createState() => _SessionButtonsState();
}

class _SessionButtonsState extends State<SessionButtons> {
  static const _size = 44.0;

  /// Share of the free room, so that it stays in place when the screen turns.
  static Offset _place = const Offset(1, 0.6);
  static bool _mouse = false;

  bool get _hasMouse => widget.onScroll != null && widget.onMouse != null;
  bool get _hasMode => widget.onToggleTouchMode != null;

  String _tr(String key) {
    try {
      return translate(key);
    } catch (_) {
      return key;
    }
  }

  Widget _button(IconData icon, String tip, VoidCallback onTap,
          {bool on = false}) => Semantics(
        button: true,
        label: _tr(tip),
        child: InkResponse(
          onTap: onTap,
          radius: _size / 2,
          child: SizedBox(
            width: _size,
            height: _size,
            child: Icon(icon,
                color: on ? Colors.lightBlueAccent : Colors.white, size: 22),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Positioned.fill(
        child: LayoutBuilder(builder: (context, box) {
          final height = _size *
              (1 +
                  (widget.onKeyboard == null ? 0 : 1) +
                  (_hasMode ? 1 : 0) +
                  (_hasMouse ? 1 : 0));
          final free = Offset(box.maxWidth - _size - 8, box.maxHeight - height);
          final left = 4 + free.dx * _place.dx;
          final top = free.dy * _place.dy;
          final isTouch = widget.touchMode ?? true;
          return Stack(children: [
            if (_hasMouse && _mouse)
              Positioned(
                // On the side where there is room.
                left: _place.dx > 0.5
                    ? left - SessionMouse.width - 8
                    : left + _size + 8,
                top: (top + (height - SessionMouse.height) / 2).clamp(
                    0.0,
                    (box.maxHeight - SessionMouse.height)
                        .clamp(0.0, double.infinity)),
                child: SessionMouse(
                  onScroll: widget.onScroll!,
                  onButton: widget.onMouse!,
                  labels: [
                    _tr('mouse-left'),
                    _tr('mouse-middle'),
                    _tr('mouse-right'),
                  ],
                ),
              ),
            Positioned(
              left: left,
              top: top,
              child: GestureDetector(
                onPanUpdate: (d) => setState(() => _place = Offset(
                    (_place.dx + d.delta.dx / free.dx).clamp(0.0, 1.0),
                    (_place.dy + d.delta.dy / free.dy).clamp(0.0, 1.0))),
                child: Material(
                  color: Colors.black.withOpacity(0.45),
                  borderRadius: BorderRadius.circular(_size / 2),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    if (widget.onKeyboard != null)
                      _button(Icons.keyboard_alt_outlined, 'pc-keyboard',
                          widget.onKeyboard!),
                    if (_hasMode)
                      _button(
                        isTouch
                            ? Icons.touch_app_rounded
                            : Icons.near_me_rounded,
                        isTouch ? 'Touch mode' : 'Mouse mode',
                        widget.onToggleTouchMode!,
                        on: !isTouch,
                      ),
                    if (_hasMouse)
                      _button(Icons.mouse_outlined, 'mouse-buttons',
                          () => setState(() => _mouse = !_mouse),
                          on: _mouse),
                    _button(Icons.more_horiz, 'Menu', widget.onMenu),
                  ]),
                ),
              ),
            ),
          ]);
        }),
      );
}
