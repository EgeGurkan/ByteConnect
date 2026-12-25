import 'package:flutter/material.dart';

import '../../common.dart';

/// The two small buttons on the full-screen picture. They can be dragged away from what they cover.
class SessionButtons extends StatefulWidget {
  final VoidCallback? onKeyboard;
  final VoidCallback onMenu;

  const SessionButtons({super.key, this.onKeyboard, required this.onMenu});

  @override
  State<SessionButtons> createState() => _SessionButtonsState();
}

class _SessionButtonsState extends State<SessionButtons> {
  static const _size = 44.0;

  /// Share of the free room, so that it stays in place when the screen turns.
  static Offset _place = const Offset(1, 0.6);

  Widget _button(IconData icon, String tip, VoidCallback onTap) => Semantics(
        button: true,
        label: translate(tip),
        child: InkResponse(
          onTap: onTap,
          radius: _size / 2,
          child: SizedBox(
            width: _size,
            height: _size,
            child: Icon(icon, color: Colors.white, size: 22),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Positioned.fill(
        child: LayoutBuilder(builder: (context, box) {
          final height = widget.onKeyboard == null ? _size : _size * 2;
          final free = Offset(box.maxWidth - _size - 8, box.maxHeight - height);
          return Stack(children: [
            Positioned(
              left: 4 + free.dx * _place.dx,
              top: free.dy * _place.dy,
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
                    _button(Icons.more_horiz, 'Menu', widget.onMenu),
                  ]),
                ),
              ),
            ),
          ]);
        }),
      );
}
