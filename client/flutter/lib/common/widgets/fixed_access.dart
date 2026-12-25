// A fixed name and password for this device.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../common.dart';
import '../../models/platform_model.dart';
import '../../models/server_model.dart';
import 'custom_password.dart';
import 'glass.dart';

final _namePattern = RegExp(r'^[a-zA-Z][\w-]{5,15}$');

/// Returns the key of an error message, or null when the name can be used.
String? checkDeviceName(String name) =>
    _namePattern.hasMatch(name) ? null : 'device-name-rule';

String? checkFixedPassword(String password, String again) {
  if (permanentPasswordRules.any((r) => !r.validate(password))) {
    return 'fixed-password-rule';
  }
  return password == again ? null : 'The confirmation is not identical.';
}

Future<bool> hasFixedPassword() async =>
    await bind.mainGetCommon(key: 'permanent-password-set') == 'true';

Future<String> _changeId(String name) async {
  await bind.mainChangeId(newId: name);
  var status = await bind.mainGetAsyncStatus();
  while (status == ' ') {
    await Future.delayed(const Duration(milliseconds: 100));
    status = await bind.mainGetAsyncStatus();
  }
  return status;
}

/// A number that the app made up, not a name that the user chose.
bool isRandomId(String id) => RegExp(r'^[\d ]+$').hasMatch(id);

/// What a new random ID means for a device that has [id].
String renewIdText(String id) =>
    isRandomId(id) ? 'Renew ID' : 'back-to-random-id';

/// Sets an ID without asking the other devices, and waits until this device has it.
Future<bool> _setId(String key, String value) async {
  final old = await bind.mainGetMyId();
  await bind.mainSetCommon(key: key, value: value);
  for (var i = 0; i < 20; i++) {
    if (await bind.mainGetMyId() != old) return true;
    await Future.delayed(const Duration(milliseconds: 250));
  }
  return false;
}

void renewIdDialog({VoidCallback? onDone}) async {
  final title = renewIdText(await bind.mainGetMyId());
  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      close();
      if (!await _setId('renew-id', '')) return showToast(translate('Failed'));
      onDone?.call();
      showToast(translate('Successful'));
    }

    return CustomAlertDialog(
      title: Text(translate(title)),
      contentBoxConstraints: const BoxConstraints(maxWidth: 420),
      content: Text(translate('renew-id-tip'),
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

Future<bool> _askTakeOver(String name) async {
  final yes = await gFFI.dialogManager.show<bool>((setState, close, context) {
    return CustomAlertDialog(
      title: Text(name),
      contentBoxConstraints: const BoxConstraints(maxWidth: 420),
      content: Text(translate('take-over-name-tip'),
          style: const TextStyle(fontSize: 14, height: 1.45)),
      actions: [
        dialogButton('Cancel', onPressed: () => close(false), isOutline: true),
        dialogButton('Take over', onPressed: () => close(true)),
      ],
      onSubmit: () => close(true),
      onCancel: () => close(false),
    );
  });
  return yes == true;
}

void fixedAccessDialog({VoidCallback? onSaved}) async {
  final currentId = await bind.mainGetMyId();
  final hasPassword = await hasFixedPassword();
  // A number was assigned by the app, a name was chosen by the user.
  final currentName = checkDeviceName(currentId) == null ? currentId : '';
  final name = TextEditingController(text: currentName);
  final password = TextEditingController();
  final again = TextEditingController();
  String? nameError;
  String? passwordError;
  var busy = false;
  var hidden = true;

  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      final newName = name.text.trim();
      final newPassword = password.text;
      final changesName = newName.isNotEmpty && newName != currentName;
      // The password may stay empty only when one exists already.
      final changesPassword = newPassword.isNotEmpty || !hasPassword;
      setState(() {
        nameError = changesName ? checkDeviceName(newName) : null;
        // Whoever sees the password needs no second try to notice a typing error.
        passwordError = changesPassword
            ? checkFixedPassword(newPassword, hidden ? again.text : newPassword)
            : null;
      });
      if (nameError != null || passwordError != null) return;
      setState(() => busy = true);
      if (changesPassword &&
          !await bind.mainSetPermanentPasswordWithResult(
              password: newPassword)) {
        setState(() {
          busy = false;
          passwordError = 'Failed';
        });
        return;
      }
      if (changesPassword) {
        final model = gFFI.serverModel;
        await model.setVerificationMethod(kUsePermanentPassword);
        if (model.approveMode == 'click') {
          await model.setApproveMode(defaultOptionApproveMode);
        }
        await model.updatePasswordModel();
      }
      if (changesName) {
        var error = await _changeId(newName);
        // The name may belong to this computer from before Windows was installed again.
        if (error == 'id-of-another' && await _askTakeOver(newName)) {
          error = await _setId('take-id', newName) ? '' : 'Failed';
        }
        if (error.isNotEmpty) {
          setState(() {
            busy = false;
            nameError = error;
          });
          return;
        }
      }
      close();
      onSaved?.call();
      showToast(translate('Successful'));
    }

    final g = Glass.of(context);
    Widget label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6, top: 14),
        child: Text(translate(text),
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)));

    Widget passwordField(TextEditingController c, String hint, String? error,
            {Widget? action}) =>
        TextField(
          controller: c,
          obscureText: hidden,
          enabled: !busy,
          maxLength: bind.mainMaxEncryptLen(),
          onChanged: (_) {
            if (passwordError != null) setState(() => passwordError = null);
          },
          decoration: InputDecoration(
            hintText: translate(hint),
            counterText: '',
            errorText: error == null ? null : translate(error),
            errorMaxLines: 2,
            suffixIcon: action == null
                ? null
                : Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: action),
            suffixIconConstraints: const BoxConstraints(),
          ),
        ).workaroundFreezeLinuxMint();

    return CustomAlertDialog(
      title: Text(translate('Fixed access')),
      contentBoxConstraints: const BoxConstraints(minWidth: 400, maxWidth: 440),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(translate('fixed-access-tip'),
              style: TextStyle(fontSize: 13, height: 1.4, color: g.textDim)),
          Row(children: [
            Expanded(child: label('Connection name')),
            if (currentName.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: TextButton.icon(
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: Text(translate('back-to-random-id')),
                  style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact),
                  onPressed: busy
                      ? null
                      : () {
                          close();
                          renewIdDialog(onDone: onSaved);
                        },
                ),
              ),
          ]),
          TextField(
            controller: name,
            autofocus: isDesktop,
            enabled: !busy,
            inputFormatters: [LengthLimitingTextInputFormatter(16)],
            onChanged: (_) {
              if (nameError != null) setState(() => nameError = null);
            },
            decoration: InputDecoration(
              hintText: currentName.isEmpty ? currentId : null,
              errorText: nameError == null ? null : translate(nameError!),
              errorMaxLines: 2,
            ),
          ).workaroundFreezeLinuxMint(),
          label('Permanent password'),
          passwordField(
              password,
              hasPassword ? 'fixed-password-unchanged' : 'fixed-password-rule',
              hidden ? null : passwordError,
              action: GlassIconButton(
                icon: hidden
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
                tooltip: translate(hidden ? 'Show password' : 'Hide password'),
                onPressed: () => setState(() {
                  hidden = !hidden;
                  again.clear();
                  passwordError = null;
                }),
              )),
          if (hidden) ...[
            const SizedBox(height: 10),
            passwordField(again, 'Confirmation', passwordError),
          ],
          if (busy)
            const Padding(
                padding: EdgeInsets.only(top: 14),
                child: LinearProgressIndicator()),
        ],
      ),
      actions: [
        dialogButton('Cancel', onPressed: busy ? null : close, isOutline: true),
        dialogButton('OK', onPressed: busy ? null : submit),
      ],
      onSubmit: busy ? null : submit,
      onCancel: busy ? null : close,
    );
  });
}
