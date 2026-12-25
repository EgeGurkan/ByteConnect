import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/device_messages.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/message_model.dart';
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

  testWidgets('the chats show the newest device first and what is unread',
      (tester) async {
    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: DeviceChats())));
    expect(find.text('session-chat-tip'), findsOneWidget);

    final now = DateTime.now();
    messageModel.chats['111'] = [
      DeviceMessage(1, now.subtract(const Duration(minutes: 5)), 'old')
    ];
    messageModel.chats['222'] = [DeviceMessage(2, now, 'new')];
    messageModel.unread['222'] = 3;
    await tester.pump();

    expect(find.text('session-chat-tip'), findsNothing);
    expect(find.text('3'), findsOneWidget);
    expect(messageModel.unreadSum, 3);
    expect(tester.getTopLeft(find.text('new')).dy,
        lessThan(tester.getTopLeft(find.text('old')).dy));
  });

  test('a message says why it is not there yet', () {
    final now = DateTime.now();
    final m = DeviceMessage(7, now.subtract(const Duration(minutes: 1)), 'x',
        mine: true);
    expect(messageModel.stateOf(m), isNull);
    messageModel.waiting.add(7);
    expect(messageModel.stateOf(m), 'message-waiting');
    // A moment after writing nobody has to worry yet.
    expect(messageModel.stateOf(DeviceMessage(7, now, 'x', mine: true)), isNull);
    messageModel.waiting.clear();
    messageModel.refused.add(7);
    expect(messageModel.stateOf(m), 'message-refused');
    messageModel.refused.clear();
  });
}
