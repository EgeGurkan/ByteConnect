import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:back_button_interceptor/back_button_interceptor.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/call_model.dart';
import '../../models/lan_model.dart';
import '../../models/link_model.dart';
import '../../models/message_model.dart';
import '../../utils/tv.dart';
import 'call_view.dart';
import 'chats.dart';
import 'dialog.dart';
import 'emoji_panel.dart';
import 'glass.dart';
import 'message_files.dart';
import 'voice_message.dart';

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

  /// The same line has the same one always.
  final String id;

  /// Brings the file into a folder, once it is on this device.
  final SaveTo? save;

  /// How much of the file is on this device in percent, or null when it is all there.
  final int? came;

  /// Its writer wrote it anew.
  final bool edited;

  /// Writes it anew, or deletes it for everybody when there is no text. Returns an error message or null.
  final Future<String?> Function(String? text)? change;

  /// Deletes this message on this device only. Returns an error message or null.
  final Future<String?> Function()? deleteHere;

  /// The others do not hear of a change any more.
  final bool onlyHere;

  /// Centered system notice (e.g. a member leaving the conversation).
  final bool system;
  const ChatLine(this.mine, this.at, this.text,
      {this.name,
      this.state,
      this.receipt,
      this.file,
      this.sent,
      this.onFile,
      this.id = '',
      this.save,
      this.came,
      this.edited = false,
      this.change,
      this.deleteHere,
      this.onlyHere = false,
      this.system = false});
}

void showDeviceMessages(String id) {
  final node = linkModel.status.device(id)?.node ?? '';
  _showChat(
      place: node.isEmpty ? null : CallPlace.device(node),
      onOpen: () {
        messageModel.openChat = id;
        messageModel.markRead(id);
      },
      title: () => messageModel.nameOf(id),
      actions: () => deviceChatActions(id),
      icon: Icons.chat_bubble_outline_rounded,
      empty: 'no-messages-tip',
      lines: () => [
            for (final m in messageModel.chats[id] ?? const <DeviceMessage>[])
              ChatLine(m.mine, m.at, m.text,
                  state: messageModel.stateOf(m),
                  receipt: messageModel.receiptOf(m),
                  file: m.file,
                  sent: messageModel.sending[m.id],
                  id: '$id ${m.id} ${m.at.millisecondsSinceEpoch}',
                  save: (dir) => messageModel.saveFile(m.id, dir),
                  edited: m.edited,
                  change: (text) => messageModel.change(m.id, text),
                  deleteHere: () => messageModel.change(m.id, null, here: true),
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
  int? came(RoomMessage m) {
    final n = lanModel.status.value.room(rid)?.files['${m.id}'];
    return n is int ? n : null;
  }

  LanRoom? room() => lanModel.status.value.room(rid);
  final group = room()?.isGroup ?? false;
  _showChat(
      place: CallPlace.room(rid),
      onOpen: () {
        lanModel.openChat = rid;
        lanModel.markChatRead(rid);
      },
      title: () => room()?.name ?? '',
      actions: () => room() == null ? const [] : roomChatActions(room()!),
      closed: () => room()?.over ?? group ? 'group-over' : null,
      icon: group ? Icons.group_rounded : Icons.forum_outlined,
      empty: group ? 'no-group-messages-tip' : 'no-room-messages-tip',
      lines: () => [
            for (final m in lanModel.chats[rid] ?? const <RoomMessage>[])
              ChatLine(m.mine, m.at, m.displayText,
                  name: m.name,
                  file: m.file,
                  came: m.file == null ? null : came(m),
                  id: '$rid ${m.id} ${m.at.millisecondsSinceEpoch}',
                  save: (dir) => lanModel.saveFile(rid, m.id, dir),
                  edited: m.edited,
                  change: m.isSystem
                      ? null
                      : (text) => lanModel.change(rid, m, text),
                  deleteHere: m.isSystem
                      ? null
                      : () => lanModel.change(rid, m, null, here: true),
                  onlyHere: room()?.over ?? false,
                  system: m.isSystem,
                  onFile: () async {
                    final n = came(m);
                    _tell(n != null
                        ? translate(n < 0 ? 'file-gone' : 'file-on-its-way')
                        : await openMessageFile(
                            DeviceMessage(m.id, m.at, '', file: m.file),
                            save: (dir) => lanModel.saveFile(rid, m.id, dir)));
                  })
          ],
      send: (text) => lanModel.say(rid, text),
      sendFile: (path) => lanModel.sendFile(rid, path),
      clear: () => lanModel.clearChat(rid),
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

/// The chat that is on the screen, whichever it is.
void closeChat() => gFFI.dialogManager.dismissByTag(_tag);

void _tell(String? text) {
  if (text == null || text.isEmpty) return;
  _note.value = text;
  _noteEnd?.cancel();
  _noteEnd = Timer(const Duration(seconds: 4), () => _note.value = '');
}

/// How large the chat is, and how far it stays away from the edges. It takes nearly the whole window, with
/// the same margin at the sides and below. On a phone that is a narrow one, because every dot counts there.
({double width, double height, EdgeInsets margin, bool wide, bool pictures})
    _shape(BuildContext context, CallPlace? place) {
  final media = MediaQuery.of(context), all = media.size;
  final inCall = place != null && callModel.isActive(place);
  final pictures = inCall && callModel.pictures > 0;
  final keyboard = media.viewInsets.bottom;
  if (callPopup) {
    final high = all.height - keyboard - (all.height < 600 ? 150 : 200);
    return (
      width: 440,
      height:
          max(120, pictures ? high : min(high, inCall ? 560.0 : 400.0)),
      margin: all.width < 520
          ? const EdgeInsets.symmetric(horizontal: 10, vertical: 16)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      wide: false,
      pictures: pictures
    );
  }
  final narrow = all.width < 700;
  // The line for the gestures of a tablet widens all of them, the buttons of an older one only the lower.
  final edge = narrow ? 8.0 : max(14.0, min(media.padding.bottom, 32.0));
  final margin = EdgeInsets.fromLTRB(
      max(edge, media.padding.left),
      isDesktop ? edge : max(edge, media.padding.top + 6),
      max(edge, media.padding.right),
      max(edge, media.padding.bottom));
  final title = MyTheme.dialogTitlePadding(),
      inside = MyTheme.dialogContentPadding(actions: false);
  return (
    width: (all.width - margin.horizontal - inside.horizontal).floorToDouble(),
    height: max(
        120,
        (all.height -
                (isDesktop ? kMainBarHeight : 0) -
                keyboard -
                margin.vertical -
                title.vertical -
                _titleHeight -
                inside.vertical)
            .floorToDouble()),
    margin: margin,
    wide: pictures && !narrow,
    pictures: pictures
  );
}

const _titleHeight = 34.0;

void _showChat({
  required CallPlace? place,
  required VoidCallback onOpen,
  required String Function() title,
  required List<ChatAction> Function() actions,

  /// Why nobody can write here any more, or null.
  String? Function()? closed,
  required IconData icon,
  required String empty,
  required List<ChatLine> Function() lines,
  required Future<String?> Function(String) send,
  Future<String?> Function(String path)? sendFile,
  Future<void> Function()? clear,
  required VoidCallback onClose,
}) {
  final input = EmojiController();
  final focus = FocusNode();
  final error = ''.obs;
  final sending = false.obs;
  final emoji = false.obs;
  final voice = VoiceRecorder();
  // The message that is written anew at the moment.
  final editing = Rxn<ChatLine>();
  Worker? watch;
  Object? shown;
  _note.value = '';
  _leaveChat?.call();
  gFFI.dialogManager.dismissByTag(_tag);
  late final VoidCallback gone;
  gone = () {
    if (_leaveChat != gone) return;
    _leaveChat = null;
    watch?.dispose();
    voice.cancel();
    voicePlayer.stop();
    BackButtonInterceptor.removeByName('chat-emoji');
    if (callModel.openChat.value == place) callModel.openChat.value = null;
    onClose();
  };
  _leaveChat = gone;
  // Back puts the emojis away first, and only then the chat.
  BackButtonInterceptor.removeByName('chat-emoji');
  BackButtonInterceptor.add((taken, _) {
    if (taken || !emoji.value) return taken;
    emoji.value = false;
    return true;
  }, name: 'chat-emoji', zIndex: 5);
  onOpen();
  callModel.openChat.value = place;

  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      if (sending.value || input.text.trim().isEmpty) return;
      sending.value = true;
      final old = editing.value;
      error.value =
          await (old == null ? send(input.text) : old.change!(input.text)) ?? '';
      sending.value = false;
      if (error.isEmpty) {
        input.clear();
        editing.value = null;
      }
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

    final shape = _shape(context, place);
    shown = shape;
    watch ??= ever(callModel.changes, (_) {
      // The size of the dialog is only chosen here.
      if (context.mounted && _shape(context, place) != shown) setState(() {});
    });
    call(String? e) => error.value = e ?? '';
    final narrow = MediaQuery.of(context).size.width < 520;

    final g = Glass.of(context);
    // Looks at the rooms also where the answer does not depend on them.
    String? isClosed() {
      lanModel.status.value;
      return closed?.call();
    }

    /// The bin, where there is something to throw away.
    List<ChatAction> tidy() => [
          if (clear != null && lines().isNotEmpty)
            (
              Icons.delete_outline_rounded,
              'Clear chat',
              () => deleteConfirmDialog(
                  clear, '${translate('Clear chat')}: ${title()}')
            )
        ];
    final talk = Column(children: [
      if (place != null)
        Obx(() => isClosed() != null
            ? const SizedBox.shrink()
            : ConstrainedBox(
                constraints: BoxConstraints(maxHeight: shape.height * 0.66),
                child: SingleChildScrollView(
                    child: CallPanel(place, call, flat: shape.width >= 700)),
              )),
      Expanded(
          child: Obx(() => chatLines(context, lines(), empty, (m) {
                editing.value = m;
                input.text = m.text;
                input.selection =
                    TextSelection.collapsed(offset: input.text.length);
                focus.requestFocus();
              }))),
      Obx(() {
        final text = error.isEmpty ? _note.value : error.value;
        if (text.isEmpty) return const SizedBox(height: 10);
        return Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(text,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 13, color: error.isEmpty ? g.text : Glass.error)));
      }),
      Obx(() => editing.value == null
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.only(left: 6, bottom: 4),
              child: Row(children: [
                Icon(Icons.edit_rounded, size: 16, color: g.accent),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(translate('message-editing'),
                        style: TextStyle(fontSize: 13, color: g.accent))),
                GlassIconButton(
                    size: 30,
                    iconSize: 16,
                    icon: Icons.close_rounded,
                    tooltip: translate('Cancel'),
                    onPressed: () {
                      editing.value = null;
                      input.clear();
                    }),
              ]))),
      Obx(() => isClosed() != null
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(translate(isClosed()!),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, height: 1.4, color: g.textDim)))
          : voice.recording.value
          ? RecordingRow(voice,
              onCancel: voice.cancel,
              onSend: () => attach((send) => voice.finish(send)))
          : ValueListenableBuilder(
              valueListenable: input,
              builder: (context, text, _) {
                final empty = text.text.trim().isEmpty;
                final size = narrow ? 36.0 : 42.0;
                return Row(children: [
                  if (sendFile != null)
                    GlassIconButton(
                        size: size,
                        iconSize: 20,
                        icon: Icons.attach_file_rounded,
                        tooltip: translate('Send file'),
                        onPressed:
                            sending.value ? null : () => attach(pickAndSend)),
                  emojiButton(() => emoji.toggle(), size: size),
                  const SizedBox(width: 4),
                  Expanded(
                    child: TextField(
                      controller: input,
                      focusNode: focus,
                      // On a phone the keyboard would cover half of the chat before anybody wants to
                      // write.
                      autofocus: isDesktop && !callPopup,
                      minLines: 1,
                      maxLines: 3,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => submit(),
                      inputFormatters: [
                        LengthLimitingTextInputFormatter(MessageModel.maxLength)
                      ],
                      decoration: InputDecoration(
                          isDense: narrow,
                          hintText: translate('Write a message'),
                          hintStyle:
                              const TextStyle(overflow: TextOverflow.ellipsis),
                          hintMaxLines: 1),
                    ).workaroundFreezeLinuxMint(),
                  ),
                  const SizedBox(width: 6),
                  // Where there is little room, one of them is enough at a time.
                  if (sendFile != null && (!narrow || empty))
                    GlassIconButton(
                        size: 42,
                        iconSize: 20,
                        filled: narrow,
                        icon: Icons.mic_rounded,
                        color: narrow ? g.accent : null,
                        tooltip: translate('voice-record'),
                        onPressed: sending.value
                            ? null
                            : () async => call(await voice.start())),
                  if (!narrow || !empty || sendFile == null)
                    GlassIconButton(
                        size: 42,
                        iconSize: 20,
                        filled: true,
                        icon: Icons.send_rounded,
                        color: g.accent,
                        tooltip: translate('Send'),
                        onPressed: sending.value ? null : submit),
                ]);
              })),
      Obx(() => emoji.value && !voice.recording.value && isClosed() == null
          ? EmojiPanel(onPick: (e) => insertText(input, e))
          : const SizedBox.shrink()),
    ]);
    return CustomAlertDialog(
      title: SizedBox(
          height: _titleHeight,
          child: Row(children: [
        Icon(icon, size: 20, color: g.accent),
        const SizedBox(width: 10),
        Expanded(
            child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                // The window goes along, like with its own bar.
                onPanStart:
                    isDesktop ? (_) => windowManager.startDragging() : null,
                child: Obx(() {
                  lanModel.status.value;
                  return Text(title(),
                      maxLines: 1, overflow: TextOverflow.ellipsis);
                }))),
        if (place != null)
          Obx(() => isClosed() == null
              ? CallButtons(place, call)
              : const SizedBox.shrink()),
        // On a phone the name needs the room.
        if (narrow)
          Obx(() {
            lanModel.status.value;
            final all = [...actions(), ...tidy()];
            if (all.isEmpty) return const SizedBox.shrink();
            return Builder(
                builder: (at) => GlassIconButton(
                    icon: Icons.more_vert_rounded,
                    tooltip: translate('More'),
                    onPressed: () {
                      final box = at.findRenderObject() as RenderBox;
                      _menuAbove(context,
                          box.localToGlobal(box.size.bottomLeft(Offset.zero)), all);
                    }));
          })
        else
          Obx(() {
            lanModel.status.value;
            return Row(mainAxisSize: MainAxisSize.min, children: [
              for (final (icon, text, act) in [...actions(), ...tidy()])
                GlassIconButton(
                    icon: icon,
                    iconSize: 18,
                    tooltip: translate(text),
                    onPressed: act),
            ]);
          }),
        GlassIconButton(
            icon: Icons.close_rounded,
            tooltip: translate('Close'),
            onPressed: close),
      ])),
      contentBoxConstraints: BoxConstraints(maxWidth: shape.width),
      insetPadding: shape.margin,
      content: _dropZone(
        width: shape.width,
        height: shape.height,
        onDrop: sendFile == null
            ? null
            : (paths) => attach((send) => sendAll(paths, send)),
        // The pictures are above the chat everywhere. Where there is room for it they stand in boxes.
        child: shape.pictures
            ? Column(children: [
                SizedBox(
                    height: max(
                        96,
                        shape.height *
                            (!shape.wide
                                ? 0.33
                                : shape.height < 480
                                    ? 0.5
                                    : 0.6)),
                    child: CallPictures(row: !shape.wide)),
                const SizedBox(height: 10),
                Expanded(child: talk),
              ])
            : talk,
      ),
      onSubmit: submit,
      onCancel: close,
    );
  }, tag: _tag, clickMaskDismiss: true, backDismiss: true, belowBar: true)
      .then((_) => gone());
}

Widget _dropZone(
    {required Widget child,
    required double width,
    required double height,
    void Function(List<String>)? onDrop}) {
  final box = SizedBox(width: width, height: height, child: child);
  if (!isDesktop || onDrop == null) return box;
  return DropTarget(
    onDragDone: (d) => onDrop([
      for (final f in d.files)
        if (FileSystemEntity.isFileSync(f.path)) f.path
    ]),
    child: box,
  );
}

/// The time, with the date in front when it was not today.
String chatTime(DateTime at) {
  two(int n) => n.toString().padLeft(2, '0');
  final now = DateTime.now();
  final time = '${two(at.hour)}:${two(at.minute)}';
  final today = at.day == now.day && now.difference(at).inHours < 24;
  return today ? time : '${two(at.day)}.${two(at.month)} $time';
}

/// What can be done with a message.
/// A remote has no finger to hold a message with. On a TV the arrows go from message to message, see
/// [RemoteList], and OK opens the menu.
class _LineForRemote extends StatelessWidget {
  final void Function(Offset) menu;
  final Widget child;
  const _LineForRemote({required this.menu, required this.child});

  @override
  Widget build(BuildContext context) => !isTv
      ? child
      : InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () {
            final box = context.findRenderObject() as RenderBox;
            menu(box.localToGlobal(box.size.center(Offset.zero)));
          },
          child: child);
}

void _lineMenu(BuildContext context, Offset at, ChatLine m,
        void Function(ChatLine) edit) =>
    _menuAbove(context, at, [
      if (m.file == null)
        (
          Icons.copy_rounded,
          'message-copy',
          () => Clipboard.setData(ClipboardData(text: m.text))
        ),
      if (m.mine && m.file == null && m.change != null && !m.onlyHere)
        (Icons.edit_rounded, 'Edit', () => edit(m)),
      if (m.change != null)
        m.mine && !m.onlyHere && m.deleteHere != null
            ? (
                Icons.delete_outline_rounded,
                'Delete',
                () => _menuAbove(context, at, [
                      (
                        Icons.delete_outline_rounded,
                        'message-delete-here',
                        () async => _tell(await m.deleteHere!())
                      ),
                      (
                        Icons.delete_forever_rounded,
                        'message-delete-all',
                        () async => _tell(await m.change!(null))
                      ),
                      (Icons.close_rounded, 'Cancel', () {}),
                    ])
              )
            : (
                Icons.delete_outline_rounded,
                m.mine && !m.onlyHere
                    ? 'message-delete-all'
                    : 'message-delete-here',
                () async => _tell(await m.change!(null))
              ),
    ]);

/// A menu above the chat. One of the app itself would be behind it.
void _menuAbove(BuildContext context, Offset at, List<ChatAction> all) {
  final overlay = globalKey.currentState?.overlay;
  if (overlay == null) return;
  final g = Glass.of(context), size = MediaQuery.of(context).size;
  // A dialog hides from its content how much of the screen the keyboard takes.
  final view = View.of(context);
  final bottom = size.height - view.viewInsets.bottom / view.devicePixelRatio;
  late final OverlayEntry menu;
  // The remote of a TV has to be told that there is a menu, and where it was before.
  final before = FocusManager.instance.primaryFocus, first = FocusNode();
  var open = true;
  close() {
    if (!open) return;
    open = false;
    BackButtonInterceptor.removeByName('message-menu');
    menu.remove();
    if (isTv && before?.context?.mounted == true) before!.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) => first.dispose());
  }

  if (all.isEmpty) return;
  const width = 230.0;
  final height = all.length * 46.0 + 12;
  menu = OverlayEntry(
    builder: (_) => Stack(children: [
      Positioned.fill(
          child: Listener(
              behavior: HitTestBehavior.opaque, onPointerDown: (_) => close())),
      Positioned(
        left: at.dx.clamp(8, max(8, size.width - width - 8)).toDouble(),
        top: at.dy.clamp(8, max(8, bottom - height - 8)).toDouble(),
        width: width,
        child: RemoteLayer(
            child: Material(
          color: g.solid,
          elevation: 10,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: g.border)),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              for (final (i, (icon, text, act)) in all.indexed)
                InkWell(
                  focusNode: i == 0 ? first : null,
                  onTap: () {
                    close();
                    act();
                  },
                  child: SizedBox(
                    height: 46,
                    child: Row(children: [
                      const SizedBox(width: 16),
                      Icon(icon, size: 19, color: g.textDim),
                      const SizedBox(width: 12),
                      Expanded(
                          child: Text(translate(text),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 14, color: g.text))),
                    ]),
                  ),
                ),
            ]),
          ),
        )),
      ),
    ]),
  );
  BackButtonInterceptor.add((_, __) {
    close();
    return true;
  }, name: 'message-menu', zIndex: 12);
  overlay.insert(menu);
  if (isTv) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (open) first.requestFocus();
    });
  }
}

@visibleForTesting
Widget chatLines(BuildContext context, List<ChatLine> all, String empty,
    void Function(ChatLine) edit) {
  final g = Glass.of(context);
  if (all.isEmpty) {
    return Center(
        child: Text(translate(empty),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, height: 1.45, color: g.textDim)));
  }
  return RemoteList(
      child: ListView.builder(
    reverse: true,
    itemCount: all.length,
    itemBuilder: (context, i) {
      final n = all.length - 1 - i;
      final m = all[n];
      if (m.system) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                color: g.control.withOpacity(0.75),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                m.text,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: g.textDim),
              ),
            ),
          ),
        );
      }
      final color = m.mine ? Colors.white : g.text;
      // The name once above what the same person wrote in a row.
      final showName = !m.mine &&
          m.name != null &&
          (n == 0 ||
              all[n - 1].system ||
              all[n - 1].mine ||
              all[n - 1].name != m.name);
      return Align(
        alignment: m.mine ? Alignment.centerRight : Alignment.centerLeft,
        child: Listener(
          onPointerDown: (e) {
            if (e.buttons == kSecondaryMouseButton) {
              _lineMenu(context, e.position, m, edit);
            }
          },
          child: GestureDetector(
          onLongPressStart: isDesktop
              ? null
              : (e) {
                  HapticFeedback.selectionClick();
                  _lineMenu(context, e.globalPosition, m, edit);
                },
          child: _LineForRemote(
          menu: (at) => _lineMenu(context, at, m, edit),
          child: Container(
          constraints: const BoxConstraints(maxWidth: 420),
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
              if (voiceLength(m.file) != null)
                VoiceBubble(
                    id: m.id,
                    length: voiceLength(m.file)!,
                    color: color,
                    get: m.came == null ? m.save : null,
                    tell: _tell)
              else if (m.file != null)
                _fileOf(m, color)
              else if (isDesktop)
                // Without its own menu, because the message has one.
                SelectableText.rich(
                    withEmoji(m.text,
                        TextStyle(fontSize: 14, height: 1.35, color: color)),
                    contextMenuBuilder: null)
              else
                Text.rich(withEmoji(m.text,
                    TextStyle(fontSize: 14, height: 1.35, color: color))),
              const SizedBox(height: 2),
              Text.rich(
                  TextSpan(children: [
                    TextSpan(
                        text: [
                      chatTime(m.at),
                      if (m.edited) translate('message-edited'),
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
          ),
          ),
        ),
      );
    },
  ));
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
                  Text(
                      [
                        readableFileSize(m.file!.size.toDouble()),
                        if (m.came != null)
                          m.came! < 0 ? translate('file-gone') : '%${m.came}'
                      ].join(' · '),
                      style: TextStyle(
                          fontSize: 12, color: color.withOpacity(0.75))),
                ]),
          ),
        ]),
      ),
    );
