import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/floating_notice.dart';
import 'package:flutter_hbb/models/platform_model.dart';

const _eventKeyUpdateMe = 'update-me';
const _eventKeyDownloadNewVersion = 'download-new-version';

bool _desktopUpdateRunning = false;

Future<void> _handleUpdateMe(
    String releasePageUrl, Map<String, dynamic> evt) async {
  platformFFI.unregisterEventHandler(_eventKeyUpdateMe, _eventKeyUpdateMe);
  if (evt.containsKey('error')) {
    _desktopUpdateRunning = false;
    floatingNotices.endUpdate(error: evt['error'].toString());
  }
}

/// Verifies, downloads, and starts installing a signed desktop update while showing progress
/// inside the compact ByteNotes-style mini popup instead of modal dialogs.
Future<void> handleUpdate(String releasePageUrl) async {
  if (_desktopUpdateRunning) return;
  _desktopUpdateRunning = true;
  floatingNotices.beginUpdate(releasePageUrl);

  String? downloadId;
  try {
    var downloadUrl =
        await bind.mainGetCommon(key: 'verified-download-url-$releasePageUrl');
    if (downloadUrl.startsWith('error:')) {
      // It was replaced by a newer one since it was found.
      final now = await replacedUpdate(releasePageUrl);
      if (now != null) {
        downloadUrl =
            await bind.mainGetCommon(key: 'verified-download-url-$now');
      }
    }
    if (downloadUrl.isEmpty || downloadUrl.startsWith('error:')) {
      final err = downloadUrl.startsWith('error:')
          ? downloadUrl.replaceFirst('error:', '').trim()
          : translate('app-update-failed-tip');
      _desktopUpdateRunning = false;
      floatingNotices.endUpdate(error: err);
      return;
    }

    final started = Completer<String>();
    platformFFI.registerEventHandler(
      _eventKeyDownloadNewVersion,
      _eventKeyDownloadNewVersion,
      (evt) async {
        if (started.isCompleted) return;
        if (evt.containsKey('id')) {
          started.complete(evt['id'] as String);
        } else if (evt.containsKey('error')) {
          started.completeError(evt['error'].toString());
        } else {
          started.completeError(translate('app-update-failed-tip'));
        }
      },
      replace: true,
    );

    try {
      await bind.mainSetCommon(key: 'download-new-version', value: downloadUrl);
      downloadId = await started.future.timeout(const Duration(seconds: 60));
    } finally {
      platformFFI.unregisterEventHandler(
        _eventKeyDownloadNewVersion,
        _eventKeyDownloadNewVersion,
      );
    }

    var failedCount = 0;
    final activeId = downloadId;
    while (true) {
      await Future.delayed(const Duration(milliseconds: 300));
      final raw = bind.mainGetCommonSync(key: 'download-data-$activeId');
      if (raw.startsWith('error:')) {
        throw raw.substring('error:'.length).trim();
      }
      int? totalSize;
      var downloadedSize = 0;
      var finished = false;
      try {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        if (data['error'] != null) {
          throw data['error'].toString();
        }
        if (data['total_size'] is int) {
          totalSize = data['total_size'] as int;
        }
        if (data['downloaded_size'] is int) {
          downloadedSize = data['downloaded_size'] as int;
        }
        finished = data['finished'] == true;
        failedCount = 0;
      } catch (e) {
        if (e is String) rethrow;
        failedCount += 1;
        if (failedCount > 3) rethrow;
        continue;
      }

      if (totalSize != null && totalSize > 0) {
        floatingNotices.setUpdateProgress(downloadedSize / totalSize);
      }

      if (finished) {
        await bind.mainSetCommon(key: 'remove-downloader', value: activeId);
        downloadId = null;
        if (totalSize == 0) {
          throw translate('app-update-failed-tip');
        }
        floatingNotices.setUpdateProgress(1.0);
        break;
      }
    }

    platformFFI.registerEventHandler(
      _eventKeyUpdateMe,
      _eventKeyUpdateMe,
      (evt) => _handleUpdateMe(releasePageUrl, evt),
      replace: true,
    );
    await bind.mainSetCommon(key: 'update-me', value: downloadUrl);
  } catch (error) {
    debugPrint('Desktop update error: $error');
    if (downloadId != null && downloadId.isNotEmpty) {
      bind.mainSetCommon(key: 'remove-downloader', value: downloadId);
    }
    platformFFI.unregisterEventHandler(_eventKeyUpdateMe, _eventKeyUpdateMe);
    _desktopUpdateRunning = false;
    floatingNotices.endUpdate(error: translate('app-update-failed-tip'));
  }
}

Future<T?> waitForUpdateVerification<T extends Object>(
  Future<T> verification,
  Future<void> dialogClosed,
) async {
  final dialogClosedMarker = Object();
  final result = await Future.any<Object>([
    verification.then<Object>((value) => value),
    dialogClosed.then<Object>((_) => dialogClosedMarker),
  ]);
  return identical(result, dialogClosedMarker) ? null : result as T;
}
