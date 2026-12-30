import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/active_sessions.dart';
import 'package:flutter_hbb/common/widgets/cast_view.dart';
import 'package:flutter_hbb/common/widgets/floating_notice.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/cast_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  final options = <String, String>{};

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) =>
      options[key] ?? '';

  @override
  Future<void> mainSetLocalOption(
      {required String key, required String value, dynamic hint}) async {
    options[key] = value;
  }
}

void main() {
  late List<Map<String, dynamic>> asked;
  late Map<String, dynamic> state;
  late CastModel model;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    platformFFI.setBindingForTesting(_Binding());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('mChannel'), (_) async => false);
    asked = [];
    state = {'phase': ''};
    model = CastModel(askForTest: (r) async {
      asked.add(r);
      switch (r['do']) {
        case 'find':
          return {
            'receivers': [
              {
                'id': 'a',
                'name': 'Living Room',
                'model': 'Chromecast Ultra',
                'ip': '10.0.0.5',
                'port': 8009
              },
              'nonsense'
            ],
            'displays': []
          };
        case 'start':
          state = {
            'phase': 'live',
            'name': r['name'],
            'w': 1920,
            'h': 1080,
            'fps': 30,
            'codec': 'h264',
            'kbps': 6100
          };
          return {'ok': true};
        case 'stop':
          state = {'phase': 'ended', 'error': ''};
          return {'ok': true};
      }
      return state;
    })
      ..watched = true;
  });

  Future<void> show(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: Center(
                    child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 420),
                        child: CastView(model)))))));
  }

  // A narrow phone, and a window of the PC.
  for (final size in const [Size(300, 700), Size(1000, 700)]) {
    testWidgets('a TV is chosen, shown and stopped at ${size.width}',
        (tester) async {
      await show(tester, size);
      expect(find.text('cast-none'), findsOneWidget);
      await model.search();
      await tester.pump();
      await tester.tap(find.text('4K'));
      await tester.pump();
      await tester.tap(find.text('60 FPS'));
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.text('Living Room'));
      await tester.tap(find.text('Living Room'));
      await tester.pump();
      final start = asked.firstWhere((r) => r['do'] == 'start');
      expect([start['ip'], start['w'], start['h'], start['fps'], start['sound']],
          ['10.0.0.5', 3840, 2160, 60, true]);
      // What the TV really gets.
      expect(find.text('1920×1080 · 30 FPS · H.264 · 6.1 Mbps'), findsOneWidget);
      expect(find.text('Living Room'), findsOneWidget);

      await tester.tap(find.text('cast-stop'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(model.state.value.running, isFalse);
      expect(model.error.value, isEmpty);
      // The choice stays for the next time.
      expect((model.height, model.fps), (2160, 60));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a cast that breaks says why', (tester) async {
    await show(tester, const Size(500, 700));
    state = {'phase': 'connecting', 'name': 'TV'};
    await model.look();
    await tester.pump();
    expect(find.text('Connecting...'), findsOneWidget);
    state = {'phase': 'ended', 'error': 'cast-lost'};
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('cast-lost'), findsOneWidget);
    expect(find.text('Miracast'), findsOneWidget);
  });

  testWidgets('the notice stays at the bottom also on a short page',
      (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    floatingNotices.show(message: 'new version');
    addTearDown(floatingNotices.clear);
    double? bottom;
    for (final height in [100.0, 2000.0]) {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: Stack(fit: StackFit.expand, children: [
        SingleChildScrollView(child: SizedBox(height: height)),
        const FloatingNoticeOverlay.mobile(),
      ]))));
      await tester.pump(const Duration(milliseconds: 400));
      final now = tester.getRect(find.text('new version')).bottom;
      expect(now, greaterThan(700));
      expect(now, bottom ?? now);
      bottom = now;
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('sidebar cast button has no text and reflects live state',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: Center(child: CastButton(model: model)))));
    expect(find.descendant(of: find.byType(CastButton), matching: find.byType(Text)),
        findsNothing);
    expect(find.byIcon(Icons.cast_rounded), findsOneWidget);
    state = {'phase': 'live', 'name': 'Living Room', 'w': 1920, 'h': 1080, 'fps': 60};
    await model.look();
    await tester.pump();
    expect(find.descendant(of: find.byType(CastButton), matching: find.byType(Text)),
        findsNothing);
    expect(find.byIcon(Icons.cast_connected_rounded), findsOneWidget);
    final stopping = model.stop();
    await tester.pump(const Duration(milliseconds: 400));
    await stopping;
  });

  testWidgets('cast dialog can be hidden while running without stopping cast',
      (tester) async {
    model.watched = false;
    final dialogs = OverlayDialogManager();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: globalKey,
        home: Scaffold(
            body: ElevatedButton(
                onPressed: () => showCastDialog(model: model, dialogs: dialogs),
                child: const Text('open')))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Close'), findsOneWidget);
    expect(find.text('Living Room'), findsOneWidget);

    await tester.tap(find.text('Living Room'));
    await tester.pump();
    expect(model.state.value.live, isTrue);
    expect(find.text('cast-hide'), findsOneWidget);

    await tester.tap(find.text('cast-hide'));
    await tester.pumpAndSettle();
    expect(find.byType(CastView), findsNothing);
    expect(model.state.value.live, isTrue);
    expect(model.watched, isFalse);

    final stopping = model.stop();
    await tester.pump(const Duration(milliseconds: 400));
    await stopping;
  });

  testWidgets('active cast card matches session card dimensions and stops cast',
      (tester) async {
    state = {
      'phase': 'live',
      'name': 'Xiaomi TV Box',
      'w': 1920,
      'h': 1080,
      'fps': 60,
      'codec': 'h264',
      'kbps': 6100,
    };
    await model.look();
    final castItem = castActiveSession(model)!;
    final items = [
      ActiveSession(
          icon: Icons.desktop_windows_outlined,
          title: 'Work PC',
          kind: 'active-remote',
          open: () {}),
      ActiveSession(
          icon: Icons.desktop_windows_rounded,
          title: 'Home PC',
          kind: 'rdp-title',
          open: () {},
          close: () {}),
      castItem,
    ];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(width: 480, child: ActiveSessionsList(items)))));
    await tester.pump();

    final cardFinder = find.descendant(
        of: find.byType(ActiveSessionsList), matching: find.byType(Material));
    // Every card has the exact same dimensions (Work PC without close, Home PC with close, Cast card).
    final workCard = tester.getSize(cardFinder.at(0));
    final homeCard = tester.getSize(cardFinder.at(1));
    final castCard = tester.getSize(cardFinder.at(3)); // index 2 is GlassIconButton's Material on Home PC
    expect(castCard, workCard);
    expect(castCard, homeCard);
    expect(find.text('Xiaomi TV Box'), findsOneWidget);
    expect(
        find.text('cast-title · 1920×1080 · 60 FPS · H.264 · 6.1 Mbps'),
        findsOneWidget);

    await tester.tap(find.byTooltip('cast-stop'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(model.state.value.running, isFalse);
    expect(castActiveSession(model), isNull);
  });
}
