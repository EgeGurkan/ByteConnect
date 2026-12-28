// A TV has a remote with four arrows and OK, and no touch screen. Flutter goes from button to button with
// the arrows by itself. What is missing is here: a way out of a text field, and a frame that shows where
// one is.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../common.dart';
import '../common/widgets/glass.dart';
import '../common/widgets/rdp_page.dart';
import '../models/state_model.dart';

bool isTv = false;

Future<void> initTv() async {
  isTv = await gFFI.invokeMethod('is_tv');
  if (isTv) useRemoteKeys();
}

/// Apart from [initTv] for the tests.
void useRemoteKeys() {
  isTv = true;
  FocusManager.instance.highlightStrategy =
      FocusHighlightStrategy.alwaysTraditional;
  FocusManager.instance.addEarlyKeyEventHandler(_onKey);
  FocusManager.instance.addListener(_passTexts);
}

/// A text that can be marked with a mouse takes the focus too, and keeps the arrows. There is nothing to
/// do with it on a TV, so the next button gets it.
void _passTexts() {
  final focus = FocusManager.instance.primaryFocus;
  final text = focus?.context?.findAncestorStateOfType<SelectableRegionState>();
  if (text == null || text.widget.focusNode != focus) return;
  focus!.skipTraversal = true;
  focus.nextFocus();
}

/// In a session the keys belong to the other computer, but not in the dialogs above it.
bool _inSession(BuildContext? context) =>
    context?.findAncestorWidgetOfExactType<CustomAlertDialog>() == null &&
    (!stateGlobal.isInMainPage ||
        context?.findAncestorWidgetOfExactType<RdpPage>() != null);

final _ways = {
  LogicalKeyboardKey.arrowUp: TraversalDirection.up,
  LogicalKeyboardKey.arrowDown: TraversalDirection.down,
  LogicalKeyboardKey.arrowLeft: TraversalDirection.left,
  LogicalKeyboardKey.arrowRight: TraversalDirection.right,
};

/// A text field keeps the arrows for its cursor, and nobody would ever get out of it.
KeyEventResult _onKey(KeyEvent event) {
  final focus = FocusManager.instance.primaryFocus;
  final field = focus?.context?.findAncestorStateOfType<EditableTextState>();
  if (event is KeyUpEvent || field == null || _inSession(focus!.context)) {
    return KeyEventResult.ignored;
  }
  if (event.logicalKey == LogicalKeyboardKey.select) {
    field.requestKeyboard();
    return KeyEventResult.handled;
  }
  final way = _ways[event.logicalKey];
  if (way == null) return KeyEventResult.ignored;
  final value = field.textEditingValue, at = value.selection.extentOffset;
  final inside = way == TraversalDirection.left && at > 0 ||
      way == TraversalDirection.right && at >= 0 && at < value.text.length;
  if (inside) return KeyEventResult.ignored;
  return focus.focusInDirection(way)
      ? KeyEventResult.handled
      : KeyEventResult.ignored;
}

/// Draws a frame around whatever the remote is on, whichever widget it is.
class RemoteFrame extends StatefulWidget {
  final Widget child;
  const RemoteFrame({super.key, required this.child});

  @override
  State<RemoteFrame> createState() => _RemoteFrameState();
}

class _RemoteFrameState extends State<RemoteFrame> {
  Rect? _at;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_later);
    // A list may move under the frame.
    _timer = Timer.periodic(const Duration(milliseconds: 200), (_) => _look());
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_later);
    _timer?.cancel();
    super.dispose();
  }

  void _later() =>
      WidgetsBinding.instance.addPostFrameCallback((_) => _look());

  void _look() {
    if (!mounted) return;
    final at = _place();
    if (at != _at) setState(() => _at = at);
  }

  Rect? _place() {
    final focus = FocusManager.instance.primaryFocus;
    final box = focus?.context?.findRenderObject();
    if (focus == null ||
        focus is FocusScopeNode ||
        box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        _inSession(focus.context)) {
      return null;
    }
    final own = context.findRenderObject();
    if (own is! RenderBox || !own.hasSize) return null;
    final at = MatrixUtils.transformRect(
        box.getTransformTo(own), Offset.zero & box.size);
    final all = Offset.zero & own.size;
    // Something that only listens to keys may be as big as the page.
    final whole = at.width > all.width * 0.95 && at.height > all.height * 0.6;
    return whole || !at.overlaps(all) ? null : at.inflate(3).intersect(all);
  }

  @override
  Widget build(BuildContext context) {
    final at = _at;
    return Stack(textDirection: TextDirection.ltr, children: [
      widget.child,
      if (at != null)
        Positioned.fromRect(
          rect: at,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Glass.of(context).accent, width: 3),
              ),
            ),
          ),
        ),
    ]);
  }
}
