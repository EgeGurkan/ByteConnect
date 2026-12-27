// How many pictures a second a session asks for, and what happens on a slow connection.

import 'dart:math';

/// The choices of the menu. "Automatic" stands before them.
const kFpsSteps = [15, 30, 60, 120, 240];

/// As the option of the device is called. Empty means automatic.
const kOptionFps = 'fps';

/// What the screen of the other device can show. Without an answer (an older version, a phone) everything
/// that older versions understand.
List<int> fpsChoices(int remote) => [
      for (final f in kFpsSteps)
        // A screen of 60 Hz often says 59.
        if (f <= 30 || f <= (remote > 0 ? remote + 2 : 120)) f
    ];

/// As fast as the other screen, but not more than this one can show.
int automaticFps(int remote, int here) {
  if (remote <= 0) return 30;
  final most = here >= 30 ? min(remote, here) : remote;
  return most.clamp(30, 240);
}

/// The number to ask for. A choice that this screen does not have counts as automatic.
int wantedFps(String? option, int remote, int here) {
  final f = int.tryParse(option ?? '') ?? 0;
  return fpsChoices(remote).contains(f) ? f : automaticFps(remote, here);
}

/// How a size is called in shops.
String sizeName(int width, int height) {
  final size = '${width}x$height';
  final name = const {
    '1280x720': '720p',
    '1920x1080': '1080p',
    '2560x1440': '2K',
    '3840x2160': '4K',
    '7680x4320': '8K',
  }[size];
  return name == null ? size : '$name ($size)';
}

/// Notices a connection that cannot carry the picture: the answers wait behind it, again and again.
/// One that is only far away answers late too, but always equally late.
class SlowLink {
  static const _late = 150;
  static const _hopeless = 600;

  final _last = <int>[];
  int _points = 0;
  int _silent = 0;

  /// A second went by. Answers come every second, unless they are stuck behind the picture.
  bool tick() {
    if (_last.isEmpty) return false;
    if (++_silent > 3) _points += 2;
    return _points >= 8;
  }

  /// An answer came. True once it is certain.
  bool add(int delay) {
    if (delay <= 0) return false;
    _silent = 0;
    _last.add(delay);
    if (_last.length > 30) _last.removeAt(0);
    final slow = delay >= _hopeless || delay - _last.reduce(min) >= _late;
    // Four in a row, or most of them for a while.
    _points = max(0, _points + (delay >= 1500 ? 4 : slow ? 2 : -1));
    return _points >= 8;
  }

  void reset() {
    _last.clear();
    _points = _silent = 0;
  }
}
