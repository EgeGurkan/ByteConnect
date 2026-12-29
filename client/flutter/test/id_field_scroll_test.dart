import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/device_card.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/mobile/pages/connection_page.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';
  @override
  String getLocalFlutterOption({required String k, dynamic hint}) => '';
}

void main() {
  setUpAll(() => platformFFI.setBindingForTesting(_Binding()));

  testWidgets('the ID field comes and goes, whatever the list is',
      (tester) async {
    final shown = ValueNotifier<int?>(null);
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() => stateGlobal.isPortrait.value = false);
    for (final (phone, type) in [
      (true, PeerUiType.grid),
      (false, PeerUiType.grid),
      (false, PeerUiType.list)
    ]) {
      stateGlobal.isPortrait.value = phone;
      peerCardUiType.value = type;
      shown.value = null;
      await tester.pumpWidget(MaterialApp(
          key: UniqueKey(),
          home: Scaffold(
              body: listsBelow(
                  const SizedBox(height: 84, child: Text('ID')),
                  Column(children: [
                    const SizedBox(height: 36),
                    Expanded(
                        child: ValueListenableBuilder(
                            valueListenable: shown,
                            builder: (_, n, __) => n == null
                                ? const Center(child: Text('nobody'))
                                : DeviceCards(
                                    count: n,
                                    card: (i) => SizedBox(
                                        height: 68, child: Text('card $i')))))
                  ])))));
      // Up and down again, always from the middle of the page.
      Future<void> drag(double by) async {
        await tester.dragFrom(const Offset(200, 400), Offset(0, by));
        await tester.pumpAndSettle();
      }

      bool there() => find.text('ID').hitTestable().evaluate().isNotEmpty;
      for (final to in [2, 40, null, 2]) {
        expect(there(), isTrue);
        await drag(-300);
        expect(there(), isFalse, reason: '$phone $type before $to');
        // Another page while the field is away.
        shown.value = to;
        await tester.pumpAndSettle();
        await drag(300);
        expect(there(), isTrue, reason: '$phone $type $to');
      }
      // In the middle of a long list one move is enough too.
      shown.value = 60;
      await tester.pumpAndSettle();
      await drag(-350);
      await drag(-350);
      expect(there(), isFalse);
      expect(find.text('card 0').hitTestable(), findsNothing);
      await drag(120);
      expect(there(), isTrue);
    }
  });
}