// How large a screen or a window is before it is shared, and how many pictures it shows in a second.

import 'dart:ffi' as ffi;
import 'dart:math';
import 'dart:ui';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show DesktopCapturerSource, SourceType;
import 'package:win32/win32.dart' as win;

import '../../common.dart';

double _fastest = 0;

/// Some phones show this app with 60 pictures in a second and others with 120, on the same screen.
Future<void> askFastestRate() async {
  if (!isAndroid) return;
  try {
    _fastest = await gFFI.invokeMethodWithResult<double>('screen_rate') ?? 0;
  } catch (e) {
    debugPrint('the rate of the screen: $e');
  }
}

/// Null when it cannot be told, and 0 for a rate that cannot be told.
(Size?, double) sizeOfSource(DesktopCapturerSource? s) {
  if (!isWindows) {
    final d = PlatformDispatcher.instance.displays.firstOrNull;
    return d == null ? (null, 0) : (d.size, max(d.refreshRate, _fastest));
  }
  final all = _windowsScreens();
  final fastest = all.values.fold(0.0, (m, d) => d.$2 > m ? d.$2 : m);
  if (s == null) return (null, fastest);
  final id = int.tryParse(s.id) ?? -1;
  // WebRTC numbers the screens like Windows does, and names a window by its handle.
  if (s.type == SourceType.Screen) return all[id] ?? (null, fastest);
  final r = calloc<win.RECT>();
  try {
    if (win.IsIconic(id) != 0 || win.GetWindowRect(id, r) == 0) {
      return (null, fastest);
    }
    final w = r.ref.right - r.ref.left, h = r.ref.bottom - r.ref.top;
    return (w > 0 && h > 0 ? Size(w.toDouble(), h.toDouble()) : null, fastest);
  } finally {
    calloc.free(r);
  }
}

Map<int, (Size?, double)> _windowsScreens() {
  final all = <int, (Size?, double)>{};
  final device = calloc<win.DISPLAY_DEVICE>();
  final mode = calloc<win.DEVMODE>();
  try {
    for (var i = 0; i < 32; i++) {
      device.ref.cb = ffi.sizeOf<win.DISPLAY_DEVICE>();
      if (win.EnumDisplayDevices(ffi.nullptr, i, device, 0) == 0) break;
      const attached = 1;
      if (device.ref.StateFlags & attached == 0) continue;
      mode.ref.dmSize = ffi.sizeOf<win.DEVMODE>();
      final name = device.ref.DeviceName.toNativeUtf16();
      const now = 0xffffffff;
      if (win.EnumDisplaySettings(name, now, mode) != 0) {
        all[i] = (
          Size(mode.ref.dmPelsWidth.toDouble(), mode.ref.dmPelsHeight.toDouble()),
          mode.ref.dmDisplayFrequency.toDouble()
        );
      }
      calloc.free(name);
    }
  } finally {
    calloc.free(device);
    calloc.free(mode);
  }
  return all;
}