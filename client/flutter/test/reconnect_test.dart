import 'package:flutter_hbb/models/reconnect.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final t = DateTime(2026);

  test('a lost connection is tried ten times', () {
    final p = ReconnectPolicy();
    expect([for (var i = 0; i < 11; i++) p.tryAgain(t)],
        [for (var i = 0; i < 10; i++) true, false]);
    // The user presses the button and gets ten more.
    expect(p.tryAgain(t), true);
    p.reset();
    expect(p.tries, 0);
  });

  test('a restart gets minutes instead of ten tries', () {
    final p = ReconnectPolicy()..restartBegins(t);
    final later = t.add(const Duration(minutes: 9));
    expect([for (var i = 0; i < 60; i++) p.tryAgain(later)], everyElement(true));
    final late = t.add(const Duration(minutes: 11));
    expect(p.tryAgain(late), false);
  });

  test('only a loss is tried again', () {
    for (final text in [
      'Connection reset by peer (os error 104)',
      'Reset by the peer',
      'Remote desktop is offline',
      'Timeout',
      'Failed to connect via relay server',
    ]) {
      expect(ReconnectPolicy.isLoss('error', 'Connection Error', text), true,
          reason: text);
      expect(
          ReconnectPolicy.isLoss('relay-hint', 'Connection Error', text), true);
    }
    for (final text in [
      'Closed manually by the peer',
      'Closed manually by web console',
      'Key mismatch',
      'ID does not exist',
      'Your ip is blocked by the peer',
    ]) {
      expect(ReconnectPolicy.isLoss('error', 'Connection Error', text), false,
          reason: text);
    }
    expect(ReconnectPolicy.isLoss('input-password', 'Password Required', ''),
        false);
  });
}
