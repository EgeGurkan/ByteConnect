// "Cast to TV": the button, and the window with the TVs and the choices.

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../models/cast_model.dart';
import 'glass.dart';

void showCastDialog({CastModel? model}) {
  final m = model ?? castModel;
  m.error.value = '';
  m.watched = true;
  m.look();
  m.search();
  gFFI.dialogManager
      .show((setState, close, context) => CustomAlertDialog(
            title: Text(translate('cast-title')),
            contentBoxConstraints:
                const BoxConstraints(minWidth: 380, maxWidth: 460),
            content: CastView(m),
            actions: [dialogButton('Close', onPressed: close, isOutline: true)],
            onCancel: close,
          ))
      .whenComplete(() => m.watched = false);
}

/// Beside the title of a card. While a cast goes on it has another color.
class CastButton extends StatelessWidget {
  final CastModel? model;
  const CastButton({super.key, this.model});

  @override
  Widget build(BuildContext context) => Obx(() {
        final state = (model ?? castModel).state.value;
        final g = Glass.of(context);
        final color = state.running ? g.accent : g.textDim;
        return Tooltip(
          message: translate('cast-title'),
          child: TextButton.icon(
            style: TextButton.styleFrom(
              foregroundColor: color,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              minimumSize: const Size(0, 30),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () => showCastDialog(model: model),
            icon: Icon(
                state.live ? Icons.cast_connected_rounded : Icons.cast_rounded,
                size: 18),
            label: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 160),
              child: Text(state.running ? state.name : translate('cast-short'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13)),
            ),
          ),
        );
      });
}

/// For the page that shares the screen of a phone or tablet.
class CastCardContent extends StatelessWidget {
  final CastModel? model;
  const CastCardContent({super.key, this.model});

  @override
  Widget build(BuildContext context) => Obx(() {
        final m = model ?? castModel;
        final state = m.state.value;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
              state.running
                  ? '${translate(state.live ? 'cast-live' : 'Connecting...')} ${state.name}'
                  : translate('cast-tip'),
              style: TextStyle(fontSize: 13, color: Glass.of(context).textDim)),
          const SizedBox(height: 10),
          Wrap(spacing: 10, runSpacing: 8, children: [
            ElevatedButton.icon(
                icon: Icon(state.live
                    ? Icons.cast_connected_rounded
                    : Icons.cast_rounded),
                onPressed: () => showCastDialog(model: model),
                label: Text(translate(state.running ? 'cast-show' : 'cast-short'))),
            if (state.running)
              ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red,
                      foregroundColor: Colors.white),
                  icon: const Icon(Icons.stop_rounded),
                  onPressed: m.stop,
                  label: Text(translate('cast-stop'))),
          ]),
        ]);
      });
}

class CastView extends StatefulWidget {
  final CastModel model;
  const CastView(this.model, {super.key});

  @override
  State<CastView> createState() => _CastViewState();
}

class _CastViewState extends State<CastView> {
  CastModel get m => widget.model;

  Widget _choice(String title, Widget child) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        // On a narrow phone the choices go below their name.
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 6,
          children: [
            Text(translate(title), style: const TextStyle(fontSize: 14)),
            FittedBox(fit: BoxFit.scaleDown, child: child),
          ],
        ),
      );

  Widget _row(IconData icon, String title, String below,
          {VoidCallback? onTap, Widget? end}) =>
      _CastRow(icon: icon, title: title, below: below, onTap: onTap, end: end);

  Widget _running(CastState s) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            _row(
              s.live ? Icons.cast_connected_rounded : Icons.cast_rounded,
              s.name,
              s.live ? s.text : translate('Connecting...'),
              end: s.live
                  ? null
                  : const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2)),
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(0, 40)),
              icon: const Icon(Icons.stop_rounded),
              onPressed: m.stop,
              label: Text(translate('cast-stop')),
            ),
          ]);

  Widget _choosing(Glass g) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            _choice(
                'Resolution',
                GlassSegmented<int>(
                    options: kCastSizes,
                    selected: m.height,
                    onChanged: (v) => setState(() => m.height = v))),
            _choice(
                'FPS',
                GlassSegmented<int>(
                    options: kCastRates,
                    selected: m.fps,
                    onChanged: (v) => setState(() => m.fps = v))),
            _choice(
                'cast-sound',
                GlassSwitch(
                    value: m.sound,
                    onChanged: (v) => setState(() => m.sound = v))),
            if (m.displays.length > 1)
              _choice(
                  'Display',
                  GlassSegmented<String>(
                      options: {
                        for (final (i, d) in m.displays.indexed)
                          d.name: '${i + 1} (${d.w}×${d.h})'
                      },
                      selected: m.displays.any((d) => d.name == m.display)
                          ? m.display
                          : (m.displays.firstWhereOrNull((d) => d.primary) ??
                                  m.displays.first)
                              .name,
                      onChanged: (v) => setState(() => m.display = v))),
            Row(children: [
              Expanded(
                  child: Text('Chromecast',
                      style: TextStyle(fontSize: 12.5, color: g.textDim))),
              m.searching.value
                  ? const Padding(
                      padding: EdgeInsets.all(9),
                      child: SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2)))
                  : IconButton(
                      visualDensity: VisualDensity.compact,
                      iconSize: 18,
                      tooltip: translate('Refresh'),
                      icon: const Icon(Icons.refresh_rounded),
                      onPressed: m.search),
            ]),
            if (m.receivers.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                    translate(m.searching.value ? 'cast-searching' : 'cast-none'),
                    style: TextStyle(fontSize: 13.5, color: g.textDim)),
              ),
            for (final r in m.receivers)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _row(Icons.tv_rounded, r.name, r.model,
                    onTap: () => m.start(r)),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 8),
              child: Text('Miracast',
                  style: TextStyle(fontSize: 12.5, color: g.textDim)),
            ),
            _row(Icons.screen_share_rounded, translate('miracast-open'),
                translate(isAndroid ? 'miracast-tip-android' : 'miracast-tip'),
                onTap: m.miracast),
          ]);

  @override
  Widget build(BuildContext context) => Obx(() {
        final g = Glass.of(context);
        final state = m.state.value;
        // Everything that the lists below depend on.
        m.receivers.length;
        m.displays.length;
        m.searching.value;
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (m.error.value.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(translate(m.error.value),
                      style: const TextStyle(
                          fontSize: 13.5, color: Colors.redAccent)),
                ),
              state.running ? _running(state) : _choosing(g),
            ]);
      });
}

class _CastRow extends StatelessWidget {
  final IconData icon;
  final String title, below;
  final VoidCallback? onTap;
  final Widget? end;
  const _CastRow(
      {required this.icon,
      required this.title,
      required this.below,
      this.onTap,
      this.end});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final radius = BorderRadius.circular(kGlassControlRadius);
    return Semantics(
      button: onTap != null,
      child: Material(
      color: g.control,
      borderRadius: radius,
      child: InkWell(
        borderRadius: radius,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(children: [
            Icon(icon, size: 22, color: g.accent),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: g.text)),
                    if (below.isNotEmpty)
                      Text(below,
                          style: TextStyle(fontSize: 12.5, color: g.textDim)),
                  ]),
            ),
            if (end != null) end!,
          ]),
        ),
      )),
    );
  }
}
