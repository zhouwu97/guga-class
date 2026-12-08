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

/// 可选的学校：自定义学校在前，然后是目录里有脚本的学校。
Future<List<Json>> schoolChoices(WorkspaceStore store) async {
  final rows = <Json>[...store.book.customSchools];
  try {
    await adapterRepository.initialize();
    rows.addAll(
      adapterRepository.current.catalog
          .where((r) => r['status'] != 'unsupported')
          .cast<Json>(),
    );
  } catch (_) {}
  return rows;
}

/// 设置 → 学号密码：选自己的学校，保存时绑定它；只在这所学校的登录页填。
class SchoolLoginPage extends StatefulWidget {
  const SchoolLoginPage({super.key, required this.store, this.school});
  final WorkspaceStore store;

  /// 默认选中的学校 id：已保存的学校，没有就是当前课表连接的学校。
  final String? school;

  @override
  State<SchoolLoginPage> createState() => _SchoolLoginPageState();
}

class _SchoolLoginPageState extends State<SchoolLoginPage> {
  final user = TextEditingController(), password = TextEditingController();
  late String? school = widget.school;
  String? name;
  bool hidden = true;

  @override
  void initState() {
    super.initState();
    () async {
      await schoolAutofill.load();
      final saved = schoolAutofill.login;
      school ??= saved?.school;
      final id = school;
      final n = id == null ? null : await schoolName(widget.store, id);
      if (!mounted) return;
      setState(() {
        name = n;
        if (saved != null && saved.school == id) {
          user.text = saved.user;
          password.text = saved.password;
        }
      });
    }();
  }

  Future<void> pickSchool() async {
    FocusScope.of(context).unfocus();
    final rows = await schoolChoices(widget.store);
    if (!mounted) return;
    final picked = await showModalBottomSheet<Json>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: IosColors.of(context).page,
      builder: (_) => _SchoolSheet(rows: rows, selected: school),
    );
    if (picked == null || !mounted) return;
    setState(() {
      // 换了学校就不带出旧学校的学号密码。
      if (picked['id'] != school) {
        user.clear();
        password.clear();
      }
      school = picked['id'] as String;
      name = picked['school'] as String? ?? school;
    });
  }

  @override
  void dispose() {
    user.dispose();
    password.dispose();
    super.dispose();
  }

  Future<void> save() async {
    final u = user.text.trim(), p = password.text;
    final id = school;
    if (id == null) return showDockToast(context, '请先选择学校');
    if (u.isEmpty || p.isEmpty) return showDockToast(context, '请填入学号和密码');
    await schoolAutofill.save((
      school: id,
      name: name ?? id,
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
    final saved = school != null && schoolAutofill.login?.school == school;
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
            footer: '只在这所学校的教务登录页填入。在导入页选了别的学校，不会填。',
            children: [
              IosRow(
                title: '学校',
                value: name ?? (school == null ? '请选择' : '…'),
                chevron: true,
                onTap: pickSchool,
              ),
            ],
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

class _SchoolSheet extends StatefulWidget {
  const _SchoolSheet({required this.rows, required this.selected});
  final List<Json> rows;
  final String? selected;

  @override
  State<_SchoolSheet> createState() => _SchoolSheetState();
}

class _SchoolSheetState extends State<_SchoolSheet> {
  String query = '';

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final q = query.trim().toLowerCase();
    final shown = [
      for (final r in widget.rows)
        if (q.isEmpty ||
            '${r['school']} ${r['title']} ${r['aliases'] ?? ''}'
                .toLowerCase()
                .contains(q))
          r,
    ];
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.75,
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '选择学校',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (v) => setState(() => query = v),
                decoration: InputDecoration(
                  hintText: '搜索学校名称或简称',
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  isDense: true,
                  filled: true,
                  fillColor: ios.cell,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            Expanded(
              child: shown.isEmpty
                  ? Center(
                      child: Text(
                        '没有匹配的学校',
                        style: TextStyle(color: ios.secondary),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      itemCount: shown.length,
                      itemBuilder: (_, i) {
                        final r = shown[i];
                        final on = r['id'] == widget.selected;
                        return Material(
                          color: ios.cell,
                          borderRadius: BorderRadius.vertical(
                            top: Radius.circular(i == 0 ? 14 : 0),
                            bottom: Radius.circular(
                              i == shown.length - 1 ? 14 : 0,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: ListTile(
                            dense: true,
                            title: Text(
                              '${r['school'] ?? r['id']}',
                              style: TextStyle(
                                fontSize: 15.5,
                                fontWeight: on
                                    ? FontWeight.w700
                                    : FontWeight.w400,
                              ),
                            ),
                            subtitle: r['title'] == r['school']
                                ? null
                                : Text('${r['title']}'),
                            trailing: on
                                ? Icon(
                                    Icons.check_rounded,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                  )
                                : null,
                            onTap: () => Navigator.pop(context, r),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
