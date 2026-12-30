import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/link_speed_badge.dart';
import 'package:flutter_hbb/mobile/pages/remote_page.dart';
import 'package:flutter_hbb/mobile/widgets/session_buttons.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/rdp_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeFFI extends Fake implements FFI {}

void main() {
  test('formats link upload and download speeds cleanly', () {
    expect(formatLinkRate(null), '--');
    expect(formatLinkRate(0), '0 B/s');
    expect(formatLinkRate(512, compact: true), '512B');
    expect(formatLinkRate(24 * 1024), '24 KB/s');
    expect(formatLinkRate(24 * 1024, compact: true), '24K');
    expect(formatLinkRate((1.5 * 1024 * 1024).round()), '1.5 MB/s');
    expect(formatLinkRate((1.5 * 1024 * 1024).round(), compact: true), '1.5M');
  });

  test('classifies link health into good, orange warn, and red bad', () {
    expect(linkHealthFor(delayMs: 22), LinkHealth.good);
    expect(linkHealthFor(delayMs: 99), LinkHealth.good);
    expect(linkHealthFor(delayMs: 100), LinkHealth.warn);
    expect(linkHealthFor(delayMs: 249), LinkHealth.warn);
    expect(linkHealthFor(delayMs: 250), LinkHealth.bad);
    expect(
        linkHealthFor(delayMs: 30, sinceDelay: const Duration(seconds: 4)),
        LinkHealth.warn);
    expect(
        linkHealthFor(delayMs: 30, sinceDelay: const Duration(seconds: 6)),
        LinkHealth.bad);
    expect(
        linkHealthFor(delayMs: 30, slowTriggered: true), LinkHealth.bad);
  });

  testWidgets(
      'LinkSpeedBadge fits beside back-to-menu on phone and tablet and updates live',
      (tester) async {
    final fake = _FakeFFI();
    final qm = QualityMonitorModel(WeakReference(fake));
    qm.updateQualityStatus({
      'speed': '1536.00kB/s',
      'down_bps': '${(1.5 * 1024 * 1024).round()}',
      'up_bps': '${24 * 1024}',
      'delay': '28',
    });

    for (final width in [360.0, 1024.0]) {
      final compact = width < 600;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          bottomNavigationBar: BottomAppBar(
            color: Colors.blueGrey.shade900,
            child: SizedBox(
              width: width,
              child: SessionBarRow(
                buttons: [
                  IconButton(onPressed: () {}, icon: const Icon(Icons.clear)),
                  IconButton(onPressed: () {}, icon: const Icon(Icons.tv)),
                  IconButton(onPressed: () {}, icon: const Icon(Icons.keyboard)),
                  IconButton(onPressed: () {}, icon: const Icon(Icons.more_vert)),
                ],
                end: [
                  LinkSpeedBadge(qm, compact: compact),
                  IconButton(
                      onPressed: () {},
                      icon: const Icon(Icons.cast_connected_rounded)),
                  IconButton(
                      onPressed: () {}, icon: const Icon(Icons.expand_more)),
                ],
              ),
            ),
          ),
        ),
      ));
      expect(tester.takeException(), isNull, reason: 'width=$width');
      expect(find.text(compact ? '24K' : '24 KB/s'), findsOneWidget);
      expect(find.text(compact ? '1.5M' : '1.5 MB/s'), findsOneWidget);
      expect(find.text('28ms'), findsOneWidget);
    }

    // Warn (orange) and Bad (red) transitions update immediately.
    qm.updateQualityStatus({'delay': '160'});
    await tester.pump();
    expect(find.text('160ms'), findsOneWidget);
    final warnText = tester.widget<Text>(find.text('160ms'));
    expect(warnText.style?.color, const Color(0xFFFFB74D));

    qm.updateQualityStatus({'delay': '340'});
    await tester.pump();
    expect(find.text('340ms'), findsOneWidget);
    final badText = tester.widget<Text>(find.text('340ms'));
    expect(badText.style?.color, const Color(0xFFFF6E6E));
  });

  test('formats RDP server bandwidth in Kbps and Mbps', () {
    expect(formatBandwidthKbps(null), '--');
    expect(formatBandwidthKbps(0), '--');
    expect(formatBandwidthKbps(850), '850 Kbps');
    expect(formatBandwidthKbps(850, compact: true), '850Kb');
    expect(formatBandwidthKbps(12500), '12.5 Mbps');
    expect(formatBandwidthKbps(12500, compact: true), '12.5Mb');
  });

  testWidgets('RdpLinkBadge shows live bandwidth and ping with health colors',
      (tester) async {
    final session = RdpSession(RdpDevice(key: 'r1', host: '127.0.0.1'), '');
    addTearDown(session.dispose);
    session.onNews({'e': 'net', 'rtt': 34, 'kbps': 15200});

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(child: RdpLinkBadge(session)),
      ),
    ));
    expect(find.text('15.2 Mbps'), findsOneWidget);
    expect(find.text('34ms'), findsOneWidget);
    expect(tester.widget<Text>(find.text('34ms')).style?.color,
        const Color(0xFF69F0AE));

    session.onNews({'e': 'net', 'rtt': 145});
    await tester.pump();
    expect(find.text('15.2 Mbps'), findsOneWidget);
    expect(find.text('145ms'), findsOneWidget);
    expect(tester.widget<Text>(find.text('145ms')).style?.color,
        const Color(0xFFFFB74D));

    session.updateDelay(310);
    await tester.pump();
    expect(find.text('310ms'), findsOneWidget);
    expect(tester.widget<Text>(find.text('310ms')).style?.color,
        const Color(0xFFFF6E6E));
  });

  testWidgets('SessionButtons exposes 1-tap touch/mouse toggle', (tester) async {
    var touch = true;
    await tester.pumpWidget(MaterialApp(
      home: StatefulBuilder(
        builder: (context, setState) => Scaffold(
          body: Stack(children: [
            SessionButtons(
              onKeyboard: () {},
              onScroll: (_) {},
              onMouse: (_, __) {},
              touchMode: touch,
              onToggleTouchMode: () => setState(() => touch = !touch),
              onMenu: () {},
            ),
          ]),
        ),
      ),
    ));
    expect(find.byIcon(Icons.touch_app_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.touch_app_rounded));
    await tester.pump();
    expect(touch, isFalse);
    expect(find.byIcon(Icons.near_me_rounded), findsOneWidget);
  });
}
