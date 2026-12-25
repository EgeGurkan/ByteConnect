import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/widgets/caret_drag.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const secret = 'abcdefgh12345678';

  Future<TextEditingController> box(WidgetTester tester,
      {bool hidden = true, int? lines = 1}) async {
    final text = TextEditingController(text: secret);
    await tester.pumpWidget(MaterialApp(
        builder: (_, child) => CaretDrag(child: child!),
        home: Scaffold(
            body: Center(
                child: TextField(
                    controller: text,
                    obscureText: hidden,
                    maxLines: lines,
                    decoration:
                        const InputDecoration(labelText: 'Password'))))));
    return text;
  }

  RenderEditable editable(WidgetTester tester) =>
      tester.state<EditableTextState>(find.byType(EditableText)).renderEditable;

  Offset at(WidgetTester tester, int offset) {
    final e = editable(tester);
    return e.localToGlobal(
        e.getLocalRectForCaret(TextPosition(offset: offset)).center);
  }

  for (final hidden in [true, false]) {
    testWidgets('a resting finger moves the cursor, hidden: $hidden',
        (tester) async {
      final text = await box(tester, hidden: hidden);
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      final finger = await tester.startGesture(at(tester, 12));
      await tester.pump(const Duration(milliseconds: 400));
      expect(text.selection, const TextSelection.collapsed(offset: 12));
      for (final n in [9, 5, 3]) {
        await finger.moveTo(at(tester, n));
        await tester.pump(const Duration(milliseconds: 50));
        expect(text.selection, TextSelection.collapsed(offset: n));
      }
      await finger.up();
      await tester.pumpAndSettle();
      expect(text.selection, const TextSelection.collapsed(offset: 3));
      await tester.pump(const Duration(seconds: 6));
    },
        variant: const TargetPlatformVariant(
            {TargetPlatform.android, TargetPlatform.windows}));
  }

  testWidgets('the frame of the box counts too, and a tap stays a tap',
      (tester) async {
    final text = await box(tester);
    await tester.tapAt(at(tester, 7));
    await tester.pumpAndSettle();
    expect(text.selection, const TextSelection.collapsed(offset: 7));
    final finger =
        await tester.startGesture(at(tester, 4) + const Offset(0, 16));
    await tester.pump(const Duration(milliseconds: 400));
    expect(text.selection, const TextSelection.collapsed(offset: 4));
    await finger.up();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 6));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a quick second tap sets the cursor and selects nothing',
      (tester) async {
    final text = await box(tester);
    await tester.tapAt(at(tester, 12));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(at(tester, 6));
    await tester.pumpAndSettle();
    expect(text.selection, const TextSelection.collapsed(offset: 6));
    await tester.pump(const Duration(seconds: 6));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('beside the text it is the same, but a button there is a button',
      (tester) async {
    final text = TextEditingController(text: secret);
    var eye = 0;
    await tester.pumpWidget(MaterialApp(
        builder: (_, child) => CaretDrag(child: child!),
        home: Scaffold(
            body: Center(
                child: TextField(
                    controller: text,
                    obscureText: true,
                    decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.lock),
                        suffixIcon: IconButton(
                            icon: const Icon(Icons.visibility),
                            onPressed: () => eye++)))))));
    final lock = tester.getCenter(find.byIcon(Icons.lock));
    await tester.tapAt(lock);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(lock);
    await tester.pumpAndSettle();
    expect(text.selection.isCollapsed, true);
    // Whoever selected everything still has it after a look at the password.
    tester
        .state<EditableTextState>(find.byType(EditableText))
        .selectAll(SelectionChangedCause.toolbar);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.visibility));
    await tester.pumpAndSettle();
    expect((eye, text.selection.textInside(text.text)), (1, secret));
    await tester.pump(const Duration(seconds: 6));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a tap goes through the handles of a selection', (tester) async {
    final text = await box(tester);
    await tester.tapAt(at(tester, 9));
    await tester.pumpAndSettle();
    final state = tester.state<EditableTextState>(find.byType(EditableText));
    for (final n in [1, 8, 15]) {
      state.selectAll(SelectionChangedCause.toolbar);
      await tester.pumpAndSettle();
      expect(text.selection.isCollapsed, false);
      await tester.pump(const Duration(seconds: 1));
      // The lower edge of the letters, where the handles reach up to.
      await tester.tapAt(at(tester, n) + const Offset(0, 9));
      await tester.pumpAndSettle();
      expect(text.selection, TextSelection.collapsed(offset: n));
    }
    await tester.pump(const Duration(seconds: 6));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a name of several words still gives up one of them',
      (tester) async {
    final text = await box(tester, hidden: false);
    text.text = 'Salon Bilgisayar';
    await tester.pump();
    await tester.tapAt(at(tester, 9));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(at(tester, 9));
    await tester.pumpAndSettle();
    expect(text.selection.textInside(text.text), 'Bilgisayar');
    await tester.pump(const Duration(seconds: 6));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  Future<void> click(WidgetTester tester, int offset, {int? to}) async {
    final mouse = await tester.startGesture(at(tester, offset),
        kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 60));
    if (to != null) {
      await mouse.moveTo(at(tester, to));
      await tester.pump(const Duration(milliseconds: 60));
    }
    await mouse.up();
    await tester.pump(const Duration(milliseconds: 60));
  }

  testWidgets('every click sets the cursor in a hidden password',
      (tester) async {
    final text = await box(tester);
    for (final n in [4, 9, 2, 12, 7]) {
      await click(tester, n);
      expect(text.selection, TextSelection.collapsed(offset: n));
    }
    // All selected, whatever did that: one click is enough.
    tester
        .state<EditableTextState>(find.byType(EditableText))
        .selectAll(SelectionChangedCause.keyboard);
    await tester.pump(const Duration(milliseconds: 60));
    await click(tester, 5);
    expect(text.selection, const TextSelection.collapsed(offset: 5));
    await tester.pump(const Duration(seconds: 1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('dragging the mouse and Shift still select', (tester) async {
    final text = await box(tester);
    await click(tester, 2, to: 6);
    expect(text.selection.textInside(text.text), 'cdef');
    await tester.pump(const Duration(seconds: 1));
    await click(tester, 3);
    await tester.pump(const Duration(seconds: 1));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await click(tester, 8);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(text.selection.textInside(text.text), 'defgh');
    await tester.pump(const Duration(seconds: 1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('a double click picks out a word that everybody can read',
      (tester) async {
    final text = await box(tester, hidden: false);
    await click(tester, 9);
    await click(tester, 9);
    expect(text.selection.textInside(text.text), secret);
    await tester.pump(const Duration(seconds: 1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('longer texts still select words', (tester) async {
    final text = await box(tester, hidden: false, lines: 3);
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    await tester.longPressAt(at(tester, 5));
    await tester.pumpAndSettle();
    expect(text.selection.textInside(text.text), secret);
    await tester.pump(const Duration(seconds: 6));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
