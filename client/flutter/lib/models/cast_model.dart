// Shows this screen on a TV: with Chromecast by the app itself (`src/cast`), and with Miracast by the system.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';

import '../common.dart';
import '../consts.dart';
import '../utils/ping.dart' show LinkAskFn;
import 'platform_model.dart';

class CastReceiver {
  final String id, name, model, ip;
  final int port;

  CastReceiver(Map j)
      : id = '${j['id'] ?? ''}',
        name = '${j['name'] ?? ''}',
        model = '${j['model'] ?? ''}',
        ip = '${j['ip'] ?? ''}',
        port = j['port'] is int ? j['port'] : 8009;
}

class CastDisplay {
  final String name;
  final int w, h;
  final bool primary;

  CastDisplay(Map j)
      : name = '${j['name'] ?? ''}',
        w = j['w'] is int ? j['w'] : 0,
        h = j['h'] is int ? j['h'] : 0,
        primary = j['primary'] == true;
}

class CastState {
  final String phase, error, name, codec;
  final int w, h, fps, kbps, seconds;
  final bool sound;

  CastState([Map j = const {}])
      : phase = '${j['phase'] ?? ''}',
        error = '${j['error'] ?? ''}',
        name = '${j['name'] ?? ''}',
        codec = '${j['codec'] ?? ''}',
        w = j['w'] is int ? j['w'] : 0,
        h = j['h'] is int ? j['h'] : 0,
        fps = j['fps'] is int ? j['fps'] : 0,
        kbps = j['kbps'] is int ? j['kbps'] : 0,
        seconds = j['seconds'] is int ? j['seconds'] : 0,
        sound = j['sound'] == true;

  bool get live => phase == 'live';
  bool get running => live || phase == 'connecting';

  /// The TV may know less than what was chosen, so this is what it really gets.
  String get text => [
        '$w×$h',
        '$fps FPS',
        if (codec.isNotEmpty) codec == 'h264' ? 'H.264' : codec.toUpperCase(),
        if (kbps > 0) '${(kbps / 1000).toStringAsFixed(1)} Mbps',
      ].join(' · ');
}

const kCastSizes = {720: '720p', 1080: '1080p', 1440: '1440p', 2160: '4K'};
const kCastRates = {30: '30 FPS', 60: '60 FPS'};

class CastModel {
  /// Null: the real one.
  final LinkAskFn? askForTest;
  final Future<dynamic> Function(String method)? androidForTest;
  CastModel({this.askForTest, this.androidForTest});

  final state = CastState().obs;
  final receivers = <CastReceiver>[].obs;
  final displays = <CastDisplay>[].obs;
  final searching = false.obs;
  final error = ''.obs;

  /// The dialog shows the errors itself.
  bool watched = false;
  String display = '';
  Timer? _timer;
  bool _looking = false;

  Future<Map<String, dynamic>> ask(Map<String, dynamic> request) async {
    if (askForTest != null) return askForTest!(request);
    try {
      return Map<String, dynamic>.from(jsonDecode(
          await bind.mainGetCommon(key: 'cast:${jsonEncode(request)}')));
    } catch (_) {
      return {};
    }
  }

  Future<dynamic> _android(String method) =>
      androidForTest?.call(method) ??
      gFFI.invokeMethodWithResult<dynamic>(method);

  int _option(String key, Map<int, String> known, int or) {
    final v = int.tryParse(bind.mainGetLocalOption(key: key));
    return known.containsKey(v) ? v! : or;
  }

  int get height => _option('cast-height', kCastSizes, 1080);
  set height(int v) =>
      bind.mainSetLocalOption(key: 'cast-height', value: '$v');
  int get fps => _option('cast-fps', kCastRates, 30);
  set fps(int v) => bind.mainSetLocalOption(key: 'cast-fps', value: '$v');
  bool get sound => bind.mainGetLocalOption(key: 'cast-sound') != 'N';
  set sound(bool v) =>
      bind.mainSetLocalOption(key: 'cast-sound', value: v ? 'Y' : 'N');

  Future<void> search() async {
    if (searching.value) return;
    searching.value = true;
    final reply = await ask({'do': 'find', 'ms': 2500});
    receivers.value = [
      for (final r in reply['receivers'] is List ? reply['receivers'] : [])
        if (r is Map) CastReceiver(r)
    ];
    displays.value = [
      for (final d in reply['displays'] is List ? reply['displays'] : [])
        if (d is Map) CastDisplay(d)
    ];
    searching.value = false;
  }

  /// Also when the app was opened again while a cast goes on.
  Future<void> look() async {
    if (_looking) return;
    _looking = true;
    final before = state.value;
    final now = state.value = CastState(await ask({'do': 'state'}));
    _looking = false;
    if (now.running) {
      _timer ??= Timer.periodic(const Duration(seconds: 1), (_) => look());
      return;
    }
    _timer?.cancel();
    _timer = null;
    if (before.running && now.phase == 'ended' && now.error.isNotEmpty) {
      _fail(now.error);
    }
  }

  void _fail(String text) {
    error.value = text;
    if (!watched) showToast(translate(text), title: translate('cast-title'));
  }

  Future<void> start(CastReceiver to) async {
    if (state.value.running) return;
    error.value = '';
    state.value = CastState({'phase': 'connecting', 'name': to.name});
    if (isAndroid) {
      var seen = false;
      try {
        seen = await _screenOfAndroid();
      } catch (e) {
        debugPrint('cast: $e');
      }
      if (!seen) {
        state.value = CastState();
        return;
      }
    }
    final reply = await ask({
      'do': 'start',
      'name': to.name,
      'ip': to.ip,
      'port': to.port,
      'w': height * 16 ~/ 9,
      'h': height,
      'fps': fps,
      'sound': sound,
      'display': display,
    });
    if (reply['ok'] != true) {
      state.value = CastState();
      if (isAndroid) _android('cast_stop');
      return _fail('${reply['error'] ?? 'cast-unreachable'}');
    }
    await look();
  }

  /// Android asks the user whether the screen may be seen.
  Future<bool> _screenOfAndroid() async {
    if (sound && androidVersion >= 30 && androidForTest == null &&
        !await AndroidPermissionManager.check(kRecordAudio)) {
      // Without it there is only the picture.
      await AndroidPermissionManager.request(kRecordAudio);
    }
    await _android('cast_start');
    // The user may take a while to answer.
    for (var i = 0; i < 2400; i++) {
      final now = await _android('cast_state');
      if (now == 'on') return true;
      if (now != 'asking') return false;
      await Future.delayed(const Duration(milliseconds: 250));
    }
    await _android('cast_stop');
    return false;
  }

  Future<void> stop() async {
    if (isAndroid && !state.value.live) await _android('cast_stop');
    await ask({'do': 'stop'});
    await Future.delayed(const Duration(milliseconds: 300));
    await look();
  }

  Future<void> miracast() async {
    bool done;
    try {
      done = isAndroid
          ? await _android('miracast') == true
          // The list of wireless screens of Windows, the same as with Win+K.
          : await launchUrl(
              Uri.parse('ms-settings-connectabledevices:devicediscovery'));
    } catch (_) {
      done = false;
    }
    if (!done) _fail('miracast-none');
  }
}

final castModel = CastModel();
