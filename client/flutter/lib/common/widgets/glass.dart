// The glass look of Byte Connect: a soft, still backdrop with translucent panels on it.
//
// The backdrop is a smooth gradient, so a panel looks the same with and without a live blur.
// Nothing here blurs or animates by itself, which keeps the window light.

import 'package:flutter/material.dart';

const double kGlassRadius = 20;
const double kGlassControlRadius = 10;
const double kGlassGap = 12;

/// Computes an optically concentric inner corner radius from the outer container's
/// corner radius, the distance between outer and inner edges (`padding + outerBorder`),
/// and the inner element's own standalone radius (`ownRadius`, defaulting to `outerRadius`).
///
/// 1. Exact concentricity while close (`distance <= outerRadius / 2`): `outerRadius - distance`.
/// 2. Floor at half the outer radius (`outerRadius / 2 < distance <= outerRadius * 1.25`) so
///    inner elements never collapse to sharp 0px corners.
/// 3. Smoothly eases back to `ownRadius` as edges separate further, reaching `ownRadius` at
///    `distance >= outerRadius * 2`.
double concentricRadius({
  required double outerRadius,
  required double padding,
  double outerBorder = 1.0,
  double? ownRadius,
}) {
  final targetOwn = ownRadius ?? outerRadius;
  if (outerRadius <= 0) return targetOwn;
  final distance = padding + outerBorder;
  final floor = outerRadius * 0.5;
  if (distance <= floor) {
    return (outerRadius - distance).clamp(0.0, targetOwn);
  }
  final easeStart = outerRadius * 1.25;
  final easeEnd = outerRadius * 2.0;
  if (distance <= easeStart) {
    return floor.clamp(0.0, targetOwn);
  }
  if (distance >= easeEnd) {
    return targetOwn;
  }
  final t = (distance - easeStart) / (easeEnd - easeStart);
  final eased = floor + (targetOwn - floor) * t;
  return eased.clamp(0.0, targetOwn);
}

class Glass {
  final Color base;
  final Color panelTop;
  final Color panelBottom;
  final Color border;
  final Color control;
  final Color tile;
  final Color controlHover;
  final Color hairline;
  final Color text;
  final Color textDim;
  final Color accent;
  final Color solid;
  final List<Color> glows;

  const Glass._({
    required this.base,
    required this.panelTop,
    required this.panelBottom,
    required this.border,
    required this.control,
    required this.tile,
    required this.controlHover,
    required this.hairline,
    required this.text,
    required this.textDim,
    required this.accent,
    required this.solid,
    required this.glows,
  });

  static const light = Glass._(
    base: Color(0xFFDDE6F0),
    panelTop: Color(0xD9FFFFFF),
    panelBottom: Color(0xB8FFFFFF),
    border: Color(0x2E405E85),
    control: Color(0x1C233A57),
    tile: Color(0xCCFFFFFF),
    controlHover: Color(0x2E233A57),
    hairline: Color(0x33233A57),
    text: Color(0xFF121A24),
    textDim: Color(0xFF455164),
    accent: Color(0xFF005FD6),
    solid: Color(0xFFF7F9FC),
    glows: [Color(0xFF86B9F2), Color(0xFF93D8CC), Color(0xFFF8CBA8)],
  );

  static const dark = Glass._(
    base: Color(0xFF0C1016),
    panelTop: Color(0x30FFFFFF),
    panelBottom: Color(0x1FFFFFFF),
    border: Color(0x2BFFFFFF),
    control: Color(0x24FFFFFF),
    tile: Color(0x1FFFFFFF),
    controlHover: Color(0x38FFFFFF),
    hairline: Color(0x33FFFFFF),
    text: Color(0xFFF1F4F8),
    textDim: Color(0xFFBAC4D1),
    accent: Color(0xFF5AAAFF),
    solid: Color(0xFF171C24),
    glows: [Color(0xFF17447A), Color(0xFF115450), Color(0xFF4A2C31)],
  );

  static Glass of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;

  static const Color online = Color(0xFF28B463);
  static const Color busy = Color(0xFFF39C12);
  static const Color error = Color(0xFFE5484D);

  BoxDecoration panel({double radius = kGlassRadius, Color? tint}) =>
      BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: tint == null
              ? [panelTop, panelBottom]
              : [
                  Color.alphaBlend(tint.withOpacity(0.16), panelTop),
                  Color.alphaBlend(tint.withOpacity(0.10), panelBottom),
                ],
        ),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
            color: tint == null ? border : tint.withOpacity(0.35), width: 1),
      );
}

class GlassBackground extends StatelessWidget {
  final Widget child;
  const GlassBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Stack(fit: StackFit.expand, children: [
      RepaintBoundary(child: CustomPaint(painter: _GlowPainter(g))),
      child,
    ]);
  }
}

class _GlowPainter extends CustomPainter {
  final Glass g;
  const _GlowPainter(this.g);

  @override
  void paint(Canvas canvas, Size size) {
    final area = Offset.zero & size;
    canvas.drawRect(area, Paint()..color = g.base);
    void glow(Alignment at, double scale, Color color) {
      final r = size.longestSide * scale;
      final c = at.alongSize(size);
      canvas.drawRect(
          area,
          Paint()
            ..shader = RadialGradient(
              colors: [
                color.withOpacity(0.85),
                color.withOpacity(0.32),
                color.withOpacity(0)
              ],
              stops: const [0, 0.5, 1],
            ).createShader(Rect.fromCircle(center: c, radius: r)));
    }

    glow(const Alignment(-1, -1), 0.72, g.glows[0]);
    glow(const Alignment(1.05, -0.35), 0.55, g.glows[1]);
    glow(const Alignment(0.25, 1.25), 0.55, g.glows[2]);
  }

  @override
  bool shouldRepaint(_GlowPainter old) => old.g != g;
}

class GlassPanel extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? tint;
  const GlassPanel(
      {super.key,
      required this.child,
      this.padding = const EdgeInsets.all(16),
      this.radius = kGlassRadius,
      this.tint});

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: Glass.of(context).panel(radius: radius, tint: tint),
        child: Material(
          type: MaterialType.transparency,
          child: Padding(padding: padding, child: child),
        ),
      );
}

/// A small icon button on glass. The touch area is larger than the icon.
class GlassIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final double size;
  final double iconSize;
  final Color? color;
  final bool filled;
  const GlassIconButton(
      {super.key,
      required this.icon,
      required this.tooltip,
      required this.onPressed,
      this.size = 32,
      this.iconSize = 18,
      this.color,
      this.filled = false});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        excludeSemantics: true,
        onTap: onPressed,
        child: Material(
          color: filled ? g.control : Colors.transparent,
          borderRadius: BorderRadius.circular(size * 0.25),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            hoverColor: g.control,
            onTap: onPressed,
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(icon,
                  size: iconSize,
                  color: onPressed == null
                      ? g.textDim.withOpacity(0.5)
                      : color ?? g.textDim),
            ),
          ),
        ),
      ),
    );
  }
}

class GlassSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;
  const GlassSwitch({super.key, required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final enabled = onChanged != null;
    return Semantics(
      toggled: value,
      enabled: enabled,
      child: FocusableActionDetector(
        enabled: enabled,
        mouseCursor:
            enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) => onChanged?.call(!value)),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? () => onChanged!(!value) : null,
          child: Opacity(
            opacity: enabled ? 1 : 0.45,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOut,
              width: 38,
              height: 22,
              padding: const EdgeInsets.all(2),
              alignment: value ? Alignment.centerRight : Alignment.centerLeft,
              decoration: BoxDecoration(
                color: value ? g.accent : g.controlHover,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Container(
                width: 18,
                height: 18,
                decoration: const BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One choice out of a few, all visible at once.
class GlassSegmented<T> extends StatelessWidget {
  final Map<T, String> options;
  final T selected;
  final ValueChanged<T>? onChanged;
  final double height;
  const GlassSegmented(
      {super.key,
      required this.options,
      required this.selected,
      required this.onChanged,
      this.height = 34});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final innerRadius = concentricRadius(
      outerRadius: kGlassControlRadius,
      padding: 3,
      outerBorder: 0,
      ownRadius: kGlassControlRadius,
    );
    return Container(
      height: height,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: g.control,
        borderRadius: BorderRadius.circular(kGlassControlRadius),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: options.entries.map((e) {
          final active = e.key == selected;
          return Semantics(
            button: true,
            selected: active,
            child: InkWell(
              borderRadius: BorderRadius.circular(innerRadius),
              onTap: onChanged == null || active
                  ? null
                  : () => onChanged!(e.key),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: active
                      ? (dark ? const Color(0x3DFFFFFF) : Colors.white)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(innerRadius),
                ),
                child: Text(e.value,
                    style: TextStyle(
                        fontSize: 13,
                        height: 1.1,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                        color: active ? g.text : g.textDim)),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

/// Calm colors for device tiles, always the same one for the same device.
Color glassDeviceTint(String seed) {
  const colors = [
    Color(0xFF2F7FE6),
    Color(0xFF1E9AA8),
    Color(0xFF5B62D6),
    Color(0xFFD9822B),
    Color(0xFF2E9E62),
    Color(0xFF2A93C9),
    Color(0xFFC2566B),
    Color(0xFF6F7E90),
  ];
  var hash = 7;
  for (final c in seed.codeUnits) {
    hash = (hash * 31 + c) & 0x3FFFFFFF;
  }
  return colors[hash % colors.length];
}
