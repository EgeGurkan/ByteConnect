// How a device looks in the lists. The cards of Byte Connect and the ones of RDP computers are drawn by the
// same widgets, so they have the same size and the same places for everything.

import 'dart:async';
import 'dart:math' as math;

import 'package:dynamic_layouts/dynamic_layouts.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../models/state_model.dart';
import '../../utils/tv.dart';
import 'glass.dart';

enum PeerUiType { grid, tile, list }

final peerCardUiType = PeerUiType.grid.obs;

/// The width of a card in a row with this much room. Cards that fill the row share it, so no gap is left at
/// its end. Fewer cards keep one size: they would grow and shrink all the time while a window is resized.
double cardWidth(double room, double space, int count) {
  const least = 200.0, usual = 220.0;
  final columns = math.max(1, ((room + space) / (least + space)).floor());
  final shared = (room - space * (columns - 1)) / columns;
  if (count <= 0 || count >= columns) return shared.floorToDouble();
  // All of them still fit beside each other.
  return math.min(usual, (room - space * (count - 1)) / count).floorToDouble();
}

/// A big card, a line of the list on a wide screen, or a line on a phone.
enum DeviceCardKind { card, line, phone }

DeviceCardKind get deviceCardKind => stateGlobal.isPortrait.isTrue
    ? DeviceCardKind.phone
    : peerCardUiType.value == PeerUiType.grid
        ? DeviceCardKind.card
        : DeviceCardKind.line;

double deviceCardRadius(DeviceCardKind kind) => kind == DeviceCardKind.phone
    ? 16
    : concentricRadius(
        outerRadius: kGlassRadius,
        padding: 16,
        outerBorder: 1,
        ownRadius: kind == DeviceCardKind.card ? kGlassRadius : 14,
      );

/// The picture of a device on its color.
class DeviceIcon extends StatelessWidget {
  final DeviceCardKind kind;
  final Color tint;

  /// Gets the size of the colored square.
  final List<Widget> Function(double size) children;
  const DeviceIcon(
      {super.key,
      required this.kind,
      required this.tint,
      required this.children});

  @override
  Widget build(BuildContext context) {
    final size = switch (kind) {
      DeviceCardKind.card => 44.0,
      DeviceCardKind.line => 36.0,
      DeviceCardKind.phone => 42.0,
    };
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color.lerp(tint, Colors.white, 0.18)!, tint],
        ),
        borderRadius: BorderRadius.circular(concentricRadius(
          outerRadius: deviceCardRadius(kind),
          padding: kind == DeviceCardKind.card ? 14 : 10,
          outerBorder: 1,
          ownRadius: size * 0.25,
        )),
      ),
      child: Stack(alignment: Alignment.center, children: children(size)),
    );
  }
}

/// Where everything is on a card.
class DeviceCardBody extends StatelessWidget {
  final DeviceCardKind kind;
  final Widget icon;
  final Widget title;
  final Widget status;

  /// Between the texts and the button.
  final Widget badge;

  /// The button with the menu, or the box to mark the card.
  final Widget more;
  const DeviceCardBody(
      {super.key,
      required this.kind,
      required this.icon,
      required this.title,
      required this.status,
      required this.badge,
      required this.more});

  static double titleSize(DeviceCardKind kind) =>
      kind == DeviceCardKind.line ? 14 : 15;

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final decoration = BoxDecoration(
      color: g.tile,
      border: Border.all(color: g.hairline),
      borderRadius: BorderRadius.circular(deviceCardRadius(kind)),
    );
    if (kind == DeviceCardKind.card) {
      return Container(
        padding: const EdgeInsets.fromLTRB(14, 14, 8, 13),
        decoration: decoration,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [icon, const Spacer(), badge, more],
            ),
            const Spacer(),
            title,
            const SizedBox(height: 4),
            status,
          ],
        ),
      );
    }
    final row = Row(
      children: [
        icon,
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [title, const SizedBox(height: 3), status],
          ),
        ),
        badge,
        more,
      ],
    );
    if (kind == DeviceCardKind.phone) return row;
    return Container(
      padding: const EdgeInsets.only(left: 10, right: 6),
      decoration: decoration,
      child: row,
    );
  }
}

/// Lets the remote of a TV reach a card. Holding OK opens its menu. Elsewhere nothing changes.
class KeyReach extends StatefulWidget {
  final double radius;
  final VoidCallback onTap;

  /// Gets the middle of the card.
  final void Function(Offset at)? onMenu;
  final Widget child;
  const KeyReach(
      {super.key,
      required this.radius,
      required this.onTap,
      this.onMenu,
      required this.child});

  @override
  State<KeyReach> createState() => _KeyReachState();
}

class _KeyReachState extends State<KeyReach> {
  bool _shown = false, _down = false;
  Timer? _hold;

  @override
  void dispose() {
    _hold?.cancel();
    super.dispose();
  }

  static final _keys = {
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.gameButtonA,
  };

  void _menu([BuildContext? button]) {
    final box = (button ?? context).findRenderObject() as RenderBox;
    widget.onMenu?.call(box.localToGlobal(box.size.center(Offset.zero)));
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event.logicalKey == LogicalKeyboardKey.contextMenu) {
      if (event is KeyDownEvent) _menu();
      return KeyEventResult.handled;
    }
    if (!_keys.contains(event.logicalKey)) return KeyEventResult.ignored;
    if (!node.hasPrimaryFocus) {
      // The button with the three dots, the only one inside of a card.
      if (widget.onMenu == null) return KeyEventResult.ignored;
      if (event is KeyDownEvent) {
        _menu(FocusManager.instance.primaryFocus?.context);
      }
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent) {
      _down = true;
      _hold?.cancel();
      _hold = Timer(const Duration(milliseconds: 550), () {
        // Letting go does nothing more.
        _down = false;
        if (mounted) _menu();
      });
    } else if (event is KeyUpEvent && _down) {
      _down = false;
      _hold?.cancel();
      widget.onTap();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    if (!isTv) return widget.child;
    return Focus(
      onKeyEvent: _onKey,
      onFocusChange: (on) => setState(() {
        _down = false;
        _hold?.cancel();
        _shown = on &&
            FocusManager.instance.highlightMode ==
                FocusHighlightMode.traditional;
      }),
      child: Container(
        foregroundDecoration: _shown
            ? BoxDecoration(
                border:
                    Border.all(color: Glass.of(context).accent, width: 2.5),
                borderRadius: BorderRadius.circular(widget.radius))
            : null,
        child: widget.child,
      ),
    );
  }
}

/// The cards in a list or beside each other, as the user likes it.
class DeviceCards extends StatelessWidget {
  final int count;
  final Widget Function(int index) card;
  final ScrollController? controller;
  const DeviceCards(
      {super.key, required this.count, required this.card, this.controller});

  @override
  Widget build(BuildContext context) {
    final space = (isDesktop || isWebDesktop) ? 12.0 : 8.0;
    Widget inList(int index, Widget child, {double right = 0}) =>
        child.marginOnly(
            right: right,
            top: index == 0 ? 0 : space / 2,
            bottom: space / 2);
    // Continuous rebuilds of `ListView.builder` cause a memory leak on some systems (Flutter 3.19.6), so
    // this rebuilds only when the kind of the list changes.
    return Obx(() {
      if (stateGlobal.isPortrait.isTrue) {
        return ListView.builder(
          itemCount: count,
          itemBuilder: (_, index) => inList(index, card(index)),
        );
      }
      final type = peerCardUiType.value;
      if (type == PeerUiType.list) {
        return ListView.builder(
          controller: controller,
          itemCount: count,
          itemBuilder: (_, index) => inList(
              index, SizedBox(height: 56, child: card(index)),
              right: space),
        );
      }
      return LayoutBuilder(builder: (context, box) {
        final width = cardWidth(box.maxWidth - space, space, count);
        return DynamicGridView.builder(
          gridDelegate: SliverGridDelegateWithWrapping(
              mainAxisSpacing: space / 2, crossAxisSpacing: space),
          itemCount: count,
          itemBuilder: (_, index) => SizedBox(
              width: width,
              height: type == PeerUiType.grid ? 132 : 56,
              child: card(index)),
        );
      });
    });
  }
}
