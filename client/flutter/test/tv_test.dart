import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/utils/tv.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the remote gets out of a text field, and a frame shows where it is',
      (tester) async {
    useRemoteKeys();
    var pressed = 0;
    final text = TextEditingController(text: 'ab');
    await tester.pumpWidget(MaterialApp(
        home: RemoteFrame(
            child: Scaffold(
                body: Column(children: [
      TextField(controller: text, autofocus: true),
      ElevatedButton(onPressed: () => pressed++, child: const Text('OK')),
    ])))));
    await tester.pump();
    text.selection = const TextSelection.collapsed(offset: 2);
    await tester.pump();
    // Inside the text the arrows still move the cursor.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(text.selection.extentOffset, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(pressed, 1);
    final frame = tester.getRect(find.descendant(
        of: find.byType(Positioned), matching: find.byType(DecoratedBox)));
    expect(frame.contains(tester.getCenter(find.text('OK'))), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(tester.state<EditableTextState>(find.byType(EditableText)).widget.focusNode.hasFocus, isTrue);
    // A text that can be marked is passed over.
    pressed = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Column(children: [
      const SelectionArea(child: Text('Close the connection?')),
      ElevatedButton(onPressed: () => pressed++, child: const Text('Yes')),
    ]))));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(pressed, 1);
    await tester.pumpWidget(const SizedBox());
  });
}
