import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/glass.dart';
import 'package:flutter_hbb/common/widgets/peer_tab_page.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/mobile/pages/home_page.dart';
import 'package:flutter_hbb/models/peer_tab_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _Binding extends Fake implements RustdeskImpl {
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) => '';

  @override
  Future<void> setLocalFlutterOption(
          {required String k, required String v, dynamic hint}) async {}

  @override
  bool isDisableAb({dynamic hint}) => true;

  @override
  bool isDisableAccount({dynamic hint}) => true;

  @override
  bool isDisableGroupPanel({dynamic hint}) => false;

  @override
  String mainGetBuildinOption({required String key, dynamic hint}) => '';

  @override
  Future<void> mainLoadRecentPeers({dynamic hint}) async {}

  @override
  Future<void> mainLoadFavPeers({dynamic hint}) async {}

  @override
  Future<void> mainLoadLanPeers({dynamic hint}) async {}

  @override
  Future<void> mainDiscover({dynamic hint}) async {}

  @override
  Future<String> mainGetCommon({required String key, dynamic hint}) async =>
      '{}';

  @override
  bool mainIsLogin({dynamic hint}) => false;

  @override
  Future<String> mainGetApiServer({dynamic hint}) async => '';

  @override
  Future<List<String>> mainGetFav({dynamic hint}) async => const [];

  @override
  Future<String> mainGetMyId({dynamic hint}) async => '123456789';

  @override
  Future<String> mainGetOption({required String key, dynamic hint}) async => '';

  @override
  String mainGetOptionSync({required String key, dynamic hint}) => '';

  @override
  Future<void> mainQueryOnlines({required List<String> ids, dynamic hint}) async {}

  @override
  bool mainIsOptionFixed({required String key, dynamic hint}) => false;

  @override
  bool isIncomingOnly({dynamic hint}) => false;

  @override
  bool isOutgoingOnly({dynamic hint}) => false;

  @override
  bool isDisableSettings({dynamic hint}) => false;

  @override
  String mainGetUserDefaultOption({required String key, dynamic hint}) => '';

  @override
  Future<void> mainLoadPeers({required String name, dynamic hint}) async {}
}

void main() {
  testWidgets('phone top bar fits all 8 tabs with zero Obx errors',
      (tester) async {
    isTest = true;
    stateGlobal.isPortrait.value = true;
    addTearDown(() {
      stateGlobal.isPortrait.value = false;
      tester.view.reset();
    });

    platformFFI.setBindingForTesting(_Binding());
    await initGlobalFFI();
    // Enable all 8 Android/desktop tabs (active, recent, fav, lan, group, rdp, chat, bridge).
    final tabs = gFFI.peerTabModel;
    for (final i in [8, 0, 1, 2, 4, 6, 7, 5]) {
      tabs.isEnabled[i] = true;
      tabs.setTabVisible(i, true);
    }
    tabs.isEnabled[PeerTabIndex.ab.index] = false;

    // Smallest typical Android phone width (360dp with 12dp ConnectionPage margins -> 336dp).
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: gFFI.peerTabModel),
          ChangeNotifierProvider.value(value: gFFI.ffiModel),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: PeerTabPage(forcePhoneBar: true),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Every single tab must render without throwing (especially Chats & Active!).
    for (final idx in [
      PeerTabIndex.chat.index,
      PeerTabIndex.active.index,
      PeerTabIndex.rdp.index,
      PeerTabIndex.bridge.index,
      PeerTabIndex.recent.index,
    ]) {
      tabs.setCurrentTab(idx);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull,
          reason: 'Tab index $idx threw an error on phone bar');
    }

    // Check Chats tab fits cleanly with positive gap before the right More/filter button.
    tabs.setCurrentTab(PeerTabIndex.chat.index);
    await tester.pumpAndSettle();
    final lanTabIcon = find.byIcon(PeerTabModel.icons[PeerTabIndex.bridge.index]);
    final moreBtn = find.byTooltip('More');
    expect(lanTabIcon, findsOneWidget);
    expect(moreBtn, findsOneWidget);
    final lanRight = tester.getBottomRight(lanTabIcon).dx;
    final moreLeft = tester.getTopLeft(moreBtn).dx;
    expect(moreLeft - lanRight, greaterThanOrEqualTo(6.0),
        reason:
            'LAN Bridge tab ($lanRight) must not touch phone filter button ($moreLeft)');
    // Drain the 300ms online-check timer started by RecentPeersView.
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('mobile bottom bar floats as a compact centered island on phone and tablet',
      (tester) async {
    final pages = [
      _FakePage('Bağlantı', const Icon(Icons.connected_tv)),
      _FakePage('Ekranı Paylaş', const Icon(Icons.mobile_screen_share)),
      _FakePage('Ayarlar', const Icon(Icons.settings)),
    ];
    for (final width in [360.0, 1024.0]) {
      var selected = 0;
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: const SizedBox.expand(),
              bottomNavigationBar: MobileNavIsland(
                pages: pages,
                selectedIndex: selected,
                onSelect: (i) => setState(() => selected = i),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final panel = find.byType(GlassPanel);
      expect(panel, findsOneWidget);
      final rect = tester.getRect(panel);
      // Compact island: stays narrow even on wide tablets, and centered horizontally.
      expect(rect.width, lessThan(240));
      expect(rect.center.dx, closeTo(width / 2, 1.0));
      await tester.tap(find.byTooltip('Ayarlar'));
      await tester.pumpAndSettle();
      expect(selected, 2);
    }
    tester.view.reset();
  });
}

class _FakePage extends StatelessWidget implements PageShape {
  @override
  final String title;
  @override
  final Widget icon;
  @override
  final List<Widget> appBarActions = const [];
  const _FakePage(this.title, this.icon);
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
