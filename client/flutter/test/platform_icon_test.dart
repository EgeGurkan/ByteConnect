import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('getPlatformImage shows fallback device icon when empty or unknown',
      (tester) async {
    for (final raw in ['', '   ', 'unknown', 'FreeBSD']) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: getPlatformImage(raw, size: 28)),
      ));
      final icon = tester.widget<Icon>(find.byType(Icon));
      expect(icon.icon, Icons.devices_rounded, reason: 'platform="$raw"');
      expect(icon.size, 28, reason: 'platform="$raw"');
      expect(find.byType(SvgPicture), findsNothing, reason: 'platform="$raw"');
    }
  });

  testWidgets('getPlatformImage renders platform SVGs for known OS values',
      (tester) async {
    for (final raw in [
      kPeerPlatformWindows,
      'windows',
      kPeerPlatformAndroid,
      'android',
      kPeerPlatformLinux,
      'Ubuntu Linux',
      kPeerPlatformMacOS,
      'macOS',
    ]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: getPlatformImage(raw, size: 30)),
      ));
      expect(find.byType(SvgPicture), findsOneWidget, reason: 'platform="$raw"');
      expect(find.byType(Icon), findsNothing, reason: 'platform="$raw"');
    }
  });
}
