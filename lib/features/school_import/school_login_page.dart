import 'package:flutter/material.dart';

import '../../glass_dock.dart' show showDockToast;
import '../../ios.dart';
import '../../updates/adapters.dart';
import '../workspaces/workspace.dart';
import 'autofill.dart';

/// 学校在目录或自定义学校里的名字，找不到就用 id。
Future<String> schoolName(WorkspaceStore store, String id) async {
  for (final row in store.book.customSchools) {
    if (row['id'] == id) return row['school'] as String? ?? id;
  }
  try {
    await adapterRepository.initialize();
    for (final row in adapterRepository.current.catalog) {
      if (row['id'] == id) return row['school'] as String? ?? id;
    }
  } catch (_) {}
  return id;
}

/// 设置 → 学号密码：学校固定为当前课表连接的学校，保存时绑定它。
class SchoolLoginPage extends StatefulWidget {
  const SchoolLoginPage({super.key, required this.store, required this.school});
  final WorkspaceStore store;

  /// 当前课表连接的学校 id。
  final String school;

  @override
  State<SchoolLoginPage> createState() => _SchoolLoginPageState();
}

class _SchoolLoginPageState extends State<SchoolLoginPage> {
  final user = TextEditingController(), password = TextEditingController();
  String? name;
  bool hidden = true;

  @override
  void initState() {
    super.initState();
    () async {
      await schoolAutofill.load();
      final n = await schoolName(widget.store, widget.school);
      if (!mounted) return;
      final saved = schoolAutofill.login;
      setState(() {
        name = n;
        // 换了学校就不带出旧学校的学号密码。
        if (saved != null && saved.school == widget.school) {
          user.text = saved.user;
          password.text = saved.password;
        }
      });
    }();
  }

  @override
  void dispose() {
    user.dispose();
    password.dispose();
    super.dispose();
  }

  Future<void> save() async {
    final u = user.text.trim(), p = password.text;
    if (u.isEmpty || p.isEmpty) return showDockToast(context, '请填入学号和密码');
    await schoolAutofill.save((
      school: widget.school,
      name: name ?? widget.school,
      user: u,
      password: p,
    ));
    if (mounted) Navigator.pop(context, true);
  }

  Future<void> clear() async {
    await schoolAutofill.clear();
    if (!mounted) return;
    showDockToast(context, '已清除保存的学号密码');
    Navigator.pop(context, false);
  }

  Widget field(TextEditingController t, String label, {bool secret = false}) {
    final ios = IosColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 16, right: 4),
      child: Row(
        children: [
          SizedBox(
            width: 60,
            child: Text(label, style: const TextStyle(fontSize: 16.5)),
          ),
          Expanded(
            child: TextField(
              controller: t,
              obscureText: secret && hidden,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: secret
                  ? TextInputType.visiblePassword
                  : TextInputType.text,
              autofillHints: const [],
              style: const TextStyle(fontSize: 16.5),
              decoration: InputDecoration(
                hintText: secret ? '教务系统密码' : '教务系统账号',
                hintStyle: TextStyle(color: ios.chevron),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ),
          if (secret)
            IosTextButton(
              hidden ? '显示' : '隐藏',
              onPressed: () => setState(() => hidden = !hidden),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final saved = schoolAutofill.login?.school == widget.school;
    return Scaffold(
      backgroundColor: ios.page,
      appBar: AppBar(
        title: const Text('学号密码'),
        backgroundColor: ios.page,
        scrolledUnderElevation: 0,
        actions: [IosTextButton('保存', bold: true, onPressed: save)],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 16),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          IosGroup(
            header: '只用于这所学校',
            footer: '跟着当前课表连接的学校走。在导入页选了别的学校，不会填。',
            children: [IosRow(title: '学校', value: name ?? '…')],
          ),
          IosGroup(
            header: '账号',
            footer:
                '密码只加密保存在这台手机上，不上传、不进存档和备份。'
                '打开登录页时自动填好，验证码和「登录」还是你自己点。',
            children: [field(user, '学号'), field(password, '密码', secret: true)],
          ),
          if (saved) ...[
            const SizedBox(height: 20),
            IosGroup(
              children: [
                IosRow(
                  title: '清除已保存的学号密码',
                  titleColor: const Color(0xFFFF3B30),
                  chevron: false,
                  onTap: clear,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
