import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/device_card.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/tv.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) => '';

  @override
  bool isDisableAb({dynamic hint}) => false;

  @override
  bool isDisableAccount({dynamic hint}) => false;

  @override
  bool isDisableGroupPanel({dynamic hint}) => false;
}

const up = LogicalKeyboardKey(0x1100000000 + 280);
const down = LogicalKeyboardKey(0x1100000000 + 281);
const left = LogicalKeyboardKey(0x1100000000 + 282);
const right = LogicalKeyboardKey(0x1100000000 + 283);

void main() {
  setUpAll(() async {
    isTest = true;
    platformFFI.setBindingForTesting(_Binding());
    await initGlobalFFI();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('mChannel'), (_) async => true);
  });

  // Every test begins with another focus manager.
  Future<void> begin(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    useRemoteKeys();
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    sendPointerInTest = (e) => tester.binding
        .handlePointerEventForSource(e, source: TestBindingEventSource.test);
    if (key == LogicalKeyboardKey.select) {
      await tester.sendKeyEvent(key,
          platform: 'android', physicalKey: PhysicalKeyboardKey.f13);
    } else {
      // The test framework does not know these.
      const place = PhysicalKeyboardKey.f13;
      onRemoteKey(KeyDownEvent(
          physicalKey: place, logicalKey: key, timeStamp: Duration.zero));
      onRemoteKey(KeyUpEvent(
          physicalKey: place, logicalKey: key, timeStamp: Duration.zero));
    }
    // The list starts to move with the first one.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
  }

  Widget app(Widget child) =>
      MaterialApp(home: RemoteFrame(child: Scaffold(body: child)));

  testWidgets('the frame leaves a text field and reaches every button',
      (tester) async {
    await begin(tester);
    final pressed = <String>[];
    Widget button(String name) => ElevatedButton(
        onPressed: () => pressed.add(name), child: Text(name));
    final text = TextEditingController(text: 'ab');
    await tester.pumpWidget(app(Column(children: [
      TextField(controller: text, autofocus: true),
      Row(children: [button('A'), const SizedBox(width: 300), button('B')]),
      Offstage(child: button('for another page')),
      // Not straight below any of them.
      Padding(
          padding: const EdgeInsets.only(left: 250), child: button('C')),
      const SelectionArea(child: Text('Close the connection?')),
      button('D'),
    ])));
    await tester.pump();
    for (final key in [
      down,
      LogicalKeyboardKey.select,
      left,
      LogicalKeyboardKey.select,
      right,
      down,
      LogicalKeyboardKey.select,
      down,
      LogicalKeyboardKey.select
    ]) {
      await press(tester, key);
    }
    expect(pressed, ['B', 'A', 'C', 'D']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the arrows of a keyboard stay in the text field',
      (tester) async {
    await begin(tester);
    final text = TextEditingController(text: 'ab');
    await tester.pumpWidget(app(Column(children: [
      TextField(controller: text, autofocus: true),
      ElevatedButton(onPressed: () {}, child: const Text('OK')),
    ])));
    await tester.pump();
    text.selection = const TextSelection.collapsed(offset: 2);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(text.selection.extentOffset, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a long list goes on below its edge', (tester) async {
    await begin(tester);
    var last = -1;
    await tester.pumpWidget(app(ListView.builder(
        itemCount: 60,
        itemBuilder: (_, i) => ListTile(
            title: Text('$i'), onTap: () => last = i))));
    await tester.pump();
    for (var i = 0; i < 60; i++) {
      await press(tester, down);
    }
    await press(tester, LogicalKeyboardKey.select);
    expect(last, 59);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the pointer clicks what no frame can reach', (tester) async {
    await begin(tester);
    var taps = 0, menus = 0;
    await tester.pumpWidget(app(Center(
        child: GestureDetector(
            onTap: () => taps++,
            onSecondaryTap: () => menus++,
            child: const SizedBox(
                width: 60, height: 60, child: ColoredBox(color: Colors.red))))));
    changeRemoteWay();
    await tester.pump(const Duration(milliseconds: 300));
    await press(tester, LogicalKeyboardKey.select);
    expect((taps, menus), (1, 0));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select,
        platform: 'android', physicalKey: PhysicalKeyboardKey.f13);
    await tester.pump(const Duration(milliseconds: 700));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select,
        platform: 'android', physicalKey: PhysicalKeyboardKey.f13);
    await tester.pump(const Duration(milliseconds: 100));
    expect((taps, menus), (1, 1));
    // Away from it nothing happens.
    for (var i = 0; i < 6; i++) {
      await press(tester, up);
    }
    await press(tester, LogicalKeyboardKey.select);
    expect(taps, 1);
    changeRemoteWay();
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a form goes from field to field, and to the eye beside',
      (tester) async {
    await begin(tester);
    var seen = 0;
    final name = FocusNode(), password = FocusNode();
    await tester.pumpWidget(app(Column(children: [
      TextField(focusNode: name, autofocus: true),
      TextField(
          focusNode: password,
          decoration: InputDecoration(
              labelText: 'Password',
              suffixIcon: IconButton(
                  onPressed: () => seen++,
                  icon: const Icon(Icons.visibility)))),
      ElevatedButton(onPressed: () {}, child: const Text('OK')),
    ])));
    await tester.pump();
    await press(tester, down);
    expect(password.hasPrimaryFocus, isTrue);
    await press(tester, right);
    await press(tester, LogicalKeyboardKey.select);
    expect(seen, 1);
    await press(tester, left);
    expect(password.hasPrimaryFocus, isTrue);
    await press(tester, down);
    await press(tester, up);
    expect(password.hasPrimaryFocus, isTrue);
    await press(tester, up);
    expect(name.hasPrimaryFocus, isTrue);
  });

  testWidgets('a card opens, and its three dots open the menu', (tester) async {
    await begin(tester);
    final done = <String>[];
    await tester.pumpWidget(app(Align(
        alignment: Alignment.topLeft,
        child: KeyReach(
            radius: 8,
            onTap: () => done.add('open'),
            onMenu: (_) => done.add('menu'),
            child: Container(
                width: 220,
                height: 130,
                color: Colors.white,
                child: Align(
                    alignment: Alignment.topRight,
                    child: InkWell(
                        onTap: () {}, child: const Icon(Icons.more_horiz, size: 28))))))));
    await tester.pump();
    for (final key in [
      down,
      LogicalKeyboardKey.select,
      right,
      LogicalKeyboardKey.select,
      left,
      LogicalKeyboardKey.select
    ]) {
      await press(tester, key);
    }
    expect(done, ['open', 'menu', 'open']);
  });

  test('what is nearer in a direction', () {
    const from = Rect.fromLTWH(100, 100, 50, 30);
    double? way(TraversalDirection d, double x, double y) =>
        wayTo(d, from, Rect.fromLTWH(x, y, 50, 30));
    expect(way(TraversalDirection.down, 100, 50), isNull);
    expect(way(TraversalDirection.down, 100, 150)!,
        lessThan(way(TraversalDirection.down, 300, 150)!));
    expect(way(TraversalDirection.right, 200, 100)!,
        lessThan(way(TraversalDirection.right, 200, 135)!));
    expect(way(TraversalDirection.left, 20, 100), isNotNull);
    expect(way(TraversalDirection.up, 100, 40), isNotNull);
    // The next line is not to the side.
    expect(way(TraversalDirection.right, 200, 145), isNull);
    // The menu of a card is on its right.
    const card = Rect.fromLTWH(0, 200, 220, 130);
    const menu = Rect.fromLTWH(180, 210, 30, 30);
    expect(wayTo(TraversalDirection.up, card, menu), isNull);
    expect(wayTo(TraversalDirection.right, card, menu), isNotNull);
    expect(wayTo(TraversalDirection.left, menu, card), isNotNull);
  });
}
