// The connections of a phone or tablet that are open at the same time. A page only shows one of them: whoever
// goes back to the menu leaves the session running, and "Active connections" brings it back as it was. On a
// computer every session has a window of its own, see `active_sessions.dart`.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../common.dart';
import '../common/shared_state.dart';
import '../common/widgets/rdp_page.dart';
import '../mobile/pages/home_page.dart';
import '../mobile/pages/remote_page.dart';
import '../mobile/widgets/screen_turn.dart';
import 'call_model.dart';
import 'model.dart';
import 'platform_model.dart';
import 'rdp_model.dart';
import 'state_model.dart';

class LiveSession {
  /// The ID of the other device, or the key of an RDP computer.
  final String id;

  /// One of the two.
  final FFI? ffi;
  final RdpSession? rdp;

  /// The page was open once, so there is nothing to start any more.
  bool started = false;

  /// It ends as soon as its page is gone.
  bool closing = false;
  final Widget Function(LiveSession) _page;

  LiveSession._(this.id, this._page, {this.ffi, this.rdp});

  bool get isRdp => rdp != null;

  /// Whether the other side is there at this moment.
  bool get connected => isRdp
      ? rdp!.state == RdpState.connected
      : ffi!.ffiModel.pi.isSet.value && !ffi!.lost;
}

class LiveSessions with ChangeNotifier {
  final List<LiveSession> _all = [];
  List<LiveSession> get all => List.unmodifiable(_all);

  /// The one on the screen.
  LiveSession? _shown;
  LiveSession? get shown => _shown;

  /// Pages of sessions on the screen. A new one opens before the last one is gone.
  int _pages = 0;

  LiveSession? remote(String id) => _all
      .where((s) => !s.isRdp && s.id.toLowerCase() == id.toLowerCase())
      .firstOrNull;

  LiveSession? of(SessionID session) =>
      _all.where((s) => s.ffi?.sessionId == session).firstOrNull;

  /// Opens a session, or shows the one that is there already.
  void openRemote(String id,
      {String loginMethod = '',
      String? password,
      bool? isSharedPassword,
      bool? forceRelay}) {
    var s = remote(id);
    if (s == null) {
      s = LiveSession._(
          id,
          (s) => RemotePage(
              id: id,
              session: s,
              loginMethod: loginMethod,
              password: password,
              isSharedPassword: isSharedPassword,
              forceRelay: forceRelay),
          ffi: FFI(const Uuid().v4obj(), beside: baseFFI));
      _all.add(s);
      notifyListeners();
    }
    show(s);
  }

  void openRdp(RdpDevice d, String password) {
    var s = _all.where((s) => s.isRdp && s.id == d.key).firstOrNull;
    if (s == null) {
      s = LiveSession._(
          d.key,
          (s) => RdpPage(
              device: d,
              password: password,
              live: s,
              onClose: () => unawaited(close(s))),
          rdp: RdpSession(d, password));
      _all.add(s);
      s.rdp!.addListener(notifyListeners);
      notifyListeners();
    }
    show(s);
  }

  void show(LiveSession s) {
    final navigator = globalKey.currentState;
    if (navigator == null || !_all.contains(s)) return;
    if (_shown == s) return;
    if (_shown != null) _leave();
    _shown = s;
    // The page and everything that it opens ask for the session with this.
    frontSession.value = s.ffi;
    s.ffi?.away = false;
    s.rdp?.away = false;
    stateGlobal.isInMainPage = false;
    navigator.push(MaterialPageRoute(builder: (_) => s._page(s)));
  }

  void _leave() {
    final s = _shown;
    if (s == null) return;
    s.ffi?.away = true;
    s.rdp?.away = true;
    s.ffi?.chatModel.hideChatOverlay();
    _shown = null;
    Navigator.popUntil(globalKey.currentContext!, ModalRoute.withName('/'));
    stateGlobal.isInMainPage = true;
    // The list below did not follow what happened meanwhile.
    notifyListeners();
  }

  /// Another kind of page comes, which belongs to the app and not to this session.
  void makeRoom() {
    if (_shown == null) return;
    _leave();
    frontSession.value = null;
  }

  /// Back to the menu. The session goes on.
  void toMenu() {
    _leave();
    HomePage.homeKey.currentState?.showActiveSessions();
  }

  /// Ends it. When it is on the screen its page goes first, with the last picture.
  Future<void> close(LiveSession s) async {
    if (!_all.remove(s) || s.closing) return;
    s.closing = true;
    final onScreen = _shown == s;
    if (onScreen) _leave();
    notifyListeners();
    if (!onScreen) await _end(s);
  }

  /// Called by the page of a session.
  void pageOpened(LiveSession s) => _pages++;

  /// Called when the page is gone. Whether it was the last one: then the app looks as usual again.
  Future<bool> pageGone(LiveSession s) async {
    final last = --_pages == 0;
    if (last && _shown == s) {
      // Something else took the page away. The session waits behind the menu.
      _shown = null;
      s.ffi?.away = true;
      s.rdp?.away = true;
    }
    // The tree cannot change while it takes the page out.
    await Future.delayed(Duration.zero);
    if (frontSession.value == s.ffi && _shown != s) {
      frontSession.value = _shown?.ffi;
    }
    if (last && _pages == 0) {
      if (ScreenTurn.locked.value != null) unawaited(ScreenTurn.lock(null));
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
          overlays: SystemUiOverlay.values);
    }
    if (s.closing) await _end(s);
    return last;
  }

  final _ended = <LiveSession>{};

  Future<void> _end(LiveSession s) async {
    if (!_ended.add(s)) return;
    final ffi = s.ffi;
    if (ffi != null) {
      ffi.away = true;
      unawaited(bind.sessionClose(sessionId: ffi.sessionId));
      ffi.dialogManager.dismissAll();
      ffi.imageModel.disposeImage();
      ffi.cursorModel.disposeImages();
      await ffi.close();
      removeSharedStates(s.id);
      // The inner logic checks whether there is a voice call.
      ffi.chatModel.onVoiceCallClosed('End connection');
      callModel.controlOver(s.id);
    } else {
      s.rdp!.removeListener(notifyListeners);
      if (isAndroid) FFI.keepSessionAlive(s.rdp!, false);
      WakelockManager.disable(s.rdp!.awakeHere);
      s.rdp!.dispose();
    }
    _ended.remove(s);
  }

  /// Something about one of them changed.
  void changed() => notifyListeners();
}

final liveSessions = LiveSessions();
