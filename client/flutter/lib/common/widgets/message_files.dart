// The files of messages: choosing them, and saving one that came.

import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../mobile/widgets/session_files.dart'
    show duringDocumentPicker, safeFileName;
import '../../models/message_model.dart';
import '../../models/platform_model.dart';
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

const _optionSaved = 'message-files-saved';

/// Which files were saved, and where they are. That outlives the app, so nothing is saved twice.
class SavedFiles {
  static const _most = 500;
  final Map<String, String> _all;

  SavedFiles(String text) : _all = _read(text);

  static Map<String, String> _read(String text) {
    try {
      return Map<String, String>.from(jsonDecode(text));
    } catch (_) {
      return {};
    }
  }

  /// The number alone could come again for another message.
  static String _key(DeviceMessage m) =>
      '${m.id} ${m.at.millisecondsSinceEpoch} ${m.file?.size}';

  String? operator [](DeviceMessage m) => _all[_key(m)];

  void add(DeviceMessage m, String place) {
    _all
      ..remove(_key(m))
      ..[_key(m)] = place;
    while (_all.length > _most) {
      _all.remove(_all.keys.first);
    }
  }

  @override
  String toString() => jsonEncode(_all);
}

/// The messages whose file is being saved. A second tap meanwhile does nothing.
final _saving = <int>{};

/// Straight into the downloads, once. Windows also shows it there, and nothing is started. Returns what to
/// tell the user, if anything.
Future<String?> openMessageFile(DeviceMessage m, {SaveTo? save}) async {
  save ??= (dir) => messageModel.saveFile(m.id, dir);
  if (!_saving.add(m.id)) return null;
  String? tell;
  try {
    var place = SavedFiles(bind.mainGetLocalOption(key: _optionSaved))[m];
    final there = place != null &&
        (isAndroid
            ? await gFFI.invokeMethod('is_in_downloads', place)
            : await File(place).exists());
    if (there) {
      if (!isWindows) tell = translate('file-already-saved');
    } else {
      final r = isAndroid ? await _saveOnAndroid(save) : await _save(save);
      place = r.path;
      if (place == null) return r.error;
      // Read again: another file may have been saved meanwhile.
      final saved = SavedFiles(bind.mainGetLocalOption(key: _optionSaved))
        ..add(m, place);
      await bind.mainSetLocalOption(key: _optionSaved, value: '$saved');
      tell = translate('file-saved');
    }
    if (isWindows) await Process.start('explorer.exe', ['/select,', place]);
    return tell;
  } catch (e) {
    return '$e';
  } finally {
    _saving.remove(m.id);
  }
}

/// Where it is now, or what to tell the user instead.
typedef _Place = ({String? path, String? error});
typedef SaveTo = Future<_Place> Function(String dir);

Future<_Place> _save(SaveTo save) async {
  final dir = (await getDownloadsDirectory())?.path;
  if (dir == null) return (path: null, error: translate('file-not-taken'));
  return save(dir);
}

Future<_Place> _saveOnAndroid(SaveTo save) async {
  final dir = await _room();
  try {
    final r = await save(dir.path);
    if (r.path == null) return r;
    final place = await gFFI.invokeMethodWithResult<String>(
        'save_to_downloads', r.path);
    if (place != null) return (path: place, error: null);
    // An old Android lets the user choose the place, and does not say which one it was.
    final done = await duringDocumentPicker(
        [gFFI],
        () => gFFI.invokeMethodWithResult<Map<dynamic, dynamic>>(
                AndroidChannel.kExportFiles, {
              'paths': [r.path]
            }));
    return (
      path: null,
      error: done == null
          ? null
          : translate(
              done['failed'] == 0 ? 'rdp-files-saved-here' : 'file-not-taken')
    );
  } finally {
    await dir.delete(recursive: true);
  }
}
