import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';

/// Between 0 and 1 while the new version downloads, null while nothing happens.
final appUpdateProgress = Rxn<double>();

const _retryAfter = Duration(hours: 6);
String _lastTried = '';
DateTime _lastTriedAt = DateTime(2000);

/// Whether the update may start on its own: never during a session, and not again right after the
/// user said no to the same version.
bool mayUpdateByItself({
  required bool enabled,
  required bool busy,
  required String url,
  required String lastTried,
  required Duration sinceLastTry,
}) =>
    enabled &&
    !busy &&
    url.isNotEmpty &&
    (url != lastTried || sinceLastTry >= _retryAfter);

bool _busy() =>
    !stateGlobal.isInMainPage ||
    gFFI.serverModel.clients.isNotEmpty ||
    // Nothing may appear over another app.
    WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;

void updateAndroidByItself(String releaseUrl) {
  if (!mayUpdateByItself(
    enabled: mainGetBoolOptionSync(kOptionAllowAutoUpdate),
    busy: _busy(),
    url: releaseUrl,
    lastTried: _lastTried,
    sinceLastTry: DateTime.now().difference(_lastTriedAt),
  )) return;
  updateAndroidApp(releaseUrl, asked: false);
}

/// The checked file, while the user is on the page of Android that allows this app to install it.
String _waiting = '';

/// The user comes back from that page: go on from there.
Future<void> continueAndroidUpdate() async {
  final path = _waiting;
  if (path.isEmpty) return;
  _waiting = '';
  try {
    if (await gFFI.invokeMethod('can_install_update', false) == true) {
      await gFFI.invokeMethod('install_update', path);
    }
  } catch (e) {
    debugPrint('update failed: $e');
    showToast(translate('app-update-failed-tip'));
  }
}

String _orThrow(String answer) =>
    answer.startsWith('error:') ? throw answer.substring(6) : answer;

/// Downloads the signed release, checks it and gives it to the installer of Android.
/// [asked]: the user pressed the button, so questions and errors may appear.
Future<void> updateAndroidApp(String releaseUrl, {required bool asked}) async {
  if (appUpdateProgress.value != null) return;
  appUpdateProgress.value = 0;
  try {
    // On its own the app asks for the permission once per version. After a no, only the button stays.
    const askedFor = 'update-permission-asked';
    final ask = asked || bind.mainGetLocalOption(key: askedFor) != releaseUrl;
    if (!ask && await gFFI.invokeMethod('can_install_update', false) != true) {
      return;
    }
    _lastTried = releaseUrl;
    _lastTriedAt = DateTime.now();
    final url = _orThrow(
        await bind.mainGetCommon(key: 'verified-download-url-$releaseUrl'));
    await _download(url);
    final path =
        _orThrow(await bind.mainGetCommon(key: 'downloaded-update-$url'));
    appUpdateProgress.value = 1;
    if (!asked && _busy()) return;
    if (await gFFI.invokeMethod('can_install_update', true) != true) {
      _waiting = path;
      showToast(translate('allow-app-update-tip'));
      await bind.mainSetLocalOption(key: askedFor, value: releaseUrl);
      return;
    }
    await gFFI.invokeMethod('install_update', path);
  } catch (e) {
    debugPrint('update failed: $e');
    if (asked) showToast(translate('app-update-failed-tip'));
  } finally {
    appUpdateProgress.value = null;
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
    while (true) {
      await Future.delayed(const Duration(milliseconds: 300));
      final data = jsonDecode(
          _orThrow(bind.mainGetCommonSync(key: 'download-data-$url')));
      if (data['error'] != null) throw data['error'].toString();
      final int total = data['total_size'] ?? 0;
      final int done = data['downloaded_size'] ?? 0;
      if (total > 0) appUpdateProgress.value = done / total;
      if (data['finished'] == true) return;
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
