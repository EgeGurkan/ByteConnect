import 'package:back_button_interceptor/back_button_interceptor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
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
  testWidgets('Back leaves a dialog as its own button does', (tester) async {
    platformFFI.setBindingForTesting(_Binding());
    await tester.pumpWidget(MaterialApp(
        navigatorKey: globalKey, home: const Scaffold(body: SizedBox())));
    final dialogs = OverlayDialogManager();
    final done = <String>[];

    /// What Back did.
    Future<String> back(
        {bool cancel = false, int buttons = 2, bool dismiss = false}) async {
      done.clear();
      dialogs.show((setState, close, context) {
        act(String what) => () {
              done.add(what);
              close();
            };
        return CustomAlertDialog(
          content: const Text('question'),
          actions: [
            for (var i = 0; i < buttons; i++)
              TextButton(onPressed: act('$i'), child: Text('button $i')),
          ],
          onSubmit: act('ok'),
          onCancel: cancel ? act('cancel') : null,
        );
      }, backDismiss: dismiss);
      await tester.pumpAndSettle();
      expect(find.text('question'), findsOneWidget);
      await BackButtonInterceptor.popRoute();
      await tester.pumpAndSettle();
      final there = find.text('question').evaluate().isNotEmpty;
      dialogs.dismissAll();
      await tester.pumpAndSettle();
      return done.isNotEmpty ? done.single : (there ? 'still there' : 'closed');
    }

    expect(await back(cancel: true), 'cancel');
    // The only button is the only way out.
    expect(await back(buttons: 1), 'ok');
    // Nobody knows which one the user means.
    expect(await back(), 'still there');
    expect(await back(cancel: true, dismiss: true), 'closed');
  });
}
