// Microphone, speaker, camera and noise suppression: once in the settings for every call, and once in a
// call for that call alone. The settings also play the own voice back.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show Helper;

import '../../common.dart';
import '../../models/call_model.dart';
import '../../models/platform_model.dart';
import '../../models/sound_model.dart';
import 'glass.dart';

/// How the sound of this call is, without a change to the settings.
void showCallSound() {
  gFFI.dialogManager.show((setState, close, context) => CustomAlertDialog(
        title: Row(children: [
          Expanded(child: Text(translate('sound-and-picture'))),
          GlassIconButton(
              icon: Icons.close_rounded,
              tooltip: translate('Close'),
              onPressed: close),
        ]),
        contentBoxConstraints: const BoxConstraints(maxWidth: 460),
        insetPadding: MediaQuery.of(context).size.width < 520
            ? const EdgeInsets.symmetric(horizontal: 10, vertical: 16)
            : null,
        content: SizedBox(
            width: 460,
            child: SoundSettings(
                choice: callModel.sound,
                inCall: true,
                onChanged: callModel.useSound)),
        onCancel: close,
      ), tag: 'call-sound', clickMaskDismiss: true, backDismiss: true);
}

/// How loud one other person is for this user.
void showPersonSound(String node, String name) {
  gFFI.dialogManager.show((setState, close, context) {
    final p = PersonSound.of(node);
    final g = Glass.of(context);
    change(void Function() f) async {
      f();
      await p.save(node);
      callModel.applyVolumes();
      callModel.changed();
      setState(() {});
    }

    return CustomAlertDialog(
      title: Row(children: [
        Expanded(
            child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis)),
        GlassIconButton(
            icon: Icons.close_rounded,
            tooltip: translate('Close'),
            onPressed: close),
      ]),
      contentBoxConstraints: const BoxConstraints(maxWidth: 380),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        _SliderRow(
            title: translate('person-volume'),
            value: p.volume,
            low: 0,
            high: 200,
            text: '%${p.volume}',
            onChanged: (v) => change(() => p.volume = v)),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: () => change(() => p.muted = !p.muted),
            icon: Icon(
                p.muted ? Icons.volume_up_rounded : Icons.volume_off_rounded,
                size: 18,
                color: p.muted ? g.accent : Glass.error),
            label: Text(translate(p.muted ? 'person-unmute' : 'person-mute')),
          ),
        ),
        const SizedBox(height: 8),
        Text(translate('person-tip'),
            style: TextStyle(fontSize: 12.5, height: 1.4, color: g.textDim)),
      ]),
      onCancel: close,
    );
  }, tag: 'person-sound', clickMaskDismiss: true, backDismiss: true);
}

class SoundSettings extends StatefulWidget {
  final SoundChoice choice;
  final bool inCall;
  final void Function(SoundChoice) onChanged;
  const SoundSettings(
      {super.key,
      required this.choice,
      required this.onChanged,
      this.inCall = false});

  /// The one of the settings: it is kept, and other parts of the app follow it too.
  static Widget saved() => SoundSettings(
      choice: SoundChoice.saved(),
      onChanged: (c) {
        c.save();
      });

  @override
  State<SoundSettings> createState() => _SoundSettingsState();
}

class _SoundSettingsState extends State<SoundSettings> {
  late final SoundChoice _how = widget.choice.copy();
  final _test = SoundTest();
  SoundDevices? _devices;
  bool _starting = false;
  String? _error;
  Timer? _look;
  int _level = SoundChoice.noLimit;
  NoiseMode? _works;

  bool get _hears => widget.inCall || _test.runs;

  @override
  void initState() {
    super.initState();
    SoundDevices.list().then((d) {
      if (mounted) setState(() => _devices = d);
    });
    _look = Timer.periodic(const Duration(milliseconds: 120), (_) => _measure());
  }

  @override
  void dispose() {
    _look?.cancel();
    _stop();
    super.dispose();
  }

  Future<void> _measure() async {
    if (!_hears) return;
    final v = await voiceLevel();
    if (!mounted) return;
    // Up at once and down slowly, so that the eye can follow.
    final level = v.level > _level ? v.level : (_level * 3 + v.level) ~/ 4;
    if (level != _level || v.works != _works) {
      setState(() {
        _level = level;
        _works = v.works;
      });
    }
  }

  /// [mic]: another microphone, or another way to open it.
  void _change(void Function() f, {bool mic = false, bool speaker = false}) {
    final was = (_how.mic, _how.speaker);
    setState(f);
    widget.onChanged(_how.copy());
    if (was != (_how.mic, _how.speaker)) _tellCore();
    if (!_test.runs) return;
    if (mic) {
      _run();
    } else {
      _how.apply();
      _test.setVolume(_how.others);
      if (speaker) _how.useSpeaker();
    }
  }

  /// Voice messages and the sound of a remote session use these devices as well. The core knows them by
  /// their names.
  void _tellCore() {
    if (widget.inCall || !isWindows) return;
    String name(List<SoundDevice>? all, String id) => id.isEmpty
        ? ''
        : all?.where((d) => d.id == id).firstOrNull?.name ?? '';
    bind.mainSetOption(key: 'sound-input', value: name(_devices?.mics, _how.mic));
    bind.mainSetOption(
        key: 'sound-output', value: name(_devices?.speakers, _how.speaker));
  }

  Future<void> _run() async {
    if (_starting) return;
    setState(() {
      _starting = true;
      _error = null;
    });
    final e = await _test.start(_how);
    if (!mounted) return _stop();
    final d = await SoundDevices.list();
    if (!mounted) return _stop();
    setState(() {
      _starting = false;
      _error = e;
      _devices = d;
    });
  }

  Future<void> _stop() async {
    final ran = _test.runs;
    await _test.stop();
    if (ran && isAndroid) Helper.clearAndroidCommunicationDevice().ignore();
  }

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final d = _devices;
    final slower = _works != null &&
        _how.noise.number > NoiseMode.rnnoise.number &&
        _works == NoiseMode.rnnoise;
    return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _devicesRow(g, 'sound-mic', d?.mics, _how.mic,
              (v) => _change(() => _how.mic = v, mic: true)),
          _devicesRow(g, 'sound-out', d?.speakers, _how.speaker,
              (v) => _change(() => _how.speaker = v, speaker: true)),
          if (d == null || d.cameras.isNotEmpty)
            _devicesRow(g, 'sound-camera', d?.cameras, _how.camera,
                (v) => _change(() => _how.camera = v)),
          _SliderRow(
              title: translate('sound-voice'),
              value: _how.voice,
              low: 0,
              high: 200,
              text: '%${_how.voice}',
              onChanged: (v) => _change(() => _how.voice = v)),
          _SliderRow(
              title: translate('sound-others'),
              value: _how.others,
              low: 0,
              high: 200,
              text: '%${_how.others}',
              onChanged: (v) => _change(() => _how.others = v)),
          _title(g, translate('sound-quality')),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final kbps in SoundChoice.bitrates)
              ChoiceChip(
                label: Text('$kbps kbps',
                    style: TextStyle(
                        fontSize: 13,
                        color: kbps == _how.bitrate ? Colors.white : g.text)),
                selected: kbps == _how.bitrate,
                selectedColor: MyTheme.button,
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                onSelected: (_) {
                  if (_how.bitrate == kbps) return;
                  _change(() => _how.bitrate = kbps);
                },
              ),
          ]),
          const SizedBox(height: 6),
          Text(translate('sound-quality-tip'),
              style: TextStyle(fontSize: 12.5, height: 1.4, color: g.textDim)),
          _title(g, translate('noise-title')),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final m in NoiseMode.values)
              ChoiceChip(
                label: Text(m.title,
                    style: TextStyle(
                        fontSize: 13,
                        color: m == _how.noise ? Colors.white : g.text)),
                selected: m == _how.noise,
                selectedColor: MyTheme.button,
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                onSelected: (_) {
                  final before = _how.noise;
                  if (before == m) return;
                  // Only the one of WebRTC belongs to the microphone itself.
                  _change(() => _how.noise = m,
                      mic: before == NoiseMode.webrtc || m == NoiseMode.webrtc);
                },
              ),
          ]),
          const SizedBox(height: 6),
          Text(slower ? translate('noise-slow') : _how.noise.about,
              style: TextStyle(
                  fontSize: 12.5,
                  height: 1.4,
                  color: slower ? Glass.busy : g.textDim)),
          _SliderRow(
              title: translate('sound-limit'),
              value: _how.limit < -70 ? -70 : _how.limit,
              low: -70,
              high: -10,
              text: _how.limit <= -70 ? translate('Off') : '${_how.limit} dB',
              onChanged: (v) => _change(
                  () => _how.limit = v <= -70 ? SoundChoice.noLimit : v)),
          _meter(g),
          const SizedBox(height: 6),
          Text(translate('sound-limit-tip'),
              style: TextStyle(fontSize: 12.5, height: 1.4, color: g.textDim)),
          if (!widget.inCall) ...[
            const SizedBox(height: 14),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                  backgroundColor: _test.runs ? Glass.error : MyTheme.button,
                  foregroundColor: Colors.white,
                  minimumSize: const Size.fromHeight(42)),
              onPressed: _starting || callModel.active != null
                  ? null
                  : () => _test.runs
                      ? _stop().then((_) {
                          if (mounted) setState(() => _level = SoundChoice.noLimit);
                        })
                      : _run(),
              icon: Icon(
                  _test.runs ? Icons.stop_rounded : Icons.headphones_rounded,
                  size: 19),
              label: Text(translate(_test.runs ? 'sound-test-stop' : 'sound-test'),
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(height: 6),
            Text(
                _error ??
                    translate(callModel.active != null
                        ? 'sound-test-in-call'
                        : 'sound-test-tip'),
                style: TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    color: _error == null ? g.textDim : Glass.error)),
          ] else ...[
            const SizedBox(height: 6),
            Text(translate('sound-call-tip'),
                style: TextStyle(fontSize: 12.5, height: 1.4, color: g.textDim)),
          ],
        ]);
  }

  Widget _title(Glass g, String text) => Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 6),
      child: Text(text,
          style: TextStyle(
              fontSize: 13.5, fontWeight: FontWeight.w600, color: g.text)));

  /// The name above, so that a long one of a device has the whole width.
  Widget _devicesRow(Glass g, String title, List<SoundDevice>? all, String now,
      void Function(String) set) {
    final known = all ?? const <SoundDevice>[];
    final there = now.isEmpty || known.any((d) => d.id == now);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _title(g, translate(title)),
      Container(
        height: 42,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
            color: g.control, borderRadius: BorderRadius.circular(12)),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            isExpanded: true,
            borderRadius: BorderRadius.circular(12),
            value: now,
            style: TextStyle(fontSize: 14, color: g.text),
            items: [
              for (final (id, name) in [
                ('', translate('sound-default')),
                if (!there) (now, translate('sound-gone')),
                for (final d in known) (d.id, d.name),
              ])
                DropdownMenuItem(
                    value: id,
                    child: Text(name,
                        maxLines: 1, overflow: TextOverflow.ellipsis)),
            ],
            onChanged: all == null
                ? null
                : (v) {
                    if (v != null && v != now) set(v);
                  },
          ),
        ),
      ),
    ]);
  }

  /// How loud it is now, on the same line of numbers as the limit above it.
  Widget _meter(Glass g) {
    final part = ((_level + 70) / 60).clamp(0.0, 1.0).toDouble();
    final passes = _how.limit == SoundChoice.noLimit || _level > _how.limit;
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: LinearProgressIndicator(
          minHeight: 7,
          value: _hears ? part : 0,
          backgroundColor: g.control,
          color: passes ? Glass.online : g.textDim),
    );
  }
}

class _SliderRow extends StatelessWidget {
  final String title, text;
  final int value, low, high;
  final void Function(int) onChanged;
  const _SliderRow(
      {required this.title,
      required this.value,
      required this.low,
      required this.high,
      required this.text,
      required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Row(children: [
          Expanded(
              child: Text(title,
                  style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: g.text))),
          Text(text, style: TextStyle(fontSize: 13, color: g.textDim)),
        ]),
      ),
      SliderTheme(
        data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            tickMarkShape: SliderTickMarkShape.noTickMark,
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
            // At the end of the line, like the meter below it.
            trackShape: const _WholeTrack()),
        child: SizedBox(
          height: 34,
          child: Slider(
              value: value.clamp(low, high).toDouble(),
              min: low.toDouble(),
              max: high.toDouble(),
              divisions: high - low,
              activeColor: MyTheme.button,
              onChanged: (v) => onChanged(v.round())),
        ),
      ),
    ]);
  }
}

class _WholeTrack extends RoundedRectSliderTrackShape {
  const _WholeTrack();

  @override
  Rect getPreferredRect(
      {required RenderBox parentBox,
      Offset offset = Offset.zero,
      required SliderThemeData sliderTheme,
      bool isEnabled = false,
      bool isDiscrete = false}) {
    final h = sliderTheme.trackHeight ?? 4;
    return Rect.fromLTWH(offset.dx, offset.dy + (parentBox.size.height - h) / 2,
        parentBox.size.width, h);
  }
}
