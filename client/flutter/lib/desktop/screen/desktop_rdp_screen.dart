import 'dart:async';
import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';

import '../../common.dart';
import '../../common/widgets/rdp_page.dart';
import '../../consts.dart';
import '../../models/rdp_model.dart';
import '../../models/state_model.dart';
import '../../utils/multi_window_manager.dart';

/// The window of one RDP session.
class DesktopRdpScreen extends StatefulWidget {
  final Map<String, dynamic> params;
  const DesktopRdpScreen({super.key, required this.params});

  @override
  State<DesktopRdpScreen> createState() => _DesktopRdpScreenState();
}

class _DesktopRdpScreenState extends State<DesktopRdpScreen>
    with MultiWindowListener {
  late final RdpDevice? _device = RdpDevice.fromJson(widget.params['device']);

  int get _id => widget.params['windowId'] as int;
  WindowController get _window => WindowController.fromWindowId(_id);
  bool _full = false;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    DesktopMultiWindow.addListener(this);
    // Without a handler no event of the window arrives, not even that somebody closes it.
    rustDeskWinManager.setMethodHandler((call, _) async {
      final device = _device;
      if (call.method == kWindowEventGetRemoteList) {
        return _closing || device == null
            ? ''
            : jsonEncode({'key': device.key, 'title': device.title});
      }
      if (call.method != kWindowEventActiveSession) return null;
      if (_closing || call.arguments != _device?.key) return false;
      await _window.show();
      await _window.focus();
      return true;
    });
    if (_device == null) WidgetsBinding.instance.addPostFrameCallback((_) => _close());
  }

  @override
  void dispose() {
    DesktopMultiWindow.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowClose() {
    _close();
    super.onWindowClose();
  }

  Future<void> _close() async {
    if (_closing) return;
    // The page goes first: it ends the session, and nothing of it calls this window afterwards.
    setState(() => _closing = true);
    await WidgetsBinding.instance.endOfFrame;
    if (!_full) {
      await saveWindowPosition(WindowType.Rdp, windowId: _id, flush: true);
    }
    try {
      await rustDeskWinManager
          .call(WindowType.Main, kWindowEventHide, {'id': _id});
    } catch (e) {
      debugPrint('rdp window: $e');
    }
    await _window.setPreventClose(false);
    await _window.close();
  }

  Future<void> _fullscreen() async {
    _full = !_full;
    stateGlobal.fullscreen.value = _full;
    await _window.showTitleBar(!_full);
    await _window.setFullscreen(_full);
  }

  @override
  Widget build(BuildContext context) => _device == null || _closing
      ? const ColoredBox(color: Colors.black)
      : RdpPage(
          device: _device!,
          password: widget.params['password'] as String? ?? '',
          onClose: () => unawaited(_close()),
          onFullscreen: () => unawaited(_fullscreen()));
}
