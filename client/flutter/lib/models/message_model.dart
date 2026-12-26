import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';

import '../common.dart';
import '../common/widgets/device_messages.dart';
import '../common/widgets/floating_notice.dart';
import 'link_model.dart';
import 'platform_model.dart';

class DeviceMessage {
  final int id;
  final DateTime at;
  final String text;

  /// Written on this device.
  final bool mine;
  const DeviceMessage(this.id, this.at, this.text, {this.mine = false});
}

/// Messages with other devices. They go from one device to the other and nowhere else. A message to a
/// device that is off waits here until the two meet.
class MessageModel {
  static const _optionRead = 'own-messages-read';
  static const maxLength = 4000;

  /// By the ID of the other device.
  final chats = <String, List<DeviceMessage>>{}.obs;
  final unread = <String, int>{}.obs;

  /// The own messages that have not arrived: still waiting, or not wanted there.
  final waiting = <int>{}.obs;
  final refused = <int>{}.obs;

  int get unreadSum => unread.values.fold(0, (a, b) => a + b);

  /// The device whose messages are on the screen.
  String? openChat;
  int _last = 0;
  bool _loaded = false;

  int get _read => int.tryParse(bind.mainGetLocalOption(key: _optionRead)) ?? 0;

  Future<void> pull() async {
    // Another ID there, or removed: the core sorts the chats by the present devices.
    if (linkModel.status.version != null &&
        chats.keys.any((other) => linkModel.status.device(other) == null)) {
      _last = 0;
      _loaded = false;
      chats.clear();
      unread.clear();
    }
    final reply = await linkModel.ask({'op': 'messages', 'after': _last});
    if (reply['ok'] != true) return;
    _put(waiting, reply['waiting']);
    _put(refused, reply['refused']);
    // The ones from before the start are shown as unread, without a sound.
    final notify = _loaded;
    _loaded = true;
    for (final m in reply['data'] as List) {
      await _add(m, notify: notify);
    }
  }

  static void _put(RxSet<int> set, dynamic list) {
    final now = {
      for (final n in list is List ? list : const [])
        if (n is int) n
    };
    if (setEquals(set.toSet(), now)) return;
    set.clear();
    set.addAll(now);
  }

  Future<void> _add(Map<String, dynamic> m, {required bool notify}) async {
    final id = m['id'] as int;
    if (id <= _last) return;
    _last = id;
    final other = m['with'] as String, text = m['text'] as String;
    final mine = m['mine'] == true;
    // One that waited on the other device comes later than newer ones.
    chats[other] = [
      ...?chats[other],
      DeviceMessage(
          id, DateTime.fromMillisecondsSinceEpoch((m['at'] as int) * 1000), text,
          mine: mine)
    ]..sort((a, b) => a.at.compareTo(b.at));
    if (mine || id <= _read) return;
    if (openChat == other) {
      markRead(other);
      return;
    }
    unread[other] = (unread[other] ?? 0) + 1;
    if (notify) {
      await notifyUser(nameOf(other), text, () => showDeviceMessages(other));
    }
  }

  /// Empties a chat on this device.
  Future<void> clear(String id) async {
    await linkModel.ask({'op': 'clear', 'id': id});
    chats.remove(id);
    markRead(id);
    await pull();
  }

  void markRead(String other) {
    unread.remove(other);
    if (unread.isEmpty && _last > _read) {
      bind.mainSetLocalOption(key: _optionRead, value: '$_last');
    }
  }

  String nameOf(String id) => linkModel.status.device(id)?.title ?? id;

  /// A message needs a moment to a device that is on. Only what takes longer is waiting.
  static const _onItsWay = Duration(seconds: 6);

  /// Where one of the own messages is that has not arrived, or null.
  String? stateOf(DeviceMessage m) {
    if (refused.contains(m.id)) return 'message-refused';
    return waiting.contains(m.id) &&
            DateTime.now().difference(m.at) > _onItsWay
        ? 'message-waiting'
        : null;
  }

  /// Returns an error message, or null when the message is on its way.
  Future<String?> send(String to, String text) async {
    text = text.trim();
    if (text.isEmpty) return null;
    final reply = await linkModel.ask({'op': 'send', 'to': to, 'text': text});
    if (reply['ok'] != true) return translate(reply['error'] ?? 'Failed');
    await pull();
    Timer(_onItsWay + const Duration(seconds: 1), waiting.refresh);
    return null;
  }

  /// One that the user added, or that there was a session with.
  bool canMessage(String id) => linkModel.status.device(id) != null;
}

final messageModel = MessageModel();

VoidCallback? _onNotification;
bool _listens = false;

/// A sound and a notification. When the GUI is open on desktop, shows a ByteNotes-style floating
/// popup centered over the sidebar (pausing on hover); when hidden/unfocused, also sends a system
/// notification. On mobile, shows the compact floating popup while in the foreground.
Future<void> notifyUser(String name, String text, VoidCallback onTap,
    {bool event = false}) async {
  if (isWindows && !_listens) {
    _listens = true;
    platformFFI.registerEventHandler('notification_clicked', 'messages',
        (_) async => _onNotification?.call());
  }
  _onNotification = onTap;
  if (isDesktop) {
    final visible =
        await windowManager.isVisible() && !await windowManager.isMinimized();
    final focused = visible && await windowManager.isFocused();
    if (visible && floatingNotices.hostMounted) {
      floatingNotices.show(
        title: name,
        message: text,
        duration: const Duration(seconds: 5),
        onTap: onTap,
      );
    }
    if (isWindows) {
      focused
          ? bind.mainSetCommon(key: 'sound', value: '')
          : bind.mainSetCommon(key: 'notify', value: jsonEncode([name, text]));
    }
    return;
  }
  final inFront =
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  if (inFront && floatingNotices.hostMounted) {
    floatingNotices.show(
      title: name,
      message: text,
      duration: const Duration(seconds: 5),
      onTap: onTap,
    );
  }
  if (isAndroid) {
    inFront
        ? gFFI.invokeMethod('message_sound')
        : gFFI.invokeMethod('notify_message', [name, text, event ? text : '']);
  }
}
