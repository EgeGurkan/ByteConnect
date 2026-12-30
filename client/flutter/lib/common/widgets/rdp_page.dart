import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../mobile/widgets/screen_turn.dart';
import '../../mobile/widgets/session_buttons.dart';
import '../../mobile/widgets/session_files.dart' show safeFileName;
import '../../models/input_model.dart';
import '../../models/live_sessions.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../models/rdp_keys.dart';
import '../../models/rdp_model.dart';
import '../../utils/android_documents.dart';
import '../../utils/tv.dart';
import 'glass.dart';
import 'link_speed_badge.dart';
import 'rdp_view.dart';
import 'toolbar.dart' show mayUseMicrophone;

/// What to tell the user when a session did not work.
String rdpWhy(String why) => const {
      'wrong-password',
      'denied',
      'unreachable',
      'no-address',
      'bad-address',
      'no-user',
      'not-supported',
      'missing',
      'lost',
      'ended',
    }.contains(why)
        ? 'rdp-$why'
        : 'rdp-failed';

/// The size to ask for: every point of the screen, as long as that stays quick, and how much bigger the
/// remote computer has to draw so that it is readable.
({int width, int height, int scale}) rdpScreen(Size window, double ratio,
    [int chosen = 0, int scale = 0]) {
  if (chosen > 0) {
    // More points are more room, as on a monitor of that size.
    return (
      width: rdpWidth(chosen),
      height: chosen,
      scale: scale > 0
          ? scale
          : chosen <= 1200
              ? 100
              : chosen <= 1600
                  ? 125
                  : 150
    );
  }
  const longest = 2560.0;
  final real = window * ratio;
  final f = real.longestSide > longest ? longest / real.longestSide : 1.0;
  // Android draws for fingers. A Windows desktop needs more room than that.
  final size = ratio * f * (isAndroid ? 0.8 : 1);
  return (
    width: (real.width * f).round(),
    height: (real.height * f).round(),
    scale: scale > 0 ? scale : ((size * 4).round() * 25).clamp(100, 300)
  );
}

/// Laptops often have 16:10, monitors 16:9.
int rdpWidth(int height) => const {1200, 1600}.contains(height)
    ? height * 16 ~/ 10
    : height * 16 ~/ 9;

List<(int, String)> rdpScaleChoices() => [
      for (final v in RdpDevice.scales)
        (v, v == 0 ? translate('Auto') : '%$v')
    ];

/// 0 is the size of the window.
List<(int, String)> rdpScreenChoices() => [
      for (final h in RdpDevice.screens)
        (
          h,
          h == 0
              ? translate('rdp-screen-auto')
              : '${rdpWidth(h)}x$h'
        )
    ];

String rdpSoundOf(RdpDevice d, bool out) => out ? d.speaker : d.microphone;

void setRdpSound(RdpDevice d, bool out, String v) =>
    out ? d.speaker = v : d.microphone = v;

List<(String, String)> rdpSoundChoices(bool out) => [
      for (final v in RdpDevice.places)
        (v, translate(out ? 'rdp-speaker-$v' : 'mic-$v'))
    ];

/// On a phone the way back to the menu comes first.
List<(IconData, String, VoidCallback)> rdpMenu(
        LiveSession? live, List<(IconData, String, VoidCallback)> actions) =>
    [
      if (live != null)
        (Icons.cast_connected_rounded, 'active-title', liveSessions.toMenu),
      ...actions
    ];

/// A session with a computer over RDP, on the whole screen of a phone or in a window of its own.
class RdpPage extends StatefulWidget {
  final RdpDevice device;
  final String password;

  /// Leaves the page, or closes the window.
  final VoidCallback onClose;
  final VoidCallback? onFullscreen;

  /// On a phone the session was there before the page, and may go on without it.
  final LiveSession? live;
  const RdpPage(
      {super.key,
      required this.device,
      required this.password,
      required this.onClose,
      this.onFullscreen,
      this.live});

  @override
  State<RdpPage> createState() => _RdpPageState();
}

class _RdpPageState extends State<RdpPage> with WidgetsBindingObserver {
  late final _s =
      widget.live?.rdp ?? RdpSession(widget.device, widget.password);
  final _focus = FocusNode();
  final _typing = FocusNode();
  final _typed = TextEditingController();
  final _last = ValueNotifier<(int, int)?>(null);

  /// The keyboard on the screen deletes only what is there.
  static final _before = '1' * 200;
  String _was = _before;
  bool _keyboard = false;
  bool _imeSeen = false;
  bool _touchMode = true;

  /// Ctrl, Alt and the like from the bar above the keyboard, until the next key.
  final _held = <int>{};

  Size _window = Size.zero;
  Timer? _resizing;
  Timer? _looking;
  String? _clipboard;
  RdpState? _shown;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    try {
      final saved = bind.mainGetLocalOption(key: 'rdp-touch-mode');
      if (saved == 'N') _touchMode = false;
    } catch (_) {}
    final live = widget.live;
    final fresh = live == null || !live.started;
    if (live != null) {
      liveSessions.pageOpened(live);
      live.started = true;
    }
    _s
      ..addListener(_onChange)
      ..onText = _onText
      ..onFiles = _onFiles
      ..onFilesFailed = ((_) => showToast(translate('rdp-files-not-possible')));
    WakelockManager.enable(_s.awakeHere);
    if (isAndroid) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      _android('session_keys', true);
      _android('enable_soft_keyboard', false);
      FFI.keepSessionAlive(_s, true);
    }
    // Windows says nothing when somebody copies.
    if (isDesktop && widget.device.text) {
      _looking = Timer.periodic(const Duration(seconds: 1), (_) {
        if (_focus.hasFocus) _offer();
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (fresh) {
        _open();
      } else {
        _measured = true;
        _onChange();
      }
    });
  }

  void _android(String what, bool on) {
    gFFI.invokeMethod(what, on).catchError((e) {
      debugPrint('$what: $e');
      return false;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _resizing?.cancel();
    _looking?.cancel();
    final live = widget.live;
    _s
      ..removeListener(_onChange)
      ..onText = null
      ..onFiles = null
      ..onFilesFailed = null
      ..release()
      ..grab(false);
    if (isAndroid) {
      // Another session may have taken the screen already.
      if (liveSessions.shown == null) {
        _android('session_keys', false);
        _android('enable_soft_keyboard', true);
      }
      if (live == null || live.closing) FFI.keepSessionAlive(_s, false);
    }
    if (live == null) {
      _s.dispose();
    } else {
      // It ends the session, unless the user only went back to the menu.
      unawaited(liveSessions.pageGone(live));
    }
    // Behind the menu the session still keeps both sides awake.
    if (live == null || live.closing) WakelockManager.disable(_s.awakeHere);
    _focus.dispose();
    _typing.dispose();
    _typed.dispose();
    _last.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Android shows the clipboard only to the app in front.
      Timer(const Duration(milliseconds: 300), _offer);
    } else {
      _s.release();
    }
  }

  @override
  void didChangeMetrics() {
    if (!_keyboard || !mounted) return;
    final bottom = View.of(context).viewInsets.bottom;
    if (bottom > 0) {
      _imeSeen = true;
    } else if (_imeSeen) {
      _closeKeyboard();
    }
  }

  bool _measured = false;

  /// Android hides its bars first. A session that starts before that has to change its size at once, and
  /// a computer that cannot do that makes a new connection of it.
  Future<void> _settle() async {
    for (var i = 0; i < 8; i++) {
      final was = _window;
      await Future.delayed(const Duration(milliseconds: 150));
      if (!mounted || (i > 0 && was == _window)) return;
    }
  }

  Future<void> _open() async {
    if (!mounted) return;
    if (!_measured) await _settle();
    if (!mounted) return;
    if (!_measured) {
      _measured = true;
      final delay = await rdpDelay(widget.device.host);
      if (!mounted) return;
      _s.updateDelay(delay);
      if (!widget.device.plain && delay != null && delay >= 120) {
        _s.plain = true;
        showToast(translate('slow-link-tip'),
            timeout: const Duration(seconds: 6));
      }
    }
    await _prepareSound();
    if (!mounted) return;
    final ratio = MediaQuery.of(context).devicePixelRatio;
    if (_window.isEmpty) _window = MediaQuery.of(context).size;
    final r = _size(ratio);
    _s.open(width: r.width, height: r.height, scale: r.scale);
  }

  void _onSize(Size size) {
    // The keyboard on the screen takes room for a moment only.
    if (!mounted || size == _window || size.isEmpty || _keyboard) return;
    _window = size;
    if (widget.device.screen > 0) return;
    _resizing?.cancel();
    _resizing = Timer(const Duration(milliseconds: 500), () {
      if (!mounted) return;
      final r = _size();
      _s.resize(r.width, r.height, r.scale);
    });
  }

  void _onChange() {
    if (!mounted) return;
    setState(() {});
    if (_shown == _s.state) return;
    _shown = _s.state;
    if (_s.state == RdpState.connected) {
      if (!_keyboard) _focus.requestFocus();
      _s.grab(_focus.hasFocus);
      _offer();
    }
  }

  // ---- what can be chosen while it runs ----
  // The sound only for this session: the next one starts again with what was saved for the computer.

  Future<void> _prepareSound() async {
    if (!isAndroid) return;
    final d = widget.device;
    await gFFI.invokeMethod('rdp_sound').catchError((_) => false);
    if (d.microphone == 'here' && !await mayUseMicrophone()) {
      d.microphone = 'off';
    }
  }

  Future<void> _choose<T>(String title, T now, List<(T, String)> all,
      Future<void> Function(T) set) async {
    final v = await showDialog<(T,)>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(translate(title)),
        children: [
          for (final (value, label) in all)
            RadioListTile<T>(
                value: value,
                groupValue: now,
                title: Text(label),
                onChanged: (_) => Navigator.pop(context, (value,)),
                toggleable: true),
        ],
      ),
    );
    if (!mounted) return;
    if (!_keyboard) _focus.requestFocus();
    if (v != null && v.$1 != now) await set(v.$1);
  }

  void _chooseScreen() => _choose(
          'Resolution', widget.device.screen, rdpScreenChoices(), (v) async {
        widget.device.screen = v;
        unawaited(rdpDevices.change(widget.device.key, (d) => d.screen = v));
        final r = _size();
        _s.choose(r.width, r.height, r.scale);
      });

  ({int width, int height, int scale}) _size([double? ratio]) => rdpScreen(
      _window,
      ratio ?? MediaQuery.of(context).devicePixelRatio,
      widget.device.screen,
      widget.device.scale);

  void _chooseScale() => _choose(
          'rdp-scale', widget.device.scale, rdpScaleChoices(), (v) async {
        widget.device.scale = v;
        unawaited(rdpDevices.change(widget.device.key, (d) => d.scale = v));
        final r = _size();
        _s.rescale(r.width, r.height, r.scale);
      });

  void _chooseSound(bool out) {
    final d = widget.device;
    _choose(out ? 'rdp-speaker' : 'rdp-microphone', rdpSoundOf(d, out),
        rdpSoundChoices(out), (v) async {
      if (!out && v == 'here' && !await mayUseMicrophone()) return;
      setRdpSound(d, out, v);
      if (mounted) _s.reconnect();
    });
  }

  // ---- clipboard ----

  Future<void> _offer() async {
    if (!mounted || !widget.device.text || !_s.isOpen) return;
    try {
      final t = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      if (t == null || t.isEmpty || t == _clipboard || !mounted) return;
      if (_s.putText(t)) _clipboard = t;
    } catch (_) {
      // Another program holds the clipboard in this moment.
    }
  }

  void _onText(String text) {
    _clipboard = text;
    Clipboard.setData(ClipboardData(text: text));
  }

  Future<Directory> _room(String name) async {
    final root = _s.copies ??= isAndroid
        ? Directory(
            '${await AndroidDocuments.workspace()}/.rdp-${widget.device.key}')
        : await Directory.systemTemp.createTemp('byteconnect-rdp-');
    return Directory(
            '${root.path}/$name/${DateTime.now().millisecondsSinceEpoch}')
        .create(recursive: true);
  }

  void _put(List<String> paths) {
    if (paths.isEmpty || !mounted) return;
    showToast(
        translate(
            _s.putFiles(paths) ? 'rdp-files-ready' : 'rdp-files-not-possible'),
        timeout: const Duration(seconds: 5));
    _focus.requestFocus();
  }

  /// On a TV the key to go back is the only way out. Some mice have it too, so it asks first.
  void _askToClose() {
    gFFI.dialogManager.show((setState, close, context) {
      void leave() {
        close();
        if (mounted) widget.onClose();
      }

      return CustomAlertDialog(
        title: Text(translate('Close')),
        content: Text(translate('Are you sure to close the connection?')),
        actions: [
          dialogButton('Cancel', onPressed: close, isOutline: true),
          dialogButton('OK', onPressed: leave),
        ],
        onSubmit: leave,
        onCancel: close,
      );
    });
  }

  Future<void> _send() async {
    try {
      final paths = <String>[];
      if (isAndroid) {
        final list = await gFFI.invokeMethodWithResult<List<dynamic>>(
            AndroidChannel.kPickImportFiles);
        final dir = await _room('out');
        for (final f in list ?? const []) {
          if (f is! Map || f['uri'] is! String) continue;
          // Two files of the same name stay apart.
          final at = await Directory('${dir.path}/${paths.length}').create();
          final path = '${at.path}/${safeFileName(f['name'] as String? ?? '')}';
          await gFFI.invokeMethod(AndroidChannel.kImportFile,
              {'uri': f['uri'], 'path': path, 'overwrite': true});
          paths.add(path);
        }
      } else {
        final r = await FilePicker.platform.pickFiles(allowMultiple: true);
        paths.addAll(r?.paths.nonNulls ?? const []);
      }
      _put(paths);
    } catch (e) {
      showToast('${translate('files-not-sent')}: $e');
    }
  }

  Future<void> _fetch() async {
    try {
      final dir = isAndroid
          ? (await _room('in')).path
          : (await getDownloadsDirectory())?.path ?? '';
      if (dir.isEmpty || !_s.fetchFiles(dir)) {
        showToast(translate('rdp-files-not-possible'));
      }
    } catch (e) {
      showToast('$e');
    }
  }

  Future<void> _onFiles(List<String> paths) async {
    if (!isAndroid) return showToast(translate('rdp-files-saved'));
    // Android lets the user say where they go.
    try {
      final r = await gFFI.invokeMethodWithResult<Map<dynamic, dynamic>>(
          AndroidChannel.kExportFiles, {'paths': paths});
      if (r != null) {
        showToast(translate(
            r['failed'] == 0 ? 'rdp-files-saved-here' : 'rdp-files-not-possible'));
      }
    } catch (e) {
      showToast('$e');
    }
  }

  // ---- keyboard on the screen ----

  void _resetTyped() {
    _was = _before;
    _typed.value = TextEditingValue(
        text: _before,
        selection: TextSelection.collapsed(offset: _before.length));
  }

  void _openKeyboard() {
    _imeSeen = false;
    _android('enable_soft_keyboard', true);
    _resetTyped();
    setState(() => _keyboard = true);
    Timer(const Duration(milliseconds: 120), () {
      if (!mounted || !_keyboard) return;
      _typing.requestFocus();
      SystemChannels.textInput.invokeMethod('TextInput.show');
    });
  }

  void _closeKeyboard() {
    _imeSeen = false;
    _dropHeld();
    _typing.unfocus();
    SystemChannels.textInput.invokeMethod('TextInput.hide');
    _android('enable_soft_keyboard', false);
    if (_keyboard) setState(() => _keyboard = false);
    _focus.requestFocus();
  }

  void _onTyped(String now) {
    final events = rdpTyped(_was, now);
    _was = now;
    if (_held.isEmpty) {
      _s.input(events);
    } else {
      // Ctrl+C needs the key and not the letter.
      _s.input([
        for (final e in events)
          if (e[0] == 'u')
            for (final c in (e[1] as String).split('')) ...rdpPress(c)
          else
            e
      ]);
      _dropHeld();
    }
    if (now.length < 20 || now.length > 2000) _resetTyped();
  }

  void _hold(int code) {
    final on = !_held.contains(code);
    setState(() => on ? _held.add(code) : _held.remove(code));
    _s.input([
      ['k', code, on]
    ]);
  }

  void _dropHeld() {
    if (_held.isEmpty) return;
    _s.input([
      for (final c in _held) ['k', c, false]
    ]);
    setState(_held.clear);
  }

  void _tap(List<int> codes) {
    _s.input([
      for (final c in codes) ['k', c, true],
      for (final c in codes.reversed) ['k', c, false]
    ]);
    _dropHeld();
  }

  Widget _keyBar(Glass g) {
    Widget key(String label, VoidCallback onTap, {bool on = false}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 5),
          child: Material(
            color: on ? g.accent : g.control,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              canRequestFocus: false,
              onTap: onTap,
              child: Container(
                constraints: const BoxConstraints(minWidth: 42),
                height: 36,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 9),
                child: Text(label,
                    style: TextStyle(
                        fontSize: 13, color: on ? Colors.white : g.text)),
              ),
            ),
          ),
        );
    return Material(
      color: g.solid,
      child: Row(children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              key('Esc', () => _tap([rdpEsc])),
              key('Tab', () => _tap([rdpTab])),
              for (final (label, code) in const [
                ('Ctrl', rdpCtrl),
                ('Alt', rdpAlt),
                ('Shift', rdpShift)
              ])
                key(label, () => _hold(code), on: _held.contains(code)),
              for (final (label, code) in const [
                ('Win', rdpWin),
                ('Del', rdpDelete),
                ('←', 0xe04b),
                ('↑', 0xe048),
                ('↓', 0xe050),
                ('→', 0xe04d),
                ('Home', 0xe047),
                ('End', 0xe04f)
              ])
                key(label, () => _tap([code])),
              for (var i = 0; i < 12; i++)
                key('F${i + 1}',
                    () => _tap([i < 10 ? 0x3b + i : 0x57 + i - 10])),
            ]),
          ),
        ),
        IconButton(
            onPressed: _closeKeyboard,
            tooltip: translate('Close'),
            icon: Icon(Icons.keyboard_hide_rounded, color: g.text)),
      ]),
    );
  }

  // ---- menu ----

  void _toggleTouchMode() {
    final next = !_touchMode;
    setState(() => _touchMode = next);
    try {
      bind.mainSetLocalOption(key: 'rdp-touch-mode', value: next ? 'Y' : 'N');
    } catch (_) {}
    showToast(translate(next ? 'Touch mode' : 'Mouse mode'),
        timeout: const Duration(seconds: 2));
  }

  (int, int) _spot() {
    final p = _last.value;
    if (p != null) return p;
    final img = _s.picture.value;
    if (img == null) return (0, 0);
    final center = (img.width ~/ 2, img.height ~/ 2);
    _last.value = center;
    return center;
  }

  /// The strip and the buttons beside the picture work at the current cursor (or screen center before first touch).
  List<Object> get _there {
    final p = _spot();
    return ['m', p.$1, p.$2];
  }

  void _mouse(MouseButtons b, bool down) {
    final n = switch (b) {
      MouseButtons.left => 0,
      MouseButtons.right => 2,
      _ => 1
    };
    _s.input([
      _there,
      ['b', n, down]
    ]);
  }

  void _scroll(int notches) {
    if (notches == 0) return;
    final step = notches > 0 ? 120 : -120;
    _s.input([
      _there,
      for (var i = 0; i < notches.abs(); i++) ['w', step, true],
    ]);
  }

  List<(IconData, String, VoidCallback)> get _actions => [
        if (!isDesktop)
          (
            _touchMode ? Icons.near_me_rounded : Icons.touch_app_rounded,
            _touchMode ? 'Mouse mode' : 'Touch mode',
            _toggleTouchMode
          ),
        if (widget.onFullscreen != null)
          (Icons.fullscreen_rounded, 'Fullscreen', widget.onFullscreen!),
        if (widget.device.files)
          (Icons.upload_file_rounded, 'Send file', () => unawaited(_send())),
        if (_s.filesThere > 0)
          (Icons.download_rounded, 'rdp-fetch-files', () => unawaited(_fetch())),
        (
          Icons.keyboard_command_key_rounded,
          'rdp-ctrl-alt-del',
          () => _tap([rdpCtrl, rdpAlt, rdpDelete])
        ),
        (Icons.grid_view_rounded, 'rdp-start-menu', () => _tap([rdpWin])),
        (Icons.aspect_ratio_rounded, 'Resolution', _chooseScreen),
        (Icons.format_size_rounded, 'rdp-scale', _chooseScale),
        (
          Icons.volume_up_rounded,
          'rdp-speaker',
          () => _chooseSound(true)
        ),
        (
          Icons.mic_rounded,
          'rdp-microphone',
          () => _chooseSound(false)
        ),
        (Icons.link_off_rounded, 'Disconnect', widget.onClose),
      ];

  Future<void> _menu() async {
    final g = Glass.of(context);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: g.solid,
      constraints: const BoxConstraints(maxWidth: 480),
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
              child: Row(children: [
                Expanded(
                  child: Text(
                    widget.device.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: g.text,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                RdpLinkBadge(
                  _s,
                  onLightSurface: Theme.of(sheet).brightness == Brightness.light,
                ),
              ]),
            ),
            if (isAndroid)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: ScreenTurnButtons(
                  turnLabel: translate('screen-turn'),
                  lockLabel: translate('screen-turn-lock'),
                  unlockLabel: translate('screen-turn-unlock'),
                  onRefused: () => showToast(translate('screen-turn-tip')),
                ),
              ),
            for (final (icon, label, onTap)
                in rdpMenu(widget.live, _actions))
              ListTile(
                leading: Icon(icon, color: g.text),
                title: Text(translate(label), style: TextStyle(color: g.text)),
                onTap: () {
                  Navigator.pop(sheet);
                  onTap();
                },
              ),
          ]),
        ),
      ),
    );
    if (mounted && !_keyboard) _focus.requestFocus();
  }

  Widget _message(Glass g) {
    final closed = _s.state == RdpState.closed;
    final why = rdpWhy(_s.why);
    return Center(
      child: Container(
        margin: const EdgeInsets.all(24),
        padding: const EdgeInsets.fromLTRB(26, 22, 22, 18),
        constraints: BoxConstraints(minWidth: 290, maxWidth: closed ? 400 : 290),
        decoration: BoxDecoration(
            color: g.solid,
            borderRadius: BorderRadius.circular(kGlassRadius),
            border: Border.all(color: g.hairline)),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            if (!closed) ...[
              const SizedBox(
                  width: 32, height: 32, child: CircularProgressIndicator()),
              const SizedBox(width: 22),
            ],
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.device.title,
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: g.text)),
                    const SizedBox(height: 4),
                    Text(
                        translate(closed
                            ? why
                            : _s.applying
                                ? 'rdp-applying'
                                : _s.state == RdpState.again
                                    ? 'rdp-again'
                                    : 'Connecting...'),
                        style: TextStyle(
                            fontSize: 14, height: 1.4, color: g.textDim)),
                    if (closed &&
                        _s.detail.isNotEmpty &&
                        why == 'rdp-failed') ...[
                      const SizedBox(height: 8),
                      SelectableText(_s.detail,
                          style: TextStyle(fontSize: 12, color: g.textDim)),
                    ],
                  ]),
            ),
          ]),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(spacing: 10, children: [
              OutlinedButton(
                  onPressed: widget.onClose, child: Text(translate('Close'))),
              if (closed)
                ElevatedButton(
                    onPressed: _open, child: Text(translate('Reconnect'))),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _progress(Glass g) => Positioned(
        top: 12,
        left: 0,
        right: 0,
        child: Center(
          child: Material(
            color: g.solid,
            borderRadius: BorderRadius.circular(14),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(
                    '${translate('rdp-fetching')} %${(_s.progress! * 100).floor()}',
                    style: TextStyle(fontSize: 13, color: g.text)),
                IconButton(
                    onPressed: _s.stopFiles,
                    icon: Icon(Icons.close_rounded, size: 18, color: g.text)),
              ]),
            ),
          ),
        ),
      );

  /// On a computer the buttons wait at the top edge. Not in the middle: other programs keep something of
  /// their own there, above every window, and then nobody gets out of the full screen.
  Widget _bar() => Align(
        alignment: const Alignment(0.35, -1),
        child: Opacity(
          opacity: 0.75,
          child: Material(
            color: Colors.black,
            borderRadius:
                const BorderRadius.vertical(bottom: Radius.circular(12)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.only(left: 4, right: 2),
                child: RdpLinkBadge(_s, compact: true),
              ),
              for (final (icon, label, onTap) in _actions)
                Tooltip(
                  message: translate(label),
                  child: InkWell(
                    canRequestFocus: false,
                    onTap: onTap,
                    child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 5),
                        child: Icon(icon, size: 16, color: Colors.white)),
                  ),
                ),
            ]),
          ),
        ),
      );

  Widget _body(Glass g, bool open) => LayoutBuilder(builder: (context, box) {
        WidgetsBinding.instance
            .addPostFrameCallback((_) => _onSize(box.biggest));
        return Stack(fit: StackFit.expand, children: [
          RdpView(
            session: _s,
            focus: _focus,
            last: _last,
            touchMode: _touchMode,
            keepKeyboardFocus: _keyboard,
          ),
          if (!open) _message(g),
          if (open && isDesktop) _bar(),
          if (open && !isDesktop && !_keyboard)
            Positioned(
              top: 8,
              right: 10,
              child: SafeArea(
                child: IgnorePointer(
                  child: RdpLinkBadge(
                    _s,
                    compact: MediaQuery.of(context).size.width < 600,
                    floating: true,
                  ),
                ),
              ),
            ),
          if (open && !isDesktop && !_keyboard)
            SessionButtons(
              onKeyboard: _openKeyboard,
              onMenu: _menu,
              onScroll: _scroll,
              onMouse: _mouse,
              touchMode: _touchMode,
              onToggleTouchMode: _toggleTouchMode,
            ),
          if (_s.progress != null) _progress(g),
          if (_keyboard)
            Positioned(
              left: 0,
              top: 0,
              width: 1,
              height: 1,
              child: Opacity(
                opacity: 0,
                child: TextField(
                  focusNode: _typing,
                  controller: _typed,
                  autocorrect: false,
                  enableSuggestions: false,
                  maxLines: null,
                  keyboardType: TextInputType.multiline,
                  onTapOutside: (_) {},
                  onChanged: _onTyped,
                ),
              ),
            ),
        ]);
      });

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final open = _s.state == RdpState.connected;
    var body = _body(g, open);
    if (isDesktop && widget.device.files) {
      body = DropTarget(
        onDragDone: (d) => _put([
          for (final f in d.files)
            if (FileSystemEntity.isFileSync(f.path)) f.path
        ]),
        child: body,
      );
    }
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (did, _) {
        if (did) return;
        // A swipe from the edge happens while working, so it does nothing in a session.
        if (_keyboard) {
          _closeKeyboard();
        } else if (!open) {
          widget.onClose();
        } else if (isTv) {
          _askToClose();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Column(children: [
          Expanded(child: body),
          if (_keyboard) _keyBar(g),
        ]),
      ),
    );
  }
}
