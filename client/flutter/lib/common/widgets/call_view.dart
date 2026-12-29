// What one sees of a call: the card of somebody who calls, the panel in a chat, and the shared screen
// beside the chat, over the whole screen, or in a small window that stays on top.

import 'dart:async';
import 'dart:math';

import 'package:back_button_interceptor/back_button_interceptor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';

import '../../common.dart';
import '../../models/call_model.dart';
import '../../models/lan_model.dart';
import '../../models/link_model.dart';
import '../../models/sound_model.dart';
import '../../utils/tv.dart';
import 'device_messages.dart';
import 'glass.dart';
import 'screen_size.dart';
import 'sound_settings.dart';

const _green = Color(0xFF23A55A);
const _red = Color(0xFFE5484D);

/// Opens the chat to which a call belongs.
void openCallPlace(CallPlace p) {
  if (p.isRoom) return showRoomChat(p.rid!);
  final d = linkModel.status.devices.firstWhereOrNull((d) => d.node == p.node);
  if (d != null) showDeviceMessages(d.id);
}

String callPlaceName(CallPlace p) => p.isRoom
    ? lanModel.status.value.room(p.rid!)?.name ?? ''
    : linkModel.status.devices.firstWhereOrNull((d) => d.node == p.node)?.title ??
        callModel.inside(p).firstOrNull?.name ??
        '';

Widget _round(IconData icon, String tip, VoidCallback? onTap,
        {Color? color, Color? ink, double size = 42}) =>
    Tooltip(
      message: translate(tip),
      child: Material(
        color: color ?? Colors.white.withOpacity(0.14),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
              width: size,
              height: size,
              child: Icon(icon,
                  size: size * 0.5,
                  color: ink ??
                      (onTap == null ? Colors.white38 : Colors.white))),
        ),
      ),
    );

// ---- somebody calls ----

OverlayEntry? _ringCard;

OverlayState? get _overlay => globalKey.currentState?.overlay;

void hideCallRing() {
  _ringCard?.remove();
  _ringCard = null;
}

void showCallRing() {
  hideCallRing();
  final r = callModel.ring.value;
  if (r == null) return;
  _overlay?.insert(_ringCard = OverlayEntry(builder: (context) => _RingCard(r)));
}

class _RingCard extends StatelessWidget {
  final CallRing r;
  const _RingCard(this.r);

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final room = r.place.isRoom ? callPlaceName(r.place) : null;
    final answer = [
      (Icons.call_end_rounded, 'call-decline', _red, callModel.decline),
      if (r.kind == CallKind.video && callModel.hasCam)
        (Icons.videocam_rounded, 'call-join-video', _green,
            () => callModel.accept(video: true)),
      (Icons.call_rounded, 'call-join', _green, () => callModel.accept()),
    ];
    return Positioned.fill(
      child: Material(
        color: Colors.black54,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Container(
              margin: const EdgeInsets.all(24),
              padding: const EdgeInsets.fromLTRB(24, 28, 24, 22),
              decoration: BoxDecoration(
                  color: g.solid,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: g.border)),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                CircleAvatar(
                    radius: 34,
                    backgroundColor: g.accent,
                    child: Icon(
                        r.kind == CallKind.video
                            ? Icons.videocam_rounded
                            : r.kind == CallKind.screen
                                ? Icons.screen_share_rounded
                                : Icons.call_rounded,
                        size: 34,
                        color: Colors.white)),
                const SizedBox(height: 16),
                Text(room ?? r.name,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 19, fontWeight: FontWeight.w700, color: g.text)),
                const SizedBox(height: 4),
                Text(
                    room == null
                        ? translate('call-${r.kind.name}')
                        : '${r.name}: ${translate(lanModel.status.value.room(r.place.rid!)?.isGroup ?? false ? 'call-in-group' : 'call-in-room')}',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 14, color: g.textDim)),
                const SizedBox(height: 24),
                Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      for (final a in answer)
                        Expanded(
                          // The word below belongs to the button.
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: a.$4,
                            child: Column(children: [
                              _round(a.$1, a.$2, a.$4, color: a.$3, size: 58),
                              const SizedBox(height: 8),
                              Text(translate(a.$2),
                                  textAlign: TextAlign.center,
                                  style:
                                      TextStyle(fontSize: 13, color: g.text)),
                            ]),
                          ),
                        ),
                    ]),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

// ---- somebody wants to control this device ----

OverlayEntry? _wishCard;

void hideControlWish() {
  _wishCard?.remove();
  _wishCard = null;
}

void showControlWish() {
  hideControlWish();
  final w = callModel.wish.value;
  if (w == null) return;
  _overlay?.insert(
      _wishCard = OverlayEntry(builder: (context) => _WishCard(w)));
}

class _WishCard extends StatelessWidget {
  final ControlWish w;
  const _WishCard(this.w);

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Positioned.fill(
      child: Material(
        color: Colors.black54,
        child: Center(
          // The app may be a small window at the moment.
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Container(
              width: min(400, max(300, MediaQuery.of(context).size.width - 32)),
              margin: const EdgeInsets.all(12),
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
              decoration: BoxDecoration(
                  color: g.solid,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: g.border)),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                CircleAvatar(
                    radius: 30,
                    backgroundColor: g.accent,
                    child: const Icon(Icons.mouse_rounded,
                        size: 30, color: Colors.white)),
                const SizedBox(height: 14),
                Text(w.name,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                        color: g.text)),
                const SizedBox(height: 4),
                Text(translate('control-wish'),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 14.5, color: g.text)),
                const SizedBox(height: 10),
                Text(translate('control-wish-tip'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 13, height: 1.4, color: g.textDim)),
                const SizedBox(height: 20),
                Row(children: [
                  for (final (i, (text, color, tap)) in [
                    ('call-decline', _red, callModel.refuseControl),
                    ('control-allow', _green, callModel.allowControl),
                  ].indexed) ...[
                    if (i > 0) const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                            backgroundColor: color,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 13)),
                        onPressed: () => tap(w.node),
                        child: Text(translate(text)),
                      ),
                    ),
                  ]
                ]),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens the session with the device that lets this one control it.
Future<void> openControl(String id, String key) async {
  await _closeStage();
  if (!isDesktop) closeChat();
  final context = globalKey.currentContext;
  if (context == null || !context.mounted) return;
  // As a password of somebody else, which is not saved.
  await connect(context, id, password: key, isSharedPassword: true);
}

/// The session is closed, and the call went on meanwhile.
Future<void> backToCall(CallPlace p) async {
  if (isDesktop) await windowOnTop(null);
  if (callModel.openChat.value != p) openCallPlace(p);
}

// ---- in the chat ----

/// The buttons in the title of a chat that begin a call.
class CallButtons extends StatelessWidget {
  final CallPlace place;
  final void Function(String?) tell;
  const CallButtons(this.place, this.tell, {super.key});

  @override
  Widget build(BuildContext context) => Obx(() {
        callModel.changes.value;
        if (!callModel.supported || callModel.isActive(place)) {
          return const SizedBox.shrink();
        }
        go(CallKind k) async => tell(await callModel.join(place, k));
        return Row(mainAxisSize: MainAxisSize.min, children: [
          GlassIconButton(
              icon: Icons.call_rounded,
              iconSize: 18,
              tooltip: translate('call-audio'),
              onPressed: () => go(CallKind.audio)),
          GlassIconButton(
              icon: Icons.videocam_rounded,
              iconSize: 19,
              tooltip: translate(callModel.hasCam ? 'call-video' : 'camera-none'),
              onPressed:
                  callModel.hasCam ? () => go(CallKind.video) : null),
          GlassIconButton(
              icon: Icons.screen_share_rounded,
              iconSize: 18,
              tooltip: translate('share-screen'),
              onPressed: () => chooseScreen(place, tell)),
        ]);
      });
}

/// Leads into a call that is under way, wherever its room or device is shown. A call that one did not take
/// at first is found again here.
class CallStrip extends StatelessWidget {
  final CallPlace place;
  final EdgeInsetsGeometry margin;
  const CallStrip(this.place,
      {super.key, this.margin = const EdgeInsets.fromLTRB(12, 4, 12, 6)});

  @override
  Widget build(BuildContext context) => Obx(() {
        callModel.changes.value;
        final all = callModel.inside(place), mine = callModel.isActive(place);
        if (all.isEmpty && !mine) return const SizedBox.shrink();
        final g = Glass.of(context);
        return Container(
          margin: margin,
          padding: const EdgeInsets.fromLTRB(12, 5, 6, 5),
          decoration: BoxDecoration(
              color: _green.withOpacity(0.16),
              borderRadius: BorderRadius.circular(12)),
          child: Row(children: [
            const Icon(Icons.graphic_eq_rounded, size: 20, color: _green),
            const SizedBox(width: 8),
            Expanded(
                child: Text(
                    [
                      translate('call-going-on'),
                      if (all.isNotEmpty) all.map((p) => p.name).join(', ')
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: g.text))),
            const SizedBox(width: 8),
            FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: _green,
                  foregroundColor: Colors.white,
                  visualDensity: VisualDensity.compact),
              onPressed: () async {
                openCallPlace(place);
                if (mine) return;
                final e = await callModel.join(place, CallKind.audio);
                if (e != null) showToast(e);
              },
              child: Text(translate(mine ? 'call-show' : 'call-join')),
            ),
          ]),
        );
      });
}

/// A call that is under way, or the one that this device is in.
class CallPanel extends StatelessWidget {
  final CallPlace place;
  final void Function(String?) tell;

  /// Who is there and the buttons beside each other, so that the chat below has more room.
  final bool flat;
  const CallPanel(this.place, this.tell, {super.key, this.flat = false});

  @override
  Widget build(BuildContext context) => Obx(() {
        callModel.changes.value;
        final all = callModel.inside(place);
        if (callModel.isActive(place)) return _inside(context, all);
        if (all.isEmpty) return const SizedBox.shrink();
        final g = Glass.of(context);
        final shares = all.where((p) => p.screen).toList();
        final strip = Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
          decoration: BoxDecoration(
              color: _green.withOpacity(0.16),
              borderRadius: BorderRadius.circular(14)),
          child: Row(children: [
            const Icon(Icons.graphic_eq_rounded, color: _green),
            const SizedBox(width: 10),
            Expanded(
                child: Text(
                    '${translate('call-going-on')}\n${all.map((p) => p.name).join(', ')}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, height: 1.35, color: g.text))),
            const SizedBox(width: 8),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: _green),
              onPressed: () async =>
                  tell(await callModel.join(place, CallKind.audio)),
              child: Text(translate('call-join'),
                  style: const TextStyle(color: Colors.white)),
            ),
          ]),
        );
        if (shares.isEmpty) return strip;
        // One press leads into the call and to the screen.
        return Column(mainAxisSize: MainAxisSize.min, children: [
          strip,
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: SizedBox(
              height: 180,
              child: PictureRow([
                for (final p in shares)
                  _shares(p,
                      () async => tell(await callModel.joinAndWatch(place, p.node)))
              ], part: flat ? 0.4 : 0.86),
            ),
          ),
        ]);
      });

  Widget _inside(BuildContext context, List<CallPeer> all) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
          color: const Color(0xFF1B2333), borderRadius: BorderRadius.circular(16)),
      child: flat
          ? Row(children: [
              Expanded(child: _people(all)),
              const SizedBox(width: 12),
              Flexible(
                  child: Align(
                      alignment: Alignment.centerRight,
                      heightFactor: 1,
                      child: CallControls(tell, size: 38))),
            ])
          : Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                  padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
                  child: _people(all)),
              CallControls(tell),
            ]),
    );
  }

  Widget _people(List<CallPeer> all) => Wrap(
          spacing: 4,
          runSpacing: 2,
          alignment: flat ? WrapAlignment.start : WrapAlignment.center,
          children: [
            if (all.isEmpty)
              Text(translate(place.isRoom ? 'call-alone' : 'call-ringing'),
                  style: const TextStyle(fontSize: 13, color: Colors.white70)),
            for (final p in all) _person(p),
          ]);

  /// A tap on somebody changes how loud they are.
  Widget _person(CallPeer p) {
    final own = PersonSound.of(p.node);
    return Tooltip(
      message: translate('person-volume'),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => showPersonSound(p.node, p.name),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (!callModel.isConnected(p.node))
              const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white70))
            else
              Icon(
                  p.deaf
                      ? Icons.headset_off_rounded
                      : p.mic
                          ? Icons.mic_rounded
                          : Icons.mic_off_rounded,
                  size: 15,
                  color: p.mic ? _green : Colors.white54),
            const SizedBox(width: 5),
            ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, color: Colors.white))),
            if (own.muted || own.volume != 100)
              Padding(
                padding: const EdgeInsets.only(left: 5),
                child: own.muted
                    ? const Icon(Icons.volume_off_rounded, size: 15, color: _red)
                    : Text('%${own.volume}',
                        style: const TextStyle(
                            fontSize: 11.5, color: Colors.white70)),
              ),
            if (callModel.given.containsKey(p.node))
              const Padding(
                  padding: EdgeInsets.only(left: 4),
                  child: Icon(Icons.mouse_rounded, size: 14, color: _red)),
            if (p.screen)
              const Padding(
                  padding: EdgeInsets.only(left: 4),
                  child: Icon(Icons.screen_share_rounded,
                      size: 14, color: Colors.white70)),
          ]),
        ),
      ),
    );
  }

}

Widget _label(String text) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
        color: Colors.black54, borderRadius: BorderRadius.circular(7)),
    child: Text(text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 12, color: Colors.white)));

class CallControls extends StatelessWidget {
  final void Function(String?) tell;
  final double size;
  const CallControls(this.tell, {super.key, this.size = 42});

  /// Beside each other as long as they stay large enough for a finger, else in two lines of the same
  /// length. Never one that is left over.
  static ({int row, double size}) fit(int many, double width, double size) {
    double at(int n) => (width - 7 * (n - 1)) / n;
    // A call with nothing on is always one line.
    if (at(many) >= (many <= 6 ? 30 : 34)) return (row: many, size: min(size, at(many)));
    final row = (many / 2).ceil();
    return (row: row, size: min(size, at(row)));
  }

  @override
  Widget build(BuildContext context) => Obx(() {
        callModel.changes.value;
        final m = callModel, place = m.active?.place;
        if (place == null) return const SizedBox.shrink();
        const off = Color(0x55FFFFFF);
        final all = <(IconData, String, VoidCallback?, Color?)>[
          (
            m.micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
            m.micOn ? 'call-mute' : 'call-unmute',
            m.toggleMic,
            m.micOn ? null : off
          ),
          (
            m.deaf ? Icons.headset_off_rounded : Icons.headset_rounded,
            m.deaf ? 'call-undeafen' : 'call-deafen',
            m.toggleDeaf,
            m.deaf ? _red : null
          ),
          (
            m.camOn ? Icons.videocam_rounded : Icons.videocam_off_rounded,
            m.camOn
                ? 'call-camera-off'
                : m.hasCam
                    ? 'call-camera-on'
                    : 'camera-none',
            m.camOn || m.hasCam ? m.toggleCam : null,
            m.camOn ? _green : null
          ),
          if (isAndroid && m.camOn)
            (Icons.cameraswitch_rounded, 'call-camera-turn', m.switchCam, null),
          (
            m.screenOn
                ? Icons.stop_screen_share_rounded
                : Icons.screen_share_rounded,
            m.screenOn ? 'share-screen-stop' : 'share-screen',
            () => m.screenOn ? m.stopScreen() : chooseScreen(place, tell),
            m.screenOn ? _green : null
          ),
          if (m.screenOn) ...[
            (
              m.screenSound
                  ? Icons.music_note_rounded
                  : Icons.music_off_rounded,
              m.screenSound ? 'screen-sound-off' : 'screen-sound-on',
              m.toggleScreenSound,
              m.screenSound ? _green : off
            ),
            (
              Icons.aspect_ratio_rounded,
              'screen-settings',
              () => chooseScreen(place, tell, running: true),
              null
            ),
          ],
          if (m.given.isNotEmpty)
            (Icons.mouse_rounded, 'control-take-back', () => m.takeBack(), _red),
          (Icons.tune_rounded, 'sound-and-picture', showCallSound, null),
          (Icons.call_end_rounded, 'call-leave', () => m.leave(), _red),
        ];
        return LayoutBuilder(builder: (context, box) {
          final f = fit(
              all.length, box.maxWidth.isFinite ? box.maxWidth : 9999, size);
          return Column(mainAxisSize: MainAxisSize.min, children: [
            for (var from = 0; from < all.length; from += f.row)
              Padding(
                padding: EdgeInsets.only(top: from == 0 ? 0 : 8),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  for (final (i, (icon, tip, tap, color))
                      in all.skip(from).take(f.row).indexed) ...[
                    if (i > 0) const SizedBox(width: 7),
                    _round(icon, tip, tap, size: f.size, color: color),
                  ]
                ]),
              ),
          ]);
        });
      });
}

/// Green while there is a call. It blinks as long as the user has not taken it.
class CallDot extends StatefulWidget {
  /// Looks at the model, so it is asked again with every change.
  final Iterable<CallPlace> Function() places;
  final EdgeInsetsGeometry margin;
  final double size;
  const CallDot(this.places,
      {super.key,
      this.margin = const EdgeInsets.only(right: 7),
      this.size = 9});

  @override
  State<CallDot> createState() => _CallDotState();
}

class _CallDotState extends State<CallDot> with SingleTickerProviderStateMixin {
  /// Only once there was a call.
  AnimationController? _blink;
  CallSign _was = CallSign.none;

  @override
  void dispose() {
    _blink?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Obx(() {
        callModel.changes.value;
        final sign = callModel.signOfAll(widget.places());
        if (sign == CallSign.none) {
          _was = sign;
          _blink?.stop();
          return const SizedBox.shrink();
        }
        final blink = _blink ??= AnimationController(
            vsync: this, duration: const Duration(milliseconds: 650), value: 1);
        if (sign != _was) {
          _was = sign;
          sign == CallSign.waits ? blink.repeat(reverse: true) : blink.value = 1;
        }
        return Padding(
          padding: widget.margin,
          child: Tooltip(
            message: translate('call-going-on'),
            child: FadeTransition(
              opacity: blink.drive(Tween(begin: 0.15, end: 1.0)),
              child: Container(
                  width: widget.size,
                  height: widget.size,
                  decoration: const BoxDecoration(
                      color: _green, shape: BoxShape.circle)),
            ),
          ),
        );
      });
}

/// Width by height as it is shown. The picture of a phone may lie on its side.
double _ratioOf(RTCVideoRenderer? r) =>
    r == null || r.videoWidth == 0 || r.videoHeight == 0
        ? 16 / 9
        : r.value.aspectRatio;

/// A screen or a camera of somebody else that is on this device now.
class CallSource {
  /// Says which one it is as long as the call goes on.
  final String id;
  final String name;
  final RTCVideoRenderer picture;
  const CallSource(this.id, this.name, this.picture);
}

/// Everything that the big picture and the small window can show, in the order of the boxes.
List<CallSource> callSources() => [
      for (final p in callModel.screens)
        CallSource('screen:${p.node}', p.name, callModel.screenOf(p.node)!),
      for (final p in callModel.cams)
        CallSource('cam:${p.node}', p.name, callModel.camOf(p.node)!),
    ];

Widget _box(List<Widget> parts) => ClipRRect(
    borderRadius: BorderRadius.circular(14),
    child: Stack(fit: StackFit.expand, children: [
      Container(color: Colors.black),
      ...parts,
    ]));

/// The card of a shared screen. Nothing comes before the button is pressed.
Widget _shares(CallPeer p, VoidCallback onTap) => _word(
    p, Icons.screen_share_rounded, 'call-screen', _green, 'screen-watch', onTap);

Widget _word(CallPeer p, IconData icon, String text, Color color,
        String button, VoidCallback onTap) =>
    _box([
      Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 30, color: color),
            const SizedBox(height: 8),
            Text('${p.name}\n${translate(text)}',
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 13, height: 1.4, color: Colors.white)),
            const SizedBox(height: 10),
            FilledButton(
                style: FilledButton.styleFrom(
                    backgroundColor: color, foregroundColor: Colors.white),
                onPressed: onTap,
                child: Text(translate(button))),
          ]),
        ),
      ),
    ]);

/// All screens and cameras of the call. They share the place in boxes. On a phone they keep their size
/// and stand in a row that scrolls.
class CallPictures extends StatelessWidget {
  final bool row;
  const CallPictures({super.key, this.row = false});

  @override
  Widget build(BuildContext context) => Obx(() {
        callModel.changes.value;
        final m = callModel;
        final all = <(double, Widget)>[
          for (final p in m.sharers)
            p.node == m.controls
                ? (16 / 9, _controlled(p))
                : m.watching.contains(p.node) && m.screenOf(p.node) != null
                ? (_ratioOf(m.screenOf(p.node)), _screen(p))
                : (16 / 9, _offer(p)),
          for (final p in m.cams)
            (
              _ratioOf(m.camOf(p.node)),
              _cam(m.camOf(p.node)!, p.name, id: 'cam:${p.node}')
            ),
          if (m.camOn)
            (
              _ratioOf(m.myCam),
              _cam(m.myCam, translate('call-me'), mirror: true)
            ),
        ];
        if (all.isEmpty) return const SizedBox.shrink();
        return row
            ? PictureRow([for (final (_, w) in all) w])
            : _grid(all);
      });

  Widget _name(String name) => Positioned(
      left: 10,
      top: 10,
      right: 54,
      child: Align(alignment: Alignment.topLeft, child: _label(name)));

  /// Somebody shares, and the user has not said yet whether to look.
  Widget _offer(CallPeer p) => _shares(p, () => callModel.watch(p.node, true));

  /// Its screen is in the session now.
  Widget _controlled(CallPeer p) => _word(p, Icons.mouse_rounded, 'control-here',
      _red, 'control-give-back', callModel.controlOver);

  /// The small window and the whole screen.
  Widget _larger(String id) => Positioned(
        right: 8,
        bottom: 8,
        child: Row(children: [
          _round(Icons.picture_in_picture_alt_rounded, 'screen-popup',
              () => _showStage(id, popup: true),
              size: 36, color: Colors.black54),
          const SizedBox(width: 8),
          _round(Icons.fullscreen_rounded, 'screen-full', () => _showStage(id),
              size: 36, color: Colors.black54),
        ]),
      );

  /// Without an [id] it is the own one, which nobody needs any larger.
  Widget _cam(RTCVideoRenderer r, String name,
          {String? id, bool mirror = false}) =>
      _box([
        GestureDetector(
            onTap: id == null ? null : () => _showStage(id),
            child: RTCVideoView(r,
                mirror: mirror,
                objectFit: row
                    ? RTCVideoViewObjectFit.RTCVideoViewObjectFitCover
                    : RTCVideoViewObjectFit.RTCVideoViewObjectFitContain)),
        _name(name),
        if (id != null) _larger(id),
      ]);

  Widget _screen(CallPeer p) => _box([
        GestureDetector(
            onTap: row ? () => _showStage('screen:${p.node}') : null,
            onDoubleTap: row ? null : () => _showStage('screen:${p.node}'),
            child: RTCVideoView(callModel.screenOf(p.node)!)),
        _name(p.name),
        Positioned(
          right: 8,
          top: 8,
          child: _round(Icons.close_rounded, 'screen-unwatch',
              () => callModel.watch(p.node, false),
              size: 32, color: Colors.black54),
        ),
        Positioned(
          left: 8,
          bottom: 8,
          right: 96,
          height: 36,
          child: Align(
              alignment: Alignment.centerLeft,
              child: FittedBox(
                  fit: BoxFit.scaleDown, child: _ControlButton(p.node))),
        ),
        _larger('screen:${p.node}'),
      ]);
}

/// Asks the one who shares this screen, or says that the answer is not there yet.
class _ControlButton extends StatelessWidget {
  final String node;
  const _ControlButton(this.node);

  @override
  Widget build(BuildContext context) => Obx(() {
        callModel.changes.value;
        final waits = callModel.asks == node;
        return Tooltip(
          message: translate(waits ? 'Cancel' : 'control-tip'),
          child: Material(
            color: waits ? Colors.black54 : MyTheme.button,
            borderRadius: BorderRadius.circular(18),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () =>
                  waits ? callModel.cancelAsk() : callModel.askControl(node),
              child: Container(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 13),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  waits
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.mouse_rounded,
                          size: 17, color: Colors.white),
                  const SizedBox(width: 7),
                  Text(translate(waits ? 'control-waits' : 'control-take'),
                      style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Colors.white)),
                ]),
              ),
            ),
          ),
        );
      });
}

/// Pictures beside each other that keep their size. When another one comes the row moves a little and
/// back, so that the user sees that there is more.
class PictureRow extends StatefulWidget {
  final List<Widget> all;

  /// How much of the width one of them has.
  final double part;
  const PictureRow(this.all, {super.key, this.part = 0.86});

  @override
  State<PictureRow> createState() => _PictureRowState();
}

class _PictureRowState extends State<PictureRow> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _hint();
  }

  @override
  void didUpdateWidget(PictureRow old) {
    super.didUpdateWidget(old);
    if (widget.all.length > old.all.length) _hint();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _hint() async {
    if (widget.all.length < 2) return;
    await Future.delayed(const Duration(milliseconds: 500));
    if (!mounted || !_scroll.hasClients) return;
    final from = _scroll.offset, most = _scroll.position.maxScrollExtent;
    final to = from + 90 <= most ? from + 90 : from - 90;
    if (most < 20 || to < 0) return;
    await _scroll.animateTo(to,
        duration: const Duration(milliseconds: 380), curve: Curves.easeOut);
    if (!mounted || !_scroll.hasClients) return;
    await _scroll.animateTo(from,
        duration: const Duration(milliseconds: 420), curve: Curves.easeInOut);
  }

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, box) {
        final all = widget.all;
        if (all.length == 1) return all.first;
        // A piece of the next one is always there.
        final width = box.maxWidth * widget.part;
        return Stack(fit: StackFit.expand, children: [
          ListView.separated(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            itemCount: all.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, i) => SizedBox(width: width, child: all[i]),
          ),
          _arrow(false, width + 8),
          _arrow(true, width + 8),
        ]);
      });

  /// Leads to the card on this side, as long as there is one.
  Widget _arrow(bool right, double step) => Align(
        alignment: right ? Alignment.centerRight : Alignment.centerLeft,
        child: ListenableBuilder(
          listenable: _scroll,
          builder: (context, _) {
            final p = _scroll.hasClients && _scroll.position.hasContentDimensions
                ? _scroll.position
                : null;
            // Before the first time there is a card on the right only.
            final more = p == null
                ? right
                : right
                    ? p.pixels < p.maxScrollExtent - 4
                    : p.pixels > 4;
            if (!more) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: _round(
                  right
                      ? Icons.chevron_right_rounded
                      : Icons.chevron_left_rounded,
                  right ? 'picture-next' : 'picture-before', () {
                if (!_scroll.hasClients) return;
                final at = _scroll.position;
                final n = at.pixels / step;
                final to = (right ? (n + 0.02).floor() + 1 : (n - 0.02).ceil() - 1) * step;
                _scroll.animateTo(to.clamp(0, at.maxScrollExtent).toDouble(),
                    duration: const Duration(milliseconds: 280),
                    curve: Curves.easeOut);
              }, size: 38, color: Colors.black54),
            );
          },
        ),
      );
}

/// How many pictures beside each other show the smallest of them as large as possible. A phone that stands
/// needs another place than a wide screen. [ratios]: width by height of each. No more than [most] stand
/// beside each other and [mostRows] below each other.
int columnsFor(List<double> ratios, double width, double height,
    {int? most, int? mostRows}) {
  var best = 1, largest = -1.0;
  for (var n = 1; n <= min(ratios.length, most ?? ratios.length); n++) {
    final rows = (ratios.length / n).ceil();
    if (mostRows != null && rows > mostRows) continue;
    var least = double.infinity;
    for (final (i, r) in ratios.indexed) {
      // The last row has more room when it is not full.
      final beside = min(n, ratios.length - i ~/ n * n);
      final h = min(height / rows, width / beside / r);
      least = min(least, h * h * r);
    }
    if (least > largest * 1.001) (best, largest) = (n, least);
  }
  return best;
}

/// How many boxes have room beside and below each other before they get too small to see something.
({int columns, int rows}) roomFor(double width, double height) {
  final rows = max(1, height ~/ 160);
  // They are only narrow where there is no second line for them.
  return (columns: max(1, width ~/ (rows > 1 ? 340 : 270)), rows: rows);
}

Widget _grid(List<(double, Widget)> all) => LayoutBuilder(builder: (context, box) {
      final room = roomFor(box.maxWidth, box.maxHeight);
      if (all.length > room.columns * room.rows) {
        // Too many for one look: they keep their size and the arrows lead to the others.
        return PictureRow([
          for (var from = 0; from < all.length; from += room.rows)
            Column(children: [
              for (var i = from; i < from + room.rows; i++) ...[
                if (i > from) const SizedBox(height: 6),
                Expanded(child: i < all.length ? all[i].$2 : const SizedBox()),
              ]
            ]),
        ], part: 1 / (room.columns + 0.12));
      }
      final columns = columnsFor(
          [for (final (ratio, _) in all) ratio], box.maxWidth, box.maxHeight,
          most: room.columns, mostRows: room.rows);
      final rows = (all.length / columns).ceil();
      return Column(children: [
        for (var r = 0; r < rows; r++)
          Expanded(
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              for (final (_, tile) in all.skip(r * columns).take(columns))
                Expanded(
                    child: Padding(
                        padding: EdgeInsets.all(all.length == 1 ? 0 : 3),
                        child: tile)),
            ]),
          ),
      ]);
    });

// ---- over everything ----

OverlayEntry? _stage;

/// The window of the app is only this picture now. Its place is not the one to remember.
bool callPopup = false;
bool _small = false;
Rect? _before;
bool _wasMaximized = false;
final _pinned = true.obs;

/// Which of the [callSources] the big picture or the small window shows.
final _shown = ''.obs;

/// It came with the small window of Android and goes with it.
bool _forPip = false;

/// Android has made the app a small window.
final _inPip = false.obs;

CallSource? _shownSource() {
  final all = callSources();
  return all.firstWhereOrNull((s) => s.id == _shown.value) ?? all.firstOrNull;
}

/// To the next picture of the call, or with -1 to the one before.
void stepCallStage(int by) {
  final all = callSources();
  if (all.length < 2) return;
  final at = all.indexWhere((s) => s.id == _shownSource()?.id);
  _shown.value = all[(at + by) % all.length].id;
  if (_small && isDesktop) _fitWindow();
  callModel.changed();
}

double _stageRatio() =>
    _ratioOf(_shownSource()?.picture).clamp(0.42, 2.39).toDouble();

/// The small window of a computer takes the shape of the next picture and stays as large as it is.
Future<void> _fitWindow() async {
  final ratio = _stageRatio();
  final now = await windowManager.getBounds();
  if (!_small) return;
  final w = sqrt(now.width * now.height * ratio);
  await windowManager.setBounds(
      Rect.fromLTWH(now.right - w, now.top, w, w / ratio));
}

/// Tells Android during a call whether there is something to see. Then the app becomes a small window
/// when the user goes to another one.
void watchPip() {
  if (!isAndroid) return;
  Object? told;
  tell() {
    final all = callSources();
    // A session is on the screen, and nobody wants the call instead of it.
    final session = callModel.controls != null;
    final now = [
      all.isNotEmpty && !session,
      callModel.active != null && !session,
      all.length > 1,
      (_stageRatio() * 1000).round(),
    ];
    if ('$now' == told) return;
    told = '$now';
    gFFI.invokeMethod('pip_state', now);
  }

  ever(callModel.changes, (_) => tell());
}

/// The app became a small window, or is a large one again.
void pipMode(bool on) {
  _inPip.value = on;
  if (on) {
    if (_stage != null || callModel.active == null) return;
    _forPip = true;
    _overlay?.insert(
        _stage = OverlayEntry(builder: (context) => const _Stage(popup: true)));
  } else if (_forPip) {
    _closeStage();
  }
}

/// Shows one of the [callSources] over everything.
Future<void> _showStage(String id, {bool popup = false}) async {
  await _closeStage();
  // The keyboard of a phone would cover half of it.
  FocusManager.instance.primaryFocus?.unfocus();
  _shown.value = id;
  final ratio = _stageRatio();
  if (isAndroid && popup) {
    // Android tells when it is small, and [pipMode] shows the picture then.
    callModel.changed();
    if (await gFFI.invokeMethodWithResult<bool>('pip') ?? false) return;
  }
  _overlay?.insert(
      _stage = OverlayEntry(builder: (context) => _Stage(popup: popup)));
  if (isAndroid) {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  } else if (popup) {
    callPopup = _small = true;
    _wasMaximized = await windowManager.isMaximized();
    if (_wasMaximized) await windowManager.unmaximize();
    _before = await windowManager.getBounds();
    final w = ratio > 1 ? 480.0 : 480 * ratio;
    await windowManager.setMinimumSize(const Size(200, 130));
    final size = Size(w, w / ratio);
    await windowManager.setBounds(Rect.fromLTWH(
        _before!.right - size.width, _before!.top, size.width, size.height));
    await windowManager.setAlwaysOnTop(_pinned.value);
  } else {
    callPopup = true;
    await windowManager.setFullScreen(true);
  }
}

Future<void> _closeStage() async {
  final was = _stage;
  if (was == null) return;
  _stage = null;
  _forPip = false;
  was.remove();
  if (isAndroid) {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    return;
  }
  if (!_small) {
    await windowManager.setFullScreen(false);
  } else {
    _small = false;
    await windowManager.setAlwaysOnTop(false);
    await windowManager.setMinimumSize(const Size(760, 540));
    if (_before != null) await windowManager.setBounds(_before!);
    if (_wasMaximized) await windowManager.maximize();
  }
  // The window tells about its new size a moment later.
  Timer(const Duration(milliseconds: 800), () => callPopup = _stage != null && isDesktop);
}

void leaveCallStage() {
  _closeStage();
}

/// Fullscreen screen sharing places the take-control button centered right below the shared picture
/// on phones only; tablets, TVs and desktop keep it in the top-right bar.
bool stageControlBelowPicture(Size stage,
        {required bool popup, required bool small}) =>
    isMobile && !isTv && !popup && !small && stage.shortestSide < 600;

/// Vertical top offset for the centered take-control button right below the contained shared picture.
double stageControlBelowTop(Size stage, double pictureRatio) {
  final safeRatio = pictureRatio > 0 ? pictureRatio : 16 / 9;
  final pictureHeight = stage.width / stage.height <= safeRatio
      ? stage.width / safeRatio
      : stage.height;
  final pictureBottom = (stage.height + pictureHeight) / 2;
  // Stay above the bottom call controls (bottom: 14, height: 60) with a 10px gap and 36px button.
  final maxTop = max(12.0, stage.height - 120.0);
  return min(pictureBottom + 14.0, maxTop);
}

@visibleForTesting
Widget callStageForTest(CallSource source, {bool popup = false}) =>
    _Stage(popup: popup, testSource: source);

class _Stage extends StatefulWidget {
  final bool popup;
  final CallSource? testSource;
  const _Stage({required this.popup, this.testSource});

  @override
  State<_Stage> createState() => _StageState();
}

class _StageState extends State<_Stage> {
  bool _buttons = true;
  Timer? _hide;
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _wake();
    if (isTv) HardwareKeyboard.instance.addHandler(_wakeByKey);
    // Back closes the big picture first, and not the chat below it.
    BackButtonInterceptor.add(_back, name: 'call-stage', zIndex: 10);
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _hide?.cancel();
    BackButtonInterceptor.removeByName('call-stage');
    HardwareKeyboard.instance.removeHandler(_wakeByKey);
    _focus.dispose();
    super.dispose();
  }

  bool _back(bool stopDefaultButtonEvent, RouteInfo info) {
    _closeStage();
    return true;
  }

  /// Nobody moves a mouse or touches the picture on a TV, so any key of the remote brings the buttons back.
  bool _wakeByKey(KeyEvent e) {
    if (e is! KeyUpEvent) _wake();
    return false;
  }

  /// The call goes on, but there is nothing to see at the moment.
  Widget _onlyVoices() => Material(
        color: Colors.black,
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.graphic_eq_rounded, size: 34, color: _green),
                const SizedBox(height: 8),
                Text(callPlaceName(callModel.active!.place),
                    style: const TextStyle(fontSize: 15, color: Colors.white)),
              ]),
            ),
          ),
        ),
      );

  void _wake() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _buttons = false);
    });
    if (!_buttons) setState(() => _buttons = true);
  }

  @override
  Widget build(BuildContext context) => Obx(() {
        callModel.changes.value;
        final s = widget.testSource ?? _shownSource(), r = s?.picture;
        if (r == null) {
          if (_inPip.value && callModel.active != null) return _onlyVoices();
          // Nobody shows anything any more.
          WidgetsBinding.instance.addPostFrameCallback((_) => _closeStage());
          return const SizedBox.shrink();
        }
        final many = callSources().length > 1;
        final whose =
            s!.id.startsWith('screen:') ? s.id.substring(7) : null;
        return LayoutBuilder(builder: (context, box) {
          final small = box.maxWidth < 360 || box.maxHeight < 240;
          final controlBelow = stageControlBelowPicture(box.biggest,
              popup: widget.popup, small: small);
          return Focus(
            focusNode: _focus,
            // The chat below gets another shape with the window, and would take the keys.
            onFocusChange: (on) {
              if (on) return;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && _stage != null) _focus.requestFocus();
              });
            },
            onKeyEvent: (_, e) {
              if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
                _closeStage();
                return KeyEventResult.handled;
              }
              if (isDesktop && many && e is KeyDownEvent) {
                final way = switch (e.logicalKey) {
                  LogicalKeyboardKey.arrowRight => 1,
                  LogicalKeyboardKey.arrowLeft => -1,
                  _ => 0
                };
                if (way != 0) {
                  stepCallStage(way);
                  return KeyEventResult.handled;
                }
              }
              return KeyEventResult.ignored;
            },
            child: Material(
              color: Colors.black,
              child: MouseRegion(
                onHover: (_) => _wake(),
                child: GestureDetector(
                  onTap: _wake,
                  onDoubleTap: () => _closeStage(),
                  onPanStart: widget.popup && isDesktop
                      ? (_) => windowManager.startDragging()
                      : null,
                  child: Stack(fit: StackFit.expand, children: [
                    RTCVideoView(r),
                    // In the small window of Android there is no place for buttons.
                    if (_buttons && !(isAndroid && small)) ...[
                      Positioned(
                        right: 12,
                        top: 12,
                        child: Row(children: [
                          if (whose != null && !small && !controlBelow) ...[
                            _ControlButton(whose),
                            const SizedBox(width: 8),
                          ],
                          if (widget.popup && isDesktop) ...[
                            Obx(() => _round(
                                _pinned.value
                                    ? Icons.push_pin_rounded
                                    : Icons.push_pin_outlined,
                                'screen-on-top',
                                () {
                                  _pinned.value = !_pinned.value;
                                  windowManager.setAlwaysOnTop(_pinned.value);
                                },
                                size: 34,
                                color: _pinned.value ? _green : Colors.black54)),
                            const SizedBox(width: 8),
                          ],
                          _round(Icons.close_fullscreen_rounded, 'screen-back',
                              () => _closeStage(),
                              size: 34, color: Colors.black54),
                        ]),
                      ),
                      if (whose != null && controlBelow)
                        Positioned.fill(
                          child: ValueListenableBuilder<RTCVideoValue>(
                            valueListenable: r,
                            builder: (_, __, child) => Align(
                              alignment: Alignment.topCenter,
                              child: Padding(
                                padding: EdgeInsets.only(
                                    top: stageControlBelowTop(
                                        box.biggest, _ratioOf(r))),
                                child: child,
                              ),
                            ),
                            child: _ControlButton(whose),
                          ),
                        ),
                      if (!small)
                        Positioned(
                            left: 0,
                            right: 0,
                            bottom: 14,
                            child: Center(
                                child: Container(
                                    padding: const EdgeInsets.all(8),
                                    decoration: BoxDecoration(
                                        color: Colors.black54,
                                        borderRadius: BorderRadius.circular(32)),
                                    child: CallControls((e) {
                                      if (e != null) showToast(e);
                                    }, size: widget.popup ? 34 : 44)))),
                      if (many)
                        for (final (way, icon, tip) in [
                          (-1, Icons.chevron_left_rounded, 'picture-before'),
                          (1, Icons.chevron_right_rounded, 'picture-next'),
                        ])
                          Align(
                            alignment: Alignment(way.toDouble(), 0),
                            child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 10),
                              child: _round(icon, tip, () {
                                _wake();
                                stepCallStage(way);
                              }, size: small ? 34 : 46, color: Colors.black54),
                            ),
                          ),
                      if (!small || many)
                        Positioned(
                            left: 12,
                            top: 12,
                            right:
                                whose != null && !small && !controlBelow ? 260 : 110,
                            child: Align(
                                alignment: Alignment.topLeft,
                                child: _label(s.name))),
                    ],
                  ]),
                ),
              ),
            ),
          );
        });
      });
}

// ---- what is shared ----

/// Lets the user choose a screen or a window, how sharp and how smooth it is, and whether its sound goes
/// along. Begins the call when there is none yet. [running]: only how it goes on.
void chooseScreen(CallPlace place, void Function(String?) tell,
    {bool running = false}) {
  final pick = isDesktop && !running;
  var how = callModel.quality;
  var sound = running ? callModel.screenSound : true;
  DesktopCapturerSource? chosen;
  final sources = <DesktopCapturerSource>[].obs;
  final pictures = <String, Uint8List>{}.obs;
  var open = true;

  Future<void> look() async {
    final all = await desktopCapturer
        .getSources(types: [SourceType.Screen, SourceType.Window]);
    sources.value = [
      ...all.where((s) => s.type == SourceType.Screen),
      ...all.where((s) => s.type == SourceType.Window &&
              s.name.trim().isNotEmpty &&
              // Windows that nobody sees: they only tell a program that it runs already.
              !s.name.endsWith('-siw')),
    ];
    while (open) {
      await desktopCapturer
          .updateSources(types: [SourceType.Screen, SourceType.Window]);
      await Future.delayed(const Duration(seconds: 3));
    }
  }

  StreamSubscription? news;
  if (pick) {
    news = desktopCapturer.onThumbnailChanged.stream.listen((s) {
      final t = s.thumbnail;
      if (t != null && t.isNotEmpty) pictures[s.id] = t;
    });
    look().catchError((e) => debugPrint('screens: $e'));
  }
  gFFI.dialogManager.show((setState, close, context) {
    final g = Glass.of(context);
    final (size, hertz) = running
        ? (callModel.screenSize(), sizeOfSource(null).$2)
        : sizeOfSource(chosen);
    final fits = how.fitting(size, hertz);
    done() async {
      if (pick && chosen == null) return;
      close();
      if (running) return tell(await callModel.changeShare(fits, sound));
      final begins = !callModel.isActive(place);
      if (begins) {
        // Whoever says no to Android has not called anybody.
        if (isAndroid && !await Helper.requestCapturePermission()) return;
        final e = await callModel.join(place, CallKind.screen);
        if (e != null) return tell(e);
      }
      final e = await callModel.shareScreen(
          source: chosen, how: fits, sound: sound, asked: begins);
      // It was only for the screen.
      if (begins && !callModel.screenOn) await callModel.leave();
      tell(e);
    }

    // Beside the choices the name of them leaves too little of a phone.
    final narrow = MediaQuery.of(context).size.width < 520;
    Widget choice(String title, List<(String, bool, bool, VoidCallback)> all) {
      final name = Text(translate(title),
          style: TextStyle(fontSize: 14, color: g.text));
      final chips = Wrap(spacing: 6, runSpacing: narrow ? 0 : 6, children: [
        for (final (name, on, may, set) in all)
          ChoiceChip(
              label: Text(name,
                  style: TextStyle(
                      color: on
                          ? Colors.white
                          : may
                              ? g.text
                              : g.textDim.withOpacity(0.5))),
              visualDensity: narrow ? VisualDensity.compact : null,
              selected: on,
              selectedColor: MyTheme.button,
              disabledColor: Colors.transparent,
              showCheckmark: false,
              onSelected: may ? (_) => setState(set) : null),
      ]);
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: narrow
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [name, const SizedBox(height: 4), chips])
            : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(
                    width: 104,
                    child: Padding(
                        padding: const EdgeInsets.only(top: 8), child: name)),
                Expanded(child: chips),
              ]),
      );
    }
    return CustomAlertDialog(
      title: Text(translate('share-screen')),
      contentBoxConstraints: const BoxConstraints(maxWidth: 640),
      content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (pick)
              SizedBox(
                width: 620,
                height: 300,
                child: Obx(() => GridView.builder(
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 210,
                        childAspectRatio: 1.35,
                        crossAxisSpacing: 10,
                        mainAxisSpacing: 10),
                    itemCount: sources.length,
                    itemBuilder: (context, i) {
                      final s = sources[i];
                      final on = chosen?.id == s.id;
                      return InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => setState(() => chosen = s),
                        child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                              color: g.control,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                  width: 2,
                                  color: on ? g.accent : Colors.transparent)),
                          child: Column(children: [
                            Expanded(
                                child: Obx(() => pictures[s.id] == null
                                    ? Icon(
                                        s.type == SourceType.Screen
                                            ? Icons.desktop_windows_rounded
                                            : Icons.web_asset_rounded,
                                        color: g.textDim)
                                    : Image.memory(pictures[s.id]!,
                                        gaplessPlayback: true,
                                        fit: BoxFit.contain))),
                            const SizedBox(height: 5),
                            Text(
                                s.type == SourceType.Screen
                                    ? '${translate('screen-whole')} ${i + 1}'
                                    : s.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: g.text)),
                          ]),
                        ),
                      );
                    })),
              )
            else if (!running)
              Text(translate('share-screen-android-tip'),
                  style: TextStyle(fontSize: 14, height: 1.4, color: g.textDim)),
            choice('screen-sharpness', [
              for (final s in ScreenQuality.sizesFor(size))
                (
                  s.name,
                  s.height == fits.height,
                  s.may,
                  () => how = ScreenQuality(s.height, fits.fps)
                )
            ]),
            choice('screen-smoothness', [
              for (final f in ScreenQuality.rates)
                (
                  '$f FPS',
                  f == fits.fps,
                  ScreenQuality.mayRate(f, hertz),
                  () => how = ScreenQuality(fits.height, f)
                )
            ]),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(translate('screen-limit-tip'),
                  style: TextStyle(fontSize: 12, height: 1.35, color: g.textDim)),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Row(children: [
                Expanded(
                    child: Text(translate('share-sound'),
                        style: TextStyle(fontSize: 14, color: g.text))),
                Switch(value: sound, onChanged: (v) => setState(() => sound = v)),
              ]),
            ),
          ]),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        dialogButton(running ? 'OK' : 'share-screen-start',
            onPressed: pick && chosen == null ? null : done),
      ],
      onSubmit: done,
      onCancel: close,
    );
  }, tag: 'share-screen', clickMaskDismiss: true, backDismiss: true)
      .then((_) {
    open = false;
    news?.cancel();
  });
}

OverlayEntry? _bar;

void showCallBar() {
  hideCallBar();
  _overlay?.insert(_bar = OverlayEntry(
      builder: (context) =>
          const Positioned(left: 0, right: 0, top: 0, child: CallBar())));
}

void hideCallBar() {
  _bar?.remove();
  _bar = null;
}

/// The call goes on when its chat is closed. This little bar leads back to it.
class CallBar extends StatelessWidget {
  const CallBar({super.key});

  @override
  Widget build(BuildContext context) => Obx(() {
        callModel.changes.value;
        final a = callModel.active;
        if (a == null ||
            callModel.openChat.value == a.place ||
            !isDesktop && callModel.controls != null) {
          return const SizedBox.shrink();
        }
        return SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: EdgeInsets.only(top: isDesktop ? 40 : 6),
              child: Material(
                color: _green,
                borderRadius: BorderRadius.circular(22),
                clipBehavior: Clip.antiAlias,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  InkWell(
                    onTap: () => openCallPlace(a.place),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 9, 10, 9),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        const Icon(Icons.graphic_eq_rounded,
                            size: 18, color: Colors.white),
                        const SizedBox(width: 8),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                              maxWidth: min(
                                  260, MediaQuery.of(context).size.width - 160)),
                          child: Text(
                              '${callPlaceName(a.place)} · ${translate('call-back-to')}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white)),
                        ),
                      ]),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 5),
                    child: _round(Icons.call_end_rounded, 'call-leave',
                        () => callModel.leave(),
                        size: 30, color: _red),
                  ),
                ]),
              ),
            ),
          ),
        );
      });
}
