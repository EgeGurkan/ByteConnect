import 'package:flutter_hbb/desktop/pages/desktop_setting_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('isSettingsSideMarginTap matches left and right empty gutters only', () {
    // Wide window: 1000 px area -> 700 px card container centered ->
    // cardLeft = (1000 - 700)/2 + 20 = 170, cardRight = 830, scrollbar guard = 984.
    expect(isSettingsSideMarginTap(0, 1000), isTrue);
    expect(isSettingsSideMarginTap(80, 1000), isTrue);
    expect(isSettingsSideMarginTap(169.5, 1000), isTrue);
    // Inside centered card column must never close settings.
    expect(isSettingsSideMarginTap(170, 1000), isFalse);
    expect(isSettingsSideMarginTap(500, 1000), isFalse);
    expect(isSettingsSideMarginTap(830, 1000), isFalse);
    // Right empty gutter closes settings, except the scrollbar strip on far right.
    expect(isSettingsSideMarginTap(830.5, 1000), isTrue);
    expect(isSettingsSideMarginTap(920, 1000), isTrue);
    expect(isSettingsSideMarginTap(983.5, 1000), isTrue);
    expect(isSettingsSideMarginTap(984, 1000), isFalse);
    expect(isSettingsSideMarginTap(995, 1000), isFalse);

    // Narrow window: 650 px area -> cardLeft = 20, cardRight = 630, rightLimit = 634.
    expect(isSettingsSideMarginTap(10, 650), isTrue);
    expect(isSettingsSideMarginTap(20, 650), isFalse);
    expect(isSettingsSideMarginTap(325, 650), isFalse);
    expect(isSettingsSideMarginTap(630, 650), isFalse);
    expect(isSettingsSideMarginTap(632, 650), isTrue);
    expect(isSettingsSideMarginTap(640, 650), isFalse);

    // Zero/invalid width never triggers.
    expect(isSettingsSideMarginTap(10, 0), isFalse);
  });
}
