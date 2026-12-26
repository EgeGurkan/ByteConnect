import 'package:flutter_hbb/mobile/widgets/app_update.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const url = 'https://github.com/EgeGurkan/ByteConnect/releases/tag/v9.0.0';
  bool may({
    bool enabled = true,
    bool busy = false,
    String to = url,
    String last = '',
    Duration since = Duration.zero,
  }) =>
      mayUpdateByItself(
          enabled: enabled,
          busy: busy,
          url: to,
          lastTried: last,
          sinceLastTry: since);

  test('a new version starts on its own', () => expect(may(), isTrue));

  test('not when it is turned off, during a session or without a version', () {
    expect(may(enabled: false), isFalse);
    expect(may(busy: true), isFalse);
    expect(may(to: ''), isFalse);
  });

  test('the same version waits after a try, a newer one does not', () {
    expect(may(last: url, since: const Duration(hours: 5)), isFalse);
    expect(may(last: url, since: const Duration(hours: 6)), isTrue);
    expect(may(last: '${url}1', since: Duration.zero), isTrue);
  });

  test('does not re-trigger automatically once install prompt was shown for that version', () {
    expect(
      mayUpdateByItself(
        enabled: true,
        busy: false,
        url: url,
        lastTried: '',
        sinceLastTry: const Duration(days: 2),
        promptedUrl: url,
      ),
      isFalse,
    );
    expect(
      mayUpdateByItself(
        enabled: true,
        busy: false,
        url: '${url}1',
        lastTried: '',
        sinceLastTry: Duration.zero,
        promptedUrl: url,
      ),
      isTrue,
    );
  });
}
