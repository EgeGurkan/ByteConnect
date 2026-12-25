/// Says in plain words what a technical error means and what to do about it.
///
/// The network layer reports errors such as "deadline has elapsed" or "os error 10054", always in
/// English. Only the text on the screen changes here; everything that decides by the text, such as
/// trying again, still sees the original.
class ErrorText {
  /// Lower-case parts of the original and the text key that explains it. The first match wins.
  static const _known = [
    (['not-sharing'], 'err-not-sharing'),
    (['this-device'], 'err-this-device'),
    (['engine is not ready'], 'err-not-ready'),
    (['id does not exist'], 'err-no-id'),
    (['remote desktop is offline'], 'err-offline'),
    (['please try 1 minute later'], 'err-wait'),
    (['too many wrong'], 'err-too-many'),
    (['no active console user'], 'err-no-user'),
    (['incoming only'], 'err-incoming-only'),
    (['due to inactivity', 'auto disconnect'], 'err-inactive'),
    (
      [
        'closed manually',
        'peer close',
        'connection manager window closed',
        'requested from connection manager',
        'main window is not open',
      ],
      'err-ended-there'
    ),
    (['no permission of'], 'err-not-allowed'),
    (['terminal not supported', 'terminal is not supported'], 'err-no-terminal'),
    (['privacy occupied', 'belongs to someone else'], 'err-privacy-busy'),
    (
      [
        'key mismatch',
        'license',
        'key overuse',
        'not the expected device',
        'handshake failed',
        'signature mismatch',
        'key exchange',
        'secure tcp',
        'public key',
        'possible mitm',
      ],
      'err-identity'
    ),
    (['relay'], 'err-relay'),
    (['rendezvous', 'id server'], 'err-server'),
    (
      [
        'unreachable',
        'no such host',
        'lookup address',
        'failed to resolve',
        'network error',
        'os error 11001',
        'os error 10051',
        'os error 10065',
        'os error 101)',
        'os error 113)',
      ],
      'err-no-network'
    ),
    (['refused', 'os error 10061', 'os error 111)'], 'err-refused'),
    (
      [
        'deadline',
        'timeout',
        'timed out',
        'os error 10060',
        'os error 110)',
        'direct connection',
        'punch hole',
        'direct transport',
      ],
      'err-no-answer'
    ),
    (
      [
        'reset by',
        'connection closed',
        'connection reset',
        'broken pipe',
        'aborted',
        'forcibly closed',
        'unexpected eof',
        'early eof',
        'end of file',
        'os error 10054',
        'os error 10053',
        'os error 104)',
        'os error 32)',
        'failed to connect',
      ],
      'err-lost'
    ),
  ];

  /// The key of the plain text for [raw], or null when it is no error of the network layer.
  static String? keyFor(String raw) {
    final t = raw.toLowerCase();
    for (final (parts, key) in _known) {
      if (parts.any(t.contains)) return key;
    }
    return null;
  }

  static bool isError(String type, String title) =>
      title == 'Connection Error' ||
      title == 'Login Error' ||
      title == 'Error' ||
      type.startsWith('relay-hint');

  /// [translate] gives the text of a key in the language of the app.
  static String plain(String raw, String Function(String) translate) {
    // Already in plain words, together with a hint.
    if (raw.contains('\n\n')) return raw;
    if (!raw.endsWith('_tip')) {
      final key = keyFor(raw);
      if (key != null) return translate(key);
    }
    final own = translate(raw);
    // Without a text of its own: say so, and keep the original for whoever looks into it.
    if (own == raw && RegExp(r'os error|[a-z]+_[a-z]+|[{}]|::').hasMatch(raw)) {
      return '${translate('err-other')}\n\n$raw';
    }
    return capital(own);
  }

  static String capital(String s) {
    if (s.isEmpty) return s;
    final first = s[0];
    return (first == 'i' && RegExp('[çğıöşü]').hasMatch(s)
            ? 'İ'
            : first.toUpperCase()) +
        s.substring(1);
  }
}
