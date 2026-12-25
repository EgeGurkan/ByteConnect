// One-click language and theme switches.

import 'package:flutter/material.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../mobile/pages/home_page.dart';
import '../../models/platform_model.dart';
import 'glass.dart';

/// The language on the screen now, also when it follows the system.
String currentLanguage() {
  final saved = bind.mainGetLocalOption(key: kCommConfKeyLang);
  if (saved.isNotEmpty) return saved == 'tr' ? 'tr' : 'en';
  final system = WidgetsBinding.instance.platformDispatcher.locale.languageCode;
  return system == 'tr' ? 'tr' : 'en';
}

Future<void> setLanguage(String lang) async {
  await bind.mainSetLocalOption(key: kCommConfKeyLang, value: lang);
  if (isDesktop) {
    reloadAllWindows();
    bind.mainChangeLanguage(lang: lang);
  } else {
    HomePage.homeKey.currentState?.refreshPages();
  }
}

class LanguageButton extends StatelessWidget {
  const LanguageButton({super.key});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final current = currentLanguage();
    return Tooltip(
      message: current == 'tr' ? 'English' : 'Türkçe',
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        hoverColor: g.control,
        onTap: () async {
          await setLanguage(currentLanguage() == 'tr' ? 'en' : 'tr');
          // Constant widgets are not built again with their page.
          if (context.mounted) (context as Element).markNeedsBuild();
        },
        child: SizedBox(
          width: 36,
          height: 32,
          child: Center(
            child: Text(current.toUpperCase(),
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                    color: g.textDim)),
          ),
        ),
      ),
    );
  }
}

/// Light, dark, then the theme of the system.
class ThemeButton extends StatelessWidget {
  const ThemeButton({super.key});

  @override
  Widget build(BuildContext context) {
    final mode = MyTheme.getThemeModePreference();
    final (icon, name, next) = switch (mode) {
      ThemeMode.light => (
          Icons.light_mode_outlined,
          'Light Theme',
          ThemeMode.dark
        ),
      ThemeMode.dark => (
          Icons.dark_mode_outlined,
          'Dark Theme',
          ThemeMode.system
        ),
      ThemeMode.system => (
          Icons.brightness_auto_outlined,
          'System theme',
          ThemeMode.light
        ),
    };
    return GlassIconButton(
      icon: icon,
      tooltip: translate(name),
      onPressed: () async {
        await MyTheme.changeDarkMode(next);
        // The look may stay the same, for example from light to a light system.
        if (context.mounted) (context as Element).markNeedsBuild();
      },
    );
  }
}
