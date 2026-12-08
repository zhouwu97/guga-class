import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/school_import/autofill.dart';

void main() {
  SchoolAutofill memory([String? initial]) {
    String? stored = initial;
    return SchoolAutofill(
      read: () async => stored,
      write: (value) async => stored = value,
    );
  }

  const sylu = (
    school: 'sylu/undergraduate',
    name: '沈阳理工大学',
    user: '2203050127',
    password: 'p@ss"\'</script>\\',
  );

  test('只给绑定的那所学校填，换学校、关开关、没填密码都不填', () async {
    final fill = memory();
    await fill.load();
    expect(fill.loginFor('sylu/undergraduate'), isNull);

    await fill.save(sylu);
    expect(fill.enabled, isTrue);
    expect(fill.loginFor('sylu/undergraduate'), sylu);
    expect(fill.loginFor('nju/undergraduate'), isNull);
    expect(fill.loginFor(null), isNull);

    await fill.setEnabled(false);
    expect(fill.loginFor('sylu/undergraduate'), isNull);
    expect(fill.login, sylu, reason: '关掉开关不删学号密码');

    await fill.save((
      school: sylu.school,
      name: sylu.name,
      user: '2203050127',
      password: '',
    ));
    expect(fill.loginFor('sylu/undergraduate'), isNull);
  });

  test('保存后重新读回来一样；断开别的学校不清，断开本校才清', () async {
    String? stored;
    SchoolAutofill open() => SchoolAutofill(
      read: () async => stored,
      write: (value) async => stored = value,
    );
    await open().save(sylu);
    final again = open();
    await again.load();
    expect(again.enabled, isTrue);
    expect(again.login, sylu);

    await again.clear(school: 'nju/undergraduate');
    expect(again.login, sylu);
    await again.clear(school: 'sylu/undergraduate');
    expect(again.login, isNull);
    expect(again.enabled, isFalse);
    expect(stored, isNull, reason: '清除后加密区里不留记录');
  });

  test('读到坏数据当作没开', () async {
    final fill = memory('{bad json');
    await fill.load();
    expect(fill.enabled, isFalse);
    expect(fill.login, isNull);
  });

  test('填表脚本只在本校网址执行，学号密码按 JSON 转义', () {
    final script = autofillScript('https://jxw.sylu.edu.cn', sylu);
    expect(
      script,
      contains("location.origin !== ${jsonEncode('https://jxw.sylu.edu.cn')}"),
    );
    expect(script, contains('password = ${jsonEncode(sylu.password)}'));
    expect(script, isNot(contains(sylu.password)));
    expect(script, contains(r'/^(text|tel|number|email|password)?$/i'));
    // 沈理等教务页带老脚本库，会改写数组展开、find、includes 和部分元素方法，脚本只用下标循环。
    for (final fragile in [
      '...',
      '.find(',
      '.includes(',
      'getClientRects',
      'compareDocumentPosition',
      '=>',
    ]) {
      expect(script, isNot(contains(fragile)), reason: '不要用 $fragile');
    }
  });
}
