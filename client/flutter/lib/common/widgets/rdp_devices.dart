// Saved computers that are reached over RDP, such as the one at work behind a VPN.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../common.dart';
import '../../models/rdp_model.dart';
import '../../models/session_speed.dart';
import '../../utils/multi_window_manager.dart';
import 'dialog.dart';
import 'glass.dart';
import 'rdp_page.dart';

class RdpDevicesView extends StatelessWidget {
  const RdpDevicesView({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: rdpDevices,
        builder: (context, _) {
          final all = rdpDevices.all;
          return all.isEmpty ? const _Empty() : _List(all);
        },
      );
}

/// The ones that were opened before, above the other recent sessions.
class RecentWithRdp extends StatelessWidget {
  final Widget recent;
  const RecentWithRdp(this.recent, {super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([rdpDevices, gFFI.recentPeersModel]),
        child: recent,
        builder: (context, child) {
          final all = isWindows || isAndroid
              ? rdpDevices.recent.take(6).toList()
              : const <RdpDevice>[];
          final none = gFFI.recentPeersModel.peers.isEmpty;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (all.isNotEmpty)
              Flexible(
                flex: none ? 1 : 0,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                      maxHeight: none ? double.infinity : 208),
                  child: LayoutBuilder(builder: (context, box) {
                    const gap = 10.0;
                    final columns = (box.maxWidth / 320).floor().clamp(1, 3);
                    return SingleChildScrollView(
                      padding: EdgeInsets.only(
                          right: isDesktop ? 12 : 0, bottom: gap),
                      child: Wrap(spacing: gap, runSpacing: gap, children: [
                        for (final d in all)
                          SizedBox(
                              key: ValueKey(d.key),
                              width: ((box.maxWidth -
                                          (isDesktop ? 12 : 0) -
                                          gap * (columns - 1)) /
                                      columns)
                                  .floorToDouble(),
                              child: _Tile(d)),
                      ]),
                    );
                  }),
                ),
              ),
            // "No sessions yet" would not be true.
            if (all.isEmpty || !none) Expanded(child: child!),
          ]);
        },
      );
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.desktop_windows_rounded, size: 44, color: g.accent),
            const SizedBox(height: 14),
            Text(translate('rdp-title'),
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 18, fontWeight: FontWeight.w700, color: g.text)),
            const SizedBox(height: 8),
            Text(translate('rdp-tip'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, height: 1.45, color: g.textDim)),
            const SizedBox(height: 18),
            ElevatedButton(
                onPressed: () => editRdpDevice(),
                child: Text(translate('rdp-add'))),
          ]),
        ),
      ),
    );
  }
}

class _List extends StatelessWidget {
  final List<RdpDevice> all;
  const _List(this.all);

  @override
  Widget build(BuildContext context) => ListView(
        padding: EdgeInsets.only(right: isDesktop ? 12 : 0, bottom: 12),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: ElevatedButton.icon(
                onPressed: () => editRdpDevice(),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(translate('rdp-add'))),
          ),
          for (final d in all)
            Padding(
                key: ValueKey(d.key),
                padding: const EdgeInsets.only(top: 10),
                child: _Tile(d)),
        ],
      );
}

class _Tile extends StatelessWidget {
  final RdpDevice d;
  const _Tile(this.d);

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Material(
      color: g.tile,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => connectRdp(d),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
          child: Row(children: [
            Icon(Icons.desktop_windows_rounded, size: 24, color: g.accent),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Flexible(
                        child: Text(d.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: g.text)),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(
                            color: g.accent.withOpacity(0.16),
                            borderRadius: BorderRadius.circular(5)),
                        child: Text('MRDP',
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: g.accent)),
                      ),
                    ]),
                    const SizedBox(height: 2),
                    Text(d.name.isEmpty ? d.user : '${d.host} · ${d.user}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, color: g.textDim)),
                  ]),
            ),
            PopupMenuButton<String>(
              tooltip: translate('More'),
              icon: Icon(Icons.more_vert_rounded, color: g.textDim),
              onSelected: (what) =>
                  what == 'edit' ? editRdpDevice(d) : _remove(d),
              itemBuilder: (_) => [
                PopupMenuItem(value: 'edit', child: Text(translate('Edit'))),
                PopupMenuItem(
                    value: 'remove', child: Text(translate('Delete'))),
              ],
            ),
          ]),
        ),
      ),
    );
  }

  void _remove(RdpDevice d) => deleteConfirmDialog(() async {
        await rdpDevices.remove(d.key);
      }, '${translate('Delete')}: ${d.title}');
}

/// Opens a saved computer. Only a password that was not saved is asked for.
Future<void> connectRdp(RdpDevice shown) async {
  // On Windows the window of a session saves too, and the list on the screen does not hear of it.
  final d = rdpDevices.find(shown.key) ?? shown;
  final saved = await RdpSecrets.unseal(d.secret);
  if (saved.isNotEmpty) return _start(d, saved);
  final password = TextEditingController();
  gFFI.dialogManager.show((setState, close, context) {
    submit() {
      if (password.text.isEmpty) return;
      close();
      _start(d, password.text);
    }

    return CustomAlertDialog(
      title: Text(d.title),
      contentBoxConstraints: const BoxConstraints(maxWidth: 420),
      content: PasswordWidget(controller: password, autoFocus: true),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        dialogButton('Connect', onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}

void _start(RdpDevice d, String password) {
  unawaited(rdpDevices.touch(d.key));
  if (isDesktop) {
    rustDeskWinManager.newRdp(d.toJson(), password);
    return;
  }
  final context = globalKey.currentContext;
  if (context == null) return;
  Navigator.of(context).push(MaterialPageRoute(
      builder: (context) => RdpPage(
          device: d,
          password: password,
          onClose: () => Navigator.of(context).pop())));
}

/// A new computer, or what was chosen for a saved one.
void editRdpDevice([RdpDevice? old]) {
  final d = (old == null ? null : rdpDevices.find(old.key)) ??
      RdpDevice(key: RdpDevice.newKey());
  final host = TextEditingController(text: d.host);
  final user = TextEditingController(text: d.user);
  final name = TextEditingController(text: d.name);
  final password = TextEditingController();
  var save = true, remember = old == null || d.secret.isNotEmpty;
  String? hostError, userError;

  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      setState(() {
        hostError =
            host.text.trim().isEmpty ? translate('rdp-bad-address') : null;
        userError = user.text.trim().isEmpty ? translate('rdp-no-user') : null;
      });
      if (hostError != null || userError != null) return;
      // Another computer has another certificate, and maybe another password.
      final moved = host.text.trim() != d.host || user.text.trim() != d.user;
      if (host.text.trim() != d.host) d.trusted = '';
      d
        ..host = host.text.trim()
        ..user = user.text.trim()
        ..name = name.text.trim();
      if (!remember || moved && password.text.isEmpty) d.secret = '';
      if (remember && password.text.isNotEmpty) {
        d.secret = await RdpSecrets.seal(password.text);
      }
      close();
      if (save) await rdpDevices.save(d);
      if (old != null) return;
      password.text.isEmpty ? connectRdp(d) : _start(d, password.text);
    }

    Widget option(String label, bool value, void Function(bool) set) =>
        CheckboxListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: value,
          onChanged: (v) => setState(() => set(v == true)),
          title: Text(translate(label), style: const TextStyle(fontSize: 14)),
        );

    return CustomAlertDialog(
      title: Text(translate(old == null ? 'rdp-add' : 'Edit')),
      contentBoxConstraints: const BoxConstraints(maxWidth: 440),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DialogTextField(
              title: translate('rdp-address'),
              hintText: 'pc-042 / 10.20.30.40',
              controller: host,
              errorText: hostError),
          DialogTextField(
              title: translate(DialogTextField.kUsernameTitle),
              hintText: r'SIRKET\ad.soyad',
              controller: user,
              errorText: userError),
          PasswordWidget(
              controller: password,
              autoFocus: false,
              hintText: old != null && d.secret.isNotEmpty
                  ? translate('rdp-password-kept')
                  : null),
          const SizedBox(height: 8),
          option('Remember password', remember, (v) => remember = v),
          option('rdp-share-text', d.text, (v) => d.text = v),
          option('rdp-share-files', d.files, (v) => d.files = v),
          if (isWindows) option('rdp-sound', d.sound, (v) => d.sound = v),
          option('rdp-plain', d.plain, (v) => d.plain = v),
          option('rdp-awake', d.awake, (v) => d.awake = v),
          if (old == null) option('rdp-save', save, (v) => save = v),
          const SizedBox(height: 4),
          DialogTextField(title: translate('Name'), controller: name),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
                child: Text(translate('rdp-keyboard'),
                    style: const TextStyle(fontSize: 14))),
            DropdownButton<int>(
              value: rdpLayouts.containsKey(d.layout) ? d.layout : 0,
              onChanged: (v) => setState(() => d.layout = v ?? 0),
              items: [
                for (final MapEntry(key: number, value: label)
                    in rdpLayouts.entries)
                  DropdownMenuItem(
                      value: number, child: Text(translate(label))),
              ],
            ),
          ]),
          Row(children: [
            Expanded(
                child: Text(translate('Resolution'),
                    style: const TextStyle(fontSize: 14))),
            DropdownButton<int>(
              value: d.screen,
              onChanged: (v) => setState(() => d.screen = v ?? 0),
              items: [
                for (final h in RdpDevice.screens)
                  DropdownMenuItem(
                      value: h,
                      child: Text(h == 0
                          ? translate('rdp-screen-auto')
                          : sizeName(h * 16 ~/ 9, h))),
              ],
            ),
          ]),
          const SizedBox(height: 6),
          Text('${translate('rdp-share-tip')} ${translate('rdp-fps-tip')}',
              style: TextStyle(
                  fontSize: 12.5,
                  height: 1.4,
                  color: Glass.of(context).textDim)),
        ],
      ),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        dialogButton(old == null ? 'Connect' : 'Save', onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}

/// As Windows numbers them.
const rdpLayouts = <int, String>{
  0: 'rdp-keyboard-auto',
  0x041f: 'Türkçe Q',
  0x1041f: 'Türkçe F',
  0x0409: 'English (US)',
  0x0809: 'English (UK)',
  0x0407: 'Deutsch',
  0x040c: 'Français',
};
