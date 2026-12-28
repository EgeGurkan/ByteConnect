import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../models/lan_model.dart';
import '../../models/message_model.dart';
import 'dialog.dart';
import 'glass.dart';
import 'message_files.dart';

const _tag = 'device-messages';

class ChatLine {
  final bool mine;

  /// Who wrote it, where more than two talk.
  final String? name;
  final DateTime at;
  final String text;

  /// Why the other side does not have it, or null.
  final String? state;
  final MessageReceipt? receipt;
  final MessageFile? file;

  /// How much of the file the other side has, in percent.
  final int? sent;
  final VoidCallback? onFile;
  const ChatLine(this.mine, this.at, this.text,
      {this.name, this.state, this.receipt, this.file, this.sent, this.onFile});
}

void showDeviceMessages(String id) {
  _showChat(
      onOpen: () {
        messageModel.openChat = id;
        messageModel.markRead(id);
      },
      title: messageModel.nameOf(id),
      icon: Icons.chat_bubble_outline_rounded,
      empty: 'no-messages-tip',
      lines: () => [
            for (final m in messageModel.chats[id] ?? const <DeviceMessage>[])
              ChatLine(m.mine, m.at, m.text,
                  state: messageModel.stateOf(m),
                  receipt: messageModel.receiptOf(m),
                  file: m.file,
                  sent: messageModel.sending[m.id],
                  onFile: () async => _tell(await openMessageFile(m)))
          ],
      send: (text) => messageModel.send(id, text),
      sendFile: (path) => messageModel.sendFile(id, path),
      clear: () => messageModel.clear(id),
      onClose: () {
        if (messageModel.openChat == id) messageModel.openChat = null;
      });
}

/// Everybody in a room of the LAN bridge.
void showRoomChat(String rid) {
  _showChat(
      onOpen: () {
        lanModel.openChat = rid;
        lanModel.markChatRead(rid);
      },
      title: lanModel.status.value.room(rid)?.name ?? '',
      icon: Icons.forum_outlined,
      empty: 'no-room-messages-tip',
      lines: () => [
            for (final m in lanModel.chats[rid] ?? const <RoomMessage>[])
              ChatLine(m.mine, m.at, m.text, name: m.name)
          ],
      send: (text) => lanModel.say(rid, text),
      onClose: () {
        if (lanModel.openChat == rid) lanModel.openChat = null;
      });
}

/// Tells the open chat that it is gone, however it went: the button, a click beside it, or another
/// chat in its place.
VoidCallback? _leaveChat;

/// Such as that a file was saved. A notice of the app would be behind the chat.
final _note = ''.obs;
Timer? _noteEnd;

void _tell(String? text) {
  if (text == null || text.isEmpty) return;
  _note.value = text;
  _noteEnd?.cancel();
  _noteEnd = Timer(const Duration(seconds: 4), () => _note.value = '');
}

void _showChat({
  required VoidCallback onOpen,
  required String title,
  required IconData icon,
  required String empty,
  required List<ChatLine> Function() lines,
  required Future<String?> Function(String) send,
  Future<String?> Function(String path)? sendFile,
  Future<void> Function()? clear,
  required VoidCallback onClose,
}) {
  final input = TextEditingController();
  final focus = FocusNode();
  final error = ''.obs;
  final sending = false.obs;
  _note.value = '';
  _leaveChat?.call();
  gFFI.dialogManager.dismissByTag(_tag);
  late final VoidCallback gone;
  gone = () {
    if (_leaveChat != gone) return;
    _leaveChat = null;
    onClose();
  };
  _leaveChat = gone;
  onOpen();

  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      if (sending.value || input.text.trim().isEmpty) return;
      sending.value = true;
      error.value = await send(input.text) ?? '';
      sending.value = false;
      if (error.isEmpty) input.clear();
      focus.requestFocus();
    }

    /// Also with what was dropped on the chat.
    attach(Future<String?> Function(Future<String?> Function(String)) work) async {
      if (sending.value || sendFile == null) return;
      sending.value = true;
      try {
        error.value = await work(sendFile) ?? '';
      } catch (e) {
        error.value = '${translate('files-not-sent')}: $e';
      } finally {
        sending.value = false;
      }
    }

    final g = Glass.of(context);
    return CustomAlertDialog(
      title: Row(children: [
        Icon(icon, size: 20, color: g.accent),
        const SizedBox(width: 10),
        Expanded(
            child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis)),
        if (clear != null)
          Obx(() => lines().isEmpty
              ? const SizedBox.shrink()
              : GlassIconButton(
                  icon: Icons.delete_outline_rounded,
                  iconSize: 18,
                  tooltip: translate('Clear chat'),
                  onPressed: () => deleteConfirmDialog(
                      clear, '${translate('Clear chat')}: $title'))),
        GlassIconButton(
            icon: Icons.close_rounded,
            tooltip: translate('Close'),
            onPressed: close),
      ]),
      contentBoxConstraints: const BoxConstraints(maxWidth: 440),
      content: _dropZone(
        onDrop: sendFile == null
            ? null
            : (paths) => attach((send) => sendAll(paths, send)),
        child: Column(children: [
          Expanded(child: Obx(() => _list(context, lines(), empty))),
          Obx(() {
            final text = error.isEmpty ? _note.value : error.value;
            if (text.isEmpty) return const SizedBox(height: 10);
            return Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(text,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 13,
                        color: error.isEmpty ? g.text : Glass.error)));
          }),
          Row(children: [
            if (sendFile != null) ...[
              Obx(() => GlassIconButton(
                  size: 42,
                  iconSize: 20,
                  icon: Icons.attach_file_rounded,
                  tooltip: translate('Send file'),
                  onPressed: sending.value ? null : () => attach(pickAndSend))),
              const SizedBox(width: 4),
            ],
            Expanded(
              child: TextField(
                controller: input,
                focusNode: focus,
                autofocus: true,
                minLines: 1,
                maxLines: 3,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => submit(),
                inputFormatters: [
                  LengthLimitingTextInputFormatter(MessageModel.maxLength)
                ],
                decoration:
                    InputDecoration(hintText: translate('Write a message')),
              ).workaroundFreezeLinuxMint(),
            ),
            const SizedBox(width: 8),
            Obx(() => GlassIconButton(
                size: 42,
                iconSize: 20,
                filled: true,
                icon: Icons.send_rounded,
                color: g.accent,
                tooltip: translate('Send'),
                onPressed: sending.value ? null : submit)),
          ]),
        ]),
      ),
      onSubmit: submit,
      onCancel: close,
    );
  }, tag: _tag, clickMaskDismiss: true, backDismiss: true).then((_) => gone());
}

Widget _dropZone(
    {required Widget child, void Function(List<String>)? onDrop}) {
  final box = SizedBox(width: 440, height: 380, child: child);
  if (!isDesktop || onDrop == null) return box;
  return DropTarget(
    onDragDone: (d) => onDrop([
      for (final f in d.files)
        if (FileSystemEntity.isFileSync(f.path)) f.path
    ]),
    child: box,
  );
}

/// The devices with their last message, the newest on top. A tap opens the messages.
class DeviceChats extends StatelessWidget {
  const DeviceChats({super.key});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Obx(() {
      final last = {
        for (final c in messageModel.chats.entries)
          if (c.value.isNotEmpty) c.key: c.value.last
      };
      final ids = {
        ...last.keys.toList()
          ..sort((a, b) => last[b]!.at.compareTo(last[a]!.at)),
        for (final p in gFFI.groupModel.peers) p.id
      }.toList();
      // The rows are built later, where nothing sees that they need this.
      final unread = Map.of(messageModel.unread);
      if (ids.isEmpty) {
        return Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.chat_outlined, size: 40, color: g.textDim),
            const SizedBox(height: 14),
            Text(translate('session-chat-tip'),
                textAlign: TextAlign.center,
                style: TextStyle(color: g.textDim, height: 1.5)),
          ]).marginSymmetric(horizontal: 32),
        );
      }
      return ListView.separated(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        itemCount: ids.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (context, i) => _device(g, ids[i], last[ids[i]], unread[ids[i]] ?? 0),
      );
    });
  }

  Widget _device(Glass g, String id, DeviceMessage? last, int count) {
    final text = last == null
        ? translate('no-messages-tip').split('\n').first
        : last.summary;
    return GlassPanel(
      padding: EdgeInsets.zero,
      child: Material(
        color: Colors.transparent,
        child: ListTile(
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(concentricRadius(
            outerRadius: kGlassRadius,
            padding: 0,
            outerBorder: 1,
            ownRadius: kGlassRadius,
          ))),
          onTap: () => showDeviceMessages(id),
          leading: Icon(Icons.chat_bubble_outline_rounded, color: g.accent),
          title: Text(messageModel.nameOf(id),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontWeight: FontWeight.w600, color: g.text)),
          subtitle: Text(text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  color: count > 0 ? g.text : g.textDim,
                  fontWeight: count > 0 ? FontWeight.w600 : null)),
          trailing: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (last != null)
                  Text(_timeOf(last.at),
                      style: TextStyle(fontSize: 12, color: g.textDim)),
                if (count > 0)
                  Container(
                    margin: const EdgeInsets.only(top: 4),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(
                        color: Glass.error,
                        borderRadius: BorderRadius.circular(9)),
                    child: Text(count > 99 ? '99+' : '$count',
                        style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: Colors.white)),
                  ),
              ]),
        ),
      ),
    );
  }
}

/// The time, with the date in front when it was not today.
String _timeOf(DateTime at) {
  two(int n) => n.toString().padLeft(2, '0');
  final now = DateTime.now();
  final time = '${two(at.hour)}:${two(at.minute)}';
  final today = at.day == now.day && now.difference(at).inHours < 24;
  return today ? time : '${two(at.day)}.${two(at.month)} $time';
}

Widget _list(BuildContext context, List<ChatLine> all, String empty) {
  final g = Glass.of(context);
  if (all.isEmpty) {
    return Center(
        child: Text(translate(empty),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, height: 1.45, color: g.textDim)));
  }
  return ListView.builder(
    reverse: true,
    itemCount: all.length,
    itemBuilder: (context, i) {
      final n = all.length - 1 - i;
      final m = all[n];
      final color = m.mine ? Colors.white : g.text;
      // The name once above what the same person wrote in a row.
      final showName = !m.mine &&
          m.name != null &&
          (n == 0 || all[n - 1].mine || all[n - 1].name != m.name);
      return Align(
        alignment: m.mine ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 320),
          margin: const EdgeInsets.only(top: 6, right: 4),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 7),
          decoration: BoxDecoration(
            color: m.mine ? MyTheme.button : g.control,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment:
                m.mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              if (showName)
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Text(m.name!,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: g.accent)),
                ),
              if (m.file != null)
                _fileOf(m, color)
              else
                SelectableText(m.text,
                    style: TextStyle(fontSize: 14, height: 1.35, color: color)),
              const SizedBox(height: 2),
              Text.rich(
                  TextSpan(children: [
                    TextSpan(
                        text: [
                      _timeOf(m.at),
                      if (m.sent != null)
                        '%${m.sent}'
                      else if (m.state != null)
                        translate(m.state!)
                      else if (m.receipt != null)
                        translate('message-${m.receipt!.name}'),
                    ].join(' · ')),
                    if (m.receipt != null && m.sent == null)
                      WidgetSpan(
                        alignment: PlaceholderAlignment.middle,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: Icon(
                              m.receipt == MessageReceipt.sent
                                  ? Icons.done_rounded
                                  : Icons.done_all_rounded,
                              size: 14,
                              color: m.receipt == MessageReceipt.read
                                  ? const Color(0xFF8FF0C0)
                                  : color.withOpacity(0.75)),
                        ),
                      ),
                  ]),
                  textAlign: m.mine ? TextAlign.end : TextAlign.start,
                  style:
                      TextStyle(fontSize: 11, color: color.withOpacity(0.75))),
            ],
          ),
        ),
      );
    },
  );
}

/// A file in a chat. A tap saves it.
Widget _fileOf(ChatLine m, Color color) => InkWell(
      onTap: m.onFile,
      child: Tooltip(
        message: translate('Save'),
        waitDuration: const Duration(milliseconds: 600),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.insert_drive_file_rounded, size: 28, color: color),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(m.file!.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 14,
                          height: 1.3,
                          fontWeight: FontWeight.w600,
                          color: color)),
                  Text(readableFileSize(m.file!.size.toDouble()),
                      style: TextStyle(
                          fontSize: 12, color: color.withOpacity(0.75))),
                ]),
          ),
        ]),
      ),
    );
