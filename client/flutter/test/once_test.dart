import 'package:flutter_hbb/utils/once.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a double click opens one window, another device opens too', () async {
    final once = Once(const Duration(milliseconds: 60));
    final opened = <String>[];
    Future<String> open(String id) async {
      await Future.delayed(const Duration(milliseconds: 30));
      opened.add(id);
      return id;
    }

    final all = await Future.wait([
      once.run('1 a', () => open('a')),
      once.run('1 a', () => open('a')),
      once.run('1 b', () => open('b')),
      once.run('2 a', () => open('a, files')),
    ]);
    expect(all, ['a', null, 'b', 'a, files']);
    // Still too soon, the window does not answer yet.
    expect(await once.run('1 a', () => open('a')), null);
    await Future.delayed(const Duration(milliseconds: 100));
    expect(await once.run('1 a', () => open('a')), 'a');
    expect(opened, ['a', 'b', 'a, files', 'a']);
  });

  test('after a failure it can be tried again', () async {
    final once = Once(Duration.zero);
    await expectLater(once.run('a', () async => throw 'no'), throwsA('no'));
    await Future.delayed(const Duration(milliseconds: 20));
    expect(await once.run('a', () async => 1), 1);
  });
}