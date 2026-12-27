import 'package:flutter/material.dart';

/// The device that a link names, as it is shown to the user.
String deviceOfLink(String id) {
  final name = id
      .split('?')
      .first
      .replaceAll(
          RegExp(r'[\u0000-\u001f\u007f\u200b-\u200f\u202a-\u202e\u2066-\u2069]'),
          '')
      .trim();
  return name.length > 60 ? '${name.substring(0, 60)}…' : name;
}

/// Android opens a link of a web page or of another app without a question. The other device could then
/// get the clipboard before the user knows what happens, so the user is asked first.
Future<bool> askAboutLink(BuildContext context, String id,
    {required String question,
    required String yes,
    required String no}) async {
  final answer = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: Text(deviceOfLink(id)),
      content: Text(question),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(false), child: Text(no)),
        TextButton(
            onPressed: () => Navigator.of(context).pop(true), child: Text(yes)),
      ],
    ),
  );
  return answer == true;
}
