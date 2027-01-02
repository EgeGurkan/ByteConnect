import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/device_specs.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

const _gb = 1 << 30;

class _Binding extends Fake implements RustdeskImpl {
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;
}

void main() {
  setUp(() => platformFFI.setBindingForTesting(_Binding()));

  final computer = {
    'os': 'Windows 11 Home 26H2',
    'build': '26300.1',
    'cpu': {'name': 'AMD Ryzen 9 9950X3D', 'cores': 16, 'threads': 32, 'mhz': 4300},
    'gpus': [
      {'name': 'AMD Radeon RX 7900 XTX', 'vram': 25700000000},
      {'name': 'AMD Radeon Graphics', 'vram': 512 << 20},
    ],
    'ram': {
      'bytes': 64 * _gb, 'modules': 2, 'each': 32 * _gb,
      'kind': 'DDR5', 'mhz': 6000, 'cl': 30,
    },
    'power': {'battery': false},
    'version': '1.7.14',
  };
  final phone = {
    'os': 'Android 16',
    'build': 'BP2A.1',
    'cpu': {'name': 'Qualcomm Snapdragon 8 Elite (SM8750)', 'cores': 8, 'threads': 8, 'mhz': 4320},
    'gpus': [
      {'name': 'Qualcomm Adreno 830', 'shared': true}
    ],
    'ram': {'bytes': 16 * _gb},
    'power': {'battery': true, 'percent': 78, 'charging': false},
    'version': '1.7.14',
  };

  List<String> lines(Map j) =>
      [for (final r in DeviceSpecs(j).rows()) ...r.$3.where((l) => l.isNotEmpty)];

  test('a computer tells everything', () {
    final rows = DeviceSpecs(computer).rows();
    final titles = [for (final r in rows) r.$2];
    expect(titles, [
      'Operating System',
      'Processor',
      'Graphics Card',
      'RAM',
      'Power Status',
      'Byte Connect',
    ]);
    final l = lines(computer);
    expect(l, contains('Windows 11 Home 26H2'));
    expect(l, contains('16 cores · 32 threads · 4.30 GHz'));
    expect(l, contains('AMD Radeon RX 7900 XTX · 24 GB VRAM'));
    expect(l, contains('AMD Radeon Graphics · 512 MB VRAM'));
    expect(l, contains('64 GB DDR5 (2 × 32 GB)'));
    expect(l, contains('6000 MHz · CL30'));
    expect(l, contains('specs-power-plugged'));
    expect(l, contains('Version 1.7.14'));
  });

  test('a phone says what it does not know', () {
    final l = lines(phone);
    expect(l, contains('Qualcomm Adreno 830 · specs-shared-memory'));
    expect(l, contains('16 GB'));
    expect(l, contains('specs-no-speed'));
    expect(l, contains('specs-power-battery'));
  });

  test('power status handles battery, charging, plugged in, and bad data', () {
    final charging = DeviceSpecs({
      'power': {'battery': true, 'percent': 42, 'charging': true},
    });
    expect(charging.rows()[4].$1, Icons.battery_charging_full_rounded);
    expect(charging.rows()[4].$3, ['specs-power-charging']);

    final zero = DeviceSpecs({
      'power': {'battery': true, 'percent': 0, 'charging': false},
    });
    expect(zero.rows()[4].$1, Icons.battery_std_rounded);
    expect(zero.rows()[4].$3, ['specs-power-battery']);

    final desktop = DeviceSpecs({
      'power': {'battery': false},
    });
    expect(desktop.rows()[4].$1, Icons.power_rounded);
    expect(desktop.rows()[4].$3, ['specs-power-plugged']);

    for (final bad in [
      {},
      {'power': 'yes'},
      {'power': {'battery': true, 'percent': 101}},
      {'power': {'battery': true, 'percent': -1}},
    ]) {
      expect(DeviceSpecs(bad).rows()[4].$3, ['specs-unknown']);
    }
  });

  testWidgets('only a phone has lines of their own for GHz and VRAM',
      (tester) async {
    final was = isMobile;
    addTearDown(() => isMobile = was);
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    for (final (mobile, size, apart) in [
      (true, const Size(400, 880), true),
      (true, const Size(880, 400), true),
      (true, const Size(800, 1280), false),
      (false, const Size(500, 500), false),
    ]) {
      isMobile = mobile;
      tester.view.physicalSize = size;
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: SingleChildScrollView(
                  child: DeviceSpecsView(
                      key: UniqueKey(),
                      Future.value((DeviceSpecs(computer), '')))))));
      await tester.pumpAndSettle();
      final own = apart ? findsOneWidget : findsNothing;
      expect(find.text('4.30\u00a0GHz'), own);
      expect(find.text('24\u00a0GB VRAM'), own);
      expect(find.text('16 cores · 32 threads'), own);
      expect(find.text('AMD Radeon RX 7900 XTX'), own);
    }
  });

  test('nonsense of another device does no harm', () {
    expect(lines({}), contains('specs-unknown'));
    final s = DeviceSpecs({
      'os': 'a\n\u202eb${'x' * 500}',
      'cpu': 'no map',
      'gpus': [1, null, for (var i = 0; i < 50; i++) {'name': 7, 'vram': -5}],
      'ram': {'bytes': 'many', 'mhz': 3.5},
    });
    expect(s.os.length, 120);
    expect(s.os.contains('\n') || s.os.contains('\u202e'), false);
    expect((s.gpus.length <= 8, s.gpus.first.vram, s.ram, s.ramMhz),
        (true, 0, 0, 0));
    s.rows();
  });

  test('the engine is asked for the right device', () async {
    final asked = <Map>[];
    Future<Map<String, dynamic>> ask(Map<String, dynamic> v) async {
      asked.add(v);
      return v['id'] == 'old' ? {'error': 'specs-too-old'} : {'specs': computer};
    }

    expect((await askSpecs(id: 'pc', node: 'n', ask: ask)).$1!.cores, 16);
    expect(await askSpecs(id: 'old', ask: ask), (null, 'specs-too-old'));
    await askSpecs(me: true, ask: ask);
    expect(asked, [
      {'op': 'specs', 'id': 'pc', 'node': 'n'},
      {'op': 'specs', 'id': 'old'},
      {'op': 'specs', 'me': true},
    ]);
    expect((await askSpecs(ask: (_) async => throw 'x')).$2, 'Failed');
  });

  testWidgets('it fits on a narrow phone, and an error is said', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    show(Future<(DeviceSpecs?, String)> answer) =>
        tester.pumpWidget(MaterialApp(
            home: Scaffold(
                body: SingleChildScrollView(
                    child: DeviceSpecsView(key: UniqueKey(), answer)))));
    await show(Future.value((DeviceSpecs(computer), '')));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('AMD Ryzen 9 9950X3D'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await show(Future.value((null, 'offline')));
    await tester.pumpAndSettle();
    expect(find.text('Offline'), findsOneWidget);
  });
}
