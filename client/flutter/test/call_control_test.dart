import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/call_view.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/call_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/tv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

/// Writes down what the core is asked.
class _Binding extends Fake implements RustdeskImpl {
  final asked = <Map<String, dynamic>>[];
  bool ready = true;

  Iterable<Map<String, dynamic>> get said =>
      asked.where((a) => a['op'] == 'signal').map((a) => Map.from(a['v']));

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  Future<String> mainGetMyId({dynamic hint}) async => '123 456';

  @override
  Future<void> mainSetCommon(
      {required String key, required String value, dynamic hint}) async {}

  @override
  Future<String> mainGetCommon({required String key, dynamic hint}) async {
    final a = Map<String, dynamic>.from(jsonDecode(key.substring(5)));
    asked.add(a);
    return jsonEncode({'ok': true, if (a['op'] == 'let-in') 'ready': ready});
  }
}

class _Screen extends Fake implements MediaStream {
  @override
  List<MediaStreamTrack> getAudioTracks() => [];
  @override
  List<MediaStreamTrack> getVideoTracks() => [];
  @override
  List<MediaStreamTrack> getTracks() => [];
  @override
  Future<void> dispose() async {}
}

const _place = CallPlace.device('theirs');

void main() {
  late _Binding core;
  late CallModel m;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    platformFFI.setBindingForTesting(core = _Binding());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('window_manager'), (_) async => false);
    m = callModel..myNode = 'mine';
    m.active = ActiveCall(_place, callNumber(_place, 'mine'), CallKind.audio, false);
  });

  tearDown(() async {
    await m.leave(tell: false);
    m.controls = null;
    m.others.clear();
  });

  Future<void> hear(Map<String, dynamic> v) =>
      m.take({'node': 'theirs', 'v': v});
  Future<void> here({bool screen = true, bool lends = true}) =>
      hear({'t': 'here', 'visit': 'v1', 'screen': screen, if (lends) 'lends': true});

  test('a shared screen is only watched when the user says so', () async {
    await here();
    expect(m.sharers.single.node, 'theirs');
    expect(m.watching, isEmpty);
    m.watch('theirs', true);
    await here();
    expect(m.watching, {'theirs'});
    // A new sharing is a new question.
    await here(screen: false);
    await here();
    expect(m.watching, isEmpty);
    expect(core.said.last['watch'], isNull);
  });

  test('the user asks, and controls once the other one allows it', () async {
    await here();
    m.watch('theirs', true);
    m.askControl('theirs');
    expect(m.asks, 'theirs');
    expect(core.said.last, {'t': 'control-ask'});
    await hear({'t': 'control', 'ok': false});
    expect([m.asks, m.controls], [null, null]);
    // Nobody can begin a session that the user did not ask for.
    await hear({'t': 'control', 'ok': true, 'id': '9', 'key': 'k'});
    expect(m.controls, isNull);
    expect(core.said.last, {'t': 'control-over'});

    m.askControl('theirs');
    await hear({'t': 'control', 'ok': true, 'id': '987 654', 'key': 'k'});
    expect(m.controls, 'theirs');
    expect(core.said.last['watch'], isNull, reason: 'the session shows it');
    // Another session says nothing about this one.
    m.controlOver('111');
    expect(m.controls, 'theirs');
    core.asked.clear();
    m.controlOver('987654/r');
    expect(m.controls, isNull);
    expect(core.said.first, {'t': 'control-over'});
    expect(core.said.last['watch'], ['theirs'], reason: 'as it was before');
  });

  testWidgets('who is not in the call sees the card, and nothing starts by itself',
      (tester) async {
    m.active = null;
    await here();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: CallPanel(_place, (_) {}))));
    expect(find.text('call-join'), findsOneWidget);
    expect(find.text('screen-watch'), findsOneWidget);
    expect(m.watching, isEmpty);
    await here(screen: false);
    await tester.pump();
    expect(find.text('screen-watch'), findsNothing);
  });

  test('an old version is not asked', () async {
    await here(lends: false);
    m.askControl('theirs');
    expect(m.asks, isNull);
  });

  testWidgets('the one who shares decides, and it ends with the sharing',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        navigatorKey: globalKey, home: const Scaffold(body: SizedBox())));
    lent() => core.asked.where((a) => a['op'] == 'let-in').toList();

    await here(screen: false);
    // Nothing is shared, so there is nothing to control.
    await hear({'t': 'control-ask'});
    expect(core.said.last, {'t': 'control', 'ok': false});
    expect(m.wish.value, isNull);

    m.screenStream = _Screen();
    await hear({'t': 'control-ask'});
    await tester.pump();
    expect(find.text('control-wish'), findsOneWidget);
    await tester.tap(find.text('call-decline'));
    await tester.pump();
    expect(find.text('control-wish'), findsNothing);
    expect(core.said.last, {'t': 'control', 'ok': false});
    expect(lent(), isEmpty);

    await hear({'t': 'control-ask'});
    await tester.pump();
    await tester.tap(find.text('control-allow'));
    await tester.pump();
    final key = m.given['theirs']!;
    expect(key, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(lent().single['key'], key);
    expect(core.said.last, {'t': 'control', 'ok': true, 'id': '123 456', 'key': key});

    // The other one closed the session.
    await hear({'t': 'control-over'});
    expect(m.given, isEmpty);
    expect(lent().last, {'op': 'let-in', 'node': 'theirs'});

    // It goes away before the user decides.
    await hear({'t': 'control-ask'});
    await tester.pump();
    await hear({'t': 'control-over'});
    await tester.pump();
    expect(find.text('control-wish'), findsNothing);

    await hear({'t': 'control-ask'});
    await tester.pump();
    await tester.tap(find.text('control-allow'));
    await tester.pump();
    expect(m.given, isNotEmpty);
    await m.stopScreen();
    expect(m.given, isEmpty);
    expect(lent().last.containsKey('key'), isFalse);
    hideControlWish();
    await tester.pump(const Duration(seconds: 10));
  });

  test('fullscreen take-control button goes below picture on phones only', () {
    final wasMobile = isMobile;
    final wasTv = isTv;
    addTearDown(() {
      isMobile = wasMobile;
      isTv = wasTv;
    });

    // Desktop stays in top-right bar.
    isMobile = false;
    isTv = false;
    expect(
        stageControlBelowPicture(const Size(1280, 720),
            popup: false, small: false),
        isFalse);
    expect(
        stageControlBelowPicture(const Size(412, 915),
            popup: false, small: false),
        isFalse);

    // Phone fullscreen goes below the shared picture (portrait & landscape).
    isMobile = true;
    isTv = false;
    expect(
        stageControlBelowPicture(const Size(412, 915),
            popup: false, small: false),
        isTrue);
    expect(
        stageControlBelowPicture(const Size(915, 412),
            popup: false, small: false),
        isTrue);
    // Phone popup / PiP stays out of below-picture placement.
    expect(
        stageControlBelowPicture(const Size(412, 915),
            popup: true, small: false),
        isFalse);

    // Tablet (shortestSide >= 600) stays in top-right bar.
    expect(
        stageControlBelowPicture(const Size(800, 1280),
            popup: false, small: false),
        isFalse);
    expect(
        stageControlBelowPicture(const Size(1280, 800),
            popup: false, small: false),
        isFalse);

    // TV stays in top-right bar even if reported as mobile.
    isTv = true;
    expect(
        stageControlBelowPicture(const Size(540, 960),
            popup: false, small: false),
        isFalse);

    // Portrait phone with 16:9 shared screen: centered picture height = 412 / (16/9) = 231.75,
    // picture bottom = (915 + 231.75) / 2 = 573.375, button top = 587.375.
    expect(stageControlBelowTop(const Size(412, 915), 16 / 9),
        closeTo(587.375, 0.01));
    // Landscape phone with 16:9 shared screen: clamped above bottom CallControls bar.
    expect(stageControlBelowTop(const Size(915, 412), 16 / 9),
        closeTo(292.0, 0.01));
  });

  testWidgets('fullscreen stage renders take-control below picture on phone and top-right on tablet/TV/desktop',
      (tester) async {
    final wasMobile = isMobile;
    final wasTv = isTv;
    addTearDown(() {
      isMobile = wasMobile;
      isTv = wasTv;
    });

    final renderer = RTCVideoRenderer()
      ..value = const RTCVideoValue(width: 1920, height: 1080);
    final source = CallSource('screen:theirs', 'Computer', renderer);

    Future<Rect> pumpStage(Size size,
        {required bool mobile, required bool tv}) async {
      isMobile = mobile;
      isTv = tv;
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(
        home: callStageForTest(source),
      ));
      await tester.pump();
      return tester.getRect(find.text('control-take'));
    }

    // Portrait phone: centered horizontally, right below the 16:9 shared picture.
    final phoneRect =
        await pumpStage(const Size(412, 915), mobile: true, tv: false);
    expect(phoneRect.center.dx, closeTo(412 / 2, 16));
    expect(phoneRect.top, greaterThan(570));
    expect(phoneRect.bottom, lessThan(650));

    // Tablet: stays in the top-right bar.
    final tabletRect =
        await pumpStage(const Size(800, 1280), mobile: true, tv: false);
    expect(tabletRect.top, lessThan(60));
    expect(tabletRect.right, greaterThan(500));

    // TV: stays in the top-right bar.
    final tvRect =
        await pumpStage(const Size(1280, 720), mobile: true, tv: true);
    expect(tvRect.top, lessThan(60));
    expect(tvRect.right, greaterThan(900));

    // Desktop: stays in the top-right bar.
    final pcRect =
        await pumpStage(const Size(1280, 720), mobile: false, tv: false);
    expect(pcRect.top, lessThan(60));
    expect(pcRect.right, greaterThan(900));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 4));
  });
}
