import 'package:flutter_hbb/common/widgets/device_name.dart';
import 'package:flutter_hbb/common/widgets/fixed_access.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a name that says nothing is refused, in any spelling', () {
    for (final name in [
      'Administrator', 'administrator ', 'ADMIN', 'Admin-1', 'User', 'USER 2', //
      'root', 'Guest', 'Kullanıcı', 'KULLANICI', 'Yönetici', 'YÖNETİCİ',
      'Bilgisayar', 'my pc', 'My-Computer', 'Telefon', 'Android', 'localhost'
    ]) {
      expect(checkName(name), 'generic-name-tip', reason: name);
    }
  });

  test('a name without letters or with one of them is too short', () {
    for (final name in ['', ' ', 'a', '1234', '- -', '  x ']) {
      expect(checkName(name), 'name-too-short', reason: name);
    }
  });

  test('names of people and of devices are fine', () {
    for (final name in [
      'Deniz', 'DENIZ', 'DESKTOP-ABC1234', 'Pixel 9', 'Annemin Telefonu', //
      'Salon Bilgisayarı', 'ofis-pc', 'Adminur', 'Şule', '小米'
    ]) {
      expect(checkName(name), isNull, reason: name);
    }
  });

  test('the permanent password needs both cases and a sign', () {
    String? check(String p) => checkFixedPassword(p, p);
    for (final weak in [
      'Ab.12', 'abc.123', 'ABC.123', 'Abc1234', 'Abc 123', '......' //
    ]) {
      expect(check(weak), 'fixed-password-rule', reason: weak);
    }
    for (final good in ['Abc.de', 'Şifrem-1', 'çÇ_xyz', "it's OK"]) {
      expect(check(good), isNull, reason: good);
    }
    expect(checkFixedPassword('Abc.de', 'Abc.df'),
        'The confirmation is not identical.');
  });
}
