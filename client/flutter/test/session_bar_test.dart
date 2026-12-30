import 'package:flutter/material.dart';
import 'package:flutter_hbb/mobile/pages/remote_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // As many as a session with a phone has, as wide as the page makes them.
  Widget button(double screen, IconData icon) => IconButton(
      padding: EdgeInsets.zero,
      constraints: BoxConstraints(
          minWidth: (screen / 10).clamp(32.0, kMinInteractiveDimension),
          minHeight: kMinInteractiveDimension),
      icon: Icon(icon),
      onPressed: () {});

  for (final (what, size) in const [
    ('a phone', Size(393, 852)),
    ('a phone on its side', Size(852, 393)),
    ('a narrow phone', Size(320, 640)),
    ('a tablet', Size(800, 1280)),
    ('a tablet on its side', Size(1280, 800)),
  ]) {
    testWidgets('$what has the way to the menu beside the hiding button',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              // Without a height of its own, as in the app.
              bottomNavigationBar: Material(
                  child: SessionBarRow(buttons: [
        for (var i = 0; i < 8; i++)
          button(size.width, i == 0 ? Icons.clear : Icons.tv)
      ], end: [
        button(size.width, Icons.cast_connected_rounded),
        button(size.width, Icons.expand_more)
      ])))));
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(SessionBarRow)).height, lessThan(60));
      Rect of(IconData icon) => tester.getRect(find.ancestor(
          of: find.byIcon(icon), matching: find.byType(IconButton)));
      final menu = of(Icons.cast_connected_rounded), hide = of(Icons.expand_more);
      expect((hide.left - menu.right).abs(), lessThan(1));
      // Both at the right edge, the others at the left one.
      expect(size.width - hide.right, lessThan(20));
      expect(of(Icons.clear).left, lessThan(20));
    });
  }
}
