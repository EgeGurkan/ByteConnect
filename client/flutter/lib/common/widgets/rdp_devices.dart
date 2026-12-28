// Saved computers that are reached over RDP, such as the one at work behind a VPN.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../desktop/widgets/material_mod_popup_menu.dart' as mod_menu;
import '../../desktop/widgets/popup_menu.dart';
import '../../models/platform_model.dart';
import '../../models/rdp_model.dart';
import '../../utils/multi_window_manager.dart';
import 'dialog.dart';
import 'glass.dart';
import 'device_card.dart';
import 'peer_card.dart' show build_more;
import 'peers_view.dart' show peerSearchText;
import 'rdp_page.dart';
import 'toolbar.dart' show mayUseMicrophone;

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

RxString? _sort;
RxString get rdpSort => _sort ??= () {
      final saved = bind.getLocalFlutterOption(k: kOptionRdpSorting);
      return (rdpSorts.contains(saved) ? saved : rdpSorts.first).obs;
    }();

/// The keys of the computers that are marked. Null while nobody marks any.
final rdpMarked = Rxn<Set<String>>();

List<RdpDevice> visibleRdp() =>
    shownRdp(rdpDevices.all, peerSearchText.value, rdpSort.value);

void deleteMarkedRdp() => deleteConfirmDialog(() async {
      final keys = rdpMarked.value ?? const {};
      rdpMarked.value = null;
      await rdpDevices.removeAll(keys);
    }, translate('Delete'));

class _List extends StatelessWidget {
  final List<RdpDevice> all;
  const _List(this.all);

  @override
  Widget build(BuildContext context) => Obx(() {
        final shown = shownRdp(all, peerSearchText.value, rdpSort.value);
        return DeviceCards(
          count: shown.length,
          card: (i) => RdpCard(shown[i],
              key: ValueKey(shown[i].key), mayBeMarked: true),
        );
      });
}

/// The ones that were opened before, for the list of recent sessions.
List<RdpDevice> recentRdp(String search) {
  if (!isWindows && !isAndroid) return const [];
  final s = search.trim().toLowerCase();
  return rdpDevices.recent
      .where((d) => '${d.name}\n${d.host}'.toLowerCase().contains(s))
      .take(6)
      .toList();
}

class _Mark extends StatelessWidget {
  final bool small;
  const _Mark({this.small = false});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Container(
      padding: EdgeInsets.symmetric(
          horizontal: small ? 4 : 6, vertical: small ? 0 : 1),
      decoration: BoxDecoration(
          color: g.accent.withOpacity(0.16),
          borderRadius: BorderRadius.circular(5)),
      child: Text('MRDP',
          style: TextStyle(
              fontSize: small ? 9.5 : 11,
              fontWeight: FontWeight.w700,
              color: g.accent)),
    );
  }
}

/// Looks like the card of any other device. The picture, the mark and the menu are its own.
class RdpCard extends StatefulWidget {
  final RdpDevice device;

  /// In the list of the RDP computers several can be marked at once.
  final bool mayBeMarked;
  const RdpCard(this.device, {super.key, this.mayBeMarked = false});

  @override
  State<RdpCard> createState() => _RdpCardState();
}

class _RdpCardState extends State<RdpCard> {
  var _menuAt = RelativeRect.fill;
  bool _hover = false;

  RdpDevice get d => widget.device;

  void _at(Offset p) => _menuAt = RelativeRect.fromLTRB(p.dx, p.dy, p.dx, p.dy);

  void _menu() {
    MenuEntryButton<String> entry(String label, VoidCallback run) =>
        MenuEntryButton<String>(
          childBuilder: (style) => Text(translate(label), style: style),
          proc: run,
          dismissOnClicked: true,
        );
    final entries = <MenuEntryBase<String>>[
      entry('Connect', () => connectRdp(d)),
      entry('Edit', () => editRdpDevice(d)),
      MenuEntryDivider<String>(),
      entry('Delete', _remove),
    ];
    mod_menu.showMenu(
      context: context,
      position: _menuAt,
      elevation: 0,
      items: [
        for (final e in entries)
          ...e.build(
              context,
              const MenuConfig(
                  commonColor: CustomPopupMenuTheme.commonColor,
                  height: CustomPopupMenuTheme.height,
                  dividerHeight: CustomPopupMenuTheme.dividerHeight))
      ],
    );
  }

  void _menuAtCard(Offset at) {
    if (widget.mayBeMarked && rdpMarked.value != null) return;
    _at(at);
    _menu();
  }

  void _remove() => deleteConfirmDialog(() async {
        await rdpDevices.remove(d.key);
      }, '${translate('Delete')}: ${d.title}');

  Widget _more(DeviceCardKind kind, bool? marked) {
    if (marked != null) {
      return Padding(
        padding: kind == DeviceCardKind.phone
            ? const EdgeInsets.all(12)
            : EdgeInsets.only(right: kind == DeviceCardKind.line ? 4 : 0),
        child: marked
            ? Icon(Icons.check_box, color: MyTheme.accent)
            : const Icon(Icons.check_box_outline_blank),
      );
    }
    if (kind == DeviceCardKind.phone) {
      return InkWell(
        onTapDown: (e) => _at(e.globalPosition),
        onTap: _menu,
        child: const Padding(
            padding: EdgeInsets.all(12), child: Icon(Icons.more_vert)),
      );
    }
    return Listener(
      onPointerDown: (e) => _at(e.position),
      child: build_more(context, onTap: _menu),
    );
  }

  Widget _body(DeviceCardKind kind, bool? marked) {
    final g = Glass.of(context);
    // The small cards have no room for the mark beside the name.
    final small = kind == DeviceCardKind.line &&
        peerCardUiType.value == PeerUiType.tile;
    return DeviceCardBody(
      kind: kind,
      icon: DeviceIcon(
        kind: kind,
        tint: g.accent,
        children: (size) => [
          Icon(Icons.desktop_windows_rounded,
              size: size * 0.55, color: Colors.white)
        ],
      ),
      title: Text(d.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
              fontSize: DeviceCardBody.titleSize(kind),
              height: 1.25,
              fontWeight: FontWeight.w600,
              color: g.text)),
      status: Row(children: [
        if (small) ...const [_Mark(small: true), SizedBox(width: 6)],
        Expanded(
          child: Text(d.name.isEmpty ? d.user : '${d.host} · ${d.user}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, height: 1.2, color: g.textDim)),
        ),
      ]),
      badge: small
          ? const SizedBox.shrink()
          : Padding(
              padding: EdgeInsets.only(
                  right: 4, top: kind == DeviceCardKind.card ? 6 : 0),
              child: const _Mark()),
      more: _more(kind, marked),
    );
  }

  @override
  Widget build(BuildContext context) => Obx(() {
        final kind = deviceCardKind;
        final all = widget.mayBeMarked ? rdpMarked.value : null;
        final marked = all?.contains(d.key);
        void tap() {
          if (all == null) {
            connectRdp(d);
          } else {
            rdpMarked.value =
                marked! ? all.difference({d.key}) : {...all, d.key};
          }
        }

        final touch = GestureDetector(
          behavior: HitTestBehavior.opaque,
          onSecondaryTapDown: (e) => _at(e.globalPosition),
          onSecondaryTap: all == null ? _menu : null,
          onTap: tap,
          child: _body(kind, marked),
        );
        if (kind == DeviceCardKind.phone) {
          return KeyReach(
            radius: 16,
            onTap: tap,
            onMenu: _menuAtCard,
            child: GlassPanel(
                radius: 16,
                padding: const EdgeInsets.fromLTRB(12, 10, 0, 10),
                child: touch),
          );
        }
        return MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: Container(
            foregroundDecoration: BoxDecoration(
              border: Border.all(
                  color: _hover
                      ? Theme.of(context).colorScheme.primary
                      : Colors.transparent,
                  width: 1.5),
              borderRadius: BorderRadius.circular(deviceCardRadius(kind)),
            ),
            child: KeyReach(
                radius: deviceCardRadius(kind),
                onTap: tap,
                onMenu: _menuAtCard,
                child: touch),
          ),
        );
      });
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
Future<void> editRdpDevice([RdpDevice? old]) async {
  final context = globalKey.currentContext;
  if (context == null) return;
  // A dialog of the app itself lies above the lists that open in it, so this one is a page of Flutter.
  await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => RdpEditor(old));
}

class RdpEditor extends StatefulWidget {
  final RdpDevice? old;
  const RdpEditor(this.old, {super.key});

  @override
  State<RdpEditor> createState() => _RdpEditorState();
}

class _RdpEditorState extends State<RdpEditor> {
  bool get _isNew => widget.old == null;
  late final RdpDevice d =
      (_isNew ? null : rdpDevices.find(widget.old!.key)) ??
          RdpDevice(key: RdpDevice.newKey());
  late final _name = TextEditingController(text: d.name);
  late final _host = TextEditingController(text: d.host);
  late final _user = TextEditingController(text: d.user);
  final _password = TextEditingController();
  late bool _remember = _isNew || d.secret.isNotEmpty;
  bool _save = true, _busy = false;
  String? _hostError, _userError;

  @override
  void dispose() {
    for (final c in [_name, _host, _user, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit({required bool connect}) async {
    final host = _host.text.trim(), user = _user.text.trim();
    setState(() {
      _hostError = host.isEmpty ? translate('rdp-bad-address') : null;
      _userError = user.isEmpty ? translate('rdp-no-user') : null;
    });
    if (_hostError != null || _userError != null || _busy) return;
    _busy = true;
    // Another computer has maybe another password.
    final moved = host != d.host || user != d.user;
    final password = _password.text;
    d
      ..host = host
      ..user = user
      ..name = _name.text.trim();
    if (!_remember || moved && password.isEmpty) d.secret = '';
    if (_remember && password.isNotEmpty) {
      d.secret = await RdpSecrets.seal(password);
    }
    if (_save || !connect) await rdpDevices.save(d);
    if (!mounted) return;
    Navigator.pop(context);
    if (!connect) return;
    password.isEmpty ? await connectRdp(d) : _start(d, password);
  }

  Widget _option(String label, bool value, void Function(bool) set) =>
      CheckboxListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        value: value,
        onChanged: (v) => setState(() => set(v == true)),
        title: Text(translate(label), style: const TextStyle(fontSize: 14)),
      );

  Widget _choice<T>(
          String label, T value, List<(T, String)> all, void Function(T) set) =>
      Row(children: [
        Expanded(
            flex: 2,
            child:
                Text(translate(label), style: const TextStyle(fontSize: 14))),
        Expanded(
          flex: 3,
          child: DropdownButton<(T,)>(
            isExpanded: true,
            value: (value,),
            onChanged: (v) {
              if (v != null) set(v.$1);
            },
            items: [
              for (final (v, name) in all)
                DropdownMenuItem(
                    value: (v,),
                    child: Text(name,
                        maxLines: 1, overflow: TextOverflow.ellipsis)),
            ],
          ),
        ),
      ]);

  Future<void> _setSound(bool out, String v) async {
    if (!out && v == 'here' && !await mayUseMicrophone()) return;
    if (mounted) setState(() => setRdpSound(d, out, v));
  }

  @override
  Widget build(BuildContext context) {
    void close() => Navigator.pop(context);
    return CustomAlertDialog(
      title: Text(translate(_isNew ? 'rdp-add' : 'Edit')),
      contentBoxConstraints: const BoxConstraints(maxWidth: 440),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DialogTextField(title: translate('Name'), controller: _name),
          DialogTextField(
              title: translate('rdp-address'),
              hintText: 'pc-042 / 10.20.30.40',
              controller: _host,
              errorText: _hostError),
          DialogTextField(
              title: translate(DialogTextField.kUsernameTitle),
              hintText: r'SIRKET\ad.soyad',
              controller: _user,
              errorText: _userError),
          PasswordWidget(
              controller: _password,
              autoFocus: false,
              hintText: !_isNew && d.secret.isNotEmpty
                  ? translate('rdp-password-kept')
                  : null),
          const SizedBox(height: 8),
          _option('Remember password', _remember, (v) => _remember = v),
          _option('rdp-share-text', d.text, (v) => d.text = v),
          _option('rdp-share-files', d.files, (v) => d.files = v),
          _option('rdp-plain', d.plain, (v) => d.plain = v),
          _option('rdp-awake', d.awake, (v) => d.awake = v),
          if (_isNew) _option('rdp-save', _save, (v) => _save = v),
          const SizedBox(height: 4),
          _choice(
              'rdp-keyboard',
              rdpLayouts.containsKey(d.layout) ? d.layout : 0,
              [
                for (final e in rdpLayouts.entries) (e.key, translate(e.value))
              ],
              (v) => setState(() => d.layout = v)),
          _choice('Resolution', d.screen, rdpScreenChoices(),
              (v) => setState(() => d.screen = v)),
          _choice('rdp-scale', d.scale, rdpScaleChoices(),
              (v) => setState(() => d.scale = v)),
          for (final out in [true, false])
            _choice(out ? 'rdp-speaker' : 'rdp-microphone', rdpSoundOf(d, out),
                rdpSoundChoices(out), (v) => _setSound(out, v)),
        ],
      ),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        if (_isNew)
          dialogButton('Add',
              onPressed: () => _submit(connect: false), isOutline: true),
        dialogButton(_isNew ? 'Connect' : 'Save',
            onPressed: () => _submit(connect: _isNew)),
      ],
      onSubmit: () => _submit(connect: _isNew),
      onCancel: close,
    );
  }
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
