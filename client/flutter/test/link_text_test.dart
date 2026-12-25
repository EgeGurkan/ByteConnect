import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The engine between the devices answers in Turkish. The app shows these texts in its own language.
void main() {
  final entry = RegExp(r'\("((?:[^"\\]|\\.)*)",\s*"((?:[^"\\]|\\.)*)"\)');
  Set<String> keys(String lang) => {
        for (final m in entry
            .allMatches(File('../src/lang/$lang.rs').readAsStringSync()))
          m[1]!
      };

  test('no text was saved with the wrong letters', () {
    for (final lang in ['tr', 'en']) {
      final text = File('../src/lang/$lang.rs').readAsStringSync();
      final wrong =
          RegExp('[\u00c2-\u00c5][\u0080-\u00bf\u0131\u0178\u2020\u2021]');
      expect(wrong.stringMatch(text), isNull, reason: lang);
    }
  });

  test('every error of the engine exists in both languages', () {
    final tr = keys('tr'), en = keys('en');
    final text = RegExp(r'"([^"\\{}<>]{8,})"');
    var found = 0;
    for (final f in ['engine.rs', 'room.rs', 'rooms.rs']) {
      final source = File('../../link/src/$f')
          .readAsStringSync()
          .split('#[cfg(test)]')
          .first;
      for (final line in source.split('\n')) {
        if (line.trim().startsWith('//')) continue;
        for (final m in text.allMatches(line)) {
          final t = m[1]!;
          if (!t.contains(' ') || !RegExp('[çğıöşüİ]').hasMatch(t)) continue;
          found++;
          expect(tr, contains(t));
          expect(en, contains(t));
        }
      }
    }
    expect(found, greaterThan(15));
  });

  test('nobody reads about a server that is not there', () {
    final lines = File('../src/lang/tr.rs').readAsLinesSync();
    // These belong to the settings for a server of the own, which are hidden.
    const hidden = [
      'erver', 'websocket', 'web_', 'Proxy', 'tls', 'ab_failed', 'e2ee'
    ];
    for (final l in lines) {
      final m = entry.firstMatch(l);
      if (m == null || !m[2]!.toLowerCase().contains('sunucu')) continue;
      expect(hidden.any(m[1]!.contains), true, reason: l);
    }
  });
}
