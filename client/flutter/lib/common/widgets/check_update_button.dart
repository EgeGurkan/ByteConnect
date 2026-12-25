import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';

/// Asks for the newest version now, whatever the settings are, and says what came out.
class CheckUpdateButton extends StatefulWidget {
  const CheckUpdateButton({Key? key}) : super(key: key);

  @override
  State<CheckUpdateButton> createState() => _CheckUpdateButtonState();
}

class _CheckUpdateButtonState extends State<CheckUpdateButton> {
  bool _busy = false;
  String _result = '';

  Future<void> _check() async {
    setState(() => _busy = true);
    final answer = await bind.mainGetCommon(key: 'check-update');
    if (!answer.startsWith('error:')) stateGlobal.updateUrl.value = answer;
    if (!mounted) return;
    setState(() {
      _busy = false;
      _result = answer.startsWith('error:')
          ? translate('update-check-failed-tip')
          : answer.isEmpty
              ? translate('up-to-date-tip')
              : '${translate('New version')}: ${answer.split('/').last}';
    });
  }

  @override
  Widget build(BuildContext context) => Wrap(
        spacing: 12,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ElevatedButton(
            onPressed: _busy ? null : _check,
            child: Text(translate('Check for updates')),
          ),
          if (_result.isNotEmpty) Text(_result),
        ],
      );
}
