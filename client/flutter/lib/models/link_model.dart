// The devices that this one knows: the ones that its user added, and the ones that it had a session
// with. The core finds them by itself, there is no server to set up and no account. See `src/link.rs`.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

import '../common.dart';
import '../consts.dart';
import 'lan_model.dart';
import 'message_model.dart';
import 'peer_model.dart';
import 'platform_model.dart';

class LinkDevice {
  final String id;

  /// Its public key, which stays when the ID changes.
  final String node;

  /// What the device calls itself, and what the user of this device calls it.
  final String name;
  final String alias;
  final String user;
  final String os;

  /// The user added it to the devices.
  final bool listed;

  /// There was a session with it, in one direction or the other.
  final bool known;
  final bool online;

  /// Its network address is known, so it can be woken up.
  final bool wake;

  LinkDevice(Map<String, dynamic> j)
      : id = j['id'] ?? '',
        node = j['node'] ?? '',
        name = j['name'] ?? '',
        alias = j['alias'] ?? '',
        user = j['user'] ?? '',
        os = j['os'] ?? '',
        listed = j['listed'] == true,
        known = j['known'] == true,
        online = j['online'] == true,
        wake = j['wake'] == true;

  /// What to call it on the screen.
  String get title => alias.isNotEmpty ? alias : (name.isNotEmpty ? name : id);

  Peer toPeer() => Peer.fromJson({
        'id': id,
        'hostname': name,
        'username': user,
        'platform': os,
        'alias': alias,
      })
        ..online = online;
}

enum LinkState { starting, ready, onlyHere, failed }

class LinkStatus {
  /// Other devices can find this one from everywhere.
  final bool online;

  /// On some network, with or without internet.
  final bool lan;

  /// Goes up with every message and every change of the list.
  final int? version;
  final List<LinkDevice> devices;

  LinkStatus(Map<String, dynamic> j)
      : online = j['online'] == true,
        lan = j['lan'] == true,
        version = j['v'],
        devices = ((j['devices'] ?? []) as List)
            .map((d) => LinkDevice(Map<String, dynamic>.from(d)))
            .toList();

  /// What the user sees under "Devices".
  Iterable<LinkDevice> get listed => devices.where((d) => d.listed);

  /// There was a session with them, but nobody added them. They belong to the last sessions.
  Iterable<LinkDevice> get visitors => devices.where((d) => !d.listed);

  LinkDevice? device(String id) => devices
      .firstWhereOrNull((d) => d.id.toLowerCase() == id.toLowerCase());

  /// [patient] while it may still be starting.
  LinkState state({required bool patient}) {
    if (online) return LinkState.ready;
    if (patient) return LinkState.starting;
    return lan && version != null ? LinkState.onlyHere : LinkState.failed;
  }

  static const texts = {
    LinkState.starting: 'connecting_status',
    LinkState.ready: 'Connected',
    LinkState.onlyHere: 'only-home-network',
    LinkState.failed: 'Connection failed',
  };
}

class LinkModel {
  static const _poll = Duration(seconds: 2);
  static const _patience = Duration(seconds: 15);

  /// In the pocket every fifth time is enough for the notification of a message.
  static const _rarely = 5;
  int _slept = 0;

  LinkStatus status = LinkStatus({});
  final state = LinkState.starting.obs;
  DateTime _lastWell = DateTime.now();
  AppLifecycleState? _life;
  int? _version;
  Set<String> _visitors = {};
  bool _started = false;

  void start() {
    if (_started || isWeb || isIOS) return;
    _started = true;
    () async {
      while (true) {
        try {
          if (_mayAsk || ++_slept % _rarely == 0) {
            await refresh();
            await messageModel.readOpenChat();
          }
        } catch (e) {
          debugPrint('devices: $e');
        }
        await Future.delayed(_version == null
            ? const Duration(milliseconds: 500)
            : _poll);
      }
    }();
  }

  bool get _mayAsk {
    final life = WidgetsBinding.instance.lifecycleState;
    if (life == AppLifecycleState.resumed && life != _life) {
      // Whoever looks at the list does not want to wait for the next try, and a phone may have been
      // on another network since the last time.
      ask({'op': isAndroid ? 'network' : 'hurry'});
      lanModel.refresh();
      _lastWell = DateTime.now();
    }
    _life = life;
    // A phone in the pocket asks only now and then, unless it shares its screen or is in a room.
    return isDesktop ||
        life == null ||
        life == AppLifecycleState.resumed ||
        gFFI.serverModel.isStart ||
        lanModel.on.value;
  }

  Future<Map<String, dynamic>> ask(Map<String, dynamic> request) async {
    final reply = await bind.mainGetCommon(key: 'link:${jsonEncode(request)}');
    try {
      return Map<String, dynamic>.from(jsonDecode(reply));
    } catch (_) {
      return {};
    }
  }

  Future<void> refresh() async {
    final before = status;
    final now = status = LinkStatus(await ask({'op': 'status'}));
    if (now.online) _lastWell = DateTime.now();
    state.value =
        now.state(patient: DateTime.now().difference(_lastWell) < _patience);
    // The core starts again after an update. Its list is only away for a moment.
    if (now.version == null) {
      _version = null;
      return;
    }
    if (_version == now.version) return;
    _version = now.version;
    gFFI.groupModel.show(now.listed.map((d) => d.toPeer()).toList());
    _tellOnline(before, now);
    // Whoever was here just now shows among the last sessions.
    final visitors = {for (final d in now.visitors) '${d.id} ${d.title}'};
    if (!setEquals(visitors, _visitors)) {
      _visitors = visitors;
      bind.mainLoadRecentPeers();
    }
    await messageModel.pull();
  }

  /// All lists show at once who came and who left.
  void _tellOnline(LinkStatus before, LinkStatus now) {
    changed(bool online) => now.devices
        .where((d) =>
            d.online == online && before.device(d.id)?.online != d.online)
        .map((d) => d.id)
        .join(',');
    final came = changed(true), left = changed(false);
    if (came.isEmpty && left.isEmpty) return;
    platformFFI.tryHandle({
      'name': 'callback_query_onlines',
      'onlines': came,
      'offlines': left,
    });
  }

  bool isListed(String id) => status.device(id)?.listed ?? false;

  /// Puts a device into the list, with the name that it already has here. Returns an error message, or
  /// null when it is there.
  Future<String?> add(String id, {String alias = ''}) async {
    final reply = await ask({'op': 'add', 'id': id});
    if (reply['ok'] != true) return translate(reply['error'] ?? 'Failed');
    if (alias.isNotEmpty && (status.device(id)?.alias ?? '').isEmpty) {
      await ask({'op': 'rename', 'id': id, 'name': alias});
    }
    await refresh();
    return null;
  }

  /// Waits a moment for a device that was just added. Returns whether it answers.
  Future<bool> waitFor(String id) async {
    for (var i = 0; i < 14; i++) {
      if (status.device(id)?.online ?? false) return true;
      await Future.delayed(const Duration(milliseconds: 500));
      await refresh();
    }
    return false;
  }

  /// Only this device calls it so.
  Future<void> rename(String id, String name) async {
    if (status.device(id) == null) return;
    await ask({'op': 'rename', 'id': id, 'name': name});
    await refresh();
  }

  /// Out of the list. What was written with it goes too.
  Future<void> remove(Iterable<String> ids) async {
    for (final id in ids) {
      await ask({'op': 'remove', 'id': id});
    }
    await refresh();
  }

  /// An entry of the last sessions was deleted. A device in the list stays.
  Future<void> forget(Iterable<String> ids) async {
    for (final id in ids) {
      await ask({'op': 'forget', 'id': id});
    }
    await refresh();
  }
}

final linkModel = LinkModel();

/// A name works in any spelling, but the password is saved with the one that this device knows.
String asKnown(String id) {
  final same = id.toLowerCase();
  return gFFI.recentPeersModel.peers
          .firstWhereOrNull((p) => p.id.toLowerCase() == same)
          ?.id ??
      linkModel.status.device(id)?.id ??
      id;
}

/// Out of the last sessions. A device that the user also keeps among the devices or the favorites stays as it
/// is, with its password.
Future<void> forgetSessions(Iterable<String> ids) async {
  final favs = (await bind.mainGetFav()).toSet();
  for (final id in ids) {
    if (linkModel.isListed(id) || favs.contains(id)) {
      await bind.mainSetPeerOption(id: id, key: kOptionNotRecent, value: 'Y');
    } else {
      await bind.mainRemovePeer(id: id);
    }
  }
  await linkModel.forget(ids);
  bind.mainLoadRecentPeers();
}

/// They left the devices or the favorites. What was saved for one that no list shows any more goes with it.
Future<void> forgetUnlisted(Iterable<String> ids) async {
  final favs = (await bind.mainGetFav()).toSet();
  for (final id in ids) {
    if (linkModel.isListed(id) || favs.contains(id)) continue;
    final hidden = await bind.mainGetPeerOption(id: id, key: kOptionNotRecent);
    if (hidden.isNotEmpty) await bind.mainRemovePeer(id: id);
  }
}
