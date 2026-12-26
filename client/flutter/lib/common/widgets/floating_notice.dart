import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../desktop/widgets/update_progress.dart';
import '../../mobile/widgets/app_update.dart';
import '../../models/state_model.dart';
import '../../utils/ping.dart';
import 'glass.dart';

String _tr(String key, String fallback) {
  try {
    return translate(key);
  } catch (_) {
    return fallback;
  }
}

/// One floating in-app notification item shown in the sidebar (desktop) or compact overlay (mobile).
class FloatingNotice {
  final int id;
  final String title;
  final String message;
  final Duration duration;
  final VoidCallback? onTap;
  final bool isError;

  const FloatingNotice({
    required this.id,
    required this.title,
    required this.message,
    required this.duration,
    this.onTap,
    this.isError = false,
  });
}

/// Manages compact ByteNotes-style floating notifications, stacked ping cards, and the mini update popup.
class FloatingNoticeController {
  static const int maxVisible = 3;
  static const int maxPingVisible = 4;

  final items = <FloatingNotice>[].obs;
  final pingSessions = <PingSessionState>[].obs;
  final updateBusy = false.obs;
  final updateProgress = Rxn<double>();
  final updateDismissedUrl = ''.obs;

  PingSessionState? get latestPingSession =>
      pingSessions.isEmpty ? null : pingSessions.last;

  int _nextId = 1;
  int _hostCount = 0;
  Timer? _bgUpdateFallback;

  bool get hostMounted => _hostCount > 0;

  void attachHost() => _hostCount += 1;
  void detachHost() {
    if (_hostCount > 0) _hostCount -= 1;
  }

  int show({
    String title = '',
    required String message,
    Duration duration = const Duration(seconds: 4),
    VoidCallback? onTap,
    bool isError = false,
  }) {
    final trimmedMsg = message.trim();
    final trimmedTitle = title.trim();
    if (trimmedMsg.isEmpty && trimmedTitle.isEmpty) return 0;
    final id = _nextId++;
    final next = FloatingNotice(
      id: id,
      title: trimmedTitle,
      message: trimmedMsg,
      duration: duration,
      onTap: onTap,
      isError: isError,
    );
    while (items.length >= maxVisible) {
      items.removeAt(0);
    }
    items.add(next);
    return id;
  }

  void dismiss(int id) {
    items.removeWhere((n) => n.id == id);
  }

  void clear() {
    items.clear();
    pingSessions.clear();
  }

  bool hasPingSession(int id) => pingSessions.any((s) => s.id == id);

  void upsertPingSession(PingSessionState session) {
    final idxById = pingSessions.indexWhere((s) => s.id == session.id);
    if (idxById >= 0) {
      pingSessions[idxById] = session;
      return;
    }
    final targetKey = session.targetKey;
    if (targetKey.isNotEmpty) {
      final idxByTarget =
          pingSessions.indexWhere((s) => s.targetKey == targetKey);
      if (idxByTarget >= 0) {
        pingSessions[idxByTarget] = session;
        return;
      }
    }
    while (pingSessions.length >= maxPingVisible) {
      final doneIdx = pingSessions.indexWhere((s) => !s.running);
      pingSessions.removeAt(doneIdx >= 0 ? doneIdx : 0);
    }
    pingSessions.add(session);
  }

  void dismissPingSession([int? id]) {
    if (id == null) {
      pingSessions.clear();
    } else {
      pingSessions.removeWhere((s) => s.id == id);
    }
  }

  void resetUpdateDismissal() {
    updateDismissedUrl.value = '';
  }

  void dismissUpdatePrompt(String releaseUrl) {
    updateDismissedUrl.value = releaseUrl;
  }

  /// Marks an active interactive update (verifying/downloading/installing).
  void beginUpdate(String releaseUrl, {double? initialProgress}) {
    _bgUpdateFallback?.cancel();
    updateDismissedUrl.value = '';
    updateBusy.value = true;
    updateProgress.value = initialProgress;
  }

  /// Marks a background Windows service auto-update with a safety timeout in case a session defers it.
  void beginBackgroundUpdate(String releaseUrl,
      {Duration timeout = const Duration(seconds: 90)}) {
    _bgUpdateFallback?.cancel();
    updateDismissedUrl.value = '';
    updateBusy.value = true;
    updateProgress.value = null;
    _bgUpdateFallback = Timer(timeout, () {
      if (updateBusy.value && updateProgress.value == null) {
        updateBusy.value = false;
      }
    });
  }

  void setUpdateProgress(double? progress) {
    if (progress == null) {
      updateProgress.value = null;
      return;
    }
    updateBusy.value = true;
    updateProgress.value = progress.clamp(0.0, 1.0);
  }

  void endUpdate({String? error}) {
    _bgUpdateFallback?.cancel();
    updateBusy.value = false;
    updateProgress.value = null;
    if (error != null && error.trim().isNotEmpty) {
      show(
        title: _tr('Error', 'Error'),
        message: error.trim(),
        duration: const Duration(seconds: 6),
        isError: true,
      );
    }
  }
}

final floatingNotices = FloatingNoticeController();

/// Anchors the compact update popup and in-app notification stack.
///
/// On desktop, it sits centered over the bottom of the left sidebar with concentric corner radius.
/// On mobile, it floats cleanly in the bottom-right corner above the navigation bar.
class FloatingNoticeOverlay extends StatefulWidget {
  final bool desktop;
  final double sidebarLeft;
  final double sidebarWidth;
  final double sidebarBottom;
  final double sidebarInset;

  const FloatingNoticeOverlay.desktop({
    super.key,
    required this.sidebarLeft,
    required this.sidebarWidth,
    this.sidebarBottom = 16,
    this.sidebarInset = 8,
  }) : desktop = true;

  const FloatingNoticeOverlay.mobile({
    super.key,
  })  : desktop = false,
        sidebarLeft = 0,
        sidebarWidth = 0,
        sidebarBottom = 0,
        sidebarInset = 0;

  @override
  State<FloatingNoticeOverlay> createState() => _FloatingNoticeOverlayState();
}

class _FloatingNoticeOverlayState extends State<FloatingNoticeOverlay> {
  @override
  void initState() {
    super.initState();
    floatingNotices.attachHost();
  }

  @override
  void dispose() {
    floatingNotices.detachHost();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final radius = widget.desktop
        ? concentricRadius(
            outerRadius: kGlassRadius,
            padding: widget.sidebarInset,
            outerBorder: 1,
            ownRadius: 14,
          )
        : 16.0;

    final stack = Obx(() {
      final notices = floatingNotices.items.toList(growable: false);
      final pings = floatingNotices.pingSessions.toList(growable: false);
      final updateUrl = stateGlobal.updateUrl.value;
      final androidProgress = isAndroid ? appUpdateProgress.value : null;
      final installing = isAndroid && appUpdateInstalling.value;
      final updating = floatingNotices.updateBusy.value ||
          androidProgress != null ||
          installing;
      final progress = androidProgress ?? floatingNotices.updateProgress.value;
      final showUpdateCard = updating ||
          (updateUrl.isNotEmpty &&
              floatingNotices.updateDismissedUrl.value != updateUrl);

      if (notices.isEmpty && pings.isEmpty && !showUpdateCard) {
        return const SizedBox.shrink();
      }

      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final n in notices)
            Padding(
              key: ValueKey('notice-${n.id}'),
              padding: const EdgeInsets.only(top: 8),
              child: FloatingNoticeCard(
                notice: n,
                radius: radius,
                onDismiss: () => floatingNotices.dismiss(n.id),
              ),
            ),
          for (final ping in pings)
            Padding(
              key: ValueKey('ping-${ping.id}'),
              padding: const EdgeInsets.only(top: 8),
              child: FloatingPingCard(
                session: ping,
                radius: radius,
                onDismiss: () => floatingNotices.dismissPingSession(ping.id),
                onRetry: () => pingDevice(
                  id: ping.deviceId,
                  node: ping.node,
                  name: ping.title,
                  ip: ping.subtitle == ping.deviceId ? '' : ping.subtitle,
                  count: ping.total,
                ),
              ),
            ),
          if (showUpdateCard)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: MiniUpdateCard(
                releaseUrl: updateUrl,
                updating: updating,
                progress: progress,
                radius: radius,
                onUpdate: () {
                  if (updateUrl.isEmpty) return;
                  if (isAndroid) {
                    updateAndroidApp(updateUrl, asked: true);
                  } else {
                    handleUpdate(updateUrl);
                  }
                },
                onDismiss: () =>
                    floatingNotices.dismissUpdatePrompt(updateUrl),
              ),
            ),
        ],
      );
    });

    if (widget.desktop) {
      final left = widget.sidebarLeft + widget.sidebarInset;
      final width = (widget.sidebarWidth - widget.sidebarInset * 2)
          .clamp(160.0, 360.0);
      final bottom = widget.sidebarBottom + widget.sidebarInset;
      return AnimatedPositioned(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        left: left,
        bottom: bottom,
        width: width,
        child: stack,
      );
    }

    return Positioned(
      left: 16,
      right: 16,
      bottom: 10,
      child: Align(
        alignment: Alignment.bottomRight,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 300),
          child: stack,
        ),
      ),
    );
  }
}

/// Compact ByteNotes-style floating update card with sleek progress bar.
class MiniUpdateCard extends StatelessWidget {
  final String releaseUrl;
  final bool updating;
  final double? progress;
  final double radius;
  final VoidCallback onUpdate;
  final VoidCallback onDismiss;

  const MiniUpdateCard({
    super.key,
    required this.releaseUrl,
    required this.updating,
    required this.progress,
    required this.radius,
    required this.onUpdate,
    required this.onDismiss,
  });

  String _versionLabel() {
    final seg = releaseUrl.split('/').last.trim();
    return seg.isEmpty ? 'Byte Connect' : 'Byte Connect $seg';
  }

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final surface = dark ? const Color(0xF51A202B) : const Color(0xFAFFFFFF);
    final shadowColor =
        dark ? const Color(0x5A000000) : const Color(0x220D1B2A);
    final pct =
        progress != null && progress! > 0 ? (progress! * 100).round() : null;

    return Material(
      color: Colors.transparent,
      child: AnimatedSize(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        alignment: Alignment.bottomCenter,
        child: Container(
          decoration: BoxDecoration(
            color: surface,
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
                color: dark ? g.border : const Color(0x1F1E3A5F), width: 1),
            boxShadow: [
              BoxShadow(
                color: shadowColor,
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          padding: updating
              ? const EdgeInsets.fromLTRB(14, 12, 14, 13)
              : const EdgeInsets.fromLTRB(13, 10, 8, 10),
          child: updating
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _tr('updating-app-title', 'Updating Byte Connect.'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: g.text,
                            ),
                          ),
                        ),
                        if (pct != null) ...[
                          const SizedBox(width: 8),
                          Text(
                            '$pct%',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: g.textDim,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 9),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: SizedBox(
                        height: 4.5,
                        child: LinearProgressIndicator(
                          value: progress != null && progress! > 0
                              ? progress!.clamp(0.0, 1.0)
                              : null,
                          backgroundColor: g.control,
                          valueColor: AlwaysStoppedAnimation<Color>(g.accent),
                        ),
                      ),
                    ),
                  ],
                )
              : Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _versionLabel(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: g.text,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            _tr('new-version-ready', 'New version ready'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: g.textDim,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      height: 28,
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          minimumSize: const Size(0, 28),
                          textStyle: const TextStyle(
                              fontSize: 12, fontWeight: FontWeight.w600),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              concentricRadius(
                                outerRadius: radius,
                                padding: 8,
                                outerBorder: 1,
                                ownRadius: 8,
                              ),
                            ),
                          ),
                        ),
                        onPressed: onUpdate,
                        child: Text(_tr('Update', 'Update')),
                      ),
                    ),
                    const SizedBox(width: 2),
                    InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: onDismiss,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(Icons.close_rounded,
                            size: 15, color: g.textDim),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

/// ByteNotes-style floating in-app notification card with bottom countdown bar and hover-to-pause.
class FloatingNoticeCard extends StatefulWidget {
  final FloatingNotice notice;
  final double radius;
  final VoidCallback onDismiss;

  const FloatingNoticeCard({
    super.key,
    required this.notice,
    required this.radius,
    required this.onDismiss,
  });

  @override
  State<FloatingNoticeCard> createState() => _FloatingNoticeCardState();
}

class _FloatingNoticeCardState extends State<FloatingNoticeCard>
    with TickerProviderStateMixin {
  late final AnimationController _enter;
  late final AnimationController _countdown;
  bool _hovered = false;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _enter = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      reverseDuration: const Duration(milliseconds: 180),
    );
    _countdown = AnimationController(
      vsync: this,
      duration: widget.notice.duration,
      value: 1.0,
    );
    _countdown.addStatusListener((status) {
      if (status == AnimationStatus.dismissed && !_hovered && !_closing) {
        _close();
      }
    });
    _enter.forward();
    _countdown.reverse(from: 1.0);
  }

  @override
  void dispose() {
    _countdown.dispose();
    _enter.dispose();
    super.dispose();
  }

  void _onHoverEnter() {
    if (_closing) return;
    _hovered = true;
    _countdown.stop();
    if (mounted) setState(() {});
  }

  void _onHoverExit() {
    if (_closing) return;
    _hovered = false;
    // Give a brief grace margin if the countdown was almost finished on exit.
    if (_countdown.value < 0.2) {
      _countdown.value = 0.22;
    }
    _countdown.reverse();
    if (mounted) setState(() {});
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    _countdown.stop();
    if (mounted) {
      await _enter.reverse();
    }
    widget.onDismiss();
  }

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final accent = widget.notice.isError ? Glass.error : g.accent;
    final surface = dark ? const Color(0xF21B222E) : const Color(0xF5F4F8FD);
    final borderColor = accent.withOpacity(_hovered ? 0.65 : 0.36);
    final shadowColor =
        dark ? const Color(0x52000000) : const Color(0x1E0D1B2A);
    final hasTitle = widget.notice.title.isNotEmpty;
    final clickable = widget.notice.onTap != null;

    final slide = Tween<Offset>(
      begin: const Offset(0, 0.16),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _enter, curve: Curves.easeOutCubic));

    final innerRadius = concentricRadius(
      outerRadius: widget.radius,
      padding: 0,
      outerBorder: 1,
      ownRadius: widget.radius,
    );

    final card = AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(widget.radius),
        border: Border.all(color: borderColor, width: 1),
        boxShadow: [
          BoxShadow(
            color: shadowColor,
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(innerRadius),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: clickable
                ? () {
                    final action = widget.notice.onTap;
                    _close();
                    action?.call();
                  }
                : null,
            hoverColor: Colors.transparent,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 9, 6, 9),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (hasTitle) ...[
                              Text(
                                widget.notice.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  height: 1.25,
                                  color: accent,
                                ),
                              ),
                              if (widget.notice.message.isNotEmpty)
                                const SizedBox(height: 2),
                            ],
                            if (widget.notice.message.isNotEmpty)
                              Text(
                                widget.notice.message,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: hasTitle ? 12.5 : 13,
                                  fontWeight: hasTitle
                                      ? FontWeight.w400
                                      : FontWeight.w500,
                                  height: 1.32,
                                  color: g.text,
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 4),
                      InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: _close,
                        child: Padding(
                          padding: const EdgeInsets.all(3),
                          child: Icon(
                            Icons.close_rounded,
                            size: 14,
                            color: g.textDim,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                AnimatedBuilder(
                  animation: _countdown,
                  builder: (_, __) => SizedBox(
                    height: 2.5,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: _countdown.value.clamp(0.0, 1.0),
                        child: Container(color: accent.withOpacity(0.85)),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return FadeTransition(
      opacity: _enter,
      child: SlideTransition(
        position: slide,
        child: MouseRegion(
          cursor:
              clickable ? SystemMouseCursors.click : SystemMouseCursors.basic,
          onEnter: (_) => _onHoverEnter(),
          onExit: (_) => _onHoverExit(),
          child: card,
        ),
      ),
    );
  }
}

/// ByteNotes-style floating 5-ping result popup with per-packet ms chips, average latency,
/// green/red online status badge, and hover-to-pause countdown once finished.
class FloatingPingCard extends StatefulWidget {
  final PingSessionState session;
  final double radius;
  final VoidCallback onDismiss;
  final VoidCallback? onRetry;
  final Duration autoCloseDuration;

  const FloatingPingCard({
    super.key,
    required this.session,
    required this.radius,
    required this.onDismiss,
    this.onRetry,
    this.autoCloseDuration = const Duration(seconds: 12),
  });

  @override
  State<FloatingPingCard> createState() => _FloatingPingCardState();
}

class _FloatingPingCardState extends State<FloatingPingCard>
    with TickerProviderStateMixin {
  late final AnimationController _enter;
  late final AnimationController _countdown;
  bool _hovered = false;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _enter = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      reverseDuration: const Duration(milliseconds: 180),
    );
    _countdown = AnimationController(
      vsync: this,
      duration: widget.autoCloseDuration,
      value: 1.0,
    );
    _countdown.addStatusListener((status) {
      if (status == AnimationStatus.dismissed &&
          !widget.session.running &&
          !_hovered &&
          !_closing) {
        _close();
      }
    });
    _enter.forward();
    if (!widget.session.running) {
      _countdown.reverse(from: 1.0);
    }
  }

  @override
  void didUpdateWidget(covariant FloatingPingCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session.running && !widget.session.running && !_closing) {
      _countdown.value = 1.0;
      if (!_hovered) {
        _countdown.reverse(from: 1.0);
      }
    } else if (!oldWidget.session.running && widget.session.running) {
      _countdown.stop();
      _countdown.value = 1.0;
    }
  }

  @override
  void dispose() {
    _countdown.dispose();
    _enter.dispose();
    super.dispose();
  }

  void _onHoverEnter() {
    if (_closing) return;
    _hovered = true;
    _countdown.stop();
    if (mounted) setState(() {});
  }

  void _onHoverExit() {
    if (_closing) return;
    _hovered = false;
    if (!widget.session.running) {
      if (_countdown.value < 0.2) {
        _countdown.value = 0.22;
      }
      _countdown.reverse();
    }
    if (mounted) setState(() {});
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    _countdown.stop();
    if (mounted) {
      await _enter.reverse();
    }
    widget.onDismiss();
  }

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final s = widget.session;
    final isDone = !s.running;
    final statusColor = s.online
        ? Glass.online
        : (isDone ? Glass.error : g.accent);
    final surface = dark ? const Color(0xF51A202B) : const Color(0xFAFFFFFF);
    final borderColor = statusColor.withOpacity(_hovered ? 0.72 : 0.45);
    final shadowColor =
        dark ? const Color(0x5A000000) : const Color(0x220D1B2A);
    final innerRadius = concentricRadius(
      outerRadius: widget.radius,
      padding: 0,
      outerBorder: 1,
      ownRadius: widget.radius,
    );
    final chipRadius = concentricRadius(
      outerRadius: widget.radius,
      padding: 10,
      outerBorder: 1,
      ownRadius: 8,
    );

    final statusLabel = s.online
        ? _tr('Online', 'Online')
        : (isDone
            ? _tr('Offline', 'Offline')
            : '${s.attempts.length}/${s.total}');

    final slide = Tween<Offset>(
      begin: const Offset(0, 0.16),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _enter, curve: Curves.easeOutCubic));

    final card = AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(widget.radius),
        border: Border.all(color: borderColor, width: 1),
        boxShadow: [
          BoxShadow(
            color: shadowColor,
            blurRadius: 16,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(innerRadius),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 9),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                s.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  height: 1.2,
                                  color: g.text,
                                ),
                              ),
                              if (s.subtitle.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 1),
                                  child: Text(
                                    s.subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: g.textDim,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures()
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 3),
                          decoration: BoxDecoration(
                            color: statusColor.withOpacity(dark ? 0.2 : 0.14),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (s.running && !s.online)
                                SizedBox(
                                  width: 8,
                                  height: 8,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.6,
                                    valueColor: AlwaysStoppedAnimation<Color>(
                                        statusColor),
                                  ),
                                )
                              else
                                Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    color: statusColor,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              const SizedBox(width: 5),
                              Text(
                                statusLabel,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: statusColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (isDone && widget.onRetry != null) ...[
                          const SizedBox(width: 2),
                          Tooltip(
                            message: _tr('Retry', 'Retry'),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(6),
                              onTap: widget.onRetry,
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: Icon(Icons.refresh_rounded,
                                    size: 14, color: g.textDim),
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(width: 1),
                        InkWell(
                          borderRadius: BorderRadius.circular(6),
                          onTap: _close,
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Icon(Icons.close_rounded,
                                size: 14, color: g.textDim),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        for (var i = 0; i < s.total; i++) ...[
                          if (i > 0) const SizedBox(width: 4),
                          Expanded(
                            child: _pingChip(
                              g: g,
                              dark: dark,
                              radius: chipRadius,
                              attempt:
                                  i < s.attempts.length ? s.attempts[i] : null,
                              active: s.running && i == s.attempts.length,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 7),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            s.online
                                ? '${_tr('Average', 'Average')}: ${s.formattedAvg}'
                                : (s.running
                                    ? '${_tr('Pinging...', 'Pinging...')} (${s.attempts.length}/${s.total})'
                                    : _tr('No response', 'No response')),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: s.online
                                  ? Glass.online
                                  : (isDone ? Glass.error : g.textDim),
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ],
                            ),
                          ),
                        ),
                        if (s.online) ...[
                          Text(
                            _tr(
                              s.direct ? 'direct-connection' : 'through-relay',
                              s.direct ? 'Direct' : 'Relayed',
                            ),
                            style: TextStyle(fontSize: 11, color: g.textDim),
                          ),
                          const SizedBox(width: 6),
                        ],
                        Text(
                          '${s.received}/${s.total}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: g.textDim,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (s.running)
                SizedBox(
                  height: 2.5,
                  child: LinearProgressIndicator(
                    value: s.attempts.isEmpty
                        ? null
                        : (s.attempts.length / s.total).clamp(0.0, 1.0),
                    backgroundColor: g.control,
                    valueColor: AlwaysStoppedAnimation<Color>(statusColor),
                  ),
                )
              else
                AnimatedBuilder(
                  animation: _countdown,
                  builder: (_, __) => SizedBox(
                    height: 2.5,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: _countdown.value.clamp(0.0, 1.0),
                        child: Container(color: statusColor.withOpacity(0.85)),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    return FadeTransition(
      opacity: _enter,
      child: SlideTransition(
        position: slide,
        child: MouseRegion(
          onEnter: (_) => _onHoverEnter(),
          onExit: (_) => _onHoverExit(),
          child: card,
        ),
      ),
    );
  }

  Widget _pingChip({
    required Glass g,
    required bool dark,
    required double radius,
    required PingAttempt? attempt,
    required bool active,
  }) {
    final Color bg;
    final Color fg;
    final String label;
    if (attempt == null) {
      bg = g.control;
      fg = active ? g.accent : g.textDim.withOpacity(0.55);
      label = active ? '···' : '–';
    } else if (attempt.ok) {
      bg = Glass.online.withOpacity(dark ? 0.18 : 0.13);
      fg = Glass.online;
      label = attempt.formattedMs;
    } else {
      bg = Glass.error.withOpacity(dark ? 0.18 : 0.13);
      fg = Glass.error;
      label = '×';
    }
    return Container(
      height: 24,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            color: fg,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}
