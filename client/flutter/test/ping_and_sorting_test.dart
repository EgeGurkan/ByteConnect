import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/floating_notice.dart';
import 'package:flutter_hbb/common/widgets/peers_view.dart';
import 'package:flutter_hbb/models/lan_model.dart';
import 'package:flutter_hbb/utils/ping.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('LanModel.orderedMembers always keeps self at top across all sort modes',
      () {
    final model = LanModel();
    final room = LanRoom({
      'rid': 'room-1',
      'name': 'Home',
      'ip': '10.201.1.2/24',
      'members': [
        {
          'id': 1,
          'name': 'Çalışma PC',
          'device': 'pc-1',
          'node': 'n1',
          'ip': '10.201.1.1',
          'joined': 300,
          'me': false,
        },
        {
          'id': 2,
          'name': 'MyPhone',
          'device': 'phone-self',
          'node': 'n2',
          'ip': '10.201.1.2',
          'joined': 200,
          'me': true,
        },
        {
          'id': 3,
          'name': 'AlphaTablet',
          'device': 'tab-1',
          'node': 'n3',
          'ip': '10.201.1.3',
          'joined': 100,
          'me': false,
        },
        {
          'id': 4,
          'name': 'BetaLaptop',
          'device': 'lap-1',
          'node': 'n4',
          'ip': '10.201.1.4',
          'joined': 400,
          'me': false,
        },
      ],
    }, const {});

    // Default: Join time ascending, with self (id 2) pinned at index 0.
    expect(model.orderedMembers(room).map((m) => m.id), [2, 3, 1, 4]);

    // Toggle join time descending -> self STILL pinned at index 0.
    model.selectMemberSort('room-1', LanRoomSort.joined, room);
    expect(model.orderedMembers(room).map((m) => m.id), [2, 4, 1, 3]);

    // Alphabetical ascending (Turkish-aware: AlphaTablet, BetaLaptop, Çalışma PC), self first.
    model.selectMemberSort('room-1', LanRoomSort.alphabetical, room);
    expect(model.orderedMembers(room).map((m) => m.id), [2, 3, 4, 1]);

    // Alphabetical descending -> self STILL first.
    model.selectMemberSort('room-1', LanRoomSort.alphabetical, room);
    expect(model.orderedMembers(room).map((m) => m.id), [2, 1, 4, 3]);

    // Manual reorder of non-self members switches to custom mode and keeps self first.
    final others = model.orderedMembers(room).where((m) => !m.me).toList();
    model.reorderMembers('room-1', 2, 0, others); // move AlphaTablet (3) to top of others
    expect(model.memberOrderOf('room-1').mode, LanRoomSort.custom);
    expect(model.orderedMembers(room).map((m) => m.id), [2, 3, 1, 4]);
  });

  test('pingDevice runs 5 pings and computes average + online/offline state',
      () async {
    floatingNotices.clear();
    final latencies = [12, 18, 20, null, 14];
    var idx = 0;

    final res = await pingDevice(
      id: 'pc-home',
      name: 'Ev PC',
      count: 5,
      interval: Duration.zero,
      syncStatus: false,
      ask: (req) async {
        expect(req['op'], 'ping');
        expect(req['id'], 'pc-home');
        final ms = latencies[idx++];
        return {
          'ok': true,
          'online': ms != null,
          'attempts': [
            {'ok': ms != null, 'ms': ms, 'direct': true}
          ],
        };
      },
    );

    expect(res.running, false);
    expect(res.online, true);
    expect(res.received, 4);
    expect(res.total, 5);
    expect(res.avgMs, 16); // (12+18+20+14)/4 = 16
    expect(res.direct, true);
    expect(floatingNotices.latestPingSession?.avgMs, 16);

    final offlineRes = await pingDevice(
      id: 'pc-off',
      name: 'Kapalı PC',
      count: 5,
      interval: Duration.zero,
      syncStatus: false,
      ask: (_) async => {
        'ok': true,
        'online': false,
        'attempts': [
          {'ok': false, 'ms': null, 'direct': false}
        ],
      },
    );

    expect(offlineRes.running, false);
    expect(offlineRes.online, false);
    expect(offlineRes.received, 0);
    expect(offlineRes.avgMs, null);
    floatingNotices.clear();
  });

  test('probeDevices5x sends count=5 with deduplicated ids and targets',
      () async {
    Map<String, dynamic>? captured;
    await probeDevices5x(
      ids: ['a', 'b', 'a', ' '],
      targets: [
        {'id': 'c', 'node': 'node-c'},
      ],
      syncStatus: false,
      ask: (req) async {
        captured = req;
        return {'ok': true, 'online': ['a'], 'offline': ['b']};
      },
    );

    expect(captured?['op'], 'probe');
    expect(captured?['count'], 5);
    expect(captured?['ids'], ['a', 'b']);
    expect(captured?['targets'], [
      {'id': 'c', 'node': 'node-c'}
    ]);
  });

  testWidgets(
      'FloatingPingCard renders online green speeds/average, offline red, and hover-to-pause',
      (tester) async {
    var dismissed = false;
    final onlineSession = PingSessionState(
      id: 1,
      deviceId: 'pc-1',
      title: 'Ev Bilgisayarı',
      subtitle: '10.201.1.1',
      total: 5,
      running: false,
      attempts: const [
        PingAttempt(ok: true, ms: 10, direct: true),
        PingAttempt(ok: true, ms: 14, direct: true),
        PingAttempt(ok: true, ms: 12, direct: true),
        PingAttempt(ok: false),
        PingAttempt(ok: true, ms: 16, direct: true),
      ],
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 264,
            child: FloatingPingCard(
              session: onlineSession,
              radius: 14,
              autoCloseDuration: const Duration(milliseconds: 500),
              onDismiss: () => dismissed = true,
              onRetry: () {},
            ),
          ),
        ),
      ),
    ));

    expect(find.text('Ev Bilgisayarı'), findsOneWidget);
    expect(find.text('Online'), findsOneWidget);
    expect(find.text('10 ms'), findsOneWidget);
    expect(find.text('16 ms'), findsOneWidget);
    expect(find.text('×'), findsOneWidget);
    expect(find.text('Average: 13 ms'), findsOneWidget);
    expect(find.text('4/5'), findsOneWidget);

    // Hover pauses auto-dismiss.
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveTo(tester.getCenter(find.byType(FloatingPingCard)));
    await tester.pump(const Duration(seconds: 2));
    expect(dismissed, false);

    // Exit resumes countdown and dismisses.
    await gesture.moveTo(const Offset(1, 1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump(const Duration(milliseconds: 300));
    expect(dismissed, true);

    // Render offline red state.
    final offlineSession = PingSessionState(
      id: 2,
      deviceId: 'pc-2',
      title: 'Kapalı Cihaz',
      total: 5,
      running: false,
      attempts: const [
        PingAttempt(ok: false),
        PingAttempt(ok: false),
        PingAttempt(ok: false),
        PingAttempt(ok: false),
        PingAttempt(ok: false),
      ],
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 264,
            child: FloatingPingCard(
              session: offlineSession,
              radius: 14,
              onDismiss: () {},
            ),
          ),
        ),
      ),
    ));

    expect(find.text('Kapalı Cihaz'), findsOneWidget);
    expect(find.text('Offline'), findsOneWidget);
    expect(find.text('No response'), findsOneWidget);
    expect(find.text('0/5'), findsOneWidget);
  });

  test('probeDevices5x single-flight guard prevents overlapping refresh storms',
      () async {
    var calls = 0;
    final first = probeDevices5x(
      ids: ['a', 'b'],
      syncStatus: false,
      ask: (_) async {
        calls++;
        await Future.delayed(const Duration(milliseconds: 60));
        return {'ok': true, 'online': ['a'], 'offline': ['b']};
      },
    );
    final second = probeDevices5x(
      ids: ['a', 'b'],
      syncStatus: false,
      ask: (_) async {
        calls++;
        return {'ok': true, 'online': ['a'], 'offline': ['b']};
      },
    );
    await Future.wait([first, second]);
    expect(calls, 1);
  });

  test('pingDevice cancels cleanly when dismissed mid-run', () async {
    floatingNotices.clear();
    var calls = 0;
    final res = await pingDevice(
      id: 'cancel-me',
      name: 'Cancel Test',
      count: 5,
      interval: Duration.zero,
      syncStatus: false,
      ask: (_) async {
        calls++;
        if (calls == 2) {
          floatingNotices.dismissPingSession();
        }
        return {
          'ok': true,
          'online': true,
          'attempts': [
            {'ok': true, 'ms': 10, 'direct': true}
          ],
        };
      },
    );
    expect(calls, 2);
    expect(res.running, false);
    expect(floatingNotices.pingSessions, isEmpty);
  });

  test('pingDevice stacks concurrent pings for different devices independently',
      () async {
    floatingNotices.clear();
    final f1 = pingDevice(
      id: 'pc-alpha',
      name: 'Alpha PC',
      count: 3,
      interval: const Duration(milliseconds: 10),
      syncStatus: false,
      ask: (_) async => {
        'ok': true,
        'online': true,
        'attempts': [
          {'ok': true, 'ms': 11, 'direct': true}
        ],
      },
    );
    final f2 = pingDevice(
      id: 'pc-beta',
      name: 'Beta Tablet',
      count: 3,
      interval: const Duration(milliseconds: 10),
      syncStatus: false,
      ask: (_) async => {
        'ok': true,
        'online': true,
        'attempts': [
          {'ok': true, 'ms': 24, 'direct': false}
        ],
      },
    );

    final results = await Future.wait([f1, f2]);
    expect(results[0].avgMs, 11);
    expect(results[1].avgMs, 24);
    expect(floatingNotices.pingSessions.length, 2);
    expect(
      floatingNotices.pingSessions.map((s) => s.deviceId).toSet(),
      {'pc-alpha', 'pc-beta'},
    );

    // Re-pinging an already shown device updates/replaces its card rather than duplicating it.
    await pingDevice(
      id: 'pc-alpha',
      name: 'Alpha PC',
      count: 2,
      interval: Duration.zero,
      syncStatus: false,
      ask: (_) async => {
        'ok': true,
        'online': true,
        'attempts': [
          {'ok': true, 'ms': 9, 'direct': true}
        ],
      },
    );
    expect(floatingNotices.pingSessions.length, 2);
    expect(
      floatingNotices.pingSessions
          .firstWhere((s) => s.deviceId == 'pc-alpha')
          .avgMs,
      9,
    );
    floatingNotices.clear();
  });

  test('PeerSortType.recentValues includes Default plus standard sort options',
      () {
    expect(PeerSortType.recentValues.first, PeerSortType.recent);
    expect(PeerSortType.recentValues, containsAll(PeerSortType.values));
  });

  testWidgets('FloatingPingCard renders cleanly at narrow 236px sidebar width',
      (tester) async {
    final session = PingSessionState(
      id: 9,
      deviceId: 'narrow-pc',
      title: 'Very Long Computer Name For Sidebar',
      subtitle: '10.201.195.1',
      total: 5,
      running: false,
      attempts: const [
        PingAttempt(ok: true, ms: 120, direct: false),
        PingAttempt(ok: true, ms: 98, direct: false),
        PingAttempt(ok: false),
        PingAttempt(ok: true, ms: 105, direct: false),
        PingAttempt(ok: true, ms: 112, direct: false),
      ],
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 236,
            child: FloatingPingCard(
              session: session,
              radius: 11,
              onDismiss: () {},
              onRetry: () {},
            ),
          ),
        ),
      ),
    ));

    expect(tester.takeException(), isNull);
    expect(find.text('120 ms'), findsOneWidget);
    expect(find.text('Average: 109 ms'), findsOneWidget);
  });
}
