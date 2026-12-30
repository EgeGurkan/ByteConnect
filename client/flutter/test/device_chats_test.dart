import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/chats.dart';
import 'package:flutter_hbb/common/widgets/device_card.dart';
import 'package:flutter_hbb/common/widgets/message_files.dart';
import 'package:flutter_hbb/common/widgets/rdp_devices.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/message_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/rdp_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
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
    peerCardUiType.value = PeerUiType.list;
    addTearDown(() => peerCardUiType.value = PeerUiType.grid);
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

    // Grid view places the newest chat first (to the left) with no layout overflow.
    peerCardUiType.value = PeerUiType.grid;
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(tester.getTopLeft(find.text('new')).dx,
        lessThan(tester.getTopLeft(find.text('old')).dx));

    // Small tile view also renders cleanly.
    peerCardUiType.value = PeerUiType.tile;
    await tester.pump();
    expect(tester.takeException(), isNull);

    // Reading them takes the number away at once.
    messageModel.unread.remove('222');
    await tester.pump();
    expect(find.text('3'), findsNothing);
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

  test('a message says how far it came', () {
    final at = DateTime.now().subtract(const Duration(minutes: 1));
    final m = DeviceMessage(8, at, 'x', mine: true);
    expect(messageModel.receiptOf(m), MessageReceipt.received);
    messageModel.readThere.add(8);
    expect(messageModel.receiptOf(m), MessageReceipt.read);
    expect(messageModel.receiptOf(DeviceMessage(8, at, 'x')), isNull);
    messageModel.readThere.clear();
    messageModel.waiting.add(9);
    final now = DeviceMessage(9, DateTime.now(), 'x', mine: true);
    expect(messageModel.receiptOf(now), MessageReceipt.sent);
    // One that did not arrive says why, and nothing else.
    messageModel.tooOld.add(8);
    expect(messageModel.stateOf(m), 'message-too-old');
    expect(messageModel.receiptOf(m), isNull);
    messageModel.tooOld.clear();
    messageModel.waiting.clear();
  });

  test('a file shows its name where a text would be', () {
    final file = MessageFile.from({'name': 'a.pdf', 'size': 5, 'sha': 'x'})!;
    expect(DeviceMessage(1, DateTime.now(), '', file: file).summary,
        contains('a.pdf'));
    expect(MessageFile.from(null), isNull);
  });

  test('a saved file is known after a restart too', () {
    final at = DateTime.now();
    const file = MessageFile('a.pdf', 5);
    final m = DeviceMessage(1, at, '', file: file);
    final saved = SavedFiles('')..add(m, 'content://a');
    final later = SavedFiles('$saved');
    expect(later[m], 'content://a');
    // The same number in a chat that began anew is another message.
    final other =
        DeviceMessage(1, at.add(const Duration(days: 1)), '', file: file);
    expect(later[other], isNull);
    for (var i = 2; i < 700; i++) {
      later.add(DeviceMessage(i, at, '', file: file), '$i');
    }
    expect((jsonDecode('$later') as Map).length, 500);
    expect(SavedFiles('nonsense')[m], isNull);
  });

  test('one file that does not go does not hold up the others', () async {
    final sent = <String>[];
    Future<String?> send(String path) async {
      sent.add(path);
      return path.contains('big') ? 'too big' : null;
    }

    expect(await sendAll([r'C:\a\big.zip', '/b/c.txt'], send), 'big.zip: too big');
    expect(sent.length, 2);
    expect(await sendAll(['big'], send), 'too big');
    expect(await sendAll([], send), isNull);
  });

  testWidgets('the card of an RDP computer has room for everything',
      (tester) async {
    final d = RdpDevice.fromJson({
      'key': 'a',
      'host': 'a-very-long-name-of-a-computer.example.com',
      'user': r'COMPANY\somebody.with.a.long.name',
      'name': 'A computer with a very long name'
    })!;
    final kinds = [
      for (final type in PeerUiType.values) (false, type),
      (true, PeerUiType.grid)
    ];
    for (final (phone, type) in kinds) {
      stateGlobal.isPortrait.value = phone;
      peerCardUiType.value = type;
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: SizedBox(
                  width: phone ? 360 : 700,
                  height: 600,
                  child: DeviceCards(count: 2, card: (i) => RdpCard(d, key: ValueKey(i)))))));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('MRDP'), findsNWidgets(2));
      expect(tester.getSize(find.byType(RdpCard).first).height,
          phone ? 68 : type == PeerUiType.grid ? 132 : 56);
    }
    stateGlobal.isPortrait.value = false;
    peerCardUiType.value = PeerUiType.grid;
  });
}
