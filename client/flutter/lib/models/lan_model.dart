import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../common.dart';
import '../consts.dart';
import '../common/widgets/device_messages.dart';
import '../mobile/pages/home_page.dart';
import 'call_model.dart';
import 'link_model.dart';
import 'message_model.dart';
import 'peer_tab_model.dart';
import 'platform_model.dart';

class LanMember {
  final int id;
  final String name;
  final String device;
  final String node;
  final String ip;
  final int joined;
  final bool me;

  /// Answers the room. The network itself knows better while it runs.
  final bool seen;

  /// The app talks to this device directly, not over a relay.
  final bool direct;
  LanMember(Map<String, dynamic> j)
      : id = j['id'] ?? 0,
        name = j['name'] ?? '',
        device = j['device'] ?? '',
        node = j['node'] ?? '',
        ip = j['ip'] ?? '',
        joined = j['joined'] is num ? (j['joined'] as num).toInt() : 0,
        me = j['me'] == true,
        seen = j['online'] == true,
        direct = j['direct'] == true;
}

class LanRequest {
  final int id;
  final String name;
  final String device;

  /// Comes under the name or the ID of a device that is known with another key.
  final bool other;
  LanRequest(Map<String, dynamic> j)
      : id = j['id'] ?? 0,
        name = j['name'] ?? '',
        device = j['device'] ?? '',
        other = j['other'] == true;
}

class LanNode {
  final bool direct;

  /// Over the connection of the app, which may be relayed itself.
  final bool tunnel;
  final int ms;
  LanNode(Map<String, dynamic> j)
      : direct = j['direct'] == true,
        tunnel = j['tunnel'] == true,
        ms = j['ms'] ?? 0;

  bool isDirect(LanMember m) => direct && (!tunnel || m.direct);
}

List<Map<String, dynamic>> _maps(dynamic list) => [
      for (final m in list is List ? list : const [])
        Map<String, dynamic>.from(m)
    ];

/// One of the rooms of this device, and its network.
class LanRoom {
  final Map<String, dynamic> _json;
  final Map<String, dynamic> _network;

  /// off, permission, starting, on or error
  final String state;

  LanRoom(this._json, Map<String, dynamic> network)
      : _network = _maps(network['detail']?['rooms'])
                .firstWhereOrNull((r) => r['ip'] == _address(_json['ip'])) ??
            const {},
        state = _json['on'] == false
            ? 'off'
            : _stateOf(network, _address(_json['ip']));

  static String _address(dynamic ip) => (ip ?? '').toString().split('/').first;

  /// The rooms share one program. While it runs, each of them may still be on its way.
  static String _stateOf(Map<String, dynamic> network, String ip) {
    final all = network['state'] ?? 'off';
    if (all != 'on') return all;
    final own = _maps(network['detail']?['rooms'])
        .firstWhereOrNull((r) => r['ip'] == ip);
    if (own?['running'] == true) return 'on';
    return (own?['error'] ?? '').isEmpty ? 'starting' : 'error';
  }

  String get rid => _json['rid'] ?? '';

  /// Only a chat of several devices, without a network.
  bool get isGroup => _json['group'] == true;

  /// A member took this device out. What was written before can still be read.
  bool get over => _json['over'] == true;

  /// Who brought this device into the group.
  String get by => _json['by'] ?? '';

  /// What somebody called it. A group may have no name.
  String get givenName => _json['name'] ?? '';
  String get name {
    if (!isGroup || givenName.isNotEmpty) return givenName;
    final others = members.where((m) => !m.me).map(memberName).join(', ');
    return others.isEmpty ? translate('group-alone') : others;
  }
  String get ip => _address(_json['ip']);

  /// What the user chose for this room.
  bool get on => _json['on'] != false;

  /// Whether passwordless join requests by exact room name are accepted.
  bool get discoverable => _json['discoverable'] != false;

  /// Epoch milliseconds when this device joined (or created) the room.
  int get joined => _json['joined'] is num ? (_json['joined'] as num).toInt() : 0;

  /// By the number of the message: how much of its file is here in percent, or -1 when it made place for
  /// newer ones. Files that are not in it are here.
  Map get files => _json['files'] is Map ? _json['files'] : const {};

  /// The number of the last chat message.
  int get lastChat => _json['chat'] ?? 0;

  /// Another one when a message was changed or deleted.
  String get chatChanges => _json['changes'] ?? '';

  late final List<LanMember> members =
      _maps(_json['members']).map(LanMember.new).toList();
  late final List<LanRequest> requests =
      _maps(_json['requests']).map(LanRequest.new).toList();

  /// The members that this device reaches now, by address.
  late final Map<String, LanNode> nodes = {
    for (final n in _maps(_network['nodes'])) '${n['ip']}': LanNode(n)
  };

  bool isOnline(LanMember m) =>
      m.me ? state == 'on' : (state == 'on' ? nodes.containsKey(m.ip) : m.seen);
}

/// What the user calls this device, or else what the others call it.
String memberName(LanMember m) {
  final own = linkModel.status.devices
          .firstWhereOrNull((d) => d.node == m.node && m.node.isNotEmpty)
          ?.alias ??
      '';
  return own.isNotEmpty && !m.me ? own : (m.name.isEmpty ? m.device : m.name);
}

/// How bringing people into a group went.
class Gathered {
  final String? error, rid;

  /// Who does not have it yet, for the user to read.
  final String? note;
  const Gathered({this.error, this.rid, this.note});

  static Gathered from(Map<String, dynamic> reply) {
    if (reply['ok'] != true) {
      return Gathered(error: translate(reply['error'] ?? 'Failed'));
    }
    final notes = [
      for (final how in ['away', 'old', 'strangers'])
        if (reply[how] is List && (reply[how] as List).isNotEmpty)
          '${(reply[how] as List).join(', ')}: ${translate('group-$how-tip')}'
    ];
    return Gathered(
        rid: reply['rid'], note: notes.isEmpty ? null : notes.join('\n'));
  }
}

/// Chats that the user deleted. They show again as soon as something is written there. A group is gone for
/// good, so it is not here.
final hiddenChats = <String>{}.obs;
const _optionHidden = 'chats-hidden';

void _readHidden() {
  try {
    hiddenChats.addAll((jsonDecode(bind.mainGetLocalOption(key: _optionHidden))
            as List)
        .map((e) => '$e'));
  } catch (_) {}
}

void hideEmptyChat(String key) {
  if (!hiddenChats.add(key)) return;
  bind.mainSetLocalOption(
      key: _optionHidden, value: jsonEncode(hiddenChats.toList()));
}

/// A request that no member has answered yet.
class LanWish {
  final String target;
  final String rid;
  final String room;

  /// An invitation that the user accepted. The device that sent it is off right now.
  final bool invited;
  LanWish(Map<String, dynamic> j)
      : target = j['target'] ?? '',
        rid = j['rid'] ?? '',
        room = j['name'] ?? '',
        invited = j['invited'] == true;
}

/// Another device wants this one in a room.
class LanInvitation {
  final String rid;
  final String room;
  final String by;
  LanInvitation(Map<String, dynamic> j)
      : rid = j['rid'] ?? '',
        room = j['name'] ?? '',
        by = j['by'] ?? '';
}

/// What the core says about the rooms of this device and about their networks.
class LanStatus {
  final Map<String, dynamic> json;
  LanStatus(this.json);

  Map<String, dynamic> get _network => json['network'] is Map
      ? Map<String, dynamic>.from(json['network'])
      : const {};

  late final List<LanRoom> rooms =
      _maps(json['rooms']).map((r) => LanRoom(r, _network)).toList();

  /// Chats of several devices. They are no part of the LAN bridge.
  late final List<LanRoom> groups =
      _maps(json['groups']).map((r) => LanRoom(r, const {})).toList();

  /// Whatever has a chat for more than two.
  List<LanRoom> get all => [...rooms, ...groups];
  late final List<LanWish> waiting =
      _maps(json['waiting']).map(LanWish.new).toList();

  /// Rooms that a member took this device out of: id and name.
  late final Map<String, String> removed = {
    for (final r in _maps(json['removed'])) '${r['rid']}': '${r['name']}'
  };

  late final List<LanInvitation> invitations =
      _maps(json['invited']).map(LanInvitation.new).toList();
  String get state => _network['state'] ?? 'off';

  /// A room of the LAN bridge or a group.
  LanRoom? room(String rid) =>
      rooms.firstWhereOrNull((r) => r.rid == rid) ??
      groups.firstWhereOrNull((r) => r.rid == rid);
}

class RoomMessage {
  final int id;
  final String name;
  final String text;
  final bool mine;
  final DateTime at;
  final MessageFile? file;
  final bool edited;
  final String event;
  RoomMessage(Map<String, dynamic> j)
      : id = j['id'] ?? 0,
        edited = j['edited'] == true,
        event = '${j['event'] ?? ''}',
        name = j['name'] ?? '',
        text = j['text'] ?? '',
        mine = j['me'] == true,
        file = MessageFile.from(j['file']),
        at = DateTime.fromMillisecondsSinceEpoch((j['at'] ?? 0) * 1000);

  bool get isSystem => event.isNotEmpty;

  String get displayText => event == 'left'
      ? translate('chat-member-left').replaceFirst('{name}', name)
      : text;

  String get summary =>
      isSystem ? displayText : DeviceMessage(id, at, text, file: file).summary;
}

enum LanRoomSort {
  joined,
  alphabetical,
  custom;

  static LanRoomSort fromName(String? value) {
    switch (value) {
      case 'alphabetical':
        return LanRoomSort.alphabetical;
      case 'custom':
        return LanRoomSort.custom;
      default:
        return LanRoomSort.joined;
    }
  }
}

/// Case-insensitive, Turkish-aware alphabetical comparison with deterministic exact-case tie-break
/// so case-sensitive room names (e.g. `Alpha` and `alpha`) keep a stable order.
int compareRoomNames(String a, String b) {
  final keyA = _roomSortKey(a);
  final keyB = _roomSortKey(b);
  final len = keyA.length < keyB.length ? keyA.length : keyB.length;
  for (var i = 0; i < len; i++) {
    final diff = keyA[i] - keyB[i];
    if (diff != 0) return diff;
  }
  if (keyA.length != keyB.length) return keyA.length - keyB.length;
  return a.compareTo(b);
}

const _turkishAlphabetOrder = <String, int>{
  'a': 10,
  'â': 11,
  'b': 20,
  'c': 30,
  'ç': 35,
  'd': 40,
  'e': 50,
  'f': 60,
  'g': 70,
  'ğ': 75,
  'h': 80,
  'ı': 85,
  'i': 90,
  'î': 91,
  'j': 100,
  'k': 110,
  'l': 120,
  'm': 130,
  'n': 140,
  'o': 150,
  'ö': 155,
  'p': 160,
  'q': 165,
  'r': 170,
  's': 180,
  'ş': 185,
  't': 190,
  'u': 200,
  'û': 201,
  'ü': 205,
  'v': 210,
  'w': 215,
  'x': 220,
  'y': 230,
  'z': 240,
};

List<int> _roomSortKey(String text) {
  final out = <int>[];
  for (final rune in text.trim().runes) {
    final ch = switch (rune) {
      0x0130 => 'i', // İ
      0x0049 => 'i', // I (treat ASCII I with i for English/mixed room names)
      0x0131 => 'ı', // ı
      _ => String.fromCharCode(rune).toLowerCase(),
    };
    final rank = _turkishAlphabetOrder[ch];
    if (rank != null) {
      out.add(1000 + rank);
    } else {
      out.add(rune);
    }
  }
  return out;
}

class LanMemberOrder {
  final LanRoomSort mode;
  final bool asc;
  final List<int> order;

  const LanMemberOrder({
    this.mode = LanRoomSort.joined,
    this.asc = true,
    this.order = const [],
  });

  factory LanMemberOrder.fromJson(Map<String, dynamic> j) => LanMemberOrder(
        mode: LanRoomSort.fromName(j['mode']?.toString()),
        asc: j['asc'] is bool ? j['asc'] as bool : true,
        order: j['order'] is List
            ? (j['order'] as List)
                .whereType<num>()
                .map((e) => e.toInt())
                .toList()
            : const [],
      );

  Map<String, dynamic> toJson() => {
        'mode': mode.name,
        'asc': asc,
        'order': order,
      };
}

class LanModel {
  static const invitation = 'byteconnect-oda:';
  static const _optionChatRead = 'room-chats-seen';
  static const _optionRoomOrder = 'lan-room-order';
  static const _optionMemberOrder = 'lan-member-order';
  static const _option = 'enable-lan-bridge';

  /// On Android the user has to allow the virtual network once, so it starts switched off.
  static const _androidOption = 'lan-bridge-on';

  final status = LanStatus({}).obs;

  /// Room ordering preference (join time, alphabetical, or drag-and-drop custom order).
  final sortMode = LanRoomSort.joined.obs;
  final sortAscending = true.obs;
  final customOrder = <String>[].obs;

  /// Per-room member ordering preference (self is always pinned on top).
  final memberOrders = <String, LanMemberOrder>{}.obs;
  bool _orderLoaded = false;

  /// The network as a whole. Each room has its own switch besides.
  final on = false.obs;

  /// On Windows, stopping the service deactivates all LAN bridges without mutating
  /// each room's saved enabled/disabled state, so restarting restores them exactly.
  final serviceStopped = false.obs;

  /// Another VPN has the only place that a phone has for one. So the rooms are off.
  final vpnInPlace = false.obs;

  /// By room.
  final chats = <String, List<RoomMessage>>{}.obs;
  final unread = <String, int>{}.obs;
  String? openChat;
  final Set<String> _known = {};
  bool _started = false;
  bool _first = true;
  String _lastRaw = '';

  bool get _visible =>
      [PeerTabIndex.bridge.index, PeerTabIndex.chat.index]
          .contains(gFFI.peerTabModel.currentTab) ||
      (HomePage.homeKey.currentState?.isChatPageCurrentTab ?? false);

  /// Somebody waits at the door of a room, invites this device, or wrote something.
  bool get hasNews =>
      status.value.invitations.isNotEmpty ||
      status.value.rooms.any((r) => r.requests.isNotEmpty) ||
      status.value.rooms.any((r) => (unread[r.rid] ?? 0) > 0);

  /// In all rooms and groups.
  int get unreadSum => unread.values.fold(0, (a, b) => a + b);

  bool isOn(LanRoom r) => on.value && !serviceStopped.value && r.on;

  void start() {
    if (_started || isWeb || isIOS) return;
    _started = true;
    _readHidden();
    () async {
      while (true) {
        try {
          await refresh();
        } catch (e) {
          debugPrint('lan bridge: $e');
        }
        await Future.delayed(_lastRaw.isEmpty
            ? const Duration(milliseconds: 500)
            : Duration(seconds: openChat != null ? 1 : (_visible ? 2 : 6)));
      }
    }();
  }

  Future<Map<String, dynamic>> _ask(Map<String, dynamic> request) async {
    final reply = await bind.mainGetCommon(key: 'lan:${jsonEncode(request)}');
    return reply.isEmpty ? {} : Map<String, dynamic>.from(jsonDecode(reply));
  }

  Future<void> refresh() async {
    final reply = await bind.mainGetCommon(key: 'lan:${jsonEncode({'op': 'status'})}');
    if (reply.isEmpty) return;
    String netRaw = '';
    if (isAndroid) {
      netRaw = await gFFI.invokeMethodWithResult<String>('lan_status') ?? '';
    }
    on.value = isAndroid
        ? bind.mainGetLocalOption(key: _androidOption) == 'Y'
        : mainGetBoolOptionSync(_option);
    serviceStopped.value =
        isWindows && mainGetBoolOptionSync(kOptionStopService);
    vpnInPlace.value = isAndroid && !on.value && await otherVpn();
    final combinedRaw = isAndroid ? '$reply|$netRaw' : reply;
    final LanStatus next;
    if (combinedRaw == _lastRaw) {
      next = status.value;
    } else {
      final json = Map<String, dynamic>.from(jsonDecode(reply));
      // During an engine restart or update, the core briefly returns `{"error":"off"}`.
      // Keep the previously loaded room list intact instead of flashing an empty LAN screen.
      if (json['error'] != null || json['rooms'] is! List) return;
      if (netRaw.isNotEmpty) json['network'] = jsonDecode(netRaw);
      next = LanStatus(json);
      _lastRaw = combinedRaw;
      status.value = next;
      _tellGroups(next);
      _tellRequests(next);
      _tellNewMembers(next);
      await _pullChats(next);
      final call = callModel.active?.place.rid;
      if (call != null && (next.room(call)?.over ?? false)) {
        await callModel.leave();
      }
    }
    if (isAndroid &&
        on.value &&
        next.state == 'off' &&
        next.rooms.any((r) => r.on)) {
      final no = await gFFI.invokeMethodWithResult<String>('lan_start', false);
      // Another VPN has taken the place, or the permission is gone. It stays off until somebody turns
      // it on, instead of starting forever.
      if (no != null && no.isNotEmpty) {
        await _setAndroid(false);
        on.value = false;
        if (no == 'vpn') showToast(translate('lan-vpn-took-over'));
      }
    }
  }

  Future<void> _setAndroid(bool v) =>
      bind.mainSetLocalOption(key: _androidOption, value: v ? 'Y' : 'N');

  void ensureOrderLoaded() {
    if (_orderLoaded) return;
    _orderLoaded = true;
    try {
      final raw = bind.mainGetLocalOption(key: _optionRoomOrder);
      if (raw.isNotEmpty) {
        final data = jsonDecode(raw);
        if (data is Map) {
          sortMode.value = LanRoomSort.fromName(data['mode']?.toString());
          if (data['asc'] is bool) sortAscending.value = data['asc'] as bool;
          if (data['order'] is List) {
            customOrder.assignAll((data['order'] as List)
                .map((e) => e.toString())
                .where((e) => e.isNotEmpty));
          }
        }
      }
    } catch (_) {}
    try {
      final rawMembers = bind.mainGetLocalOption(key: _optionMemberOrder);
      if (rawMembers.isNotEmpty) {
        final data = jsonDecode(rawMembers);
        if (data is Map) {
          final loaded = <String, LanMemberOrder>{};
          data.forEach((key, value) {
            if (value is Map) {
              loaded[key.toString()] =
                  LanMemberOrder.fromJson(Map<String, dynamic>.from(value));
            }
          });
          memberOrders.assignAll(loaded);
        }
      }
    } catch (_) {}
  }

  void _saveOrder() {
    try {
      bind.mainSetLocalOption(
          key: _optionRoomOrder,
          value: jsonEncode({
            'mode': sortMode.value.name,
            'asc': sortAscending.value,
            'order': customOrder.toList(),
          }));
    } catch (_) {}
  }

  void _saveMemberOrders() {
    try {
      final encoded = {
        for (final entry in memberOrders.entries)
          entry.key: entry.value.toJson(),
      };
      bind.mainSetLocalOption(
          key: _optionMemberOrder, value: jsonEncode(encoded));
    } catch (_) {}
  }

  LanMemberOrder memberOrderOf(String rid) {
    ensureOrderLoaded();
    return memberOrders[rid] ?? const LanMemberOrder();
  }

  /// Returns members of [room] with this device (`m.me`) ALWAYS pinned on top,
  /// and all other members ordered by the room's sort mode.
  List<LanMember> orderedMembers(LanRoom room) {
    ensureOrderLoaded();
    final self = <LanMember>[];
    final others = <LanMember>[];
    for (final m in room.members) {
      if (m.me) {
        self.add(m);
      } else {
        others.add(m);
      }
    }
    if (others.length <= 1) {
      return [...self, ...others];
    }
    final pref = memberOrders[room.rid] ?? const LanMemberOrder();
    final indexById = <int, int>{
      for (var i = 0; i < others.length; i++) others[i].id: i,
    };

    int byJoinTime(LanMember a, LanMember b) {
      if (a.joined > 0 && b.joined > 0 && a.joined != b.joined) {
        return a.joined.compareTo(b.joined);
      }
      return (indexById[a.id] ?? 0).compareTo(indexById[b.id] ?? 0);
    }

    switch (pref.mode) {
      case LanRoomSort.joined:
        others.sort((a, b) => pref.asc ? byJoinTime(a, b) : byJoinTime(b, a));
        break;
      case LanRoomSort.alphabetical:
        others.sort((a, b) {
          final cmp = compareRoomNames(a.name, b.name);
          final res = cmp != 0 ? cmp : a.id.compareTo(b.id);
          return pref.asc ? res : -res;
        });
        break;
      case LanRoomSort.custom:
        final rank = <int, int>{
          for (var i = 0; i < pref.order.length; i++) pref.order[i]: i,
        };
        others.sort((a, b) {
          final ra = rank[a.id];
          final rb = rank[b.id];
          if (ra != null && rb != null) return ra.compareTo(rb);
          if (ra != null) return -1;
          if (rb != null) return 1;
          return byJoinTime(a, b);
        });
        break;
    }
    return [...self, ...others];
  }

  /// Switches a room's member sort mode, or toggles ascending/descending when re-selecting.
  void selectMemberSort(String rid, LanRoomSort mode, [LanRoom? room]) {
    ensureOrderLoaded();
    final current = memberOrders[rid] ?? const LanMemberOrder();
    LanMemberOrder next;
    if (mode == LanRoomSort.custom) {
      var order = current.order;
      if (order.isEmpty) {
        final targetRoom = room ?? status.value.room(rid);
        if (targetRoom != null) {
          order = orderedMembers(targetRoom)
              .where((m) => !m.me)
              .map((m) => m.id)
              .toList();
        }
      }
      next = LanMemberOrder(
          mode: LanRoomSort.custom, asc: current.asc, order: order);
    } else if (current.mode == mode) {
      next = LanMemberOrder(
          mode: mode, asc: !current.asc, order: current.order);
    } else {
      next = LanMemberOrder(mode: mode, asc: true, order: current.order);
    }
    memberOrders[rid] = next;
    _saveMemberOrders();
  }

  /// Applies a manual drag-and-drop reorder over non-self members of a room and switches to custom mode.
  void reorderMembers(
      String rid, int oldIndex, int newIndex, List<LanMember> others) {
    ensureOrderLoaded();
    final list = List<LanMember>.of(others.where((m) => !m.me));
    if (list.length <= 1) return;
    if (newIndex > oldIndex) newIndex -= 1;
    if (oldIndex < 0 ||
        oldIndex >= list.length ||
        newIndex < 0 ||
        newIndex >= list.length ||
        oldIndex == newIndex) {
      return;
    }
    final moved = list.removeAt(oldIndex);
    list.insert(newIndex, moved);
    final current = memberOrders[rid] ?? const LanMemberOrder();
    memberOrders[rid] = LanMemberOrder(
      mode: LanRoomSort.custom,
      asc: current.asc,
      order: list.map((m) => m.id).toList(),
    );
    _saveMemberOrders();
  }

  /// Returns [rooms] sorted according to the active sort mode and direction.
  List<LanRoom> orderedRooms(List<LanRoom> rooms) {
    ensureOrderLoaded();
    final mode = sortMode.value;
    final asc = sortAscending.value;
    final savedOrder = customOrder.toList();
    if (rooms.length <= 1) return List<LanRoom>.of(rooms);

    final indexByRid = <String, int>{
      for (var i = 0; i < rooms.length; i++) rooms[i].rid: i,
    };

    int byJoinTime(LanRoom a, LanRoom b) {
      if (a.joined > 0 && b.joined > 0 && a.joined != b.joined) {
        return a.joined.compareTo(b.joined);
      }
      return (indexByRid[a.rid] ?? 0).compareTo(indexByRid[b.rid] ?? 0);
    }

    final sorted = List<LanRoom>.of(rooms);
    switch (mode) {
      case LanRoomSort.joined:
        sorted.sort((a, b) => asc ? byJoinTime(a, b) : byJoinTime(b, a));
        break;
      case LanRoomSort.alphabetical:
        sorted.sort((a, b) {
          final cmp = compareRoomNames(a.name, b.name);
          final res = cmp != 0 ? cmp : a.rid.compareTo(b.rid);
          return asc ? res : -res;
        });
        break;
      case LanRoomSort.custom:
        final rank = <String, int>{
          for (var i = 0; i < savedOrder.length; i++) savedOrder[i]: i,
        };
        sorted.sort((a, b) {
          final ra = rank[a.rid];
          final rb = rank[b.rid];
          if (ra != null && rb != null) return ra.compareTo(rb);
          if (ra != null) return -1;
          if (rb != null) return 1;
          return byJoinTime(a, b);
        });
        break;
    }
    return sorted;
  }

  /// Switches the room sort mode, or toggles ascending/descending when re-selecting the active mode.
  void selectSort(LanRoomSort mode, [List<LanRoom>? rooms]) {
    ensureOrderLoaded();
    if (mode == LanRoomSort.custom) {
      if (customOrder.isEmpty) {
        final current = orderedRooms(rooms ?? status.value.rooms);
        if (current.isNotEmpty) {
          customOrder.assignAll(current.map((r) => r.rid));
        }
      }
      sortMode.value = LanRoomSort.custom;
    } else if (sortMode.value == mode) {
      sortAscending.value = !sortAscending.value;
    } else {
      sortMode.value = mode;
      sortAscending.value = true;
    }
    _saveOrder();
  }

  /// Applies a drag-and-drop reorder over the currently displayed room list and switches to custom mode.
  void reorderRooms(int oldIndex, int newIndex, [List<LanRoom>? rooms]) {
    ensureOrderLoaded();
    final list = orderedRooms(rooms ?? status.value.rooms);
    if (list.length <= 1) return;
    if (newIndex > oldIndex) newIndex -= 1;
    if (oldIndex < 0 ||
        oldIndex >= list.length ||
        newIndex < 0 ||
        newIndex >= list.length ||
        oldIndex == newIndex) {
      return;
    }
    final moved = list.removeAt(oldIndex);
    list.insert(newIndex, moved);
    customOrder.assignAll(list.map((r) => r.rid));
    sortMode.value = LanRoomSort.custom;
    _saveOrder();
  }

  /// The last message that the user has seen, by room.
  Map<String, dynamic> get _chatRead {
    try {
      return Map<String, dynamic>.from(
          jsonDecode(bind.mainGetLocalOption(key: _optionChatRead)));
    } catch (_) {
      return {};
    }
  }

  Future<void> _pullChats(LanStatus s) async {
    if (chats.keys.any((k) => s.room(k) == null)) {
      chats.removeWhere((k, _) => s.room(k) == null);
      unread.removeWhere((k, _) => s.room(k) == null);
    }
    for (final r in s.all) {
      final was = _chatChanges[r.rid];
      _chatChanges[r.rid] = r.chatChanges;
      if (was != null && was != r.chatChanges) await _chatAgain(r.rid);
      final had = chats[r.rid];
      final last = had == null || had.isEmpty ? 0 : had.last.id;
      if (r.lastChat <= last) continue;
      _addChat(r, await _ask({'op': 'chat', 'rid': r.rid, 'after': last}),
          tell: had != null);
    }
    for (final r in s.all) {
      chats.putIfAbsent(r.rid, () => []);
    }
  }

  final _chatChanges = <String, String>{};

  /// A message that is on the screen already was changed or deleted.
  Future<void> _chatAgain(String rid) async {
    final all = chats[rid];
    if (all == null || all.isEmpty) return;
    final reply = await _ask({'op': 'chat', 'rid': rid, 'after': 0});
    if (reply['messages'] is! List) return;
    // The new ones come with their notification.
    final last = all.last.id;
    final now = chats[rid] = _maps(reply['messages'])
        .map(RoomMessage.new)
        .where((m) => m.id <= last)
        .toList();
    unread[rid] = min(unread[rid] ?? 0, now.where((m) => !m.mine).length);
  }

  /// Writes an own message anew, or deletes one: an own one for everybody (or only here when [here]
  /// is true), another one only here. Returns an error message or null.
  Future<String?> change(String rid, RoomMessage m, String? text,
      {bool here = false}) async {
    final onlyHere = here || !m.mine || (status.value.room(rid)?.over ?? false);
    final reply = await _ask(text == null && onlyHere
        ? {'op': 'hide', 'rid': rid, 'n': m.id}
        : {
            'op': 'change',
            'rid': rid,
            'n': m.id,
            if (text != null) 'text': text.trim()
          });
    if (reply['ok'] != true) return translate(reply['error'] ?? 'Failed');
    await refresh();
    return null;
  }

  Future<Gathered> createGroup(List<String> nodes, String name) async =>
      Gathered.from(await ask('group-create', {'nodes': nodes, 'room': name}));

  Future<Gathered> addToGroup(String rid, List<String> nodes) async =>
      Gathered.from(await ask('group-add', {'rid': rid, 'nodes': nodes}));

  /// Whoever is in a room or a group with this device may write to it, also without a session before.
  Future<String?> know(String node) async {
    for (final r in status.value.all.where((r) => !r.over)) {
      final m = r.members.firstWhereOrNull((m) => m.node == node);
      if (m != null) return await call('know', {'rid': r.rid, 'member': m.id});
    }
    return translate('chat-not-seen');
  }

  /// Out of the list. A group is left for that, a room of the LAN bridge stays as it is.
  Future<String?> deleteChat(LanRoom r) async {
    if (!r.isGroup) {
      hideEmptyChat(r.rid);
      await clearChat(r.rid);
      return null;
    }
    if (callModel.active?.place.rid == r.rid) await callModel.leave();
    return await call('leave', {'rid': r.rid});
  }

  /// Empties the chat of a room on this device.
  Future<void> clearChat(String rid) async {
    await _ask({'op': 'hide', 'rid': rid});
    await refresh();
  }

  void _addChat(LanRoom r, Map<String, dynamic> reply, {required bool tell}) {
    final all = chats[r.rid] ?? [];
    final last = all.isEmpty ? 0 : all.last.id;
    final news = _maps(reply['messages'])
        .map(RoomMessage.new)
        .where((m) => m.id > last)
        .toList();
    if (news.isEmpty) return;
    chats[r.rid] = [...all, ...news];
    if (openChat == r.rid) return markChatRead(r.rid);
    final read = _chatRead[r.rid] ?? 0;
    final others = news.where((m) => !m.mine && m.id > read).toList();
    unread[r.rid] = (unread[r.rid] ?? 0) + others.length;
    if (tell && others.isNotEmpty) {
      final lastMsg = others.last;
      notifyUser(
          r.name,
          lastMsg.isSystem
              ? lastMsg.summary
              : '${lastMsg.name}: ${lastMsg.summary}',
          () => showRoomChat(r.rid));
    }
  }

  void markChatRead(String rid) {
    unread[rid] = 0;
    final read = _chatRead, all = chats[rid] ?? [];
    if (all.isNotEmpty && all.last.id > (read[rid] ?? 0)) {
      read.removeWhere((k, _) => status.value.room(k) == null);
      read[rid] = all.last.id;
      bind.mainSetLocalOption(key: _optionChatRead, value: jsonEncode(read));
    }
  }

  /// Returns an error message, or null when the file is with the room.
  Future<String?> sendFile(String rid, String path) async {
    final reply = await messageFile({'do': 'put', 'rid': rid, 'path': path});
    if (reply['ok'] != true) return translate(reply['error'] ?? 'Failed');
    await refresh();
    return null;
  }

  /// Copies the file of a message into a folder.
  Future<({String? path, String? error})> saveFile(
      String rid, int id, String dir) async {
    final reply =
        await messageFile({'do': 'get', 'rid': rid, 'id': id, 'dir': dir});
    return reply['ok'] == true
        ? (path: reply['path'] as String?, error: null)
        : (path: null, error: translate(reply['error'] ?? 'Failed'));
  }

  /// Returns an error message, or null when the room has it.
  Future<String?> say(String rid, String text) async {
    final all = chats[rid] ?? [];
    final reply = await _ask({
      'op': 'say',
      'rid': rid,
      'text': text,
      'after': all.isEmpty ? 0 : all.last.id
    });
    final room = status.value.room(rid);
    if (reply['messages'] is! List || room == null) {
      return translate(reply['error'] ?? 'Failed');
    }
    _addChat(room, reply, tell: false);
    return null;
  }

  Map<String, Set<int>> _inside = {};

  /// Says who came in while this device is in the room.
  void _tellNewMembers(LanStatus s) {
    for (final r in s.rooms) {
      final known = _inside[r.rid];
      if (known == null) continue;
      for (final m in r.members) {
        if (!m.me && !known.contains(m.id)) {
          notifyUser(r.name, '${m.name} ${translate('came-in-tip')}', _show,
              event: true);
        }
      }
    }
    _inside = {
      for (final r in s.rooms) r.rid: {for (final m in r.members) m.id}
    };
  }

  /// Says that somebody brought this device into a group.
  void _tellGroups(LanStatus s) {
    for (final r in s.groups) {
      if (_known.add('group ${r.rid}') && !_first && r.by.isNotEmpty) {
        notifyUser(r.name, '${r.by} ${translate('group-added-you-tip')}',
            () => showRoomChat(r.rid),
            event: true);
      }
    }
  }

  void _tellRequests(LanStatus s) {
    for (final i in s.invitations) {
      if (_known.add('invited ${i.rid}') && !_first) {
        notifyUser(i.room, '${i.by} ${translate('invites-you-tip')}', _show,
            event: true);
      }
    }
    for (final r in s.rooms) {
      for (final q in r.requests) {
        if (_known.add('${r.rid} ${q.id}') && !_first) {
          notifyUser(
              r.name, '${q.name}: ${translate('wants-to-join-tip')}', _show,
              event: true);
        }
      }
    }
    _first = false;
  }

  void _show() => gFFI.peerTabModel.setCurrentTab(PeerTabIndex.bridge.index);

  Future<Map<String, dynamic>> ask(String op,
      [Map<String, dynamic> more = const {}]) async {
    final reply = await _ask({'op': op, ...more});
    await refresh();
    return reply;
  }

  static String? errorOf(Map<String, dynamic> reply) => reply['error'] is String
      ? translate(reply['error'])
      : (reply['ok'] == true ? null : translate('Failed'));

  /// Returns an error message, or null when it is done.
  Future<String?> call(String op,
          [Map<String, dynamic> more = const {}]) async =>
      errorOf(await ask(op, more));

  /// Returns the name of the room, or null for a text that is no invitation.
  Future<String?> readInvite(String text) async {
    final reply = await _ask({'op': 'read-invite', 'text': text});
    return reply['ok'] == true ? reply['room'] ?? '' : null;
  }

  Future<String> makeInvite(String rid) async =>
      (await _ask({'op': 'make-invite', 'rid': rid}))['text'] ?? '';

  /// Switches one room. Returns an error message, or null when it is done.
  Future<String?> setOn(String rid, bool value) async {
    final error = await call('switch', {'rid': rid, 'on': value});
    if (error != null) return error;
    if (value) return await turnOn();
    // The phone has a place for one VPN only. Without a room it belongs to the others.
    if (isAndroid && !status.value.rooms.any((r) => r.on)) {
      await gFFI.invokeMethodWithResult<String>('lan_stop');
      await _setAndroid(false);
      await refresh();
    }
    return null;
  }

  /// Runs the network of the rooms that are on.
  Future<String?> turnOn() async {
    if (isAndroid) {
      final r = await gFFI.invokeMethodWithResult<String>('lan_start', true);
      if (r != null && r.isNotEmpty) return translate('lan-permission-android');
      await _setAndroid(true);
    } else {
      await bind.mainSetOption(key: _option, value: '');
      allow();
    }
    on.value = true;
    await refresh();
    return null;
  }

  /// Another virtual network, such as Tailscale, ends when this one starts. Android allows only one.
  Future<bool> otherVpn() async =>
      isAndroid &&
      (await gFFI.invokeMethodWithResult<bool>('lan_other_vpn') ?? false);

  /// Windows shows its administrator question.
  void allow() => bind.mainSetCommon(key: 'lan-allow', value: 'Y');
}

final lanModel = LanModel();
