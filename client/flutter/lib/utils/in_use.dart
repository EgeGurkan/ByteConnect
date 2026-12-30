// An update closes the app for a moment. It waits while somebody works with it.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

import '../common.dart';
import '../consts.dart';
import '../models/call_model.dart';
import '../models/cast_model.dart';
import '../models/link_model.dart';
import '../models/message_model.dart';
import 'multi_window_manager.dart';

const _after = Duration(seconds: 30);
DateTime _touched = DateTime(2000);

/// Whether an update would disturb: a call, an open chat, a file on its way, an active cast,
/// an open desktop session window, or the user clicked or typed within the last half a minute.
bool appInUse() =>
    callModel.active != null ||
    callModel.ring.value != null ||
    callModel.openChat.value != null ||
    castModel.state.value.running ||
    (isDesktop &&
        rustDeskWinManager.getActiveWindows().any((id) => id != kMainWindowId)) ||
    filesInHand > 0 ||
    messageModel.sending.isNotEmpty ||
    DateTime.now().difference(_touched) < _after;

void startInUse() {
  touch() => _touched = DateTime.now();
  GestureBinding.instance.pointerRouter.addGlobalRoute((e) {
    if (e is PointerDownEvent || e is PointerScrollEvent) touch();
  });
  HardwareKeyboard.instance.addHandler((_) {
    touch();
    return false;
  });
  // On Windows the service installs, and it does not see the window.
  if (!isWindows) return;
  Timer.periodic(const Duration(seconds: 4), (_) {
    if (appInUse()) linkModel.ask({'op': 'in-use', 'ms': 12000});
  });
}