// The edges and the bar of the main window. They lie above everything that the app opens, so the window can
// also be moved and get another size while a dialog is open.

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/platform_model.dart';
import '../../models/state_model.dart';
import 'tabbar_widget.dart';

/// Counts the dialogs that are pages of Flutter. Those cover the whole window, also its bar.
class OpenDialogs extends NavigatorObserver {
  static final count = 0.obs;

  void _add(Route? route, int n) {
    if (route is! RawDialogRoute) return;
    // Not while the tree is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) => count.value += n);
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void didPush(Route route, Route? previousRoute) => _add(route, 1);
  @override
  void didPop(Route route, Route? previousRoute) => _add(route, -1);
  @override
  void didRemove(Route route, Route? previousRoute) => _add(route, -1);
  @override
  void didReplace({Route? newRoute, Route? oldRoute}) {
    _add(oldRoute, -1);
    _add(newRoute, 1);
  }
}

class MainWindowFrame extends StatelessWidget {
  final Widget child;
  const MainWindowFrame({super.key, required this.child});

  @override
  Widget build(BuildContext context) => Obx(() => DragToResizeArea(
        resizeEdgeSize: stateGlobal.resizeEdgeSize.value,
        enableResizeEdges: windowManagerEnableResizeEdges,
        child: Stack(children: [
          child,
          if (OpenDialogs.count.value > 0) const _Bar(),
        ]),
      ));
}

/// Takes the place of the bar below the dialog, which cannot be reached.
class _Bar extends StatefulWidget {
  const _Bar();

  @override
  State<_Bar> createState() => _BarState();
}

class _BarState extends State<_Bar> {
  var _last = 0;

  void _tap() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _last < bind.getDoubleClickTime()) {
      toggleMaximize(true).then((v) => stateGlobal.setMaximized(v));
      _last = 0;
    } else {
      _last = now;
    }
  }

  @override
  Widget build(BuildContext context) => Positioned(
        left: 0,
        right: 0,
        top: 0,
        height: kMainBarHeight,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: _tap,
          onPanStart: (_) => startDragging(true),
        ),
      );
}
