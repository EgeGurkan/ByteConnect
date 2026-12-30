// "Active connections": what is open right now, and the way back to it. Nothing connects again. On a phone the
// sessions wait behind the menu (`live_sessions.dart`), on a computer they are the open windows.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../models/cast_model.dart';
import '../../models/live_sessions.dart';
import '../../models/message_model.dart';
import '../../utils/multi_window_manager.dart';
import 'cast_view.dart';
import 'glass.dart';

/// One line of the list.
class ActiveSession {
  final IconData icon;
  final String title;

  /// What kind of connection it is.
  final String kind;
  final bool connected;

  /// Extra text shown beside [kind]. When omitted and not [connected], "reconnecting" is shown.
  final String? detail;
  final String? closeTooltip;
  final VoidCallback open;
  final VoidCallback? close;
  const ActiveSession(
      {required this.icon,
      required this.title,
      required this.kind,
      this.connected = true,
      this.detail,
      this.closeTooltip,
      required this.open,
      this.close});
}

ActiveSession? castActiveSession(CastModel model) {
  final s = model.state.value;
  if (!s.running) return null;
  return ActiveSession(
    icon: s.live ? Icons.cast_connected_rounded : Icons.cast_rounded,
    title: s.name,
    kind: 'cast-title',
    connected: s.live,
    detail: s.live
        ? (s.text.isNotEmpty ? s.text : null)
        : translate('Connecting...'),
    closeTooltip: 'cast-stop',
    open: () => showCastDialog(model: model),
    close: () => unawaited(model.stop()),
  );
}

const _kinds = {
  WindowType.RemoteDesktop: (Icons.desktop_windows_outlined, 'active-remote'),
  WindowType.FileTransfer: (Icons.drive_file_move_outlined, 'Transfer file'),
  WindowType.ViewCamera: (Icons.videocam_outlined, 'View camera'),
  WindowType.PortForward: (Icons.lan_outlined, 'TCP tunneling'),
  WindowType.Terminal: (Icons.terminal_rounded, 'Terminal'),
  WindowType.Rdp: (Icons.desktop_windows_rounded, 'rdp-title'),
};

List<ActiveSession> _onPhone() => [
      for (final s in liveSessions.all)
        ActiveSession(
          icon: s.isRdp
              ? Icons.desktop_windows_rounded
              : Icons.desktop_windows_outlined,
          title: s.isRdp ? s.rdp!.device.title : messageModel.nameOf(s.id),
          kind: s.isRdp ? 'rdp-title' : 'active-remote',
          connected: s.connected,
          open: () => liveSessions.show(s),
          close: () => unawaited(liveSessions.close(s)),
        )
    ];

/// What a window answers when it is asked for its sessions: for RDP a key and a name, else the IDs.
List<(String key, String title)> readWindowSessions(
    WindowType type, dynamic answer) {
  if (answer is! String || answer.isEmpty) return const [];
  if (type == WindowType.Rdp) {
    try {
      final j = jsonDecode(answer) as Map;
      return [(j['key'] as String, j['title'] as String)];
    } catch (_) {
      return const [];
    }
  }
  final ids = <String>{};
  for (final key in answer.split(',')) {
    // Several terminals of one device are one connection: its ID, "_" and a number.
    final cut = type == WindowType.Terminal ? key.lastIndexOf('_') : -1;
    final id = cut > 0 ? key.substring(0, cut) : key;
    if (id.isNotEmpty) ids.add(id);
  }
  return [for (final id in ids) (id, messageModel.nameOf(id))];
}

Future<List<ActiveSession>> _inWindows() async => [
      for (final (type, window, answer)
          in await rustDeskWinManager.openSessions())
        for (final (key, title) in readWindowSessions(type, answer))
          ActiveSession(
            icon: _kinds[type]!.$1,
            title: title,
            kind: _kinds[type]!.$2,
            open: () =>
                unawaited(rustDeskWinManager.showSession(window, key)),
          )
    ];

class ActiveSessionsView extends StatefulWidget {
  final CastModel? cast;
  const ActiveSessionsView({super.key, this.cast});

  @override
  State<ActiveSessionsView> createState() => _ActiveSessionsViewState();
}

class _ActiveSessionsViewState extends State<ActiveSessionsView> {
  List<ActiveSession>? _windows;
  Timer? _looking;
  bool _busy = false;
  CastModel get _cast => widget.cast ?? castModel;

  @override
  void initState() {
    super.initState();
    unawaited(_cast.look());
    if (!isDesktop) return;
    _look();
    _looking = Timer.periodic(const Duration(seconds: 2), (_) => _look());
  }

  @override
  void dispose() {
    _looking?.cancel();
    super.dispose();
  }

  Future<void> _look() async {
    if (_busy) return;
    _busy = true;
    try {
      final all = await _inWindows();
      if (mounted) setState(() => _windows = all);
    } catch (e) {
      debugPrint('open sessions: $e');
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) => Obx(() {
        final castEntry = castActiveSession(_cast);
        if (isDesktop) {
          final all = [
            if (_windows != null) ..._windows!,
            if (castEntry != null) castEntry,
          ];
          return ActiveSessionsList(all,
              known: _windows != null || castEntry != null);
        }
        return ListenableBuilder(
            listenable: liveSessions,
            builder: (_, __) => ActiveSessionsList([
                  ..._onPhone(),
                  if (castEntry != null) castEntry,
                ]));
      });
}

class ActiveSessionsList extends StatelessWidget {
  final List<ActiveSession> all;

  /// False until somebody looked.
  final bool known;
  const ActiveSessionsList(this.all, {super.key, this.known = true});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    if (!known) return const SizedBox.shrink();
    if (all.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.cast_connected_rounded, size: 44, color: g.accent),
              const SizedBox(height: 14),
              Text(translate('active-none'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: g.text)),
              const SizedBox(height: 8),
              Text(translate('active-tip'),
                  textAlign: TextAlign.center,
                  style:
                      TextStyle(fontSize: 14, height: 1.45, color: g.textDim)),
            ]),
          ),
        ),
      );
    }
    return ListView.separated(
      padding: EdgeInsets.only(right: isDesktop ? 12 : 0, bottom: 12),
      itemCount: all.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, i) => _row(g, all[i]),
    );
  }

  Widget _row(Glass g, ActiveSession s) => Material(
        color: g.tile,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(kGlassRadius),
            side: BorderSide(color: g.border)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          hoverColor: g.control,
          onTap: s.open,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 40),
              child: Row(children: [
                Icon(s.icon, size: 24, color: g.accent),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(s.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: g.text)),
                        const SizedBox(height: 3),
                        Row(children: [
                          Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                  color:
                                      s.connected ? Glass.online : Glass.busy,
                                  shape: BoxShape.circle)),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                                [
                                  translate(s.kind),
                                  if (s.detail != null)
                                    s.detail!
                                  else if (!s.connected)
                                    translate('active-lost'),
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 12.5, color: g.textDim)),
                          ),
                        ]),
                      ]),
                ),
                if (s.close != null)
                  GlassIconButton(
                      icon: Icons.close_rounded,
                      size: 40,
                      iconSize: 20,
                      tooltip: translate(s.closeTooltip ?? 'Disconnect'),
                      onPressed: s.close),
              ]),
            ),
          ),
        ),
      );
}
