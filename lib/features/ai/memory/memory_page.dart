import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../../../glass_dock.dart';
import '../../../ios.dart';
import '../security/memory_policy.dart';
import 'memory_card.dart';
import 'memory_filter.dart';
import 'memory_model.dart';
import 'memory_portability.dart';
import 'memory_store.dart';

const memoryPrivacyNote =
    '自动记忆会在聊天闲置、切走或转入后台时，把最近还没整理的发言、必要的上下文和相关记忆发给当前接口，另外使用额度。用量中可查看整理费用。\n\n'
    '只有始终允许的接口可以整理。每轮可收到记忆总览，开启参考聊天记录后，还能按需查阅同一接口、当前课表下的历史问答与图解。本次允许只对当前轮有效。\n\n'
    '可在侧栏「记忆」的设置里关闭、重置授权，点开条目可查看原话或删除。删除本机记忆不会删除聊天记录或服务商留存的数据。';

Future<ProviderConsentDecision?> showMemoryPrivacy(
  BuildContext context, {
  String? host,
  bool bothEnabled = false,
}) => showIosDialog<ProviderConsentDecision>(
  context: context,
  builder: (ctx) => CupertinoAlertDialog(
    title: const Text('记忆与隐私'),
    content: Text(
      host == null
          ? memoryPrivacyNote
          : '$host 可接收记忆并查阅本课表旧聊。'
                '始终允许会${bothEnabled ? '' : '开启两项功能并'}自动整理最近对话，另用额度。可在「记忆」关闭或删除。',
    ),
    actions: [
      if (host != null) ...[
        CupertinoDialogAction(
          isDefaultAction: true,
          onPressed: () =>
              Navigator.pop(ctx, ProviderConsentDecision.allowAlways),
          child: const Text('始终允许'),
        ),
        CupertinoDialogAction(
          onPressed: () =>
              Navigator.pop(ctx, ProviderConsentDecision.allowOnce),
          child: const Text('仅本次'),
        ),
        if (!bothEnabled)
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(ctx, ProviderConsentDecision.unset),
            child: const Text('保留当前设置'),
          ),
        CupertinoDialogAction(
          onPressed: () => Navigator.pop(ctx, ProviderConsentDecision.deny),
          child: const Text('不使用记忆'),
        ),
      ] else
        CupertinoDialogAction(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('关闭'),
        ),
    ],
  ),
);

typedef _PendingDelete = ({MemoryItem item, Future<void> Function() commit});

/// 记忆管理页（入口在侧栏「记忆」，仅完整版编入）。
/// 支持总开关、自动记忆、参考聊天记录、分类浏览、搜索筛选、
/// 详情来源/修订历史、置顶与锁定、批量删除/清空，以及 `.gugamem` 加密迁移。
class MemoryPage extends StatefulWidget {
  const MemoryPage({
    super.key,
    required this.store,
    required this.autoMemory,
    required this.onAutoMemoryChanged,
    this.memoryEnabled = true,
    this.referenceChats = false,
    this.onReferenceChatsChanged,
    this.onMemoryEnabledChanged,
    this.activeWorkspaceId,
    this.workspaceNames = const {},
    this.consents,
    this.onConsentsChanged,
  });

  final MemoryStore store;
  final bool autoMemory;
  final ValueChanged<bool> onAutoMemoryChanged;
  final bool memoryEnabled;
  final bool referenceChats;
  final ValueChanged<bool>? onReferenceChatsChanged;
  final ValueChanged<bool>? onMemoryEnabledChanged;
  final String? activeWorkspaceId;
  final Map<String, String> workspaceNames;
  final ProviderConsentStore? consents;
  final VoidCallback? onConsentsChanged;

  @override
  State<MemoryPage> createState() => _MemoryPageState();
}

class _MemoryPageState extends State<MemoryPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _swipe = IosSwipeGroup();
  final _search = TextEditingController();
  late final AnimationController _countdown =
      AnimationController(vsync: this, duration: const Duration(seconds: 5))
        ..addStatusListener((s) {
          if (s == AnimationStatus.completed) _commitDelete();
        });

  List<MemoryItem> _items = const [];
  List<MemoryTombstone> _tombstones = const [];
  MemoryLoadResult? _loadResult;
  bool _loading = true;
  late bool _memoryEnabled = widget.memoryEnabled;
  late bool _autoMemory = widget.autoMemory;
  late bool _referenceChats = widget.referenceChats;

  MemoryType? _typeFilter; // null = 全部
  MemoryScope? _scopeFilter; // null = 全部
  String _sourceFilter = 'all'; // all / manual / auto
  String? _pathFilter;
  bool _selecting = false;
  bool _filtersOpen = false, _optionsOpen = false;
  final Set<String> _selectedIds = {};

  _PendingDelete? _pending;
  String _undoLabel = '';
  String? _restoredId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reload();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pending?.commit();
    _countdown.dispose();
    _swipe.dispose();
    _search.dispose();
    super.dispose();
  }

  void _clearFilters({bool clearSearch = false}) {
    if (clearSearch) {
      _search.clear();
      FocusScope.of(context).unfocus();
    }
    setState(() {
      _typeFilter = null;
      _scopeFilter = null;
      _pathFilter = null;
      _sourceFilter = 'all';
      if (clearSearch) _filtersOpen = false;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _commitDelete();
  }

  Future<void> _reload() async {
    if (widget.store.runtimeType == MemoryStore) {
      final detailed = await widget.store.loadDetailed();
      if (!mounted) return;
      setState(() {
        _loadResult = detailed;
        _items = detailed.items;
        _tombstones = detailed.tombstones;
        _loading = false;
        _selectedIds.removeWhere((id) => !_items.any((m) => m.id == id));
      });
    } else {
      final loaded = await widget.store.load();
      if (!mounted) return;
      setState(() {
        _loadResult = MemoryLoadResult(
          status: loaded.isEmpty
              ? MemoryStoreStatus.empty
              : MemoryStoreStatus.ok,
          items: loaded,
        );
        _items = loaded;
        _tombstones = const [];
        _loading = false;
        _selectedIds.removeWhere((id) => !_items.any((m) => m.id == id));
      });
    }
  }

  void _scheduleDelete(MemoryItem item) {
    if (_loadResult?.readOnlyProtected == true) {
      showDockToast(context, '记忆库处于只读保护态，请先恢复');
      return;
    }
    _commitDelete();
    setState(() {
      _pending = (item: item, commit: () => widget.store.remove(item.id));
      _undoLabel = item.text;
      _restoredId = null;
    });
    _countdown.forward(from: 0);
  }

  void _commitDelete() {
    final p = _pending;
    if (p == null) return;
    _countdown.stop();
    if (mounted) {
      setState(() {
        _items = [
          for (final item in _items)
            if (item.id != p.item.id) item,
        ];
        _pending = null;
      });
    }
    p.commit();
  }

  void _undoDelete() {
    final p = _pending;
    if (p == null) return;
    _countdown.stop();
    setState(() {
      _restoredId = p.item.id;
      _pending = null;
    });
  }

  Future<void> _deleteSelected() async {
    if (_selectedIds.isEmpty) return;
    final ok = await showIosDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text('删除选中的 ${_selectedIds.length} 条记忆？'),
        content: const Text('删除后正文会从本地加密记忆库移除，不会从旧对话自动恢复。'),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await widget.store.removeBatch(_selectedIds);
    setState(() {
      _selecting = false;
      _selectedIds.clear();
    });
    await _reload();
    if (mounted) showDockToast(context, '已删除选中记忆');
  }

  Future<void> _clearAllMemories() async {
    final ok = await showIosDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('清空全部长期记忆？'),
        content: const Text(
          '将清除所有本机长期记忆与恢复快照，且不可恢复。此操作不会删除聊天记录，也不能删除第三方 AI 服务商已保存的数据。',
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空全部'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await widget.store.clearAll();
    await _reload();
    if (mounted) showDockToast(context, '已清空全部记忆');
  }

  Future<void> _recoverSnapshot() async {
    try {
      await widget.store.recoverFromSnapshot();
      await _reload();
      if (mounted) showDockToast(context, '已从加密恢复快照恢复记忆库');
    } catch (e) {
      if (mounted) showDockToast(context, '$e');
    }
  }

  Future<void> _editSheet([MemoryItem? existing]) async {
    if (_loadResult?.readOnlyProtected == true) {
      showDockToast(context, '记忆库处于只读保护态，请先恢复');
      return;
    }
    _commitDelete();
    final ctrl = TextEditingController(text: existing?.text ?? '');
    final pathCtrl = TextEditingController(
      text: existing?.path ?? MemoryCategory.preference.defaultPath,
    );
    var category = existing?.category ?? MemoryCategory.preference;
    var type = existing?.type ?? category.defaultType;
    var scope = existing?.scope ?? MemoryScope.global;
    var pinned = existing?.pinned ?? false;
    var locked = existing?.locked ?? false;
    var details = false;
    String? error;

    // pop 的结果先于退场动画返回，控件完全离开视图后才可释放输入控制器。
    Future<Object?>? closed;
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        closed ??= ModalRoute.of(ctx)?.completed;
        final ios = IosColors.of(ctx);
        final ink = Theme.of(ctx).colorScheme.onSurface;
        final night = Theme.of(ctx).brightness == Brightness.dark;
        return Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
          child: StatefulBuilder(
            builder: (c, update) => ClipRRect(
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(28),
              ),
              child: ColoredBox(
                color: night
                    ? const Color(0xF51E2126)
                    : const Color(0xF5F4F4F7),
                child: SafeArea(
                  top: false,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Container(
                            width: 36,
                            height: 5,
                            margin: const EdgeInsets.only(bottom: 10),
                            decoration: BoxDecoration(
                              color: ios.secondary.withValues(alpha: .4),
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        ),
                        Text(
                          existing == null ? '新建记忆' : '编辑记忆',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: ios.cell,
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: TextField(
                            controller: ctrl,
                            autofocus: existing == null,
                            minLines: 2,
                            maxLines: 4,
                            maxLength: 240,
                            style: TextStyle(fontSize: 15.5, color: ink),
                            decoration: InputDecoration(
                              isCollapsed: true,
                              border: InputBorder.none,
                              counterText: '',
                              hintText: '例如，我喜欢先看例子，再看公式',
                              hintStyle: TextStyle(color: ios.secondary),
                            ),
                          ),
                        ),
                        if (existing != null) MemoryQuotes(existing),
                        if (error != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 8, left: 4),
                            child: Text(
                              error!,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Theme.of(c).colorScheme.error,
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),
                        if (widget.activeWorkspaceId != null) ...[
                          const SizedBox(height: 10),
                          CupertinoSlidingSegmentedControl<MemoryScope>(
                            groupValue: scope == MemoryScope.session
                                ? MemoryScope.workspace
                                : scope,
                            children: const {
                              MemoryScope.global: Padding(
                                padding: EdgeInsets.symmetric(horizontal: 12),
                                child: Text('全局生效'),
                              ),
                              MemoryScope.workspace: Padding(
                                padding: EdgeInsets.symmetric(horizontal: 12),
                                child: Text('仅当前课表'),
                              ),
                            },
                            onValueChanged: (v) {
                              if (v != null) update(() => scope = v);
                            },
                          ),
                        ],
                        const SizedBox(height: 12),
                        Material(
                          color: ios.cell,
                          borderRadius: BorderRadius.circular(14),
                          clipBehavior: Clip.antiAlias,
                          child: IosRow(
                            title: '更多选项',
                            value: category.title,
                            trailing: Icon(
                              details
                                  ? Icons.expand_less_rounded
                                  : Icons.expand_more_rounded,
                              color: ios.secondary,
                            ),
                            onTap: () => update(() => details = !details),
                          ),
                        ),
                        if (details) ...[
                          const SizedBox(height: 12),
                          // 记忆层次（核心 / 情景）
                          CupertinoSlidingSegmentedControl<MemoryType>(
                            groupValue: type,
                            children: const {
                              MemoryType.user: Padding(
                                padding: EdgeInsets.symmetric(horizontal: 12),
                                child: Text('核心记忆'),
                              ),
                              MemoryType.context: Padding(
                                padding: EdgeInsets.symmetric(horizontal: 12),
                                child: Text('情景记忆'),
                              ),
                            },
                            onValueChanged: (v) {
                              if (v != null) update(() => type = v);
                            },
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final cat in MemoryCategory.values)
                                _MemoryChip(
                                  label: cat.title,
                                  selected: category == cat,
                                  singleChoice: true,
                                  onSelected: (_) => update(() {
                                    final prevDefault = category.defaultPath;
                                    category = cat;
                                    type = cat.defaultType;
                                    if (pathCtrl.text.trim() == prevDefault ||
                                        pathCtrl.text.trim().isEmpty) {
                                      pathCtrl.text = cat.defaultPath;
                                    }
                                  }),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: ios.cell,
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: Row(
                              children: [
                                Text(
                                  '路径',
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    color: ios.secondary,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: TextField(
                                    controller: pathCtrl,
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      color: ink,
                                    ),
                                    decoration: InputDecoration(
                                      isCollapsed: true,
                                      border: InputBorder.none,
                                      hintText: category.defaultPath,
                                      hintStyle: TextStyle(
                                        color: ios.secondary,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          Container(
                            decoration: BoxDecoration(
                              color: ios.cell,
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: Column(
                              children: [
                                IosRow(
                                  title: '置顶记忆',
                                  subtitle: '对话时优先召回',
                                  trailing: IosSwitch(
                                    value: pinned,
                                    onChanged: (v) => update(() => pinned = v),
                                  ),
                                ),
                                Divider(
                                  height: .5,
                                  indent: 16,
                                  color: ios.separator,
                                ),
                                IosRow(
                                  title: '锁定记忆',
                                  subtitle: '禁止自动记忆或工具静默覆盖',
                                  trailing: IosSwitch(
                                    value: locked,
                                    onChanged: (v) => update(() => locked = v),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (existing != null) ...[
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: ios.cell,
                                borderRadius: BorderRadius.circular(18),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '来源与元数据',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: ios.secondary,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    [
                                      '来源：${existing.source.label}',
                                      '修订 v${existing.revision}',
                                      if (existing.useCount > 0)
                                        'AI 查阅过 ${existing.useCount} 次',
                                    ].join(' · '),
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: ios.secondary,
                                    ),
                                  ),
                                  if (existing.evidence?.reason != null)
                                    Text(
                                      '记录原因：${existing.evidence!.reason}',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: ios.secondary,
                                      ),
                                    ),
                                  if (existing.history.isNotEmpty) ...[
                                    const SizedBox(height: 8),
                                    Text(
                                      '修改历史（最近 ${existing.history.length} 次）',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: ios.secondary,
                                      ),
                                    ),
                                    for (final h
                                        in existing.history.reversed.take(3))
                                      Padding(
                                        padding: const EdgeInsets.only(top: 3),
                                        child: Text(
                                          'v${h.revision}（${h.source.label}）：${h.text}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: ios.secondary,
                                          ),
                                        ),
                                      ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ],
                        const SizedBox(height: 16),
                        SizedBox(
                          height: 48,
                          child: FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: ink,
                              foregroundColor: night ? ios.page : Colors.white,
                              shape: const StadiumBorder(),
                            ),
                            onPressed: () async {
                              final text = ctrl.text.trim();
                              if (text.isEmpty) {
                                update(() => error = '请输入记忆内容');
                                return;
                              }
                              if (containsForbiddenMemory(text)) {
                                update(
                                  () => error = '不能保存密码、密钥、学号、身份证、手机号或具体住址',
                                );
                                return;
                              }
                              final resolvedPath = normalizeMemoryPath(
                                pathCtrl.text,
                                fallback: category,
                              );
                              if (existing == null) {
                                final res = await widget.store.upsert(
                                  MemoryDraft(
                                    category: category,
                                    type: type,
                                    path: resolvedPath,
                                    scope: scope,
                                    workspaceId: scope == MemoryScope.workspace
                                        ? widget.activeWorkspaceId
                                        : null,
                                    text: text,
                                    source: MemorySource.manual,
                                  ),
                                );
                                if (res.saved != null && (pinned || locked)) {
                                  await widget.store.update(
                                    res.saved!.copyWith(
                                      pinned: pinned,
                                      locked: locked,
                                    ),
                                  );
                                }
                              } else {
                                await widget.store.update(
                                  existing.copyWith(
                                    type: type,
                                    category: category,
                                    path: resolvedPath,
                                    scope: scope,
                                    workspaceId: scope == MemoryScope.workspace
                                        ? (existing.workspaceId ??
                                              widget.activeWorkspaceId)
                                        : null,
                                    clearWorkspaceId:
                                        scope != MemoryScope.workspace,
                                    text: text,
                                    pinned: pinned,
                                    locked: locked,
                                    expires: category == MemoryCategory.task
                                        ? existing.expires ??
                                              DateTime.now()
                                                  .add(const Duration(days: 7))
                                                  .millisecondsSinceEpoch
                                        : existing.expires,
                                    clearExpires:
                                        category != MemoryCategory.task &&
                                        category != MemoryCategory.event &&
                                        scope != MemoryScope.session,
                                  ),
                                );
                              }
                              if (ctx.mounted) Navigator.pop(ctx, true);
                            },
                            child: const Text(
                              '保存',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    await closed;
    ctrl.dispose();
    pathCtrl.dispose();
    if (saved == true && mounted) {
      await _reload();
      if (mounted) showDockToast(context, existing == null ? '已添加记忆' : '已更新记忆');
    }
  }

  Future<void> _showPortabilitySheet() async {
    final choice = await showIosActions(
      context,
      title: '数据迁移与导出',
      message: '加密迁移包（.gugamem）仅含所选长期记忆，不包含 API Key、教务密码、授权记录或聊天正文。',
      actions: const [
        '加密导出（.gugamem）',
        '加密导入（.gugamem）',
        '明文导出 Markdown 摘要',
        '明文导出 JSON 数据',
      ],
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case '加密导出（.gugamem）':
        await _exportEncryptedArchive();
      case '加密导入（.gugamem）':
        await _importEncryptedArchive();
      case '明文导出 Markdown 摘要':
        await _exportPlaintext(markdown: true);
      case '明文导出 JSON 数据':
        await _exportPlaintext(markdown: false);
    }
  }

  Future<void> _exportEncryptedArchive() async {
    if (_items.isEmpty) {
      showDockToast(context, '当前没有可导出的记忆');
      return;
    }
    final passCtrl = TextEditingController();
    Future<Object?>? closed;
    var working = false;
    String? err;
    final exported = await showIosDialog<String>(
      context: context,
      builder: (ctx) {
        closed ??= ModalRoute.of(ctx)?.completed;
        return StatefulBuilder(
          builder: (c, update) {
            final strength = evaluatePassphraseStrength(passCtrl.text);
            final strengthLabel = switch (strength) {
              PassphraseStrength.weak => '口令偏弱，建议使用 14 位以上或生成随机恢复码',
              PassphraseStrength.medium => '口令强度中等',
              PassphraseStrength.strong => '口令强度高',
            };
            return CupertinoAlertDialog(
              title: const Text('设置迁移口令'),
              content: Column(
                children: [
                  const SizedBox(height: 8),
                  const Text('将使用 Argon2id + AES-256-GCM 独立加密，不导出设备密钥。'),
                  const SizedBox(height: 10),
                  CupertinoTextField(
                    controller: passCtrl,
                    placeholder: '输入迁移口令',
                    onChanged: (_) => update(() => err = null),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    strengthLabel,
                    style: TextStyle(
                      fontSize: 12,
                      color: strength == PassphraseStrength.weak
                          ? const Color(0xffff9500)
                          : const Color(0xff1f8f3f),
                    ),
                  ),
                  CupertinoButton(
                    padding: const EdgeInsets.only(top: 4),
                    onPressed: () => update(() {
                      passCtrl.text = generateRecoveryPassphrase();
                      err = null;
                    }),
                    child: const Text('生成高强度恢复码'),
                  ),
                  if (err != null)
                    Text(
                      err!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xffff3b30),
                      ),
                    ),
                ],
              ),
              actions: [
                CupertinoDialogAction(
                  onPressed: working ? null : () => Navigator.pop(ctx),
                  child: const Text('取消'),
                ),
                CupertinoDialogAction(
                  isDefaultAction: true,
                  onPressed: working
                      ? null
                      : () async {
                          final p = passCtrl.text.trim();
                          if (p.length < 6) {
                            update(() => err = '口令至少需要 6 个字符');
                            return;
                          }
                          update(() => working = true);
                          try {
                            final archive = await exportMemoryArchive(
                              items: _items,
                              passphrase: p,
                            );
                            if (ctx.mounted) Navigator.pop(ctx, archive);
                          } catch (e) {
                            update(() {
                              working = false;
                              err = '$e';
                            });
                          }
                        },
                  child: Text(working ? '加密中…' : '导出'),
                ),
              ],
            );
          },
        );
      },
    );
    await closed;
    passCtrl.dispose();
    if (exported == null || !mounted) return;
    final filename = suggestedMemoryArchiveFilename();
    await Share.shareXFiles(
      [XFile.fromData(utf8.encode(exported), mimeType: 'application/json')],
      fileNameOverrides: [filename],
    );
    if (mounted) showDockToast(context, '已生成加密迁移包 $filename');
  }

  Future<void> _importEncryptedArchive() async {
    if (_loadResult?.readOnlyProtected == true) {
      showDockToast(context, '记忆库处于只读保护态，请先恢复后再导入');
      return;
    }
    final picked = await FilePicker.platform.pickFiles(type: FileType.any);
    if (picked == null || picked.files.isEmpty || !mounted) return;
    final path = picked.files.first.path;
    if (path == null) return;
    final raw = await File(path).readAsString();
    if (!mounted) return;

    final passCtrl = TextEditingController();
    Future<Object?>? closed;
    var working = false;
    String? err;
    final decrypted = await showIosDialog<DecryptedMemoryArchive>(
      context: context,
      builder: (ctx) {
        closed ??= ModalRoute.of(ctx)?.completed;
        return StatefulBuilder(
          builder: (c, update) => CupertinoAlertDialog(
            title: const Text('输入迁移口令'),
            content: Column(
              children: [
                const SizedBox(height: 8),
                CupertinoTextField(
                  controller: passCtrl,
                  obscureText: true,
                  placeholder: '迁移包口令',
                  onChanged: (_) => update(() => err = null),
                ),
                if (err != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    err!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xffff3b30),
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              CupertinoDialogAction(
                onPressed: working ? null : () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              CupertinoDialogAction(
                isDefaultAction: true,
                onPressed: working
                    ? null
                    : () async {
                        update(() => working = true);
                        try {
                          final res = await decryptMemoryArchive(
                            rawContent: raw,
                            passphrase: passCtrl.text.trim(),
                          );
                          if (ctx.mounted) Navigator.pop(ctx, res);
                        } catch (e) {
                          update(() {
                            working = false;
                            err = '$e';
                          });
                        }
                      },
                child: Text(working ? '解密中…' : '验证并预览'),
              ),
            ],
          ),
        );
      },
    );
    await closed;
    passCtrl.dispose();
    if (decrypted == null || !mounted) return;

    final localIds = {
      ...widget.workspaceNames.keys,
      if (widget.activeWorkspaceId != null) widget.activeWorkspaceId!,
    };
    final preview = previewMemoryImport(
      existing: _items,
      incoming: decrypted.items,
      localWorkspaceIds: localIds,
      tombstones: _tombstones,
    );

    final confirmed = await showIosDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('导入预览（非破坏性合并）'),
        content: Text(
          '共解密 ${decrypted.items.length} 条有效记忆：\n'
          '· 新增：${preview.addCount} 条\n'
          '· 冲突（默认保留本机）：${preview.conflictCount} 条\n'
          '· 重复/锁定/已删跳过：${preview.skipCount} 条\n'
          '· 未映射课表（保持隔离）：${preview.unmappedCount} 条\n\n'
          '确认后将原子提交并用本机安全密钥重新加密。',
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认合并'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final merged = applyMemoryImportMerge(existing: _items, preview: preview);
    await widget.store.commitImported(merged);
    await _reload();
    if (mounted) showDockToast(context, '已合并导入 ${preview.addCount} 条记忆');
  }

  Future<void> _exportPlaintext({required bool markdown}) async {
    if (_items.isEmpty) {
      showDockToast(context, '当前没有可导出的记忆');
      return;
    }
    final ok = await showIosDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text('确认明文导出（${markdown ? 'Markdown' : 'JSON'}）？'),
        content: const Text(
          '明文文件不加密，请勿随课表分享或公开发布。导出格式仅供个人阅读与归档，不承诺可被其他平台直接导入。',
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('我已知晓，继续导出'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final content = markdown
        ? exportMemoriesAsMarkdown(_items)
        : exportMemoriesAsPlainJson(_items);
    final ext = markdown ? 'md' : 'json';
    await Clipboard.setData(ClipboardData(text: content));
    await Share.shareXFiles(
      [XFile.fromData(utf8.encode(content), mimeType: 'text/plain')],
      fileNameOverrides: ['guga-memory.$ext'],
    );
  }

  String _subtitle(MemoryItem item) {
    final parts = <String>[item.source.label];
    if (item.scope == MemoryScope.workspace) {
      final wsName = widget.workspaceNames[item.workspaceId] ?? '当前课表';
      parts.add(wsName);
    }
    if (item.pinned) parts.add('置顶');
    if (item.locked) parts.add('已锁定');
    if (item.important) parts.add('重要');
    if (item.expires != null) {
      final days = DateTime.fromMillisecondsSinceEpoch(
        item.expires!,
      ).difference(DateTime.now()).inDays;
      parts.add(days <= 0 ? '即将过期' : '$days 天后过期');
    }
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    final bottom = MediaQuery.paddingOf(context).bottom;
    final q = _search.text.trim().toLowerCase();
    final filtered =
        _typeFilter != null ||
        _scopeFilter != null ||
        _pathFilter != null ||
        _sourceFilter != 'all';
    final readOnly = _loadResult?.readOnlyProtected == true;

    final allPaths = <String>{for (final m in _items) m.path}.toList()..sort();

    final visible = [
      for (final item in _items)
        if (_pending?.item.id != item.id &&
            (_typeFilter == null || item.type == _typeFilter) &&
            (_scopeFilter == null || item.scope == _scopeFilter) &&
            (_sourceFilter == 'all' ||
                (_sourceFilter == 'manual' &&
                    (item.source == MemorySource.manual ||
                        item.source == MemorySource.explicit)) ||
                (_sourceFilter == 'auto' &&
                    (item.source == MemorySource.auto ||
                        item.source == MemorySource.periodic))) &&
            (_pathFilter == null || item.path == _pathFilter) &&
            (q.isEmpty ||
                item.text.toLowerCase().contains(q) ||
                item.category.title.contains(q) ||
                item.path.toLowerCase().contains(q)))
          item,
    ];

    final grouped = <MemoryCategory, List<MemoryItem>>{};
    for (final cat in MemoryCategory.values) {
      final list = visible.where((m) => m.category == cat).toList()
        ..sort((a, b) {
          if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
          return b.updated.compareTo(a.updated);
        });
      if (list.isNotEmpty) grouped[cat] = list;
    }

    return Scaffold(
      backgroundColor: ios.page,
      appBar: IosSettingsBar(
        _selecting ? '选择记忆' : '管理记忆',
        onBack: !_selecting
            ? null
            : () => setState(() {
                _selecting = false;
                _selectedIds.clear();
              }),
        actions: [
          if (_selecting)
            TextButton(
              onPressed: _selectedIds.isEmpty ? null : _deleteSelected,
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
              child: Text('删除 (${_selectedIds.length})'),
            )
          else ...[
            IconButton(
              tooltip: '更多设置',
              key: const ValueKey('memory-options'),
              onPressed: () => setState(() {
                _optionsOpen = !_optionsOpen;
                _filtersOpen = false;
              }),
              icon: Icon(
                _optionsOpen ? Icons.close_rounded : Icons.more_horiz_rounded,
              ),
            ),
            if (!readOnly)
              IconButton(
                tooltip: '新建记忆',
                icon: const Icon(Icons.add_rounded),
                onPressed: () => _editSheet(),
              ),
          ],
        ],
      ),
      body: Stack(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _swipe.close,
            child: ListView(
              padding: EdgeInsets.only(top: 8, bottom: bottom + 96),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                if (readOnly)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xffff3b30).withValues(alpha: .1),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: const Color(0xffff3b30).withValues(alpha: .35),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _loadResult?.errorMessage ?? '记忆库处于只读保护态，已阻止覆盖原文件',
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: Color(0xffd70015),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            children: [
                              if (_loadResult?.hasRecoverySnapshot == true)
                                FilledButton.tonal(
                                  onPressed: _recoverSnapshot,
                                  child: const Text('从加密快照恢复'),
                                ),
                              TextButton(
                                onPressed: _clearAllMemories,
                                child: const Text('清空重置'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                if (_items.isNotEmpty || q.isNotEmpty || filtered)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 10, 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 44),
                            child: CupertinoSearchTextField(
                              controller: _search,
                              placeholder: '搜索记忆',
                              backgroundColor: ios.fill,
                              borderRadius: BorderRadius.circular(12),
                              padding: const EdgeInsetsDirectional.fromSTEB(
                                6,
                                10,
                                6,
                                10,
                              ),
                              prefixInsets:
                                  const EdgeInsetsDirectional.fromSTEB(
                                    10,
                                    0,
                                    0,
                                    0,
                                  ),
                              suffixInsets:
                                  const EdgeInsetsDirectional.fromSTEB(
                                    0,
                                    0,
                                    8,
                                    0,
                                  ),
                              prefixIcon: Icon(
                                Icons.search_rounded,
                                size: 19,
                                color: ios.secondary,
                              ),
                              suffixIcon: const Icon(
                                Icons.cancel_rounded,
                                size: 18,
                              ),
                              placeholderStyle: TextStyle(
                                fontSize: 16,
                                color: ios.secondary,
                              ),
                              style: TextStyle(fontSize: 16, color: ink),
                              onChanged: (_) => setState(() {}),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '筛选记忆',
                          isSelected: _filtersOpen || filtered,
                          icon: Icon(
                            Icons.filter_list_rounded,
                            color: _filtersOpen || filtered
                                ? Theme.of(context).colorScheme.primary
                                : ios.secondary,
                          ),
                          onPressed: () => setState(() {
                            _filtersOpen = !_filtersOpen;
                            _optionsOpen = false;
                          }),
                        ),
                      ],
                    ),
                  ),
                if (_filtersOpen) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
                    child: CupertinoSlidingSegmentedControl<int>(
                      groupValue: _typeFilter == null
                          ? 0
                          : _typeFilter == MemoryType.user
                          ? 1
                          : 2,
                      children: const {
                        0: Padding(
                          padding: EdgeInsets.symmetric(horizontal: 10),
                          child: Text('全部'),
                        ),
                        1: Padding(
                          padding: EdgeInsets.symmetric(horizontal: 10),
                          child: Text('核心画像'),
                        ),
                        2: Padding(
                          padding: EdgeInsets.symmetric(horizontal: 10),
                          child: Text('情景记忆'),
                        ),
                      },
                      onValueChanged: (v) => setState(() {
                        _typeFilter = v == 1
                            ? MemoryType.user
                            : v == 2
                            ? MemoryType.context
                            : null;
                      }),
                    ),
                  ),
                  // 作用域、来源与路径筛选条
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Row(
                      children: [
                        _MemoryChip(
                          label: '全局',
                          selected: _scopeFilter == MemoryScope.global,
                          onSelected: (on) => setState(
                            () => _scopeFilter = on ? MemoryScope.global : null,
                          ),
                        ),
                        const SizedBox(width: 6),
                        _MemoryChip(
                          label: '当前课表',
                          selected: _scopeFilter == MemoryScope.workspace,
                          onSelected: (on) => setState(
                            () => _scopeFilter = on
                                ? MemoryScope.workspace
                                : null,
                          ),
                        ),
                        const SizedBox(width: 6),
                        _MemoryChip(
                          label: '手动',
                          selected: _sourceFilter == 'manual',
                          onSelected: (on) => setState(
                            () => _sourceFilter = on ? 'manual' : 'all',
                          ),
                        ),
                        const SizedBox(width: 6),
                        _MemoryChip(
                          label: '自动',
                          selected: _sourceFilter == 'auto',
                          onSelected: (on) => setState(
                            () => _sourceFilter = on ? 'auto' : 'all',
                          ),
                        ),
                        for (final path in allPaths.take(8)) ...[
                          const SizedBox(width: 6),
                          _MemoryChip(
                            label: path,
                            selected: _pathFilter == path,
                            onSelected: (on) =>
                                setState(() => _pathFilter = on ? path : null),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
                if (filtered)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 16),
                      child: IosTextButton('清除筛选', onPressed: _clearFilters),
                    ),
                  ),
                if (_optionsOpen && !_selecting)
                  IosGroup(
                    header: '记忆设置',
                    footer: '自动记忆在聊天后整理，只向始终允许的接口发送，会额外使用额度。',
                    children: [
                      if (widget.onMemoryEnabledChanged != null)
                        IosRow(
                          icon: Icons.bookmark_rounded,
                          tint: const Color(0xff7061cf),
                          title: '记忆',
                          subtitleWidget: const Text(
                            '关闭后停止读写，仍可管理已有记忆',
                            maxLines: 4,
                          ),
                          trailing: IosSwitch(
                            key: const ValueKey('memory-master-switch'),
                            value: _memoryEnabled,
                            onChanged: (v) {
                              setState(() => _memoryEnabled = v);
                              widget.onMemoryEnabledChanged?.call(v);
                            },
                          ),
                        ),
                      IosRow(
                        icon: Icons.auto_awesome_rounded,
                        tint: const Color(0xff7061cf),
                        title: '自动记忆',
                        subtitleWidget: const Text(
                          '关闭后停止后台整理，仍可读取已有记忆',
                          maxLines: 4,
                        ),
                        trailing: IosSwitch(
                          key: const ValueKey('memory-auto-switch'),
                          value: _autoMemory,
                          onChanged: (v) {
                            setState(() => _autoMemory = v);
                            widget.onAutoMemoryChanged(v);
                          },
                        ),
                      ),
                      if (widget.onReferenceChatsChanged != null)
                        IosRow(
                          icon: Icons.history_rounded,
                          tint: const Color(0xff7061cf),
                          title: '参考聊天记录',
                          subtitleWidget: const Text(
                            '同一授权接口可按需查阅当前课表下的历史问答和图解原件',
                            maxLines: 4,
                          ),
                          trailing: IosSwitch(
                            key: const ValueKey('memory-history-switch'),
                            value: _referenceChats,
                            onChanged: (v) {
                              setState(() => _referenceChats = v);
                              widget.onReferenceChatsChanged!(v);
                            },
                          ),
                        ),
                      IosRow(
                        icon: Icons.shield_outlined,
                        tint: const Color(0xff35836d),
                        title: '记忆与隐私',
                        onTap: () => showMemoryPrivacy(context),
                      ),
                      if (widget.consents != null)
                        IosRow(
                          icon: Icons.verified_user_outlined,
                          tint: const Color(0xff35836d),
                          title: '重置服务商记忆授权',
                          onTap: () async {
                            final choice = await showIosActions(
                              context,
                              title: '重置所有服务商的记忆授权？',
                              message: '将清除允许与拒绝记录。下次发送记忆前会重新询问。',
                              actions: const ['重置授权'],
                            );
                            if (choice != '重置授权' || !context.mounted) return;
                            widget.consents!.revokeAll();
                            widget.onConsentsChanged?.call();
                            showDockToast(context, '已重置授权');
                          },
                        ),
                      IosRow(
                        icon: Icons.import_export_rounded,
                        tint: const Color(0xff397be8),
                        title: '数据迁移与导出',
                        value: '.gugamem',
                        onTap: _showPortabilitySheet,
                      ),
                      if (_items.isNotEmpty)
                        IosRow(
                          icon: Icons.delete_outline_rounded,
                          tint: const Color(0xffff3b30),
                          title: _selecting ? '退出批量选择' : '批量管理 / 清空',
                          titleColor: _selecting
                              ? Theme.of(context).colorScheme.primary
                              : const Color(0xffff3b30),
                          chevron: false,
                          onTap: () async {
                            if (_selecting) {
                              setState(() {
                                _selecting = false;
                                _selectedIds.clear();
                              });
                              return;
                            }
                            final action = await showIosActions(
                              context,
                              title: '管理记忆',
                              actions: const ['批量删除', '清空全部记忆'],
                              destructive: const {'清空全部记忆'},
                            );
                            if (action == '批量删除') {
                              if (!mounted) return;
                              setState(() {
                                _selecting = true;
                                _optionsOpen = false;
                              });
                            } else if (action == '清空全部记忆') {
                              await _clearAllMemories();
                            }
                          },
                        ),
                    ],
                  ),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.only(top: 48),
                    child: Center(child: CupertinoActivityIndicator()),
                  )
                else if (grouped.isEmpty && !_optionsOpen && !readOnly)
                  _MemoryEmptyState(
                    hasFilter: filtered || q.isNotEmpty,
                    memoryEnabled: _memoryEnabled,
                    onAdd: () => _editSheet(),
                    onShowAll: () => _clearFilters(clearSearch: true),
                  )
                else
                  for (final MapEntry(key: cat, value: list) in grouped.entries)
                    IosGroup(
                      header: '${cat.title}（${list.length}）',
                      children: [
                        for (final item in list)
                          _selecting
                              ? IosRow(
                                  leading: Icon(
                                    _selectedIds.contains(item.id)
                                        ? Icons.check_circle_rounded
                                        : Icons.radio_button_unchecked_rounded,
                                    color: _selectedIds.contains(item.id)
                                        ? Theme.of(context).colorScheme.primary
                                        : ios.secondary,
                                  ),
                                  title: item.text,
                                  subtitle: _subtitle(item),
                                  onTap: () => setState(() {
                                    if (!_selectedIds.remove(item.id)) {
                                      _selectedIds.add(item.id);
                                    }
                                  }),
                                )
                              : IosSwipeRow(
                                  key: ValueKey('memory-row-${item.id}'),
                                  group: _swipe,
                                  appear: _restoredId == item.id,
                                  onDelete: () => _scheduleDelete(item),
                                  child: IosRow(
                                    title: item.text,
                                    subtitle: _subtitle(item),
                                    onTap: () => _editSheet(item),
                                  ),
                                ),
                      ],
                    ),
              ],
            ),
          ),
          // 底部 5 秒撤销条
          Positioned(
            left: 16,
            right: 16,
            bottom: bottom + 16,
            child: IgnorePointer(
              ignoring: _pending == null,
              child: AnimatedSlide(
                offset: _pending == null ? const Offset(0, 1.4) : Offset.zero,
                duration: const Duration(milliseconds: 240),
                curve: Curves.easeOutCubic,
                child: AnimatedOpacity(
                  opacity: _pending == null ? 0 : 1,
                  duration: const Duration(milliseconds: 180),
                  child: IosUndoBar(
                    text: '已删除「$_undoLabel」',
                    countdown: _countdown,
                    onUndo: _undoDelete,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MemoryEmptyState extends StatelessWidget {
  const _MemoryEmptyState({
    required this.hasFilter,
    required this.memoryEnabled,
    required this.onAdd,
    required this.onShowAll,
  });

  final bool hasFilter;
  final bool memoryEnabled;
  final VoidCallback onAdd;
  final VoidCallback onShowAll;

  @override
  Widget build(BuildContext context) {
    final message = hasFilter
        ? '试试其他关键词或调整筛选条件。'
        : memoryEnabled
        ? '你可以手动添加，也可以告诉咕嘎\n「记住我喜欢先看例子」。'
        : '记忆已关闭，仍可手动管理。';

    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: IosGroup(
        children: [
          IosRow(
            icon: hasFilter
                ? Icons.search_rounded
                : Icons.collections_bookmark_rounded,
            tint: hasFilter ? const Color(0xff8e8e93) : const Color(0xff7061cf),
            title: hasFilter ? '没有找到匹配的记忆' : '还没有记忆',
            subtitleWidget: Text(
              message,
              maxLines: 6,
              style: const TextStyle(height: 1.45),
            ),
          ),
          IosRow(
            icon: hasFilter ? Icons.refresh_rounded : Icons.add_rounded,
            title: hasFilter ? '显示全部' : '添加记忆',
            onTap: hasFilter ? onShowAll : onAdd,
          ),
        ],
      ),
    );
  }
}

/// 与技能页保持一致的筛选胶囊，沿用原生 Chip 的焦点和选中语义。
class _MemoryChip extends StatelessWidget {
  const _MemoryChip({
    required this.label,
    required this.selected,
    required this.onSelected,
    this.singleChoice = false,
  });

  final String label;
  final bool selected;
  final ValueChanged<bool> onSelected;
  final bool singleChoice;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final style = TextStyle(
      fontSize: 15,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
      color: selected ? scheme.surface : scheme.onSurface,
    );
    final side = ios.dark && !selected
        ? BorderSide(color: ios.separator.withValues(alpha: .4), width: .5)
        : BorderSide.none;
    const padding = EdgeInsets.symmetric(horizontal: 8, vertical: 4);
    if (singleChoice) {
      return ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: onSelected,
        showCheckmark: false,
        backgroundColor: ios.cell,
        selectedColor: scheme.onSurface,
        labelStyle: style,
        side: side,
        shape: const StadiumBorder(),
        padding: padding,
      );
    }
    return FilterChip(
      label: Text(label),
      selected: selected,
      onSelected: onSelected,
      showCheckmark: false,
      backgroundColor: ios.cell,
      selectedColor: scheme.onSurface,
      labelStyle: style,
      side: side,
      shape: const StadiumBorder(),
      padding: padding,
    );
  }
}
