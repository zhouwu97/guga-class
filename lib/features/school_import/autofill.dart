import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// 学号密码自动填入：只存在本机系统加密区（Android 加密存储、iOS 钥匙串），
/// 不进课表文件、存档和导出。只在保存时绑定的那所学校的登录页填，验证码和「登录」仍由用户自己点。
typedef SchoolLogin = ({
  String school,
  String name,
  String user,
  String password,
});

const _key = 'school.autofill';

class SchoolAutofill extends ChangeNotifier {
  SchoolAutofill({
    Future<String?> Function()? read,
    Future<void> Function(String? value)? write,
  }) : _read = read ?? (() => _vault.read(key: _key)),
       _write =
           write ??
           ((value) => value == null
               ? _vault.delete(key: _key)
               : _vault.write(key: _key, value: value));

  static const _vault = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );

  final Future<String?> Function() _read;
  final Future<void> Function(String?) _write;
  Future<void>? _loading;

  bool enabled = false;
  SchoolLogin? login;

  Future<void> load() => _loading ??= _load();
  Future<void> _load() async {
    try {
      final raw = await _read();
      if (raw == null) return;
      final m = jsonDecode(raw) as Map<String, dynamic>;
      enabled = m['on'] == true;
      if (m['school'] case final String school when school.isNotEmpty) {
        login = (
          school: school,
          name: m['name'] as String? ?? school,
          user: m['user'] as String? ?? '',
          password: m['password'] as String? ?? '',
        );
      }
    } catch (_) {
      // 读不出来（测试环境、钥匙串异常）就当没开，不影响其他功能。
    }
    notifyListeners();
  }

  Future<void> _persist() async {
    final l = login;
    await _write(
      !enabled && l == null
          ? null
          : jsonEncode({
              'on': enabled,
              if (l != null) ...{
                'school': l.school,
                'name': l.name,
                'user': l.user,
                'password': l.password,
              },
            }),
    );
    notifyListeners();
  }

  Future<void> setEnabled(bool on) async {
    await load();
    enabled = on;
    await _persist();
  }

  Future<void> save(SchoolLogin value) async {
    await load();
    login = value;
    enabled = true;
    await _persist();
  }

  /// 清掉学号密码，开关也关上。[school] 给了就只在绑定的正是这所学校时清。
  Future<void> clear({String? school}) async {
    await load();
    if (school != null && login?.school != school) return;
    login = null;
    enabled = false;
    await _persist();
  }

  /// 打开 [school] 的登录页时要填的学号密码；没开、没填、或者是别的学校都返回 null。
  SchoolLogin? loginFor(String? school) {
    final l = login;
    if (!enabled || l == null || school == null || l.school != school) {
      return null;
    }
    if (l.user.isEmpty || l.password.isEmpty) return null;
    return l;
  }
}

final schoolAutofill = SchoolAutofill();

/// 在学校登录页里填学号密码的脚本：只在 [origin] 上执行；找可见的密码框，
/// 学号取密码框前面最近的文本框（跳过验证码框），正方的 #yhm 优先。
/// 密码框里已经有字就不动，免得盖掉用户正在输的内容。返回 filled、none 或 skip。
String autofillScript(String origin, SchoolLogin login) =>
    '''
(() => {
  if (location.origin !== ${jsonEncode(origin)}) return 'none';
  const user = ${jsonEncode(login.user)}, password = ${jsonEncode(login.password)};
  const shown = el => el && !el.disabled && !el.readOnly && el.getClientRects().length > 0;
  const pw = [...document.querySelectorAll('input[type=password]')].find(shown);
  if (!pw) return 'none';
  if (pw.value) return 'skip';
  const captcha = el => /yzm|captcha|verif|checkcode|valid|code/i.test((el.id || '') + ' ' + (el.name || '') + ' ' + (el.placeholder || ''));
  const before = [...(pw.form || document).querySelectorAll('input')]
    .filter(el => shown(el) && /^(text|tel|number|email)?\$/i.test(el.getAttribute('type') || '') && !captcha(el) &&
      (el.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING));
  const name = [document.querySelector('#yhm')].find(shown) || before[before.length - 1];
  if (!name) return 'none';
  const set = (el, value) => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(el, value);
    el.dispatchEvent(new Event('input', {bubbles: true}));
    el.dispatchEvent(new Event('change', {bubbles: true}));
  };
  if (!name.value) set(name, user);
  set(pw, password);
  return 'filled';
})()''';
