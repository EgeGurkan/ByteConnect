// Voice, video and shared screens, with one device or with everybody in a room.
//
// Everybody in a call says every few seconds that they are in it ("here"). So a room knows of a call that
// began before, and whoever wants comes in later. The devices of a call are connected each with each, over
// the encrypted connection that they have anyway (`link/src/calls.rs`). WebRTC only sees ports of this
// device. Nobody in between hears anything, and nobody learns an address.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
// ignore: implementation_imports
import 'package:flutter_webrtc/src/native/event_channel.dart';
import 'package:get/get.dart' hide navigator;

import '../common.dart';
import '../common/widgets/call_view.dart';
import '../common/widgets/screen_size.dart';
import 'lan_model.dart';
import 'link_model.dart';
import 'message_model.dart';
import 'platform_model.dart';
import 'server_model.dart';
import 'sound_model.dart';

enum CallKind { audio, video, screen }

/// Where a call is: with a device, or in a room.
class CallPlace {
  /// The public key of the other device, or null in a room.
  final String? node;
  final String? rid;
  const CallPlace.device(String this.node) : rid = null;
  const CallPlace.room(String this.rid) : node = null;

  bool get isRoom => rid != null;

  @override
  bool operator ==(Object o) => o is CallPlace && o.node == node && o.rid == rid;

  @override
  int get hashCode => Object.hash(node, rid);
}

/// The number of a call. Both sides come to the same one, so two that call each other at the same moment
/// meet, and a room has one call.
String callNumber(CallPlace place, String myNode) {
  final all = place.isRoom ? ['room', place.rid!] : ([place.node!, myNode]..sort());
  final text = utf8.encode(all.join(' '));
  String half(int seed) {
    var h = seed;
    for (final b in text) {
      h = ((h ^ b) * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }

  return half(0x811c9dc5) + half(0x1234567);
}

/// The way in the call goes over the engine on this device. What WebRTC found out about networks does not
/// leave the device.
String withoutAddresses(String sdp) => sdp
    .split('\r\n')
    .where((l) => !l.startsWith('a=candidate') && l != 'a=end-of-candidates')
    .join('\r\n');

/// What a voice and what the sound of a screen may take, in bits. Pictures get less when there are more
/// who look. Sound never drops below [minAudioBits] even on slow networks.
const minAudioBits = 64000, voiceBits = 96000, musicBits = 256000;

/// Full quality for both sounds. The one of a screen is music and not a voice: the last part of the
/// description gets two channels, continuous timestamps (`usedtx=0`), and in-band FEC so games and videos
/// stay crisp and in sync.
String withMusic(String sdp, {int screenBits = musicBits}) {
  final target = screenBits.clamp(minAudioBits, 384000);
  String say(String part, String more) => part.replaceAllMapped(
      RegExp(r'a=fmtp:(\d+) (minptime=[^\r\n]*)'), (m) {
        final cur = m[2]!;
        final add = [
          for (final item in more.split(';'))
            if (!cur.contains(item.split('=').first)) item
        ].join(';');
        return add.isEmpty ? 'a=fmtp:${m[1]} $cur' : 'a=fmtp:${m[1]} $cur;$add';
      });
  final first = sdp.indexOf('m=audio'), at = sdp.lastIndexOf('m=audio');
  if (at <= first) return sdp;
  return say(sdp.substring(0, at), 'maxaveragebitrate=$voiceBits;useinbandfec=1') +
      say(sdp.substring(at),
          'stereo=1;sprop-stereo=1;maxaveragebitrate=$target;useinbandfec=1;usedtx=0');
}

/// How a screen is shared.
class ScreenQuality {
  /// The length of the shorter side, or 0 for as large as it is.
  final int height;
  final int fps;
  const ScreenQuality(this.height, this.fps);

  static const heights = [720, 1080, 1440, 2160, 0];
  static const rates = [15, 30, 60, 120, 240];

  static ScreenQuality from(String text) {
    final p = text.split('x').map(int.tryParse).toList();
    // An older version had one that is smaller than the smallest of today.
    if (p.first == 480) p.first = heights.first;
    return p.length == 2 && heights.contains(p[0]) && rates.contains(p[1])
        ? ScreenQuality(p[0]!, p[1]!)
        : const ScreenQuality(1080, 30);
  }

  /// The sizes to choose from for a screen of this size, the largest one last. What is larger than the
  /// screen is shown and cannot be chosen: it would only be blown up.
  static List<({int height, String name, bool may})> sizesFor(Size? screen) {
    final all = <({int height, String name, bool may})>[];
    final short = screen?.shortestSide.round() ?? 0;
    for (final h in heights.where((h) => h > 0)) {
      if (h == short) {
        all.add((height: 0, name: nameOf(screen!), may: true));
        continue;
      }
      if (short > 0 && h > short && !all.any((a) => a.height == 0)) {
        all.add((height: 0, name: nameOf(screen!), may: true));
      }
      final wide = Size(h * 16 / 9, h.toDouble());
      final may = short == 0 || h < short;
      all.add((
        height: h,
        name: nameOf(may && short > 0 ? screen! * (h / short) : wide),
        may: may
      ));
    }
    if (short > 0 && !all.any((a) => a.height == 0)) {
      all.add((height: 0, name: nameOf(screen!), may: true));
    }
    return all;
  }

  /// A size that can be sent has an even number of dots.
  static String nameOf(Size s) =>
      '${(s.width / 2).round() * 2}×${(s.height / 2).round() * 2}';

  /// What WebRTC divides a picture of this size by. The encoder of the device takes no odd number: a slow
  /// one in software did the work instead. WebRTC rounds both sides, so this looks for even ones, and first
  /// for those that would also stay when it cuts off what is behind the point.
  static double downBy(Size own, int height) {
    final short = own.shortestSide, long = own.longestSide;
    if (height == 0 || short <= height) return 1;
    for (var s = height; s > height - 16; s -= 2) {
      final near = (long * s / short / 2).round() * 2;
      for (final under in [0.0, 0.5]) {
        for (final l in [near, near - 2, near + 2]) {
          final least = max(short / (s + 0.5), long / (l + 0.5));
          final most = min(short / (s - under), long / (l - under));
          if (most - least > 1e-5) return (least + most) / 2;
        }
      }
    }
    return short / height;
  }

  /// A screen does not show more pictures in a second than this.
  static bool mayRate(int fps, double hertz) => hertz < 20 || fps <= hertz + 3;

  /// The nearest one that this screen has.
  ScreenQuality fitting(Size? screen, double hertz) {
    final short = screen?.shortestSide.round() ?? 0;
    return ScreenQuality(short > 0 && height >= short ? 0 : height,
        mayRate(fps, hertz) ? fps : rates.lastWhere((r) => mayRate(r, hertz), orElse: () => 30));
  }

  int bitsFor(int short) {
    final h = height == 0 || short > 0 && short < height ? short : height;
    final base = h == 0
        ? 8000
        : h <= 720
            ? 2500
            : h <= 1080
                ? 5000
                : h <= 1440
                    ? 8000
                    : 14000;
    final by = switch (fps) { 15 => 0.65, 60 => 1.6, 120 => 2.2, 240 => 3.0, _ => 1.0 };
    return (base * by * 1000).round();
  }

  @override
  String toString() => '${height}x$fps';
}

/// Another device in a call.
class CallPeer {
  final String node;
  String name;

  /// New every time it comes in.
  String visit;
  bool mic = true, cam = false, screen = false;

  /// It hears nobody.
  bool deaf = false;

  /// It watches the screen of this device.
  bool watches = false;

  /// Its version can let somebody else control what it shares.
  bool lends = false;
  DateTime seen = DateTime.now();
  CallPeer(this.node, this.name, this.visit);
}

/// Somebody calls, and the user has not said anything yet.
class CallRing {
  final CallPlace place;
  final String call;
  final String node;
  final String name;
  final CallKind kind;
  final String key;
  final DateTime since = DateTime.now();
  CallRing(this.place, this.call, this.node, this.name, this.kind, this.key);
}

/// Somebody who watches the screen of this device wants to control it.
class ControlWish {
  final String node, name;
  final DateTime since = DateTime.now();
  ControlWish(this.node, this.name);
}

/// The call that this device is in.
class ActiveCall {
  final CallPlace place;
  final String number;
  final CallKind kind;
  final String visit = (Random.secure().nextInt(1 << 32)).toRadixString(16);
  final DateTime since = DateTime.now();

  /// Rings on the other devices until somebody comes.
  bool rings;
  DateTime? together;
  ActiveCall(this.place, this.number, this.kind, this.rings);
}

typedef Json = Map<String, dynamic>;

/// What a chat shows of its call: there is one that the user has not come into, or the user talks in it.
enum CallSign { none, waits, on }

class CallModel with WidgetsBindingObserver {
  static const beat = Duration(seconds: 4);
  static const gone = Duration(seconds: 14);

  /// Whoever the user talks with may lose the network for a while, such as from Wi-Fi to mobile data.
  static const goneInCall = Duration(seconds: 42);
  static const ringing = Duration(seconds: 45);

  /// So long the user has time to let somebody control this device.
  static const deciding = Duration(seconds: 45);
  static const _optionQuality = 'screen-share-quality';

  /// Goes up with every change. What shows a call looks at it.
  final changes = 0.obs;

  /// False on a device without a camera, where nobody can turn one on. As long as nobody knows, there may
  /// be one.
  bool hasCam = true;

  /// A camera may be plugged in at any time.
  Future<void> lookForCam() async {
    try {
      final all = await navigator.mediaDevices.enumerateDevices();
      final has = all.any((d) => d.kind == 'videoinput');
      if (has == hasCam) return;
      hasCam = has;
      changed();
    } catch (e) {
      debugPrint('cameras: $e');
    }
  }

  final ring = Rxn<CallRing>();
  ActiveCall? active;

  /// By the number of the call, then by the key of the device.
  final others = <String, Map<String, CallPeer>>{};
  final _links = <String, _Link>{};
  final _handled = <String>{};

  /// Calls that the user does not want. They are still there to come in later.
  final _declined = <String>{};
  String? myNode;
  int _last = 0;
  bool _started = false;
  Timer? _beat;
  Timer? _tone;

  // What this device sends.
  MediaStream? _micStream, camStream, screenStream;
  final myCam = RTCVideoRenderer(), _myScreen = RTCVideoRenderer();
  bool _myCamReady = false, _myScreenReady = false;
  bool micOn = true;

  /// The user hears nobody, and nobody hears the user.
  bool deaf = false;
  bool _micBefore = true;

  /// How this call sounds. Every call begins with what the settings say.
  SoundChoice sound = SoundChoice();
  bool get camOn => camStream != null;
  bool get screenOn => screenStream != null;
  bool screenSound = false;

  /// Whose screens the user watches. The user always chooses that, and nobody sends a picture that is not
  /// looked at.
  final watching = <String>{};

  /// Whose screen the user asked to control, and whose it controls now. That one is not watched meanwhile:
  /// the session shows it.
  String? asks, controls;
  String _controlId = '';
  CallPlace? _controlPlace;
  Timer? _askEnd;

  /// Who wants to control this device, the first one on top.
  final wish = Rxn<ControlWish>();
  final _wishes = <ControlWish>[];

  /// Who may do it, and with which key.
  final given = <String, String>{};

  /// The chat that is on the screen.
  final openChat = Rxn<CallPlace>();

  ScreenQuality get quality =>
      ScreenQuality.from(bind.mainGetLocalOption(key: _optionQuality));

  void changed() => changes.value++;

  CallSign signOf(CallPlace? p) {
    final me = myNode;
    if (p == null || me == null) return CallSign.none;
    final there = inside(p).isNotEmpty;
    if (isActive(p)) return there ? CallSign.on : CallSign.waits;
    if (!there) return CallSign.none;
    return _declined.contains(callNumber(p, me)) ? CallSign.on : CallSign.waits;
  }

  /// The one of all these chats that says the most.
  CallSign signOfAll(Iterable<CallPlace> all) {
    var most = CallSign.none;
    for (final p in all) {
      final s = signOf(p);
      if (s == CallSign.waits) return s;
      if (s == CallSign.on) most = s;
    }
    return most;
  }

  Iterable<CallPlace> get rooms =>
      lanModel.status.value.rooms.map((r) => CallPlace.room(r.rid));

  Iterable<CallPlace> get everywhere => rooms.followedBy([
        for (final r in lanModel.status.value.groups)
          if (!r.over) CallPlace.room(r.rid),
        for (final d in linkModel.status.devices)
          if (d.node.isNotEmpty) CallPlace.device(d.node)
      ]);

  bool get supported => isWindows || isAndroid;

  void start() {
    if (_started || !supported) return;
    _started = true;
    () async {
      while (true) {
        try {
          // Also in the pocket, or a call would ring for the caller only. The core waits, so this costs
          // next to nothing.
          final r = await linkModel
              .ask({'op': 'signals', 'after': _last, 'wait': 10000});
          if (r['ok'] != true) {
            await Future.delayed(const Duration(seconds: 2));
            continue;
          }
          _last = r['last'] is int ? r['last'] : 0;
          for (final s in r['data'] is List ? r['data'] as List : const []) {
            await take(Json.from(s));
          }
        } catch (e) {
          debugPrint('calls: $e');
          await Future.delayed(const Duration(seconds: 1));
        }
      }
    }();
    Timer.periodic(const Duration(seconds: 2), (_) => _tidy());
    // Do not enumerate cameras at startup or while browsing text chats: calling
    // navigator.mediaDevices wakes up the entire WebRTC stack before any call.
    Timer.periodic(const Duration(seconds: 10),
        (_) => active == null ? null : lookForCam());
    if (isAndroid) WidgetsBinding.instance.addObserver(this);
    unawaited(askFastestRate());
    watchPip();
    FlutterWebRTCEvents.onScreenShareEnded(() => stopScreen());
  }

  bool _camWaits = false;

  /// Nobody holds a phone that is locked or in another app before the face. The voice and the shared
  /// screen go on, and the camera comes back with the app. The small window above other apps is not this.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && camOn) {
      _camWaits = true;
      toggleCam();
    } else if (state == AppLifecycleState.resumed && _camWaits) {
      _camWaits = false;
      if (active != null && !camOn) toggleCam();
    }
  }


  Future<String> _me() async =>
      myNode ??= (await linkModel.ask({'op': 'node'}))['node'] as String;

  // ---- what others say ----

  static CallKind _kindOf(dynamic k) =>
      CallKind.values.firstWhereOrNull((v) => v.name == k) ?? CallKind.audio;

  @visibleForTesting
  Future<void> take(Json s) async {
    final node = '${s['node'] ?? ''}';
    if (s['v'] is! Map || node.isEmpty) return;
    final v = Json.from(s['v']);
    final me = await _me();
    final rid = v['room'] is String ? v['room'] as String : null;
    final place = rid == null ? CallPlace.device(node) : CallPlace.room(rid);
    final call = callNumber(place, me);
    // Somebody who is not in the room has nothing to say about its calls.
    final room = rid == null ? null : lanModel.status.value.room(rid);
    // Whoever was taken out of it may still say that it hung up.
    if (rid != null &&
        v['t'] != 'bye' &&
        (room == null || room.over || !room.members.any((m) => m.node == node))) {
      return;
    }
    switch (v['t']) {
      case 'here':
        await _here(place, call, node, v, s['id'] as String?);
      case 'bye':
        _left(call, node);
      case 'no':
        if (active?.number == call && !place.isRoom) {
          showToast(translate(v['why'] == 'busy' ? 'call-busy' : 'call-declined'));
          await leave(tell: false);
        }
      case 'sdp':
        if (active?.number == call && v['to'] == active?.visit) {
          await _links[node]?.takeDescription(v);
        }
      case 'control-ask':
        if (active?.number == call) _wished(node);
      case 'control':
        if (active?.number == call) await _answered(node, v);
      case 'control-over':
        if (active?.number == call) takeBack(node);
      case 'again':
        if (active?.number == call && v['to'] == active?.visit) {
          _links[node]?.again();
        }
    }
  }

  String _nameOf(String node, String? id, Json v, String? rid) {
    final member = rid == null
        ? null
        : lanModel.status.value
            .room(rid)
            ?.members
            .firstWhereOrNull((m) => m.node == node);
    if (member != null && member.name.isNotEmpty) return memberName(member);
    final known = linkModel.status.devices
        .firstWhereOrNull((d) => d.node == node || d.id == id);
    if (known != null) return known.title;
    // Not a device of the list, but a member of some room.
    final met = lanModel.status.value.all
        .expand((r) => r.members)
        .where((m) => m.node == node && m.name.isNotEmpty)
        .firstOrNull;
    if (met != null) return met.name;
    final said = '${v['name'] ?? ''}'.trim();
    return said.isEmpty ? (id ?? '?') : said.characters.take(40).string;
  }

  Future<void> _here(CallPlace place, String call, String node, Json v,
      String? id) async {
    final visit = '${v['visit']}';
    final all = others.putIfAbsent(call, () => {});
    final was = all[node];
    final peer = was != null && was.visit == visit
        ? was
        : all[node] = CallPeer(node, _nameOf(node, id, v, place.rid), visit);
    // It started again, and whatever it had before is over.
    if (was != null && was != peer && active?.number == call) takeBack(node);
    peer
      ..seen = DateTime.now()
      ..mic = v['mic'] == true
      ..cam = v['cam'] == true
      ..deaf = v['deaf'] == true
      ..screen = v['screen'] == true
      ..lends = v['lends'] == true;
    final watched = v['watch'] is List && (v['watch'] as List).contains(myNode);
    final looksNow = watched != peer.watches;
    peer.watches = watched;
    if (!peer.screen && watching.remove(node) && active?.number == call) {
      // Or the next sharing would come without a question.
      unawaited(_say(node, _hereNote()));
    }
    if (looksNow && active?.number == call) {
      _shareOut();
    }
    if (active?.number == call) {
      active!.rings = false;
      active!.together ??= DateTime.now();
      _stopTone();
      final link = _links[node];
      if (link == null || link.theirVisit != visit) {
        await link?.close();
        final l = _links[node] = _Link(this, node, visit, myNode!);
        _shareOut();
        // The other one may not know yet that this one is in it.
        await _say(node, _hereNote());
        unawaited(l.open());
      }
    } else if (v['ring'] == true) {
      final key = '$call $visit';
      if (!_handled.contains(key) && ring.value?.key != key) {
        _ringNow(CallRing(place, call, node, peer.name, _kindOf(v['kind']), key));
      }
    }
    changed();
  }

  /// All who look share what this device can send.
  void _shareOut() {
    for (final l in _links.values) {
      l.send();
    }
  }

  void _left(String call, String node) {
    others[call]?.remove(node);
    watching.remove(node);
    if (active?.number == call) {
      takeBack(node);
      if (asks == node) _askDone();
    }
    if (others[call]?.isEmpty ?? false) {
      others.remove(call);
      _declined.remove(call);
    }
    if (active?.number == call) {
      _links.remove(node)?.close();
      _shareOut();
      if (!active!.place.isRoom) {
        showToast(translate('call-ended'));
        leave(tell: false);
      }
    }
    final r = ring.value;
    if (r != null && r.call == call && !others.containsKey(call)) {
      _endRing();
      notifyUser(r.name, translate('call-missed'), () => openPlace(r.place));
    }
    changed();
  }

  DateTime _tidied = DateTime.now();

  void _tidy() {
    final now = DateTime.now();
    // This device slept, and heard nobody meanwhile. That says nothing about the others.
    final slept = now.difference(_tidied);
    _tidied = now;
    if (slept > const Duration(seconds: 7)) {
      for (final p in others.values.expand((all) => all.values)) {
        p.seen = p.seen.add(slept);
      }
    }
    for (final call in others.keys.toList()) {
      for (final p in others[call]!.values.toList()) {
        final talks = active?.number == call && _links.containsKey(p.node);
        if (now.difference(p.seen) > (talks ? goneInCall : gone)) _left(call, p.node);
      }
    }
    final r = ring.value;
    if (r != null && now.difference(r.since) > ringing) {
      _handled.add(r.key);
      _endRing();
    }
    final a = active;
    if (a != null && !a.place.isRoom && a.together == null && now.difference(a.since) > ringing) {
      showToast(translate('call-no-answer'));
      leave();
    }
    for (final w in _wishes.toList()) {
      if (now.difference(w.since) > deciding) refuseControl(w.node);
    }
    for (final l in _links.values.toList()) {
      l.look();
    }
  }

  // ---- ringing ----

  void _ringNow(CallRing r) {
    ring.value = r;
    final there = r.place.isRoom ? lanModel.status.value.room(r.place.rid!) : null;
    final what = translate(!r.place.isRoom
        ? 'call-${r.kind.name}'
        : there?.isGroup ?? false
            ? 'call-in-group'
            : 'call-in-room');
    final room = there?.name;
    notifyUser(room ?? r.name, room == null ? what : '${r.name}: $what',
        () => showCallRing());
    showCallRing();
    _startTone(coming: true);
  }

  void _endRing() {
    ring.value = null;
    _stopTone();
    hideCallRing();
  }

  void _startTone({required bool coming}) {
    _stopTone();
    if (isAndroid) {
      gFFI.invokeMethod('call_ring', coming);
    } else if (coming) {
      sound() => bind.mainSetCommon(key: 'sound', value: '');
      _tone = Timer.periodic(const Duration(milliseconds: 2500), (_) => sound());
    }
  }

  void _stopTone() {
    _tone?.cancel();
    _tone = null;
    if (isAndroid) gFFI.invokeMethod('call_ring', false);
  }

  Future<void> accept({bool video = false}) async {
    final r = ring.value;
    if (r == null) return;
    _handled.add(r.key);
    _endRing();
    openPlace(r.place);
    await join(r.place, video ? CallKind.video : CallKind.audio);
  }

  void decline() {
    final r = ring.value;
    if (r == null) return;
    _handled.add(r.key);
    _declined.add(r.call);
    _endRing();
    if (!r.place.isRoom) _say(r.node, {'t': 'no'});
  }

  // ---- being in a call ----

  bool isActive(CallPlace p) => active?.place == p;

  /// Who is in the call of this place, without this device.
  List<CallPeer> inside(CallPlace p) {
    final me = myNode;
    if (me == null) return const [];
    return others[callNumber(p, me)]?.values.toList() ?? const [];
  }

  _Link? _linkOf(String node) => _links[node];
  RTCVideoRenderer? camOf(String node) => _linkOf(node)?.cam;
  RTCVideoRenderer? screenOf(String node) => _linkOf(node)?.screen;
  bool isConnected(String node) => _linkOf(node)?.connected ?? false;

  /// Who shares a screen now.
  List<CallPeer> get sharers {
    final a = active;
    return a == null ? const [] : inside(a.place).where((p) => p.screen).toList();
  }

  /// The ones that the user watches.
  List<CallPeer> get screens => sharers
      .where((p) =>
          watching.contains(p.node) &&
          p.node != controls &&
          screenOf(p.node) != null)
      .toList();

  /// Whose cameras are there.
  List<CallPeer> get cams {
    final a = active;
    return a == null
        ? const []
        : inside(a.place).where((p) => p.cam && camOf(p.node) != null).toList();
  }

  /// How many pictures there are: screens, also the ones that the user may still look at, and cameras.
  int get pictures =>
      active == null ? 0 : sharers.length + cams.length + (camOn ? 1 : 0);

  void watch(String node, bool on) {
    on ? watching.add(node) : watching.remove(node);
    _stateChanged();
  }

  // ---- controlling what another one shares ----

  /// Asks the one who shares. The session begins when that one allows it.
  void askControl(String node) {
    final p = others[active?.number]?[node];
    if (p == null || asks != null || controls != null) return;
    if (!p.lends) return showToast(translate('control-too-old'));
    asks = node;
    _askEnd = Timer(deciding + const Duration(seconds: 8), () {
      if (asks == node) showToast(translate('control-no-answer'));
      _askDone();
    });
    _say(node, {'t': 'control-ask'});
    changed();
  }

  void _askDone() {
    _askEnd?.cancel();
    asks = null;
    changed();
  }

  void cancelAsk() {
    final node = asks;
    if (node == null) return;
    _say(node, {'t': 'control-over'});
    _askDone();
  }

  Future<void> _answered(String node, Json v) async {
    final yes = v['ok'] == true, id = '${v['id'] ?? ''}', key = '${v['key'] ?? ''}';
    if (asks != node) {
      // Too late, the user does not want it any more.
      if (yes && controls != node) await _say(node, {'t': 'control-over'});
      return;
    }
    _askDone();
    if (!yes || id.isEmpty || key.isEmpty) {
      showToast(translate(yes ? 'control-failed' : 'control-refused'));
      return;
    }
    controls = node;
    _controlId = id;
    _controlPlace = active!.place;
    _stateChanged();
    unawaited(openControl(id, key));
  }

  /// The session was closed, or the user does not want it any more. Back to the chat.
  void controlOver([String? id]) {
    final node = controls, place = _controlPlace;
    if (node == null || id != null && !sameDevice(id, _controlId)) return;
    controls = null;
    if (active != null && active!.place == place) {
      _say(node, {'t': 'control-over'});
      _stateChanged();
    }
    if (id != null && place != null) backToCall(place);
  }

  /// The number may come with spaces, or with a way to the device behind it.
  static bool sameDevice(String a, String b) {
    String plain(String s) => s.replaceAll(' ', '').split(RegExp(r'[/@]')).first;
    return plain(a) == plain(b);
  }

  void _wished(String node) {
    final p = others[active?.number]?[node];
    if (p == null) return;
    if (!screenOn) {
      _say(node, {'t': 'control', 'ok': false});
      return;
    }
    if (_wishes.any((w) => w.node == node)) return;
    if (given.containsKey(node)) takeBack(node);
    _wishes.add(ControlWish(node, p.name));
    _nextWish();
    notifyUser(p.name, translate('control-wish'), showControlWish,
        event: true, open: true);
  }

  void _nextWish() {
    final next = _wishes.firstOrNull;
    if (wish.value == next) return;
    wish.value = next;
    next == null ? hideControlWish() : showControlWish();
  }

  void _wishDone(String node) {
    _wishes.removeWhere((w) => w.node == node);
    _nextWish();
  }

  void refuseControl(String node) {
    _wishDone(node);
    _say(node, {'t': 'control', 'ok': false});
  }

  Future<void> allowControl(String node) async {
    _wishDone(node);
    final dice = Random.secure();
    final key = given[node] =
        List.generate(32, (_) => dice.nextInt(16).toRadixString(16)).join();
    changed();
    var ready = false;
    try {
      if (isAndroid) {
        // What takes the sessions runs only while the device is shared. Now it is for this one alone.
        final runs = await gFFI.invokeMethodWithResult<bool>('call_control');
        if (runs != true) await bind.mainStopService();
        await gFFI.invokeMethod('call_control', true);
      }
      for (var i = 0; i < 24 && !ready && given[node] == key; i++) {
        if (i > 0) await Future.delayed(const Duration(milliseconds: 300));
        ready = (await _lend(node, key, first: true))['ready'] == true;
      }
    } catch (e) {
      debugPrint('control: $e');
    }
    if (given[node] != key) return;
    if (!ready) {
      takeBack(node);
      showToast(translate('control-failed'));
      await _say(node, {'t': 'control', 'ok': false});
      return;
    }
    await _say(node, {
      't': 'control',
      'ok': true,
      'id': await bind.mainGetMyId(),
      'key': key,
    });
    if (isAndroid && !gFFI.serverModel.inputOk) offerControlDialog(gFFI);
  }

  /// The core lets go by itself when this is not said again and again.
  Future<Json> _lend(String node, String key, {bool first = false}) => linkModel
      .ask({'op': 'let-in', 'node': node, 'key': key, if (first) 'first': true});

  /// Nobody controls this device in the call any more, or only that one does not.
  void takeBack([String? node]) {
    for (final n in _wishes.map((w) => w.node).toList()) {
      if (node == null || n == node) _wishDone(n);
    }
    final all = node == null ? given.keys.toList() : [if (given.containsKey(node)) node];
    if (all.isEmpty) return;
    for (final n in all) {
      given.remove(n);
      linkModel.ask({'op': 'let-in', 'node': n});
    }
    if (isAndroid && given.isEmpty) gFFI.invokeMethod('call_control', false);
    changed();
  }

  bool isWatched(String byNode) =>
      others[active?.number]?[byNode]?.watches ?? false;

  Iterable<String> _targets(CallPlace p) => p.isRoom
      ? (lanModel.status.value.room(p.rid!)?.members ?? const <LanMember>[])
          .where((m) => !m.me && m.node.isNotEmpty)
          .map((m) => m.node)
      : [p.node!];

  Json _hereNote() {
    final a = active!;
    return {
      't': 'here',
      'visit': a.visit,
      'kind': a.kind.name,
      if (a.rings) 'ring': true,
      'mic': micOn,
      if (deaf) 'deaf': true,
      'cam': camOn,
      'screen': screenOn || _changesShare,
      if (screenOn) 'lends': true,
      if (watching.any((n) => n != controls))
        'watch': watching.where((n) => n != controls).toList(),
    };
  }

  Future<Json> _say(String node, Json note) {
    final rid = active?.place.rid;
    return linkModel.ask({
      'op': 'signal',
      'node': node,
      'v': {...note, if (rid != null) 'room': rid},
    });
  }

  void _sayToAll() {
    final a = active;
    if (a == null) return;
    final note = _hereNote();
    // One that is off takes seconds to answer nothing. Asking it again meanwhile would keep all threads
    // of a phone busy, and those that are there could not come through.
    for (final n in {..._targets(a.place), ...?others[a.number]?.keys}) {
      if (!_asked.add(n)) continue;
      _say(n, note).whenComplete(() => _asked.remove(n));
    }
  }

  final _asked = <String>{};

  /// Starts the call of this place, or comes into the one that is there. Returns an error message or null.
  Future<String?> join(CallPlace place, CallKind kind, {bool sound = true}) async {
    if (active?.place == place) return null;
    if (active != null) await leave();
    controls = null;
    final me = await _me();
    final number = callNumber(place, me);
    if (ring.value?.call == number) {
      _handled.add(ring.value!.key);
      _endRing();
    }
    _declined.remove(number);
    if (kind == CallKind.video) {
      await lookForCam();
      if (!hasCam) kind = CallKind.audio;
    }
    this.sound = SoundChoice.saved();
    deaf = false;
    // Listening and watching work without one.
    _micStream = await _openMic();
    if (_micStream == null) showToast(translate('no-microphone'));
    micOn = _micStream != null;
    await _holdAndroid();
    final alone = inside(place).isEmpty;
    final a = active = ActiveCall(place, number, kind, alone);
    if (kind == CallKind.video) await _openCam();
    showCallBar();
    changed();
    if (!place.isRoom && alone) {
      final r = await _say(place.node!, _hereNote());
      if (r['ok'] != true && active == a) {
        await leave(tell: false);
        final e = r['error'];
        return translate(e == 'call-too-old' ? 'call-too-old' : 'call-offline');
      }
      _startTone(coming: false);
    } else {
      _sayToAll();
    }
    _beat?.cancel();
    _beat = Timer.periodic(beat, (_) {
      _sayToAll();
      given.forEach(_lend);
    });
    for (final p in inside(place)) {
      a.together ??= DateTime.now();
      _links[p.node] ??= _Link(this, p.node, p.visit, me)..open();
    }
    if (isAndroid && this.sound.speaker.isEmpty) {
      Helper.setSpeakerphoneOnButPreferBluetooth().ignore();
    }
    this.sound.useSpeaker().ignore();
    changed();
    return null;
  }

  /// From the card of a shared screen, by somebody who is not in the call yet.
  Future<String?> joinAndWatch(CallPlace place, String node) async {
    final e = await join(place, CallKind.audio);
    if (e == null && inside(place).any((p) => p.node == node && p.screen)) {
      watch(node, true);
    }
    return e;
  }

  Future<MediaStream?> _openMic() async {
    try {
      final s = await navigator.mediaDevices
          .getUserMedia({'audio': sound.micWish, 'video': false});
      sound.apply().ignore();
      return s;
    } catch (e) {
      debugPrint('microphone: $e');
      return null;
    }
  }

  /// Another sound for this call.
  Future<void> useSound(SoundChoice now) async {
    final was = sound;
    sound = now;
    if (active == null) return;
    if (was.mic != now.mic || was.micWish['noiseSuppression'] != now.micWish['noiseSuppression']) {
      final old = _micStream;
      final s = await _openMic();
      if (s != null) {
        _micStream = s;
        _applyMic();
        await _each((l) => l.send());
        await _stopStream(old);
      } else {
        showToast(translate('no-microphone'));
      }
    } else {
      now.apply().ignore();
    }
    if (was.speaker != now.speaker) await now.useSpeaker();
    if (was.camera != now.camera && camOn) {
      await toggleCam();
      await toggleCam();
    }
    if (was.bitrate != now.bitrate) {
      await _each((l) => l.send());
    }
    applyVolumes();
    changed();
  }

  /// How loud every other one is.
  void applyVolumes() {
    for (final l in _links.values) {
      l.applyVolume();
    }
  }

  /// Nothing to hear and nothing to say, or both as before.
  void toggleDeaf() {
    deaf = !deaf;
    if (deaf) {
      _micBefore = micOn;
      micOn = false;
    } else {
      micOn = _micBefore && _micStream != null;
    }
    _applyMic();
    applyVolumes();
    _stateChanged();
  }

  Future<void> leave({bool tell = true}) async {
    final a = active;
    if (a == null) return;
    _beat?.cancel();
    _stopTone();
    if (tell) {
      for (final n in {..._targets(a.place), ...?others[a.number]?.keys}) {
        _say(n, {'t': 'bye'});
      }
    }
    active = null;
    _camWaits = false;
    watching.clear();
    takeBack();
    _askDone();
    leaveCallStage();
    hideCallBar();
    if (!a.place.isRoom) others.remove(a.number);
    final links = _links.values.toList();
    _links.clear();
    changed();
    for (final l in links) {
      await l.close();
    }
    for (final s in [_micStream, camStream, screenStream]) {
      await _stopStream(s);
    }
    _micStream = camStream = screenStream = null;
    if (_myCamReady) myCam.srcObject = null;
    if (_myScreenReady) _myScreen.srcObject = null;
    screenSound = false;
    SoundChoice.release().ignore();
    if (isAndroid) {
      gFFI.invokeMethod('call_service', '');
      WebRTC.invokeMethod('screenAudioMicMuted', {'muted': false}).ignore();
    }
    changed();
  }

  /// Android wants to know what a call uses while the app is behind another one.
  Future<void> _holdAndroid({bool? screen}) async {
    if (!isAndroid) return;
    await gFFI.invokeMethod(
        'call_service',
        ['talk', if (_micStream != null) 'mic', if (camOn) 'camera', if (screen ?? screenOn) 'screen']
            .join(','));
  }

  static Future<void> _stopStream(MediaStream? s) async {
    if (s == null) return;
    for (final t in s.getTracks()) {
      try {
        await t.stop();
      } catch (e) {
        debugPrint('stop: $e');
      }
    }
    try {
      await s.dispose();
    } catch (e) {
      debugPrint('stop: $e');
    }
  }

  void _stateChanged() {
    changed();
    _sayToAll();
  }

  MediaStreamTrack? get _micTrack => _micStream?.getAudioTracks().firstOrNull;
  MediaStreamTrack? get _camTrack => camStream?.getVideoTracks().firstOrNull;
  MediaStreamTrack? get _screenTrack => screenStream?.getVideoTracks().firstOrNull;

  /// On Android the sound of the screen comes with the microphone.
  MediaStreamTrack? get _screenSoundTrack =>
      screenStream?.getAudioTracks().firstOrNull;

  void _applyMic() {
    final withScreen = isAndroid && screenOn && screenSound;
    _micTrack?.enabled = micOn || withScreen;
    _screenSoundTrack?.enabled = screenSound;
    if (isAndroid) {
      WebRTC.invokeMethod('screenAudioMicMuted',
          {'muted': withScreen && !micOn, 'screen': screenOn && !screenSound}).ignore();
    }
  }

  void toggleScreenSound() {
    screenSound = !screenSound;
    _applyMic();
    changed();
  }

  /// It is shared anew with other values. For those who watch it goes on.
  bool _changesShare = false;
  DesktopCapturerSource? _source;
  int _capturedFps = 0;

  /// Another size, speed or sound while the screen is shared already.
  Future<String?> changeShare(ScreenQuality how, bool sound) async {
    if (isWindows && how.fps > _capturedFps) {
      _changesShare = true;
      try {
        return await shareScreen(source: _source, how: how, sound: sound);
      } finally {
        _changesShare = false;
        if (!screenOn) {
          takeBack();
          _stateChanged();
        }
      }
    }
    await bind.mainSetLocalOption(key: _optionQuality, value: '$how');
    screenSound = sound;
    _applyMic();
    await _each((l) => l.send());
    changed();
    return null;
  }

  void toggleMic() {
    if (_micStream == null) return showToast(translate('no-microphone'));
    if (deaf) {
      // Who wants to talk wants to hear as well.
      _micBefore = true;
      return toggleDeaf();
    }
    micOn = !micOn;
    _applyMic();
    _stateChanged();
  }

  Future<void> _openCam() async {
    try {
      camStream = await navigator.mediaDevices.getUserMedia({
        'audio': false,
        'video': {
          if (sound.camera.isEmpty) 'facingMode': 'user',
          'mandatory': {
            'minWidth': '1280',
            'minHeight': '720',
            'minFrameRate': '24',
          },
          'optional': [
            if (sound.camera.isNotEmpty) {'sourceId': sound.camera}
          ],
        },
      });
      if (!_myCamReady) {
        await myCam.initialize();
        _myCamReady = true;
      }
      myCam.srcObject = camStream;
      await _holdAndroid();
    } catch (e) {
      debugPrint('camera: $e');
      final half = camStream;
      camStream = null;
      if (half != null) await _stopStream(half);
      showToast(translate('no-camera'));
    }
  }

  Future<void> toggleCam() async {
    if (!camOn && !hasCam) return;
    if (camOn) {
      final s = camStream;
      camStream = null;
      if (_myCamReady) myCam.srcObject = null;
      await _each((l) => l.send());
      await _stopStream(s);
    } else {
      await _openCam();
      await _each((l) => l.send());
    }
    _stateChanged();
  }

  Future<void> switchCam() async {
    final t = _camTrack;
    if (t != null) await Helper.switchCamera(t);
  }

  Future<void> _each(Future<void> Function(_Link) f) =>
      Future.wait(_links.values.map(f));

  /// Shares this screen, or one window. [source] is only for Windows. [asked]: Android has said yes
  /// already. Returns an error message or null.
  Future<String?> shareScreen(
      {DesktopCapturerSource? source,
      required ScreenQuality how,
      required bool sound,
      bool asked = false}) async {
    await bind.mainSetLocalOption(key: _optionQuality, value: '$how');
    if (screenOn) await stopScreen();
    try {
      if (isAndroid) {
        if (!asked && !await Helper.requestCapturePermission()) return null;
        // Android 14 wants to see that somebody shares before the picture begins.
        await _holdAndroid(screen: true);
      }
      screenSound = sound;
      _source = source;
      _capturedFps = how.fps;
      // The sound comes along always, so that it can be turned on later.
      screenStream = await navigator.mediaDevices.getDisplayMedia({
        'audio': true,
        'video': source == null
            ? true
            : {
                'deviceId': {'exact': source.id},
                'mandatory': {'frameRate': how.fps.toDouble()},
              },
      });
    } catch (e) {
      debugPrint('screen: $e');
      screenStream = null;
      screenSound = false;
      return translate('screen-not-shared');
    }
    _applyMic();
    if (!_myScreenReady) {
      await _myScreen.initialize();
      _myScreenReady = true;
      // How large it is comes with the first picture, and changes when a window does.
      _myScreen.onResize = () => _each((l) => l.send());
    }
    _myScreen.srcObject = screenStream;
    await _each((l) => l.send());
    _stateChanged();
    return null;
  }

  /// The size of what is shared, once the first picture is there.
  Size? screenSize() => _myScreenReady && _myScreen.videoHeight > 0
      ? Size(_myScreen.videoWidth.toDouble(), _myScreen.videoHeight.toDouble())
      : null;

  Future<void> stopScreen() async {
    final s = screenStream;
    if (s == null) return;
    screenStream = null;
    screenSound = false;
    if (!_changesShare) takeBack();
    if (_myScreenReady) _myScreen.srcObject = null;
    _applyMic();
    await _each((l) => l.send());
    await _stopStream(s);
    await _holdAndroid();
    _stateChanged();
  }

  /// The user wants to see where the call is.
  void openPlace(CallPlace p) => openCallPlace(p);
}

final callModel = CallModel();

/// What the engine of the calls says by itself.
class FlutterWebRTCEvents {
  static void onScreenShareEnded(VoidCallback f) {
    if (!isAndroid) return;
    FlutterWebRTCEventChannel.instance.handleEvents.stream.listen((e) {
      if (e.containsKey('onScreenShareEnded')) f();
    });
  }
}

/// The connection with one of the others. It always has the same four parts: voice, camera, screen, and
/// the sound of the screen. What is not sent is empty, so nothing is agreed anew when a camera goes on.
class _Link {
  static const _voice = 0, _cam = 1, _screen = 2, _music = 3;
  final CallModel m;
  final String node;
  final String theirVisit;
  final bool _offers;
  final String _number;
  RTCPeerConnection? _pc;
  List<RTCRtpTransceiver> _parts = [];
  final _streams = <MediaStream>[];
  RTCVideoRenderer? cam, screen;
  final _heard = <int, MediaStreamTrack>{};
  int _port = 0;
  bool connected = false, _closed = false, _answered = false;
  DateTime _tried = DateTime.now();
  DateTime? _lost;
  Future<void> _work = Future.value();

  _Link(this.m, this.node, this.theirVisit, String myNode)
      : _offers = myNode.compareTo(node) < 0,
        _number = m.active!.number;

  /// One thing after the other.
  Future<void> _do(Future<void> Function() f) => _work = _work.then((_) async {
        if (_closed) return;
        try {
          await f();
        } catch (e) {
          debugPrint('call with a device: $e');
        }
      });

  Future<Json> _say(Json v) => m._say(node, {...v, 'to': theirVisit});

  Future<void> open() => _do(() async {
        final r = await linkModel.ask({'op': 'call-open', 'node': node, 'call': _number});
        _port = r['port'] is int ? r['port'] : 0;
        if (_port == 0) return;
        final pc = await createPeerConnection({
          'iceServers': [],
          'sdpSemantics': 'unified-plan',
          'bundlePolicy': 'max-bundle',
          'rtcpMuxPolicy': 'require',
        });
        if (_closed) {
          await pc.dispose();
          return;
        }
        _pc = pc;
        pc.onTrack = _track;
        pc.onConnectionState = (s) {
          connected = s == RTCPeerConnectionState.RTCPeerConnectionStateConnected;
          _lost = connected ? null : (_lost ?? DateTime.now());
          m.changed();
        };
        if (_offers) {
          for (final kind in [
            RTCRtpMediaType.RTCRtpMediaTypeAudio,
            RTCRtpMediaType.RTCRtpMediaTypeVideo,
            RTCRtpMediaType.RTCRtpMediaTypeVideo,
            RTCRtpMediaType.RTCRtpMediaTypeAudio
          ]) {
            final s = await createLocalMediaStream('part${_streams.length}');
            _streams.add(s);
            _parts.add(await pc.addTransceiver(
                kind: kind,
                init: RTCRtpTransceiverInit(
                    direction: TransceiverDirection.SendRecv, streams: [s])));
          }
          await _send();
          await _offer();
        }
      });

  Future<void> _offer({bool again = false}) async {
    _tried = DateTime.now();
    final o = await _pc!.createOffer(again ? {'mandatory': {'IceRestart': true}, 'iceRestart': true} : {});
    await _pc!.setLocalDescription(o);
    _answered = false;
    await _say({'t': 'sdp', 'type': 'offer', 'sdp': withoutAddresses(o.sdp!)});
  }

  Future<void> takeDescription(Json v) => _do(() async {
        final pc = _pc;
        final sdp = v['sdp'], type = v['type'];
        if (pc == null || sdp is! String) return;
        if (type == 'answer') {
          if (!_offers || _answered) return;
          await pc.setRemoteDescription(RTCSessionDescription(
              withMusic(sdp, screenBits: m.sound.bitrate * 1000), 'answer'));
          _answered = true;
          await _lead();
          return;
        }
        if (_offers || type != 'offer') return;
        await pc.setRemoteDescription(RTCSessionDescription(
            withMusic(sdp, screenBits: m.sound.bitrate * 1000), 'offer'));
        if (_parts.isEmpty) {
          final parts = await pc.getTransceivers();
          parts.sort((a, b) => int.parse(a.mid).compareTo(int.parse(b.mid)));
          if (parts.length < 4) throw 'an offer with ${parts.length} parts';
          for (final p in parts) {
            final s = await createLocalMediaStream('part${_streams.length}');
            _streams.add(s);
            await p.setDirection(TransceiverDirection.SendRecv);
            await p.sender.setStreams([s]);
          }
          _parts = parts;
          await _send();
        }
        final a = await pc.createAnswer({});
        await pc.setLocalDescription(a);
        await _say({'t': 'sdp', 'type': 'answer', 'sdp': withoutAddresses(a.sdp!)});
        await _lead();
      });

  /// WebRTC finds the other device behind a port of this one.
  Future<void> _lead() async {
    final own = <String>{'127.0.0.1'};
    try {
      for (final n in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        own.addAll(n.addresses.map((a) => a.address));
      }
    } catch (e) {
      debugPrint('own addresses: $e');
    }
    var rank = 2130706431;
    for (final ip in own.take(12)) {
      await _pc!.addCandidate(RTCIceCandidate(
          'candidate:$rank 1 udp $rank $ip $_port typ host generation 0', '0', 0));
      rank -= 256;
    }
  }

  void _track(RTCTrackEvent e) {
    final part = int.tryParse(e.transceiver?.mid ?? '') ?? -1;
    if (part == _voice || part == _music) {
      _heard[part] = e.track;
      applyVolume();
    }
    if (part != _cam && part != _screen || e.streams.isEmpty) return;
    () async {
      final r = RTCVideoRenderer();
      await r.initialize();
      if (_closed) return r.dispose();
      await r.setSrcObject(stream: e.streams.first, trackId: e.track.id);
      final prev = part == _cam ? cam : screen;
      part == _cam ? cam = r : screen = r;
      if (prev != null && prev != r) {
        prev.dispose().ignore();
      }
      r.onResize = m.changed;
      r.onFirstFrameRendered = m.changed;
      m.changed();
    }();
  }

  void applyVolume() {
    final loud = m.deaf ? 0.0 : m.sound.others / 100 * PersonSound.of(node).part;
    for (final t in _heard.values) {
      Helper.setVolume(loud, t).ignore();
    }
  }

  /// Puts what this device sends now into the parts.
  Future<void> send() => _do(_send);

  Future<void> _send() async {
    if (_parts.length < 4) return;
    final seen = m.isWatched(node);
    final tracks = [
      m._micTrack,
      m._camTrack,
      seen ? m._screenTrack : null,
      seen ? m._screenSoundTrack : null
    ];
    for (var i = 0; i < 4; i++) {
      if (_parts[i].sender.track?.id == tracks[i]?.id) continue;
      await _parts[i].sender.replaceTrack(tracks[i]);
    }
    final screenAudioBits = m.sound.bitrate * 1000;
    final audioReserve = voiceBits + (tracks[_music] != null ? screenAudioBits : 0);
    if (tracks[_screen] != null) {
      final how = m.quality;
      final totalVideo = how.bitsFor(m.screenSize()?.shortestSide.round() ?? 0) ~/
          max(1, m._links.keys.where(m.isWatched).length);
      await _limit(_parts[_screen].sender,
          bits: max(500000, totalVideo - audioReserve),
          fps: how.fps,
          height: how.height);
    }
    if (tracks[_cam] != null) {
      await _limit(_parts[_cam].sender,
          bits: max(250000, 2500000 ~/ max(1, m._links.length)), fps: 30);
    }
    for (final (i, bits) in [(_voice, voiceBits), (_music, screenAudioBits)]) {
      if (tracks[i] != null) await _soundFirst(_parts[i].sender, bits);
    }
    assert(_voice == 0 && _music == 3);
  }

  Future<void> _soundFirst(RTCRtpSender s, int bits) async {
    try {
      final p = s.parameters;
      final all = p.encodings;
      if (all == null || all.isEmpty) return;
      all.first
        ..minBitrate = min(minAudioBits, bits)
        ..maxBitrate = bits
        ..priority = RTCPriorityType.high
        ..networkPriority = RTCPriorityType.high;
      await s.setParameters(p);
    } catch (e) {
      debugPrint('quality of the sound: $e');
    }
  }

  Future<void> _limit(RTCRtpSender s,
      {required int bits, required int fps, int height = 0}) async {
    try {
      final p = s.parameters;
      final all = p.encodings;
      if (all == null || all.isEmpty) return;
      all.first
        ..maxBitrate = bits
        ..maxFramerate = fps
        ..priority = RTCPriorityType.low
        ..networkPriority = RTCPriorityType.low
        ..scaleResolutionDownBy =
            ScreenQuality.downBy(m.screenSize() ?? Size.zero, height);
      await s.setParameters(p);
    } catch (e) {
      debugPrint('quality: $e');
    }
  }

  /// The other one asks for a new try.
  void again() {
    if (_offers && !connected) _do(() => _offer(again: _answered));
  }

  /// A note may get lost, and a network may change.
  void look() {
    if (connected || _closed) return;
    final wait = DateTime.now().difference(_tried);
    if (wait < const Duration(seconds: 6)) return;
    _tried = DateTime.now();
    if (_pc == null) {
      open();
    } else if (_offers) {
      _do(() => _offer(again: _answered));
    } else {
      _say({'t': 'again'});
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    connected = false;
    linkModel.ask({'op': 'call-close', 'node': node, 'call': _number});
    for (final r in [cam, screen]) {
      try {
        r?.srcObject = null;
        await r?.dispose();
      } catch (e) {
        debugPrint('picture: $e');
      }
    }
    cam = screen = null;
    try {
      await _pc?.close();
      await _pc?.dispose();
      for (final s in _streams) {
        await s.dispose();
      }
    } catch (e) {
      debugPrint('end of a call: $e');
    }
    _pc = null;
  }
}
