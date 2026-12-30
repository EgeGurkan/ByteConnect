// A TV has a remote with four arrows, OK and Back, and no touch screen. There are two ways to use the app
// with it, and holding Back changes between them:
//
// - A frame goes from button to button. That is the usual way.
// - A pointer works like a mouse. In a session that is the usual way, and holding Back sends the arrows to
//   the other computer instead.
//
// `TvRemote.kt` gives the arrows of the remote names of their own. The keys of a keyboard on the TV never
// come here and stay what they are.

import 'dart:async';
import 'dart:math' as math;

import 'package:back_button_interceptor/back_button_interceptor.dart';
import 'package:collection/collection.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../common.dart';
import '../common/widgets/floating_notice.dart';
import '../common/widgets/glass.dart';
import '../common/widgets/rdp_page.dart';
import '../mobile/pages/remote_page.dart';

bool isTv = false;

Future<void> initTv() async {
  isTv = await gFFI.invokeMethod('is_tv');
  if (isTv) useRemoteKeys();
}

/// Apart from [initTv] for the tests.
void useRemoteKeys() {
  isTv = true;
  // RemoteFrame draws a single crisp accent border around the focused control;
  // keep Material's default circular focus halos off so switches, checkboxes, and
  // icon buttons never show oversized double highlights.
  FocusManager.instance.highlightStrategy =
      FocusHighlightStrategy.alwaysTouch;
  FocusManager.instance.addEarlyKeyEventHandler(_onKey);
  FocusManager.instance.addListener(_passTexts);
  GestureBinding.instance.pointerRouter.addGlobalRoute((e) {
    if (e is PointerDownEvent) _allowKeyboard();
  });
}

// ---- the keyboard on the screen ----

DateTime _keyboardUntil = DateTime(0);

/// Asked for by the user, and not only because the frame came to a text field.
void _allowKeyboard() =>
    _keyboardUntil = DateTime.now().add(const Duration(seconds: 2));

/// Flutter opens the keyboard whenever a text field gets the focus. On a TV it would jump up and down on the
/// way through a form, so there it waits for OK.
class QuietBinding extends WidgetsFlutterBinding {
  @override
  BinaryMessenger createBinaryMessenger() =>
      _QuietMessenger(super.createBinaryMessenger());
}

class _QuietMessenger implements BinaryMessenger {
  final BinaryMessenger _all;
  const _QuietMessenger(this._all);

  @override
  Future<ByteData?>? send(String channel, ByteData? message) {
    const codec = JSONMethodCodec();
    if (isTv &&
        channel == 'flutter/textinput' &&
        DateTime.now().isAfter(_keyboardUntil) &&
        codec.decodeMethodCall(message).method == 'TextInput.show') {
      return Future.value(codec.encodeSuccessEnvelope(null));
    }
    return _all.send(channel, message);
  }

  @override
  void setMessageHandler(String channel, MessageHandler? handler) =>
      _all.setMessageHandler(channel, handler);

  @override
  // ignore: deprecated_member_use
  Future<void> handlePlatformMessage(String channel, ByteData? data,
          PlatformMessageResponseCallback? callback) =>
      // ignore: deprecated_member_use
      _all.handlePlatformMessage(channel, data, callback);
}

// ---- which way ----

/// What the user chose by holding Back. It ends when a session begins or ends.
bool _changed = false;
bool _wasInSession = false;

bool get _inSession {
  final context = FocusManager.instance.primaryFocus?.context;
  return context != null &&
      context.findAncestorWidgetOfExactType<CustomAlertDialog>() == null &&
      (context.findAncestorWidgetOfExactType<RemotePage>() != null ||
          context.findAncestorWidgetOfExactType<RdpPage>() != null);
}

bool get _withPointer => _inSession != _changed;

final _pointer = ValueNotifier<Offset?>(null);

/// Back was held.
void changeRemoteWay() {
  _changed = !_changed;
  _wasInSession = _inSession;
  _tellAndroid();
  if (!_withPointer) _hidePointer();
  showToast(translate(_withPointer
      ? 'tv-pointer'
      : _wasInSession
          ? 'tv-arrows'
          : 'tv-frame'));
  if (_withPointer) _movePointer(Offset.zero);
}

/// In a session without the pointer the arrows go on to the other computer.
void _tellAndroid() {
  final arrows = _inSession && _changed;
  if (arrows == _told) return;
  _told = arrows;
  gFFI.invokeMethod('tv_arrows', arrows);
}

bool _told = false;

void _checkSession() {
  final now = _inSession;
  _tellAndroid();
  if (now == _wasInSession) return;
  final dialog = FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<CustomAlertDialog>() !=
      null;
  // A dialog above a session is only a break.
  if (!dialog) {
    _changed = false;
    _wasInSession = now;
  }
  _tellAndroid();
  if (!_withPointer) {
    _hidePointer();
  } else if (_pointer.value == null) {
    _movePointer(Offset.zero);
    showToast(translate('tv-pointer'));
  }
}

// ---- keys ----

/// Android numbers that no key of a real keyboard has, see `TvRemote.kt`.
const _plane = 0x1100000000;
final _ways = {
  _plane + 280: TraversalDirection.up,
  _plane + 281: TraversalDirection.down,
  _plane + 282: TraversalDirection.left,
  _plane + 283: TraversalDirection.right,
};

@visibleForTesting
KeyEventResult onRemoteKey(KeyEvent event) => _onKey(event);

KeyEventResult _onKey(KeyEvent event) {
  final way = _ways[event.logicalKey.keyId];
  final ok = event.logicalKey == LogicalKeyboardKey.select;
  if (way == null && !ok) return KeyEventResult.ignored;
  if (_withPointer) {
    way != null ? _glide(way, event) : _press(event);
    return KeyEventResult.handled;
  }
  if (way != null) {
    if (event is! KeyUpEvent) _go(way);
    return KeyEventResult.handled;
  }
  final focus = FocusManager.instance.primaryFocus;
  final field = focus?.context?.findAncestorStateOfType<EditableTextState>();
  if (field == null) {
    // There is no frame yet, so OK looks for a place too.
    if (focus is! FocusScopeNode) return KeyEventResult.ignored;
    if (event is KeyDownEvent) _go(TraversalDirection.down);
    return KeyEventResult.handled;
  }
  if (event is KeyDownEvent) {
    _allowKeyboard();
    field.requestKeyboard();
  }
  return KeyEventResult.handled;
}

// ---- the frame ----

/// A text that can be marked with a mouse takes the focus too. There is nothing to do with it on a TV, so the
/// next button gets it.
void _passTexts() {
  final focus = FocusManager.instance.primaryFocus;
  if (focus == null || !_isText(focus)) return;
  focus.skipTraversal = true;
  focus.nextFocus();
}

bool _isText(FocusNode n) =>
    n.context
        ?.findAncestorStateOfType<SelectableRegionState>()
        ?.widget
        .focusNode ==
    n;

Rect? _rectOf(FocusNode node) {
  final context = node.context;
  if (context == null || !context.mounted) return null;
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  // Buttons for other pages may be kept beside this one, and they have a place too.
  for (RenderObject? o = box; o != null; o = o.parent) {
    if (o is RenderOffstage && o.offstage) return null;
  }
  // Some icons are turned, and then their corner is not the upper left one.
  final r = MatrixUtils.transformRect(
      box.getTransformTo(null), Offset.zero & box.size);
  return r.isFinite && r.width >= 8 && r.height >= 8 ? r : null;
}

/// The frame stays inside of it, like in a page or a dialog. For a menu that is neither.
class RemoteLayer extends StatelessWidget {
  final Widget child;

  /// Whoever goes on at its edge leaves it, if there is a way out.
  final VoidCallback? leave;
  const RemoteLayer({super.key, this.leave, required this.child});

  @override
  Widget build(BuildContext context) => child;
}

/// Every line of a chat would be in the way of the buttons above it. So the frame goes around the whole list,
/// OK goes in to the last line, and Back or the edge leads out again.
class RemoteList extends StatefulWidget {
  final Widget child;
  const RemoteList({super.key, required this.child});

  @override
  State<RemoteList> createState() => _RemoteListState();
}

class _RemoteListState extends State<RemoteList> {
  final _all = FocusNode();
  bool _inside = false;

  @override
  void initState() {
    super.initState();
    _all.addListener(_look);
  }

  @override
  void dispose() {
    if (_inside) BackButtonInterceptor.removeByName('remote-list');
    _all.dispose();
    super.dispose();
  }

  void _look() {
    final now = _all.hasFocus && !_all.hasPrimaryFocus;
    if (now == _inside) return;
    _inside = now;
    if (!now) return BackButtonInterceptor.removeByName('remote-list');
    BackButtonInterceptor.add((_, __) {
      _all.requestFocus();
      return true;
    }, name: 'remote-list', zIndex: 11);
  }

  KeyEventResult _onOk(FocusNode _, KeyEvent e) {
    if (!_all.hasPrimaryFocus || e.logicalKey != LogicalKeyboardKey.select) {
      return KeyEventResult.ignored;
    }
    if (e is KeyDownEvent) {
      final lines = [
        for (final n in _all.descendants)
          if (n.canRequestFocus && !n.skipTraversal)
            if (_rectOf(n) case final r? when _isOpen(n, r)) (r.bottom, n)
      ];
      maxBy(lines, (l) => l.$1)?.$2.requestFocus();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => !isTv
      ? widget.child
      : Focus(
          focusNode: _all,
          onKeyEvent: _onOk,
          child: RemoteLayer(leave: _all.requestFocus, child: widget.child));
}

/// A page, or a dialog above it.
Object? _layerOf(BuildContext context) =>
    context.findAncestorWidgetOfExactType<RemoteLayer>() ??
    context.findAncestorWidgetOfExactType<CustomAlertDialog>() ??
    ModalRoute.of(context);

/// Whether it can be seen and nothing lies above it.
bool _isOpen(FocusNode node, Rect r) {
  final context = node.context!, box = context.findRenderObject();
  final hit = HitTestResult();
  WidgetsBinding.instance
      .hitTestInView(hit, r.center, View.of(context).viewId);
  return hit.path.any((e) {
    for (RenderObject? o = e.target is RenderObject
            ? e.target as RenderObject
            : null;
        o != null;
        o = o.parent) {
      if (o == box) return true;
    }
    return false;
  });
}

/// Whether [r]'s center lies inside the visible viewport of [list].
bool _inViewport(ScrollableState list, Rect r) {
  final box = list.context.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return false;
  final vp = MatrixUtils.transformRect(
      box.getTransformTo(null), Offset.zero & box.size);
  return vp.contains(r.center);
}

/// How far a button is away in this direction, or null when it is not there. Flutter looks only straight
/// ahead first, and so it passes over buttons that stand a little beside.
double? wayTo(TraversalDirection way, Rect from, Rect to) {
  // Up and left are down and right in a mirror, and right is down on its side.
  Rect turn(Rect r) => switch (way) {
        TraversalDirection.down => r,
        TraversalDirection.up =>
          Rect.fromLTRB(r.left, -r.bottom, r.right, -r.top),
        TraversalDirection.right =>
          Rect.fromLTRB(r.top, r.left, r.bottom, r.right),
        TraversalDirection.left =>
          Rect.fromLTRB(r.top, -r.right, r.bottom, -r.left),
      };
  final a = turn(from), b = turn(to);
  if (b.center.dy <= a.center.dy + 1) return null;
  final aside =
      math.max(0.0, math.max(b.left - a.right, a.left - b.right));
  final sideways =
      way == TraversalDirection.left || way == TraversalDirection.right;
  final nested = sideways &&
      (from.contains(to.center) && to.width < from.width ||
          to.contains(from.center) && from.width < to.width);
  if (!nested && b.top < a.center.dy) return null;
  if (sideways) {
    // Only what is in the same line.
    if (aside > 8) return null;
  } else if (from.contains(to.center)) {
    // The small button of a card. Up and down go from card to card.
    return null;
  }
  // What is in the same line comes first, and down the next line before the one after it.
  return math.max(0.0, b.top - a.bottom) * (sideways ? 1 : 3) +
      aside * (sideways ? 12 : 0.6) +
      (b.center.dx - a.center.dx).abs() * 0.05;
}

/// Also in a smaller list inside of it.
bool _isIn(ScrollableState list, BuildContext context) {
  for (var s = Scrollable.maybeOf(context);
      s != null;
      s = Scrollable.maybeOf(s.context)) {
    if (s == list) return true;
  }
  return false;
}

/// A notice, such as that there is a new version, lies above the lower corner of the page. The way from
/// button to button leads past it.
bool _isNotice(FocusNode n) =>
    n.context?.findAncestorWidgetOfExactType<FloatingNoticeOverlay>() != null;

/// Where the frame was before it went to a notice.
FocusNode? _beforeNotice;

void _go(TraversalDirection way) {
  final manager = FocusManager.instance;
  final focus = manager.primaryFocus, here = focus?.context;
  if (focus == null || here == null) return;
  if (_slide(here, way)) return;
  final from = focus is FocusScopeNode ? null : _rectOf(focus);
  final layer = _layerOf(here);
  final list = Scrollable.maybeOf(here);
  final down =
      way == TraversalDirection.down || way == TraversalDirection.right;

  final onNotice = _isNotice(focus);
  final notices = <(double, FocusNode, Rect)>[];
  final found = <(double, bool, FocusNode, Rect)>[];
  for (final n in manager.rootScope.descendants) {
    if (n is FocusScopeNode || n == focus) continue;
    if (!n.canRequestFocus || n.skipTraversal || n.context == null) continue;
    if (_isText(n)) continue;
    final r = _rectOf(n);
    if (r == null || _layerOf(n.context!) != layer) continue;
    final isNotice = _isNotice(n);
    if (isNotice && !onNotice) {
      if (_isOpen(n, r)) notices.add((r.top * 4 + r.left, n, r));
      continue;
    }
    // Nothing has the focus yet: the first one on the page.
    final away = from == null ? r.top * 4 + r.left : wayTo(way, from, r);
    if (away == null) continue;
    final sameList = list != null && _isIn(list, n.context!);
    // What lies under a notice is no part of it, though it has the same place.
    found.add((onNotice && !isNotice ? away + 1e4 : away, sameList, n, r));
  }
  found.sort((a, b) => a.$1.compareTo(b.$1));

  // Up and down in a form go from text field to text field. A button inside of one, such as the eye of a
  // password, begins higher than its text and would come first.
  if (from != null &&
      found.isNotEmpty &&
      (way == TraversalDirection.up || way == TraversalDirection.down)) {
    final first = found.first.$4;
    final field = found.indexWhere((f) =>
        (f.$4.center.dy - first.center.dy).abs() < 16 &&
        f.$4.right <= first.left + 8 &&
        f.$4.left < from.right &&
        f.$4.right > from.left &&
        f.$3.context!.findAncestorStateOfType<EditableTextState>() != null);
    if (field > 0) found.insert(0, found.removeAt(field));
  }

  void take(FocusNode n) {
    n.requestFocus();
    final c = n.context;
    if (c != null) {
      Scrollable.ensureVisible(c,
          alignment: 0.5, duration: const Duration(milliseconds: 120));
    }
  }

  // The first press goes to it, and so does the last one before the bar at the bottom.
  notices.sort((a, b) => a.$1.compareTo(b.$1));
  final notice = notices.firstOrNull;
  void toNotice() {
    _beforeNotice = from == null ? null : focus;
    take(notice!.$2);
  }

  if (notice != null &&
      (from == null ||
          way == TraversalDirection.up && from.top >= notice.$3.bottom - 1)) {
    return toNotice();
  }

  // First what is in the same list, also below its edge, and then more of the list.
  final along = list != null &&
      (axisDirectionToAxis(list.axisDirection) == Axis.vertical) ==
          (way == TraversalDirection.up || way == TraversalDirection.down);
  if (along) {
    for (final f in found) {
      if (f.$2 && (!_inViewport(list, f.$4) || _isOpen(f.$3, f.$4))) {
        return take(f.$3);
      }
    }
    final p = list.position;
    // The last line of a chat is where it begins.
    final on = down != axisDirectionIsReversed(list.axisDirection);
    if (on ? p.pixels < p.maxScrollExtent - 1 : p.pixels > p.minScrollExtent + 1) {
      final step = p.viewportDimension * (on ? 0.6 : -0.6);
      p.animateTo(
          (p.pixels + step).clamp(p.minScrollExtent, p.maxScrollExtent),
          duration: const Duration(milliseconds: 150),
          curve: Curves.easeOut);
      return;
    }
  }
  var next = found.firstWhereOrNull((f) => f.$2 || _isOpen(f.$3, f.$4));
  // Below the last field of a form stands its OK, and Cancel before it is nearer.
  if (next != null &&
      way == TraversalDirection.down &&
      layer is CustomAlertDialog &&
      here.findAncestorStateOfType<EditableTextState>() != null) {
    final line = next.$4;
    if (!found.any((f) => f.$4.top >= line.bottom)) {
      next = maxBy(
          found.where((f) => (f.$4.center.dy - line.center.dy).abs() < 8),
          (f) => f.$4.left);
    }
  }
  if (notice != null) {
    final low = notice.$3.bottom - 1;
    if (way == TraversalDirection.right && next == null ||
        way == TraversalDirection.down &&
            from!.top < low &&
            (next == null || next.$4.top >= low)) {
      return toNotice();
    }
  }
  // From there to the left is back.
  final before = _beforeNotice, was = before == null ? null : _rectOf(before);
  if (onNotice &&
      way == TraversalDirection.left &&
      was != null &&
      was.top < from!.bottom &&
      (next == null || !_isNotice(next.$3))) {
    return take(before!);
  }
  if (next != null) return take(next.$3);
  if (layer is RemoteLayer) layer.leave?.call();
}

/// A slider moves with left and right.
bool _slide(BuildContext here, TraversalDirection way) {
  final s = here.findAncestorWidgetOfExactType<Slider>();
  final sign = switch (way) {
    TraversalDirection.right => 1,
    TraversalDirection.left => -1,
    _ => 0
  };
  if (s == null || s.onChanged == null || sign == 0) return false;
  // Not each of two hundred steps wants a press of its own.
  final parts = s.divisions ?? 20;
  final step = (s.max - s.min) / parts * (parts / 40).ceil();
  final to = (s.value + sign * step).clamp(s.min, s.max).toDouble();
  s.onChanged!(to);
  s.onChangeEnd?.call(to);
  return true;
}

// ---- the pointer ----

const _device = 7281;
Timer? _gliding, _holding;
int _view = 0;
Size _screen = Size.zero;

@visibleForTesting
void Function(PointerEvent)? sendPointerInTest;

void _send(PointerEvent e) =>
    (sendPointerInTest ?? GestureBinding.instance.handlePointerEvent)(e);

void _hidePointer() {
  _gliding?.cancel();
  _holding?.cancel();
  final at = _pointer.value;
  if (at == null) return;
  _pointer.value = null;
  _send(PointerRemovedEvent(
      viewId: _view, kind: PointerDeviceKind.mouse, device: _device, position: at));
}

/// Moves it, or scrolls when it is at the edge already.
void _movePointer(Offset by) {
  if (_screen.isEmpty) return;
  final was = _pointer.value;
  if (was == null) {
    final at = _screen.center(Offset.zero);
    _pointer.value = at;
    _send(PointerAddedEvent(
        viewId: _view, kind: PointerDeviceKind.mouse, device: _device, position: at));
    return;
  }
  final to = Offset((was.dx + by.dx).clamp(0, _screen.width - 1),
      (was.dy + by.dy).clamp(0, _screen.height - 1));
  if (to == was) {
    if (by != Offset.zero) _scroll(was, by);
    return;
  }
  _pointer.value = to;
  _send(PointerHoverEvent(
      viewId: _view,
      kind: PointerDeviceKind.mouse,
      device: _device,
      position: to,
      delta: to - was));
}

DateTime _scrolled = DateTime(0);

void _scroll(Offset at, Offset by) {
  final now = DateTime.now();
  if (now.difference(_scrolled).inMilliseconds < 110) return;
  _scrolled = now;
  _send(PointerScrollEvent(
      viewId: _view,
      kind: PointerDeviceKind.mouse,
      device: _device,
      position: at,
      scrollDelta: Offset(by.dx.sign * 64, by.dy.sign * 64)));
}

/// One press is a small step. Held it gets faster.
void _glide(TraversalDirection way, KeyEvent event) {
  if (event is KeyRepeatEvent) return;
  _gliding?.cancel();
  if (event is KeyUpEvent) return;
  final to = switch (way) {
    TraversalDirection.up => const Offset(0, -1),
    TraversalDirection.down => const Offset(0, 1),
    TraversalDirection.left => const Offset(-1, 0),
    TraversalDirection.right => const Offset(1, 0),
  };
  _movePointer(to * 12);
  final since = Stopwatch()..start();
  var last = 0;
  _gliding = Timer.periodic(const Duration(milliseconds: 16), (t) {
    final now = since.elapsedMilliseconds;
    // The remote was put away with the key down, or its end got lost.
    if (now > 8000 || !_withPointer) return t.cancel();
    if (now >= 140) {
      final speed = 260 + 1100 * math.min(1.0, (now - 140) / 1200);
      _movePointer(to * (speed * (now - last) / 1000));
    }
    last = now;
  });
}

/// A press clicks, and holding it is the right button.
void _press(KeyEvent event) {
  if (event is KeyDownEvent) {
    _holding?.cancel();
    _holding = Timer(const Duration(milliseconds: 600), () {
      _holding = null;
      _click(kSecondaryMouseButton);
    });
  } else if (event is KeyUpEvent && _holding != null) {
    _holding!.cancel();
    _holding = null;
    _click(kPrimaryMouseButton);
  }
}

int _clicks = 0;

void _click(int button) {
  if (_pointer.value == null) _movePointer(Offset.zero);
  final at = _pointer.value;
  if (at == null) return;
  final pointer = 0x540000 + ++_clicks;
  _send(PointerDownEvent(
      viewId: _view,
      kind: PointerDeviceKind.mouse,
      device: _device,
      pointer: pointer,
      position: at,
      buttons: button));
  _send(PointerUpEvent(
      viewId: _view,
      kind: PointerDeviceKind.mouse,
      device: _device,
      pointer: pointer,
      position: at));
}

// ---- what one sees of it ----

/// Draws the frame around whatever the remote is on, whichever widget it is, or the pointer.
class RemoteFrame extends StatefulWidget {
  final Widget child;
  const RemoteFrame({super.key, required this.child});

  @override
  State<RemoteFrame> createState() => _RemoteFrameState();
}

class _RemoteFrameState extends State<RemoteFrame> {
  Rect? _at;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_later);
    // A list may move under the frame.
    _timer = Timer.periodic(const Duration(milliseconds: 200), (_) => _look());
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_later);
    _timer?.cancel();
    super.dispose();
  }

  void _later() =>
      WidgetsBinding.instance.addPostFrameCallback((_) => _look());

  void _look() {
    if (!mounted) return;
    _checkSession();
    final at = _withPointer ? null : _place();
    if (at != _at) setState(() => _at = at);
  }

  Rect? _place() {
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null || focus is FocusScopeNode || _inSession) return null;
    final at = _rectOf(focus);
    if (at == null) return null;
    final all = Offset.zero & _screen;
    // Something that only listens to keys may be as big as the page.
    final whole = at.width > all.width * 0.95 && at.height > all.height * 0.6;
    return whole || !at.overlaps(all) ? null : at.inflate(2).intersect(all);
  }

  @override
  Widget build(BuildContext context) {
    _view = View.of(context).viewId;
    _screen = MediaQuery.of(context).size;
    final at = _at;
    final radius = at == null ? 10.0 : math.min(12.0, at.shortestSide / 2);
    return Stack(textDirection: TextDirection.ltr, children: [
      widget.child,
      if (at != null)
        Positioned.fromRect(
          rect: at,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                border: Border.all(color: Glass.of(context).accent, width: 2.5),
              ),
            ),
          ),
        ),
      Positioned.fill(
        child: IgnorePointer(
          child: RepaintBoundary(child: CustomPaint(painter: _Arrow(_pointer))),
        ),
      ),
    ]);
  }
}

class _Arrow extends CustomPainter {
  final ValueNotifier<Offset?> at;
  _Arrow(this.at) : super(repaint: at);

  @override
  void paint(Canvas canvas, Size size) {
    final p = at.value;
    if (p == null) return;
    final arrow = Path()
      ..moveTo(p.dx, p.dy)
      ..relativeLineTo(0, 24)
      ..relativeLineTo(6, -6)
      ..relativeLineTo(4.5, 9)
      ..relativeLineTo(3.8, -1.8)
      ..relativeLineTo(-4.5, -8.7)
      ..relativeLineTo(8.2, 0)
      ..close();
    canvas.drawPath(arrow, Paint()..color = Colors.white);
    canvas.drawPath(
        arrow,
        Paint()
          ..color = Colors.black
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5);
  }

  @override
  bool shouldRepaint(_Arrow old) => old.at != at;
}
