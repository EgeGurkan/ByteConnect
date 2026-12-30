// All chats in one list: with devices, with several of them (groups), and of the LAN rooms. From here the
// user begins a new one, brings people into it, and deletes it.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/call_model.dart';
import '../../models/chat_model.dart';
import '../../models/lan_model.dart';
import '../../models/link_model.dart';
import '../../models/message_model.dart';
import '../../models/platform_model.dart';
import '../../models/state_model.dart';
import 'call_view.dart';
import 'device_card.dart';
import 'device_messages.dart';
import 'dialog.dart';
import 'emoji_panel.dart';
import 'glass.dart';
import 'peer_card.dart' show build_more;
import 'peers_view.dart' show peerSearchText;

/// What can be done with a chat: a sign, its text, and what it does.
typedef ChatAction = (IconData, String, VoidCallback);

// ---- who can be written to ----

class ChatPerson {
  final String node, id, name;
  final bool online;
  const ChatPerson(this.node, this.id, this.name, this.online);
}

/// The devices that this one knows, and whoever is in a room or a group with it.
List<ChatPerson> chatPeople() {
  final all = <String, ChatPerson>{};
  for (final d in linkModel.status.devices) {
    if (d.node.isNotEmpty) {
      all[d.node] = ChatPerson(d.node, d.id, d.title, d.online);
    }
  }
  for (final r in lanModel.status.value.all.where((r) => !r.over)) {
    for (final m in r.members) {
      if (m.me || m.node.isEmpty) continue;
      all.putIfAbsent(
          m.node, () => ChatPerson(m.node, m.device, memberName(m), m.seen));
    }
  }
  return all.values.toList()
    ..sort((a, b) => a.online != b.online
        ? (a.online ? -1 : 1)
        : compareRoomNames(a.name, b.name));
}

/// Opens the chat with one device, which may be known only from a room so far.
Future<String?> openChatWith(ChatPerson p) async {
  if (!messageModel.canMessage(p.id)) {
    final error = await lanModel.know(p.node);
    if (error != null) return error;
    await linkModel.refresh();
  }
  showDeviceMessages(p.id);
  return null;
}

/// The user chooses people. [inside] are in the chat already and do not show.
void _choosePeople(
    {required String title,
    String tip = '',
    Set<String> inside = const {},
    required bool Function(int chosen) naming,
    required String Function(int chosen) button,
    required Future<String?> Function(List<ChatPerson>, String name) done}) {
  final people = chatPeople().where((p) => !inside.contains(p.node)).toList();
  final chosen = <String>{};
  final name = TextEditingController(), search = TextEditingController();
  String? error;
  var busy = false;
  gFFI.dialogManager.show((setState, close, context) {
    final g = Glass.of(context);
    submit() async {
      if (busy || chosen.isEmpty) return;
      setState(() {
        busy = true;
        error = null;
      });
      final e = await done(
          people.where((p) => chosen.contains(p.node)).toList(),
          name.text.trim());
      if (e == null) return close();
      setState(() {
        busy = false;
        error = e;
      });
    }

    final wanted = search.text.trim().toLowerCase();
    final shown = people.where((p) =>
        wanted.isEmpty ||
        p.name.toLowerCase().contains(wanted) ||
        p.id.toLowerCase().contains(wanted));
    return CustomAlertDialog(
      title: Text(translate(title)),
      contentBoxConstraints: const BoxConstraints(minWidth: 380, maxWidth: 420),
      content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(translate(people.isEmpty ? 'chat-nobody-tip' : tip),
                style:
                    TextStyle(fontSize: 13, height: 1.4, color: g.textDim)),
            if (people.length > 6) ...[
              const SizedBox(height: 10),
              TextField(
                controller: search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search_rounded, size: 19),
                    hintText: translate('Search')),
              ).workaroundFreezeLinuxMint(),
            ],
            const SizedBox(height: 6),
            for (final p in shown)
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: chosen.contains(p.node),
                onChanged: busy
                    ? null
                    : (v) => setState(() =>
                        v == true ? chosen.add(p.node) : chosen.remove(p.node)),
                title:
                    Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(translate(p.online ? 'Online' : 'Offline'),
                    style: TextStyle(
                        fontSize: 12,
                        color: p.online ? const Color(0xFF23A55A) : g.textDim)),
              ),
            if (naming(chosen.length)) ...[
              const SizedBox(height: 10),
              TextField(
                controller: name,
                enabled: !busy,
                maxLength: 40,
                onSubmitted: (_) => submit(),
                decoration: InputDecoration(
                    labelText: translate('group-name'),
                    hintText: translate('group-name-hint'),
                    counterText: ''),
              ).workaroundFreezeLinuxMint(),
            ],
            if (busy)
              const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: LinearProgressIndicator())
            else if (error != null)
              Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(error!,
                      style:
                          const TextStyle(fontSize: 13, color: Glass.error))),
          ]),
      actions: [
        dialogButton('Cancel', onPressed: busy ? null : close, isOutline: true),
        if (people.isNotEmpty)
          dialogButton(button(chosen.length),
              onPressed: busy || chosen.isEmpty ? null : submit),
      ],
      onSubmit: busy || chosen.isEmpty ? null : submit,
      onCancel: busy ? null : close,
    );
  }, backDismiss: true);
}

/// Who did not get the group at once, and why.
void _tellGathered(Gathered r) {
  if (r.note != null) {
    showToast(r.note!, timeout: const Duration(seconds: 7));
  }
}

/// With one person it is the chat with that device, with several a group.
void newChatDialog() => _choosePeople(
    title: 'new-chat',
    tip: 'new-chat-tip',
    naming: (n) => n > 1,
    button: (n) => n > 1 ? 'group-create' : 'chat-begin',
    done: (people, name) async {
      if (people.length == 1) return await openChatWith(people.first);
      final r = await lanModel.createGroup(
          [for (final p in people) p.node], name);
      if (r.error != null) return r.error;
      showRoomChat(r.rid!);
      _tellGathered(r);
      return null;
    });

/// The chat with the device stays as it is. The group is another one.
void groupWithDevice(String id) {
  final node = linkModel.status.device(id)?.node ?? '';
  if (node.isEmpty) return showToast(translate('chat-not-seen'));
  _choosePeople(
      title: 'chat-add-person',
      tip: 'chat-add-to-device-tip',
      inside: {node},
      naming: (_) => true,
      button: (_) => 'group-create',
      done: (people, name) async {
        final r = await lanModel
            .createGroup([node, for (final p in people) p.node], name);
        if (r.error != null) return r.error;
        showRoomChat(r.rid!);
        _tellGathered(r);
        return null;
      });
}

void addToGroupDialog(LanRoom r) => _choosePeople(
    title: 'chat-add-person',
    tip: 'chat-add-to-group-tip',
    inside: {for (final m in r.members) m.node},
    naming: (_) => false,
    button: (_) => 'Add',
    done: (people, _) async {
      final done =
          await lanModel.addToGroup(r.rid, [for (final p in people) p.node]);
      if (done.error != null) return done.error;
      _tellGathered(done);
      return null;
    });

/// Asks before something that cannot be taken back.
void _ask(String title, String text, String button, VoidCallback onYes) {
  gFFI.dialogManager.show((setState, close, context) {
    yes() {
      close();
      onYes();
    }

    return CustomAlertDialog(
      title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
      contentBoxConstraints: const BoxConstraints(maxWidth: 420),
      content:
          Text(text, style: const TextStyle(fontSize: 14, height: 1.45)),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        dialogButton(button, onPressed: yes),
      ],
      onSubmit: yes,
      onCancel: close,
    );
  }, backDismiss: true);
}

void renameGroupDialog(LanRoom r) => renameDialog(
    oldName: r.givenName,
    onSubmit: (name) async {
      if (name == r.givenName) return;
      final e =
          await lanModel.call('rename-room', {'rid': r.rid, 'room': name});
      if (e != null) showToast(e);
    });

/// Who is in a group or in a LAN room. A group is changed here.
void showChatMembers(String rid) {
  gFFI.dialogManager.show((setState, close, context) {
    final g = Glass.of(context);
    return CustomAlertDialog(
      title: Obx(() => Text(
          '${translate('chat-members')} (${lanModel.status.value.room(rid)?.members.length ?? 0})')),
      contentBoxConstraints: const BoxConstraints(minWidth: 380, maxWidth: 420),
      content: Obx(() {
        final r = lanModel.status.value.room(rid);
        if (r == null) return Text(translate('group-over'));
        final open = r.isGroup && !r.over;
        return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!open)
                Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(translate(r.over ? 'group-over' : 'room-members-tip'),
                        style: TextStyle(
                            fontSize: 13, height: 1.4, color: g.textDim))),
              for (final m in lanModel.orderedMembers(r))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                      m.me ? Icons.person_rounded : Icons.person_outline_rounded,
                      color: g.accent),
                  title: Text(memberName(m),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontWeight: FontWeight.w600, color: g.text)),
                  subtitle: Text(
                      translate(m.me
                          ? 'This device'
                          : m.seen
                              ? 'Online'
                              : 'Offline'),
                      style: TextStyle(fontSize: 12, color: g.textDim)),
                  trailing: !open || m.me
                      ? null
                      : GlassIconButton(
                          icon: Icons.person_remove_rounded,
                          tooltip: translate('chat-remove-person'),
                          onPressed: () => _ask(
                                  '${translate('chat-remove-person')}: ${memberName(m)}',
                                  translate('chat-remove-person-tip'),
                                  'chat-remove-person', () async {
                                final e = await lanModel.call(
                                    'kick', {'rid': rid, 'member': m.id});
                                if (e != null) showToast(e);
                              })),
                ),
              if (open) ...[
                const SizedBox(height: 6),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  FilledButton.icon(
                      onPressed: () => addToGroupDialog(r),
                      icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
                      label: Text(translate('chat-add-person'))),
                  OutlinedButton.icon(
                      onPressed: () => renameGroupDialog(r),
                      icon: const Icon(Icons.edit_rounded, size: 18),
                      label: Text(translate('Rename'))),
                ]),
              ],
            ]);
      }),
      actions: [dialogButton('Close', onPressed: close, isOutline: true)],
      onCancel: close,
    );
  }, backDismiss: true);
}

// ---- what can be done with a chat ----

void deleteRoomChat(LanRoom r) => _ask(
        '${translate('chat-delete')}: ${r.name}',
        translate(!r.isGroup
            ? 'chat-delete-room-tip'
            : r.over
                ? 'chat-delete-tip'
                : 'chat-delete-group-tip'),
        'chat-delete', () async {
      if (callModel.openChat.value == CallPlace.room(r.rid)) closeChat();
      final e = await lanModel.deleteChat(r);
      if (e != null) showToast(e);
    });

void deleteDeviceChat(String id) => _ask(
        '${translate('chat-delete')}: ${messageModel.nameOf(id)}',
        translate('chat-delete-tip'),
        'chat-delete', () async {
      if (messageModel.openChat == id) closeChat();
      hideEmptyChat(id);
      await messageModel.clear(id);
    });

List<ChatAction> roomChatActions(LanRoom r) => [
      if (r.isGroup && !r.over)
        (
          Icons.person_add_alt_1_rounded,
          'chat-add-person',
          () => addToGroupDialog(r)
        ),
      (Icons.group_rounded, 'chat-members', () => showChatMembers(r.rid)),
      if (r.isGroup && !r.over)
        (Icons.edit_rounded, 'Rename', () => renameGroupDialog(r)),
    ];

List<ChatAction> deviceChatActions(String id) => [
      if (linkModel.status.device(id)?.node.isNotEmpty ?? false)
        (
          Icons.person_add_alt_1_rounded,
          'chat-add-person',
          () => groupWithDevice(id)
        ),
      if (messageModel.canMessage(id))
        (
          Icons.edit_rounded,
          'Rename',
          () => renameDialog(
              oldName: linkModel.status.device(id)?.alias ?? '',
              onSubmit: (name) => linkModel.rename(id, name))
        ),
    ];

// ---- the list ----

const chatSorts = ['Default', 'Name', 'Status'];

RxString? _chatSort;
RxString get chatSort => _chatSort ??= () {
      final saved = bind.getLocalFlutterOption(k: kOptionChatSorting);
      return (chatSorts.contains(saved) ? saved : chatSorts.first).obs;
    }();

/// Keys of marked chats while multi-selection is active. Null otherwise.
final chatMarked = Rxn<Set<String>>();

class _Chat {
  final String key;
  final IconData icon;
  final String title;
  final List<(DateTime, String)> said;
  final int unread;
  final CallPlace? place;
  final String? state;
  final bool dot;
  final bool activeCall;

  /// Where it stands among the others.
  final DateTime? at;
  final VoidCallback open;
  final VoidCallback? delete;
  final Future<void> Function()? deleteNow;
  final List<ChatAction> actions;
  const _Chat(this.key, this.icon, this.title, this.said, this.open,
      {this.unread = 0,
      this.place,
      this.state,
      this.dot = false,
      this.activeCall = false,
      this.at,
      this.delete,
      this.deleteNow,
      this.actions = const []});
}

@visibleForTesting
List<T> sortChatItems<T>(
  List<T> items,
  String sort, {
  required String Function(T) titleOf,
  required DateTime? Function(T) atOf,
  required int Function(T) unreadOf,
  required bool Function(T) activeCallOf,
}) {
  final list = List<T>.from(items);
  final order = {for (var i = 0; i < list.length; i++) list[i]: i};
  int byDefault(T a, T b) {
    final atA = atOf(a), atB = atOf(b);
    if (atA != null && atB != null) return atB.compareTo(atA);
    if (atA != null || atB != null) return atA != null ? -1 : 1;
    return order[a]!.compareTo(order[b]!);
  }

  switch (sort) {
    case 'Name':
      list.sort((a, b) {
        final cmp = compareRoomNames(titleOf(a), titleOf(b));
        return cmp != 0 ? cmp : byDefault(a, b);
      });
      break;
    case 'Status':
      list.sort((a, b) {
        final callA = activeCallOf(a), callB = activeCallOf(b);
        if (callA != callB) return callA ? -1 : 1;
        final unreadA = unreadOf(a), unreadB = unreadOf(b);
        if (unreadA != unreadB) return unreadB.compareTo(unreadA);
        return byDefault(a, b);
      });
      break;
    default:
      list.sort(byDefault);
      break;
  }
  return list;
}

List<_Chat> _collectChats({ChatModel? sessions}) {
  callModel.changes.value;
  final hidden = hiddenChats.toSet();
  bool busy(CallPlace? p) => callModel.signOf(p) != CallSign.none;
  final all = <_Chat>[];
  for (final r in lanModel.status.value.all) {
    final said = lanModel.chats[r.rid] ?? const <RoomMessage>[];
    final place = CallPlace.room(r.rid);
    if (!r.isGroup && said.isEmpty && hidden.contains(r.rid) && !busy(place)) {
      continue;
    }
    all.add(_Chat(
        'room:${r.rid}',
        r.isGroup ? Icons.group_rounded : Icons.forum_outlined,
        r.name,
        [
          for (final m in said)
            (
              m.at,
              m.isSystem || m.mine ? m.summary : '${m.name}: ${m.summary}'
            )
        ],
        () => showRoomChat(r.rid),
        unread: lanModel.unread[r.rid] ?? 0,
        place: r.over ? null : place,
        state: r.over ? 'group-over-short' : null,
        activeCall: !r.over && busy(place),
        at: said.lastOrNull?.at ??
            (r.isGroup && r.joined > 0
                ? DateTime.fromMillisecondsSinceEpoch(r.joined)
                : null),
        delete: () => deleteRoomChat(r),
        deleteNow: () async {
          if (callModel.openChat.value == CallPlace.room(r.rid)) closeChat();
          final e = await lanModel.deleteChat(r);
          if (e != null) showToast(e);
        },
        actions: roomChatActions(r)));
  }
  final ids = {
    for (final c in messageModel.chats.entries)
      if (c.value.isNotEmpty) c.key,
    for (final p in gFFI.groupModel.peers) p.id
  };
  for (final id in ids) {
    final said = messageModel.chats[id] ?? const <DeviceMessage>[];
    final node = linkModel.status.device(id)?.node ?? '';
    final place = node.isEmpty ? null : CallPlace.device(node);
    if (said.isEmpty && hidden.contains(id) && !busy(place)) continue;
    all.add(_Chat(
        'device:$id',
        Icons.chat_bubble_outline_rounded,
        messageModel.nameOf(id),
        [for (final m in said) (m.at, m.summary)],
        () => showDeviceMessages(id),
        unread: messageModel.unread[id] ?? 0,
        place: place,
        activeCall: busy(place),
        at: said.lastOrNull?.at,
        delete: () => deleteDeviceChat(id),
        deleteNow: () async {
          if (messageModel.openChat == id) closeChat();
          hideEmptyChat(id);
          await messageModel.clear(id);
        },
        actions: deviceChatActions(id)));
  }
  final sorted = sortChatItems(
    all,
    chatSort.value,
    titleOf: (c) => c.title,
    atOf: (c) => c.at,
    unreadOf: (c) => c.unread,
    activeCallOf: (c) => c.activeCall,
  );
  if (sessions == null) return sorted;
  final sessionChats = <_Chat>[];
  for (final e in sessions.messages.entries.toList()) {
    final key = e.key, user = e.value.chatUser;
    final client = gFFI.serverModel.clients
        .firstWhereOrNull((c) => c.id == key.connId && c.authorized);
    if (key.peerId.isEmpty ||
        client == null && e.value.chatMessages.isEmpty) {
      continue;
    }
    sessionChats.add(_Chat(
        'session:${key.peerId}:${key.connId}',
        key.isOut ? Icons.call_made_rounded : Icons.call_received_rounded,
        messageModel.sessionNameOf(user.id, user.firstName),
        [for (final m in e.value.chatMessages.reversed) (m.createdAt, m.text)],
        () => sessions.openOnPage(key),
        unread: client?.unreadChatMessageCount.value ?? 0,
        state: 'chat-of-session',
        dot: client != null,
        delete: client != null ? null : () => sessions.removeChat(key),
        deleteNow:
            client != null ? null : () async => sessions.removeChat(key)));
  }
  return [...sessionChats, ...sorted];
}

List<(_Chat, (DateTime, String)?)> _filterChats(
    List<_Chat> all, String rawQuery) {
  final wanted = rawQuery.trim().toLowerCase();
  return [
    for (final c in all)
      if (wanted.isEmpty)
        (c, c.said.lastOrNull)
      else if (c.said.reversed.toList().firstWhereOrNull(
              (m) => m.$2.toLowerCase().contains(wanted))
          case final hit?)
        (c, hit)
      else if (c.title.toLowerCase().contains(wanted))
        (c, c.said.lastOrNull)
  ];
}

/// Deletable chats currently matching the active search filter.
List<String> visibleSelectableChatKeys({ChatModel? sessions, String? query}) {
  final q = query ?? peerSearchText.value;
  return [
    for (final (c, _) in _filterChats(_collectChats(sessions: sessions), q))
      if (c.deleteNow != null) c.key
  ];
}

bool hasSelectableChats({ChatModel? sessions}) =>
    _collectChats(sessions: sessions).any((c) => c.deleteNow != null);

void deleteMarkedChats({ChatModel? sessions}) => deleteConfirmDialog(() async {
      final keys = Set<String>.from(chatMarked.value ?? const <String>{});
      chatMarked.value = null;
      if (keys.isEmpty) return;
      final byKey = {
        for (final c in _collectChats(sessions: sessions)) c.key: c
      };
      for (final k in keys) {
        final del = byKey[k]?.deleteNow;
        if (del != null) await del();
      }
    }, translate('chat-delete'));

/// The rooms, the groups and the devices with their last message, the newest on top.
class DeviceChats extends StatefulWidget {
  /// On a phone also what is said in a session with this device.
  final ChatModel? sessions;

  /// True when shown standalone outside [PeerTabPage] (e.g. mobile bottom-nav tab).
  final bool inlineToolbar;
  const DeviceChats({super.key, this.sessions, this.inlineToolbar = false});

  @override
  State<DeviceChats> createState() => _DeviceChatsState();
}

class _DeviceChatsState extends State<DeviceChats> {
  final _search = TextEditingController();
  bool _searchOpen = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _menu(_Chat c, Offset at) {
    final size = MediaQuery.of(context).size;
    showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromLTRB(
          at.dx, at.dy, size.width - at.dx, size.height - at.dy),
      items: [
        for (final (icon, text, act) in [
          ...c.actions,
          if (c.delete != null)
            (Icons.delete_outline_rounded, 'chat-delete', c.delete!)
        ])
          PopupMenuItem(
            value: act,
            height: 44,
            child: Row(children: [
              Icon(icon, size: 19, color: Glass.of(context).textDim),
              const SizedBox(width: 12),
              Text(translate(text)),
            ]),
          ),
      ],
    ).then((act) => act?.call());
  }

  Widget _inlineBar(Glass g) => Obx(() {
        final marked = chatMarked.value;
        if (marked != null) {
          final allKeys = visibleSelectableChatKeys(
              sessions: widget.sessions, query: _search.text);
          return Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                if (marked.isEmpty)
                  const SizedBox.shrink()
                else
                  IconButton(
                    tooltip: translate('Delete'),
                    onPressed: () =>
                        deleteMarkedChats(sessions: widget.sessions),
                    icon: const Icon(Icons.delete, color: Colors.red),
                  ),
                Row(children: [
                  Text('${marked.length} ${translate('Selected')}'),
                  if (!marked.containsAll(allKeys))
                    IconButton(
                      tooltip: translate('Select All'),
                      onPressed: () =>
                          chatMarked.value = {...marked, ...allKeys},
                      icon: const Icon(Icons.select_all),
                    ),
                  IconButton(
                    tooltip: translate('Close'),
                    onPressed: () => chatMarked.value = null,
                    icon: const Icon(Icons.clear),
                  ),
                ]),
              ],
            ),
          );
        }
        final selectable = hasSelectableChats(sessions: widget.sessions);
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 8, 4),
          child: Row(children: [
            if (_searchOpen || _search.text.isNotEmpty)
              Expanded(
                child: TextField(
                  controller: _search,
                  autofocus: true,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search_rounded, size: 19),
                    prefixIconConstraints: const BoxConstraints(minWidth: 38),
                    suffixIcon: GlassIconButton(
                      icon: Icons.close_rounded,
                      tooltip: translate('Close'),
                      onPressed: () => setState(() {
                        _search.clear();
                        _searchOpen = false;
                      }),
                    ),
                    suffixIconConstraints: const BoxConstraints(),
                    hintText: translate('chat-search'),
                  ),
                ).workaroundFreezeLinuxMint(),
              )
            else
              const Spacer(),
            if (!_searchOpen && _search.text.isEmpty)
              GlassIconButton(
                icon: Icons.search_rounded,
                tooltip: translate('Search'),
                onPressed: () => setState(() => _searchOpen = true),
              ),
            GlassIconButton(
              icon: Icons.add_rounded,
              tooltip: translate('new-chat'),
              onPressed: newChatDialog,
            ),
            Opacity(
              opacity: selectable ? 1.0 : 0.35,
              child: GlassIconButton(
                icon: Icons.check_box_outlined,
                tooltip: translate('Select'),
                onPressed: selectable ? () => chatMarked.value = {} : null,
              ),
            ),
            PopupMenuButton<String>(
              tooltip: translate('Sort by'),
              icon: Icon(Icons.sort_rounded, size: 19, color: g.text),
              onSelected: (v) async {
                chatSort.value = v;
                await bind.setLocalFlutterOption(k: kOptionChatSorting, v: v);
              },
              itemBuilder: (context) => [
                for (final s in chatSorts)
                  PopupMenuItem(
                    value: s,
                    child: Row(children: [
                      Expanded(
                        child: Text(
                          translate(s),
                          style: TextStyle(
                            color: chatSort.value == s ? g.accent : g.text,
                            fontWeight: chatSort.value == s
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                      ),
                      if (chatSort.value == s)
                        Icon(Icons.check_rounded, size: 18, color: g.accent),
                    ]),
                  ),
              ],
            ),
          ]),
        );
      });

  void _toggleMark(_Chat c) {
    final marked = chatMarked.value;
    if (marked == null || c.deleteNow == null) return;
    final next = Set<String>.from(marked);
    if (!next.add(c.key)) next.remove(c.key);
    chatMarked.value = next;
  }

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Column(children: [
      if (widget.inlineToolbar) _inlineBar(g),
      Expanded(child: Obx(() {
        final query = widget.inlineToolbar ? _search.text : peerSearchText.value;
        final all = _collectChats(sessions: widget.sessions);
        final shown = _filterChats(all, query);
        final marked = chatMarked.value;
        if (shown.isEmpty) {
          return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.chat_outlined, size: 40, color: g.textDim),
              const SizedBox(height: 14),
              Text(
                  translate(all.isEmpty ? 'session-chat-tip' : 'chat-not-found'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: g.textDim, height: 1.5)),
            ]).marginSymmetric(horizontal: 32),
          );
        }
        final useCards = !widget.inlineToolbar &&
            stateGlobal.isPortrait.isFalse &&
            peerCardUiType.value != PeerUiType.list;
        if (useCards) {
          return DeviceCards(
            count: shown.length,
            card: (i) => _cardTile(g, shown[i].$1, shown[i].$2, marked),
          );
        }
        return ListView.separated(
          padding: EdgeInsets.fromLTRB(
              widget.inlineToolbar ? 12 : 0, 2, 12, 12),
          itemCount: shown.length,
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (context, i) =>
              _row(g, shown[i].$1, shown[i].$2, marked),
        );
      })),
    ]);
  }

  Widget _cardTile(
      Glass g, _Chat c, (DateTime, String)? line, Set<String>? marked) {
    final kind = deviceCardKind;
    final selecting = marked != null;
    final isMarked = marked?.contains(c.key) ?? false;
    final canSelect = c.deleteNow != null;
    final count = c.unread;
    final place = c.place;
    final text = c.state != null && line == null
        ? translate(c.state!)
        : line?.$2 ?? translate('no-messages-tip').split('\n').first;
    final hasMenu = c.delete != null || c.actions.isNotEmpty;
    final radius = deviceCardRadius(kind);

    Widget more() {
      if (selecting) {
        if (!canSelect) return const SizedBox(width: 24);
        return Padding(
          padding: EdgeInsets.only(right: kind == DeviceCardKind.line ? 4 : 0),
          child: isMarked
              ? Icon(Icons.check_box, color: MyTheme.accent)
              : const Icon(Icons.check_box_outline_blank),
        );
      }
      if (!hasMenu) return const SizedBox.shrink();
      return Builder(
        builder: (context) => Listener(
          onPointerDown: (e) {
            if (e.buttons == kPrimaryMouseButton) {
              _menu(c, e.position);
            }
          },
          child: build_more(
            context,
            onTap: () {
              final box = context.findRenderObject() as RenderBox;
              _menu(c, box.localToGlobal(box.size.center(Offset.zero)));
            },
          ),
        ),
      );
    }

    final badge = Row(mainAxisSize: MainAxisSize.min, children: [
      if (place != null) CallDot(() => [place], size: 8),
      if (c.dot)
        Container(
            width: 8,
            height: 8,
            margin: const EdgeInsets.only(right: 6),
            decoration: const BoxDecoration(
                color: Color(0xFF23A55A), shape: BoxShape.circle)),
      if (count > 0)
        Container(
          margin: const EdgeInsets.only(right: 6),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
              color: Glass.error, borderRadius: BorderRadius.circular(9)),
          child: Text(count > 99 ? '99+' : '$count',
              style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: Colors.white)),
        ),
      if (line != null && kind == DeviceCardKind.line)
        Padding(
          padding: const EdgeInsets.only(right: 6),
          child: Text(chatTime(line.$1),
              style: TextStyle(fontSize: 11.5, color: g.textDim)),
        ),
    ]);

    return Listener(
      onPointerDown: (e) {
        if (!selecting && hasMenu && e.buttons == kSecondaryMouseButton) {
          _menu(c, e.position);
        }
      },
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(radius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(radius),
          onTap: selecting ? () => _toggleMark(c) : c.open,
          child: DeviceCardBody(
            kind: kind,
            icon: DeviceIcon(
              kind: kind,
              tint: g.accent,
              children: (size) => [
                Icon(c.icon, size: size * 0.52, color: Colors.white),
              ],
            ),
            title: Row(children: [
              Expanded(
                child: Text(
                  c.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: DeviceCardBody.titleSize(kind),
                    fontWeight: FontWeight.w600,
                    color: g.text,
                  ),
                ),
              ),
              if (line != null && kind == DeviceCardKind.card)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Text(chatTime(line.$1),
                      style: TextStyle(fontSize: 11, color: g.textDim)),
                ),
            ]),
            status: Text.rich(
              withEmoji(
                text,
                TextStyle(
                  fontSize: kind == DeviceCardKind.card ? 12.5 : 12,
                  color: count > 0 ? g.text : g.textDim,
                  fontWeight: count > 0 ? FontWeight.w600 : null,
                ),
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            badge: badge,
            more: more(),
          ),
        ),
      ),
    );
  }

  Widget _row(Glass g, _Chat c, (DateTime, String)? line, Set<String>? marked) {
    final selecting = marked != null;
    final isMarked = marked?.contains(c.key) ?? false;
    final canSelect = c.deleteNow != null;
    final count = c.unread, place = c.place;
    final text = c.state != null && line == null
        ? translate(c.state!)
        : line?.$2 ?? translate('no-messages-tip').split('\n').first;
    final hasMenu = c.delete != null || c.actions.isNotEmpty;
    final row = GlassPanel(
      padding: EdgeInsets.zero,
      child: Material(
        color: Colors.transparent,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Listener(
            onPointerDown: (e) {
              if (!selecting && hasMenu && e.buttons == kSecondaryMouseButton) {
                _menu(c, e.position);
              }
            },
            child: Builder(
              builder: (context) => ListTile(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(concentricRadius(
                  outerRadius: kGlassRadius,
                  padding: 0,
                  outerBorder: 1,
                  ownRadius: kGlassRadius,
                ))),
                contentPadding: const EdgeInsets.only(left: 16, right: 6),
                titleAlignment: ListTileTitleAlignment.center,
                onTap: selecting ? () => _toggleMark(c) : c.open,
                onLongPress: isDesktop || selecting || !hasMenu
                    ? null
                    : () {
                        final box = context.findRenderObject() as RenderBox;
                        _menu(
                            c, box.localToGlobal(box.size.center(Offset.zero)));
                      },
                leading: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (place != null) CallDot(() => [place], size: 10),
                  Icon(c.icon, color: g.accent),
                ]),
                title: Text(c.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyle(fontWeight: FontWeight.w600, color: g.text)),
                subtitle: Text.rich(
                    withEmoji(
                        text,
                        TextStyle(
                            color: count > 0 ? g.text : g.textDim,
                            fontWeight: count > 0 ? FontWeight.w600 : null)),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        if (line != null)
                          Text(chatTime(line.$1),
                              style:
                                  TextStyle(fontSize: 12, color: g.textDim)),
                        if (c.dot)
                          Container(
                              width: 9,
                              height: 9,
                              margin: const EdgeInsets.only(top: 4),
                              decoration: const BoxDecoration(
                                  color: Color(0xFF23A55A),
                                  shape: BoxShape.circle)),
                        if (count > 0)
                          Container(
                            margin: const EdgeInsets.only(top: 4),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 1),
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
                  if (selecting)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: canSelect
                          ? (isMarked
                              ? Icon(Icons.check_box, color: MyTheme.accent)
                              : const Icon(Icons.check_box_outline_blank))
                          : const SizedBox(width: 24),
                    )
                  else if (hasMenu)
                    Semantics(
                        container: true,
                        child: Builder(
                          builder: (context) => GlassIconButton(
                              size: 36,
                              icon: Icons.more_vert_rounded,
                              tooltip: translate('More'),
                              onPressed: () {
                                final box =
                                    context.findRenderObject() as RenderBox;
                                _menu(
                                    c,
                                    box.localToGlobal(
                                        box.size.center(Offset.zero)));
                              }),
                        ))
                  else
                    const SizedBox(width: 10),
                ]),
              ),
            ),
          ),
          if (place != null) CallStrip(place),
        ]),
      ),
    );
    if (isDesktop || selecting || c.delete == null) return row;
    Widget behind(Alignment side) => Container(
          alignment: side,
          padding: const EdgeInsets.symmetric(horizontal: 24),
          decoration: BoxDecoration(
              color: Glass.error.withOpacity(0.85),
              borderRadius: BorderRadius.circular(kGlassRadius)),
          child: const Icon(Icons.delete_rounded, color: Colors.white),
        );
    return Dismissible(
      key: ValueKey(
          '${c.place?.rid ?? c.place?.node ?? c.title} ${c.icon.codePoint}'),
      background: behind(Alignment.centerLeft),
      secondaryBackground: behind(Alignment.centerRight),
      // It slides back, and goes from the list once the user said yes.
      confirmDismiss: (_) async {
        c.delete!();
        return false;
      },
      child: row,
    );
  }
}
