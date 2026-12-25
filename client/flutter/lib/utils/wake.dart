import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/link_model.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Phones cannot be woken over the network.
bool canWake(Peer peer) =>
    peer.platform != kPeerPlatformAndroid &&
    (linkModel.status.device(peer.id)?.wake ?? false);

/// Sends the wake signal from this device, and asks the devices of the list that are on: one of them may
/// be on the network of the computer that sleeps.
Future<void> wakeDevice(String id) async {
  await bind.mainWol(id: id);
  final reply = await linkModel.ask({'op': 'wake', 'id': id});
  showToast(translate(
      reply['error'] ?? (reply['ok'] == true ? 'wake-sent-tip' : 'Failed')));
}
