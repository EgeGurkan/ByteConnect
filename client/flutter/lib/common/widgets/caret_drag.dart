import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

/// Puts the cursor where the finger is, in a one-line text box. A password or an ID is one single word,
/// and Flutter selects words: all of the text. So here
/// - a finger that rests on the text takes the cursor along, letter by letter,
/// - every tap sets the cursor, also a quick second one, and one on the handles of a selection. Those
///   cover a short password from one end to the other,
/// - every click does the same in a hidden password. Elsewhere a double click picks out a word, as people
///   know it from a mouse.
class CaretDrag extends StatefulWidget {
  final Widget child;
  const CaretDrag({super.key, required this.child});

  @override
  State<CaretDrag> createState() => _CaretDragState();
}

class _CaretDragState extends State<CaretDrag> {
  EditableTextState? _box;

  /// The text box under the finger. The frame around the text counts too, a finger is not that exact.
  static EditableTextState? _find(PointerDownEvent e) {
    final hit = HitTestResult();
    RendererBinding.instance.hitTestInView(hit, e.position, e.viewId);
    for (final entry in hit.path) {
      final target = entry.target;
      if (target is! RenderBox || !target.hasSize) continue;
      if (target.size.height > 96) return null;
      final text = _inside(target);
      if (text == null) continue;
      final box = text.textSelectionDelegate;
      final fits = box is EditableTextState &&
          box.widget.maxLines == 1 &&
          !box.widget.readOnly &&
          box.widget.enableInteractiveSelection;
      return fits ? box : null;
    }
    return null;
  }

  /// The handles of a selection lie on top of the text that they belong to.
  static EditableTextState? _underHandles(Offset at) {
    final box = FocusManager.instance.primaryFocus?.context
        ?.findAncestorStateOfType<EditableTextState>();
    if (box == null || !box.mounted || box.widget.maxLines != 1) return null;
    return _line(box).inflate(6).contains(at) ? box : null;
  }

  static Rect _line(EditableTextState box) =>
      box.renderEditable.localToGlobal(Offset.zero) & box.renderEditable.size;

  /// Nothing in it that a double tap could pick out.
  static bool _isOneWord(String text) =>
      !text.trim().contains(' ') || RegExp(r'^[\d ]*$').hasMatch(text);

  static RenderEditable? _inside(RenderObject o) {
    if (o is RenderEditable) return o;
    RenderEditable? found;
    o.visitChildren((child) => found ??= _inside(child));
    return found;
  }

  bool _touches(PointerDownEvent e) => (_box = _find(e)) != null;

  PointerDownEvent? _down;
  EditableTextState? _tapped;
  TextSelection? _before;

  /// With Shift a click selects up to there, and the right button opens the menu.
  static bool _isClick(PointerDownEvent e) =>
      e.kind == PointerDeviceKind.mouse &&
      e.buttons == kPrimaryButton &&
      !HardwareKeyboard.instance.isShiftPressed;

  /// The box in which this may become a tap or a click that sets the cursor.
  static EditableTextState? _target(PointerDownEvent e) {
    if (e.kind == PointerDeviceKind.touch) {
      final box = _find(e) ?? _underHandles(e.position);
      return box != null && _isOneWord(box.textEditingValue.text) ? box : null;
    }
    final box = _isClick(e) ? _find(e) : null;
    return box != null && box.widget.obscureText ? box : null;
  }

  void _onDown(PointerDownEvent e) {
    // A second finger is no tap.
    final box = _down != null ? null : _target(e);
    _down = e;
    _tapped = null;
    if (box == null) return;
    _tapped = box;
    // Beside the text there are buttons, such as the eye of a password. They leave the text alone, and
    // so does this.
    final line = _line(box);
    final beside =
        e.position.dx < line.left - 12 || e.position.dx > line.right + 12;
    _before = beside ? box.textEditingValue.selection : null;
  }

  void _onUp(PointerUpEvent e) {
    final down = _down, box = _tapped, before = _before;
    _down = null;
    _tapped = null;
    if (down == null || box == null) return;
    final mouse = down.kind == PointerDeviceKind.mouse;
    // A finger that rests is no tap, and a mouse that moves selects.
    if (!mouse && e.timeStamp - down.timeStamp >= _rest) return;
    if ((e.position - down.position).distance >
        (mouse ? kPrecisePointerPanSlop : kTouchSlop)) return;
    // The text box takes the tap first, and may select everything.
    Future(() {
      if (!box.mounted) return;
      final now = box.textEditingValue.selection;
      if (now.isCollapsed || now == before) return;
      box.hideToolbar(false);
      box.renderEditable.selectPositionAt(
          from: e.position, cause: SelectionChangedCause.tap);
    });
  }

  void _moveTo(Offset at) {
    final box = _box;
    if (box == null || !box.mounted) return;
    box.renderEditable
        .selectPositionAt(from: at, cause: SelectionChangedCause.drag);
    box.showMagnifier(at);
  }

  void _start(LongPressStartDetails d) {
    if (_box?.mounted != true) return;
    Feedback.forLongPress(context);
    _box!.requestKeyboard();
    _moveTo(d.globalPosition);
  }

  /// Paste and "select all" are at hand where the cursor is now.
  void _end() {
    final box = _box;
    _box = null;
    if (box == null || !box.mounted) return;
    box.hideMagnifier();
    box.showToolbar();
  }

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _onDown,
        onPointerUp: _onUp,
        onPointerCancel: (_) => _down = _tapped = null,
        child: RawGestureDetector(
          behavior: HitTestBehavior.translucent,
          excludeFromSemantics: true,
          gestures: {
            _CaretRecognizer: GestureRecognizerFactoryWithHandlers<
                    _CaretRecognizer>(
                () => _CaretRecognizer(_touches),
                (r) => r
                  ..onLongPressStart = _start
                  ..onLongPressMoveUpdate = ((d) => _moveTo(d.globalPosition))
                  ..onLongPressEnd = ((_) => _end()))
          },
          child: widget.child,
        ),
      );
}

const _rest = Duration(milliseconds: 300);

/// Comes before the long press of the text box itself, and stays out of everything else.
class _CaretRecognizer extends LongPressGestureRecognizer {
  final bool Function(PointerDownEvent) touches;
  _CaretRecognizer(this.touches)
      : super(
            duration: _rest,
            supportedDevices: {PointerDeviceKind.touch});

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      super.isPointerAllowed(event) && touches(event);
}
