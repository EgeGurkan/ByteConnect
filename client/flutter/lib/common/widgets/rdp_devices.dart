// Saved computers that are reached over RDP, such as the one at work behind a VPN.

import 'dart:async';
import 'dart:math' show max;

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/platform_model.dart';
import '../../models/rdp_model.dart';
import '../../utils/multi_window_manager.dart';
import 'dialog.dart';
import 'glass.dart';
import 'peer_card.dart' show PeerUiType, peerCardUiType;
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
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) => Obx(() {
          final type = peerCardUiType.value, marked = rdpMarked.value;
          final shown = shownRdp(all, peerSearchText.value, rdpSort.value);
          // As the cards of the other lists: they share the whole row.
          final space = type == PeerUiType.list ? 8.0 : 12.0;
          const least = 200.0;
          final room = box.maxWidth - (isDesktop ? 12 : 0);
          final columns = type == PeerUiType.list
              ? 1
              : max(1, ((room + space) / (least + space)).floor());
          final width =
              ((room - space * (columns - 1)) / columns).floorToDouble();
          final card = type == PeerUiType.grid;
          return SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 12),
            child: Wrap(spacing: space, runSpacing: space, children: [
              for (final d in shown)
                SizedBox(
                  key: ValueKey(d.key),
                  width: width,
                  height: card ? 132 : 56,
                  child: _Markable(d.key, marked,
                      child: card
                          ? RdpCard(d)
                          : RdpTile(d, mark: type == PeerUiType.list)),
                ),
            ]),
          );
        }),
      );
}

/// While computers are marked, a tap marks one and does not open it.
class _Markable extends StatelessWidget {
  final String id;
  final Set<String>? marked;
  final Widget child;
  const _Markable(this.id, this.marked, {required this.child});

  @override
  Widget build(BuildContext context) {
    final all = marked;
    if (all == null) return child;
    final on = all.contains(id);
    final g = Glass.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => rdpMarked.value =
          on ? all.difference({id}) : {...all, id},
      child: Stack(fit: StackFit.expand, children: [
        AbsorbPointer(child: child),
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                    color: on ? g.accent : Colors.transparent, width: 2)),
          ),
        ),
        Positioned(
          right: 12,
          top: 16,
          child: Container(
            decoration: BoxDecoration(color: g.solid, shape: BoxShape.circle),
            child: Icon(
                on
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 24,
                color: on ? g.accent : g.textDim),
          ),
        ),
      ]),
    );
  }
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
  const _Mark();

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
          color: g.accent.withOpacity(0.16),
          borderRadius: BorderRadius.circular(5)),
      child: Text('MRDP',
          style: TextStyle(
              fontSize: 11, fontWeight: FontWeight.w700, color: g.accent)),
    );
  }
}

class _Menu extends StatelessWidget {
  final RdpDevice d;
  const _Menu(this.d);

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
        tooltip: translate('More'),
        icon: Icon(Icons.more_vert_rounded, color: Glass.of(context).textDim),
        padding: EdgeInsets.zero,
        onSelected: (what) => what == 'edit' ? editRdpDevice(d) : _remove(),
        itemBuilder: (_) => [
          PopupMenuItem(value: 'edit', child: Text(translate('Edit'))),
          PopupMenuItem(value: 'remove', child: Text(translate('Delete'))),
        ],
      );

  void _remove() => deleteConfirmDialog(() async {
        await rdpDevices.remove(d.key);
      }, '${translate('Delete')}: ${d.title}');
}

class _Texts extends StatelessWidget {
  final RdpDevice d;
  final bool mark;
  const _Texts(this.d, {this.mark = true});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Flexible(
              child: Text(d.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 15,
                      height: 1.25,
                      fontWeight: FontWeight.w600,
                      color: g.text)),
            ),
            if (mark) ...const [SizedBox(width: 8), _Mark()],
          ]),
          const SizedBox(height: 3),
          Text(d.name.isEmpty ? d.user : '${d.host} · ${d.user}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, height: 1.2, color: g.textDim)),
        ]);
  }
}

/// As big as the cards of the other devices beside it.
class RdpCard extends StatelessWidget {
  final RdpDevice d;
  const RdpCard(this.d, {super.key});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final radius = concentricRadius(
        outerRadius: kGlassRadius,
        padding: 16,
        outerBorder: 1,
        ownRadius: kGlassRadius);
    final shape = RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: BorderSide(color: g.hairline));
    return Material(
      color: g.tile,
      shape: shape,
      child: InkWell(
        customBorder: shape,
        onTap: () => connectRdp(d),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 8, 13),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                    color: g.accent,
                    borderRadius: BorderRadius.circular(concentricRadius(
                        outerRadius: radius,
                        padding: 14,
                        outerBorder: 1,
                        ownRadius: 11))),
                child: const Icon(Icons.desktop_windows_rounded,
                    size: 24, color: Colors.white),
              ),
              const Spacer(),
              const Padding(padding: EdgeInsets.only(top: 6), child: _Mark()),
              SizedBox(width: 32, height: 32, child: _Menu(d)),
            ]),
            const Spacer(),
            _Texts(d, mark: false),
          ]),
        ),
      ),
    );
  }
}

class RdpTile extends StatelessWidget {
  final RdpDevice d;
  final bool mark;
  const RdpTile(this.d, {super.key, this.mark = true});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Material(
      color: g.tile,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => connectRdp(d),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
            child: Row(children: [
              Icon(Icons.desktop_windows_rounded, size: 24, color: g.accent),
              const SizedBox(width: 14),
              Expanded(child: _Texts(d, mark: mark)),
              _Menu(d),
            ]),
          ),
        ),
      ),
    );
  }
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
