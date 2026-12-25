import 'dart:io';

import 'package:flutter_hbb/models/error_text.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, String> texts(String lang) {
  final entry =
      RegExp(r'\("((?:[^"\\]|\\.)*)",\s*"((?:[^"\\]|\\.)*)"\)');
  return {
    for (final m
        in entry.allMatches(File('../src/lang/$lang.rs').readAsStringSync()))
      m[1]!: m[2]!
  };
}

void main() {
  final tr = texts('tr'), en = texts('en');
  String turkish(String k) => (tr[k] ?? '').isEmpty ? (en[k] ?? k) : tr[k]!;
  String english(String k) => (en[k] ?? '').isEmpty ? k : en[k]!;

  // What the network layer really says.
  const raw = {
    'deadline has elapsed': 'err-no-answer',
    'Timeout': 'err-no-answer',
    'Failed to connect to 10.0.0.5:21116: deadline has elapsed':
        'err-no-answer',
    'Reset by the peer': 'err-lost',
    'An existing connection was forcibly closed by the remote host. (os error 10054)':
        'err-lost',
    'Var olan bir bağlantı zorla kapatıldı. (os error 10054)': 'err-lost',
    'Connection reset by peer (os error 104)': 'err-lost',
    'Connection refused (os error 111)': 'err-refused',
    'Bağlanılamadı. (os error 10061)': 'err-refused',
    'Network is unreachable (os error 101)': 'err-no-network',
    'Failed to connect via relay server: deadline has elapsed': 'err-relay',
    'Failed to connect to rendezvous server': 'err-server',
    'Handshake failed: box decryption failure': 'err-identity',
    '10.0.0.5:21118 is not the expected device': 'err-identity',
    'LICENSE_MISMATCH': 'err-identity',
    'Key mismatch': 'err-identity',
    'ID does not exist': 'err-no-id',
    'Remote desktop is offline': 'err-offline',
    'Closed manually by the peer': 'err-ended-there',
    'No permission of terminal': 'err-not-allowed',
    'Too many wrong attempts': 'err-too-many',
    'Please try 1 minute later': 'err-wait',
    // Older versions add this advice to every failure. It is not about too many tries.
    'Failed to connect to 10.0.0.5:21216: Please try later': 'err-lost',
    'Failed to connect via rendezvous server: Please try later': 'err-server',
    'not-sharing': 'err-not-sharing',
    'this-device': 'err-this-device',
    'The engine is not ready yet': 'err-not-ready',
  };

  test('every technical error has a plain text in both languages', () {
    raw.forEach((text, key) {
      expect(ErrorText.keyFor(text), key, reason: text);
      for (final t in [turkish, english]) {
        final said = ErrorText.plain(text, t);
        expect(said, isNot(key));
        expect(said, isNot(contains('os error')));
        expect(said[0], said[0].toUpperCase());
        // A text that passes twice stays as it is.
        expect(ErrorText.plain(said, t), said, reason: said);
      }
      expect(ErrorText.plain(text, turkish),
          isNot(ErrorText.plain(text, english)));
    });
  });

  test('every key of a plain text exists in both languages', () {
    final keys = en.keys.where((k) => k.startsWith('err-')).toList();
    expect(keys.length, 22);
    for (final k in keys) {
      expect(tr[k], isNotEmpty, reason: k);
    }
  });

  test('an unknown error is named as one and keeps its original', () {
    final said = ErrorText.plain('no_such_thing::x (os error 5)', turkish);
    expect(said, startsWith(turkish('err-other')));
    expect(said, endsWith('(os error 5)'));
  });

  test('other texts only get a capital letter', () {
    expect(ErrorText.plain('view_camera_unsupported_tip', turkish),
        turkish('view_camera_unsupported_tip'));
    expect(ErrorText.capital('içeri'), 'İçeri');
    expect(ErrorText.capital('invalid'), 'Invalid');
  });
}
