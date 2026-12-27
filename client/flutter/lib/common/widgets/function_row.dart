import 'package:flutter/material.dart';

import '../../common.dart';
import '../../models/platform_model.dart';

/// Keyboards of tablets send "darker" or "louder" where F4 is printed, each one in its own way. The user
/// presses the keys once, and Alt+F4 works with that keyboard from then on.
class FunctionRowDialog extends StatefulWidget {
  const FunctionRowDialog({super.key});

  @override
  State<FunctionRowDialog> createState() => _FunctionRowDialogState();
}

class _FunctionRowDialogState extends State<FunctionRowDialog> {
  final _row = <String, int>{};
  String _keyboard = '';
  int _now = 1;

  @override
  void initState() {
    super.initState();
    _next();
  }

  @override
  void dispose() {
    gFFI.invokeMethod('function_row_stop').catchError((_) => false);
    super.dispose();
  }

  Future<void> _next() async {
    final asked = _now;
    Map? key;
    try {
      key = await platformFFI.invokeMethodWithResult<Map>('function_row_next');
    } catch (e) {
      debugPrint('function row: $e');
    }
    if (!mounted || asked != _now || key == null) return;
    // One that is as it should be needs nothing.
    if (key['own'] != true) {
      _keyboard = key['keyboard'];
      _row.putIfAbsent('${key['place']}', () => _now);
    }
    _go();
  }

  void _go() {
    if (_now == 12) {
      _save();
      return;
    }
    setState(() => _now++);
    _next();
  }

  Future<void> _save() async {
    if (_keyboard.isNotEmpty) {
      await gFFI.invokeMethod(
          'function_row_learn', {'keyboard': _keyboard, 'row': _row});
    }
    if (!mounted) return;
    Navigator.pop(context);
    showToast(translate('Successful'));
  }

  @override
  Widget build(BuildContext context) => CustomAlertDialog(
        title: Text(translate('function-row')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(translate('function-row-tip')),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Text('F$_now',
                style:
                    const TextStyle(fontSize: 48, fontWeight: FontWeight.w600)),
          ),
        ]),
        actions: [
          dialogButton('Cancel',
              onPressed: () => Navigator.pop(context), isOutline: true),
          dialogButton('Skip', onPressed: _go, isOutline: true),
        ],
        onCancel: () => Navigator.pop(context),
      );
}
