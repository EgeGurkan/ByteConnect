import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/call_view.dart';
import 'package:flutter_hbb/common/widgets/emoji_panel.dart';
import 'package:flutter_hbb/common/widgets/sound_settings.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/call_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/sound_model.dart';
import 'package:flutter_test/flutter_test.dart';

final _options = <String, String>{};

class _Binding extends Fake implements RustdeskImpl {
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) =>
      _options[key] ?? '';

  @override
  Future<void> mainSetLocalOption(
      {required String key, required String value, dynamic hint}) async {
    _options[key] = value;
  }

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) => '';

  @override
  bool isDisableAb({dynamic hint}) => false;

  @override
  bool isDisableAccount({dynamic hint}) => false;

  @override
  bool isDisableGroupPanel({dynamic hint}) => false;
}

void main() {
  setUpAll(() async {
    isTest = true;
    platformFFI.setBindingForTesting(_Binding());
    await initGlobalFFI();
  });
  setUp(_options.clear);

  test('the sound of the calls is remembered, and nonsense is not', () async {
    final c = SoundChoice.saved();
    expect([c.noise, c.limit, c.bitrate, c.voice, c.others, c.mic],
        [NoiseMode.webrtc, SoundChoice.noLimit, 256, 100, 100, '']);
    await (c
          ..noise = NoiseMode.gtcrn
          ..limit = -42
          ..bitrate = 384
          ..voice = 150
          ..others = 80
          ..mic = 'a "mic"')
        .save();
    expect('${SoundChoice.saved()}', '$c');
    expect(_options['audio-bitrate'], '384');
    final bad = SoundChoice.from(
        '{"noise":99,"bitrate":999,"voice":9000,"limit":"x","mic":7}');
    expect([bad.noise, bad.bitrate, bad.voice, bad.limit, bad.mic],
        [NoiseMode.webrtc, 256, 200, SoundChoice.noLimit, '']);
    // Two of them at once would make the voice hollow.
    expect(c.micWish['noiseSuppression'], isFalse);
    expect(SoundChoice().micWish['noiseSuppression'], isTrue);
  });

  test('how loud a person is stays with the person', () async {
    await (PersonSound.of('a')..volume = 30).save('a');
    await (PersonSound.of('b')..muted = true).save('b');
    expect(PersonSound.of('a').part, 0.3);
    expect(PersonSound.of('b').part, 0);
    expect(PersonSound.of('c').part, 1);
    await (PersonSound.of('a')..volume = 100).save('a');
    expect(_options['call-people'], isNot(contains('"a"')));
  });

  test('the buttons of a call are one line, or two of the same length', () {
    // A phone with nothing on: one line.
    expect(CallControls.fit(6, 290, 42).row, 6);
    expect(CallControls.fit(6, 250, 42).row, 6);
    // Everything on: two lines, none left over.
    expect(CallControls.fit(9, 290, 42).row, 5);
    expect(CallControls.fit(9, 364, 42).row, 9);
    for (var w = 200.0; w < 700; w += 7) {
      for (var n = 5; n <= 9; n++) {
        final f = CallControls.fit(n, w, 42);
        expect(f.row * f.size + 7 * (f.row - 1), lessThanOrEqualTo(w + 0.01));
        expect((n / f.row).ceil(), lessThanOrEqualTo(2));
        expect(f.size, greaterThanOrEqualTo(30));
      }
    }
  });

  test('shared screens get the place that suits them', () {
    const phone = 0.46, wide = 16 / 9;
    // Two phones and a tablet in the place beside the chat: the phones beside each other, the tablet below.
    expect(columnsFor([phone, phone, 1.6], 700, 610), 2);
    expect(columnsFor([phone, phone, phone], 700, 610), 3);
    expect(columnsFor([wide, wide], 700, 610), 1);
    expect(columnsFor([wide, wide], 1400, 500), 2);
    expect(columnsFor([wide, wide, wide, wide], 1400, 800), 2);
    expect(columnsFor([wide], 700, 610), 1);
  });

  test('a call that waits is known from one that the user is in', () {
    final m = CallModel()..myNode = 'me';
    const p = CallPlace.device('you');
    final number = callNumber(p, 'me');
    expect(m.signOf(p), CallSign.none);
    m.others[number] = {'you': CallPeer('you', 'You', '1')};
    expect(m.signOf(p), CallSign.waits);
    m.active = ActiveCall(p, number, CallKind.audio, false);
    expect(m.signOf(p), CallSign.on);
    m.others.clear();
    // Nobody has answered yet.
    expect(m.signOf(p), CallSign.waits);
    expect(m.signOf(null), CallSign.none);
  });

  test('small pictures are found, and nothing else', () {
    List<String> of(String t) => [
          for (final s in withEmoji(t, null).children ?? const <InlineSpan>[])
            if ((s as TextSpan).style?.fontFamily == emojiFont) s.text!
        ];
    expect(of('merhaba 123 © #1 ™'), isEmpty);
    expect(of('a 😀 b'), ['😀']);
    expect(of('👍🏽👨‍👩‍👧 ❤️!🇹🇷'), ['👍🏽👨‍👩‍👧', '❤️', '🇹🇷']);
    expect(withEmoji('x😀y✌️', null).toPlainText(), 'x😀y✌️');
  });

  testWidgets('the bar shows how loud it is, and who does the work',
      (tester) async {
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var level = -40;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('FlutterWebRTC.Method'),
        (c) async => c.method == 'voiceLevel' ? [level, 3] : null);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: SoundSettings(
                    choice: SoundChoice(noise: NoiseMode.gtcrn, limit: -50),
                    inCall: true,
                    onChanged: (_) {})))));
    bar() => tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(bar().value, 0.5);
    final loud = bar().color;
    // This device was too slow for the chosen one.
    expect(find.text('noise-slow'), findsOneWidget);
    level = -100;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 130));
    }
    expect(bar().value, 0);
    expect(bar().color, isNot(loud));
    await tester.pumpWidget(const SizedBox());
  });

  for (final width in [300.0, 360.0, 620.0]) {
    testWidgets('the sound settings fit into $width', (tester) async {
      tester.view.physicalSize = Size(width, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SoundChoice? now;
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: SingleChildScrollView(
                  child: SoundSettings(
                      choice: SoundChoice(),
                      onChanged: (c) => now = c)))));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('RNNoise'));
      await tester.pump();
      expect(now!.noise, NoiseMode.rnnoise);
      for (final kbps in SoundChoice.bitrates) {
        expect(find.text('$kbps kbps'), findsOneWidget);
      }
      await tester.tap(find.text('384 kbps'));
      await tester.pump();
      expect(now!.bitrate, 384);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
