import 'package:flutter/material.dart';
import 'package:flutter_hbb/mobile/pages/server_page.dart';
import 'package:flutter_hbb/mobile/pages/settings_page.dart';
import 'package:flutter_hbb/web/settings_page.dart';
import 'package:get/get.dart';
import '../../common.dart';
import '../../common/widgets/chats.dart';
import '../../common/widgets/device_name.dart';
import '../../common/widgets/floating_notice.dart';
import '../../common/widgets/glass.dart';
import '../../common/widgets/look_switches.dart';
import '../../models/peer_tab_model.dart';
import '../../models/platform_model.dart';
import '../../models/state_model.dart';
import 'connection_page.dart';

abstract class PageShape extends Widget {
  final String title = "";
  final Widget icon = Icon(null);
  final List<Widget> appBarActions = [];
}

class HomePage extends StatefulWidget {
  static final homeKey = GlobalKey<HomePageState>();

  HomePage() : super(key: homeKey);

  @override
  HomePageState createState() => HomePageState();
}

class HomePageState extends State<HomePage> {
  var _selectedIndex = 0;
  int get selectedIndex => _selectedIndex;
  final List<PageShape> _pages = [];
  bool get isChatPageCurrentTab =>
      isAndroid &&
      _selectedIndex == 0 &&
      gFFI.peerTabModel.currentTab == PeerTabIndex.chat.index;

  /// Where the user finds the sessions that wait.
  void showActiveSessions() {
    setState(() => _selectedIndex = 0);
    final tabs = gFFI.peerTabModel;
    tabs.setTabVisible(PeerTabIndex.active.index, true);
    tabs.setCurrentTab(PeerTabIndex.active.index);
  }

  /// Opens the Chats tab in the top bar (same place as on desktop).
  void showChats() {
    setState(() => _selectedIndex = 0);
    final tabs = gFFI.peerTabModel;
    tabs.setTabVisible(PeerTabIndex.chat.index, true);
    tabs.setCurrentTab(PeerTabIndex.chat.index);
    gFFI.chatModel.hideChatIconOverlay();
    gFFI.chatModel.hideChatWindowOverlay();
    gFFI.chatModel.mobileClearClientUnread(gFFI.chatModel.currentKey.connId);
  }

  void refreshPages() {
    setState(() {
      initPages();
    });
  }

  @override
  void initState() {
    super.initState();
    initPages();
    WidgetsBinding.instance.addPostFrameCallback((_) => askNameOnce(() {}));
  }

  void initPages() {
    _pages.clear();
    if (!bind.isIncomingOnly()) {
      _pages.add(ConnectionPage(
        appBarActions: [],
      ));
    }
    if (isAndroid && !bind.isOutgoingOnly()) {
      _pages.add(ServerPage());
    }
    _pages.add(SettingsPage());
  }

  @override
  Widget build(BuildContext context) {
    return WillPopScope(
        onWillPop: () async {
          if (_selectedIndex != 0) {
            setState(() {
              _selectedIndex = 0;
            });
          } else if (isChatPageCurrentTab && gFFI.chatModel.page != null) {
            gFFI.chatModel.leavePage();
          } else if (chatMarked.value != null) {
            chatMarked.value = null;
          } else if (gFFI.peerTabModel.multiSelectionMode) {
            gFFI.peerTabModel.setMultiSelectionMode(false);
          } else {
            return true;
          }
          return false;
        },
        child: GlassBackground(
            child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            centerTitle: false,
            title: const Text('Byte Connect'),
            actions: [
              ..._pages.elementAt(_selectedIndex).appBarActions,
              const LanguageButton(),
              // Its name is in the chosen language.
              ThemeButton(key: ValueKey(currentLanguage())),
              const SizedBox(width: 8),
            ],
          ),
          bottomNavigationBar: MobileNavIsland(
            key: navigationBarKey,
            pages: _pages,
            selectedIndex: _selectedIndex,
            onSelect: (index) => setState(() {
              if (_selectedIndex != index) {
                _selectedIndex = index;
                if (isChatPageCurrentTab) {
                  gFFI.chatModel.hideChatIconOverlay();
                  gFFI.chatModel.hideChatWindowOverlay();
                  gFFI.chatModel.mobileClearClientUnread(
                      gFFI.chatModel.currentKey.connId);
                }
              }
            }),
          ),
          body: Stack(
            // Without this it is only as high as a short page, and the notice goes up with it.
            fit: StackFit.expand,
            children: [
              _pages.elementAt(_selectedIndex),
              const FloatingNoticeOverlay.mobile(),
            ],
          ),
        )));
  }
}

class MobileNavIsland extends StatelessWidget {
  final List<PageShape> pages;
  final int selectedIndex;
  final ValueChanged<int> onSelect;

  const MobileNavIsland({
    super.key,
    required this.pages,
    required this.selectedIndex,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
        child: Align(
          heightFactor: 1,
          alignment: Alignment.bottomCenter,
          child: GlassPanel(
            radius: 999,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (int i = 0; i < pages.length; i++) ...[
                    if (i > 0) const SizedBox(width: 4),
                    _item(g, pages[i], i == selectedIndex, () => onSelect(i)),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _item(Glass g, PageShape page, bool selected, VoidCallback onTap) {
    final color = selected ? g.accent : g.textDim;
    return Tooltip(
      message: page.title,
      child: Semantics(
        button: true,
        selected: selected,
        label: page.title,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              padding:
                  const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              decoration: BoxDecoration(
                color: selected
                    ? g.accent.withOpacity(0.18)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: selected
                      ? g.accent.withOpacity(0.32)
                      : Colors.transparent,
                  width: 1,
                ),
              ),
              child: IconTheme(
                data: IconThemeData(size: 22, color: color),
                child: page.icon,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class WebHomePage extends StatelessWidget {
  final connectionPage =
      ConnectionPage(appBarActions: <Widget>[const WebSettingsPage()]);

  @override
  Widget build(BuildContext context) {
    stateGlobal.isInMainPage = true;
    handleUnilink(context);
    return Scaffold(
      // backgroundColor: MyTheme.grayBg,
      appBar: AppBar(
        centerTitle: true,
        title: Text("${bind.mainGetAppNameSync()} (Preview)"),
        actions: connectionPage.appBarActions,
      ),
      body: connectionPage,
    );
  }

  handleUnilink(BuildContext context) {
    if (webInitialLink.isEmpty) {
      return;
    }
    final link = webInitialLink;
    webInitialLink = '';
    final splitter = ["/#/", "/#", "#/", "#"];
    var fakelink = '';
    for (var s in splitter) {
      if (link.contains(s)) {
        var list = link.split(s);
        if (list.length < 2 || list[1].isEmpty) {
          return;
        }
        list.removeAt(0);
        fakelink = "rustdesk://${list.join(s)}";
        break;
      }
    }
    if (fakelink.isEmpty) {
      return;
    }
    final uri = Uri.tryParse(fakelink);
    if (uri == null) {
      return;
    }
    final args = urlLinkToCmdArgs(uri);
    if (args == null || args.isEmpty) {
      return;
    }
    bool isFileTransfer = false;
    bool isViewCamera = false;
    bool isTerminal = false;
    String? id;
    String? password;
    var loginMethod = '';
    for (int i = 0; i < args.length; i++) {
      switch (args[i]) {
        case '--connect':
        case '--play':
          id = args[i + 1];
          i++;
          break;
        case '--file-transfer':
          isFileTransfer = true;
          id = args[i + 1];
          i++;
          break;
        case '--view-camera':
          isViewCamera = true;
          id = args[i + 1];
          i++;
          break;
        case '--terminal':
          isTerminal = true;
          id = args[i + 1];
          i++;
          break;
        case '--terminal-admin':
          setEnvTerminalAdmin();
          isTerminal = true;
          id = args[i + 1];
          i++;
          break;
        case '--password':
          password = args[i + 1];
          i++;
          break;
        case '--request-approval':
          loginMethod = 'request-approval';
          break;
        default:
          break;
      }
    }
    if (id != null) {
      connect(context, id, 
        isFileTransfer: isFileTransfer, 
        isViewCamera: isViewCamera, 
        isTerminal: isTerminal,
        loginMethod: loginMethod,
        password: password);
    }
  }
}
