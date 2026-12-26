import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Turns the screen of this phone or tablet during a session and keeps it that way, whatever Android
/// thinks about how it is held. The end of the session gives it back.
class ScreenTurn {
  /// Null while Android decides.
  static final locked = ValueNotifier<Orientation?>(null);

  static const _android = MethodChannel('mChannel');

  /// False when the device first has to allow it: large screens ignore what an app asks for, there
  /// Android itself has to turn.
  static Future<bool> lock(Orientation? to) async {
    String? how;
    try {
      how = await _android.invokeMethod<String>('screen_turn', to?.name);
    } on MissingPluginException {
      // Not Android.
    }
    if (how == 'permission') return false;
    locked.value = to;
    if (how == 'ok' && to != null) return true;
    await SystemChrome.setPreferredOrientations(switch (to) {
      Orientation.portrait => [DeviceOrientation.portraitUp],
      Orientation.landscape => [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight
        ],
      null => [],
    });
    return true;
  }

  static Future<bool> turn(Orientation now) => lock(now == Orientation.portrait
      ? Orientation.landscape
      : Orientation.portrait);
}

/// The two buttons in the display window of a session.
class ScreenTurnButtons extends StatelessWidget {
  final String turnLabel;
  final String lockLabel;
  final String unlockLabel;
  final VoidCallback onRefused;

  const ScreenTurnButtons(
      {super.key,
      required this.turnLabel,
      required this.lockLabel,
      required this.unlockLabel,
      required this.onRefused});

  Future<void> _ask(Future<bool> answer) async {
    if (!await answer) onRefused();
  }

  Widget _button(BuildContext context, IconData icon, String label,
      VoidCallback onTap, bool on) {
    final colors = Theme.of(context).colorScheme;
    return Expanded(
      child: OutlinedButton.icon(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          backgroundColor: on ? colors.primary.withOpacity(0.18) : null,
        ),
        icon: Icon(icon, size: 20),
        label: FittedBox(child: Text(label, maxLines: 1)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Orientation?>(
        valueListenable: ScreenTurn.locked,
        builder: (context, locked, _) {
          final now = MediaQuery.of(context).orientation;
          return Row(children: [
            _button(context, Icons.screen_rotation_rounded, turnLabel,
                () => _ask(ScreenTurn.turn(locked ?? now)), false),
            const SizedBox(width: 8),
            _button(
                context,
                locked == null ? Icons.lock_open_rounded : Icons.lock_rounded,
                locked == null ? lockLabel : unlockLabel,
                () => _ask(ScreenTurn.lock(locked == null ? now : null)),
                locked != null),
          ]);
        },
      );
}
