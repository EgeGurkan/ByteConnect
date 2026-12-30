import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/active_sessions.dart';
import 'package:flutter_hbb/common/widgets/connecting_text.dart';
import 'package:flutter_hbb/common/widgets/rdp_page.dart';
import 'package:flutter_hbb/desktop/widgets/window_frame.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/link_model.dart';
import 'package:flutter_hbb/models/live_sessions.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/rdp_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';

class _Binding extends Fake implements RustdeskImpl {
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';
}

class _Wakelock extends WakelockPlusPlatformInterface {
  final List<bool> asked;
  _Wakelock(this.asked);
  @override
  bool get isMock => true;
  @override
  Future<void> toggle({required bool enable}) async => asked.add(enable);
  @override
  Future<bool> get enabled async => asked.lastOrNull ?? false;
}

void main() {
  setUp(() {
    desktopType = DesktopType.main;
    TestWidgetsFlutterBinding.ensureInitialized();
    platformFFI.setBindingForTesting(_Binding());
    for (final name in ['window_manager', 'mChannel']) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), (_) async => false);
    }
  });

  test('a computer that is off is woken up, and the window says so', () {
    LinkDevice device(Map<String, dynamic> more) =>
        LinkDevice({'id': 'pc', 'os': 'Windows', ...more});
    expect(connectingText(null), 'Connecting...');
    expect(connectingText(device({'online': true, 'wake': true})),
        'Connecting...');
    expect(connectingText(device({'wake': true})), 'connecting-wake');
    // Nobody knows how to wake these.
    expect(connectingText(device({})), 'connecting-offline');
    expect(connectingText(device({'wake': true, 'os': 'Android'})),
        'connecting-offline');
  });

  test('a window says what is open in it', () {
    expect(readWindowSessions(WindowType.RemoteDesktop, 'a,b'),
        [('a', 'a'), ('b', 'b')]);
    expect(readWindowSessions(WindowType.Terminal, 'my_pc_0,my_pc_1,x_0'),
        [('my_pc', 'my_pc'), ('x', 'x')]);
    expect(
        readWindowSessions(
            WindowType.Rdp, jsonEncode({'key': 'k', 'title': 'Work'})),
        [('k', 'Work')]);
    for (final nothing in [null, '', 7]) {
      expect(readWindowSessions(WindowType.FileTransfer, nothing), isEmpty);
      expect(readWindowSessions(WindowType.Rdp, nothing), isEmpty);
    }
    expect(readWindowSessions(WindowType.Rdp, 'no json'), isEmpty);
  });

  test('the screen stays on until the last session is over', () async {
    final asked = <bool>[];
    final wakelock = WakelockPlusPlatformInterface.instance;
    addTearDown(() => WakelockPlusPlatformInterface.instance = wakelock);
    WakelockPlusPlatformInterface.instance = _Wakelock(asked);
    final a = UniqueKey(), b = UniqueKey();
    WakelockManager.enable(a, isServer: true);
    WakelockManager.enable(b, isServer: true);
    WakelockManager.disable(a);
    await Future.delayed(Duration.zero);
    expect(asked, [true]);
    WakelockManager.disable(b);
    await Future.delayed(Duration.zero);
    expect(asked, [true, false]);
  });

  testWidgets('one tap goes back, the cross ends it', (tester) async {
    final done = <String>[];
    Future<void> show(List<ActiveSession> all) => tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(width: 320, child: ActiveSessionsList(all)))));
    await show([
      ActiveSession(
          icon: Icons.abc,
          title: 'A computer with quite a long name that has no room',
          kind: 'active-remote',
          open: () => done.add('open'),
          close: () => done.add('close')),
      ActiveSession(
          icon: Icons.abc,
          title: 'Work',
          kind: 'rdp-title',
          connected: false,
          open: () {}),
    ]);
    expect(tester.takeException(), isNull);
    expect(find.text('rdp-title · active-lost'), findsOneWidget);
    // A window of a computer has its own button for that.
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.tap(find.textContaining('A computer'));
    expect(done, ['close', 'open']);
    await show([]);
    expect(find.text('active-none'), findsOneWidget);
  });

  testWidgets('a session goes on behind the menu and is the same afterwards',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        navigatorKey: globalKey, home: const Scaffold(body: Text('menu'))));
    settle() async {
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    liveSessions.openRdp(RdpDevice(key: 'a', host: 'pc-a'), 'x');
    await settle();
    expect(find.byType(RdpPage), findsOneWidget);
    final first = liveSessions.all.single;

    liveSessions.toMenu();
    await settle();
    expect(find.byType(RdpPage), findsNothing);
    expect(find.text('menu'), findsOneWidget);
    expect(liveSessions.all, [first]);

    // A second one beside it, and straight to the first one from there.
    liveSessions.openRdp(RdpDevice(key: 'b', host: 'pc-b'), 'x');
    await settle();
    expect(liveSessions.all.length, 2);
    liveSessions.show(first);
    await settle();
    expect(find.byType(RdpPage), findsOneWidget);
    expect(tester.widget<RdpPage>(find.byType(RdpPage)).live, first);

    // The same computer again is no new session.
    liveSessions.toMenu();
    await settle();
    liveSessions.openRdp(RdpDevice(key: 'a', host: 'pc-a'), 'x');
    await settle();
    expect(liveSessions.all.length, 2);
    expect(liveSessions.shown, first);

    // Somebody ends the one on the screen, then the one that waits.
    await liveSessions.close(first);
    await settle();
    expect(find.text('menu'), findsOneWidget);
    expect(liveSessions.all.single.id, 'b');
    await liveSessions.close(liveSessions.all.single);
    await settle();
    expect(liveSessions.all, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the menu of an RDP session leads back to the open ones',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        navigatorKey: globalKey, home: const Scaffold(body: Text('menu'))));
    settle() async {
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    liveSessions.openRdp(RdpDevice(key: 'a', host: 'pc-a'), 'x');
    await settle();
    final s = liveSessions.all.single;
    // Before everything else in the list. A window of a computer does not have it.
    final own = [(Icons.abc, 'own', () {})];
    expect(rdpMenu(null, own), own);
    final menu = rdpMenu(s, own);
    expect([for (final m in menu) m.$2], ['active-title', 'own']);
    menu.first.$3();
    await settle();
    expect(find.text('menu'), findsOneWidget);
    expect(liveSessions.all, [s]);
    s.rdp!.onNews({'e': 'connected'});
    expect(s.connected, true);
    await liveSessions.close(s);
    await settle();
  });

  testWidgets('the window can be moved and resized while a dialog is open',
      (tester) async {
    final asked = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'),
            (call) async {
      asked.add(call.method);
      return false;
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 700);
    addTearDown(tester.view.reset);
    final barTaps = <int>[];
    await tester.pumpWidget(MaterialApp(
        navigatorKey: globalKey,
        navigatorObservers: [OpenDialogs()],
        builder: (_, child) => MainWindowFrame(child: child!),
        home: Scaffold(
            body: Align(
                alignment: Alignment.topLeft,
                child: GestureDetector(
                    onTap: () => barTaps.add(1),
                    child: const SizedBox(
                        width: 200, height: 30, child: Text('bar')))))));
    await tester.pump();
    Future<void> drag(Offset from) async {
      asked.clear();
      await tester.dragFrom(from, const Offset(30, 30));
      await tester.pumpAndSettle();
    }

    // One of Flutter covers everything, also the bar.
    showDialog<void>(
        context: globalKey.currentContext!,
        barrierDismissible: false,
        builder: (_) => const AlertDialog(title: Text('x')));
    await tester.pumpAndSettle();
    expect(OpenDialogs.count.value, 1);
    await drag(const Offset(400, 20));
    expect(asked, contains('startDragging'));
    // Windows itself takes care of the other edges.
    for (final edge in const [Offset(1, 1), Offset(450, 1), Offset(899, 1)]) {
      await drag(edge);
      expect(asked, contains('startResizing'), reason: '$edge');
    }
    globalKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(OpenDialogs.count.value, 0);

    // One of the app leaves the bar free, so everything in it works.
    final manager = OverlayDialogManager();
    manager.show((_, close, __) =>
        CustomAlertDialog(title: const Text('own'), content: const Text('y')));
    await tester.pumpAndSettle();
    expect(find.text('own'), findsOneWidget);
    if (desktopType == DesktopType.main) {
      await tester.tapAt(const Offset(50, 15));
      expect(barTaps, isNotEmpty);
    }
    await drag(const Offset(450, 1));
    expect(asked, contains('startResizing'));
    manager.dismissAll();
    await tester.pumpAndSettle();
  });
}
