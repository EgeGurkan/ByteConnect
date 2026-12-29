import 'dart:convert';

import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/link_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  final done = <String>[];
  var favs = <String>['sevilen'];
  final hidden = <String>{};

  @override
  Future<List<String>> mainGetFav({dynamic hint}) async => favs;

  @override
  Future<void> mainRemovePeer({required String id, dynamic hint}) async =>
      done.add('gone $id');

  @override
  Future<void> mainSetPeerOption(
      {required String id,
      required String key,
      required String value,
      dynamic hint}) async {
    done.add('$key $id');
    hidden.add(id);
  }

  @override
  Future<String> mainGetPeerOption(
          {required String id, required String key, dynamic hint}) async =>
      key == kOptionNotRecent && hidden.contains(id) ? 'Y' : '';

  @override
  Future<String> mainGetCommon({required String key, dynamic hint}) async =>
      '{}';

  @override
  Future<void> mainLoadRecentPeers({dynamic hint}) async => done.add('read');
}

void main() {
  final status = LinkStatus(jsonDecode(
      '{"devices":[{"id":"Ofis-PC","listed":true},{"id":"123","known":true}]}'));

  test('a device of the lists keeps its password when only its session goes',
      () async {
    final core = _Binding();
    platformFFI.setBindingForTesting(core);
    linkModel.status = status;
    await forgetSessions(['Ofis-PC', 'sevilen', '123', '456']);
    expect(core.done, [
      '$kOptionNotRecent Ofis-PC',
      '$kOptionNotRecent sevilen',
      'gone 123',
      'gone 456',
      'read',
    ]);
  });

  test('what no list shows any more goes, and nothing else', () async {
    final core = _Binding()..hidden.addAll(['sevilen', 'eski']);
    platformFFI.setBindingForTesting(core);
    linkModel.status = status;
    // Still a favorite, still a device, still in the last sessions.
    await forgetUnlisted(['sevilen', 'Ofis-PC', '456']);
    expect(core.done, isEmpty);
    core.favs = [];
    await forgetUnlisted(['sevilen', 'eski']);
    expect(core.done, ['gone sevilen', 'gone eski']);
  });
}
