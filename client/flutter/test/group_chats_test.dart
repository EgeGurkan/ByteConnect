import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/chats.dart';
import 'package:flutter_hbb/common/widgets/device_card.dart';
import 'package:flutter_hbb/common/widgets/peers_view.dart' show peerSearchText;
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/call_model.dart';
import 'package:flutter_hbb/models/lan_model.dart';
import 'package:flutter_hbb/models/link_model.dart';
import 'package:flutter_hbb/models/message_model.dart';
import 'package:flutter_hbb/models/peer_tab_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

final _asked = <String>[];
final _saved = <String, String>{};
var _order = '';

class _Binding extends Fake implements RustdeskImpl {
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  Future<void> mainSetLocalOption(
          {required String key, required String value, dynamic hint}) async =>
      _saved[key] = value;

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) =>
      k.contains('order') ? _order : '';

  @override
  Future<String> mainGetCommon({required String key, dynamic hint}) async {
    _asked.add(key);
    return key.contains('"status"') ? '' : jsonEncode({'ok': true, 'rid': 'new'});
  }

  @override
  bool isDisableAb({dynamic hint}) => false;

  @override
  bool isDisableAccount({dynamic hint}) => false;

  @override
  bool isDisableGroupPanel({dynamic hint}) => false;
}

Map<String, dynamic> _member(int id, String name, {bool me = false}) => {
      'id': id,
      'name': name,
      'device': 'id-$id',
      'node': 'node-$id',
      'joined': id,
      'me': me,
      'online': true
    };

Map<String, dynamic> _group(String rid,
        {String name = '', bool over = false, String by = ''}) =>
    {
      'rid': rid,
      'name': name,
      'group': true,
      'over': over,
      'by': by,
      'joined': 1000,
      'members': [_member(1, 'PC', me: true), _member(2, 'Ada'), _member(3, 'Can')]
    };

void main() {
  setUpAll(() async {
    isTest = true;
    platformFFI.setBindingForTesting(_Binding());
    await initGlobalFFI();
  });

  setUp(() {
    _asked.clear();
    lanModel.status.value = LanStatus({
      'rooms': [
        {'rid': 'lan', 'name': 'Ev', 'members': [_member(1, 'PC', me: true)]}
      ],
      'groups': [_group('g1'), _group('g2', name: 'Aile', over: true)]
    });
    linkModel.status = LinkStatus({
      'devices': [
        {'id': 'id-2', 'node': 'node-2', 'name': 'Ada', 'alias': 'Ablam'}
      ]
    });
    lanModel.chats.clear();
    messageModel.chats.clear();
    hiddenChats.clear();
  });

  test('a group is no room of the LAN bridge, and is called after its people',
      () {
    final s = lanModel.status.value;
    expect(s.rooms.map((r) => r.rid), ['lan']);
    expect(s.room('g1')!.isGroup, isTrue);
    expect(s.room('g1')!.name, 'Ablam, Can');
    expect(s.room('g2')!.name, 'Aile');
    // A call can come from a group that this device is in.
    expect(callModel.everywhere.map((p) => p.rid ?? p.node),
        ['lan', 'g1', 'node-2']);
    lanModel.unread['g1'] = 2;
    expect((lanModel.hasNews, lanModel.unreadSum), (false, 2));
    lanModel.unread.clear();
  });

  test('the user can write to whoever is in a group too', () {
    expect(chatPeople().map((p) => p.name).toSet(), {'Ablam', 'Can'});
  });

  test('who did not get the group is said in words', () {
    final r = Gathered.from({'ok': true, 'rid': 'x', 'away': ['Can'], 'old': null});
    expect((r.rid, r.error, r.note), ('x', null, 'Can: group-away-tip'));
    expect(Gathered.from({'error': 'group-nobody'}).error, 'group-nobody');
  });

  test('the chats have their place beside RDP', () {
    int after(List<int> all) => all[all.indexOf(PeerTabIndex.rdp.index) + 1];
    // Nobody moved anything, or somebody did before there were chats. What is open always comes first.
    for (final (saved, first) in [
      ('', 0),
      ('[0,1,2,4,6,5,3]', 0),
      ('[4,6,0,1,2,5,3]', 4),
      ('[4,6,7,0,1,2,5,3]', 4)
    ]) {
      _order = saved;
      final m = PeerTabModel(WeakReference(gFFI));
      expect(m.orders.toSet().length, PeerTabModel.maxTabCount);
      expect((m.orders[0], m.orders[1], after(m.orders)),
          (PeerTabIndex.active.index, first, PeerTabIndex.chat.index));
    }
    _order = '';
  });

  Future<void> show(WidgetTester tester, {Size size = const Size(400, 800)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final manager = OverlayKeyState();
    gFFI.dialogManager.setOverlayState(manager);
    await tester.pumpWidget(MaterialApp(
        home: Overlay(key: manager.key, initialEntries: [
      OverlayEntry(builder: (_) => const Scaffold(body: DeviceChats()))
    ])));
    await tester.pump();
  }

  testWidgets('the search finds names and what was written', (tester) async {
    peerSearchText.value = '';
    chatSort.value = 'Default';
    chatMarked.value = null;
    peerCardUiType.value = PeerUiType.list;
    addTearDown(() {
      peerSearchText.value = '';
      chatSort.value = 'Default';
      chatMarked.value = null;
    });
    lanModel.chats['g1'] = [
      RoomMessage({'id': 1, 'name': 'Can', 'text': 'pazar kahvaltısı', 'at': 5}),
      RoomMessage({'id': 2, 'name': 'Can', 'text': 'tamam', 'at': 6})
    ];
    await show(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Can: tamam'), findsOneWidget);
    expect(find.text('group-over-short'), findsOneWidget);
    peerSearchText.value = 'kahvaltı';
    await tester.pump();
    expect(find.text('Can: pazar kahvaltısı'), findsOneWidget);
    expect(find.text('Aile'), findsNothing);
    peerSearchText.value = 'aile';
    await tester.pump();
    expect(find.text('Aile'), findsOneWidget);
    peerSearchText.value = 'xyz';
    await tester.pump();
    expect(find.text('chat-not-found'), findsOneWidget);
  });

  test('chat sorting supports Default, Name and Status', () {
    final items = [
      (name: 'Zeynep', at: DateTime(2026, 1, 2), unread: 0, call: false),
      (name: 'Ahmet', at: DateTime(2026, 1, 1), unread: 3, call: false),
      (name: 'Mert', at: DateTime(2026, 1, 3), unread: 0, call: true),
    ];
    List<String> order(String mode) => sortChatItems(
          items,
          mode,
          titleOf: (e) => e.name,
          atOf: (e) => e.at,
          unreadOf: (e) => e.unread,
          activeCallOf: (e) => e.call,
        ).map((e) => e.name).toList();

    expect(order('Default'), ['Mert', 'Zeynep', 'Ahmet']);
    expect(order('Name'), ['Ahmet', 'Mert', 'Zeynep']);
    expect(order('Status'), ['Mert', 'Ahmet', 'Zeynep']);
  });

  testWidgets('a right click deletes a chat, after a question', (tester) async {
    await show(tester);
    final row = tester.getCenter(find.text('Ev'));
    final mouse = await tester.startGesture(row,
        kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await mouse.up();
    await tester.pumpAndSettle();
    expect(find.text('chat-members'), findsOneWidget);
    await tester.tap(find.text('chat-delete'));
    await tester.pumpAndSettle();
    expect(find.text('chat-delete-room-tip'), findsOneWidget);
    expect(_asked.where((a) => a.contains('hide')), isEmpty);
    await tester.tap(find.text('chat-delete').last);
    await tester.pumpAndSettle();
    expect(_asked.any((a) => a.contains('"hide"') && a.contains('lan')), isTrue);
    expect(_saved['chats-hidden'], '["lan"]');
    // The room stays, and shows again with the next message.
    expect(find.text('Ev'), findsNothing);
    lanModel.chats['lan'] = [
      RoomMessage({'id': 9, 'name': 'Can', 'text': 'selam', 'at': 7})
    ];
    await tester.pump();
    expect(find.text('Ev'), findsOneWidget);
  });

  testWidgets('one person opens a chat, several make a group', (tester) async {
    await show(tester);
    newChatDialog();
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsNWidgets(2));
    await tester.tap(find.text('Ablam'));
    await tester.pump();
    expect(find.text('chat-begin'), findsOneWidget);
    expect(find.text('group-name'), findsNothing);
    await tester.tap(find.text('Can'));
    await tester.pump();
    expect(find.text('group-create'), findsOneWidget);
    expect(find.text('group-name'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(_asked.where((a) => a.contains('group-create')), isEmpty);
  });

  testWidgets('a chat leaves the keyboard to the question above it',
      (tester) async {
    await show(tester);
    // As a chat does when the keyboard comes and goes.
    late void Function(VoidCallback) again;
    gFFI.dialogManager.show((setState, close, context) {
      again = setState;
      return const CustomAlertDialog(title: Text('below'), content: TextField());
    }, tag: 'below');
    await tester.pumpAndSettle();
    renameGroupDialog(lanModel.status.value.room('g1')!);
    await tester.pumpAndSettle();
    final above = find.descendant(
        of: find.byType(TextFormField), matching: find.byType(EditableText));
    bool focused() =>
        tester.widget<EditableText>(above).focusNode.hasPrimaryFocus;
    expect(focused(), isTrue);
    again(() {});
    await tester.pumpAndSettle();
    expect(focused(), isTrue);
    await tester.tap(find.text('Cancel'));
    gFFI.dialogManager.dismissByTag('below');
    await tester.pumpAndSettle();
  });
}