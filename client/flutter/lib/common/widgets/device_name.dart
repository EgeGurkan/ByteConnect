import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../common.dart';
import '../../models/platform_model.dart';
import 'dialog.dart';

const _option = 'device-name';
const _asked = 'device-name-asked';

/// Names that say nothing about whose device it is.
const _generic = {
  'administrator', 'administrators', 'admin', 'user', 'users', 'username',
  'guest', 'root', 'system', 'owner', 'default', 'defaultuser', 'public',
  'test', 'name', 'unknown', 'localhost', 'local', 'host', 'server', 'client',
  'pc', 'mypc', 'computer', 'mycomputer', 'laptop', 'notebook', 'desktop',
  'phone', 'myphone', 'tablet', 'device', 'mydevice', 'android', 'windows',
  'yonetici', 'kullanici', 'kullaniciadi', 'misafir', 'konuk', 'sistem', //
  'bilgisayar', 'bilgisayarim', 'telefon', 'telefonum', 'cihaz', 'cihazim',
  'istemci', 'sunucu', 'isim', 'ad', 'adim', 'deneme', 'varsayilan', 'genel',
  'byteconnect',
};

/// Without case, accents, numbers and signs: "Admin-2" and "KULLANICI" are generic too.
String _bare(String name) {
  const plain = {
    'ı': 'i', 'İ': 'i', 'ö': 'o', 'ü': 'u', 'ç': 'c', 'ş': 's', 'ğ': 'g', //
    'Ö': 'o', 'Ü': 'u', 'Ç': 'c', 'Ş': 's', 'Ğ': 'g', 'I': 'i', 'â': 'a'
  };
  return name
      .split('')
      .map((c) => plain[c] ?? c.toLowerCase())
      .join()
      .replaceAll(RegExp(r'[^\p{L}]+', unicode: true), '');
}

/// The key of an error message, or null for a name that others can recognise.
String? checkName(String name) {
  name = name.trim();
  if (name.length < 2 || !RegExp(r'\p{L}', unicode: true).hasMatch(name)) {
    return 'name-too-short';
  }
  return _generic.contains(_bare(name)) ? 'generic-name-tip' : null;
}

/// What the other devices see. Empty means the name that the system has.
String deviceName() {
  final own = bind.mainGetOptionSync(key: _option).trim();
  return own.isEmpty ? bind.mainGetCommonSync(key: 'hostname') : own;
}

/// The first start asks how this device is to be called. It suggests the name that it has.
void askNameOnce(VoidCallback done) {
  if (bind.mainGetOptionSync(key: _option).trim().isNotEmpty ||
      bind.mainGetLocalOption(key: _asked) == 'Y') {
    return;
  }
  _nameDialog(first: true, done: done);
}

void showDeviceName(VoidCallback done) => _nameDialog(first: false, done: done);

void _nameDialog({required bool first, required VoidCallback done}) {
  final input = TextEditingController(text: deviceName());
  String? error;
  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      final name = input.text.trim();
      // Empty goes back to the name of the system, once there is somebody who knows what that means.
      final e = name.isEmpty && !first ? null : checkName(name);
      if (e != null) return setState(() => error = translate(e));
      await bind.mainSetOption(key: _option, value: name);
      await bind.mainSetLocalOption(key: _asked, value: 'Y');
      close();
      done();
    }

    return CustomAlertDialog(
      title: Text(translate(first ? 'first-name-title' : 'Device name')),
      contentBoxConstraints: const BoxConstraints(maxWidth: 420),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(translate(first ? 'first-name-tip' : 'device-name-tip'),
              style: const TextStyle(fontSize: 14, height: 1.45)),
          const SizedBox(height: 12),
          DialogTextField(
            title: translate('Name'),
            controller: input,
            errorText: error,
            inputFormatters: [LengthLimitingTextInputFormatter(60)],
          ),
        ],
      ),
      actions: [
        if (!first) dialogButton('Cancel', onPressed: close, isOutline: true),
        dialogButton('OK', onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: first ? null : close,
    );
  }, tag: 'device-name', backDismiss: !first);
}
