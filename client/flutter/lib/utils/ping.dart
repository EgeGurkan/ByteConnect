import 'dart:async';

import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/floating_notice.dart';
import 'package:flutter_hbb/models/lan_model.dart';
import 'package:flutter_hbb/models/link_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Result of a single manual ping attempt.
class PingAttempt {
  final bool ok;
  final int? ms;
  final bool direct;

  const PingAttempt({
    required this.ok,
    this.ms,
    this.direct = false,
  });

  String get formattedMs {
    if (!ok || ms == null) return '×';
    if (ms! <= 0) return '<1 ms';
    return '$ms ms';
  }
}

/// Live state for a 5-ping diagnostic popup card.
class PingSessionState {
  final int id;
  final String deviceId;
  final String node;
  final String title;
  final String subtitle;
  final int total;
  final List<PingAttempt> attempts;
  final bool running;

  const PingSessionState({
    required this.id,
    required this.deviceId,
    this.node = '',
    required this.title,
    this.subtitle = '',
    this.total = 5,
    this.attempts = const [],
    this.running = true,
  });

  int get received => attempts.where((a) => a.ok).length;
  bool get online => received > 0;

  String get targetKey {
    final idKey = deviceId.trim().toLowerCase();
    if (idKey.isNotEmpty) return 'id:$idKey';
    final nodeKey = node.trim().toLowerCase();
    if (nodeKey.isNotEmpty) return 'node:$nodeKey';
    return '';
  }

  bool get direct {
    for (var i = attempts.length - 1; i >= 0; i--) {
      if (attempts[i].ok) return attempts[i].direct;
    }
    return false;
  }

  int? get avgMs {
    final values = [
      for (final a in attempts)
        if (a.ok && a.ms != null) a.ms!,
    ];
    if (values.isEmpty) return null;
    final sum = values.fold<int>(0, (acc, v) => acc + v);
    return (sum / values.length).round();
  }

  int? get minMs {
    int? m;
    for (final a in attempts) {
      if (a.ok && a.ms != null && (m == null || a.ms! < m)) m = a.ms!;
    }
    return m;
  }

  int? get maxMs {
    int? m;
    for (final a in attempts) {
      if (a.ok && a.ms != null && (m == null || a.ms! > m)) m = a.ms!;
    }
    return m;
  }

  String get formattedAvg {
    final a = avgMs;
    if (a == null) return '—';
    if (a <= 0) return '<1 ms';
    return '$a ms';
  }

  PingSessionState copyWith({
    List<PingAttempt>? attempts,
    bool? running,
  }) =>
      PingSessionState(
        id: id,
        deviceId: deviceId,
        node: node,
        title: title,
        subtitle: subtitle,
        total: total,
        attempts: attempts ?? this.attempts,
        running: running ?? this.running,
      );
}

int _nextPingSessionId = 1;

typedef LinkAskFn = Future<Map<String, dynamic>> Function(
    Map<String, dynamic> request);

/// Runs 5 background pings against a device (or LAN room member) and updates the
/// ByteNotes-style floating popup card live with per-ping latency, average ms, and
/// green/red online/offline status.
Future<PingSessionState> pingDevice({
  required String id,
  String node = '',
  String name = '',
  String ip = '',
  int count = 5,
  Duration interval = const Duration(milliseconds: 180),
  LinkAskFn? ask,
  bool syncStatus = true,
}) async {
  final sessionId = _nextPingSessionId++;
  final cleanId = id.trim();
  final cleanNode = node.trim();
  final displayTitle = name.trim().isNotEmpty
      ? name.trim()
      : (cleanId.isNotEmpty ? cleanId : cleanNode);
  final displaySubtitle = ip.trim().isNotEmpty
      ? ip.trim()
      : (cleanId.isNotEmpty && cleanId != displayTitle ? cleanId : '');

  var state = PingSessionState(
    id: sessionId,
    deviceId: cleanId,
    node: cleanNode,
    title: displayTitle,
    subtitle: displaySubtitle,
    total: count,
    attempts: const [],
    running: true,
  );
  floatingNotices.upsertPingSession(state);

  final requester = ask ?? linkModel.ask;
  final results = <PingAttempt>[];

  for (var i = 0; i < count; i++) {
    // Stop cleanly if the user dismissed this card or restarted a ping for the same device.
    if (!floatingNotices.hasPingSession(sessionId)) {
      return state.copyWith(running: false);
    }

    Map<String, dynamic> reply = const {};
    try {
      reply = await requester({
        'op': 'ping',
        if (cleanId.isNotEmpty) 'id': cleanId,
        if (cleanNode.isNotEmpty) 'node': cleanNode,
        'count': 1,
        'interval_ms': 0,
        'timeout_ms': i == 0 ? 3500 : 2200,
      });
    } catch (_) {
      reply = const {};
    }

    if (!floatingNotices.hasPingSession(sessionId)) {
      return state.copyWith(running: false);
    }

    PingAttempt attempt = const PingAttempt(ok: false);
    final rawAttempts = reply['attempts'];
    if (rawAttempts is List && rawAttempts.isNotEmpty && rawAttempts.first is Map) {
      final first = Map<String, dynamic>.from(rawAttempts.first as Map);
      final ok = first['ok'] == true;
      final ms = first['ms'] is num ? (first['ms'] as num).round() : null;
      attempt = PingAttempt(ok: ok, ms: ms, direct: first['direct'] == true);
    } else if (reply['online'] == true) {
      final ms = reply['avg_ms'] is num ? (reply['avg_ms'] as num).round() : 0;
      attempt = PingAttempt(ok: true, ms: ms, direct: reply['direct'] == true);
    }

    results.add(attempt);
    state = state.copyWith(
      attempts: List<PingAttempt>.unmodifiable(results),
      running: i + 1 < count,
    );
    floatingNotices.upsertPingSession(state);

    if (i + 1 < count && interval > Duration.zero) {
      await Future.delayed(interval);
    }
  }

  state = state.copyWith(running: false);
  if (floatingNotices.hasPingSession(sessionId)) {
    floatingNotices.upsertPingSession(state);
  }

  if (syncStatus) {
    try {
      if (cleanId.isNotEmpty) {
        platformFFI.tryHandle({
          'name': 'callback_query_onlines',
          'onlines': state.online ? cleanId : '',
          'offlines': state.online ? '' : cleanId,
        });
      }
      await linkModel.refresh();
      await lanModel.refresh();
    } catch (_) {}
  }

  return state;
}

bool _probing = false;

/// Actively sends 5 pings per target in parallel via the engine (`op: "probe"`)
/// and updates online/offline status across lists and LAN rooms.
Future<void> probeDevices5x({
  List<String> ids = const [],
  List<Map<String, String>> targets = const [],
  int count = 5,
  LinkAskFn? ask,
  bool syncStatus = true,
}) async {
  if (_probing) return;
  _probing = true;
  try {
    final cleanIds = <String>{
      for (final id in ids)
        if (id.trim().isNotEmpty) id.trim(),
    }.toList();
    final cleanTargets = <Map<String, String>>[
      for (final t in targets)
        if ((t['id'] ?? '').trim().isNotEmpty ||
            (t['node'] ?? '').trim().isNotEmpty)
          {
            if ((t['id'] ?? '').trim().isNotEmpty) 'id': t['id']!.trim(),
            if ((t['node'] ?? '').trim().isNotEmpty) 'node': t['node']!.trim(),
          },
    ];
    final requester = ask ?? linkModel.ask;
    if (cleanIds.isEmpty && cleanTargets.isEmpty) {
      if (syncStatus) {
        await requester({'op': 'hurry'});
        await Future.wait([linkModel.refresh(), lanModel.refresh()]);
      }
      return;
    }

    final reply = await requester({
      'op': 'probe',
      'count': count,
      if (cleanIds.isNotEmpty) 'ids': cleanIds,
      if (cleanTargets.isNotEmpty) 'targets': cleanTargets,
    });

    if (syncStatus) {
      try {
        final online = (reply['online'] as List?)
                ?.whereType<String>()
                .where((s) => s.isNotEmpty)
                .toList() ??
            const <String>[];
        final offline = (reply['offline'] as List?)
                ?.whereType<String>()
                .where((s) => s.isNotEmpty)
                .toList() ??
            const <String>[];
        if (online.isNotEmpty || offline.isNotEmpty) {
          platformFFI.tryHandle({
            'name': 'callback_query_onlines',
            'onlines': online.join(','),
            'offlines': offline.join(','),
          });
        }
        await Future.wait([linkModel.refresh(), lanModel.refresh()]);
      } catch (_) {}
    }
  } finally {
    _probing = false;
  }
}
