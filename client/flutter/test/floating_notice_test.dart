import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/floating_notice.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('FloatingNoticeController caps visible stack and manages update state',
      () {
    final ctrl = FloatingNoticeController();
    ctrl.show(title: 'A', message: '1');
    ctrl.show(title: 'B', message: '2');
    ctrl.show(title: 'C', message: '3');
    ctrl.show(title: 'D', message: '4');
    expect(ctrl.items.map((e) => e.title), ['B', 'C', 'D']);

    ctrl.dismiss(ctrl.items.first.id);
    expect(ctrl.items.map((e) => e.title), ['C', 'D']);

    ctrl.beginUpdate('https://example.com/v1.6.3');
    expect(ctrl.updateBusy.value, true);
    expect(ctrl.updateProgress.value, null);
    ctrl.setUpdateProgress(0.65);
    expect(ctrl.updateProgress.value, 0.65);
    ctrl.endUpdate();
    expect(ctrl.updateBusy.value, false);
    expect(ctrl.updateProgress.value, null);

    ctrl.dismissUpdatePrompt('https://example.com/v1.6.3');
    expect(ctrl.updateDismissedUrl.value, 'https://example.com/v1.6.3');
    ctrl.resetUpdateDismissal();
    expect(ctrl.updateDismissedUrl.value, '');
  });

  testWidgets('FloatingNoticeCard pauses countdown on hover and dismisses after exit',
      (tester) async {
    var dismissed = false;
    const notice = FloatingNotice(
      id: 1,
      title: 'Sync Complete',
      message: 'Everything is up to date.',
      duration: Duration(milliseconds: 500),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 252,
            child: FloatingNoticeCard(
              notice: notice,
              radius: 11,
              onDismiss: () => dismissed = true,
            ),
          ),
        ),
      ),
    ));

    expect(find.text('Sync Complete'), findsOneWidget);
    expect(find.text('Everything is up to date.'), findsOneWidget);

    // Move mouse over the card before countdown finishes.
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveTo(tester.getCenter(find.byType(FloatingNoticeCard)));
    await tester.pump();

    // Even well past the 500ms duration, hover keeps the popup open.
    await tester.pump(const Duration(seconds: 2));
    expect(dismissed, false);

    // Move mouse away: countdown resumes and dismisses the card.
    await gesture.moveTo(const Offset(1, 1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump(const Duration(milliseconds: 300));
    expect(dismissed, true);
  });

  testWidgets('MiniUpdateCard shows compact progress bar while updating',
      (tester) async {
    var tapped = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 260,
            child: MiniUpdateCard(
              releaseUrl: 'https://github.com/EgeGurkan/ByteConnect/releases/tag/v1.6.3',
              updating: true,
              progress: 0.42,
              radius: 16,
              onUpdate: () => tapped = true,
              onDismiss: () {},
            ),
          ),
        ),
      ),
    ));

    expect(find.text('42%'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(tapped, false);
  });
}
