// Files out of a running session on a phone or tablet, where nothing can be dragged into the picture:
// choose them and they go, or open the whole file page. Both run beside the session on a connection of
// their own, so a big file does not hold up the mouse.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';

import '../../common.dart';
import '../../common/widgets/glass.dart';
import '../../consts.dart';
import '../../models/file_model.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../utils/android_documents.dart';
import '../pages/file_manager_page.dart';

/// Android may take the network away while its own file window is open.
Future<T> duringDocumentPicker<T>(
    List<FFI> sessions, Future<T> Function() action) async {
  for (final s in sessions) {
    s.ffiModel.beginAndroidDocumentPicker();
  }
  try {
    return await action();
  } finally {
    for (final s in sessions) {
      s.ffiModel.endAndroidDocumentPicker();
    }
  }
}

FFI? _beside;
bool _busy = false;

FFI _files() => _beside ??= FFI(const Uuid().v4obj(), beside: baseFFI);

/// Both use the same connection, one after the other.
bool _take() {
  if (_busy) showToast(translate('files-on-the-way'));
  return _busy ? false : _busy = true;
}

/// The files of the other device, on top of the session. Closing the page leads back to it.
Future<void> openSessionFiles(String id) async {
  final context = globalKey.currentContext;
  if (context == null || !_take()) return;
  final files = _files();
  final token = bind.sessionGetConnToken(sessionId: gFFI.sessionId);
  sessionOnTop = (
    sessionId: files.sessionId,
    leave: () => Navigator.of(globalKey.currentContext!).pop()
  );
  // The session keeps the keyboard of the system away.
  await gFFI.invokeMethod('enable_soft_keyboard', true);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
      overlays: SystemUiOverlay.values);
  try {
    await Navigator.of(globalKey.currentContext!).push(MaterialPageRoute(
        builder: (_) =>
            FileManagerPage(id: id, session: files, connToken: token)));
  } finally {
    sessionOnTop = null;
    _busy = false;
  }
  if (gFFI.closed) return;
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  await gFFI.invokeMethod('enable_soft_keyboard', false);
}

/// One that the user chose. The system hands out a document, the core needs a file.
class _Picked {
  final String uri;
  final String name;
  _Picked(Map<dynamic, dynamic> j)
      : uri = j['uri'] as String? ?? '',
        name = safeFileName(j['name'] as String? ?? '');
}

/// A name that every system takes.
String safeFileName(String name) {
  final last = name.replaceAll('\\', '/').split('/').last;
  final clean = last
      .replaceAll(RegExp(r'[<>:"|?*\x00-\x1f]'), '_')
      .replaceAll(RegExp(r'[. ]+$'), '');
  return clean.isEmpty ? 'dosya' : clean;
}

/// Where the copies of the chosen files lie until they are sent.
const _copies = '/.outgoing/';

/// What to call a file in a question. The place of a copy means nothing to anybody.
String shownPath(String path) =>
    path.contains(_copies) ? path.split('/').last : path;

/// How far a number of files has come, from 0 to 1, and whether nothing more will happen.
(double, bool) progressOf(List<JobProgress> jobs) {
  var all = 0.0, done = 0.0;
  for (final j in jobs) {
    final size = j.totalSize > 0 ? j.totalSize.toDouble() : 1.0;
    all += size;
    done += _ended(j) ? size : j.finishedSize.clamp(0, size).toDouble();
  }
  return (all == 0 ? 0 : done / all, jobs.every(_ended));
}

bool _ended(JobProgress j) =>
    j.state == JobState.done || j.state == JobState.error;

/// Lets the user choose files and sends them to the downloads of the other device.
Future<void> sendFilesFromSession(String id) async {
  if (!_take()) return;
  final card = _SendCard();
  Directory? copies;
  FFI? files;
  try {
    final token = bind.sessionGetConnToken(sessionId: gFFI.sessionId);
    final list = await duringDocumentPicker(
        [gFFI],
        () => gFFI.invokeMethodWithResult<List<dynamic>>(
            AndroidChannel.kPickImportFiles));
    final picked = [
      for (final f in list ?? const [])
        if (f is Map) _Picked(f)
    ].where((f) => f.uri.isNotEmpty).toList();
    if (picked.isEmpty || gFFI.closed) return;

    card.show(picked.length == 1
        ? picked.first.name
        : '${picked.length} ${translate('files')}');
    copies = Directory(
        '${await AndroidDocuments.workspace()}${_copies.substring(0, _copies.length - 1)}');
    if (await copies.exists()) await copies.delete(recursive: true);
    final entries = SelectedItems(isLocal: true);
    for (var i = 0; i < picked.length; i++) {
      if (card.cancelled) return;
      // Two files of the same name stay apart.
      final dir = await Directory('${copies.path}/$i').create(recursive: true);
      final file = File('${dir.path}/${picked[i].name}');
      if (!await gFFI.invokeMethod(AndroidChannel.kImportFile,
          {'uri': picked[i].uri, 'path': file.path, 'overwrite': true})) {
        throw picked[i].name;
      }
      entries.add(Entry()
        ..entryType = 4
        ..name = picked[i].name
        ..path = file.path
        ..size = await file.length());
    }

    final ffi = files = _files();
    ffi.fileModel.jobController.jobTable.clear();
    sessionOnTop = (
      sessionId: ffi.sessionId,
      leave: () => card.cancelled = true
    );
    ffi.start(id, isFileTransfer: true, connToken: token);
    final there = ffi.fileModel.remoteController;
    if (!await _until(card, const Duration(seconds: 25),
        () => ffi.ffiModel.pi.isSet.isTrue && there.homePath.isNotEmpty)) {
      if (card.cancelled) return;
      throw translate('err-no-answer');
    }
    final windows = ffi.ffiModel.pi.platform == kPeerPlatformWindows;
    // Windows knows itself where its downloads are.
    final target = FileDirectory()..path = windows ? '~downloads' : there.homePath;
    await ffi.fileModel.localController.sendFiles(
        entries, DirectoryData(target, there.options.value..isWindows = windows));

    final jobs = ffi.fileModel.jobController.jobTable;
    var last = -1.0, still = 0;
    while (true) {
      final (part, ended) = progressOf(jobs);
      if (ended) break;
      card.progress.value = part;
      still = part == last ? still + 1 : 0;
      last = part;
      // Somebody may still have to say whether a file is to be replaced.
      if (still > 400 || ffi.closed) throw translate('err-lost');
      if (card.cancelled) {
        for (final j in jobs.toList()) {
          await ffi.fileModel.jobController.cancelJob(j.id);
        }
        return;
      }
      await Future.delayed(const Duration(milliseconds: 250));
    }
    // The user kept the files that were there.
    if (jobs.every((j) => ['skipped', 'cancel'].contains(j.err))) return;
    final failed = jobs.where((j) => j.state == JobState.error).toList();
    if (failed.isNotEmpty) throw failed.first.err;
    card.done(translate(windows ? 'files-sent' : 'files-sent-phone'));
  } catch (e) {
    debugPrint('send files: $e');
    card.done('${translate('files-not-sent')}: $e', failed: true);
  } finally {
    sessionOnTop = null;
    card.finish();
    if (files != null) {
      await files.fileModel.close();
      await files.close();
      files.fileModel.jobController.clear();
    }
    try {
      await copies?.delete(recursive: true);
    } catch (_) {}
    _busy = false;
  }
}

Future<bool> _until(
    _SendCard card, Duration limit, bool Function() there) async {
  final end = DateTime.now().add(limit);
  while (!there()) {
    if (card.cancelled || DateTime.now().isAfter(end)) return false;
    await Future.delayed(const Duration(milliseconds: 150));
  }
  return true;
}

/// Says at the top of the session what is on its way.
class _SendCard {
  final title = ''.obs;
  final progress = Rxn<double>();
  final result = Rxn<bool>();
  bool cancelled = false;
  OverlayEntry? _entry;

  void show(String text) {
    title.value = text;
    final overlay = globalKey.currentState?.overlay;
    if (overlay == null || _entry != null) return;
    _entry = OverlayEntry(builder: _build);
    overlay.insert(_entry!);
  }

  void done(String text, {bool failed = false}) {
    title.value = text;
    result.value = !failed;
  }

  /// The result stays for a moment.
  void finish() {
    final entry = _entry;
    _entry = null;
    if (entry == null) return;
    Timer(Duration(seconds: result.value == null ? 0 : 5), entry.remove);
  }

  Widget _build(BuildContext context) {
    final g = Glass.of(context);
    return Positioned(
      top: MediaQuery.of(context).viewPadding.top + 12,
      left: 16,
      right: 16,
      child: Align(
        alignment: Alignment.topCenter,
        child: Material(
          color: Colors.transparent,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 420),
            padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
            decoration: BoxDecoration(
                color: g.solid,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: g.hairline)),
            child: Obx(() => Row(children: [
                  Icon(
                      switch (result.value) {
                        null => Icons.upload_file_rounded,
                        true => Icons.check_circle_rounded,
                        false => Icons.error_rounded,
                      },
                      size: 20,
                      color: switch (result.value) {
                        null => g.accent,
                        true => Glass.online,
                        false => Glass.error,
                      }),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text(
                            result.value == null && progress.value != null
                                ? '${title.value}  %${(progress.value! * 100).floor()}'
                                : title.value,
                            maxLines: result.value == null ? 1 : 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 13.5, color: g.text)),
                        if (result.value == null)
                          Padding(
                              padding: const EdgeInsets.only(top: 7),
                              child: LinearProgressIndicator(
                                  value: progress.value, minHeight: 3)),
                      ])),
                  if (result.value == null)
                    GlassIconButton(
                        icon: Icons.close_rounded,
                        tooltip: translate('Cancel'),
                        onPressed: () => cancelled = true)
                  else
                    const SizedBox(width: 8, height: 34),
                ])),
          ),
        ),
      ),
    );
  }
}
