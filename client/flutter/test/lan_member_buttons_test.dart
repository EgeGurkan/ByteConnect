import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/lan_bridge.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/lan_model.dart';
import 'package:flutter_hbb/models/link_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  Future<void> mainSetLocalOption(
      {required String key, required String value, dynamic hint}) async {}
}

const _add = 'Add to devices';
const _rest = [
  'Info', 'Send ping', 'Send message', 'Connect', 'Transfer file', //
  'Rename', 'Remove from room',
];

void main() {
  final wasMobile = isMobile;

  setUp(() {
    platformFFI.setBindingForTesting(_Binding());
    // One of them is among the devices already.
    linkModel.status = LinkStatus({
      'devices': [
        {'id': 'known', 'name': 'known', 'listed': true},
      ],
    });
    lanModel.status.value = LanStatus({
      'rooms': [
        {
          'rid': 'r', 'name': 'Home', 'ip': '10.201.1.1/24', 'on': true, //
          'members': [
            {'id': 1, 'name': 'Me', 'device': 'me', 'node': 'n1', 'ip': '10.201.1.1', 'me': true},
            {'id': 2, 'name': 'New one', 'device': 'new', 'node': 'n2', 'ip': '10.201.1.2'},
            {'id': 3, 'name': 'Known one', 'device': 'known', 'node': 'n3', 'ip': '10.201.1.3'},
          ],
        }
      ],
      'network': {'state': 'on', 'detail': {}},
    });
  });
  tearDown(() {
    isMobile = wasMobile;
    lanModel.status.value = LanStatus({});
    linkModel.status = LinkStatus({});
  });

  Future<void> show(WidgetTester tester, Size size, bool mobile) async {
    isMobile = mobile;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: LanBridgeView())));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  void addressIsUnderTheState(WidgetTester tester) {
    final name = tester.getRect(find.text('New one'));
    final address = tester.getRect(find.text('10.201.1.2'));
    expect(address.left, name.left);
    expect(address.top, greaterThan(name.bottom + 10));
  }

  for (final (what, size, mobile) in [
    ('a tablet', const Size(800, 1280), true),
    ('a TV', const Size(960, 540), true),
    ('a computer', const Size(900, 700), false),
  ]) {
    testWidgets('$what shows every button of a member', (tester) async {
      await show(tester, size, mobile);
      // Only who is not among the devices yet can be put there.
      expect(find.byTooltip(_add), findsOneWidget);
      for (final t in _rest) {
        final own = t == 'Info';
        expect(find.byTooltip(t), t == 'Rename' ? findsAtLeastNWidgets(3) : findsNWidgets(own ? 3 : 2), reason: t);
      }
      addressIsUnderTheState(tester);
    });
  }

  testWidgets('a phone has all of them in the menu', (tester) async {
    await show(tester, const Size(400, 880), true);
    for (final t in [_add, ..._rest.where((t) => t != 'Rename')]) {
      expect(find.byTooltip(t), findsNothing, reason: t);
    }
    addressIsUnderTheState(tester);
    Finder menuOf(String name) => find.byWidgetPredicate((w) =>
        w is Icon &&
        w.icon == Icons.more_vert_rounded &&
        (tester.getCenter(find.byWidget(w)).dy -
                    tester.getCenter(find.text(name)).dy)
                .abs() <
            40);
    await tester.tap(menuOf('New one'));
    await tester.pumpAndSettle();
    for (final t in [_add, ..._rest]) {
      expect(find.widgetWithText(PopupMenuItem<int>, t), findsOneWidget, reason: t);
    }
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await tester.tap(menuOf('Known one'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(PopupMenuItem<int>, _add), findsNothing);
    expect(find.widgetWithText(PopupMenuItem<int>, 'Connect'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    // This device cannot connect to itself or leave this way.
    await tester.tap(menuOf('Me'));
    await tester.pumpAndSettle();
    expect(find.byType(PopupMenuItem<int>), findsNWidgets(2));
  });
}
