import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/device_messages.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

/// Knows no language: every text stays its key.
class _Binding extends Fake implements RustdeskImpl {
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;
}

void main() {
  testWidgets('a right click on a message offers to change and to delete it',
      (tester) async {
    platformFFI.setBindingForTesting(_Binding());
    final done = <String?>[];
    var deletedHere = 0;
    ChatLine? edited;
    await tester.pumpWidget(MaterialApp(
        navigatorKey: globalKey, home: const Scaffold(body: SizedBox())));
    // The chat lies above all pages, and not in one of them.
    globalKey.currentState!.overlay!.insert(OverlayEntry(
        builder: (context) => AlertDialog(
            content: SizedBox(
                width: 400,
                height: 300,
                child: chatLines(
                    context,
                    [
                      ChatLine(
                        true,
                        DateTime(2026),
                        'mine',
                        change: (t) async {
                          done.add(t);
                          return null;
                        },
                        deleteHere: () async {
                          deletedHere++;
                          return null;
                        },
                      ),
                      ChatLine(false, DateTime(2026), 'theirs',
                          name: 'Tablet', change: (t) async => null),
                    ],
                    'empty',
                    (m) => edited = m)))));
    await tester.pumpAndSettle();
    menu(String text) async {
      await tester.tap(find.text(text, findRichText: true),
          buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    await menu('theirs');
    expect(find.text('message-copy'), findsOneWidget);
    expect(find.text('Edit'), findsNothing);
    expect(find.text('message-delete-here'), findsOneWidget);
    // A click beside it closes it.
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text('message-copy'), findsNothing);

    await menu('mine');
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(edited?.text, 'mine');

    // Delete on own message lets the user pick local-only or for everybody.
    await menu('mine');
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('message-delete-here'), findsOneWidget);
    expect(find.text('message-delete-all'), findsOneWidget);
    await tester.tap(find.text('message-delete-here'));
    await tester.pumpAndSettle();
    expect(deletedHere, 1);
    expect(done, isEmpty);

    await menu('mine');
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('message-delete-all'));
    await tester.pumpAndSettle();
    expect(done, [null]);
  });

  testWidgets('system leave notice renders centered with no menu',
      (tester) async {
    platformFFI.setBindingForTesting(_Binding());
    await tester.pumpWidget(MaterialApp(
        navigatorKey: globalKey,
        home: Scaffold(
            body: SizedBox(
                width: 400,
                height: 300,
                child: Builder(
                    builder: (context) => chatLines(
                        context,
                        [
                          ChatLine(
                            false,
                            DateTime(2026),
                            'Tablet bu konuşmadan ayrıldı.',
                            system: true,
                          ),
                        ],
                        'empty',
                        (_) {}))))));
    await tester.pumpAndSettle();
    final center = tester.getCenter(find.text('Tablet bu konuşmadan ayrıldı.'));
    expect(center.dx, closeTo(200, 2));
    await tester.tap(find.text('Tablet bu konuşmadan ayrıldı.'),
        buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(find.text('message-copy'), findsNothing);
    expect(find.text('Delete'), findsNothing);
  });
}
