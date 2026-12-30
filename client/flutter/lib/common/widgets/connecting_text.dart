// What stands in the window while a session is on its way. A computer that is off is woken up first, which takes
// a while, and the user should know why.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/link_model.dart';

/// [device] as this one knows it right now, or null when it does not.
String connectingText(LinkDevice? device) {
  if (device == null || device.online) return 'Connecting...';
  // Phones cannot be woken over the network.
  return device.wake && device.os != kPeerPlatformAndroid
      ? 'connecting-wake'
      : 'connecting-offline';
}

class ConnectingText extends StatefulWidget {
  final String id;
  const ConnectingText(this.id, {super.key});

  @override
  State<ConnectingText> createState() => _ConnectingTextState();
}

class _ConnectingTextState extends State<ConnectingText> {
  String _text = 'Connecting...';
  Timer? _again;

  @override
  void initState() {
    super.initState();
    _look();
    _again = Timer.periodic(const Duration(seconds: 2), (_) => _look());
  }

  @override
  void dispose() {
    _again?.cancel();
    super.dispose();
  }

  /// A session window has no list of its own, so it asks.
  Future<void> _look() async {
    final status = LinkStatus(await linkModel.ask({'op': 'status'}));
    // Without an answer nothing is known about the device.
    if (!mounted || status.version == null) return;
    final text = connectingText(status.device(widget.id));
    if (text != _text) setState(() => _text = text);
  }

  @override
  Widget build(BuildContext context) => Text(translate(_text),
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 15, height: 1.35));
}
