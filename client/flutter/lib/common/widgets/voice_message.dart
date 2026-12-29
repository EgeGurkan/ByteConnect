// Voice messages: the button that records one, and the bubble that plays one. The sound itself is made in
// `src/voice.rs`, the same on every device.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/message_model.dart';
import '../../models/platform_model.dart';
import 'glass.dart';

final _name = RegExp(r'^voice-[\d-]+-(\d+)s\.ogg$');

/// How long a voice message is, or null for any other file. An older version shows it as a file.
Duration? voiceLength(MessageFile? f) {
  final m = f == null ? null : _name.firstMatch(f.name);
  return m == null ? null : Duration(seconds: int.parse(m[1]!));
}

String clock(Duration d) =>
    '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

Future<Map<String, dynamic>> _voice(Map<String, dynamic> request) async {
  final reply = await bind.mainGetCommon(key: 'voice:${jsonEncode(request)}');
  try {
    return Map<String, dynamic>.from(jsonDecode(reply));
  } catch (_) {
    return {'error': 'Failed'};
  }
}

Future<Directory> _folder() async =>
    Directory('${(await getTemporaryDirectory()).path}/byteconnect-voice')
        .create(recursive: true);

class VoiceRecorder {
  final recording = false.obs;
  final length = Duration.zero.obs;
  final level = 0.0.obs;
  Timer? _look;

  /// Returns an error message or null.
  Future<String?> start() async {
    if (recording.value) return null;
    if (isAndroid &&
        !await AndroidPermissionManager.check(kRecordAudio) &&
        !await AndroidPermissionManager.request(kRecordAudio)) {
      return translate('no-microphone');
    }
    voicePlayer.stop();
    final r = await _voice({'do': 'record'});
    if (r['ok'] != true) return translate('no-microphone');
    length.value = Duration.zero;
    recording.value = true;
    _look = Timer.periodic(const Duration(milliseconds: 120), (_) async {
      final r = await _voice({'do': 'level'});
      if (r['ok'] != true || !recording.value) return;
      length.value = Duration(milliseconds: r['ms']);
      level.value = (r['level'] as num).toDouble().clamp(0, 1);
    });
    return null;
  }

  Future<void> cancel() async {
    _look?.cancel();
    if (!recording.value) return;
    recording.value = false;
    await _voice({'do': 'cancel'});
  }

  /// Hands the message to [send]. Returns an error message or null.
  Future<String?> finish(Future<String?> Function(String path) send) async {
    _look?.cancel();
    if (!recording.value) return null;
    recording.value = false;
    final now = DateTime.now().toIso8601String().substring(0, 19);
    final r = await _voice({
      'do': 'stop',
      'dir': (await _folder()).path,
      'name': 'voice-${now.replaceAll(RegExp('[T:]'), '-')}',
    });
    if (r['ok'] != true) {
      return r['error'] == 'too short' ? null : translate('no-microphone');
    }
    try {
      return await send(r['path']);
    } finally {
      File(r['path']).delete().ignore();
    }
  }
}

/// Plays one message at a time.
class VoicePlayer {
  static const speeds = [1, 2, 3, 4, 5];
  final now = ''.obs;
  final playing = false.obs;
  final at = Duration.zero.obs;
  final speed = 1.obs;

  /// Where a message was stopped, and how loud its parts are.
  final _stopped = <String, int>{};
  final waves = <String, List<double>>{}.obs;
  final lengths = <String, Duration>{};
  final _paths = <String, String>{};
  Timer? _look;

  Future<String?> _fetch(
      String key, Future<({String? path, String? error})> Function(String dir) get) async {
    final known = _paths[key];
    if (known != null && await File(known).exists()) return null;
    final dir = Directory('${(await _folder()).path}/${key.replaceAll(RegExp('[^A-Za-z0-9]'), '_')}');
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    final r = await get(dir.path);
    if (r.path == null) return r.error ?? translate('Failed');
    _paths[key] = r.path!;
    final info = await _voice({'do': 'info', 'path': r.path});
    if (info['wave'] is List) {
      lengths[key] = Duration(milliseconds: info['ms']);
      waves[key] = [for (final v in info['wave']) (v as num).toDouble()];
    }
    return null;
  }

  /// Plays or stops. Returns an error message or null.
  Future<String?> toggle(String key,
      Future<({String? path, String? error})> Function(String dir) get) async {
    if (now.value == key && playing.value) {
      stop();
      return null;
    }
    stop();
    final e = await _fetch(key, get);
    if (e != null) return e;
    return _play(key, _stopped[key] ?? 0);
  }

  Future<String?> _play(String key, int ms) async {
    final r = await _voice(
        {'do': 'play', 'path': _paths[key], 'speed': speed.value, 'at': ms});
    if (r['ok'] != true) return translate('no-speaker');
    now.value = key;
    playing.value = true;
    at.value = Duration(milliseconds: ms);
    _look?.cancel();
    _look = Timer.periodic(const Duration(milliseconds: 100), (_) async {
      final s = await _voice({'do': 'state'});
      if (now.value != key || !playing.value) return;
      if (s['playing'] == true) {
        at.value = Duration(milliseconds: s['at'] ?? 0);
      } else {
        _look?.cancel();
        _stopped.remove(key);
        playing.value = false;
        at.value = Duration.zero;
      }
    });
    return null;
  }

  void stop() {
    _look?.cancel();
    if (!playing.value) return;
    _stopped[now.value] = at.value.inMilliseconds;
    playing.value = false;
    _voice({'do': 'pause'});
  }

  void nextSpeed() {
    speed.value = speeds[(speeds.indexOf(speed.value) + 1) % speeds.length];
    _voice({'do': 'speed', 'speed': speed.value});
  }

  void seek(String key, double part) {
    final all = lengths[key];
    if (all == null) return;
    final ms = (all.inMilliseconds * part.clamp(0, 0.99)).round();
    if (now.value == key && playing.value) {
      _voice({'do': 'seek', 'at': ms});
    } else {
      _stopped[key] = ms;
    }
    if (now.value == key) at.value = Duration(milliseconds: ms);
  }
}

final voicePlayer = VoicePlayer();

/// Takes the place of the text field while the microphone listens.
class RecordingRow extends StatelessWidget {
  final VoiceRecorder r;
  final VoidCallback onCancel, onSend;
  const RecordingRow(this.r, {super.key, required this.onCancel, required this.onSend});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Row(children: [
      GlassIconButton(
          size: 42,
          iconSize: 20,
          icon: Icons.delete_outline_rounded,
          color: Glass.error,
          tooltip: translate('Cancel'),
          onPressed: onCancel),
      const SizedBox(width: 12),
      const Icon(Icons.fiber_manual_record, size: 14, color: Glass.error),
      const SizedBox(width: 8),
      Obx(() => Text(clock(r.length.value),
          style: TextStyle(
              fontSize: 15,
              fontFeatures: const [FontFeature.tabularFigures()],
              color: g.text))),
      const SizedBox(width: 14),
      Expanded(
        child: Obx(() => ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
                value: sqrt(r.level.value),
                minHeight: 6,
                backgroundColor: g.control,
                color: g.accent))),
      ),
      const SizedBox(width: 12),
      GlassIconButton(
          size: 42,
          iconSize: 20,
          filled: true,
          icon: Icons.send_rounded,
          color: g.accent,
          tooltip: translate('Send'),
          onPressed: onSend),
    ]);
  }
}

class VoiceBubble extends StatelessWidget {
  final String id;
  final Duration length;
  final Color color;

  /// Null until the sound is on this device.
  final Future<({String? path, String? error})> Function(String dir)? get;
  final void Function(String?) tell;
  const VoiceBubble(
      {super.key,
      required this.id,
      required this.length,
      required this.color,
      required this.get,
      required this.tell});

  @override
  Widget build(BuildContext context) => Obx(() {
        final p = voicePlayer;
        final mine = p.now.value == id;
        final on = mine && p.playing.value;
        final all = p.lengths[id] ?? length;
        final at = mine ? p.at.value : Duration.zero;
        final part = all.inMilliseconds == 0
            ? 0.0
            : (at.inMilliseconds / all.inMilliseconds).clamp(0.0, 1.0);
        final wave = p.waves[id];
        return SizedBox(
          width: 268,
          child: Row(children: [
            IconButton(
              // The same on a computer, where buttons are smaller and it would reach into the time.
              padding: const EdgeInsets.all(6),
              constraints: const BoxConstraints.tightFor(width: 48, height: 48),
              visualDensity: VisualDensity.standard,
              tooltip: translate(on ? 'voice-stop' : 'voice-play'),
              onPressed: get == null
                  ? null
                  : () async => tell(await p.toggle(id, get!)),
              icon: Icon(
                  on ? Icons.pause_circle_filled_rounded : Icons.play_circle_fill_rounded,
                  size: 36,
                  color: get == null ? color.withOpacity(0.4) : color),
            ),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LayoutBuilder(
                      builder: (context, box) => GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (d) =>
                            p.seek(id, d.localPosition.dx / box.maxWidth),
                        onHorizontalDragUpdate: (d) =>
                            p.seek(id, d.localPosition.dx / box.maxWidth),
                        child: SizedBox(
                            height: 28,
                            width: box.maxWidth,
                            child: CustomPaint(painter: _Wave(wave, part, color))),
                      ),
                    ),
                    Text(clock(mine && at > Duration.zero ? at : all),
                        style: TextStyle(
                            fontSize: 12, color: color.withOpacity(0.75))),
                  ]),
            ),
            const SizedBox(width: 6),
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: p.nextSpeed,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                    color: color.withOpacity(0.16),
                    borderRadius: BorderRadius.circular(10)),
                child: Text('x${p.speed.value}',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: color)),
              ),
            ),
          ]),
        );
      });
}

class _Wave extends CustomPainter {
  final List<double>? wave;
  final double part;
  final Color color;
  _Wave(this.wave, this.part, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    const n = 32;
    final step = size.width / n;
    for (var i = 0; i < n; i++) {
      final w = wave;
      final v = w == null || w.isEmpty ? 0.25 : w[i * w.length ~/ n];
      final h = max(3.0, size.height * 0.9 * sqrt(v));
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromCenter(
                  center: Offset(step * (i + 0.5), size.height / 2),
                  width: max(2, step * 0.55),
                  height: h),
              const Radius.circular(2)),
          Paint()..color = color.withOpacity((i + 0.5) / n <= part ? 1 : 0.42));
    }
  }

  @override
  bool shouldRepaint(_Wave o) =>
      o.part != part || o.wave != wave || o.color != color;
}
