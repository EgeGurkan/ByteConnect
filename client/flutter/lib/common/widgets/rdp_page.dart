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
import '../../models/rdp_keys.dart';
import '../../models/rdp_model.dart';
import '../../utils/android_documents.dart';
import 'glass.dart';
import 'rdp_view.dart';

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
    [int chosen = 0]) {
  if (chosen > 0) {
    // Everything stays as big on this screen as it would be without the choice.
    final scale = window.height > 0 ? chosen / window.height : 1.0;
    return (
      width: chosen * 16 ~/ 9,
      height: chosen,
      scale: ((scale * 4).round() * 25).clamp(100, 300)
    );
  }
  const longest = 2560.0;
  final real = window * ratio;
  final f = real.longestSide > longest ? longest / real.longestSide : 1.0;
  return (
    width: (real.width * f).round(),
    height: (real.height * f).round(),
    scale: ((ratio * f * 4).round() * 25).clamp(100, 300)
  );
}

/// A session with a computer over RDP, on the whole screen of a phone or in a window of its own.
class RdpPage extends StatefulWidget {
  final RdpDevice device;
  final String password;

  /// Leaves the page, or closes the window.
  final VoidCallback onClose;
  final VoidCallback? onFullscreen;
  const RdpPage(
      {super.key,
      required this.device,
      required this.password,
      required this.onClose,
      this.onFullscreen});

  @override
  State<RdpPage> createState() => _RdpPageState();
}

class _RdpPageState extends State<RdpPage> with WidgetsBindingObserver {
  late final _s = RdpSession(widget.device, widget.password);
  final _focus = FocusNode();
  final _typing = FocusNode();
  final _typed = TextEditingController();
  final _last = ValueNotifier<(int, int)>((0, 0));
  final _awake = UniqueKey();

  /// The keyboard on the screen deletes only what is there.
  static final _before = '1' * 200;
  String _was = _before;
  bool _keyboard = false;

  /// Ctrl, Alt and the like from the bar above the keyboard, until the next key.
  final _held = <int>{};

  Size _window = Size.zero;
  Timer? _resizing;
  Timer? _looking;
  String? _clipboard;
  Directory? _files;
  bool _asking = false;
  RdpState? _shown;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _s
      ..addListener(_onChange)
      ..onText = _onText
      ..onFiles = _onFiles
      ..onFilesFailed = ((_) => showToast(translate('rdp-files-not-possible')));
    WakelockManager.enable(_awake);
    if (isAndroid) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      _android('session_keys', true);
      _android('enable_soft_keyboard', false);
      _android('session_keep_alive', true);
    }
    // Windows says nothing when somebody copies.
    if (isDesktop && widget.device.text) {
      _looking = Timer.periodic(const Duration(seconds: 1), (_) {
        if (_focus.hasFocus) _offer();
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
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
    _s
      ..removeListener(_onChange)
      ..grab(false)
      ..dispose();
    if (isAndroid) {
      _android('session_keys', false);
      _android('enable_soft_keyboard', true);
      _android('session_keep_alive', false);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
          overlays: SystemUiOverlay.values);
      if (ScreenTurn.locked.value != null) unawaited(ScreenTurn.lock(null));
    }
    WakelockManager.disable(_awake);
    unawaited(_clean());
    _focus.dispose();
    _typing.dispose();
    _typed.dispose();
    _last.dispose();
    super.dispose();
  }

  Future<void> _clean() async {
    try {
      await _files?.delete(recursive: true);
    } catch (_) {}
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
    if (!_measured && !widget.device.plain) {
      _measured = true;
      final delay = await rdpDelay(widget.device.host);
      if (!mounted) return;
      if (delay != null && delay >= 120) {
        _s.plain = true;
        showToast(translate('slow-link-tip'),
            timeout: const Duration(seconds: 6));
      }
    }
    final ratio = MediaQuery.of(context).devicePixelRatio;
    if (_window.isEmpty) _window = MediaQuery.of(context).size;
    final r = rdpScreen(_window, ratio, widget.device.screen);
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
      final r = rdpScreen(size, MediaQuery.of(context).devicePixelRatio);
      _s.resize(r.width, r.height, r.scale);
    });
  }

  void _onChange() {
    if (!mounted) return;
    setState(() {});
    if (_shown == _s.state) return;
    _shown = _s.state;
    if (_s.state == RdpState.question) unawaited(_askCertificate());
    if (_s.state == RdpState.connected) {
      if (!_keyboard) _focus.requestFocus();
      _s.grab(_focus.hasFocus);
      _offer();
    }
  }

  /// Windows signs its certificate itself, so nobody else can say whether it is the right one.
  Future<void> _askCertificate() async {
    if (_asking) return;
    _asking = true;
    final print = _s.certificate;
    final short = [
      for (var i = 0; i + 4 <= 32 && i + 4 <= print.length; i += 4)
        print.substring(i, i + 4).toUpperCase()
    ].join(' ');
    final changed = _s.certificateChanged;
    final yes = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text(translate(
            changed ? 'rdp-certificate-changed' : 'rdp-certificate')),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(translate(changed
                    ? 'rdp-certificate-changed-tip'
                    : 'rdp-certificate-tip')),
                const SizedBox(height: 12),
                SelectableText('${widget.device.host}\n$short',
                    style: const TextStyle(fontFamily: 'monospace')),
              ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(translate('Cancel'))),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(translate('Connect'))),
        ],
      ),
    );
    _asking = false;
    if (!mounted) return;
    if (yes != true) return widget.onClose();
    widget.device.trusted = print;
    await rdpDevices.trust(widget.device.key, print);
    _open();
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
    final root = _files ??= isAndroid
        ? Directory('${await AndroidDocuments.workspace()}/.rdp')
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
    _android('enable_soft_keyboard', true);
    _resetTyped();
    setState(() => _keyboard = true);
    Timer(const Duration(milliseconds: 120), () {
      if (mounted) _typing.requestFocus();
    });
  }

  void _closeKeyboard() {
    _dropHeld();
    _android('enable_soft_keyboard', false);
    setState(() => _keyboard = false);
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

  /// The strip and the buttons beside the picture work at the place that was touched last.
  List<Object> get _there => ['m', _last.value.$1, _last.value.$2];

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

  void _scroll(int notches) => _s.input([
        _there,
        ['w', (notches * 120).clamp(-240, 240), true]
      ]);

  List<(IconData, String, VoidCallback)> get _actions => [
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
            if (isAndroid)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                child: ScreenTurnButtons(
                  turnLabel: translate('screen-turn'),
                  lockLabel: translate('screen-turn-lock'),
                  unlockLabel: translate('screen-turn-unlock'),
                  onRefused: () => showToast(translate('screen-turn-tip')),
                ),
              ),
            for (final (icon, label, onTap) in _actions)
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
        padding: const EdgeInsets.all(22),
        constraints: const BoxConstraints(maxWidth: 420),
        decoration: BoxDecoration(
            color: g.solid,
            borderRadius: BorderRadius.circular(kGlassRadius),
            border: Border.all(color: g.hairline)),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (!closed) ...[
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
          ],
          Text(widget.device.title,
              style: TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w600, color: g.text)),
          const SizedBox(height: 8),
          Text(
              translate(closed
                  ? why
                  : _s.state == RdpState.again
                      ? 'rdp-again'
                      : 'Connecting...'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, height: 1.4, color: g.textDim)),
          if (closed && _s.detail.isNotEmpty && why == 'rdp-failed') ...[
            const SizedBox(height: 8),
            SelectableText(_s.detail,
                style: TextStyle(fontSize: 12, color: g.textDim)),
          ],
          const SizedBox(height: 16),
          Wrap(spacing: 10, children: [
            OutlinedButton(
                onPressed: widget.onClose, child: Text(translate('Close'))),
            if (closed)
              ElevatedButton(
                  onPressed: _open, child: Text(translate('Reconnect'))),
          ]),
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
          RdpView(session: _s, focus: _focus, last: _last),
          if (!open && _s.state != RdpState.question) _message(g),
          if (open && isDesktop) _bar(),
          if (open && !isDesktop && !_keyboard)
            SessionButtons(
              onKeyboard: _openKeyboard,
              onMenu: _menu,
              onScroll: _scroll,
              onMouse: _mouse,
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
        if (_keyboard) {
          _closeKeyboard();
        } else if (open) {
          _menu();
        } else {
          widget.onClose();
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
