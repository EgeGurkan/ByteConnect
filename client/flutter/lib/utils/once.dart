import 'dart:async';

/// Lets a double click open something only once.
class Once {
  /// A new window needs a moment until it says what it shows.
  final Duration rest;
  final Set<String> _busy = {};

  Once([this.rest = const Duration(milliseconds: 1500)]);

  /// Null when the same thing is being opened already.
  Future<T?> run<T>(String what, Future<T> Function() open) async {
    if (!_busy.add(what)) return null;
    try {
      return await open();
    } finally {
      Timer(rest, () => _busy.remove(what));
    }
  }
}