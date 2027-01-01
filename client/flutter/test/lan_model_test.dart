import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/glass.dart';
import 'package:flutter_hbb/common/widgets/revealable_password.dart';
import 'package:flutter_hbb/models/lan_model.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _room(String rid, int range, {bool on = true}) => {
      'rid': rid,
      'name': 'Oda $rid',
      'ip': '10.201.$range.1/24',
      'on': on,
      'chat': 0,
      'members': [
        {'id': 1, 'name': 'pc', 'device': 'office-pc', 'ip': '10.201.$range.1', 'me': true},
        {'id': 2, 'name': 'tel', 'device': '123', 'ip': '10.201.$range.2', 'online': true},
        {'id': 3, 'name': 'ali', 'device': '456', 'ip': '10.201.$range.3', 'online': false},
      ],
      'requests': [
        {'id': 9, 'name': 'veli', 'device': '789'},
        {'id': 10, 'name': 'ali', 'device': '456', 'other': true}
      ],
    };

Map<String, dynamic> _status(String state, List networks,
        {bool secondOn = true}) =>
    {
      'rooms': [_room('a', 1), _room('b', 2, on: secondOn)],
      'network': {
        'state': state,
        'detail': {'running': true, 'rooms': networks}
      },
    };

void main() {
  test('while the network runs, it says who is there', () {
    final s = LanStatus(_status('on', [
      {
        'ip': '10.201.1.1',
        'running': true,
        'nodes': [
          {'ip': '10.201.1.3', 'direct': true, 'ms': 4}
        ]
      }
    ]));
    final a = s.room('a')!;
    expect([a.ip, a.state, a.requests.first.name], ['10.201.1.1', 'on', 'veli']);
    // One that uses the name of somebody else is marked.
    expect(a.requests.map((q) => q.other), [false, true]);
    expect(a.members.map(a.isOnline), [true, false, true]);
    expect(a.nodes['10.201.1.3']!.direct, true);
  });

  test('every room has a state of its own', () {
    final networks = [
      {'ip': '10.201.2.1', 'running': true, 'nodes': []},
      {'ip': '10.201.1.1', 'running': false, 'error': 'x'},
    ];
    states(LanStatus s) => s.rooms.map((r) => r.state).toList();
    expect(states(LanStatus(_status('on', networks))), ['error', 'on']);
    expect(states(LanStatus(_status('on', [networks.first]))), ['starting', 'on']);
    expect(states(LanStatus(_status('on', networks, secondOn: false))), ['error', 'off']);
    expect(states(LanStatus(_status('permission', []))), ['permission', 'permission']);
    expect(LanStatus(_status('on', networks)).room('c'), null);
  });

  test('a tunnel is as direct as the connection of the app', () {
    LanNode node(Map<String, dynamic> j) => LanNode({'direct': true, ...j});
    final near = LanMember({'direct': true}), far = LanMember({});
    expect(node({'tunnel': true}).isDirect(near), true);
    expect(node({'tunnel': true}).isDirect(far), false);
    expect(node({}).isDirect(far), true);
    expect(LanNode({}).isDirect(near), false);
  });

  test('while it is off, the room says who is there', () {
    final a = LanStatus(_status('off', [])).room('a')!;
    expect(a.members.map(a.isOnline), [false, true, false]);
  });

  test('without a room nothing breaks', () {
    for (final json in <Map<String, dynamic>>[
      {},
      {'rooms': null, 'waiting': null, 'network': {}},
    ]) {
      final s = LanStatus(json);
      expect([s.rooms, s.waiting, s.removed, s.invitations],
          [isEmpty, isEmpty, isEmpty, isEmpty]);
      expect(s.state, 'off');
    }
    final s = LanStatus({
      'rooms': [],
      'waiting': [
        {'target': '123', 'rid': 'r', 'name': 'Ev'}
      ],
      'removed': [
        {'rid': 'x', 'name': 'Oyun'}
      ],
      'invited': [
        {'rid': 'y', 'name': 'Film', 'by': 'Ali'}
      ],
    });
    expect([s.waiting.single.room, s.removed['x']], ['Ev', 'Oyun']);
    final i = s.invitations.single;
    expect([i.rid, i.room, i.by, s.waiting.single.invited],
        ['y', 'Film', 'Ali', false]);
  });

  test('room sorting supports join time, alphabetical, and drag-and-drop custom order', () {
    final model = LanModel();
    final rooms = [
      LanRoom({'rid': 'r1', 'name': 'Çalışma', 'ip': '10.201.1.1/24', 'joined': 300}, const {}),
      LanRoom({'rid': 'r2', 'name': 'Alpha', 'ip': '10.201.2.1/24', 'joined': 100}, const {}),
      LanRoom({'rid': 'r3', 'name': 'Beta', 'ip': '10.201.3.1/24', 'joined': 200}, const {}),
      LanRoom({'rid': 'r4', 'name': 'alpha', 'ip': '10.201.4.1/24', 'joined': 400}, const {}),
    ];

    // Join time ascending (default) and descending toggle.
    expect(model.orderedRooms(rooms).map((r) => r.rid), ['r2', 'r3', 'r1', 'r4']);
    model.selectSort(LanRoomSort.joined, rooms);
    expect(model.orderedRooms(rooms).map((r) => r.rid), ['r4', 'r1', 'r3', 'r2']);

    // Alphabetical ascending (Turkish-aware, deterministic case-sensitive tie-break) and descending.
    model.selectSort(LanRoomSort.alphabetical, rooms);
    expect(model.orderedRooms(rooms).map((r) => r.rid), ['r2', 'r4', 'r3', 'r1']);
    model.selectSort(LanRoomSort.alphabetical, rooms);
    expect(model.orderedRooms(rooms).map((r) => r.rid), ['r1', 'r3', 'r4', 'r2']);

    // Dragging switches to custom order and persists across temporary sort switches.
    model.reorderRooms(3, 0, rooms); // move r2 from bottom to top of current [r1, r3, r4, r2]
    expect(model.sortMode.value, LanRoomSort.custom);
    expect(model.orderedRooms(rooms).map((r) => r.rid), ['r2', 'r1', 'r3', 'r4']);

    model.selectSort(LanRoomSort.joined, rooms);
    expect(model.orderedRooms(rooms).map((r) => r.rid), ['r2', 'r3', 'r1', 'r4']);
    model.selectSort(LanRoomSort.custom, rooms);
    expect(model.orderedRooms(rooms).map((r) => r.rid), ['r2', 'r1', 'r3', 'r4']);

    // Newly joined room appends after saved custom rooms.
    final withNew = [
      ...rooms,
      LanRoom({'rid': 'r5', 'name': 'Yeni', 'ip': '10.201.5.1/24', 'joined': 500}, const {}),
    ];
    expect(model.orderedRooms(withNew).map((r) => r.rid), ['r2', 'r1', 'r3', 'r4', 'r5']);
  });

  test('service stop deactivates all rooms and start restores prior enabled/disabled states', () {
    final model = LanModel()..on.value = true;
    final enabledRoom = LanRoom(_room('a', 1, on: true), const {});
    final disabledRoom = LanRoom(_room('b', 2, on: false), const {});

    expect(model.isOn(enabledRoom), true);
    expect(model.isOn(disabledRoom), false);

    // Stopping the service deactivates every room without mutating saved per-room flags.
    model.serviceStopped.value = true;
    expect(model.isOn(enabledRoom), false);
    expect(model.isOn(disabledRoom), false);
    expect(enabledRoom.on, true);
    expect(disabledRoom.on, false);

    // Restarting restores exact prior enabled/disabled state for each room.
    model.serviceStopped.value = false;
    expect(model.isOn(enabledRoom), true);
    expect(model.isOn(disabledRoom), false);
  });

  test('concentricRadius follows the 3-step concentric corner rule', () {
    expect(concentricRadius(outerRadius: 12, padding: 4, outerBorder: 0), 8);
    expect(concentricRadius(outerRadius: 12, padding: 5, outerBorder: 0), 7);
    expect(concentricRadius(outerRadius: 12, padding: 4, outerBorder: 1), 7);
    expect(concentricRadius(outerRadius: 12, padding: 11, outerBorder: 1), 6);
    expect(concentricRadius(outerRadius: 12, padding: 14, outerBorder: 1), 6);
    expect(concentricRadius(outerRadius: 12, padding: 18, outerBorder: 1), closeTo(8.67, 0.05));
    expect(concentricRadius(outerRadius: 12, padding: 23, outerBorder: 1), 12);
    expect(concentricRadius(outerRadius: 20, padding: 16, outerBorder: 1), 10);
  });

  test('RevealablePasswordText masks exact password length and ignores placeholders', () {
    expect(RevealablePasswordText.shouldMask(''), false);
    expect(RevealablePasswordText.shouldMask('-'), false);
    expect(RevealablePasswordText.shouldMask('Generating ...'), false);
    expect(RevealablePasswordText.shouldMask('ab34xy'), true);
    expect(RevealablePasswordText.maskOf('ab34xy'), '******');
    expect(RevealablePasswordText.maskOf('1234567890'), '**********');
  });
}
