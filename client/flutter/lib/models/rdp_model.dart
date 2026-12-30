// Remote Desktop (RDP): computers that do not have Byte Connect. The engine is in the `rdp` folder.

import 'dart:async';
import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:ffi' as native show Size;
import 'dart:io';
import 'dart:math' show min;
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'platform_model.dart';

typedef _KnockC = Void Function(Int32);
typedef _CallC = Pointer<Utf8> Function(
    Pointer<Utf8>, Pointer<NativeFunction<_KnockC>>);
typedef _FreeC = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);
typedef _PictureC = native.Size Function(Int32, Pointer<Uint8>, native.Size);
typedef _PictureDart = int Function(int, Pointer<Uint8>, int);

/// The library with the sessions. It is loaded with the first one.
class RdpEngine {
  final _CallC _call;
  final _FreeDart _free;
  final _PictureDart picture;

  /// It lives as long as this part of the app: the engine calls it from another thread.
  late final _knock = NativeCallable<_KnockC>.listener(_onKnock)
    ..keepIsolateAlive = false;
  final _listeners = <int, VoidCallback>{};

  RdpEngine._(DynamicLibrary lib)
      : _call = lib.lookupFunction<_CallC, _CallC>('byterdp_call'),
        _free = lib.lookupFunction<_FreeC, _FreeDart>('byterdp_free'),
        picture =
            lib.lookupFunction<_PictureC, _PictureDart>('byterdp_picture');

  static RdpEngine? _one;
  static bool _tried = false;

  static RdpEngine? get instance {
    if (!_tried) {
      _tried = true;
      try {
        // The Windows app looks for libraries only where it is told to.
        _one = RdpEngine._(DynamicLibrary.open(Platform.isWindows
            ? '${File(Platform.resolvedExecutable).parent.path}\\byterdp.dll'
            : 'libbyterdp.so'));
      } catch (e) {
        debugPrint('rdp: $e');
      }
    }
    return _one;
  }

  void _onKnock(int id) => _listeners[id]?.call();

  void listen(int id, VoidCallback? what) =>
      what == null ? _listeners.remove(id) : _listeners[id] = what;

  Map<String, dynamic> call(String op, [Map<String, dynamic> more = const {}]) {
    final text = jsonEncode({'op': op, ...more}).toNativeUtf8();
    try {
      final reply = _call(text, _knock.nativeFunction);
      try {
        return jsonDecode(reply.toDartString()) as Map<String, dynamic>;
      } finally {
        _free(reply);
      }
    } finally {
      malloc.free(text);
    }
  }
}

/// Passwords on this device. Windows and Android have a safe place for the key.
class RdpSecrets {
  static const _android = MethodChannel('mChannel');

  static Future<String> _turn(String op, String text) async {
    if (text.isEmpty) return '';
    try {
      if (Platform.isWindows) {
        return RdpEngine.instance?.call(op, {'text': text})['text']
                as String? ??
            '';
      }
      return await _android.invokeMethod<String>('rdp_$op', text) ?? '';
    } catch (e) {
      debugPrint('rdp $op: ${e.runtimeType}');
      return '';
    }
  }

  static Future<String> seal(String text) => _turn('seal', text);
  static Future<String> unseal(String text) => _turn('unseal', text);
}

/// A computer that the user saved, with what was chosen for it.
class RdpDevice {
  final String key;
  String name;
  String host;
  String user;

  /// Only this device can read it. Empty when the user wants to type it each time.
  String secret;
  bool text;
  bool files;

  /// Where the sound plays, and whose microphone is on: one of [places].
  String speaker;
  String microphone;

  /// As Windows numbers it. 0 is the one of this device.
  int layout;

  /// The height to ask for: 1080, 1440 or 2160. 0 is the one of the window.
  int screen;

  /// How big text and buttons are over there, in percent. 0 goes with the size.
  int scale;

  /// Without the picture behind the windows, also on a fast connection.
  bool plain;

  /// It does not go to sleep and does not lock its screen while a session is open.
  bool awake;

  /// When it was opened last, 0 when never.
  int used;

  /// Nowhere, on this device, on the remote computer.
  static const places = ['off', 'here', 'there'];

  static const screens = [0, 1080, 1200, 1440, 1600, 2160];
  static const scales = [0, 100, 125, 150, 175, 200];

  RdpDevice(
      {required this.key,
      this.name = '',
      this.host = '',
      this.user = '',
      this.secret = '',
      this.text = true,
      this.files = true,
      this.speaker = 'here',
      this.microphone = 'off',
      this.layout = 0,
      this.screen = 0,
      this.scale = 0,
      this.plain = false,
      this.awake = true,
      this.used = 0});

  static String newKey() =>
      DateTime.now().microsecondsSinceEpoch.toRadixString(36);

  static RdpDevice? fromJson(dynamic j) {
    if (j is! Map) return null;
    String text(String k) => j[k] is String ? j[k] as String : '';
    String place(String k, String or) => places.contains(j[k]) ? j[k] : or;
    if (text('key').isEmpty || text('host').isEmpty) return null;
    return RdpDevice(
        key: text('key'),
        name: text('name'),
        host: text('host'),
        user: text('user'),
        secret: text('secret'),
        text: j['text'] != false,
        files: j['files'] != false,
        speaker: place('speaker', 'here'),
        microphone: place('microphone', 'off'),
        layout: j['layout'] is int ? j['layout'] as int : 0,
        screen: screens.contains(j['screen']) ? j['screen'] as int : 0,
        scale: scales.contains(j['scale']) ? j['scale'] as int : 0,
        plain: j['plain'] == true,
        awake: j['awake'] != false,
        used: j['used'] is int ? j['used'] as int : 0);
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'name': name,
        'host': host,
        'user': user,
        'secret': secret,
        'text': text,
        'files': files,
        'speaker': speaker,
        'microphone': microphone,
        'layout': layout,
        'screen': screen,
        'scale': scale,
        'plain': plain,
        'awake': awake,
        'used': used,
      };

  String get title => name.isEmpty ? host : name;
}

List<RdpDevice> readRdpDevices(String text) {
  try {
    final all = jsonDecode(text);
    if (all is List) return all.map(RdpDevice.fromJson).nonNulls.toList();
  } catch (_) {}
  return [];
}

/// The saved computers. On Windows a session has a window of its own, which saves here too, so the list
/// is read again before every change.
class RdpDevices with ChangeNotifier {
  static const _option = 'rdp-devices';

  List<RdpDevice> get all =>
      readRdpDevices(bind.mainGetLocalOption(key: _option));

  RdpDevice? find(String key) =>
      all.where((d) => d.key == key).firstOrNull;

  Future<void> _write(List<RdpDevice> list) async {
    await bind.mainSetLocalOption(key: _option, value: jsonEncode(list));
    notifyListeners();
  }

  Future<void> save(RdpDevice d) async {
    final list = all;
    final at = list.indexWhere((x) => x.key == d.key);
    at < 0 ? list.add(d) : list[at] = d;
    await _write(list);
  }

  Future<void> remove(String key) => removeAll({key});

  Future<void> removeAll(Set<String> keys) =>
      _write(all.where((d) => !keys.contains(d.key)).toList());

  /// Nothing happens for a computer that the user did not save.
  Future<void> change(String key, void Function(RdpDevice) what) async {
    final d = find(key);
    if (d == null) return;
    what(d);
    await save(d);
  }

  Future<void> touch(String key) =>
      change(key, (d) => d.used = DateTime.now().millisecondsSinceEpoch);

  /// Opened before, the last one first.
  List<RdpDevice> get recent => all.where((d) => d.used > 0).toList()
    ..sort((a, b) => b.used.compareTo(a.used));
}

final rdpDevices = RdpDevices();

/// How the saved computers can be sorted. The first one is the order in which they were added.
const rdpSorts = ['Default', 'Name', 'rdp-address', 'Username'];

/// The ones that the user looks for, in the chosen order.
List<RdpDevice> shownRdp(List<RdpDevice> all, String search, String sort) {
  final s = search.trim().toLowerCase();
  final list = all
      .where((d) => '${d.name}\n${d.host}\n${d.user}'.toLowerCase().contains(s))
      .toList();
  final String Function(RdpDevice)? by = switch (sort) {
    'Name' => (d) => d.title,
    'rdp-address' => (d) => d.host,
    'Username' => (d) => d.user,
    _ => null,
  };
  if (by != null) {
    list.sort((a, b) => by(a).toLowerCase().compareTo(by(b).toLowerCase()));
  }
  return list;
}

/// How the remote computer wants the pointer to look.
class RdpPointer {
  final ui.Image? picture;
  final Offset hot;
  final bool hidden;
  const RdpPointer({this.picture, this.hot = Offset.zero, this.hidden = false});
}

/// Live upload/download speed and ping for an active RDP session.
class RdpLinkStats {
  final int? upBps;
  final int? downBps;
  final int? delayMs;
  final DateTime? updatedAt;
  const RdpLinkStats({this.upBps, this.downBps, this.delayMs, this.updatedAt});

  bool get hasAny => upBps != null || downBps != null || delayMs != null;
}

enum RdpState { connecting, connected, again, closed }

/// One session, from the first try to its end.
class RdpSession with ChangeNotifier {
  final RdpDevice device;
  String _password;
  int? _id;

  RdpState state = RdpState.connecting;

  /// Why it ended, and what exactly happened.
  String why = '';
  String detail = '';

  /// It connects again only because the user chose something else.
  bool applying = false;

  final picture = ValueNotifier<ui.Image?>(null);
  final pointer = ValueNotifier<RdpPointer>(const RdpPointer());
  final linkStats = ValueNotifier<RdpLinkStats>(const RdpLinkStats());

  /// Files that wait on the remote clipboard.
  int filesThere = 0;
  int filesSize = 0;
  double? progress;

  void Function(String text)? onText;
  void Function(List<String> paths)? onFiles;
  void Function(String why)? onFilesFailed;

  /// On a phone the user is somewhere else in the app. The session goes on without drawing.
  bool _away = false;
  set away(bool v) {
    if (_away == v) return;
    _away = v;
    if (!v) _draw();
  }

  /// Keeps the screen of this device on, from the first page of the session to its end.
  final awakeHere = UniqueKey();

  /// Copies of files that came or go. They stay as long as the session.
  Directory? copies;

  Pointer<Uint8> _buffer = nullptr;
  int _room = 0;
  bool _drawing = false;
  bool _gone = false;
  int _width = 0, _height = 0;

  RdpSession(this.device, this._password);

  RdpEngine? get _engine => RdpEngine.instance;

  Map<String, dynamic> _ask(String op, [Map<String, dynamic> more = const {}]) {
    final id = _id;
    if (id == null || _gone) return const {};
    return _engine?.call(op, {'id': id, ...more}) ?? const {};
  }

  /// What was asked for last, for the tries after a broken connection.
  ({int width, int height, int scale})? _wanted;
  DateTime? _since;

  /// The size that the remote computer knows. Asking for the same one again can cost a new connection.
  ({int width, int height, int scale})? _asked;

  DateTime _touched = DateTime.now();
  (int, int)? _spot;
  Timer? _guard;
  Timer? _statsTimer;
  int _statsWatchers = 0;
  int _statsTicks = 0;
  int? _prevTx;
  int? _prevRx;
  DateTime? _prevSampleAt;
  bool _probing = false;
  DateTime? _lastNetEvent;

  (int, int)? traffic() {
    final r = _ask('stats');
    final tx = r['tx'];
    final rx = r['rx'];
    if (tx is int && rx is int) return (tx, rx);
    return null;
  }

  void updateDelay(int? ms) {
    if (_gone || ms == null) return;
    final cur = linkStats.value;
    linkStats.value = RdpLinkStats(
      upBps: cur.upBps,
      downBps: cur.downBps,
      delayMs: ms,
      updatedAt: DateTime.now(),
    );
  }

  @visibleForTesting
  void updateTraffic({int? upBps, int? downBps, int? delayMs}) {
    if (_gone) return;
    final cur = linkStats.value;
    linkStats.value = RdpLinkStats(
      upBps: upBps ?? cur.upBps,
      downBps: downBps ?? cur.downBps,
      delayMs: delayMs ?? cur.delayMs,
      updatedAt: DateTime.now(),
    );
  }

  /// Starts 1-second speed and ping sampling while the user has the stats popup open.
  void startStatsWatch() {
    if (_gone) return;
    _statsWatchers++;
    if (_statsWatchers > 1 || _statsTimer != null) return;
    _statsTicks = 0;
    final first = traffic();
    if (first != null) {
      _prevTx = first.$1;
      _prevRx = first.$2;
      _prevSampleAt = DateTime.now();
    } else {
      _prevTx = _prevRx = null;
      _prevSampleAt = null;
    }
    _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) => _sampleStats());
    unawaited(_probeDelay());
  }

  /// Stops sampling as soon as the stats popup closes.
  void stopStatsWatch() {
    if (_statsWatchers > 0) _statsWatchers--;
    if (_statsWatchers == 0) {
      _statsTimer?.cancel();
      _statsTimer = null;
      _prevTx = _prevRx = null;
      _prevSampleAt = null;
    }
  }

  void _sampleStats() {
    if (_gone || !isOpen) return;
    final now = DateTime.now();
    final t = traffic();
    if (t != null) {
      final prevAt = _prevSampleAt;
      final prevTx = _prevTx;
      final prevRx = _prevRx;
      if (prevAt != null && prevTx != null && prevRx != null) {
        final ms = now.difference(prevAt).inMilliseconds;
        if (ms > 0) {
          final up = ((t.$1 - prevTx) * 1000 / ms).round();
          final down = ((t.$2 - prevRx) * 1000 / ms).round();
          updateTraffic(
            upBps: up < 0 ? 0 : up,
            downBps: down < 0 ? 0 : down,
          );
        }
      }
      _prevTx = t.$1;
      _prevRx = t.$2;
      _prevSampleAt = now;
    }
    _statsTicks++;
    if (_statsTicks % 2 == 0) {
      unawaited(_probeDelay());
    }
  }

  Future<void> _probeDelay() async {
    if (_gone || !isOpen || _probing || _id == null) return;
    final lastNet = _lastNetEvent;
    if (lastNet != null &&
        DateTime.now().difference(lastNet) < const Duration(seconds: 3)) {
      return;
    }
    _probing = true;
    try {
      final ms = await rdpDelay(device.host);
      if (!_gone && isOpen && ms != null) {
        updateDelay(ms);
      }
    } finally {
      _probing = false;
    }
  }

  /// Windows counts only what somebody does. After a minute without anything the pointer goes one point
  /// aside and back again, which nobody sees and nothing notices.
  @visibleForTesting
  void stayAwake(DateTime now) {
    if (!device.awake || !isOpen || now.difference(_touched).inSeconds < 50) {
      return;
    }
    final (x, y) = _spot ?? (_width ~/ 2, _height ~/ 2);
    input([
      ['m', x > 0 ? x - 1 : 1, y]
    ]);
    input([
      ['m', x, y]
    ]);
  }

  /// The connection is slow, so the picture behind the windows stays away.
  bool plain = false;
  int _tries = 0;
  Timer? _waiting;
  static const _most = 10;

  void open({required int width, required int height, required int scale}) {
    _wanted = (width: width, height: height, scale: scale);
    _since = null;
    _tries = 0;
    start();
  }

  /// Where the sound plays is chosen with the connection. What runs over there goes on.
  void reconnect() {
    if (_wanted == null || _gone) return;
    _since ??= DateTime.now();
    _tries = 0;
    applying = true;
    start();
  }

  /// True when the session ran and only the way to it broke. Anything that the remote computer said itself
  /// stays an end: a wrong password again and again would lock the account.
  bool _again(String why) {
    final since = _since;
    if (since == null || !const {'lost', 'unreachable', 'no-address'}.contains(why)) {
      return false;
    }
    // One that breaks at once does not go on for ever.
    if (isOpen && DateTime.now().difference(since).inSeconds > 30) {
      _tries = 0;
    }
    if (_tries >= _most) return false;
    _waiting?.cancel();
    _waiting = Timer(Duration(seconds: 1 + 2 * min(_tries++, 5)), start);
    state = RdpState.again;
    progress = null;
    filesThere = 0;
    return true;
  }

  @protected
  void start() {
    final w = _wanted;
    if (_gone || w == null) return;
    final (:width, :height, :scale) = w;
    _asked = w;
    final engine = _engine;
    if (engine == null) return _end('missing', '');
    _close();
    state = _since == null ? RdpState.connecting : RdpState.again;
    why = detail = '';
    final r = engine.call('open', {
      'host': device.host,
      'user': device.user,
      'password': _password,
      'text': device.text,
      'files': device.files,
      'speaker': device.speaker,
      'microphone': device.microphone,
      'plain': plain || device.plain,
      'layout': device.layout != 0
          ? device.layout
          : (Platform.isWindows
              ? engine.call('layout')['layout']
              : defaultRdpLayout(Platform.localeName)),
      'width': width,
      'height': height,
      'scale': scale,
    });
    final id = r['id'];
    if (id is! int) return _end(r['error'] as String? ?? 'failed', '');
    _id = id;
    engine.listen(id, _look);
    notifyListeners();
    _look();
  }

  set password(String p) => _password = p;

  void _end(String why, String detail) {
    _guard?.cancel();
    _guard = null;
    _statsTimer?.cancel();
    _statsTimer = null;
    state = RdpState.closed;
    applying = false;
    this.why = why;
    this.detail = detail;
    progress = null;
    filesThere = 0;
    notifyListeners();
  }

  void _look() {
    if (_gone || _id == null) return;
    final r = _ask('news');
    var news = false;
    for (final n in (r['news'] as List? ?? const [])) {
      if (n is Map) news = onNews(n) || news;
    }
    if (_gone) return;
    if (news) notifyListeners();
    if (r['picture'] == true) {
      _width = r['width'] as int? ?? 0;
      _height = r['height'] as int? ?? 0;
      if (!_away) _draw();
    }
  }

  @visibleForTesting
  bool onNews(Map n) {
    switch (n['e']) {
      case 'connected':
        state = RdpState.connected;
        applying = false;
        _since = DateTime.now();
        _fit();
        _guard ??= Timer.periodic(const Duration(seconds: 20),
            (_) => stayAwake(DateTime.now()));
        return true;
      case 'again':
        state = RdpState.again;
        return true;
      case 'net':
        final rtt = n['rtt'] is num ? (n['rtt'] as num).round() : null;
        _lastNetEvent = DateTime.now();
        final cur = linkStats.value;
        linkStats.value = RdpLinkStats(
          upBps: cur.upBps,
          downBps: cur.downBps,
          delayMs: rtt ?? cur.delayMs,
          updatedAt: _lastNetEvent,
        );
        return false;
      case 'closed':
        final why = n['why'] as String? ?? 'failed';
        if (!_again(why)) _end(why, n['detail'] as String? ?? '');
        return true;
      case 'pointer':
        _setPointer(n);
        return false;
      case 'text':
        onText?.call(n['text'] as String? ?? '');
        return false;
      case 'files':
        filesThere = n['count'] as int? ?? 0;
        filesSize = n['size'] as int? ?? 0;
        return true;
      case 'files-progress':
        final total = n['total'] as int? ?? 0;
        progress = total == 0 ? 0 : (n['done'] as int? ?? 0) / total;
        return true;
      case 'files-saved':
        progress = null;
        onFiles?.call((n['paths'] as List? ?? const []).cast<String>());
        return true;
      case 'files-failed':
        progress = null;
        onFilesFailed?.call(n['why'] as String? ?? '');
        return true;
    }
    return false;
  }

  Future<void> _setPointer(Map n) async {
    if (n['kind'] != 'picture') {
      _show(RdpPointer(hidden: n['kind'] == 'none'));
      return;
    }
    try {
      final w = n['w'] as int, h = n['h'] as int;
      final image = await _image(
          base64Decode(n['rgba'] as String), w, h, ui.PixelFormat.rgba8888);
      final hot =
          Offset((n['x'] as num).toDouble(), (n['y'] as num).toDouble());
      _gone ? image.dispose() : _show(RdpPointer(picture: image, hot: hot));
    } catch (e) {
      debugPrint('rdp pointer: $e');
    }
  }

  void _show(RdpPointer p) {
    if (_gone) return;
    final old = pointer.value.picture;
    pointer.value = p;
    old?.dispose();
  }

  static Future<ui.Image> _image(
      Uint8List pixels, int w, int h, ui.PixelFormat format) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
    final d =
        ui.ImageDescriptor.raw(buffer, width: w, height: h, pixelFormat: format);
    final codec = await d.instantiateCodec();
    final frame = await codec.getNextFrame();
    codec.dispose();
    d.dispose();
    buffer.dispose();
    return frame.image;
  }

  /// One picture at a time. What changes meanwhile comes with the next one.
  Future<void> _draw() async {
    if (_drawing) return;
    _drawing = true;
    try {
      final id = _id, w = _width, h = _height, size = w * h * 4;
      if (id == null || size == 0) return;
      if (_room < size) {
        if (_buffer != nullptr) malloc.free(_buffer);
        _buffer = malloc<Uint8>(size);
        _room = size;
      }
      if (_engine?.picture(id, _buffer, _room) != size) return;
      final image = await _image(
          _buffer.asTypedList(size), w, h, ui.PixelFormat.bgra8888);
      if (_gone) {
        image.dispose();
      } else {
        final old = picture.value;
        picture.value = image;
        old?.dispose();
      }
    } catch (e) {
      debugPrint('rdp picture: $e');
    } finally {
      _drawing = false;
      if (_gone) {
        _freeBuffer();
      } else {
        // The next one may be there already.
        scheduleMicrotask(_look);
      }
    }
  }

  void _freeBuffer() {
    if (_buffer != nullptr) malloc.free(_buffer);
    _buffer = nullptr;
    _room = 0;
  }

  bool get isOpen => state == RdpState.connected && !_gone;

  void input(List<List<Object>> events) {
    if (!isOpen || events.isEmpty) return;
    _touched = DateTime.now();
    for (final e in events) {
      if (e[0] == 'm') _spot = (e[1] as int, e[2] as int);
    }
    send(events);
  }

  @protected
  void send(List<List<Object>> events) => _ask('input', {'events': events});

  void release() => _ask('release');
  void locks({bool scroll = false, bool num = false, bool caps = false}) =>
      _ask('locks', {'scroll': scroll, 'num': num, 'caps': caps});
  void grab(bool on) {
    if (Platform.isWindows) _ask('grab', {'on': on});
  }

  /// Programs over there notice it for sure only with a new connection.
  void rescale(int width, int height, int scale) {
    _wanted = (width: width, height: height, scale: scale);
    if (isOpen) reconnect();
  }

  Timer? _sure;

  /// The user wants exactly this size. A computer that does not change it while the session runs gets it with
  /// a new connection.
  void choose(int width, int height, int scale) {
    resize(width, height, scale);
    _sure?.cancel();
    _sure = Timer(const Duration(seconds: 4), () {
      if (isOpen && (_width != width & ~1 || _height != height & ~1)) {
        reconnect();
      }
    });
  }

  void resize(int width, int height, int scale) {
    _wanted = (width: width, height: height, scale: scale);
    _fit();
  }

  /// Also for a window that changed while the session was still connecting.
  void _fit() {
    final w = _wanted;
    if (!isOpen || w == null || w == _asked) return;
    _asked = w;
    sendSize(w.width, w.height, w.scale);
  }

  @protected
  void sendSize(int width, int height, int scale) =>
      _ask('resize', {'width': width, 'height': height, 'scale': scale});

  bool putText(String text) => _ask('put-text', {'text': text})['ok'] == true;
  bool putFiles(List<String> paths) =>
      _ask('put-files', {'paths': paths})['ok'] == true;
  bool fetchFiles(String dir) =>
      _ask('fetch-files', {'dir': dir})['ok'] == true;
  void stopFiles() {
    _ask('stop-files');
    progress = null;
    notifyListeners();
  }

  void _close() {
    _waiting?.cancel();
    _sure?.cancel();
    _guard?.cancel();
    _guard = null;
    _statsTimer?.cancel();
    _statsTimer = null;
    final id = _id;
    if (id == null) return;
    _engine?.listen(id, null);
    _engine?.call('close', {'id': id});
    _id = null;
  }

  Future<void> _removeCopies() async {
    try {
      await copies?.delete(recursive: true);
    } catch (_) {}
  }

  @override
  void dispose() {
    _close();
    _gone = true;
    unawaited(_removeCopies());
    if (!_drawing) _freeBuffer();
    picture.value?.dispose();
    pointer.value.picture?.dispose();
    picture.dispose();
    pointer.dispose();
    linkStats.dispose();
    super.dispose();
  }
}

/// How long the way to the computer takes, in milliseconds. Null when it did not answer in time.
Future<int?> rdpDelay(String address) async {
  final colon = address.lastIndexOf(':');
  final port = address.indexOf(':') == colon && colon > 0
      ? int.tryParse(address.substring(colon + 1))
      : null;
  final host = port == null ? address : address.substring(0, colon);
  final watch = Stopwatch();
  try {
    final where = await InternetAddress.lookup(host)
        .timeout(const Duration(seconds: 2));
    // Looking up the name does not count.
    watch.start();
    final s = await Socket.connect(where.first, port ?? 3389,
        timeout: const Duration(seconds: 2));
    final ms = watch.elapsedMilliseconds;
    s.destroy();
    return ms;
  } catch (_) {
    return null;
  }
}

int defaultRdpLayout(String locale) =>
    locale.toLowerCase().startsWith('tr') ? 0x041f : 0x0409;
