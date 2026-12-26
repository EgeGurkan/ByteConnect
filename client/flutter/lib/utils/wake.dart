import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/common/widgets/glass.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/link_model.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Phones cannot be woken over the network.
bool canWake(Peer peer) =>
    peer.platform != kPeerPlatformAndroid &&
    (linkModel.status.device(peer.id)?.wake ?? false);

class WakeRelayOption {
  final String id;
  final String node;
  final String name;
  final bool online;
  final bool lan;
  final bool sameLan;
  final bool stranger;

  const WakeRelayOption({
    required this.id,
    required this.node,
    required this.name,
    required this.online,
    required this.lan,
    required this.sameLan,
    required this.stranger,
  });

  String get target => node.isNotEmpty ? node : id;
  String get displayName => name.isNotEmpty ? name : id;

  factory WakeRelayOption.fromJson(Map<String, dynamic> j) => WakeRelayOption(
        id: (j['id'] ?? '').toString(),
        node: (j['node'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        online: j['online'] == true,
        lan: j['lan'] == true,
        sameLan: j['same_lan'] == true,
        stranger: j['stranger'] == true,
      );
}

List<WakeRelayOption> parseWakeRelays(dynamic raw) {
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((m) => WakeRelayOption.fromJson(Map<String, dynamic>.from(m)))
      .where((r) => r.target.isNotEmpty)
      .toList();
}

String formatWakeSuccessMessage(
  Map<String, dynamic> reply, {
  String Function(String)? tr,
}) {
  final t = tr ?? translate;
  final local = reply['local'] == true;
  final via = (reply['via'] as List?)
          ?.whereType<String>()
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList() ??
      const <String>[];
  if (!local && via.isNotEmpty) {
    return t('wake-sent-via-tip').replaceAll('{device}', via.join(', '));
  }
  return t('wake-sent-tip');
}

/// Sends the wake signal from this device when on the target's LAN, or routes it automatically
/// through an active device on the same LAN. If no same-LAN device responds automatically,
/// prompts the user to choose a relay device manually.
Future<void> wakeDevice(String id) async {
  await bind.mainWol(id: id);
  final reply = await linkModel.ask({'op': 'wake', 'id': id});
  if (reply['ok'] == true) {
    showToast(formatWakeSuccessMessage(reply));
    return;
  }
  if (reply['need_relay'] == true) {
    final relays = parseWakeRelays(reply['relays']);
    if (relays.isNotEmpty) {
      showWakeRelayDialog(id, relays);
      return;
    }
  }
  showToast(translate(reply['error'] ?? 'Failed'));
}

/// Sends a remote power action (`lock`, `sleep`, `restart`, `shutdown`) to a paired computer,
/// asking for confirmation on disruptive actions (`sleep`, `restart`, `shutdown`).
Future<void> runPowerAction(
  String id,
  String label,
  String action, {
  bool confirm = false,
}) async {
  Future<void> execute() async {
    final reply = await linkModel.ask({
      'op': 'power',
      'id': id,
      'action': action,
    });
    if (reply['ok'] == true) {
      showToast(translate('power-sent-$action'));
    } else {
      showToast(translate(reply['error'] ?? 'Failed'));
    }
  }

  if (!confirm) {
    await execute();
    return;
  }

  final titleKey = switch (action) {
    'sleep' => 'Sleep',
    'restart' => 'Restart',
    'shutdown' => 'Shut down',
    _ => 'Actions',
  };
  final confirmKey = 'power-confirm-$action';
  final dangerous = action == 'shutdown' || action == 'restart';

  gFFI.dialogManager.show((setState, close, context) {
    final g = Glass.of(context);
    var busy = false;
    Future<void> submit() async {
      if (busy) return;
      setState(() => busy = true);
      close();
      await execute();
    }

    return CustomAlertDialog(
      title: Text(translate(titleKey)),
      contentBoxConstraints: const BoxConstraints(minWidth: 300, maxWidth: 400),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: g.text,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            translate(confirmKey),
            style: TextStyle(fontSize: 13.5, height: 1.4, color: g.textDim),
          ),
        ],
      ),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        dialogButton(
          titleKey,
          onPressed: submit,
          isOutline: false,
          buttonStyle: dangerous
              ? ElevatedButton.styleFrom(backgroundColor: Glass.error)
              : null,
        ),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}

void showWakeRelayDialog(String targetId, List<WakeRelayOption> relays) {
  String? selected = relays
      .cast<WakeRelayOption?>()
      .firstWhere((r) => r != null && r.online && r.lan && !r.stranger,
          orElse: () => relays.cast<WakeRelayOption?>().firstWhere(
              (r) => r != null && r.online && !r.stranger,
              orElse: () => relays.firstOrNull))
      ?.target;
  String? error;
  var busy = false;

  gFFI.dialogManager.show((setState, close, context) {
    final g = Glass.of(context);
    final itemRadius = concentricRadius(outerRadius: 18, padding: 14);

    Future<void> submit() async {
      final via = selected;
      if (via == null || via.isEmpty || busy) return;
      setState(() {
        busy = true;
        error = null;
      });
      final reply = await linkModel.ask({
        'op': 'wake',
        'id': targetId,
        'via': via,
        'force': true,
      });
      if (reply['ok'] == true) {
        close();
        showToast(formatWakeSuccessMessage(reply));
        return;
      }
      setState(() {
        busy = false;
        error = translate(reply['error'] ?? 'Failed');
      });
    }

    String statusText(WakeRelayOption r) {
      if (r.stranger) return translate('wake-relay-stranger-short');
      if (r.online && r.lan) return translate('wake-relay-online-lan');
      if (r.online) return translate('wake-relay-online-no-lan');
      return translate('Offline');
    }

    Color statusColor(WakeRelayOption r) {
      if (r.stranger) return Glass.error;
      if (r.online && r.lan) return Glass.online;
      if (r.online) return Glass.busy;
      return g.textDim.withOpacity(0.5);
    }

    return CustomAlertDialog(
      title: Text(translate('wake-relay-title')),
      contentBoxConstraints: const BoxConstraints(minWidth: 340, maxWidth: 420),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            translate('wake-relay-tip'),
            style: TextStyle(fontSize: 13, height: 1.4, color: g.textDim),
          ),
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 260),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final r in relays)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(itemRadius),
                        onTap: busy
                            ? null
                            : () => setState(() {
                                  selected = r.target;
                                  error = null;
                                }),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 140),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(
                            color: selected == r.target
                                ? g.accent.withOpacity(0.14)
                                : g.tile.withOpacity(0.65),
                            borderRadius: BorderRadius.circular(itemRadius),
                            border: Border.all(
                              color: selected == r.target
                                  ? g.accent.withOpacity(0.65)
                                  : g.border,
                            ),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: statusColor(r),
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      r.displayName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                        color: g.text,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      statusText(r),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: r.stranger
                                            ? Glass.error
                                            : g.textDim,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (selected == r.target)
                                Icon(Icons.check_circle_rounded,
                                    size: 18, color: g.accent),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                error!,
                style: const TextStyle(
                    fontSize: 12.5, height: 1.35, color: Glass.error),
              ),
            ),
          if (busy)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: LinearProgressIndicator(minHeight: 2),
            ),
        ],
      ),
      actions: [
        dialogButton('Cancel', onPressed: busy ? null : close, isOutline: true),
        dialogButton(
          'wake-relay-send',
          onPressed: busy || selected == null ? null : submit,
        ),
      ],
      onSubmit: busy || selected == null ? null : submit,
      onCancel: busy ? null : close,
    );
  });
}
