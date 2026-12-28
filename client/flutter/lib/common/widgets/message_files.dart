// The files of messages: choosing them, and saving one that came.

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../mobile/widgets/session_files.dart'
    show duringDocumentPicker, safeFileName;
import '../../models/message_model.dart';
import '../../utils/android_documents.dart';

typedef SendFile = Future<String?> Function(String path);

/// Returns the first error message, or null. One that cannot be sent does not hold up the others.
Future<String?> sendAll(List<String> paths, SendFile send) async {
  String? error;
  for (final path in paths) {
    final e = await send(path);
    if (e != null && error == null) {
      error = paths.length == 1 ? e : '${path.split(RegExp(r'[/\\]')).last}: $e';
    }
  }
  return error;
}

Future<Directory> _room() async => Directory(
        '${await AndroidDocuments.workspace()}/.messages/${DateTime.now().microsecondsSinceEpoch}')
    .create(recursive: true);

/// Lets the user choose files and sends them.
Future<String?> pickAndSend(SendFile send) async {
  if (!isAndroid) {
    final r = await FilePicker.platform.pickFiles(allowMultiple: true);
    return sendAll([...?r?.paths.nonNulls], send);
  }
  final list = await duringDocumentPicker(
      [gFFI],
      () => gFFI.invokeMethodWithResult<List<dynamic>>(
          AndroidChannel.kPickImportFiles));
  if (list == null || list.isEmpty) return null;
  // The system hands out documents, and the core needs files.
  final dir = await _room();
  try {
    final paths = <String>[];
    for (final f in list) {
      if (f is! Map || f['uri'] is! String) continue;
      final at = await Directory('${dir.path}/${paths.length}').create();
      final path = '${at.path}/${safeFileName(f['name'] as String? ?? '')}';
      if (await gFFI.invokeMethod(AndroidChannel.kImportFile,
              {'uri': f['uri'], 'path': path, 'overwrite': true}) !=
          true) {
        throw f['name'] ?? '';
      }
      paths.add(path);
    }
    return await sendAll(paths, send);
  } finally {
    await dir.delete(recursive: true);
  }
}

/// Where the files are that were saved since the start.
final _saved = <int, String>{};

/// Straight into the downloads. Windows also shows it there, and nothing is started.
Future<void> openMessageFile(DeviceMessage m) async {
  try {
    if (isAndroid) return await _export(m);
    var path = _saved[m.id];
    if (path == null || !await File(path).exists()) {
      final dir = (await getDownloadsDirectory())?.path;
      if (dir == null) return showToast(translate('file-not-taken'));
      final r = await messageModel.saveFile(m.id, dir);
      path = r.path;
      if (path == null) return showToast(r.error ?? '');
      _saved[m.id] = path;
      showToast(translate('rdp-files-saved'));
    }
    if (isWindows) await Process.start('explorer.exe', ['/select,', path]);
  } catch (e) {
    showToast('$e');
  }
}

Future<void> _export(DeviceMessage m) async {
  final dir = await _room();
  try {
    final r = await messageModel.saveFile(m.id, dir.path);
    if (r.path == null) return showToast(r.error ?? '');
    if (await gFFI.invokeMethod('save_to_downloads', r.path) == true) {
      return showToast(translate('rdp-files-saved'));
    }
    // An old Android lets the user choose the place.
    final done = await duringDocumentPicker(
        [gFFI],
        () => gFFI.invokeMethodWithResult<Map<dynamic, dynamic>>(
                AndroidChannel.kExportFiles, {
              'paths': [r.path]
            }));
    if (done != null) {
      showToast(translate(
          done['failed'] == 0 ? 'rdp-files-saved-here' : 'file-not-taken'));
    }
  } finally {
    await dir.delete(recursive: true);
  }
}
