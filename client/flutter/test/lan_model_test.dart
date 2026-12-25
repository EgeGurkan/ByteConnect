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
}
