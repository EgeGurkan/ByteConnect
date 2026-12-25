import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common/widgets/peers_view.dart';
import 'package:flutter_hbb/models/link_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';

/// The devices that the user added, see `link_model.dart`.
class GroupModel {
  final RxBool loading = false.obs;
  final RxList<Peer> peers = RxList.empty(growable: true);
  WeakReference<FFI> parent;
  final Map<String, VoidCallback> _peerIdUpdateListeners = {};

  late final Peers peersModel;

  GroupModel(this.parent) {
    peersModel = Peers(
        name: PeersModelName.group,
        getInitPeers: () => peers,
        loadEvent: LoadEvent.group);
  }

  /// Asks all devices now instead of waiting for their turn.
  Future<void> pull() async {
    if (loading.value) return;
    loading.value = true;
    try {
      await linkModel.ask({'op': 'hurry'});
      await Future.delayed(const Duration(milliseconds: 1500));
      await linkModel.refresh();
    } finally {
      loading.value = false;
    }
  }

  /// Draws the list again only when a device is new, gone or has another name.
  void show(List<Peer> now) {
    if (now.length == peers.length &&
        now.every((n) => peers.any((p) => p.equal(n)))) return;
    peers.value = now;
    for (final listener in _peerIdUpdateListeners.values) {
      listener();
    }
    platformFFI.tryHandle({'name': LoadEvent.group});
  }

  void addPeerUpdateListener(String key, VoidCallback listener) {
    _peerIdUpdateListeners[key] = listener;
  }

  void removePeerUpdateListener(String key) {
    _peerIdUpdateListeners.remove(key);
  }
}
