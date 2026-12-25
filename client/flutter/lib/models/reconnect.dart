/// When a lost connection is tried again, and when not.
class ReconnectPolicy {
  static const retrySeconds = 5;
  static const maxTries = 10;

  /// A computer that was told to restart is certainly away for this long.
  static const restartSeconds = 30;

  /// It may install updates on the way.
  static const restartLimit = Duration(minutes: 10);

  int tries = 0;
  DateTime? _restartUntil;

  bool restarting(DateTime now) => _restartUntil?.isAfter(now) ?? false;

  void restartBegins(DateTime now) {
    tries = 0;
    _restartUntil = now.add(restartLimit);
  }

  /// Connected, or the user takes over.
  void reset() {
    tries = 0;
    _restartUntil = null;
  }

  /// The connection worked and broke. Each try asks the server first whether the device is online,
  /// so nothing is needed between the two devices for that.
  static bool isLoss(String type, String title, String text) {
    if (title != 'Connection Error') return false;
    if (type != 'error' && !type.startsWith('relay-hint')) return false;
    final t = text.toLowerCase();
    // Somebody ended it, or trying again changes nothing.
    return ![
      'manually',
      'mismatch',
      'restricted',
      'incoming only',
      'not allowed',
      'not exist',
      'blocked',
      'license',
      'untrusted-device',
    ].any(t.contains);
  }

  /// Counts the try. False when it is time to give up and leave it to the user.
  bool tryAgain(DateTime now) {
    if (!restarting(now) && tries >= maxTries) {
      reset();
      return false;
    }
    tries++;
    return true;
  }

  /// A direct way that keeps breaking may be blocked. Every third try goes through the server.
  bool get throughServer => tries % 3 == 0;
}
