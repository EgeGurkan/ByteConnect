// How calls sound: which microphone, speaker and camera, how loud, and what takes the noise away. The
// settings keep what every call begins with. A call can have it another way, only for itself.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../common.dart';
import 'platform_model.dart';

/// What takes the noise out of the voice. The numbers are those of `noise/src/lib.rs`.
enum NoiseMode {
  off(0, ''),
  webrtc(1, 'WebRTC'),
  gate(2, ''),
  rnnoise(3, 'RNNoise'),
  gtcrn(4, 'GTCRN'),
  deep(5, 'DeepFilterNet');

  final int number;

  /// A name that is the same in every language, or empty.
  final String name_;
  const NoiseMode(this.number, this.name_);

  static NoiseMode of(dynamic n) =>
      values.firstWhere((m) => m.number == n, orElse: () => webrtc);

  String get title => name_.isEmpty ? translate('noise-$name') : name_;
  String get about => translate('noise-$name-tip');
}

class SoundChoice {
  /// Below this many dB the others hear nothing. With this one they hear everything.
  static const noLimit = -100;
  static const _key = 'call-sound';
  static const _bitrateKey = 'audio-bitrate';
  static const bitrates = [64, 128, 256, 384];
  static const defaultBitrate = 256;
  static const minBitrate = 64;

  NoiseMode noise;
  int limit;

  /// Target audio bitrate in kbps (64 / 128 / 256 / 384, default 256).
  int bitrate;

  /// The strength of the own voice and of all others, in percent.
  int voice, others;

  /// The ids of the devices, or empty for the one that the system uses.
  String mic, speaker, camera;

  SoundChoice(
      {this.noise = NoiseMode.webrtc,
      this.limit = noLimit,
      this.bitrate = defaultBitrate,
      this.voice = 100,
      this.others = 100,
      this.mic = '',
      this.speaker = '',
      this.camera = ''});

  static int validBitrate(dynamic v) =>
      v is int && bitrates.contains(v) ? v : defaultBitrate;

  static SoundChoice from(String text) {
    try {
      final v = jsonDecode(text) as Map;
      int number(String k, int without, int low, int high) =>
          v[k] is int ? (v[k] as int).clamp(low, high) : without;
      String word(String k) => v[k] is String ? v[k] : '';
      return SoundChoice(
          noise: NoiseMode.of(v['noise']),
          limit: number('limit', noLimit, noLimit, 0),
          bitrate: validBitrate(v['bitrate']),
          voice: number('voice', 100, 0, 200),
          others: number('others', 100, 0, 200),
          mic: word('mic'),
          speaker: word('speaker'),
          camera: word('camera'));
    } catch (_) {
      return SoundChoice();
    }
  }

  @override
  String toString() => jsonEncode({
        'noise': noise.number,
        'limit': limit,
        'bitrate': bitrate,
        'voice': voice,
        'others': others,
        'mic': mic,
        'speaker': speaker,
        'camera': camera,
      });

  static SoundChoice saved() => from(bind.mainGetLocalOption(key: _key));
  Future<void> save() async {
    await bind.mainSetLocalOption(key: _key, value: '$this');
    await bind.mainSetLocalOption(key: _bitrateKey, value: '$bitrate');
  }
  SoundChoice copy() => from('$this');

  /// What WebRTC is asked for when the microphone opens.
  Map<String, dynamic> get micWish => {
        'echoCancellation': true,
        'noiseSuppression': noise == NoiseMode.webrtc,
        'autoGainControl': true,
        if (mic.isNotEmpty)
          'optional': [
            {'sourceId': mic}
          ],
      };

  static bool _cleanerUsed = false;

  /// The part that works on the voice itself. It can change at any moment.
  Future<void> apply() {
    final need = noise.number >= NoiseMode.gate.number ||
        limit > noLimit ||
        voice != 100;
    if (!need && !_cleanerUsed) return Future.value();
    if (need) _cleanerUsed = true;
    return WebRTC.invokeMethod('voiceCleaner',
        {'mode': noise.number, 'limit': limit, 'gain': voice});
  }

  /// Drops any loaded noise-suppression model once a call or sound test ends.
  static Future<void> release() {
    if (!_cleanerUsed) return Future.value();
    _cleanerUsed = false;
    return WebRTC.invokeMethod(
        'voiceCleaner', {'mode': 0, 'limit': noLimit, 'gain': 100});
  }

  Future<void> useSpeaker() async {
    try {
      var id = speaker;
      if (id.isEmpty) {
        // Another call may have used another one.
        if (!isWindows) return;
        id = (await SoundDevices.list()).speakers.firstOrNull?.id ?? '';
      }
      if (id.isNotEmpty) await Helper.selectAudioOutput(id);
    } catch (e) {
      debugPrint('speaker: $e');
    }
  }
}

typedef SoundDevice = ({String id, String name});

class SoundDevices {
  final List<SoundDevice> mics, speakers, cameras;
  const SoundDevices(this.mics, this.speakers, this.cameras);

  static Future<SoundDevices> list() async {
    try {
      final all = await navigator.mediaDevices.enumerateDevices();
      List<SoundDevice> of(String kind) => [
            for (final d in all)
              if (d.kind == kind && d.deviceId.isNotEmpty)
                (id: d.deviceId, name: _nameOf(d))
          ];
      return SoundDevices(of('audioinput'), of('audiooutput'), of('videoinput'));
    } catch (e) {
      debugPrint('devices: $e');
      return const SoundDevices([], [], []);
    }
  }

  static String _nameOf(MediaDeviceInfo d) {
    if (!isAndroid) return d.label;
    final id = d.deviceId.toLowerCase(), label = d.label.toLowerCase();
    if (d.kind == 'videoinput') {
      return label.contains('front')
          ? '${translate('camera-front')} (${d.deviceId})'
          : '${translate('camera-back')} (${d.deviceId})';
    }
    for (final k in ['speaker', 'earpiece']) {
      if (id == k) return translate('sound-$k');
    }
    if (label.contains('built-in') || label.contains('builtin')) {
      final where = d.deviceId.contains('back') ? 'back' : 'bottom';
      return '${translate('sound-own-mic')} ($where)';
    }
    return d.label;
  }
}

/// How loud the own microphone is, in dB, and which noise suppression works in truth: a device that is too
/// slow for the chosen one gets an easier one.
Future<({int level, NoiseMode? works})> voiceLevel() async {
  try {
    SoundChoice._cleanerUsed = true;
    final r = await WebRTC.invokeMethod('voiceLevel') as List;
    return (level: r[0] as int, works: r[1] == 0 ? null : NoiseMode.of(r[1]));
  } catch (_) {
    return (level: SoundChoice.noLimit, works: null);
  }
}

/// How the user wants to hear one other person.
class PersonSound {
  static const _key = 'call-people';
  int volume;
  bool muted;
  PersonSound(this.volume, this.muted);

  static Map<String, dynamic> _all() {
    try {
      return Map<String, dynamic>.from(
          jsonDecode(bind.mainGetLocalOption(key: _key)));
    } catch (_) {
      return {};
    }
  }

  static PersonSound of(String node) {
    final v = _all()[node];
    return v is List && v.length == 2 && v[0] is int && v[1] is bool
        ? PersonSound((v[0] as int).clamp(0, 200), v[1])
        : PersonSound(100, false);
  }

  Future<void> save(String node) {
    final all = _all();
    if (volume == 100 && !muted) {
      all.remove(node);
    } else {
      all[node] = [volume, muted];
    }
    return bind.mainSetLocalOption(key: _key, value: jsonEncode(all));
  }

  double get part => muted ? 0 : volume / 100;
}

/// The user hears the own voice, the way the others would, nearly at once. It goes through the same parts
/// as in a call, from this device to this device.
class SoundTest {
  RTCPeerConnection? _from, _to;
  MediaStream? _mic;
  MediaStreamTrack? _heard;
  bool get runs => _mic != null;

  /// Returns an error message or null.
  Future<String?> start(SoundChoice how) async {
    await stop();
    try {
      _mic = await navigator.mediaDevices
          .getUserMedia({'audio': how.micWish, 'video': false});
      await how.apply();
      final a = _from = await createPeerConnection({'iceServers': []});
      final b = _to = await createPeerConnection({'iceServers': []});
      final early = <RTCIceCandidate>[];
      var open = false;
      a.onIceCandidate = (c) => open ? b.addCandidate(c) : early.add(c);
      final back = <RTCIceCandidate>[];
      b.onIceCandidate = (c) => open ? a.addCandidate(c) : back.add(c);
      b.onTrack = (e) {
        _heard = e.track;
        setVolume(how.others);
      };
      await a.addTrack(_mic!.getAudioTracks().first, _mic!);
      final offer = await a.createOffer({});
      await a.setLocalDescription(offer);
      await b.setRemoteDescription(offer);
      final answer = await b.createAnswer({});
      await b.setLocalDescription(answer);
      await a.setRemoteDescription(answer);
      open = true;
      for (final c in early) {
        await b.addCandidate(c);
      }
      for (final c in back) {
        await a.addCandidate(c);
      }
      await how.useSpeaker();
      if (isAndroid && how.speaker.isEmpty) {
        await Helper.setSpeakerphoneOnButPreferBluetooth();
      }
      return null;
    } catch (e) {
      debugPrint('sound test: $e');
      await stop();
      return translate('no-microphone');
    }
  }

  void setVolume(int percent) {
    final t = _heard;
    if (t != null) Helper.setVolume(percent / 100, t).ignore();
  }

  Future<void> stop() async {
    final wasRunning = _mic != null || _from != null || _to != null;
    final all = [_from, _to], mic = _mic;
    _from = _to = null;
    _mic = null;
    _heard = null;
    for (final p in all) {
      try {
        await p?.close();
        await p?.dispose();
      } catch (e) {
        debugPrint('sound test: $e');
      }
    }
    try {
      for (final t in mic?.getTracks() ?? const <MediaStreamTrack>[]) {
        await t.stop();
      }
      await mic?.dispose();
    } catch (e) {
      debugPrint('sound test: $e');
    }
    if (wasRunning) {
      SoundChoice.release().ignore();
    }
  }
}
