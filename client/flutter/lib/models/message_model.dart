import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';

import '../common.dart';
import '../common/widgets/device_messages.dart';
import '../common/widgets/floating_notice.dart';
import '../common/widgets/voice_message.dart';
import 'link_model.dart';
import 'platform_model.dart';

class DeviceMessage {
  final int id;
  final DateTime at;
  final String text;

  /// Written on this device.
  final bool mine;
  final MessageFile? file;

  /// Its writer wrote it anew.
  final bool edited;
  const DeviceMessage(this.id, this.at, this.text,
      {this.mine = false, this.file, this.edited = false});

  DeviceMessage.from(Map<String, dynamic> m)
      : this(
            m['id'] as int,
            DateTime.fromMillisecondsSinceEpoch((m['at'] as int) * 1000),
            m['text'] as String,
            mine: m['mine'] == true,
            file: MessageFile.from(m['file']),
            edited: m['edited'] == true);

  /// In a line of its own, such as in a notification.
  String get summary => file == null
      ? text
      : voiceLength(file) != null
          ? '🎤 ${translate('voice-message')}'
          : '📎 ${file!.name}';
}

class MessageFile {
  final String name;
  final int size;
  const MessageFile(this.name, this.size);

  static MessageFile? from(dynamic j) => j is Map
      ? MessageFile('${j['name'] ?? ''}', j['size'] is int ? j['size'] : 0)
      : null;
}

/// How far one of the own messages has come.
enum MessageReceipt { sent, received, read }

/// Files that go into the engine or out of it at the moment.
int filesInHand = 0;

Future<Map<String, dynamic>> messageFile(Map<String, dynamic> request) async {
  filesInHand++;
  try {
    final reply =
        await bind.mainGetCommon(key: 'link-file:${jsonEncode(request)}');
    return Map<String, dynamic>.from(jsonDecode(reply));
  } catch (_) {
    return {};
  } finally {
    filesInHand--;
  }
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

  /// The version of the other device takes no files, and the ones that could not be sent.
  final tooOld = <int>{}.obs;
  final lost = <int>{}.obs;

  /// The other user had them on the screen.
  final readThere = <int>{}.obs;

  /// How much of a file is there, in percent.
  final sending = <int, int>{}.obs;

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
    _put(tooOld, reply['old']);
    _put(lost, reply['lost']);
    _put(readThere, reply['read']);
    final parts = reply['sending'];
    sending.value = {
      if (parts is Map)
        for (final e in parts.entries)
          if (e.value is int) int.parse('${e.key}'): e.value
    };
    // The ones from before the start are shown as unread, without a sound.
    final notify = _loaded;
    _loaded = true;
    for (final m in reply['data'] as List) {
      await _add(m, notify: notify);
    }
    final was = _changes;
    _changes = reply['changes'];
    if (was != null && was != _changes) await _again();
  }

  /// What the core said last about changed and deleted messages.
  dynamic _changes;

  /// Something that is on the screen already was changed or deleted.
  Future<void> _again() async {
    final reply = await linkModel.ask({'op': 'messages', 'after': 0});
    if (reply['ok'] != true) return;
    final all = <String, List<DeviceMessage>>{};
    for (final m in reply['data'] as List) {
      // The new ones come with their notification.
      if (m['id'] as int > _last) continue;
      (all[m['with'] as String] ??= []).add(DeviceMessage.from(m));
    }
    for (final l in all.values) {
      l.sort((a, b) => a.at.compareTo(b.at));
    }
    chats.value = all;
    unread.value = {
      for (final e in unread.entries)
        if (all[e.key]?.where((m) => !m.mine).length case final n? when n > 0)
          e.key: min(e.value, n)
    };
  }

  /// Writes an own message anew. Without a text it goes: an own one on both devices (or only here
  /// when [here] is true), and one of the other device only here. Returns an error message or null.
  Future<String?> change(int id, String? text, {bool here = false}) async {
    final reply = await linkModel.ask({
      'op': 'change',
      'n': id,
      if (text != null) 'text': text.trim(),
      if (text == null && here) 'here': true,
    });
    if (reply['ok'] != true) return translate(reply['error'] ?? 'Failed');
    await pull();
    return null;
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
    final other = m['with'] as String;
    final message = DeviceMessage.from(m);
    // One that waited on the other device comes later than newer ones.
    chats[other] = [
      ...?chats[other],
      message
    ]..sort((a, b) => a.at.compareTo(b.at));
    if (message.mine || id <= _read) return;
    if (openChat == other && await _inFront()) {
      markRead(other);
      return;
    }
    unread[other] = (unread[other] ?? 0) + 1;
    if (notify) {
      await notifyUser(
          nameOf(other), message.summary, () => showDeviceMessages(other));
    }
  }

  /// Empties a chat on this device.
  Future<void> clear(String id) async {
    await linkModel.ask({'op': 'clear', 'id': id});
    chats.remove(id);
    markRead(id);
    await pull();
  }

  /// A chat that is open behind another window, or on a phone in the pocket, was not read.
  static Future<bool> _inFront() async => isDesktop
      ? await windowManager.isFocused() && !await windowManager.isMinimized()
      : WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  /// The user came back to the chat that was left open.
  Future<void> readOpenChat() async {
    final other = openChat;
    if (other == null || !unread.containsKey(other)) return;
    if (await _inFront() && openChat == other) markRead(other);
  }

  void markRead(String other) {
    unread.remove(other);
    // The other device hears of it.
    linkModel.ask({'op': 'read', 'id': other, 'upto': _last});
    if (unread.isEmpty && _last > _read) {
      bind.mainSetLocalOption(key: _optionRead, value: '$_last');
    }
  }

  String nameOf(String id) => linkModel.status.device(id)?.title ?? id;

  /// Of a chat inside a session. A device that is not known says only who uses it.
  String sessionNameOf(String id, String? said) =>
      linkModel.status.device(id)?.title ??
      (said == null || said.isEmpty ? id : said);

  /// A message needs a moment to a device that is on. Only what takes longer is waiting.
  static const _onItsWay = Duration(seconds: 6);

  /// Where one of the own messages is that has not arrived, or null.
  String? stateOf(DeviceMessage m) {
    if (refused.contains(m.id)) return 'message-refused';
    if (tooOld.contains(m.id)) return 'message-too-old';
    if (lost.contains(m.id)) return 'message-lost';
    return waiting.contains(m.id) &&
            DateTime.now().difference(m.at) > _onItsWay
        ? 'message-waiting'
        : null;
  }

  /// Null for what others wrote, and where [stateOf] says what is wrong.
  MessageReceipt? receiptOf(DeviceMessage m) {
    if (!m.mine || stateOf(m) != null) return null;
    if (readThere.contains(m.id)) return MessageReceipt.read;
    return waiting.contains(m.id)
        ? MessageReceipt.sent
        : MessageReceipt.received;
  }

  /// Returns an error message, or null when the file is on its way.
  Future<String?> sendFile(String to, String path) async {
    final reply = await messageFile({'do': 'put', 'to': to, 'path': path});
    if (reply['ok'] != true) return translate(reply['error'] ?? 'Failed');
    await pull();
    Timer(_onItsWay + const Duration(seconds: 1), waiting.refresh);
    return null;
  }

  /// Copies the file of a message into a folder. Returns where it is, or an error message.
  Future<({String? path, String? error})> saveFile(int id, String dir) async {
    final reply = await messageFile({'do': 'get', 'id': id, 'dir': dir});
    return reply['ok'] == true
        ? (path: reply['path'] as String?, error: null)
        : (path: null, error: translate(reply['error'] ?? 'Failed'));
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
/// [open]: nothing in it is private, so Android shows it also while the screen is shared.
Future<void> notifyUser(String name, String text, VoidCallback onTap,
    {bool event = false, bool open = false}) async {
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
        : gFFI.invokeMethod(
            'notify_message', [name, text, event ? text : '', open]);
  }
}
