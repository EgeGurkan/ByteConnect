// Small pictures for every chat. The keyboard of a phone has them anyway, the one of a computer does not.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../common.dart';
import 'glass.dart';

final _groups = <IconData, String>{
  Icons.emoji_emotions_outlined:
      '😀 😃 😄 😁 😆 😅 😂 🤣 😊 😇 🙂 🙃 😉 😌 😍 🥰 😘 😗 😙 😚 😋 😛 😝 😜 🤪 🤨 🧐 🤓 😎 🥸 🤩 🥳 😏 😒 😞 😔 😟 😕 🙁 😣 😖 😫 😩 🥺 😢 😭 😤 😠 😡 🤬 🤯 😳 🥵 🥶 😱 😨 😰 😥 😓 🤗 🤔 🤭 🤫 🤥 😶 😐 😑 😬 🙄 😯 😦 😧 😮 😲 🥱 😴 🤤 😪 😵 🤐 🥴 🤢 🤮 🤧 😷 🤒 🤕 🤑 🤠 😈 👿 🤡 💩 👻 💀 👽 🤖 🎃',
  Icons.front_hand_outlined:
      '👍 👎 👌 🤌 🤏 ✌️ 🤞 🤟 🤘 🤙 👈 👉 👆 👇 ☝️ ✋ 🤚 🖐️ 🖖 👋 💪 🙏 🤝 👏 🙌 👐 🤲 ✊ 👊 🤛 🤜 ✍️ 💅 🤳 👀 🧠 👶 👦 👧 👨 👩 👴 👵 🙋 🤷 🤦 🙇 💁 🙅 🙆 💃 🕺 🚶 🏃 👪',
  Icons.favorite_border_rounded:
      '❤️ 🧡 💛 💚 💙 💜 🖤 🤍 🤎 💔 ❣️ 💕 💞 💓 💗 💖 💘 💝 💯 💢 💥 💫 💦 💨 🔥 ✨ ⭐ 🌟 ⚡ ☀️ 🌈 ☁️ 🌧️ ❄️ 🌙 🎉 🎊 🎁 🏆 🥇 ✅ ❌ ❗ ❓ ⚠️ 🚫 ♻️ 🔔 🔕 🇹🇷',
  Icons.pets_outlined:
      '🐶 🐱 🐭 🐹 🐰 🦊 🐻 🐼 🐨 🐯 🦁 🐮 🐷 🐸 🐵 🙈 🙉 🙊 🐔 🐧 🐦 🦆 🦅 🦉 🐺 🐗 🐴 🦄 🐝 🦋 🐌 🐞 🐢 🐍 🐙 🐠 🐬 🐳 🦈 🐊 🐘 🐪 🐑 🐐 🌵 🎄 🌲 🌴 🍀 🌹 🌷 🌻 🌸',
  Icons.restaurant_rounded:
      '🍏 🍎 🍐 🍊 🍋 🍌 🍉 🍇 🍓 🍒 🍑 🥝 🍅 🍆 🥑 🌶️ 🌽 🥕 🥔 🍞 🥐 🧀 🥚 🍳 🥞 🥓 🍗 🍖 🌭 🍔 🍟 🍕 🥪 🌮 🥗 🍝 🍜 🍣 🍤 🍦 🍩 🍪 🎂 🍰 🍫 🍿 ☕ 🍵 🥤 🍺 🍷 🥛',
  Icons.sports_soccer_rounded:
      '⚽ 🏀 🏈 ⚾ 🎾 🏐 🎱 🏓 🏸 🥊 🎯 🎮 🕹️ 🎲 ♟️ 🧩 🎬 🎤 🎧 🎵 🎶 🎸 🎹 🥁 🚗 🚕 🚌 🚓 🚑 🚒 🚲 🏍️ ✈️ 🚀 🚁 ⛵ 🏠 🏢 🏥 🏫 🗺️ 🏖️ ⛰️ 💻 🖥️ 📱 ⌨️ 🖨️ 📷 📺 🔋 💡 🔧 🔨 🔑 🔒 📎 📌 📁 📅 📈 📚 ✏️ 💰 💳 ⏰ 📞 ✉️',
};

/// The small pictures of this app itself. The font of some new phones has a form that the engine of the app
/// cannot draw, and Windows has no flags.
const emojiFont = 'Twemoji';

final _emoji = () {
  const more = r'[\uFE0F\p{Emoji_Modifier}]*';
  const one = r'(?:\p{Emoji_Presentation}|\p{Extended_Pictographic}(?=[\uFE0F\p{Emoji_Modifier}]))' + more;
  return RegExp(
      '(?:\\p{Regional_Indicator}{2}|[0-9#*]\\uFE0F\\u20E3|$one'
      '(?:\\u200D\\p{Extended_Pictographic}$more)*)+',
      unicode: true);
}();

/// The text with its small pictures from [emojiFont].
TextSpan withEmoji(String text, TextStyle? style) {
  final parts = <TextSpan>[];
  var at = 0;
  for (final m in _emoji.allMatches(text)) {
    if (m.start > at) parts.add(TextSpan(text: text.substring(at, m.start)));
    parts.add(TextSpan(
        text: m[0], style: const TextStyle(fontFamily: emojiFont)));
    at = m.end;
  }
  if (parts.isEmpty) return TextSpan(text: text, style: style);
  if (at < text.length) parts.add(TextSpan(text: text.substring(at)));
  return TextSpan(style: style, children: parts);
}

/// The field where a message is written shows them the same way.
class EmojiController extends TextEditingController {
  @override
  TextSpan buildTextSpan(
      {required BuildContext context,
      TextStyle? style,
      required bool withComposing}) {
    // The keyboard underlines what it still works on.
    if (withComposing && value.isComposingRangeValid && !value.composing.isCollapsed) {
      return super.buildTextSpan(
          context: context, style: style, withComposing: withComposing);
    }
    return withEmoji(text, style);
  }
}

/// Puts a text where the cursor is.
void insertText(TextEditingController c, String text) {
  final s = c.selection, t = c.text;
  final from = s.isValid ? s.start : t.length, to = s.isValid ? s.end : t.length;
  c.value = TextEditingValue(
      text: t.replaceRange(from, to, text),
      selection: TextSelection.collapsed(offset: from + text.length));
}

class EmojiPanel extends StatefulWidget {
  final void Function(String) onPick;
  const EmojiPanel({super.key, required this.onPick});

  @override
  State<EmojiPanel> createState() => _EmojiPanelState();
}

class _EmojiPanelState extends State<EmojiPanel> {
  var _group = _groups.keys.first;

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final all = _groups[_group]!.split(' ');
    return Container(
      height: 190,
      margin: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
          color: g.control, borderRadius: BorderRadius.circular(14)),
      child: Column(children: [
        Row(children: [
          for (final i in _groups.keys)
            Expanded(
              child: IconButton(
                  icon: Icon(i, size: 19),
                  color: i == _group ? g.accent : g.textDim,
                  onPressed: () => setState(() => _group = i)),
            ),
        ]),
        Expanded(
          child: GridView.builder(
              // Each group starts at its top, not where the one before it was left.
              key: ValueKey(_group),
              padding: const EdgeInsets.symmetric(horizontal: 6),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 42),
              itemCount: all.length,
              itemBuilder: (context, i) => InkWell(
                  borderRadius: BorderRadius.circular(9),
                  onTap: () => widget.onPick(all[i]),
                  child: Center(
                      child: Text(all[i], style: const TextStyle(fontSize: 22, fontFamily: emojiFont))))),
        ),
      ]),
    );
  }
}

/// For a chat that has no place for the panel beside its text field.
Future<void> pickEmoji(BuildContext context, TextEditingController c) =>
    showModalBottomSheet(
        context: context,
        constraints: const BoxConstraints(maxWidth: 480),
        builder: (context) => Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            child: EmojiPanel(onPick: (e) {
              insertText(c, e);
              HapticFeedback.selectionClick();
            })));

Widget emojiButton(VoidCallback? onPressed, {double size = 42}) =>
    GlassIconButton(
        size: size,
        iconSize: 20,
        icon: Icons.emoji_emotions_outlined,
        tooltip: translate('Emoji'),
        onPressed: onPressed);
