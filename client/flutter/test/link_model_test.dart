import 'package:flutter_hbb/common/widgets/fixed_access.dart';
import 'package:flutter_hbb/models/link_model.dart';
import 'package:flutter_hbb/models/peer_tab_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final status = {
    'v': 7,
    'online': true,
    'lan': true,
    'devices': [
      {'id': '123456789', 'name': 'Pixel', 'os': 'Android', 'known': true, 'online': true},
      {
        'id': 'Ofis-PC',
        'name': 'OFIS',
        'alias': 'İş',
        'user': 'deniz',
        'os': 'Windows',
        'listed': true,
        'known': true,
        'online': false,
        'wake': true
      },
      {'id': 'mama', 'listed': true},
    ],
  };

  test('only what the user added is in the list', () {
    final s = LinkStatus(status);
    expect(s.listed.map((d) => d.id), ['Ofis-PC', 'mama']);
    // Somebody was here. The user can add that device, nobody else does it.
    expect(s.visitors.map((d) => d.id), ['123456789']);
    expect([for (final d in s.devices) d.title], ['Pixel', 'İş', 'mama']);
  });

  test('a device says what is known about it', () {
    final s = LinkStatus(status);
    final office = s.device('ofis-pc')!.toPeer();
    expect((office.hostname, office.username, office.platform, office.alias),
        ('OFIS', 'deniz', 'Windows', 'İş'));
    expect((office.online, s.device('123456789')!.toPeer().online),
        (false, true));
    expect(s.device('ofis-pc')!.wake, true);
    expect(s.device('nobody'), isNull);
    // The same entry again is no reason to draw the list again.
    expect(office.equal(LinkStatus(status).device('Ofis-PC')!.toPeer()), true);
  });

  test('the state is said for every answer', () {
    LinkState state(Map<String, dynamic> j, {bool patient = false}) =>
        LinkStatus(j).state(patient: patient);
    expect(state(status), LinkState.ready);
    expect(state({}, patient: true), LinkState.starting);
    expect(state({'error': 'off'}), LinkState.failed);
    final offline = {...status, 'online': false};
    expect(state(offline, patient: true), LinkState.starting);
    expect(state(offline), LinkState.onlyHere);
    expect(state({...offline, 'lan': false}), LinkState.failed);
    expect(LinkStatus.texts.keys.toSet(), LinkState.values.toSet());
  });

  test('a device with a name goes back to a random ID', () {
    expect(renewIdText('123 456 789'), 'Renew ID');
    expect(renewIdText('ofis-pc'), 'back-to-random-id');
  });

  test('the lists have their order, unless somebody moved them', () {
    final order = PeerTabModel.defaultOrder;
    expect(order.toSet().length, PeerTabModel.maxTabCount);
    expect([
      for (final i in order) PeerTabIndex.values[i]
    ], [
      PeerTabIndex.active,
      PeerTabIndex.recent,
      PeerTabIndex.fav,
      PeerTabIndex.lan,
      PeerTabIndex.group,
      PeerTabIndex.rdp,
      PeerTabIndex.chat,
      PeerTabIndex.bridge,
      PeerTabIndex.ab
    ]);
    for (final old in [
      [0, 1, 2, 3, 4, 5],
      [0, 1, 2, 4, 3, 5],
      [0, 1, 4, 2, 3, 5, 6],
      [0, 1, 2, 4, 6, 5, 3]
    ]) {
      expect(PeerTabModel.isFormerDefault(old), true);
    }
    expect(PeerTabModel.isFormerDefault([4, 0, 1, 2, 3, 5]), false);
    expect(PeerTabModel.isFormerDefault(order), false);
  });
}
