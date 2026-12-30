// Live upload/download speed and ping indicator for an active remote session.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/model.dart';
import '../../models/rdp_model.dart';

enum LinkHealth { good, warn, bad }

/// Evaluates link health from ping latency, reply staleness, and slow-link state.
/// Warning (orange) starts at >= 100 ms or >= 3 s silent; bad (red) at >= 250 ms,
/// >= 6 s silent, or when slow-link protection triggered.
LinkHealth linkHealthFor({
  int? delayMs,
  Duration? sinceDelay,
  bool slowTriggered = false,
}) {
  if (slowTriggered) return LinkHealth.bad;
  if (delayMs != null && delayMs >= 250) return LinkHealth.bad;
  if (sinceDelay != null && sinceDelay >= const Duration(seconds: 6)) {
    return LinkHealth.bad;
  }
  if (delayMs != null && delayMs >= 100) return LinkHealth.warn;
  if (sinceDelay != null && sinceDelay >= const Duration(seconds: 3)) {
    return LinkHealth.warn;
  }
  return LinkHealth.good;
}

/// Formats bytes per second cleanly without layout jitter.
String formatLinkRate(int? bytesPerSec, {bool compact = false}) {
  if (bytesPerSec == null || bytesPerSec < 0) return '--';
  if (bytesPerSec < 1024) {
    return compact ? '${bytesPerSec}B' : '$bytesPerSec B/s';
  }
  if (bytesPerSec < 1024 * 1024) {
    final kb = bytesPerSec / 1024.0;
    final text = kb >= 100 ? kb.round().toString() : kb.toStringAsFixed(0);
    return compact ? '${text}K' : '$text KB/s';
  }
  final mb = bytesPerSec / (1024.0 * 1024.0);
  final text = mb >= 10 ? mb.toStringAsFixed(1) : mb.toStringAsFixed(1);
  return compact ? '${text}M' : '$text MB/s';
}

/// Compact pill displaying upload (↑), download (↓) speed and ping (ms),
/// turning orange on elevated latency/stalls and red on poor links.
class LinkSpeedBadge extends StatelessWidget {
  final QualityMonitorModel model;
  final bool compact;
  final bool floating;
  final bool onLightSurface;

  const LinkSpeedBadge(
    this.model, {
    super.key,
    this.compact = false,
    this.floating = false,
    this.onLightSurface = false,
  });

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: model,
      child: Consumer<QualityMonitorModel>(
        builder: (context, qm, _) {
          final d = qm.data;
          final sinceDelay = d.lastDelayAt == null
              ? null
              : DateTime.now().difference(d.lastDelayAt!);
          final health = linkHealthFor(
            delayMs: d.delayMs,
            sinceDelay: sinceDelay,
            slowTriggered: qm.plainNow,
          );

          final Color accent;
          final Color bg;
          final Color border;
          switch (health) {
            case LinkHealth.good:
              accent = onLightSurface
                  ? const Color(0xFF1B5E20)
                  : const Color(0xFF69F0AE);
              bg = floating
                  ? Colors.black.withOpacity(0.55)
                  : (onLightSurface
                      ? Colors.black.withOpacity(0.06)
                      : Colors.black.withOpacity(0.24));
              border = onLightSurface
                  ? Colors.black.withOpacity(0.12)
                  : Colors.white.withOpacity(0.16);
              break;
            case LinkHealth.warn:
              accent = onLightSurface
                  ? const Color(0xFFE65100)
                  : const Color(0xFFFFB74D);
              bg = const Color(0xFFFF9800).withOpacity(floating ? 0.30 : 0.24);
              border = const Color(0xFFFFB74D).withOpacity(0.65);
              break;
            case LinkHealth.bad:
              accent = onLightSurface
                  ? const Color(0xFFC62828)
                  : const Color(0xFFFF6E6E);
              bg = const Color(0xFFF44336).withOpacity(floating ? 0.36 : 0.30);
              border = const Color(0xFFFF6E6E).withOpacity(0.75);
              break;
          }

          final baseText = health == LinkHealth.good
              ? (onLightSurface ? Colors.black87 : Colors.white)
              : accent;

          final upText = formatLinkRate(d.upBps, compact: compact);
          final downText = formatLinkRate(d.downBps, compact: compact);
          final msText = d.delayMs != null ? '${d.delayMs}ms' : '--ms';

          final textStyle = TextStyle(
            color: baseText,
            fontSize: compact ? 10.5 : 11.5,
            fontWeight: FontWeight.w600,
            height: 1.15,
            fontFeatures: const [FontFeature.tabularFigures()],
            decoration: TextDecoration.none,
          );
          final pingStyle = textStyle.copyWith(color: accent);

          final Widget content;
          if (compact) {
            content = Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.arrow_upward_rounded,
                        size: 11, color: baseText.withOpacity(0.85)),
                    Text(upText, style: textStyle),
                    const SizedBox(width: 4),
                    Icon(Icons.arrow_downward_rounded,
                        size: 11, color: baseText.withOpacity(0.85)),
                    Text(downText, style: textStyle),
                  ],
                ),
                Text(msText, style: pingStyle),
              ],
            );
          } else {
            content = Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.arrow_upward_rounded,
                    size: 13, color: baseText.withOpacity(0.85)),
                const SizedBox(width: 1),
                Text(upText, style: textStyle),
                const SizedBox(width: 7),
                Icon(Icons.arrow_downward_rounded,
                    size: 13, color: baseText.withOpacity(0.85)),
                const SizedBox(width: 1),
                Text(downText, style: textStyle),
                const SizedBox(width: 7),
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: accent,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 4),
                Text(msText, style: pingStyle),
              ],
            );
          }

          return Container(
            margin: const EdgeInsets.symmetric(horizontal: 4),
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 6 : 9,
              vertical: compact ? 3 : 4,
            ),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: border, width: 1),
            ),
            child: content,
          );
        },
      ),
    );
  }
}

/// Compact pill displaying live RDP upload (↑), download (↓) speed and ping (ms),
/// sharing the same green / orange / red link health coding as [LinkSpeedBadge].
class RdpLinkBadge extends StatelessWidget {
  final RdpSession session;
  final bool compact;
  final bool floating;
  final bool onLightSurface;

  const RdpLinkBadge(
    this.session, {
    super.key,
    this.compact = false,
    this.floating = false,
    this.onLightSurface = false,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<RdpLinkStats>(
      valueListenable: session.linkStats,
      builder: (context, stats, _) {
        final health = linkHealthFor(
          delayMs: stats.delayMs,
          slowTriggered: session.state == RdpState.again || session.plain,
        );

        final Color accent;
        final Color bg;
        final Color border;
        switch (health) {
          case LinkHealth.good:
            accent = onLightSurface
                ? const Color(0xFF1B5E20)
                : const Color(0xFF69F0AE);
            bg = floating
                ? Colors.black.withOpacity(0.55)
                : (onLightSurface
                    ? Colors.black.withOpacity(0.06)
                    : Colors.black.withOpacity(0.24));
            border = onLightSurface
                ? Colors.black.withOpacity(0.12)
                : Colors.white.withOpacity(0.16);
            break;
          case LinkHealth.warn:
            accent = onLightSurface
                ? const Color(0xFFE65100)
                : const Color(0xFFFFB74D);
            bg = const Color(0xFFFF9800).withOpacity(floating ? 0.30 : 0.24);
            border = const Color(0xFFFFB74D).withOpacity(0.65);
            break;
          case LinkHealth.bad:
            accent = onLightSurface
                ? const Color(0xFFC62828)
                : const Color(0xFFFF6E6E);
            bg = const Color(0xFFF44336).withOpacity(floating ? 0.36 : 0.30);
            border = const Color(0xFFFF6E6E).withOpacity(0.75);
            break;
        }

        final baseText = health == LinkHealth.good
            ? (onLightSurface ? Colors.black87 : Colors.white)
            : accent;
        final upText = formatLinkRate(stats.upBps, compact: compact);
        final downText = formatLinkRate(stats.downBps, compact: compact);
        final msText = stats.delayMs != null ? '${stats.delayMs}ms' : '--ms';

        final textStyle = TextStyle(
          color: baseText,
          fontSize: compact ? 11.0 : 12.5,
          fontWeight: FontWeight.w600,
          height: 1.2,
          fontFeatures: const [FontFeature.tabularFigures()],
          decoration: TextDecoration.none,
        );
        final pingStyle = textStyle.copyWith(color: accent);

        return Container(
          margin: const EdgeInsets.symmetric(horizontal: 4),
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 8 : 12,
            vertical: compact ? 4 : 7,
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: border, width: 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.arrow_upward_rounded,
                  size: compact ? 12 : 14, color: baseText.withOpacity(0.85)),
              const SizedBox(width: 2),
              Text(upText, style: textStyle),
              const SizedBox(width: 9),
              Icon(Icons.arrow_downward_rounded,
                  size: compact ? 12 : 14, color: baseText.withOpacity(0.85)),
              const SizedBox(width: 2),
              Text(downText, style: textStyle),
              const SizedBox(width: 9),
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: accent,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 5),
              Text(msText, style: pingStyle),
            ],
          ),
        );
      },
    );
  }
}

/// On-demand popup showing live upload, download speed and ping for an RDP session.
/// Samples only while open so closed sessions incur zero extra background polling.
class RdpStatsDialog extends StatefulWidget {
  final RdpSession session;
  final String title;
  final String heading;
  final String closeLabel;

  const RdpStatsDialog({
    super.key,
    required this.session,
    required this.title,
    required this.heading,
    required this.closeLabel,
  });

  @override
  State<RdpStatsDialog> createState() => _RdpStatsDialogState();
}

class _RdpStatsDialogState extends State<RdpStatsDialog> {
  @override
  void initState() {
    super.initState();
    widget.session.startStatsWatch();
  }

  @override
  void dispose() {
    widget.session.stopStatsWatch();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final light = Theme.of(context).brightness == Brightness.light;
    return AlertDialog(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(widget.heading, style: const TextStyle(fontSize: 17)),
          if (widget.title.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.normal,
                color: Theme.of(context).textTheme.bodySmall?.color,
              ),
            ),
          ],
        ],
      ),
      content: Center(
        heightFactor: 1,
        child: RdpLinkBadge(
          widget.session,
          onLightSurface: light,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(widget.closeLabel),
        ),
      ],
    );
  }
}
