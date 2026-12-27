import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/floating_notice.dart';
import 'package:flutter_hbb/mobile/widgets/app_update.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';

/// Asks for the newest version now, whatever the settings are, and says in a notice what came out. As soon
/// as there is a newer one, it is the button that installs it.
class CheckUpdateButton extends StatefulWidget {
  const CheckUpdateButton({Key? key}) : super(key: key);

  @override
  State<CheckUpdateButton> createState() => _CheckUpdateButtonState();
}

class _CheckUpdateButtonState extends State<CheckUpdateButton> {
  bool _busy = false;

  Future<void> _check() async {
    setState(() => _busy = true);
    final answer = await bind.mainGetCommon(key: 'check-update');
    if (answer.startsWith('error:')) {
      showToast(translate('update-check-failed-tip'));
    } else {
      // A newer one shows itself, with a button.
      onUpdateFound(answer, asked: true);
      if (answer.isEmpty) {
        showToast(translate('up-to-date-tip'),
            title: 'Byte Connect $version');
      }
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => Obx(() {
        final url = stateGlobal.updateUrl.value;
        final updating = isUpdating();
        final progress = isAndroid
            ? appUpdateProgress.value
            : floatingNotices.updateProgress.value;
        final percent = progress == null || progress <= 0
            ? ''
            : ' ${(progress * 100).round()}%';
        final found = url.isNotEmpty || updating;
        return ElevatedButton(
          onPressed: _busy || updating
              ? null
              : found
                  ? () => startUpdate(url)
                  : _check,
          child: Text(updating
              ? '${translate('Updating')}$percent'
              : found
                  ? '${translate('Update')} (${url.split('/').last})'
                  : translate('Check for updates')),
        );
      });
}
