import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/utils/in_use.dart';
import 'package:get/get.dart';

/// Between 0 and 1 while the new version downloads, null while nothing happens.
final appUpdateProgress = Rxn<double>();

/// Android checks and installs the new version. That can take half a minute without a sign of it.
final appUpdateInstalling = false.obs;
Timer? _installLimit;

void _setInstalling(bool on) {
  _installLimit?.cancel();
  _installLimit = on
      ? Timer(const Duration(minutes: 2), () => _setInstalling(false))
      : null;
  appUpdateInstalling.value = on;
}

/// Android says that the installation failed or was refused. A finished one ends this app.
void onUpdateInstallEnded() => _setInstalling(false);

const _retryAfter = Duration(hours: 6);
const _retrySoon = Duration(seconds: 15);
const _maxQuickRetries = 3;
int _quickRetries = 0;
const _kPromptedVersion = 'update-prompted-version';
String _lastTried = '';
DateTime _lastTriedAt = DateTime(2000);
bool _updateRunning = false;
DateTime _lastInstallerLaunchAt = DateTime(2000);

/// Whether the update may start on its own: never during a session, never again after the user
/// has already been shown the install dialog for this version, and not right after a retry.
bool mayUpdateByItself({
  required bool enabled,
  required bool busy,
  required String url,
  required String lastTried,
  required Duration sinceLastTry,
  String promptedUrl = '',
}) =>
    enabled &&
    !busy &&
    url.isNotEmpty &&
    url != promptedUrl &&
    (url != lastTried || sinceLastTry >= _retryAfter);

/// Also while somebody works with the app: it would close under their hands.
bool _inSession() =>
    !stateGlobal.isInMainPage ||
    gFFI.serverModel.clients.isNotEmpty ||
    appInUse();

bool _inForeground() =>
    WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

String _promptedVersion() => bind.mainGetLocalOption(key: _kPromptedVersion);

Future<void> _markPrompted(String releaseUrl) async {
  _lastTried = releaseUrl;
  _lastTriedAt = DateTime.now();
  await bind.mainSetLocalOption(key: _kPromptedVersion, value: releaseUrl);
}

/// Verified APK already downloaded (e.g. while screen was locked or before a declined install),
/// ready to reuse without re-downloading.
String _readyUrl = '';
String _readyPath = '';

bool _isReady(String url) =>
    url.isNotEmpty &&
    _readyUrl == url &&
    _readyPath.isNotEmpty &&
    File(_readyPath).existsSync();

Timer? _afterSession;

/// The download ended during a session: installs once the session is over. In the background there is
/// nothing to wait for, coming back calls [continueAndroidUpdate].
void _installAfterSession() {
  _afterSession ??= Timer.periodic(const Duration(seconds: 3), (timer) {
    final url = _readyUrl;
    final over =
        !_inForeground() || !_isReady(url) || _promptedVersion() == url;
    if (!over && (_inSession() || _updateRunning)) return;
    timer.cancel();
    _afterSession = null;
    if (!over) continueAndroidUpdate();
  });
}

Future<void> _launchInstaller(String releaseUrl, String path) async {
  await _markPrompted(releaseUrl);
  _lastInstallerLaunchAt = DateTime.now();
  _setInstalling(true);
  try {
    if (await gFFI.invokeMethod('install_update', path) != true) {
      _setInstalling(false);
    }
  } catch (_) {
    _setInstalling(false);
    // Nothing was shown, so the next try may start on its own again.
    await bind.mainSetLocalOption(key: _kPromptedVersion, value: '');
    rethrow;
  }
}

void updateAndroidByItself(String releaseUrl) {
  if (_isReady(releaseUrl)) {
    if (_inForeground()) continueAndroidUpdate();
    return;
  }
  if (!mayUpdateByItself(
    enabled: mainGetBoolOptionSync(kOptionAllowAutoUpdate),
    busy: _inSession(),
    url: releaseUrl,
    lastTried: _lastTried,
    sinceLastTry: DateTime.now().difference(_lastTriedAt),
    promptedUrl: _promptedVersion(),
  )) return;
  updateAndroidApp(releaseUrl, asked: false);
}

/// The checked file, while the user is on the page of Android that allows this app to install it.
String _waiting = '';
String _waitingUrl = '';

/// Called when the app returns to the foreground (screen unlocked or returned from settings):
/// finishes any pending permission flow, installs a pre-downloaded APK right away (once per
/// version), or retries an update that has not yet prompted the user.
Future<void> continueAndroidUpdate() async {
  final waiting = _waiting;
  final waitingUrl = _waitingUrl;
  if (waiting.isNotEmpty) {
    _waiting = '';
    _waitingUrl = '';
    try {
      if (await gFFI.invokeMethod('can_install_update', false) == true) {
        await _launchInstaller(waitingUrl, waiting);
      }
    } catch (e) {
      debugPrint('update failed: $e');
      showToast(translate('app-update-failed-tip'));
    }
    return;
  }

  final url = stateGlobal.updateUrl.value;
  if (url.isEmpty ||
      _updateRunning ||
      appUpdateProgress.value != null ||
      appUpdateInstalling.value) {
    return;
  }
  // If we already opened the installer for this version (and the user declined it),
  // never re-trigger the install dialog automatically when returning to the app.
  if (_promptedVersion() == url) return;
  if (_isReady(url)) {
    try {
      await _installVerified(url, _readyPath, asked: false, inForeground: true);
    } catch (e) {
      debugPrint('update failed: $e');
    }
    return;
  }
  if (_inSession()) return;

  if (mainGetBoolOptionSync(kOptionAllowAutoUpdate)) {
    updateAndroidByItself(url);
  }
}

String _orThrow(String answer) =>
    answer.startsWith('error:') ? throw answer.substring(6) : answer;

Future<void> _installVerified(
  String releaseUrl,
  String path, {
  required bool asked,
  bool? inForeground,
}) async {
  const askedFor = 'update-permission-asked';
  final foreground = inForeground ?? _inForeground();
  // Always keep the verified path cached so declining and tapping Update again never re-downloads.
  _readyUrl = releaseUrl;
  _readyPath = path;
  if (!asked && (_inSession() || !foreground)) {
    if (foreground) _installAfterSession();
    return;
  }
  final ask = asked || bind.mainGetLocalOption(key: askedFor) != releaseUrl;
  if (await gFFI.invokeMethod('can_install_update', ask) != true) {
    if (ask) {
      _waiting = path;
      _waitingUrl = releaseUrl;
      showToast(translate('allow-app-update-tip'));
      await bind.mainSetLocalOption(key: askedFor, value: releaseUrl);
    }
    return;
  }
  // Debounce rapid double-taps while the Android installer sheet is launching.
  if (DateTime.now().difference(_lastInstallerLaunchAt) <
      const Duration(seconds: 2)) {
    return;
  }
  await _launchInstaller(releaseUrl, path);
}

/// Downloads the signed release if not already cached and SHA-256 verified on disk, then hands it
/// to the Android installer. Reuses the verified local APK if the user declined once and taps
/// Update again later.
/// [asked]: the user pressed the button, so questions and errors may appear.
Future<void> updateAndroidApp(String releaseUrl, {required bool asked}) async {
  if (_updateRunning ||
      appUpdateProgress.value != null ||
      appUpdateInstalling.value) {
    return;
  }
  _updateRunning = true;
  var downloadedOk = false;
  try {
    // Fast path: already verified for this release in this session and still on disk.
    if (_isReady(releaseUrl)) {
      await _installVerified(releaseUrl, _readyPath, asked: asked);
      return;
    }

    // On its own the app asks for the permission once per version. After a no, only the button stays.
    const askedFor = 'update-permission-asked';
    final ask = asked || bind.mainGetLocalOption(key: askedFor) != releaseUrl;
    if (!ask && await gFFI.invokeMethod('can_install_update', false) != true) {
      return;
    }
    _lastTried = releaseUrl;
    _lastTriedAt = DateTime.now();

    var answer =
        await bind.mainGetCommon(key: 'verified-download-url-$releaseUrl');
    if (answer.startsWith('error:')) {
      // It was replaced by a newer one since it was found.
      final now = await replacedUpdate(releaseUrl);
      if (now != null) {
        releaseUrl = _lastTried = now;
        answer = await bind.mainGetCommon(key: 'verified-download-url-$now');
      }
    }
    final url = _orThrow(answer);

    // Disk cache path (survives app restarts and declined installs): reuse if SHA-256 matches.
    final cached = await bind.mainGetCommon(key: 'downloaded-update-$url');
    if (!cached.startsWith('error:') &&
        cached.isNotEmpty &&
        File(cached).existsSync()) {
      downloadedOk = true;
      await _installVerified(releaseUrl, cached, asked: asked);
      return;
    }

    appUpdateProgress.value = 0;
    await _download(url);
    final path =
        _orThrow(await bind.mainGetCommon(key: 'downloaded-update-$url'));
    downloadedOk = true;
    appUpdateProgress.value = 1;
    await _installVerified(releaseUrl, path, asked: asked);
  } catch (e) {
    debugPrint('update failed: $e');
    // Do not wait 6 hours if a background download failed while the device was asleep/offline.
    if (!downloadedOk && _lastTried == releaseUrl) {
      _lastTried = '';
      // The network of a phone breaks off now and then. Not the next check in half an hour.
      if (!asked && _inForeground() && _quickRetries < _maxQuickRetries) {
        _quickRetries++;
        Timer(_retrySoon, () => updateAndroidByItself(releaseUrl));
      }
    }
    if (asked) showToast(translate('app-update-failed-tip'));
  } finally {
    appUpdateProgress.value = null;
    _updateRunning = false;
  }
}

Future<void> _download(String url) async {
  final started = Completer<void>();
  const event = 'download-new-version';
  platformFFI.registerEventHandler(event, event, (evt) async {
    if (started.isCompleted) return;
    evt.containsKey('error')
        ? started.completeError(evt['error'].toString())
        : started.complete();
  }, replace: true);
  try {
    bind.mainSetCommon(key: event, value: url);
    await started.future.timeout(const Duration(seconds: 60));
    var last = -1;
    var moved = DateTime.now();
    while (true) {
      await Future.delayed(const Duration(milliseconds: 300));
      final data = jsonDecode(
          _orThrow(bind.mainGetCommonSync(key: 'download-data-$url')));
      if (data['error'] != null) throw data['error'].toString();
      final int total = data['total_size'] ?? 0;
      final int done = data['downloaded_size'] ?? 0;
      if (total > 0) appUpdateProgress.value = done / total;
      if (data['finished'] == true) return;
      if (done != last) {
        last = done;
        moved = DateTime.now();
      } else if (DateTime.now().difference(moved) >
          const Duration(seconds: 60)) {
        throw 'the download stands still';
      }
    }
  } finally {
    platformFFI.unregisterEventHandler(event, event);
    bind.mainSetCommon(key: 'remove-downloader', value: url);
  }
}

/// Above the ID field: a newer version is there, or is on its way.
class AppUpdateBar extends StatelessWidget {
  const AppUpdateBar({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) => Obx(() {
        final url = stateGlobal.updateUrl.value;
        final progress = appUpdateProgress.value;
        if (url.isEmpty) return const SizedBox();
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Material(
            color: MyTheme.button,
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: progress == null
                  ? () => updateAndroidApp(url, asked: true)
                  : null,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    progress == null
                        ? '${translate('Update')} (${url.split('/').last})'
                        : '${translate('Updating')} ${(progress * 100).round()}%',
                    style: const TextStyle(
                        color: Colors.white, fontWeight: FontWeight.bold),
                  ),
                ),
                if (progress != null)
                  LinearProgressIndicator(value: progress, minHeight: 3),
              ]),
            ),
          ),
        );
      });
}
