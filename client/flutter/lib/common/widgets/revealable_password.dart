import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../common.dart';
import 'device_card.dart';

/// Displays a password masked as exact-length asterisks (`*`), revealing the real characters
/// with a smooth staggered wave animation on hover (desktop / pointer) or tap (touch),
/// then animating smoothly back to asterisks when leaving or after a short peek timeout.
class RevealablePasswordText extends StatefulWidget {
  final TextEditingController controller;
  final TextStyle style;
  final Widget? header;
  final bool enableTapReveal;
  final Duration revealDuration;
  final Duration hideDuration;
  final Duration hoverExitDelay;
  final Duration tapPeekDuration;

  const RevealablePasswordText({
    super.key,
    required this.controller,
    required this.style,
    this.header,
    this.enableTapReveal = false,
    this.revealDuration = const Duration(milliseconds: 260),
    this.hideDuration = const Duration(milliseconds: 380),
    this.hoverExitDelay = const Duration(milliseconds: 140),
    this.tapPeekDuration = const Duration(milliseconds: 3500),
  });

  /// Returns whether [value] is an actual password that should be masked.
  static bool shouldMask(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed == '-') return false;
    try {
      if (trimmed == translate('Generating ...').trim()) return false;
    } catch (_) {}
    if (trimmed == 'Generating ...') return false;
    return true;
  }

  /// Exact-length asterisk mask for [value] (one `*` per Unicode scalar / character).
  static String maskOf(String value) => '*' * value.runes.length;

  @override
  State<RevealablePasswordText> createState() => _RevealablePasswordTextState();
}

class _RevealablePasswordTextState extends State<RevealablePasswordText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;
  bool _hovered = false;
  bool _tapRevealed = false;
  Timer? _hideTimer;
  Timer? _tapTimer;

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      duration: widget.revealDuration,
      reverseDuration: widget.hideDuration,
    );
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _tapTimer?.cancel();
    _anim.dispose();
    super.dispose();
  }

  void _onHoverEnter() {
    _hovered = true;
    _hideTimer?.cancel();
    _anim.forward();
  }

  void _onHoverExit() {
    _hovered = false;
    if (_tapRevealed) return;
    _hideTimer?.cancel();
    _hideTimer = Timer(widget.hoverExitDelay, () {
      if (mounted && !_hovered && !_tapRevealed) {
        _anim.reverse();
      }
    });
  }

  void _onTap() {
    if (!widget.enableTapReveal) return;
    _hideTimer?.cancel();
    _tapTimer?.cancel();
    if (_tapRevealed) {
      _tapRevealed = false;
      if (!_hovered) _anim.reverse();
      return;
    }
    _tapRevealed = true;
    _anim.forward();
    _tapTimer = Timer(widget.tapPeekDuration, () {
      if (!mounted) return;
      _tapRevealed = false;
      if (!_hovered) _anim.reverse();
    });
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: widget.controller,
      builder: (context, value, _) {
        final raw = value.text;
        final effectiveStyle = widget.style.copyWith(
          fontFeatures: const [FontFeature.tabularFigures()],
        );
        if (!RevealablePasswordText.shouldMask(raw)) {
          final plain = Text(
            raw,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: effectiveStyle,
          );
          if (widget.header == null) return plain;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [widget.header!, plain],
          );
        }
        final chars = raw.runes.map(String.fromCharCode).toList(growable: false);
        final content = AnimatedBuilder(
          animation: _anim,
          builder: (context, _) {
            final t = _anim.value;
            final n = chars.length;
            final stagger = n <= 1 ? 0.0 : math.min(0.45, 0.055 * (n - 1));
            final span = math.max(0.25, 1.0 - stagger);
            return FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < n; i++)
                    _MorphChar(
                      realChar: chars[i],
                      style: effectiveStyle,
                      progress: _charProgress(t, i, n, stagger, span),
                    ),
                ],
              ),
            );
          },
        );

        final body = widget.header == null
            ? Align(
                alignment: Alignment.centerLeft,
                child: content,
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  widget.header!,
                  Align(
                    alignment: Alignment.centerLeft,
                    child: content,
                  ),
                ],
              );

        Widget interactive = MouseRegion(
          cursor: widget.enableTapReveal
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          onEnter: (_) => _onHoverEnter(),
          onExit: (_) => _onHoverExit(),
          child: SizedBox(
            width: double.infinity,
            child: body,
          ),
        );

        if (widget.enableTapReveal) {
          interactive = KeyReach(
            radius: 8,
            onTap: _onTap,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _onTap,
              child: interactive,
            ),
          );
        }

        return Semantics(
          obscured: _anim.value < 0.5,
          label: translate('One-time Password'),
          child: interactive,
        );
      },
    );
  }

  static double _charProgress(
      double t, int index, int count, double stagger, double span) {
    if (count <= 1) return Curves.easeOutCubic.transform(t.clamp(0.0, 1.0));
    final start = (index / (count - 1)) * stagger;
    final local = ((t - start) / span).clamp(0.0, 1.0);
    return Curves.easeOutCubic.transform(local);
  }
}

class _MorphChar extends StatelessWidget {
  final String realChar;
  final TextStyle style;
  final double progress;

  const _MorphChar({
    required this.realChar,
    required this.style,
    required this.progress,
  });

  @override
  Widget build(BuildContext context) {
    final maskOpacity = (1.0 - progress * 1.4).clamp(0.0, 1.0);
    final realOpacity = ((progress - 0.15) / 0.85).clamp(0.0, 1.0);
    final maskScale = 1.0 - 0.22 * progress;
    final realScale = 0.82 + 0.18 * progress;
    final maskDy = -3.5 * progress;
    final realDy = 3.5 * (1.0 - progress);

    return Stack(
      alignment: Alignment.center,
      children: [
        // Keeps the horizontal width stable between `*` and the real character.
        Opacity(
          opacity: 0,
          child: Text(realChar, style: style),
        ),
        Opacity(
          opacity: 0,
          child: Text('*', style: style),
        ),
        if (maskOpacity > 0.001)
          Transform.translate(
            offset: Offset(0, maskDy),
            child: Transform.scale(
              scale: maskScale,
              child: Opacity(
                opacity: maskOpacity,
                child: Text('*', style: style),
              ),
            ),
          ),
        if (realOpacity > 0.001)
          Transform.translate(
            offset: Offset(0, realDy),
            child: Transform.scale(
              scale: realScale,
              child: Opacity(
                opacity: realOpacity,
                child: Text(realChar, style: style),
              ),
            ),
          ),
      ],
    );
  }
}
