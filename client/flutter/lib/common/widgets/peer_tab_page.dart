import 'dart:ui' as ui;

import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/call_view.dart';
import 'package:flutter_hbb/common/widgets/glass.dart';
import 'package:flutter_hbb/models/call_model.dart';
import 'package:flutter_hbb/common/widgets/active_sessions.dart';
import 'package:flutter_hbb/common/widgets/add_device.dart';
import 'package:flutter_hbb/common/widgets/chat_page.dart';
import 'package:flutter_hbb/common/widgets/chats.dart';
import 'package:flutter_hbb/common/widgets/address_book.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/common/widgets/lan_bridge.dart';
import 'package:flutter_hbb/common/widgets/my_group.dart';
import 'package:flutter_hbb/common/widgets/peers_view.dart';
import 'package:flutter_hbb/common/widgets/peer_card.dart';
import 'package:flutter_hbb/common/widgets/rdp_devices.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/popup_menu.dart';
import 'package:flutter_hbb/desktop/widgets/material_mod_popup_menu.dart'
    as mod_menu;
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/ab_model.dart';
import 'package:flutter_hbb/models/lan_model.dart';
import 'package:flutter_hbb/models/link_model.dart';
import 'package:flutter_hbb/models/message_model.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/rdp_model.dart';

import 'package:flutter_hbb/models/peer_tab_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../../common.dart';
import '../../models/platform_model.dart';
import '../../utils/ping.dart';

class PeerTabPage extends StatefulWidget {
  @visibleForTesting
  final bool forcePhoneBar;
  const PeerTabPage({Key? key, this.forcePhoneBar = false}) : super(key: key);
  @override
  State<PeerTabPage> createState() => _PeerTabPageState();
}

class _TabEntry {
  final Widget widget;
  final Function({dynamic hint})? load;
  _TabEntry(this.widget, [this.load]);
}

EdgeInsets? _menuPadding() {
  return (isDesktop || isWebDesktop) ? kDesktopMenuPadding : null;
}

class _PeerTabPageState extends State<PeerTabPage>
    with SingleTickerProviderStateMixin {
  final List<_TabEntry> entries = [
    _TabEntry(
        RecentPeersView(
          menuPadding: _menuPadding(),
        ), ({dynamic hint}) {
      if (hint == null) _refreshRecent();
    }),
    _TabEntry(
        FavoritePeersView(
          menuPadding: _menuPadding(),
        ), ({dynamic hint}) {
      if (hint == null) _refreshFavorites();
    }),
    _TabEntry(
        DiscoveredPeersView(
          menuPadding: _menuPadding(),
        ),
        // The list looks around by itself when it opens. This is for the button.
        ({dynamic hint}) {
      if (hint == null) _searchNearby();
    }),
    _TabEntry(
        AddressBook(
          menuPadding: _menuPadding(),
        ),
        ({dynamic hint}) => gFFI.abModel.pullAb(
            force: hint == null ? ForcePullAb.listAndCurrent : null,
            quiet: false)),
    _TabEntry(
      MyGroup(
        menuPadding: _menuPadding(),
      ),
      ({dynamic hint}) =>
          hint == null ? _refreshGroup() : gFFI.groupModel.pull(),
    ),
    _TabEntry(
      const LanBridgeView(),
      ({dynamic hint}) =>
          hint == null ? _refreshBridge() : lanModel.refresh(),
    ),
    _TabEntry(const RdpDevicesView()),
    _TabEntry(isAndroid
        ? ChatPage(type: ChatPageType.mobileMain)
        : const DeviceChats()),
    _TabEntry(const ActiveSessionsView()),
  ];
  RelativeRect? mobileTabContextMenuPos;

  final isOptVisiableFixed = isOptionFixed(kOptionPeerTabVisible);
  final _phoneSearchOpen = false.obs;

  _PeerTabPageState() {
    _loadLocalOptions();
  }

  void _loadLocalOptions() {
    final uiType = bind.getLocalFlutterOption(k: kOptionPeerCardUiType);
    if (uiType != '') {
      peerCardUiType.value = int.parse(uiType) == 0
          ? PeerUiType.grid
          : int.parse(uiType) == 1
              ? PeerUiType.tile
              : PeerUiType.list;
    }
    hideAbTagsPanel.value =
        bind.mainGetLocalOption(key: kOptionHideAbTagsPanel) == 'Y';
  }

  Future<void> handleTabSelection(int tabIndex) async {
    if (tabIndex < entries.length) {
      if (tabIndex != gFFI.peerTabModel.currentTab) {
        gFFI.peerTabModel.setCurrentTabCachedPeers([]);
        rdpMarked.value = null;
        chatMarked.value = null;
      }
      gFFI.peerTabModel.setCurrentTab(tabIndex);
      if (isAndroid && tabIndex == PeerTabIndex.chat.index) {
        gFFI.chatModel.hideChatIconOverlay();
        gFFI.chatModel.hideChatWindowOverlay();
        gFFI.chatModel
            .mobileClearClientUnread(gFFI.chatModel.currentKey.connId);
      }
      entries[tabIndex].load?.call(hint: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final model = Provider.of<PeerTabModel>(context);
    Widget selectionWrap(Widget widget) {
      if (_isRdp(model) && rdpMarked.value != null) return _createRdpBar();
      if (_isChat(model) && chatMarked.value != null) return _createChatBar();
      return model.multiSelectionMode ? createMultiSelectionBar(model) : widget;
    }

    final isPhoneBar =
        (isMobile || widget.forcePhoneBar) && MediaQuery.of(context).size.width < 600;
    return Column(
      textBaseline: TextBaseline.ideographic,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Obx(() {
          // Always watch selection observables so Obx never runs with zero listeners on any tab.
          rdpMarked.value;
          chatMarked.value;
          return SizedBox(
            height: 36,
            child: Container(
              padding: isPhoneBar
                  ? const EdgeInsets.symmetric(horizontal: 2)
                  : null,
              child: selectionWrap(Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                      child: visibleContextMenuListener(
                          _createSwitchBar(context, compact: isPhoneBar))),
                  if (isPhoneBar) ...[
                    const SizedBox(width: 4),
                    ..._phoneRightActions(context),
                  ] else
                    ..._landscapeRightActions(context)
                ],
              )),
            ),
          ).paddingOnly(right: isPhoneBar ? 0 : 12);
        }),
        _createPeersView(),
      ],
    );
  }

  Widget _createSwitchBar(BuildContext context, {bool compact = false}) {
    final model = Provider.of<PeerTabModel>(context);
    var counter = -1;
    return ReorderableListView(
        buildDefaultDragHandles: false,
        onReorder: model.reorder,
        // The dragged tab looks like the tab, without the gray box and shadow of the default.
        proxyDecorator: (child, _, __) =>
            Material(type: MaterialType.transparency, child: child),
        scrollDirection: Axis.horizontal,
        physics: compact
            ? const BouncingScrollPhysics()
            : const NeverScrollableScrollPhysics(),
        children: model.visibleEnabledOrderedIndexs.map((t) {
          final selected = model.currentTab == t;
          final g = Glass.of(context);
          final color = selected ? g.accent : g.textDim;
          // The name of the open tab is always readable; the others show it on hover.
          final showName = !compact && selected && stateGlobal.isPortrait.isFalse;
          final hover = false.obs;
          final dotGap = compact ? 4.0 : 7.0;
          counter += 1;
          return ReorderableDragStartListener(
              key: ValueKey(t),
              index: counter,
              child: Obx(() {
                final hovered = hover.value;
                return Tooltip(
                    preferBelow: false,
                    message: model.tabTooltip(t),
                    onTriggered: isMobile ? mobileShowTabVisibilityMenu : null,
                    child: InkWell(
                      hoverColor: Colors.transparent,
                      borderRadius: BorderRadius.circular(kGlassControlRadius),
                      child: Container(
                        margin: EdgeInsets.only(right: compact ? 2 : 4),
                        padding: EdgeInsets.symmetric(
                            horizontal: showName
                                ? 12
                                : compact
                                    ? 6
                                    : 9),
                        decoration: BoxDecoration(
                          color: selected
                              ? g.accent.withOpacity(0.14)
                              : (hovered ? g.control : Colors.transparent),
                          borderRadius:
                              BorderRadius.circular(kGlassControlRadius),
                        ),
                        child: Row(children: [
                          if (t == PeerTabIndex.bridge.index) ...[
                            CallDot(() => callModel.rooms, size: compact ? 7 : 8),
                            // Somebody waits at the door of the room.
                            if (lanModel.hasNews)
                              Container(
                                  width: compact ? 7 : 8,
                                  height: compact ? 7 : 8,
                                  margin: EdgeInsets.only(right: dotGap),
                                  decoration: const BoxDecoration(
                                      color: Glass.error,
                                      shape: BoxShape.circle)),
                          ],
                          if (t == PeerTabIndex.chat.index) ...[
                            CallDot(() => callModel.everywhere,
                                size: compact ? 7 : 8),
                            if ((isAndroid
                                        ? gFFI.chatModel.mobileUnreadSum.value
                                        : 0) +
                                    messageModel.unreadSum +
                                    lanModel.unreadSum >
                                0)
                              Container(
                                  width: compact ? 7 : 8,
                                  height: compact ? 7 : 8,
                                  margin: EdgeInsets.only(right: dotGap),
                                  decoration: const BoxDecoration(
                                      color: Glass.error,
                                      shape: BoxShape.circle)),
                          ],
                          Icon(model.tabIcon(t),
                              size: compact ? 18 : 19, color: color),
                          if (showName)
                            Text(model.tabTooltip(t),
                                    style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: color))
                                .marginOnly(left: 7),
                        ]),
                      ),
                      onTap: isOptionFixed(kOptionPeerTabIndex)
                          ? null
                          : () async {
                              await handleTabSelection(t);
                              // After the next start nothing is open.
                              if (t == PeerTabIndex.active.index) return;
                              await bind.setLocalFlutterOption(
                                  k: kOptionPeerTabIndex, v: t.toString());
                            },
                      onHover: (value) => hover.value = value,
                    ),
                  );
              }));
        }).toList());
  }

  Widget _createPeersView() {
    final model = Provider.of<PeerTabModel>(context);
    Widget child;
    if (model.visibleEnabledOrderedIndexs.isEmpty) {
      child = visibleContextMenuListener(Row(
        children: [Expanded(child: InkWell())],
      ));
    } else {
      if (model.visibleEnabledOrderedIndexs.contains(model.currentTab)) {
        child = entries[model.currentTab].widget;
      } else {
        debugPrint("should not happen! currentTab not in visibleIndexs");
        Future.delayed(Duration.zero, () {
          model.setCurrentTab(model.visibleEnabledOrderedIndexs[0]);
        });
        child = entries[0].widget;
      }
    }
    return Expanded(
        child: (isDesktop || isWebDesktop)
            ? child.marginOnly(top: 12)
            : child.marginSymmetric(vertical: 6));
  }

  Widget _createRefresh(
      {required PeerTabIndex index, required RxBool loading}) {
    final model = Provider.of<PeerTabModel>(context);
    final textColor = Theme.of(context).textTheme.titleLarge?.color;
    return Offstage(
      offstage: model.currentTab != index.index,
      child: Tooltip(
        message: translate('Refresh'),
        child: RefreshWidget(
            onPressed: () {
              if (gFFI.peerTabModel.currentTab < entries.length) {
                entries[gFFI.peerTabModel.currentTab].load?.call();
              }
            },
            spinning: loading,
            child: RotatedBox(
                quarterTurns: 2,
                child: Icon(
                  Icons.refresh,
                  size: 18,
                  color: textColor,
                ))),
      ),
    );
  }

  bool _isFav(PeerTabModel model) => model.currentTab == PeerTabIndex.fav.index;

  bool _isActive(PeerTabModel model) =>
      model.currentTab == PeerTabIndex.active.index;

  bool _isRdp(PeerTabModel model) => model.currentTab == PeerTabIndex.rdp.index;

  bool _isChat(PeerTabModel model) =>
      model.currentTab == PeerTabIndex.chat.index;

  bool _canAdd(PeerTabModel model) =>
      _isFav(model) ||
      _isRdp(model) ||
      _isChat(model) ||
      model.currentTab == PeerTabIndex.group.index;

  String _addLabel(PeerTabModel model) => translate(_isFav(model)
      ? 'Add to Favorites'
      : _isRdp(model)
          ? 'rdp-add'
          : _isChat(model)
              ? 'new-chat'
              : 'Add device');

  VoidCallback _add(PeerTabModel model) => _isFav(model)
      ? showAddFavorites
      : _isRdp(model)
          ? editRdpDevice
          : _isChat(model)
              ? newChatDialog
              : showAddDevice;

  Widget _createChatBar() => Obx(() {
        final marked = chatMarked.value ?? const <String>{};
        final all = visibleSelectableChatKeys().toSet();
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            if (marked.isEmpty)
              const SizedBox.shrink()
            else
              _hoverAction(
                  context: context,
                  toolTip: translate('Delete'),
                  onTap: deleteMarkedChats,
                  child: const Icon(Icons.delete, color: Colors.red)),
            Row(children: [
              selectionCount(marked.length),
              if (!marked.containsAll(all))
                _hoverAction(
                        context: context,
                        toolTip: translate('Select All'),
                        onTap: () => chatMarked.value = {...marked, ...all},
                        child: const Icon(Icons.select_all))
                    .marginOnly(left: 6),
              _hoverAction(
                      context: context,
                      toolTip: translate('Close'),
                      onTap: () => chatMarked.value = null,
                      child: const Icon(Icons.clear))
                  .marginOnly(left: 6),
            ]),
          ],
        );
      });

  Widget _createChatSelect() => Obx(() {
        final any = hasSelectableChats();
        return Opacity(
          opacity: any ? 1.0 : 0.35,
          child: _hoverAction(
            toolTip: translate('Select'),
            context: context,
            onTap: () {
              if (any) chatMarked.value = {};
            },
            child: SvgPicture.asset(
              "assets/checkbox-outline.svg",
              width: 18,
              height: 18,
              colorFilter:
                  svgColor(Theme.of(context).textTheme.titleLarge?.color),
            ),
          ),
        );
      });

  /// Marked RDP computers can only be deleted.
  Widget _createRdpBar() => ListenableBuilder(
        listenable: rdpDevices,
        builder: (context, _) => Obx(() {
          final marked = rdpMarked.value ?? const <String>{};
          final all = {for (final d in visibleRdp()) d.key};
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              if (marked.isEmpty)
                const SizedBox.shrink()
              else
                _hoverAction(
                    context: context,
                    toolTip: translate('Delete'),
                    onTap: deleteMarkedRdp,
                    child: const Icon(Icons.delete, color: Colors.red)),
              Row(children: [
                selectionCount(marked.length),
                if (!marked.containsAll(all))
                  _hoverAction(
                          context: context,
                          toolTip: translate('Select All'),
                          onTap: () => rdpMarked.value = {...marked, ...all},
                          child: const Icon(Icons.select_all))
                      .marginOnly(left: 6),
                _hoverAction(
                        context: context,
                        toolTip: translate('Close'),
                        onTap: () => rdpMarked.value = null,
                        child: const Icon(Icons.clear))
                    .marginOnly(left: 6),
              ]),
            ],
          );
        }),
      );

  Widget _createRdpSelect() => ListenableBuilder(
        listenable: rdpDevices,
        builder: (context, _) {
          final any = rdpDevices.all.isNotEmpty;
          return Opacity(
            opacity: any ? 1.0 : 0.35,
            child: _hoverAction(
              toolTip: translate('Select'),
              context: context,
              onTap: () {
                if (any) rdpMarked.value = {};
              },
              child: SvgPicture.asset(
                "assets/checkbox-outline.svg",
                width: 18,
                height: 18,
                colorFilter:
                    svgColor(Theme.of(context).textTheme.titleLarge?.color),
              ),
            ),
          );
        },
      );

  bool _canSelect(PeerTabModel model) => true;

  Widget _createLanFirewallAdd() => _hoverAction(
        context: context,
        toolTip: translate('lan-firewall-title'),
        onTap: lanFirewallAppsDialog,
        padding: const EdgeInsets.all(6),
        child: Icon(Icons.add_rounded,
            size: 20, color: Theme.of(context).textTheme.titleLarge?.color),
      );

  Widget _createAddDevice(PeerTabModel model) => _hoverAction(
        context: context,
        toolTip: _addLabel(model),
        onTap: _add(model),
        padding: const EdgeInsets.all(6),
        child: Icon(Icons.add_rounded,
            size: 20, color: Theme.of(context).textTheme.titleLarge?.color),
      );

  Widget _createPeerViewTypeSwitch(BuildContext context) {
    return PeerViewDropdown();
  }

  Widget _createMultiSelection() {
    final textColor = Theme.of(context).textTheme.titleLarge?.color;
    final model = Provider.of<PeerTabModel>(context);
    final hasPeers = model.currentTabCachedPeers.isNotEmpty;
    return Opacity(
      opacity: hasPeers ? 1.0 : 0.35,
      child: _hoverAction(
        toolTip: translate('Select'),
        context: context,
        onTap: () {
          if (!hasPeers) return;
          model.setMultiSelectionMode(true);
          if (isMobile && Navigator.canPop(context)) {
            Navigator.pop(context);
          }
        },
        child: SvgPicture.asset(
          "assets/checkbox-outline.svg",
          width: 18,
          height: 18,
          colorFilter: svgColor(textColor),
        ),
      ),
    );
  }

  void mobileShowTabVisibilityMenu() {
    final model = gFFI.peerTabModel;
    final items = List<PopupMenuItem>.empty(growable: true);
    for (final i in model.orders) {
      if (!model.isEnabled[i]) continue;
      items.add(PopupMenuItem(
        height: kMinInteractiveDimension * 0.8,
        onTap: isOptVisiableFixed
            ? null
            : () => model.setTabVisible(i, !model.isVisibleEnabled[i]),
        enabled: !isOptVisiableFixed,
        child: Row(
          children: [
            Checkbox(
                value: model.isVisibleEnabled[i],
                onChanged: isOptVisiableFixed
                    ? null
                    : (_) {
                        model.setTabVisible(i, !model.isVisibleEnabled[i]);
                        if (Navigator.canPop(context)) {
                          Navigator.pop(context);
                        }
                      }),
            Expanded(child: Text(model.tabTooltip(i))),
          ],
        ),
      ));
    }
    if (mobileTabContextMenuPos != null) {
      showMenu(
          context: context, position: mobileTabContextMenuPos!, items: items);
    }
  }

  Widget visibleContextMenuListener(Widget child) {
    if (!(isDesktop || isWebDesktop)) {
      return GestureDetector(
        onLongPressDown: (e) {
          final x = e.globalPosition.dx;
          final y = e.globalPosition.dy;
          mobileTabContextMenuPos = RelativeRect.fromLTRB(x, y, x, y);
        },
        onLongPressUp: () {
          mobileShowTabVisibilityMenu();
        },
        child: child,
      );
    } else {
      return Listener(
          onPointerDown: (e) {
            if (e.kind != ui.PointerDeviceKind.mouse) {
              return;
            }
            if (e.buttons == 2) {
              showRightMenu(
                (CancelFunc cancelFunc) {
                  return visibleContextMenu(cancelFunc);
                },
                target: e.position,
              );
            }
          },
          child: child);
    }
  }

  Widget visibleContextMenu(CancelFunc cancelFunc) {
    final model = Provider.of<PeerTabModel>(context);
    final menu = List<MenuEntrySwitchSync>.empty(growable: true);
    for (int i = 0; i < model.orders.length; i++) {
      int tabIndex = model.orders[i];
      if (tabIndex < 0 || tabIndex >= PeerTabModel.maxTabCount) continue;
      if (!model.isEnabled[tabIndex]) continue;
      menu.add(MenuEntrySwitchSync(
          switchType: SwitchType.scheckbox,
          text: model.tabTooltip(tabIndex),
          currentValue: model.isVisibleEnabled[tabIndex],
          setter: (show) async {
            model.setTabVisible(tabIndex, show);
            // Do not hide the current menu (checkbox)
            // cancelFunc();
          },
          enabled: (!isOptVisiableFixed).obs));
    }
    return mod_menu.PopupMenu(
        items: menu
            .map((entry) => entry.build(
                context,
                const MenuConfig(
                  commonColor: MyTheme.accent,
                  height: CustomPopupMenuTheme.height,
                  dividerHeight: CustomPopupMenuTheme.dividerHeight,
                )))
            .expand((i) => i)
            .toList());
  }

  Widget createMultiSelectionBar(PeerTabModel model) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Offstage(
          offstage: model.selectedPeers.isEmpty,
          child: Row(
            children: [
              deleteSelection(),
              addSelectionToDevices(),
              addSelectionToFav(),
              addSelectionToAb(),
              editSelectionTags(),
            ],
          ),
        ),
        Row(
          children: [
            selectionCount(model.selectedPeers.length),
            selectAll(model),
            closeSelection(),
          ],
        )
      ],
    );
  }

  Widget deleteSelection() {
    final model = Provider.of<PeerTabModel>(context);
    if (model.currentTab == PeerTabIndex.group.index) {
      return _hoverAction(
          context: context,
          toolTip: translate('Remove from devices'),
          onTap: () => removeDevices(model.selectedPeers.toList(),
              onDone: () => model.setMultiSelectionMode(false)),
          child: const Icon(Icons.delete, color: Colors.red));
    }
    return _hoverAction(
        context: context,
        toolTip: translate('Delete'),
        onTap: () {
          onSubmit() async {
            final peers = model.selectedPeers;
            switch (model.currentTab) {
              case 0:
                await forgetSessions(peers.map((p) => p.id).toList());
                break;
              case 1:
                final favs = (await bind.mainGetFav()).toList();
                peers.map((p) {
                  favs.remove(p.id);
                }).toList();
                await bind.mainStoreFav(favs: favs);
                await forgetUnlisted(peers.map((p) => p.id).toList());
                bind.mainLoadFavPeers();
                break;
              case 2:
                for (var p in peers) {
                  await bind.mainRemoveDiscovered(id: p.id);
                }
                bind.mainLoadLanPeers();
                break;
              case 3:
                await gFFI.abModel.deletePeers(peers.map((p) => p.id).toList());
                break;
              default:
                break;
            }
            gFFI.peerTabModel.setMultiSelectionMode(false);
            if (model.currentTab != 3) showToast(translate('Successful'));
          }

          deleteConfirmDialog(onSubmit, translate('Delete'));
        },
        child: Icon(Icons.delete, color: Colors.red));
  }

  Widget addSelectionToDevices() {
    final model = Provider.of<PeerTabModel>(context);
    return Offstage(
      offstage: model.currentTab == PeerTabIndex.group.index,
      child: _hoverAction(
        context: context,
        toolTip: translate('Add to devices'),
        onTap: () async {
          for (final p in model.selectedPeers.toList()) {
            final error = await linkModel.add(p.id, alias: p.alias);
            if (error != null) return showToast(error);
          }
          model.setMultiSelectionMode(false);
          showToast(translate('device-added'));
        },
        child: Icon(PeerTabModel.icons[PeerTabIndex.group.index]),
      ).marginOnly(left: !(isDesktop || isWebDesktop) ? 11 : 6),
    );
  }

  Widget addSelectionToFav() {
    final model = Provider.of<PeerTabModel>(context);
    return Offstage(
      offstage:
          model.currentTab != PeerTabIndex.recent.index, // show based on recent
      child: _hoverAction(
        context: context,
        toolTip: translate('Add to Favorites'),
        onTap: () async {
          final peers = model.selectedPeers;
          final favs = (await bind.mainGetFav()).toList();
          for (var p in peers) {
            if (!favs.contains(p.id)) {
              favs.add(p.id);
            }
          }
          await bind.mainStoreFav(favs: favs);
          model.setMultiSelectionMode(false);
          showToast(translate('Successful'));
        },
        child: Icon(PeerTabModel.icons[PeerTabIndex.fav.index]),
      ).marginOnly(left: !(isDesktop || isWebDesktop) ? 11 : 6),
    );
  }

  Widget addSelectionToAb() {
    final model = Provider.of<PeerTabModel>(context);
    final addressbooks = gFFI.abModel.addressBooksCanWrite();
    if (model.currentTab == PeerTabIndex.ab.index) {
      addressbooks.remove(gFFI.abModel.currentName.value);
    }
    return Offstage(
      offstage: !gFFI.userModel.isLogin || addressbooks.isEmpty,
      child: _hoverAction(
        context: context,
        toolTip: translate('Add to address book'),
        onTap: () {
          final peers = model.selectedPeers.map((e) => Peer.copy(e)).toList();
          addPeersToAbDialog(peers);
          model.setMultiSelectionMode(false);
        },
        child: Icon(PeerTabModel.icons[PeerTabIndex.ab.index]),
      ).marginOnly(left: !(isDesktop || isWebDesktop) ? 11 : 6),
    );
  }

  Widget editSelectionTags() {
    final model = Provider.of<PeerTabModel>(context);
    return Offstage(
      offstage: !gFFI.userModel.isLogin ||
          model.currentTab != PeerTabIndex.ab.index ||
          gFFI.abModel.currentAbTags.isEmpty,
      child: _hoverAction(
              context: context,
              toolTip: translate('Edit Tag'),
              onTap: () {
                editAbTagDialog(List.empty(), (selectedTags) async {
                  final peers = model.selectedPeers;
                  await gFFI.abModel.changeTagForPeers(
                      peers.map((p) => p.id).toList(), selectedTags);
                  model.setMultiSelectionMode(false);
                  showToast(translate('Successful'));
                });
              },
              child: Icon(Icons.tag))
          .marginOnly(left: !(isDesktop || isWebDesktop) ? 11 : 6),
    );
  }

  Widget selectionCount(int count) {
    return Align(
      alignment: Alignment.center,
      child: Text('$count ${translate('Selected')}'),
    );
  }

  Widget selectAll(PeerTabModel model) {
    return Offstage(
      offstage:
          model.selectedPeers.length >= model.currentTabCachedPeers.length,
      child: _hoverAction(
        context: context,
        toolTip: translate('Select All'),
        onTap: () {
          model.selectAll();
        },
        child: Icon(Icons.select_all),
      ).marginOnly(left: 6),
    );
  }

  Widget closeSelection() {
    final model = Provider.of<PeerTabModel>(context);
    return _hoverAction(
            context: context,
            toolTip: translate('Close'),
            onTap: () {
              model.setMultiSelectionMode(false);
            },
            child: Icon(Icons.clear))
        .marginOnly(left: 6);
  }

  Widget _toggleTags() {
    return _hoverAction(
        context: context,
        toolTip: translate('Toggle Tags'),
        hoverableWhenfalse: hideAbTagsPanel,
        child: Icon(
          Icons.tag_rounded,
          size: 18,
        ),
        onTap: () async {
          await bind.mainSetLocalOption(
              key: kOptionHideAbTagsPanel,
              value: hideAbTagsPanel.value ? defaultOptionNo : "Y");
          hideAbTagsPanel.value = !hideAbTagsPanel.value;
        });
  }

  Widget _openWebConsole() {
    return _hoverAction(
        context: context,
        toolTip: translate('ab_web_console_tip'),
        child: Icon(
          Icons.open_in_new,
          size: 18,
        ),
        onTap: () async {
          final url = await bind.mainGetApiServer();
          if (await canLaunchUrlString(url)) {
            launchUrlString(url);
          }
        });
  }

  bool _showWebConsole(PeerTabModel model) =>
      model.currentTab == PeerTabIndex.ab.index &&
      gFFI.userModel.isLogin &&
      !gFFI.abModel.legacyMode.value &&
      gFFI.abModel.current.canWrite();

  List<Widget> _landscapeRightActions(BuildContext context) {
    final model = Provider.of<PeerTabModel>(context);
    if (_isRdp(model)) {
      return [
        const PeerSearchBar(hint: 'Search').marginOnly(right: 2),
        _createAddDevice(model),
        _createRdpSelect(),
        if (stateGlobal.isPortrait.isFalse) _createPeerViewTypeSwitch(context),
        const PeerSortDropdown(isRdp: true),
      ];
    }
    if (_isChat(model)) {
      return [
        const PeerSearchBar(hint: 'chat-search').marginOnly(right: 2),
        _createAddDevice(model),
        _createChatSelect(),
        if (stateGlobal.isPortrait.isFalse) _createPeerViewTypeSwitch(context),
        const PeerSortDropdown(isChat: true),
      ];
    }
    if (_isActive(model)) {
      return const [];
    }
    if (model.currentTab == PeerTabIndex.bridge.index) {
      return [
        if (isWindows) _createLanFirewallAdd(),
        _createRefresh(index: PeerTabIndex.bridge, loading: _bridgeRefreshing),
        const LanRoomSortDropdown(),
      ];
    }
    return [
      const PeerSearchBar().marginOnly(right: 2),
      if (_canAdd(model)) _createAddDevice(model),
      _createRefresh(index: PeerTabIndex.recent, loading: _recentRefreshing),
      _createRefresh(index: PeerTabIndex.fav, loading: _favRefreshing),
      _createRefresh(index: PeerTabIndex.group, loading: _groupRefreshing),
      _createRefresh(
          index: PeerTabIndex.ab, loading: gFFI.abModel.currentAbLoading),
      _createRefresh(index: PeerTabIndex.lan, loading: _searching),
      Offstage(
        offstage: !_canSelect(model),
        child: _createMultiSelection(),
      ),
      if (stateGlobal.isPortrait.isFalse) _createPeerViewTypeSwitch(context),
      PeerSortDropdown(isRecent: model.currentTab == PeerTabIndex.recent.index),
      Offstage(
        offstage: !_showWebConsole(model),
        child: _openWebConsole(),
      ),
      Offstage(
        offstage: model.currentTab != PeerTabIndex.ab.index,
        child: _toggleTags(),
      ),
    ];
  }

  /// Compact phone toolbar: puts all tab actions and sorting neatly inside one dropdown button,
  /// while tablets (>= 600dp) and PC keep all toolbar icons visible inline.
  List<Widget> _phoneRightActions(BuildContext context) {
    final model = Provider.of<PeerTabModel>(context);
    if (_isActive(model)) return const [];
    final isBridge = model.currentTab == PeerTabIndex.bridge.index;
    final showSearch =
        !isBridge && (_phoneSearchOpen.value || peerSearchText.value.isNotEmpty);
    return [
      if (showSearch)
        PeerSearchBar(
          initiallyOpen: true,
          hint: _isChat(model)
              ? 'chat-search'
              : _isRdp(model)
                  ? 'Search'
                  : 'Search ID',
          onClose: () => _phoneSearchOpen.value = false,
        ).marginOnly(right: 2),
      _phoneActionsDropdown(context, model),
    ];
  }

  bool _isCurrentTabRefreshing(int tab) {
    if (tab == PeerTabIndex.recent.index) return _recentRefreshing.value;
    if (tab == PeerTabIndex.fav.index) return _favRefreshing.value;
    if (tab == PeerTabIndex.group.index) return _groupRefreshing.value;
    if (tab == PeerTabIndex.lan.index) return _searching.value;
    if (tab == PeerTabIndex.bridge.index) return _bridgeRefreshing.value;
    if (tab == PeerTabIndex.ab.index) {
      return gFFI.abModel.currentAbLoading.value;
    }
    return false;
  }

  Widget _phoneActionsDropdown(BuildContext context, PeerTabModel model) {
    final textColor = Theme.of(context).textTheme.titleLarge?.color;
    var menuPos = const RelativeRect.fromLTRB(0, 0, 0, 0);

    List<PopupMenuEntry> buildItems() {
      final g = Glass.of(context);
      final isBridge = model.currentTab == PeerTabIndex.bridge.index;
      final isRecent = model.currentTab == PeerTabIndex.recent.index;
      final items = <PopupMenuEntry>[];

      PopupMenuItem actionItem(
        IconData icon,
        String label,
        VoidCallback? onTap, {
        bool enabled = true,
      }) {
        final color = enabled ? g.text : g.textDim.withOpacity(0.45);
        return PopupMenuItem(
          height: 40,
          enabled: enabled,
          onTap: enabled ? onTap : null,
          child: Row(children: [
            Icon(icon, size: 18, color: enabled ? g.textDim : color),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: TextStyle(fontSize: 14, color: color),
              ),
            ),
          ]),
        );
      }

      if (isBridge) {
        items.add(actionItem(
          Icons.refresh_rounded,
          translate('Refresh'),
          () => entries[model.currentTab].load?.call(),
        ));
        items.add(const PopupMenuDivider(height: 10));
        items.add(_menuTitle(context, 'Sort by'));
        final mode = lanModel.sortMode.value;
        final asc = lanModel.sortAscending.value;
        final rooms = lanModel.status.value.rooms;

        PopupMenuItem roomSortItem(
            LanRoomSort target, String label, IconData icon) {
          final chosen = mode == target;
          final color = chosen ? g.accent : g.text;
          return PopupMenuItem(
            height: 38,
            onTap: () => lanModel.selectSort(target, rooms),
            child: Row(children: [
              Icon(icon, size: 17, color: color),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  translate(label),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: chosen ? FontWeight.w600 : FontWeight.w400,
                    color: color,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              if (chosen && target != LanRoomSort.custom)
                Icon(
                  asc
                      ? Icons.arrow_upward_rounded
                      : Icons.arrow_downward_rounded,
                  size: 16,
                  color: g.accent,
                )
              else
                Icon(
                  Icons.check_rounded,
                  size: 18,
                  color: chosen ? g.accent : Colors.transparent,
                ),
            ]),
          );
        }

        items.add(roomSortItem(
            LanRoomSort.joined, 'Join time', Icons.schedule_rounded));
        items.add(roomSortItem(LanRoomSort.alphabetical, 'Alphabetical',
            Icons.sort_by_alpha_rounded));
        items.add(roomSortItem(LanRoomSort.custom, 'Custom order',
            Icons.drag_indicator_rounded));
        return items;
      }

      items.add(actionItem(
        Icons.search_rounded,
        translate('Search'),
        () => _phoneSearchOpen.value = true,
      ));
      if (_canAdd(model)) {
        items.add(actionItem(
          Icons.add_rounded,
          _addLabel(model),
          _add(model),
        ));
      }
      if (!_isRdp(model) && !_isChat(model)) {
        items.add(actionItem(
          Icons.refresh_rounded,
          translate('Refresh'),
          () {
            if (model.currentTab < entries.length) {
              entries[model.currentTab].load?.call();
            }
          },
        ));
      }
      if (_isRdp(model)) {
        items.add(actionItem(
          Icons.check_box_outlined,
          translate('Select'),
          () => rdpMarked.value = {},
          enabled: rdpDevices.all.isNotEmpty,
        ));
      } else if (_isChat(model)) {
        items.add(actionItem(
          Icons.check_box_outlined,
          translate('Select'),
          () => chatMarked.value = {},
          enabled: hasSelectableChats(),
        ));
      } else if (_canSelect(model)) {
        final hasPeers = model.currentTabCachedPeers.isNotEmpty;
        items.add(actionItem(
          Icons.check_box_outlined,
          translate('Select'),
          () => model.setMultiSelectionMode(true),
          enabled: hasPeers,
        ));
      }
      if (_showWebConsole(model)) {
        items.add(actionItem(
          Icons.open_in_new,
          translate('ab_web_console_tip'),
          () async {
            final url = await bind.mainGetApiServer();
            if (await canLaunchUrlString(url)) {
              launchUrlString(url);
            }
          },
        ));
      }
      if (model.currentTab == PeerTabIndex.ab.index) {
        items.add(actionItem(
          Icons.tag_rounded,
          translate('Toggle Tags'),
          () async {
            await bind.mainSetLocalOption(
                key: kOptionHideAbTagsPanel,
                value: hideAbTagsPanel.value ? defaultOptionNo : "Y");
            hideAbTagsPanel.value = !hideAbTagsPanel.value;
          },
        ));
      }

      items.add(const PopupMenuDivider(height: 10));
      items.add(_menuTitle(context, 'Sort by'));
      final (values, active, optionKey) = _sorting(
          isRecent: isRecent, isRdp: _isRdp(model), isChat: _isChat(model));
      for (final e in values) {
        items.add(_menuChoice(context, e, active.value == e, onTap: () async {
          active.value = e;
          await bind.setLocalFlutterOption(k: optionKey, v: e);
        }));
      }
      return items;
    }

    Widget button(bool spinning) {
      return _hoverAction(
        context: context,
        toolTip: translate('More'),
        onTapDown: (details) {
          final x = details.globalPosition.dx;
          final y = details.globalPosition.dy;
          menuPos = RelativeRect.fromLTRB(x, y, x, y);
        },
        onTap: () => showMenu(
          context: context,
          position: menuPos,
          items: buildItems(),
          elevation: 0,
        ),
        child: spinning
            ? SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Glass.of(context).accent,
                ),
              )
            : SvgPicture.asset(
                "assets/chevron_up_chevron_down.svg",
                width: 18,
                height: 18,
                colorFilter: svgColor(textColor),
              ),
      );
    }

    // Nothing refreshes there, and an Obx that watches nothing is an error.
    if (!_tabHasRefresh(model.currentTab)) return button(false);
    return Obx(() => button(_isCurrentTabRefreshing(model.currentTab)));
  }

  bool _tabHasRefresh(int tab) =>
      tab == PeerTabIndex.recent.index ||
      tab == PeerTabIndex.fav.index ||
      tab == PeerTabIndex.group.index ||
      tab == PeerTabIndex.lan.index ||
      tab == PeerTabIndex.bridge.index ||
      tab == PeerTabIndex.ab.index;
}

class PeerSearchBar extends StatefulWidget {
  final bool initiallyOpen;
  final VoidCallback? onClose;
  final String hint;
  const PeerSearchBar(
      {Key? key,
      this.initiallyOpen = false,
      this.onClose,
      this.hint = 'Search ID'})
      : super(key: key);

  @override
  State<StatefulWidget> createState() => _PeerSearchBarState();
}

class _PeerSearchBarState extends State<PeerSearchBar> {
  late bool drawer;

  @override
  void initState() {
    super.initState();
    drawer = widget.initiallyOpen;
  }

  @override
  void didUpdateWidget(covariant PeerSearchBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initiallyOpen && !drawer) {
      drawer = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    return drawer
        ? _buildSearchBar()
        : _hoverAction(
            context: context,
            toolTip: translate('Search'),
            onTap: () {
              setState(() {
                drawer = true;
              });
            },
            child: Icon(
              Icons.search_rounded,
              size: 18,
              color: Glass.of(context).textDim,
            ));
  }

  Widget _buildSearchBar() {
    RxBool focused = false.obs;
    FocusNode focusNode = FocusNode();
    focusNode.addListener(() {
      focused.value = focusNode.hasFocus;
      peerSearchTextController.selection = TextSelection(
          baseOffset: 0,
          extentOffset: peerSearchTextController.value.text.length);
    });
    return Obx(() => Container(
          width: stateGlobal.isPortrait.isTrue ? 112 : 170,
          decoration: BoxDecoration(
            color: Glass.of(context).control,
            borderRadius: BorderRadius.circular(kGlassControlRadius),
          ),
          child: Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Icon(
                      Icons.search_rounded,
                      color: Theme.of(context).hintColor,
                    ).marginSymmetric(horizontal: 4),
                    Expanded(
                      child: TextField(
                        autofocus: true,
                        controller: peerSearchTextController,
                        onChanged: (searchText) {
                          peerSearchText.value = searchText;
                        },
                        focusNode: focusNode,
                        textAlign: TextAlign.start,
                        maxLines: 1,
                        cursorColor: Theme.of(context)
                            .textTheme
                            .titleLarge
                            ?.color
                            ?.withOpacity(0.5),
                        cursorHeight: 18,
                        cursorWidth: 1,
                        style: const TextStyle(fontSize: 14),
                        decoration: InputDecoration(
                          contentPadding:
                              const EdgeInsets.symmetric(vertical: 6),
                          hintText:
                              focused.value ? null : translate(widget.hint),
                          hintStyle: TextStyle(
                              fontSize: 14, color: Theme.of(context).hintColor),
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          isDense: true,
                        ),
                      ).workaroundFreezeLinuxMint(),
                    ),
                    // Icon(Icons.close),
                    IconButton(
                      alignment: Alignment.centerRight,
                      padding: const EdgeInsets.only(right: 2),
                      onPressed: () {
                        setState(() {
                          peerSearchTextController.clear();
                          peerSearchText.value = "";
                          drawer = false;
                        });
                        widget.onClose?.call();
                      },
                      icon: Tooltip(
                          message: translate('Close'),
                          child: Icon(
                            Icons.close,
                            color: Theme.of(context).hintColor,
                          )),
                    ),
                  ],
                ),
              )
            ],
          ),
        ));
  }
}

PopupMenuItem _menuTitle(BuildContext context, String text) => PopupMenuItem(
    height: 32,
    enabled: false,
    child: Text(translate(text),
        style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: Glass.of(context).textDim)));

/// The chosen one is colored and has a check mark.
PopupMenuItem _menuChoice(BuildContext context, String text, bool chosen,
    {IconData? icon, VoidCallback? onTap}) {
  final g = Glass.of(context);
  final color = chosen ? g.accent : g.text;
  return PopupMenuItem(
    height: 38,
    enabled: onTap != null,
    onTap: onTap,
    child: Row(children: [
      if (icon != null) ...[
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 12),
      ],
      Expanded(
          child: Text(translate(text),
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: chosen ? FontWeight.w600 : FontWeight.w400,
                  color: color))),
      const SizedBox(width: 20),
      Icon(Icons.check_rounded,
          size: 18, color: chosen ? g.accent : Colors.transparent),
    ]),
  );
}

class PeerViewDropdown extends StatefulWidget {
  const PeerViewDropdown({super.key});

  @override
  State<PeerViewDropdown> createState() => _PeerViewDropdownState();
}

class _PeerViewDropdownState extends State<PeerViewDropdown> {
  @override
  Widget build(BuildContext context) {
    const choices = {
      PeerUiType.grid: (Icons.grid_view_rounded, 'Big tiles'),
      PeerUiType.tile: (Icons.view_agenda_rounded, 'Small tiles'),
      PeerUiType.list: (Icons.view_list_rounded, 'List'),
    };
    final fixed = isOptionFixed(kOptionPeerCardUiType);
    final List<PopupMenuEntry> items = [
      _menuTitle(context, 'Change view'),
      for (final e in choices.entries)
        _menuChoice(context, e.value.$2, peerCardUiType.value == e.key,
            icon: e.value.$1,
            onTap: fixed
                ? null
                : () async {
                    peerCardUiType.value = e.key;
                    setState(() {});
                    await bind.setLocalFlutterOption(
                        k: kOptionPeerCardUiType, v: e.key.index.toString());
                  }),
    ];

    var menuPos = RelativeRect.fromLTRB(0, 0, 0, 0);
    return _hoverAction(
        context: context,
        toolTip: translate('Change view'),
        child: Icon(
          peerCardUiType.value == PeerUiType.grid
              ? Icons.grid_view_rounded
              : peerCardUiType.value == PeerUiType.list
                  ? Icons.view_list_rounded
                  : Icons.view_agenda_rounded,
          size: 18,
        ),
        onTapDown: (details) {
          final x = details.globalPosition.dx;
          final y = details.globalPosition.dy;
          menuPos = RelativeRect.fromLTRB(x, y, x, y);
        },
        onTap: () => showMenu(
              context: context,
              position: menuPos,
              items: items,
              elevation: 0,
            ));
  }
}

/// What can be chosen, what is chosen, and where that is saved.
(List<String>, RxString, String) _sorting(
        {required bool isRecent, required bool isRdp, bool isChat = false}) =>
    isChat
        ? (chatSorts, chatSort, kOptionChatSorting)
        : isRdp
            ? (rdpSorts, rdpSort, kOptionRdpSorting)
            : isRecent
                ? (
                    PeerSortType.recentValues,
                    recentPeerSort,
                    kOptionRecentPeerSorting
                  )
                : (PeerSortType.values, peerSort, kOptionPeerSorting);

class PeerSortDropdown extends StatefulWidget {
  final bool isRecent;
  final bool isRdp;
  final bool isChat;
  const PeerSortDropdown(
      {super.key,
      this.isRecent = false,
      this.isRdp = false,
      this.isChat = false});

  @override
  State<PeerSortDropdown> createState() => _PeerSortDropdownState();
}

class _PeerSortDropdownState extends State<PeerSortDropdown> {
  _PeerSortDropdownState() {
    if (!PeerSortType.values.contains(peerSort.value)) {
      _loadLocalOptions();
    }
  }

  void _loadLocalOptions() {
    peerSort.value = PeerSortType.remoteId;
    bind.setLocalFlutterOption(
      k: kOptionPeerSorting,
      v: peerSort.value,
    );
  }

  @override
  Widget build(BuildContext context) {
    final (values, active, optionKey) = _sorting(
        isRecent: widget.isRecent, isRdp: widget.isRdp, isChat: widget.isChat);
    return Obx(() {
      final List<PopupMenuEntry> items = [
        _menuTitle(context, 'Sort by'),
        for (final e in values)
          _menuChoice(context, e, active.value == e, onTap: () async {
            active.value = e;
            setState(() {});
            await bind.setLocalFlutterOption(k: optionKey, v: e);
          }),
      ];

      var menuPos = RelativeRect.fromLTRB(0, 0, 0, 0);
      return _hoverAction(
        context: context,
        toolTip: translate('Sort by'),
        child: Icon(
          Icons.sort_rounded,
          size: 18,
        ),
        onTapDown: (details) {
          final x = details.globalPosition.dx;
          final y = details.globalPosition.dy;
          menuPos = RelativeRect.fromLTRB(x, y, x, y);
        },
        onTap: () => showMenu(
          context: context,
          position: menuPos,
          items: items,
          elevation: 0,
        ),
      );
    });
  }
}

/// Room sorting dropdown placed next to Refresh in the LAN Bridge tab header,
/// matching [PeerSortDropdown] across all other tabs for visual consistency.
class LanRoomSortDropdown extends StatelessWidget {
  const LanRoomSortDropdown({super.key});

  @override
  Widget build(BuildContext context) {
    var menuPos = RelativeRect.fromLTRB(0, 0, 0, 0);
    return Obx(() {
      final mode = lanModel.sortMode.value;
      final asc = lanModel.sortAscending.value;
      final rooms = lanModel.status.value.rooms;
      final g = Glass.of(context);

      PopupMenuItem choice(LanRoomSort target, String label, IconData icon) {
        final chosen = mode == target;
        final color = chosen ? g.accent : g.text;
        return PopupMenuItem(
          height: 38,
          onTap: () => lanModel.selectSort(target, rooms),
          child: Row(children: [
            Icon(icon, size: 17, color: color),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                translate(label),
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: chosen ? FontWeight.w600 : FontWeight.w400,
                  color: color,
                ),
              ),
            ),
            const SizedBox(width: 16),
            if (chosen && target != LanRoomSort.custom)
              Icon(
                asc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                size: 16,
                color: g.accent,
              )
            else
              Icon(
                Icons.check_rounded,
                size: 18,
                color: chosen ? g.accent : Colors.transparent,
              ),
          ]),
        );
      }

      return _hoverAction(
        context: context,
        toolTip: translate('Sort by'),
        child: const Icon(Icons.sort_rounded, size: 18),
        onTapDown: (details) {
          final x = details.globalPosition.dx;
          final y = details.globalPosition.dy;
          menuPos = RelativeRect.fromLTRB(x, y, x, y);
        },
        onTap: () => showMenu(
          context: context,
          position: menuPos,
          items: [
            _menuTitle(context, 'Sort by'),
            choice(LanRoomSort.joined, 'Join time', Icons.schedule_rounded),
            choice(LanRoomSort.alphabetical, 'Alphabetical',
                Icons.sort_by_alpha_rounded),
            choice(LanRoomSort.custom, 'Custom order',
                Icons.drag_indicator_rounded),
          ],
          elevation: 0,
        ),
      );
    });
  }
}

final _searching = false.obs;
final _recentRefreshing = false.obs;
final _favRefreshing = false.obs;
final _groupRefreshing = false.obs;
final _bridgeRefreshing = false.obs;

/// Looks for the devices on this network now. The answers show up as they come, most of them at once.
Future<void> _searchNearby() async {
  if (_searching.value) return;
  _searching.value = true;
  try {
    await bind.mainDiscover();
    await Future.delayed(const Duration(milliseconds: 1500));
  } finally {
    _searching.value = false;
  }
}

/// Manually checks online/offline status of recent sessions using 5 pings each.
Future<void> _refreshRecent() async {
  if (_recentRefreshing.value) return;
  _recentRefreshing.value = true;
  try {
    final ids = gFFI.recentPeersModel.peers.map((p) => p.id).toList();
    await probeDevices5x(ids: ids);
  } finally {
    _recentRefreshing.value = false;
  }
}

/// Manually checks online/offline status of favorite devices using 5 pings each.
Future<void> _refreshFavorites() async {
  if (_favRefreshing.value) return;
  _favRefreshing.value = true;
  try {
    final ids = gFFI.favoritePeersModel.peers.map((p) => p.id).toList();
    await probeDevices5x(ids: ids);
  } finally {
    _favRefreshing.value = false;
  }
}

/// Manually checks online/offline status of My Devices using 5 pings each.
Future<void> _refreshGroup() async {
  if (_groupRefreshing.value) return;
  _groupRefreshing.value = true;
  try {
    final ids = gFFI.groupModel.peers.map((p) => p.id).toList();
    await probeDevices5x(ids: ids);
  } finally {
    _groupRefreshing.value = false;
  }
}

/// Manually checks online/offline status of all LAN Bridge room members using 5 pings each.
Future<void> _refreshBridge() async {
  if (_bridgeRefreshing.value) return;
  _bridgeRefreshing.value = true;
  try {
    final targets = <Map<String, String>>[];
    final seen = <String>{};
    for (final room in lanModel.status.value.rooms) {
      for (final m in room.members) {
        if (m.me) continue;
        final key = m.node.isNotEmpty ? m.node : m.device.toLowerCase();
        if (key.isEmpty || !seen.add(key)) continue;
        targets.add({
          if (m.device.isNotEmpty) 'id': m.device,
          if (m.node.isNotEmpty) 'node': m.node,
        });
      }
    }
    await probeDevices5x(targets: targets);
  } finally {
    _bridgeRefreshing.value = false;
  }
}

class RefreshWidget extends StatefulWidget {
  final VoidCallback onPressed;
  final Widget child;
  final RxBool? spinning;
  const RefreshWidget(
      {super.key, required this.onPressed, required this.child, this.spinning});

  @override
  State<RefreshWidget> createState() => RefreshWidgetState();
}

class RefreshWidgetState extends State<RefreshWidget> {
  double turns = 0.0;
  bool hover = false;

  @override
  void initState() {
    super.initState();
    widget.spinning?.listen((v) {
      if (v && mounted) {
        setState(() {
          turns += 1;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final deco = BoxDecoration(
      color: Glass.of(context).control,
      borderRadius: BorderRadius.circular(9),
    );
    return AnimatedRotation(
        turns: turns,
        duration: const Duration(milliseconds: 900),
        curve: Curves.easeInOut,
        onEnd: () {
          if (widget.spinning?.value == true && mounted) {
            setState(() => turns += 1.0);
          }
        },
        child: Container(
          padding: EdgeInsets.all(4.0),
          margin: EdgeInsets.symmetric(horizontal: 1),
          decoration: hover ? deco : null,
          child: InkWell(
              borderRadius: BorderRadius.circular(9),
              hoverColor: Colors.transparent,
              onTap: () {
                if (mounted) setState(() => turns += 1.0);
                widget.onPressed();
              },
              onHover: (value) {
                if (mounted) {
                  setState(() {
                    hover = value;
                  });
                }
              },
              child: widget.child),
        ));
  }
}

Widget _hoverAction(
    {required BuildContext context,
    required Widget child,
    required Function() onTap,
    required String toolTip,
    GestureTapDownCallback? onTapDown,
    RxBool? hoverableWhenfalse,
    EdgeInsetsGeometry padding = const EdgeInsets.all(7.0)}) {
  final hover = false.obs;
  final deco = BoxDecoration(
    color: Glass.of(context).control,
    borderRadius: BorderRadius.circular(9),
  );
  return Tooltip(
    message: toolTip,
    child: Obx(
      () => Container(
          margin: EdgeInsets.symmetric(horizontal: 1),
          decoration:
              (hover.value || hoverableWhenfalse?.value == false) ? deco : null,
          child: InkWell(
              borderRadius: BorderRadius.circular(9),
              hoverColor: Colors.transparent,
              onHover: (value) => hover.value = value,
              onTap: onTap,
              onTapDown: onTapDown,
              child: Container(padding: padding, child: child))),
    ),
  );
}
