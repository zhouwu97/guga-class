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

/// 在学校登录页里填学号密码的脚本：只在 [origin] 上执行。
/// 密码框不一定是 type=password：正方（如沈理）的密码框平时是文本框，点进去才变成密码框，
/// 所以也按 id、name 和「密码」占位文字认；正方的 #yhm、#mm 优先。
/// 学号取密码框前面最近的可见文本框（跳过验证码框）。
/// 教务页常带老脚本库，会改写数组的展开、find、includes 等方法，这里只用下标循环。
/// 密码框里已经有字就不动，免得盖掉用户正在输的内容。返回 filled、none、skip 或 error …。
String autofillScript(String origin, SchoolLogin login) =>
    '''
(function () { try {
  if (location.origin !== ${jsonEncode(origin)}) return 'none';
  var user = ${jsonEncode(login.user)}, password = ${jsonEncode(login.password)};
  function shown(el) { return !!el && !el.disabled && !el.readOnly && (el.offsetWidth > 0 || el.offsetHeight > 0); }
  function words(el) { return (el.id || '') + ' ' + (el.name || '') + ' ' + (el.placeholder || ''); }
  function textual(el) { return /^(text|tel|number|email|password)?\$/i.test(el.getAttribute('type') || ''); }
  function captcha(el) { return /yzm|captcha|verif|checkcode|valid|code|验证码/i.test(words(el)); }
  function secret(el) {
    return el.type === 'password' || /(^|[^a-z])(mm|pwd|passwd|password|pass)([^a-z]|\$)|密码/i.test(words(el));
  }
  var all = document.querySelectorAll('input'), inputs = [];
  for (var i = 0; i < all.length; i++) {
    var el = all[i];
    if (shown(el) && textual(el) && !captcha(el)) inputs[inputs.length] = el;
  }
  function usable(el) {
    for (var k = 0; k < inputs.length; k++) if (inputs[k] === el) return k;
    return -1;
  }
  var pw = document.getElementById('mm'), at = usable(pw);
  if (at < 0) {
    pw = null;
    for (var j = 0; j < inputs.length; j++) if (secret(inputs[j])) { pw = inputs[j]; at = j; break; }
  }
  if (!pw) return 'none';
  if (pw.value) return 'skip';
  var name = document.getElementById('yhm');
  if (usable(name) < 0) {
    name = null;
    for (var m = at - 1; m >= 0; m--) if (!secret(inputs[m])) { name = inputs[m]; break; }
  }
  if (!name) return 'none';
  var desc = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
  function set(el, value) {
    if (desc && typeof desc.set === 'function') desc.set.call(el, value); else el.value = value;
    el.dispatchEvent(new Event('input', {bubbles: true}));
    el.dispatchEvent(new Event('change', {bubbles: true}));
  }
  if (!name.value) set(name, user);
  if (pw.type !== 'password') pw.type = 'password';
  set(pw, password);
  return 'filled';
} catch (e) { return 'error ' + (e && e.message || e); } })()''';
