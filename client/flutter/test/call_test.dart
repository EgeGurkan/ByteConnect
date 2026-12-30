import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/widgets/call_view.dart';
import 'package:flutter_hbb/common/widgets/emoji_panel.dart';
import 'package:flutter_hbb/common/widgets/voice_message.dart';
import 'package:flutter_hbb/models/call_model.dart';
import 'package:flutter_hbb/models/message_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/sound_model.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

/// Knows no language: every text stays its key.
class _Binding extends Fake implements RustdeskImpl {
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;
}

void main() {
  test('both sides come to the same call', () {
    const a = 'aaaa', b = 'bbbb';
    final one = callNumber(const CallPlace.device(b), a);
    expect(one, callNumber(const CallPlace.device(a), b));
    expect(one, matches(RegExp(r'^[0-9a-f]{16}$')));
    expect(one, isNot(callNumber(const CallPlace.device('cccc'), a)));
    // A room has one call, whoever looks.
    final room = callNumber(const CallPlace.room('r1'), a);
    expect(room, callNumber(const CallPlace.room('r1'), b));
    expect(room, isNot(callNumber(const CallPlace.room('r2'), a)));
  });

  const sdp = 'v=0\r\n'
      'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
      'a=candidate:1 1 udp 2122260223 192.168.1.5 54321 typ host\r\n'
      'a=fmtp:111 minptime=10;useinbandfec=1\r\n'
      'm=video 9 UDP/TLS/RTP/SAVPF 96\r\n'
      'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
      'a=end-of-candidates\r\n'
      'a=fmtp:111 minptime=10;useinbandfec=1\r\n';

  test('no address leaves the device', () {
    final s = withoutAddresses(sdp);
    expect(s, isNot(contains('192.168')));
    expect(s, isNot(contains('candidate')));
    expect(s, contains('m=video 9'));
    expect(s.endsWith('\r\n'), isTrue);
  });

  test('the sound of a screen has two channels, a voice has one', () {
    final parts = withMusic(sdp).split('m=audio');
    expect(parts[1], isNot(contains('stereo')));
    expect(parts[2], contains('stereo=1;sprop-stereo=1;maxaveragebitrate=256000;usedtx=0'));
    expect(parts[1], contains('maxaveragebitrate=96000'));
    final hi = withMusic(sdp, screenBits: 384000).split('m=audio');
    expect(hi[2], contains('maxaveragebitrate=384000'));
    final lo = withMusic(sdp, screenBits: 32000).split('m=audio');
    expect(lo[2], contains('maxaveragebitrate=64000'));
    const one = 'v=0\r\nm=audio 9\r\na=fmtp:111 minptime=10\r\n';
    expect(withMusic(one), one);
  });

  test('the quality of a screen is remembered, and nonsense is not', () {
    for (final h in ScreenQuality.heights) {
      for (final f in ScreenQuality.rates) {
        final q = ScreenQuality.from('${ScreenQuality(h, f)}');
        expect([q.height, q.fps], [h, f]);
      }
    }
    for (final bad in ['', 'x', '1x2', '1080x30x5']) {
      expect(ScreenQuality.from(bad).toString(), '1080x30');
    }
    expect(const ScreenQuality(1080, 60).bitsFor(1080),
        greaterThan(const ScreenQuality(1080, 30).bitsFor(1080)));
    // A small screen does not need the bits of a large one.
    expect(const ScreenQuality(2160, 30).bitsFor(720),
        const ScreenQuality(0, 30).bitsFor(720));
  });

  test('only what the screen has can be chosen', () {
    names(Size s) => [
          for (final q in ScreenQuality.sizesFor(s)) '${q.name}${q.may ? '' : ' no'}'
        ];
    expect(names(const Size(1920, 1080)),
        ['1280×720', '1920×1080', '2560×1440 no', '3840×2160 no']);
    expect(names(const Size(2800, 1752)), [
      '1150×720', '1726×1080', '2302×1440', '2800×1752', '3840×2160 no'
    ]);
    // A phone that stands.
    expect(names(const Size(1080, 2400)).take(2), ['720×1600', '1080×2400']);
    // What an older version kept.
    expect(ScreenQuality.from('480x60').toString(), '720x60');
    expect(names(const Size(5120, 2880)).last, '5120×2880');
    expect(ScreenQuality.sizesFor(null).every((q) => q.may), isTrue);
    expect('${const ScreenQuality(2160, 240).fitting(const Size(1920, 1080), 60)}', '0x60');
    expect('${const ScreenQuality(720, 120).fitting(const Size(1920, 1080), 119.9)}', '720x120');
    expect('${const ScreenQuality(720, 120).fitting(null, 0)}', '720x120');
  });

  test('a picture that is made smaller has the size on the button', () {
    for (final s in const [
      Size(1220, 2656),
      Size(2800, 1752),
      Size(1080, 2400),
      Size(1080, 2340),
      Size(1440, 3200),
      Size(1920, 1200),
      Size(2560, 1440),
      Size(3440, 1440),
      Size(3840, 2160),
      Size(1366, 768),
    ]) {
      for (final q in ScreenQuality.sizesFor(s).where((q) => q.may)) {
        // As WebRTC does it. A size that is not made smaller stays as it is.
        final by = ScreenQuality.downBy(s, q.height);
        final sent = '${(s.width / by).round()}×${(s.height / by).round()}';
        expect(sent, q.name, reason: '$s');
        // It has been turned while it is shared.
        expect(ScreenQuality.downBy(s.flipped, q.height), by);
      }
    }
    for (var long = 1300; long < 3400; long++) {
      final s = Size(1220, long.toDouble()), by = ScreenQuality.downBy(s, 720);
      expect([(1220 / by).round() % 2, (long / by).round() % 2], [0, 0], reason: '$s');
    }
    // The phone and the tablet where it went wrong.
    for (final (s, h) in const [(Size(1220, 2656), 720), (Size(2800, 1752), 1440)]) {
      final by = ScreenQuality.downBy(s, h);
      expect([(s.width / by).floor() % 2, (s.height / by).floor() % 2], [0, 0]);
    }
    expect(ScreenQuality.downBy(Size.zero, 720), 1);
  });

  test('a voice message is known by its name', () {
    expect(voiceLength(const MessageFile('voice-2026-12-28-22-13-05-7s.ogg', 9)),
        const Duration(seconds: 7));
    expect(voiceLength(const MessageFile('voice.ogg', 9)), isNull);
    expect(voiceLength(const MessageFile('voice-1-7s.ogg.exe', 9)), isNull);
    expect(voiceLength(null), isNull);
    expect(clock(const Duration(seconds: 67)), '1:07');
  });

  testWidgets('every group of emojis opens at its top', (tester) async {
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: SizedBox(width: 400, child: EmojiPanel(onPick: (_) {})))));
    await tester.drag(find.byType(GridView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(find.text('😀'), findsNothing);
    await tester.tap(find.byIcon(Icons.pets_outlined));
    await tester.pumpAndSettle();
    expect(find.text('🐶').hitTestable(), findsOneWidget);
  });
  testWidgets('pictures keep their size in a row, which shows that there is more',
      (tester) async {
    platformFFI.setBindingForTesting(_Binding());
    Widget row(int n) => MaterialApp(
        home: Center(
            child: SizedBox(
                width: 300,
                height: 150,
                child: PictureRow([
                  for (var i = 0; i < n; i++) ColoredBox(key: ValueKey(i), color: Colors.red)
                ]))));
    double left() => tester.getTopLeft(find.byKey(const ValueKey(0))).dx;
    await tester.pumpWidget(row(1));
    expect(tester.getSize(find.byKey(const ValueKey(0))).width, 300);
    await tester.pumpWidget(row(2));
    await tester.pump();
    final start = left();
    expect(tester.getSize(find.byKey(const ValueKey(0))).width, 300 * 0.86);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(left(), lessThan(start - 40));
    await tester.pumpAndSettle();
    expect(left(), start);
    // The arrows lead from card to card, and are only there when there is one.
    expect(find.byIcon(Icons.chevron_left_rounded), findsNothing);
    await tester.tap(find.byIcon(Icons.chevron_right_rounded));
    await tester.pumpAndSettle();
    expect(left(), lessThan(start - 100));
    expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
    await tester.tap(find.byIcon(Icons.chevron_left_rounded));
    await tester.pumpAndSettle();
    expect(left(), start);
  });
  test('boxes go to the next line before they get narrow', () {
    // The window of a computer, a tablet that lies, and a TV.
    expect(roomFor(1130, 400), (columns: 3, rows: 2));
    expect(roomFor(1230, 380), (columns: 3, rows: 2));
    expect(roomFor(880, 210), (columns: 3, rows: 1));
    const phone = 0.75, wide = 16 / 9;
    int beside(List<double> all) =>
        columnsFor(all, 1130, 400, most: 3, mostRows: 2);
    expect(beside([wide]), 1);
    expect(beside([phone, phone, phone]), 3);
    expect(beside([phone, phone, phone, phone]), 2);
    expect(beside([wide, wide, wide, wide, wide, phone]), 3);
  });

  test('an emoji goes where the cursor is', () {
    final c = TextEditingController(text: 'ab');
    insertText(c, '😀');
    expect(c.text, 'ab😀');
    c.selection = const TextSelection(baseOffset: 0, extentOffset: 2);
    insertText(c, '👍');
    expect(c.text, '👍😀');
    expect(c.selection.baseOffset, '👍'.length);
  });

  test('default sound mode does not wake native voice cleaner until needed, and release resets it', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const ch = MethodChannel('FlutterWebRTC.Method');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ch, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ch, null));

    await SoundChoice.release();
    calls.clear();

    // Default WebRTC noise suppression with no gate/gain must not invoke any WebRTC method.
    await SoundChoice().apply();
    expect(calls, isEmpty);

    // Enabling DeepFilterNet activates voiceCleaner on demand.
    await SoundChoice(noise: NoiseMode.deep).apply();
    final cleanerCalls = () => calls.where((c) => c.method == 'voiceCleaner').toList();
    expect(cleanerCalls().length, 1);
    expect(cleanerCalls().first.arguments,
        {'mode': NoiseMode.deep.number, 'limit': SoundChoice.noLimit, 'gain': 100});

    // Releasing drops the loaded model once, then stays silent.
    await SoundChoice.release();
    expect(cleanerCalls().length, 2);
    expect(cleanerCalls().last.arguments,
        {'mode': 0, 'limit': SoundChoice.noLimit, 'gain': 100});

    await SoundChoice.release();
    expect(cleanerCalls().length, 2);
  });
}