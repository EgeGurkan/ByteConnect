import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/utils/wake.dart';

void main() {
  test('parseWakeRelays parses relay options and drops empty targets', () {
    final list = parseWakeRelays([
      {
        'id': 'tab1',
        'node': 'abc123',
        'name': 'Ev Tableti',
        'online': true,
        'lan': true,
        'same_lan': false,
        'stranger': false,
      },
      {
        'id': '',
        'node': '',
        'name': 'Invalid',
      },
      {
        'id': 'lap1',
        'node': '',
        'name': '',
        'online': false,
        'lan': false,
        'same_lan': false,
        'stranger': true,
      },
    ]);
    expect(list.length, 2);
    expect(list[0].target, 'abc123');
    expect(list[0].displayName, 'Ev Tableti');
    expect(list[0].online, isTrue);
    expect(list[0].lan, isTrue);
    expect(list[1].target, 'lap1');
    expect(list[1].displayName, 'lap1');
    expect(list[1].stranger, isTrue);
  });

  test('formatWakeSuccessMessage distinguishes local vs relayed wake', () {
    String fakeTr(String key) => switch (key) {
          'wake-sent-via-tip' => 'Sent via {device}.',
          'wake-sent-tip' => 'Sent locally.',
          _ => key,
        };
    final localMsg = formatWakeSuccessMessage(
      {
        'ok': true,
        'local': true,
        'via': ['Tablet'],
      },
      tr: fakeTr,
    );
    expect(localMsg, 'Sent locally.');

    final relayedMsg = formatWakeSuccessMessage(
      {
        'ok': true,
        'local': false,
        'via': ['Tablet'],
      },
      tr: fakeTr,
    );
    expect(relayedMsg, 'Sent via Tablet.');
  });
}
