// The LAN bridge: rooms whose devices see each other as if they were on one local network. A device
// can be in several of them at once.

import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../models/lan_model.dart';
import '../../models/link_model.dart';
import '../../models/call_model.dart';
import '../../models/message_model.dart';
import '../../models/platform_model.dart';
import '../../utils/ping.dart';
import 'add_device.dart';
import 'call_view.dart';
import 'device_messages.dart';
import 'device_specs.dart';
import 'dialog.dart';
import 'glass.dart';

class LanBridgeView extends StatelessWidget {
  const LanBridgeView({super.key});

  @override
  Widget build(BuildContext context) => Obx(() {
        final s = lanModel.status.value;
        return s.rooms.isEmpty &&
                s.waiting.isEmpty &&
                s.removed.isEmpty &&
                s.invitations.isEmpty
            ? const _NoRoom()
            : _Rooms(s);
      });
}

class _NoRoom extends StatelessWidget {
  const _NoRoom();

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.hub_rounded, size: 44, color: g.accent),
            const SizedBox(height: 14),
            Text(translate('LAN Bridge'),
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 18, fontWeight: FontWeight.w700, color: g.text)),
            const SizedBox(height: 8),
            Text(translate('lan-bridge-tip'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, height: 1.45, color: g.textDim)),
            const SizedBox(height: 18),
            const _JoinOrCreate(center: true),
          ]),
        ),
      ),
    );
  }
}

class _JoinOrCreate extends StatelessWidget {
  final bool center;
  const _JoinOrCreate({this.center = false});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Obx(() {
      final invCount = lanModel.status.value.invitations.length;
      final join = ElevatedButton(
          onPressed: joinRoomDialog, child: Text(translate('Join a room')));
      final create = OutlinedButton(
          onPressed: createRoomDialog, child: Text(translate('Create a room')));
      final invLabel =
          '${translate('My invitations')}${invCount == 0 ? '' : ' ($invCount)'}';
      final invitations = OutlinedButton.icon(
        onPressed: showMyInvitationsDialog,
        style: invCount > 0
            ? OutlinedButton.styleFrom(
                foregroundColor: g.accent,
                side: BorderSide(color: g.accent),
              )
            : null,
        icon: Icon(Icons.mail_outline_rounded, size: 17),
        label: Text(invLabel),
      );
      if (isMobile) {
        return LayoutBuilder(builder: (_, c) {
          if (c.maxWidth >= 480) {
            return Row(children: [
              Expanded(child: join),
              const SizedBox(width: 10),
              Expanded(child: create),
              const SizedBox(width: 10),
              Expanded(child: invitations),
            ]);
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Expanded(child: join),
                const SizedBox(width: 10),
                Expanded(child: create),
              ]),
              const SizedBox(height: 8),
              invitations,
            ],
          );
        });
      }
      return Wrap(
          spacing: 10,
          runSpacing: 10,
          alignment: center ? WrapAlignment.center : WrapAlignment.start,
          children: [join, create, invitations]);
    });
  }
}

/// Rooms of which only the first line shows.
final _folded = <String>{}.obs;

/// Starts a drag-and-drop reorder only after holding for [delay] (1 second on the room menu button),
/// so normal taps/clicks open the menu immediately while a 1-second hold reorders on both PC and mobile.
class _HoldReorderDragStartListener extends ReorderableDelayedDragStartListener {
  final Duration delay;
  const _HoldReorderDragStartListener({
    required super.child,
    required super.index,
    super.enabled = true,
    this.delay = const Duration(milliseconds: 1000),
  });

  @override
  MultiDragGestureRecognizer createRecognizer() =>
      DelayedMultiDragGestureRecognizer(delay: delay, debugOwner: this);
}

double _lanCardRadius() => isDesktop
    ? concentricRadius(
        outerRadius: kGlassRadius,
        padding: 16,
        outerBorder: 1,
        ownRadius: kGlassRadius,
      )
    : kGlassRadius;

class _Rooms extends StatelessWidget {
  final LanStatus s;
  const _Rooms(this.s);

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return Obx(() {
      final rooms = lanModel.orderedRooms(s.rooms);
      final canReorder = rooms.length > 1;
      return CustomScrollView(
        slivers: [
          SliverPadding(
            padding: EdgeInsets.only(right: isDesktop ? 12 : 0),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const _JoinOrCreate(),
                  if (s.invitations.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 14, left: 4),
                      child: Text(
                          '${translate('My invitations')} (${s.invitations.length})',
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: g.textDim)),
                    ),
                    for (final i in s.invitations)
                      _notice(
                          g,
                          i.room,
                          i.by.isEmpty
                              ? translate('invites-you-tip')
                              : '${i.by} ${translate('invites-you-tip')}',
                          'Accept',
                          () => _accept(i.rid),
                          other: 'Reject',
                          onOther: () =>
                              _do(lanModel.call('refuse', {'rid': i.rid}))),
                  ],
                  for (final MapEntry(key: rid, value: name)
                      in s.removed.entries)
                    _notice(g, name, 'removed-from-room-tip', 'OK',
                        () => _do(lanModel.call('seen-removed', {'rid': rid}))),
                  for (final w in s.waiting)
                    _notice(
                        g,
                        w.invited
                            ? w.room
                            : '${translate('join-waiting')}: ${w.room.isEmpty ? w.target : w.room}',
                        w.invited
                            ? 'invitation-waiting-tip'
                            : 'join-waiting-tip',
                        'Withdraw request',
                        () => _do(lanModel.call(
                            'cancel', {'rid': w.rid, 'target': w.target}))),
                  if (s.state == 'permission' && s.rooms.any(lanModel.isOn))
                    _notice(g, null, 'lan-permission-windows', 'Allow',
                        lanModel.allow),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.only(right: isDesktop ? 12 : 0, bottom: 12),
            sliver: SliverReorderableList(
              itemCount: rooms.length,
              onReorder: (oldIndex, newIndex) =>
                  lanModel.reorderRooms(oldIndex, newIndex, rooms),
              proxyDecorator: (child, index, animation) => AnimatedBuilder(
                animation: animation,
                builder: (context, child) {
                  final t = Curves.easeInOut.transform(animation.value);
                  return Transform.scale(
                    scale: 1.0 + 0.012 * t,
                    child: Material(
                      type: MaterialType.transparency,
                      child: child,
                    ),
                  );
                },
                child: child,
              ),
              itemBuilder: (context, index) {
                final r = rooms[index];
                return Padding(
                  key: ValueKey(r.rid),
                  padding: const EdgeInsets.only(top: 12),
                  child: _Room(
                    r,
                    s,
                    index: index,
                    canReorder: canReorder,
                  ),
                );
              },
            ),
          ),
        ],
      );
    });
  }
}

/// Goes into a room to which another device invited this one.
Future<void> _accept(String rid) async {
  final reply = await lanModel.ask('enter', {'rid': rid});
  final error = LanModel.errorOf(reply);
  if (error != null) {
    showToast(error, timeout: const Duration(seconds: 5));
  } else if (reply['in'] == true) {
    _entered();
  }
}

Widget _notice(Glass g, String? title, String text, String button,
        VoidCallback onPressed,
        {String? other, VoidCallback? onOther}) =>
    Padding(
      padding: const EdgeInsets.only(top: 12),
      child: GlassPanel(
        radius: _lanCardRadius(),
        tint: Glass.busy,
        child: Row(children: [
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                if (title != null)
                  Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: Text(title,
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: g.text))),
                Text(translate(text),
                    style: TextStyle(fontSize: 13, height: 1.4, color: g.text)),
              ])),
          const SizedBox(width: 12),
          if (other != null)
            Padding(
                padding: const EdgeInsets.only(right: 8),
                child: OutlinedButton(
                    onPressed: onOther, child: Text(translate(other)))),
          ElevatedButton(onPressed: onPressed, child: Text(translate(button))),
        ]),
      ),
    );

class _Room extends StatelessWidget {
  final LanRoom r;
  final LanStatus s;
  final int index;
  final bool canReorder;
  const _Room(this.r, this.s, {this.index = 0, this.canReorder = false});

  Future<String?> _call(String op, [Map<String, dynamic> more = const {}]) =>
      lanModel.call(op, {'rid': r.rid, ...more});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final requests = r.requests;
    title(String text, int n) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text('${translate(text)} ($n)',
              style: TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600, color: g.textDim)),
        );
    return GlassPanel(
      radius: _lanCardRadius(),
      padding: const EdgeInsets.only(bottom: 6),
      child: LayoutBuilder(builder: (context, constraints) {
        return Obx(() {
          final folded = _folded.contains(r.rid);
          final entries = _entries();
          // When the window is narrowed so all room actions cannot stay on one line,
          // move them cleanly into the left-of-title menu button just like on mobile.
          final compactRoom = isMobile ||
              !_roomActionsFitOneLine(context, entries, constraints.maxWidth);
          // A phone has every button of a member in its ⋮ menu, so that the name and the latency are never
          // squeezed. Tablets, TVs and computers show them all.
          final compactMember = isMobile && constraints.maxWidth < 540;
          final memberOrder = lanModel.memberOrderOf(r.rid);
          final ordered = lanModel.orderedMembers(r);
          final selfMembers = ordered.where((m) => m.me).toList();
          final otherMembers = ordered.where((m) => !m.me).toList();
          final showManualHandles =
              memberOrder.mode == LanRoomSort.custom && otherMembers.length > 1;
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _header(context, g, s.rooms.length > 1, folded, compactRoom),
            CallStrip(CallPlace.room(r.rid)),
            if (!folded) ...[
              if (!compactRoom) _actions(g, entries),
              if (!lanModel.isOn(r) &&
                  (s.rooms.length <= 1 || lanModel.vpnInPlace.value))
                Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                    child: Text(
                        lanModel.vpnInPlace.value
                            ? '${translate('lan-vpn-took-over')} ${translate('lan-off-tip')}'
                            : translate(
                                isAndroid ? 'lan-off-android' : 'lan-off-tip'),
                        style: TextStyle(
                            fontSize: 13,
                            height: 1.4,
                            fontWeight: lanModel.vpnInPlace.value
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color:
                                lanModel.vpnInPlace.value ? g.text : g.textDim))),
              if (requests.isNotEmpty) ...[
                title('Requests', requests.length),
                ..._rows(g, [for (final q in requests) _request(g, q)]),
              ],
              title('Members', ordered.length),
              ..._rows(g, [
                for (final m in selfMembers)
                  _member(context, g, m, compactMember: compactMember),
              ]),
              if (selfMembers.isNotEmpty && otherMembers.isNotEmpty)
                Divider(
                    height: 1,
                    thickness: 1,
                    indent: 16,
                    endIndent: 16,
                    color: g.hairline),
              if (otherMembers.length > 1)
                ReorderableListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  buildDefaultDragHandles: false,
                  onReorder: (oldIndex, newIndex) => lanModel.reorderMembers(
                      r.rid, oldIndex, newIndex, otherMembers),
                  proxyDecorator: (child, _, animation) => AnimatedBuilder(
                    animation: animation,
                    builder: (context, child) {
                      final t = Curves.easeInOut.transform(animation.value);
                      return Transform.scale(
                        scale: 1.0 + 0.01 * t,
                        child: Material(
                          type: MaterialType.transparency,
                          child: child,
                        ),
                      );
                    },
                    child: child,
                  ),
                  itemCount: otherMembers.length,
                  itemBuilder: (context, idx) {
                    final m = otherMembers[idx];
                    final row = _member(
                      context,
                      g,
                      m,
                      reorderIndex: idx,
                      showDragHandle: showManualHandles,
                      compactMember: compactMember,
                    );
                    return Column(
                      key: ValueKey('lan-member-${r.rid}-${m.id}'),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (idx > 0)
                          Divider(
                              height: 1,
                              thickness: 1,
                              indent: 16,
                              endIndent: 16,
                              color: g.hairline),
                        row,
                      ],
                    );
                  },
                )
              else
                ..._rows(g, [
                  for (final m in otherMembers)
                    _member(context, g, m, compactMember: compactMember),
                ]),
            ]
          ]);
        });
      }),
    );
  }

  List<Widget> _rows(Glass g, List<Widget> rows) => [
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0)
            Divider(
                height: 1,
                thickness: 1,
                indent: 16,
                endIndent: 16,
                color: g.hairline),
          rows[i],
        ]
      ];

  (Color, String) _state(Glass g) {
    if (!lanModel.isOn(r)) return (g.textDim, 'Off');
    switch (r.state) {
      case 'on':
        return r.nodes.isEmpty && r.members.length > 1
            ? (Glass.busy, 'lan-alone')
            : (Glass.online, 'lan-on');
      case 'permission':
        return (Glass.busy, 'lan-needs-permission');
      case 'error':
        return (Glass.error, 'lan-failed');
      default:
        return (Glass.busy, 'lan-starting');
    }
  }

  Widget _header(BuildContext context, Glass g, bool many, bool folded,
      bool compactRoom) {
    final (color, text) = _state(g);
    final unread = lanModel.unread[r.rid] ?? 0;
    toggleFold() => folded ? _folded.remove(r.rid) : _folded.add(r.rid);
    final headerTitle = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          CallDot(() => [CallPlace.room(r.rid)]),
          // What waits inside, while it does not show.
          if (folded && (unread > 0 || r.requests.isNotEmpty))
            Padding(padding: const EdgeInsets.only(right: 7), child: _dot()),
          Flexible(
              child: Text(r.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: g.text))),
          const SizedBox(width: 4),
          GlassIconButton(
              icon: Icons.edit_rounded,
              iconSize: 16,
              tooltip: translate('Rename'),
              onPressed: () => _nameDialog('Room name', r.name,
                  (n) => _call('rename-room', {'room': n}))),
        ]),
        const SizedBox(height: 4),
        Row(children: [
          Container(
              width: 8,
              height: 8,
              decoration:
                  BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 7),
          Flexible(
              child: Text(translate(text),
                  style: TextStyle(fontSize: 13, color: g.textDim))),
        ]),
      ],
    );
    final menuBtn = _roomMenuButton(g, compactRoom: compactRoom);
    return InkWell(
      hoverColor: Colors.transparent,
      onTap: toggleFold,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 14, 10),
        child: Row(children: [
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: canReorder
                ? _HoldReorderDragStartListener(
                    index: index,
                    delay: const Duration(milliseconds: 1000),
                    child: menuBtn,
                  )
                : menuBtn,
          ),
          Expanded(child: headerTitle),
          Padding(
              padding: const EdgeInsets.only(right: 6),
              child: GlassIconButton(
                  icon: folded
                      ? Icons.chevron_right_rounded
                      : Icons.expand_more_rounded,
                  iconSize: 22,
                  size: 34,
                  tooltip: translate(folded ? 'Expand' : 'Collapse'),
                  onPressed: toggleFold)),
          GlassSwitch(
              value: lanModel.isOn(r), onChanged: (v) => _switch(r.rid, v)),
        ]),
      ),
    );
  }

  Widget _dot() => Container(
      width: 8,
      height: 8,
      decoration:
          const BoxDecoration(color: Glass.error, shape: BoxShape.circle));

  /// What can be done with the room. The chat comes first, the way out last.
  List<(IconData, String, VoidCallback)> _entries() {
    final unread = lanModel.unread[r.rid] ?? 0;
    final reqCount = r.requests.length;
    return [
      (
        Icons.forum_outlined,
        '${translate('Room chat')}${unread == 0 ? '' : ' ($unread)'}',
        () => showRoomChat(r.rid)
      ),
      (
        Icons.person_add_alt_1_outlined,
        '${translate('Requests')}${reqCount == 0 ? '' : ' ($reqCount)'}',
        () => showRoomRequests(r.rid)
      ),
      (
        Icons.link_rounded,
        translate('Invite someone'),
        () async {
          await Clipboard.setData(
              ClipboardData(text: await lanModel.makeInvite(r.rid)));
          showToast(translate('invite-copied'),
              timeout: const Duration(seconds: 7));
        }
      ),
      (
        Icons.add_rounded,
        translate('Invite devices'),
        () => inviteDevicesDialog(r)
      ),
      if (isMobile)
        (
          Icons.sort_rounded,
          translate('Sorting'),
          () => showMemberSortDialog(r.rid)
        ),
      (
        Icons.password_rounded,
        translate('Change password'),
        () => _passwordDialog(_call)
      ),
      (
        r.discoverable
            ? Icons.visibility_outlined
            : Icons.visibility_off_outlined,
        translate(
            r.discoverable ? 'room-discoverable-on' : 'room-discoverable-off'),
        () async {
          final next = !r.discoverable;
          final err = await _call('discoverable', {'on': next});
          if (err != null) {
            showToast(err, timeout: const Duration(seconds: 5));
          } else {
            showToast(
                translate(next
                    ? 'room-discoverable-enabled-tip'
                    : 'room-discoverable-disabled-tip'),
                timeout: const Duration(seconds: 5));
          }
        }
      ),
      (
        Icons.logout_rounded,
        translate('Leave room'),
        () => deleteConfirmDialog(
            () => _do(_call('leave')), '${translate('Leave room')}: ${r.name}')
      ),
    ];
  }

  bool _roomActionsFitOneLine(
    BuildContext context,
    List<(IconData, String, VoidCallback)> entries,
    double maxWidth,
  ) {
    if (!maxWidth.isFinite) return true;
    final textScaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    double total = 32.0 + (entries.isEmpty ? 0 : (entries.length - 1) * 8.0);
    for (var i = 0; i < entries.length; i++) {
      final painter = TextPainter(
        text: TextSpan(
          text: entries[i].$2,
          style: TextStyle(
            fontSize: 13,
            fontWeight: i == 0 ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
        maxLines: 1,
        textDirection: direction,
        textScaler: textScaler,
      )..layout();
      total += 50.0 + painter.width;
    }
    return total <= maxWidth;
  }

  Widget _actions(Glass g, List<(IconData, String, VoidCallback)> entries) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Wrap(spacing: 8, runSpacing: 8, children: [
          for (final (i, (icon, text, onPressed)) in entries.indexed)
            _action(g, icon, text, onPressed,
                strong: i == 0 || (i == 1 && r.requests.isNotEmpty),
                signs: _signs(i)),
        ]),
      );

  /// Unified left-of-title room menu button with strictly clipped concentric rounded corners.
  /// - Wide desktop: shows member Sorting dropdown (`Katılma Zamanı`, `Alfabetik`, `Manuel`).
  /// - Narrowed desktop: shows all collapsed room actions + member Sorting dropdown cleanly inside.
  /// - Mobile: shows all room actions including `Sıralama` (which opens the themed sorting popup).
  Widget _roomMenuButton(Glass g, {required bool compactRoom}) {
    final radius = concentricRadius(
      outerRadius: _lanCardRadius(),
      padding: 14,
      outerBorder: 1,
      ownRadius: kGlassControlRadius,
    );
    final size = isMobile ? 38.0 : 34.0;
    final iconSize = isMobile ? 20.0 : 18.0;
    final showBadge = compactRoom &&
        ((lanModel.unread[r.rid] ?? 0) > 0 || r.requests.isNotEmpty);

    Widget clippedMenu(Widget popup) => Stack(
          clipBehavior: Clip.none,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(radius),
              child: Material(
                color: g.control,
                borderRadius: BorderRadius.circular(radius),
                clipBehavior: Clip.antiAlias,
                child: popup,
              ),
            ),
            if (showBadge) Positioned(right: -1, top: -1, child: _dot()),
          ],
        );

    final iconBox = SizedBox(
      width: size,
      height: size,
      child: Center(
        child: Icon(Icons.menu_rounded, size: iconSize, color: g.text),
      ),
    );

    if (isMobile) {
      final entries = _entries();
      return clippedMenu(_popup(g, entries, iconBox, signs: _signs));
    }

    final pref = lanModel.memberOrderOf(r.rid);
    final entries = compactRoom ? _entries() : const <(IconData, String, VoidCallback)>[];

    PopupMenuItem<Object> sortChoice(
        LanRoomSort mode, String label, IconData icon) {
      final active = pref.mode == mode;
      final color = active ? g.accent : g.text;
      return PopupMenuItem<Object>(
        value: mode,
        height: 36,
        child: Row(children: [
          Icon(icon, size: 17, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              translate(label),
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: color,
              ),
            ),
          ),
          if (active && mode != LanRoomSort.custom)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Icon(
                pref.asc
                    ? Icons.arrow_upward_rounded
                    : Icons.arrow_downward_rounded,
                size: 15,
                color: g.accent,
              ),
            )
          else if (active)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Icon(Icons.check_rounded, size: 16, color: g.accent),
            ),
        ]),
      );
    }

    return clippedMenu(
      PopupMenuButton<Object>(
        tooltip: compactRoom ? translate('More') : translate('Sorting'),
        padding: EdgeInsets.zero,
        position: PopupMenuPosition.under,
        onSelected: (val) {
          if (val is LanRoomSort) {
            lanModel.selectMemberSort(r.rid, val, r);
          } else if (val is int && val >= 0 && val < entries.length) {
            entries[val].$3();
          }
        },
        itemBuilder: (_) => [
          if (compactRoom) ...[
            for (final (i, (icon, text, _)) in entries.indexed)
              PopupMenuItem<Object>(
                value: i,
                height: 38,
                child: Row(children: [
                  ..._signs(i),
                  Icon(icon,
                      size: 18,
                      color: i == entries.length - 1 ? Glass.error : g.textDim),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      text,
                      style: TextStyle(
                        fontSize: 13.5,
                        color: i == entries.length - 1 ? Glass.error : g.text,
                      ),
                    ),
                  ),
                ]),
              ),
            const PopupMenuDivider(height: 10),
          ],
          PopupMenuItem<Object>(
            enabled: false,
            height: 28,
            child: Row(children: [
              Icon(Icons.sort_rounded, size: 15, color: g.textDim),
              const SizedBox(width: 7),
              Text(
                translate('Sorting'),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: g.textDim,
                ),
              ),
            ]),
          ),
          sortChoice(LanRoomSort.joined, 'Join time', Icons.schedule_rounded),
          sortChoice(LanRoomSort.alphabetical, 'Alphabetical',
              Icons.sort_by_alpha_rounded),
          sortChoice(LanRoomSort.custom, 'Manual', Icons.drag_indicator_rounded),
        ],
        child: iconBox,
      ),
    );
  }

  /// [entries] in a menu that opens under [button]. The last one is the one to be careful with.
  /// Unless there is none like that ([careful]).
  Widget _popup(Glass g, List<(IconData, String, VoidCallback)> entries,
          Widget button,
          {List<Widget> Function(int)? signs, bool careful = true}) =>
      PopupMenuButton<int>(
        tooltip: translate('More'),
        padding: EdgeInsets.zero,
        position: PopupMenuPosition.under,
        onSelected: (i) => entries[i].$3(),
        itemBuilder: (_) => [
          for (final (i, (icon, text, _)) in entries.indexed)
            PopupMenuItem(
                value: i,
                child: Row(children: [
                  ...?signs?.call(i),
                  Icon(icon,
                      size: 20,
                      color: careful && i == entries.length - 1 ? Glass.error : g.textDim),
                  const SizedBox(width: 12),
                  Flexible(
                      child: Text(text,
                          style: TextStyle(
                              fontSize: 14,
                              color: careful && i == entries.length - 1
                                  ? Glass.error
                                  : g.text))),
                ])),
        ],
        child: button,
      );

  /// Before the chat: there is a call, and something new to read. Before the requests: somebody waits.
  List<Widget> _signs(int entry) => [
        if (entry == 0) CallDot(() => [CallPlace.room(r.rid)], size: 8),
        if (entry == 0 && (lanModel.unread[r.rid] ?? 0) > 0 ||
            entry == 1 && r.requests.isNotEmpty)
          Padding(padding: const EdgeInsets.only(right: 7), child: _dot()),
      ];

  Widget _action(Glass g, IconData icon, String text, VoidCallback onPressed,
          {bool strong = false, List<Widget> signs = const []}) {
    final radius = concentricRadius(
      outerRadius: _lanCardRadius(),
      padding: 16,
      outerBorder: 1,
      ownRadius: kGlassControlRadius,
    );
    return Material(
      color: strong ? g.accent.withOpacity(0.16) : g.control,
      borderRadius: BorderRadius.circular(radius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        hoverColor: g.control,
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            ...signs,
            Icon(icon, size: 17, color: strong ? g.accent : g.text),
            const SizedBox(width: 7),
            Text(text,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
                    color: strong ? g.accent : g.text)),
          ]),
        ),
      ),
    );
  }

  Widget _request(Glass g, LanRequest q) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 10, 8),
        child: Row(children: [
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                _twoLines(g, q.name, q.device),
                if (q.other) const RequestWarning(),
              ])),
          GlassIconButton(
              icon: Icons.close_rounded,
              filled: true,
              tooltip: translate('Reject'),
              onPressed: () => _do(_call('reject', {'request': q.id}))),
          const SizedBox(width: 6),
          GlassIconButton(
              icon: Icons.check_rounded,
              filled: true,
              color: Glass.online,
              tooltip: translate('Accept'),
              onPressed: () => acceptRequest(r.rid, q)),
        ]),
      );

  Widget _twoLines(Glass g, String a, String b) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(a,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 14, fontWeight: FontWeight.w600, color: g.text)),
        const SizedBox(height: 2),
        Text(b,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, color: g.textDim)),
      ]);

  Widget _member(
    BuildContext context,
    Glass g,
    LanMember m, {
    int? reorderIndex,
    bool showDragHandle = false,
    bool compactMember = false,
  }) {
    final node = r.nodes[m.ip];
    final known = linkModel.status.device(m.device);
    final how = m.me
        ? '${translate('This device')}${lanModel.isOn(r) ? '' : ' · ${translate('Off')}'}'
        : node == null
            ? translate(r.isOnline(m) ? 'Online' : 'Offline')
            : '${translate(node.isDirect(m) ? 'direct-connection' : 'through-relay')} · ${node.ms} ms';
    final other = !m.me && (m.device.isNotEmpty || m.node.isNotEmpty);
    final hasDeviceId = !m.me && m.device.isNotEmpty;
    ping() => pingDevice(
          id: m.device,
          node: m.node,
          name: m.name,
          ip: m.ip,
        );
    info() => showDeviceSpecs(
        id: m.device, node: m.node, name: m.name, me: m.me);
    rename() => _nameDialog('Name', m.name,
        (n) => _call('rename-member', {'member': m.id, 'new-name': n}));
    kick() => _confirm('${translate('Remove from room')}: ${m.name}',
        'kick-tip', () => _do(_call('kick', {'member': m.id})));
    final canAdd = hasDeviceId && (known == null || !known.listed);
    final add = (
      Icons.add_to_queue_rounded,
      translate('Add to devices'),
      () => addToDevices(m.device)
    );
    final talk = [
      if (m.me || other) (Icons.info_outline_rounded, translate('Info'), info),
      if (other) (Icons.network_ping_rounded, translate('Send ping'), ping),
      if (hasDeviceId)
        (
          Icons.chat_bubble_outline_rounded,
          translate('Send message'),
          () => _write(m)
        ),
    ];
    final open = [
      if (hasDeviceId) ...[
        (
          Icons.desktop_windows_outlined,
          translate('Connect'),
          () => connect(context, m.device)
        ),
        (
          Icons.drive_file_move_outlined,
          translate('Transfer file'),
          () => connect(context, m.device, isFileTransfer: true)
        ),
      ],
    ];
    final change = [
      (Icons.edit_rounded, translate('Rename'), rename),
      if (!m.me)
        (Icons.person_remove_rounded, translate('Remove from room'), kick),
    ];
    final address = Tooltip(
      message: translate('Copy to clipboard'),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        hoverColor: g.control,
        onTap: () {
          Clipboard.setData(ClipboardData(text: m.ip));
          showToast(translate('Copied'));
        },
        child: Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(m.ip,
              style: TextStyle(
                  fontSize: 13,
                  color: g.text,
                  fontFeatures: const [FontFeature.tabularFigures()])),
        ),
      ),
    );
    final memberDragHandle = showDragHandle && reorderIndex != null
        ? ReorderableDragStartListener(
            index: reorderIndex,
            child: Tooltip(
              message: translate('Drag to reorder'),
              child: MouseRegion(
                cursor: SystemMouseCursors.grab,
                child: Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Icon(Icons.drag_indicator_rounded,
                      size: 17, color: g.textDim.withOpacity(0.75)),
                ),
              ),
            ),
          )
        : null;
    Widget who = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [_twoLines(g, m.name, how), address]);
    if (reorderIndex != null) {
      who = _HoldReorderDragStartListener(
          index: reorderIndex,
          delay: const Duration(milliseconds: 500),
          child: isMobile
              ? who
              : MouseRegion(cursor: SystemMouseCursors.grab, child: who));
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 10, 8),
      child: Row(children: [
        if (memberDragHandle != null) memberDragHandle,
        Container(
            width: 9,
            height: 9,
            decoration: BoxDecoration(
                color:
                    r.isOnline(m) ? Glass.online : g.textDim.withOpacity(0.55),
                shape: BoxShape.circle)),
        const SizedBox(width: 10),
        Expanded(child: who),
        if (hasDeviceId && m.node.isNotEmpty)
          CallDot(() => [CallPlace.device(m.node)],
              margin: const EdgeInsets.symmetric(horizontal: 4), size: 8),
        if (compactMember)
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Material(
              type: MaterialType.transparency,
              child: _popup(
                  g,
                  [...open, ...talk, if (canAdd) add, ...change],
                  careful: !m.me,
                  SizedBox(
                      width: 32,
                      height: 36,
                      child: Icon(Icons.more_vert_rounded,
                          size: 20, color: g.textDim))),
            ),
          )
        else
          for (final (icon, text, action) in [
            if (canAdd) add,
            ...talk,
            ...open,
            ...change
          ])
            GlassIconButton(
                icon: icon,
                size: 32,
                iconSize: isMobile ? 17.5 : 17,
                tooltip: text,
                onPressed: action),
      ]),
    );
  }

  /// The members may write to each other, also when there was no session between them yet.
  Future<void> _write(LanMember m) async {
    if (linkModel.status.device(m.device) == null) {
      final error = await _call('know', {'member': m.id});
      if (error != null) return showToast(error);
      await linkModel.refresh();
    }
    showDeviceMessages(m.device);
  }
}

/// Asks first where that would end another VPN of the phone.
Future<void> _turnOn(Future<String?> Function() action) async {
  if (await lanModel.otherVpn()) {
    _confirm('LAN Bridge', 'lan-other-vpn', () => _do(action()));
  } else {
    await _do(action());
  }
}

Future<void> _switch(String rid, bool v) =>
    v ? _turnOn(() => lanModel.setOn(rid, true)) : _do(lanModel.setOn(rid, v));

/// Whoever enters a room wants its network. The system asks for the permission that it needs.
void _entered() => _turnOn(lanModel.turnOn);

Future<void> _do(Future<String?> action) async {
  final error = await action;
  if (error != null) showToast(error, timeout: const Duration(seconds: 5));
}

void _confirm(String title, String text, Future<void> Function() onOk) {
  gFFI.dialogManager.show((setState, close, context) {
    submit() {
      close();
      onOk();
    }

    return CustomAlertDialog(
      title: Text(translate(title)),
      contentBoxConstraints: const BoxConstraints(maxWidth: 420),
      content: Text(translate(text),
          style: const TextStyle(fontSize: 14, height: 1.45)),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        dialogButton('OK', onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}

class _Field {
  final String label;
  final String? hint;
  final bool secret;
  final TextEditingController text;
  void Function(String)? onChanged;

  /// Whether a password shows as dots, until the user wants to see it.
  bool hidden = true;

  /// Another password that has to be the same. Whoever sees that one needs no second try.
  final _Field? same;
  _Field(this.label,
      {this.hint, this.secret = false, this.same, String initial = ''})
      : text = TextEditingController(text: initial);

  bool get shows => same == null || same!.hidden;
}

/// A few text fields. `submit` returns an error message, or null when it is done.
void _form(String title, String tip, List<_Field> fields,
    Future<String?> Function() submit) {
  String? error;
  var busy = false;
  gFFI.dialogManager.show((setState, close, context) {
    go() async {
      setState(() {
        busy = true;
        error = null;
      });
      final e = await submit();
      if (e == null) {
        close();
      } else {
        setState(() {
          busy = false;
          error = e;
        });
      }
    }

    return CustomAlertDialog(
      title: Text(translate(title)),
      contentBoxConstraints: const BoxConstraints(minWidth: 380, maxWidth: 420),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (tip.isNotEmpty)
            Text(translate(tip),
                style: TextStyle(
                    fontSize: 13,
                    height: 1.4,
                    color: Glass.of(context).textDim)),
          for (final f in fields)
            if (f.shows) ..._field(f, busy, f == fields.first, go, setState),
          _errorAndProgress(error, busy),
        ],
      ),
      actions: [
        dialogButton('Cancel', onPressed: busy ? null : close, isOutline: true),
        dialogButton('OK', onPressed: busy ? null : go),
      ],
      onSubmit: busy ? null : go,
      onCancel: busy ? null : close,
    );
  });
}

List<Widget> _field(_Field f, bool busy, bool focus, VoidCallback onSubmit,
        void Function(VoidCallback) setState) =>
    [
      Padding(
          padding: const EdgeInsets.only(bottom: 6, top: 14),
          child: Text(translate(f.label),
              style:
                  const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
      TextField(
        controller: f.text,
        autofocus: focus && isDesktop,
        enabled: !busy,
        obscureText: f.secret && f.hidden,
        onChanged: f.onChanged,
        onSubmitted: (_) => onSubmit(),
        decoration: InputDecoration(
            hintText: f.hint == null ? null : translate(f.hint!),
            suffixIcon: !f.secret || f.same != null
                ? null
                : Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: GlassIconButton(
                        icon: f.hidden
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        tooltip: translate(
                            f.hidden ? 'Show password' : 'Hide password'),
                        onPressed: () => setState(() => f.hidden = !f.hidden))),
            suffixIconConstraints: const BoxConstraints()),
      ).workaroundFreezeLinuxMint(),
    ];

Widget _errorAndProgress(String? error, bool busy) => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: busy
          ? const LinearProgressIndicator()
          : Text(error ?? '',
              style: const TextStyle(fontSize: 13, color: Glass.error)),
    );

void _nameDialog(
    String label, String current, Future<String?> Function(String) save) {
  final f = _Field(label, initial: current);
  _form('Rename', '', [f], () async {
    final name = f.text.text.trim();
    return name == current ? null : await save(name);
  });
}

void _passwordDialog(
    Future<String?> Function(String, [Map<String, dynamic>]) call) {
  final a = _Field('New password', hint: 'room-password-rule', secret: true);
  final b = _Field('Confirmation', secret: true, same: a);
  _form('Change password', 'room-password-tip', [a, b], () async {
    if (b.shows && a.text.text != b.text.text) {
      return translate('The confirmation is not identical.');
    }
    return await call('password', {'password': a.text.text});
  });
}

void createRoomDialog() {
  final name = _Field('Room name');
  final password =
      _Field('Room password', hint: 'room-password-rule', secret: true);
  _form('Create a room', 'create-room-tip', [name, password], () async {
    final reply = await lanModel.ask(
        'create', {'room': name.text.text, 'password': password.text.text});
    final error = LanModel.errorOf(reply);
    if (error == null) _entered();
    if (error == null && reply['joined'] == true) {
      showToast(translate('joined-room-tip'),
          timeout: const Duration(seconds: 5));
    }
    return error;
  });
}

void showMyInvitationsDialog() {
  gFFI.dialogManager.show((setState, close, context) {
    final g = Glass.of(context);
    return CustomAlertDialog(
      title: Text(translate('My invitations')),
      contentBoxConstraints: const BoxConstraints(minWidth: 380, maxWidth: 440),
      content: Obx(() {
        final invitations = lanModel.status.value.invitations;
        if (invitations.isEmpty) {
          return Text(translate('no-room-invitations'),
              style: TextStyle(fontSize: 14, height: 1.45, color: g.textDim));
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var idx = 0; idx < invitations.length; idx++) ...[
              if (idx > 0)
                Divider(height: 16, thickness: 1, color: g.hairline),
              Row(children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(invitations[idx].room,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: g.text)),
                      const SizedBox(height: 2),
                      Text(
                          invitations[idx].by.isEmpty
                              ? translate('invites-you-tip')
                              : '${invitations[idx].by} ${translate('invites-you-tip')}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, color: g.textDim)),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                GlassIconButton(
                    icon: Icons.close_rounded,
                    filled: true,
                    tooltip: translate('Reject'),
                    onPressed: () => _do(lanModel
                        .call('refuse', {'rid': invitations[idx].rid}))),
                const SizedBox(width: 6),
                GlassIconButton(
                    icon: Icons.check_rounded,
                    filled: true,
                    color: Glass.online,
                    tooltip: translate('Accept'),
                    onPressed: () async {
                      final rid = invitations[idx].rid;
                      if (invitations.length <= 1) close();
                      await _accept(rid);
                    }),
              ]),
            ],
          ],
        );
      }),
      actions: [
        dialogButton('Close', onPressed: close, isOutline: true),
      ],
      onCancel: close,
    );
  });
}

void inviteDeviceToRoomDialog(String deviceId, String displayName) {
  final rooms = lanModel.orderedRooms(lanModel.status.value.rooms);
  if (rooms.isEmpty) return;
  String canonicalId(String id) =>
      id.replaceAll(RegExp(r'\s+'), '').toLowerCase();
  final targetCanon = canonicalId(deviceId);
  bool alreadyIn(LanRoom r) =>
      r.members.any((m) => canonicalId(m.device) == targetCanon);
  final available = rooms.where((r) => !alreadyIn(r)).toList();
  final chosen = <String>{if (available.length == 1) available.first.rid};
  String? error;
  var busy = false;
  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      if (chosen.isEmpty) return;
      setState(() {
        busy = true;
        error = null;
      });
      for (final rid in chosen.toList()) {
        final e =
            await lanModel.call('invite', {'rid': rid, 'target': deviceId});
        if (e != null) {
          setState(() {
            busy = false;
            error = e;
          });
          return;
        }
        chosen.remove(rid);
      }
      close();
      showToast(translate('invitation-sent'),
          timeout: const Duration(seconds: 5));
    }

    return CustomAlertDialog(
      title: Text(translate('Invite to LAN room')),
      contentBoxConstraints: const BoxConstraints(minWidth: 380, maxWidth: 420),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
              displayName.isEmpty
                  ? translate(available.isEmpty
                      ? 'all-rooms-already-joined'
                      : 'invite-device-room-tip')
                  : '$displayName · ${translate(available.isEmpty ? 'all-rooms-already-joined' : 'invite-device-room-tip')}',
              style: TextStyle(
                  fontSize: 13, height: 1.4, color: Glass.of(context).textDim)),
          const SizedBox(height: 8),
          for (final r in rooms)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: alreadyIn(r) || chosen.contains(r.rid),
              onChanged: busy || alreadyIn(r)
                  ? null
                  : (v) => setState(() =>
                      v == true ? chosen.add(r.rid) : chosen.remove(r.rid)),
              title: Text(r.name,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: alreadyIn(r)
                  ? Text(translate('Already in this room'))
                  : null,
            ),
          _errorAndProgress(error, busy),
        ],
      ),
      actions: [
        dialogButton('Cancel', onPressed: busy ? null : close, isOutline: true),
        if (available.isNotEmpty)
          dialogButton('Invite',
              onPressed: busy || chosen.isEmpty ? null : submit),
      ],
      onSubmit: busy || available.isEmpty || chosen.isEmpty ? null : submit,
      onCancel: busy ? null : close,
    );
  });
}

/// Under a request that uses the name or the ID of another device.
class RequestWarning extends StatelessWidget {
  const RequestWarning({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 4, right: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.warning_amber_rounded, size: 15, color: Glass.error),
          const SizedBox(width: 5),
          Expanded(
              child: Text(translate('request-other-device'),
                  style: const TextStyle(
                      fontSize: 12.5, height: 1.3, color: Glass.error))),
        ]),
      );
}

/// Whoever looks like somebody else gets in only after a second question.
void acceptRequest(String rid, LanRequest q) {
  accept() => _do(lanModel.call('accept', {'rid': rid, 'request': q.id}));
  if (q.other) {
    _confirm('${translate('Accept')}: ${q.name}', 'request-other-device-tip',
        accept);
  } else {
    accept();
  }
}

void showRoomRequests(String rid) {
  gFFI.dialogManager.show((setState, close, context) {
    final g = Glass.of(context);
    return CustomAlertDialog(
      title: Text(translate('Requests')),
      contentBoxConstraints: const BoxConstraints(minWidth: 380, maxWidth: 440),
      content: Obx(() {
        final room = lanModel.status.value.room(rid);
        final requests = room?.requests ?? const <LanRequest>[];
        if (requests.isEmpty) {
          return Text(translate('no-room-requests'),
              style: TextStyle(fontSize: 14, height: 1.45, color: g.textDim));
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < requests.length; i++) ...[
              if (i > 0)
                Divider(height: 16, thickness: 1, color: g.hairline),
              Row(children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(requests[i].name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: g.text)),
                      const SizedBox(height: 2),
                      Text(requests[i].device,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, color: g.textDim)),
                      if (requests[i].other) const RequestWarning(),
                    ],
                  ),
                ),
                GlassIconButton(
                    icon: Icons.close_rounded,
                    filled: true,
                    tooltip: translate('Reject'),
                    onPressed: () => _do(lanModel
                        .call('reject', {'rid': rid, 'request': requests[i].id}))),
                const SizedBox(width: 6),
                GlassIconButton(
                    icon: Icons.check_rounded,
                    filled: true,
                    color: Glass.online,
                    tooltip: translate('Accept'),
                    onPressed: () => acceptRequest(rid, requests[i])),
              ]),
            ],
          ],
        );
      }),
      actions: [
        dialogButton('Close', onPressed: close, isOutline: true),
      ],
      onCancel: close,
    );
  });
}

void joinRoomDialog() {
  final name = _Field('Room name', hint: 'invitation-tip');
  final password = _Field('Room password',
      hint: 'room-password-optional-hint', secret: true);
  final id = _Field('ID of a member', hint: 'member-id-tip');
  var byId = false;
  var busy = false;
  String? error;
  // The device with that ID is in several rooms: id and name of each.
  var rooms = <(String, String)>[];
  var chosen = '';
  gFFI.dialogManager.show((setState, close, context) {
    // An invitation says where the room is, and its name.
    name.onChanged = (text) async {
      if (!text.trim().startsWith(LanModel.invitation)) return;
      final room = await lanModel.readInvite(text);
      setState(() {
        error = room == null ? translate('Davet geçersiz') : null;
        if (room != null) name.text.text = room;
      });
    };
    password.onChanged = (_) => setState(() {});

    submit() async {
      setState(() {
        busy = true;
        error = null;
      });
      final reply = byId
          ? await lanModel.ask('ask',
              {'target': id.text.text.replaceAll(' ', ''), 'rid': chosen})
          : await lanModel.ask(
              'join', {'room': name.text.text, 'password': password.text.text});
      final e = LanModel.errorOf(reply);
      if (e == null && reply['choose'] is List) {
        setState(() {
          busy = false;
          rooms = [
            for (final r in reply['choose']) ('${r['rid']}', '${r['name']}')
          ];
          chosen = rooms.first.$1;
        });
      } else if (e == null) {
        close();
        if (reply['requested'] == true) {
          showToast(translate('join-request-sent'),
              timeout: const Duration(seconds: 5));
        } else if (!byId) {
          _entered();
        }
      } else {
        setState(() {
          busy = false;
          error = e;
        });
      }
    }

    final wantsRequest = byId || password.text.text.isEmpty;

    return CustomAlertDialog(
      title: Text(translate('Join a room')),
      contentBoxConstraints: const BoxConstraints(minWidth: 380, maxWidth: 420),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GlassSegmented<bool>(
              options: {
                false: translate('Name and password'),
                true: translate('With an ID')
              },
              selected: byId,
              onChanged: busy
                  ? null
                  : (v) => setState(() {
                        byId = v;
                        rooms = [];
                        chosen = '';
                      })),
          Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                  translate(rooms.isNotEmpty
                      ? 'which-room-tip'
                      : (byId ? 'join-by-id-tip' : 'join-room-tip')),
                  style: TextStyle(
                      fontSize: 13,
                      height: 1.4,
                      color: Glass.of(context).textDim))),
          for (final (rid, room) in rooms)
            RadioListTile<String>(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: rid,
                groupValue: chosen,
                onChanged:
                    busy ? null : (v) => setState(() => chosen = v ?? rid),
                title:
                    Text(room, maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (rooms.isEmpty)
            for (final f in byId ? [id] : [name, password])
              ..._field(f, busy, f == id || f == name, submit, setState),
          _errorAndProgress(error, busy),
        ],
      ),
      actions: [
        dialogButton('Cancel', onPressed: busy ? null : close, isOutline: true),
        dialogButton(wantsRequest ? 'Send request' : 'Join',
            onPressed: busy ? null : submit),
      ],
      onSubmit: busy ? null : submit,
      onCancel: busy ? null : close,
    );
  });
}

void showMemberSortDialog(String rid) {
  gFFI.dialogManager.show((setState, close, context) {
    final g = Glass.of(context);
    final itemRadius = concentricRadius(outerRadius: 18, padding: 14);
    return CustomAlertDialog(
      title: Text(translate('Sorting')),
      contentBoxConstraints: const BoxConstraints(minWidth: 320, maxWidth: 420),
      content: Obx(() {
        final room = lanModel.status.value.room(rid);
        if (room == null) return const SizedBox.shrink();
        final pref = lanModel.memberOrderOf(rid);
        final others =
            lanModel.orderedMembers(room).where((m) => !m.me).toList();

        Widget modeTile(LanRoomSort mode, String label, IconData icon) {
          final active = pref.mode == mode;
          return Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: InkWell(
              borderRadius: BorderRadius.circular(itemRadius),
              onTap: () => lanModel.selectMemberSort(rid, mode, room),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: active
                      ? g.accent.withOpacity(0.14)
                      : g.tile.withOpacity(0.65),
                  borderRadius: BorderRadius.circular(itemRadius),
                  border: Border.all(
                    color: active ? g.accent.withOpacity(0.65) : g.border,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(icon,
                        size: 18, color: active ? g.accent : g.textDim),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        translate(label),
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight:
                              active ? FontWeight.w600 : FontWeight.w400,
                          color: active ? g.text : g.text,
                        ),
                      ),
                    ),
                    if (active && mode != LanRoomSort.custom)
                      Icon(
                        pref.asc
                            ? Icons.arrow_upward_rounded
                            : Icons.arrow_downward_rounded,
                        size: 16,
                        color: g.accent,
                      )
                    else if (active)
                      Icon(Icons.check_circle_rounded,
                          size: 18, color: g.accent),
                  ],
                ),
              ),
            ),
          );
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              translate('This device stays on top'),
              style: TextStyle(fontSize: 12.5, height: 1.35, color: g.textDim),
            ),
            const SizedBox(height: 10),
            modeTile(LanRoomSort.joined, 'Join time', Icons.schedule_rounded),
            modeTile(LanRoomSort.alphabetical, 'Alphabetical',
                Icons.sort_by_alpha_rounded),
            modeTile(
                LanRoomSort.custom, 'Manual', Icons.drag_indicator_rounded),
            if (pref.mode == LanRoomSort.custom && others.length > 1) ...[
              const SizedBox(height: 6),
              Divider(height: 12, thickness: 1, color: g.hairline),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: ReorderableListView.builder(
                  shrinkWrap: true,
                  buildDefaultDragHandles: false,
                  onReorder: (oldIndex, newIndex) => lanModel.reorderMembers(
                      rid, oldIndex, newIndex, others),
                  itemCount: others.length,
                  itemBuilder: (_, idx) {
                    final m = others[idx];
                    return Container(
                      key: ValueKey('dlg-member-${room.rid}-${m.id}'),
                      margin: const EdgeInsets.only(bottom: 4),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 7),
                      decoration: BoxDecoration(
                        color: g.control,
                        borderRadius: BorderRadius.circular(itemRadius),
                      ),
                      child: Row(
                        children: [
                          ReorderableDragStartListener(
                            index: idx,
                            child: Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: Icon(Icons.drag_indicator_rounded,
                                  size: 18, color: g.textDim),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              m.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w500,
                                color: g.text,
                              ),
                            ),
                          ),
                          GlassIconButton(
                            icon: Icons.arrow_upward_rounded,
                            size: 28,
                            iconSize: 15,
                            tooltip: translate('Drag to reorder'),
                            onPressed: idx == 0
                                ? null
                                : () => lanModel.reorderMembers(
                                    rid, idx, idx - 1, others),
                          ),
                          GlassIconButton(
                            icon: Icons.arrow_downward_rounded,
                            size: 28,
                            iconSize: 15,
                            tooltip: translate('Drag to reorder'),
                            onPressed: idx == others.length - 1
                                ? null
                                : () => lanModel.reorderMembers(
                                    rid, idx, idx + 2, others),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
        );
      }),
      actions: [
        dialogButton('Close', onPressed: close, isOutline: true),
      ],
      onCancel: close,
    );
  });
}

void inviteDevicesDialog(LanRoom room) {
  final inside = room.members.map((m) => m.device).toSet();
  final devices =
      gFFI.groupModel.peers.where((p) => !inside.contains(p.id)).toList();
  final chosen = <String>{};
  String? error;
  var busy = false;
  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      setState(() => busy = true);
      for (final id in chosen.toList()) {
        final e =
            await lanModel.call('invite', {'rid': room.rid, 'target': id});
        if (e != null) {
          setState(() {
            busy = false;
            error = e;
          });
          return;
        }
        chosen.remove(id);
      }
      close();
      showToast(translate('devices-added-tip'),
          timeout: const Duration(seconds: 5));
    }

    return CustomAlertDialog(
      title: Text(translate('Invite devices')),
      contentBoxConstraints: const BoxConstraints(minWidth: 380, maxWidth: 420),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
              translate(
                  devices.isEmpty ? 'no-devices-to-add' : 'add-devices-tip'),
              style: TextStyle(
                  fontSize: 13, height: 1.4, color: Glass.of(context).textDim)),
          const SizedBox(height: 8),
          for (final p in devices)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: chosen.contains(p.id),
              onChanged: busy
                  ? null
                  : (v) => setState(
                      () => v == true ? chosen.add(p.id) : chosen.remove(p.id)),
              title: Text(messageModel.nameOf(p.id),
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(p.id),
            ),
          _errorAndProgress(error, busy),
        ],
      ),
      actions: [
        dialogButton('Cancel', onPressed: busy ? null : close, isOutline: true),
        if (devices.isNotEmpty)
          dialogButton('OK', onPressed: busy ? null : submit),
      ],
      onSubmit: busy || devices.isEmpty ? null : submit,
      onCancel: busy ? null : close,
    );
  });
}

Future<Map<String, dynamic>> _lanFirewallCall(
    Map<String, dynamic> request) async {
  final raw = await bind.mainGetCommon(key: 'lan:${jsonEncode(request)}');
  if (raw.isEmpty) return const {};
  try {
    return Map<String, dynamic>.from(jsonDecode(raw));
  } catch (_) {
    return const {};
  }
}

void lanFirewallAppsDialog() {
  if (!isWindows) return;
  var initialized = false;
  var disposed = false;
  var busy = false;
  var loading = true;
  String? error;
  String? selectedPath;
  List<Map<String, dynamic>> apps = const [];

  String fileNameOf(String path) {
    final normalized = path.replaceAll('/', '\\');
    final idx = normalized.lastIndexOf('\\');
    return idx >= 0 ? normalized.substring(idx + 1) : normalized;
  }

  List<Map<String, dynamic>> parseApps(Map<String, dynamic> reply) {
    final list = reply['apps'];
    if (list is! List) return const [];
    return [
      for (final item in list)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  gFFI.dialogManager.show((setState, close, context) {
    final g = Glass.of(context);

    void safeSetState(VoidCallback fn) {
      if (!disposed) setState(fn);
    }

    Future<void> loadApps() async {
      final reply = await _lanFirewallCall({'op': 'fw-list'});
      safeSetState(() {
        loading = false;
        apps = parseApps(reply);
      });
    }

    if (!initialized) {
      initialized = true;
      loadApps();
    }

    Future<void> pickFile() async {
      if (busy) return;
      final res = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['exe', 'msi', 'dll'],
        dialogTitle: translate('lan-firewall-pick-title'),
      );
      final path = res?.files.single.path;
      if (path != null && path.trim().isNotEmpty) {
        safeSetState(() {
          selectedPath = path.trim();
          error = null;
        });
      }
    }

    Future<void> addSelected() async {
      final path = selectedPath;
      if (busy || path == null || path.isEmpty) return;
      safeSetState(() {
        busy = true;
        error = null;
      });
      final reply = await _lanFirewallCall({'op': 'fw-add', 'path': path});
      final err = LanModel.errorOf(reply);
      safeSetState(() {
        busy = false;
        if (err != null) {
          error = err;
        } else {
          apps = parseApps(reply);
          selectedPath = null;
        }
      });
      if (err == null) {
        showToast(translate('lan-firewall-added'));
      }
    }

    Future<void> removeRule(String rule) async {
      if (busy || rule.isEmpty) return;
      safeSetState(() {
        busy = true;
        error = null;
      });
      final reply = await _lanFirewallCall({'op': 'fw-remove', 'rule': rule});
      final err = LanModel.errorOf(reply);
      safeSetState(() {
        busy = false;
        if (err != null) {
          error = err;
        } else {
          apps = parseApps(reply);
        }
      });
      if (err == null) {
        showToast(translate('lan-firewall-removed'));
      }
    }

    void closeDialog() {
      disposed = true;
      close();
    }

    return CustomAlertDialog(
      title: Text(translate('lan-firewall-title')),
      contentBoxConstraints: const BoxConstraints(minWidth: 420, maxWidth: 500),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            translate('lan-firewall-tip'),
            style: TextStyle(fontSize: 13, height: 1.4, color: g.textDim),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: g.accent.withOpacity(0.14),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: g.accent.withOpacity(0.32)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.shield_outlined, size: 14, color: g.accent),
                const SizedBox(width: 6),
                Text(
                  translate('lan-firewall-badge'),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: g.accent,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: g.tile,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: g.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      selectedPath == null
                          ? Icons.insert_drive_file_outlined
                          : Icons.verified_user_outlined,
                      size: 18,
                      color: selectedPath == null ? g.textDim : g.accent,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: selectedPath == null
                          ? Text(
                              translate('lan-firewall-no-file'),
                              style: TextStyle(fontSize: 12.5, color: g.textDim),
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  fileNameOf(selectedPath!),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Tooltip(
                                  message: selectedPath!,
                                  child: Text(
                                    selectedPath!,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: g.textDim,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: busy ? null : pickFile,
                      icon: const Icon(Icons.folder_open_rounded, size: 16),
                      label: Text(translate('lan-firewall-pick')),
                    ),
                    const Spacer(),
                    if (selectedPath != null)
                      ElevatedButton.icon(
                        onPressed: busy ? null : addSelected,
                        icon: const Icon(Icons.add_rounded, size: 16),
                        label: Text(translate('lan-firewall-add-btn')),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Text(
            '${translate('lan-firewall-list-title')} (${apps.length})',
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          if (loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: LinearProgressIndicator(),
            )
          else if (apps.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                translate('lan-firewall-empty'),
                style: TextStyle(fontSize: 12.5, color: g.textDim),
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: apps.length,
                separatorBuilder: (_, __) => const SizedBox(height: 6),
                itemBuilder: (_, i) {
                  final item = apps[i];
                  final name = '${item['name'] ?? ''}';
                  final path = '${item['path'] ?? ''}';
                  final rule = '${item['rule'] ?? ''}';
                  return Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: g.tile,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: g.border),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.shield_rounded, size: 16, color: g.accent),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (path.isNotEmpty)
                                Tooltip(
                                  message: path,
                                  child: Text(
                                    path,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: g.textDim,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        GlassIconButton(
                          icon: Icons.delete_outline_rounded,
                          size: 28,
                          iconSize: 16,
                          tooltip: translate('Delete'),
                          onPressed: busy ? null : () => removeRule(rule),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          _errorAndProgress(error, busy),
        ],
      ),
      actions: [
        dialogButton('Close',
            onPressed: busy ? null : closeDialog, isOutline: true),
      ],
      onSubmit: busy || selectedPath == null ? null : addSelected,
      onCancel: busy ? null : closeDialog,
    );
  });
}
