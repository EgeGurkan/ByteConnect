import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/link_question.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the name shows the device and hides nothing', () {
    expect(deviceOfLink('123456789?key=abc'), '123456789');
    expect(deviceOfLink('of\u202eis\n-pc'), 'ofis-pc');
    expect(deviceOfLink('x' * 200).length, 61);
  });

  testWidgets('nothing opens before the user says yes', (tester) async {
    final answers = <bool>[];
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => answers.add(await askAboutLink(
              context, 'evil-pc',
              question: 'Q', yes: 'Y', no: 'N')),
          child: const Text('link'),
        ),
      ),
    ));
    for (final (button, answer) in [('N', false), ('Y', true)]) {
      answers.clear();
      await tester.tap(find.text('link'));
      await tester.pumpAndSettle();
      expect(find.text('evil-pc'), findsOneWidget);
      // A tap beside the question is no answer.
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(answers, isEmpty);
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      expect(answers, [answer]);
    }
  });
}
