import 'package:flutter/material.dart';
import 'package:flutter_hbb/mobile/pages/settings_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:settings_ui/settings_ui.dart';

void main() {
  testWidgets(
      'MobileSettingsList uses 12dp horizontal margins on both phone and tablet without 810dp cap',
      (tester) async {
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    for (final width in [390.0, 1200.0]) {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = Size(width, 700);
      final tileKey = UniqueKey();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MobileSettingsList(
            themeData: const SettingsThemeData(
              settingsListBackground: Colors.transparent,
              settingsSectionBackground: Colors.black26,
            ),
            sections: [
              SettingsSection(
                margin: const EdgeInsetsDirectional.fromSTEB(
                  kMobileTabSideMargin,
                  10,
                  kMobileTabSideMargin,
                  14,
                ),
                title: const Text('Settings'),
                tiles: [
                  SettingsTile(
                    key: tileKey,
                    title: const Text('Option'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'width=$width');
      final rect = tester.getRect(find.byKey(tileKey));
      expect(rect.left, closeTo(12.0, 0.5), reason: 'left margin at width=$width');
      expect(width - rect.right, closeTo(12.0, 0.5),
          reason: 'right margin at width=$width');
    }
  });
}
