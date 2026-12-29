import 'package:flutter/material.dart';

import '../../common.dart';
import '../../models/link_model.dart';
import '../../models/message_model.dart';
import '../../models/peer_model.dart';
import '../../models/platform_model.dart';
import '../formatter/id_formatter.dart';
import 'dialog.dart';

/// Puts a device that already shows somewhere into the list of the user.
Future<void> addToDevices(String id, {String alias = ''}) async =>
    showToast(await linkModel.add(id, alias: alias) ?? translate('device-added'));

/// Takes devices out of the list. Asks first when messages would go with them.
void removeDevices(List<Peer> peers, {VoidCallback? onDone}) {
  final ids = peers.map((p) => p.id).toList();
  remove() async {
    await linkModel.remove(ids);
    await forgetUnlisted(ids);
    onDone?.call();
    showToast(translate('device-removed'));
  }

  if (!ids.any(messageModel.chats.containsKey)) {
    remove();
    return;
  }
  final title = ids.length == 1
      ? '${translate('Remove from devices')}: ${messageModel.nameOf(ids.first)}'
      : '${translate('Remove from devices')} (${ids.length})';
  gFFI.dialogManager.show((setState, close, context) {
    submit() {
      close();
      remove();
    }

    return CustomAlertDialog(
      title: Text(title),
      contentBoxConstraints: const BoxConstraints(maxWidth: 420),
      content: Text(translate('remove-device-tip'),
          style: const TextStyle(fontSize: 14, height: 1.45)),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        dialogButton('OK', onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}

/// Which devices of the list are to be among the favorites too.
Future<void> showAddFavorites() async {
  final favs = (await bind.mainGetFav()).toList();
  final there = favs.map((id) => id.toLowerCase()).toSet();
  final devices = linkModel.status.listed
      .where((d) => !there.contains(d.id.toLowerCase()))
      .toList();
  final chosen = <String>{};
  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      close();
      if (chosen.isEmpty) return;
      await bind.mainStoreFav(favs: [...favs, ...chosen]);
      await bind.mainLoadFavPeers();
      showToast(translate('Successful'));
    }

    return CustomAlertDialog(
      title: Text(translate('Add to Favorites')),
      contentBoxConstraints: const BoxConstraints(minWidth: 380, maxWidth: 420),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
              translate(
                  devices.isEmpty ? 'no-favorites-to-add' : 'add-favorites-tip'),
              style: const TextStyle(fontSize: 14, height: 1.45)),
          const SizedBox(height: 8),
          for (final d in devices)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: chosen.contains(d.id),
              onChanged: (v) => setState(
                  () => v == true ? chosen.add(d.id) : chosen.remove(d.id)),
              title: Text(d.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14)),
              subtitle: Text(formatID(d.id)),
            ),
        ],
      ),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        if (devices.isNotEmpty) dialogButton('OK', onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}

/// Another device by its ID.
void showAddDevice() {
  final input = IDTextEditingController();
  String? error;
  var busy = false;
  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      final id = input.id;
      if (id.isEmpty || busy) return;
      setState(() {
        busy = true;
        error = null;
      });
      final e = await linkModel.add(id);
      if (e != null) {
        setState(() {
          busy = false;
          error = e;
        });
        return;
      }
      final there = await linkModel.waitFor(id);
      close();
      showToast(translate(there ? 'device-added' : 'device-added-away'),
          timeout: const Duration(seconds: 4));
    }

    return CustomAlertDialog(
      title: Text(translate('Add device')),
      contentBoxConstraints: const BoxConstraints(maxWidth: 420),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(translate('add-device-tip'),
              style: const TextStyle(fontSize: 14, height: 1.45)),
          const SizedBox(height: 12),
          DialogTextField(
            title: 'ID',
            controller: input,
            inputFormatters: [IDTextInputFormatter()],
            errorText: error,
          ),
          if (busy) const LinearProgressIndicator(),
        ],
      ),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        dialogButton('OK', onPressed: busy ? null : submit),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}
