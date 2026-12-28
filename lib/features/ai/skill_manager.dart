import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'ai_theme.dart';
import '../../ai_endpoint.dart' show aiBuiltinEnabled;
import '../../ui.dart';
import 'skill_detail_page.dart';
import 'skills.dart';
import 'user_skills.dart';

part 'user_skill_pages.dart';

/// 技能管理页（入口在 AI 页右上角「···」菜单，仅完整版编入）。
/// 查看内置技能的用途、权限和开关。
class SkillManagerPage extends StatefulWidget {
  const SkillManagerPage({
    super.key,
    required this.disabled,
    required this.onChanged,
    this.userSkillStore,
    this.onTry,
    this.onSelect,
  });

  final Set<AiSkill> disabled;
  final UserSkillStore? userSkillStore;
  final ValueChanged<Set<AiSkill>> onChanged;

  /// 详情页「在对话中试用」和示例问题：回到对话并填好文字，不自动发送。
  final ValueChanged<String>? onTry;
  final ValueChanged<AiSkill>? onSelect;

  @override
  State<SkillManagerPage> createState() => _SkillManagerPageState();
}

enum _SkillFilter { all, readOnly, confirm, off }

class _SkillManagerPageState extends State<SkillManagerPage> {
  /// 列表和详情共用的启停状态。
  late final ValueNotifier<Set<AiSkill>> _disabled = ValueNotifier(
    Set<AiSkill>.unmodifiable(widget.disabled),
  );
  final _search = TextEditingController();
  String _query = '';
  _SkillFilter _filter = _SkillFilter.all;
  _UserSkills? _users;

  @override
  void initState() {
    super.initState();
    final store = widget.userSkillStore;
    if (aiBuiltinEnabled && store != null) {
      _users = _UserSkills(store)..load();
    }
  }

  @override
  void dispose() {
    _disabled.dispose();
    _users?.dispose();
    _search.dispose();
    super.dispose();
  }

  bool _isOn(AiSkill s) => !s.toggleable || !_disabled.value.contains(s);

  bool _matches(AiSkill s) {
    final pass = switch (_filter) {
      _SkillFilter.all => true,
      _SkillFilter.readOnly => s.readOnly,
      _SkillFilter.confirm => !s.readOnly,
      _SkillFilter.off => !_isOn(s),
    };
    if (!pass) return false;
    final q = _query.trim().toLowerCase();
    return q.isEmpty || s.searchText.contains(q);
  }

  Iterable<UserSkill> _custom(_SkillFilter f) {
    final items = _users?.items ?? const <UserSkill>[];
    return switch (f) {
      _SkillFilter.all => items,
      _SkillFilter.off => items.where((s) => !s.enabled),
      _ => const [],
    };
  }

  int _count(_SkillFilter f) =>
      _custom(f).length +
      AiSkill.values.where((s) {
        return switch (f) {
          _SkillFilter.all => true,
          _SkillFilter.readOnly => s.readOnly,
          _SkillFilter.confirm => !s.readOnly,
          _SkillFilter.off => !_isOn(s),
        };
      }).length;

  void _toggle(AiSkill skill, bool enabled) {
    if (!skill.toggleable) return;
    final next = Set<AiSkill>.from(_disabled.value);
    if (enabled) {
      next.remove(skill);
    } else {
      next.add(skill);
    }
    _disabled.value = Set<AiSkill>.unmodifiable(next);
    widget.onChanged(_disabled.value);
  }

  void _open(AiSkill skill) => Navigator.push(
    context,
    aiRoute<void>(
      context,
      (_) => SkillDetailPage(
        skill: skill,
        disabled: _disabled,
        onToggle: _toggle,
        onTry: widget.onTry == null
            ? null
            : (text) {
                widget.onTry!(text);
                widget.onSelect?.call(skill);
              },
      ),
    ),
  );

  void _reset() {
    _search.clear();
    setState(() {
      _query = '';
      _filter = _SkillFilter.all;
    });
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    return Scaffold(
      backgroundColor: ios.page,
      appBar: const IosSettingsBar('技能', actions: []),
      body: ListenableBuilder(
        listenable: Listenable.merge([_disabled, _users]),
        builder: (context, _) => _list(context, ios),
      ),
    );
  }

  Widget _list(BuildContext context, IosColors ios) {
    final scheme = Theme.of(context).colorScheme;
    final visible = AiSkill.values.where(_matches).toSet();
    final q = _query.trim().toLowerCase();
    final custom = _custom(_filter)
        .where(
          (s) =>
              q.isEmpty ||
              s.name.toLowerCase().contains(q) ||
              s.description.toLowerCase().contains(q) ||
              s.body.toLowerCase().contains(q),
        )
        .toList();
    final add = q.isEmpty && _filter == _SkillFilter.all;
    final showFree = visible.contains(AiSkill.free);
    final enabledCount = AiSkill.values.where(_isOn).length;

    return ListView(
      padding: EdgeInsets.only(
        bottom: MediaQuery.paddingOf(context).bottom + 32,
      ),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: CupertinoSearchTextField(
              controller: _search,
              placeholder: '搜索技能或工具',
              backgroundColor: ios.fill,
              borderRadius: BorderRadius.circular(12),
              padding: const EdgeInsetsDirectional.fromSTEB(6, 10, 6, 10),
              prefixInsets: const EdgeInsetsDirectional.fromSTEB(10, 0, 0, 0),
              suffixInsets: const EdgeInsetsDirectional.fromSTEB(0, 0, 8, 0),
              prefixIcon: Icon(
                Icons.search_rounded,
                size: 19,
                color: ios.secondary,
              ),
              suffixIcon: const Icon(Icons.cancel_rounded, size: 18),
              placeholderStyle: TextStyle(fontSize: 16, color: ios.secondary),
              style: TextStyle(fontSize: 16, color: scheme.onSurface),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Row(
            children: [
              for (final (f, label) in const [
                (_SkillFilter.all, '全部'),
                (_SkillFilter.readOnly, '只读'),
                (_SkillFilter.confirm, '需确认'),
                (_SkillFilter.off, '已关闭'),
              ]) ...[
                if (f != _SkillFilter.all) const SizedBox(width: 8),
                _chip(context, ios, f, label),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 10, 32, 0),
          child: Text(
            '$enabledCount 个已开启 · 在菜单里选择或输入 /技能名',
            style: TextStyle(
              fontSize: 13,
              color: ios.secondary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        if (_users != null && (add || custom.isNotEmpty || _users!.failed))
          _UserGroup(_users!, custom, add, widget.onTry),
        if (showFree) ...[const IosHeader('默认'), _freeCard(context, ios)],
        for (final group in skillGroups)
          if (AiSkill.values
                  .where((s) => s.group == group && visible.contains(s))
                  .toList()
              case final items when items.isNotEmpty)
            IosGroup(
              header: group,
              children: [
                for (final s in items)
                  _SkillRow(
                    skill: s,
                    on: _isOn(s),
                    onOpen: () => _open(s),
                    onToggle: (v) => _toggle(s, v),
                  ),
              ],
            ),
        if (visible.isEmpty && custom.isEmpty && _users?.failed != true)
          _empty(context, ios),
        Padding(
          padding: const EdgeInsets.fromLTRB(36, 14, 36, 0),
          child: Text(
            '关掉的技能不会再被自动挑选或点名使用，相关提问交给始终开启的自由对话。'
            '要禁止读取课表、考试或提出改动，请到 AI 设置 → 能力权限。',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.45,
              color: ios.secondary,
            ),
          ),
        ),
      ],
    );
  }

  /// 筛选胶囊：40 高，外面留到 44 的点击区。选中黑底白字（深色反过来）。
  Widget _chip(
    BuildContext context,
    IosColors ios,
    _SkillFilter f,
    String label,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final sel = _filter == f;
    final fg = sel ? scheme.surface : scheme.onSurface;
    return Semantics(
      selected: sel,
      child: IosPressable(
        key: ValueKey('skill-filter-${f.name}'),
        pressedScale: .94,
        onTap: () => setState(() => _filter = f),
        child: SizedBox(
          height: 44,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                color: sel ? scheme.onSurface : ios.cell,
                borderRadius: BorderRadius.circular(20),
                border: sel || !ios.dark
                    ? null
                    : Border.all(
                        color: ios.separator.withValues(alpha: .4),
                        width: .5,
                      ),
                boxShadow: sel || ios.dark
                    ? null
                    : [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: .04),
                          blurRadius: 6,
                          offset: const Offset(0, 1),
                        ),
                      ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: sel ? FontWeight.w600 : FontWeight.w500,
                      color: fg,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    '${_count(f)}',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: fg.withValues(alpha: .6),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 自由对话：单独一张大卡片，整卡进详情，不放开关。
  Widget _freeCard(BuildContext context, IosColors ios) {
    final scheme = Theme.of(context).colorScheme;
    const free = AiSkill.free;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(iosCellRadius),
        child: ColoredBox(
          color: ios.cell,
          child: Semantics(
            label: '${free.title}，兜底，查看详情',
            child: IosPressable(
              onTap: () => _open(free),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(46 * .27),
                        boxShadow: [
                          BoxShadow(
                            color: free.color.withValues(
                              alpha: ios.dark ? .26 : .24,
                            ),
                            blurRadius: 14,
                            spreadRadius: -2,
                            offset: const Offset(0, 5),
                          ),
                        ],
                      ),
                      child: const SkillTile(free, size: 46),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              Text(
                                free.title,
                                style: TextStyle(
                                  fontSize: 17,
                                  height: 1.3,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onSurface,
                                ),
                              ),
                              SkillTag(
                                '兜底',
                                background: scheme.primary.withValues(
                                  alpha: ios.dark ? .18 : .12,
                                ),
                                foreground: scheme.onPrimaryContainer,
                              ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            free.blurb,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              height: 1.4,
                              color: ios.secondary,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  color: ios.dark
                                      ? const Color(0xFF30D158)
                                      : const Color(0xFF34C759),
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '始终开启 · ${free.toolKeys.length} 个工具 · 改动前会问你',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: ios.secondary,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    const IosChevron(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _empty(BuildContext context, IosColors ios) => Container(
    margin: const EdgeInsets.fromLTRB(16, 22, 16, 0),
    padding: const EdgeInsets.fromLTRB(24, 28, 24, 14),
    decoration: BoxDecoration(
      color: ios.cell,
      borderRadius: BorderRadius.circular(iosCellRadius),
    ),
    child: Column(
      children: [
        Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(color: ios.fill, shape: BoxShape.circle),
          child: Icon(Icons.search_off_rounded, size: 26, color: ios.secondary),
        ),
        const SizedBox(height: 12),
        Text(
          '没有找到相关技能',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '换个关键词，或者看看全部技能',
          style: TextStyle(fontSize: 13, color: ios.secondary),
        ),
        const SizedBox(height: 6),
        IosTextButton('显示全部', onPressed: _reset),
      ],
    ),
  );
}

/// 技能行：图标、标题 + 权限标签、一句简介、开关。
/// 点开关只切换启用，点其余部分进详情；继承 [IosRow] 让分隔线从文字处开始。
class _SkillRow extends IosRow {
  _SkillRow({
    required this.skill,
    required this.on,
    required VoidCallback onOpen,
    required this.onToggle,
  }) : super(title: skill.title, onTap: onOpen);

  final AiSkill skill;
  final bool on;
  final ValueChanged<bool> onToggle;

  @override
  double get inset => 60;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    // 左半段进详情、右半段切开关，各自独立响应且高度均不小于 64，拖动液态开关时行底不误闪。
    return Row(
      children: [
        Expanded(
          child: IosPressable(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 64),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 11, 8, 11),
                child: Row(
                  children: [
                    AnimatedOpacity(
                      opacity: on ? 1 : .45,
                      duration: const Duration(milliseconds: 200),
                      child: SkillTile(skill, size: 32),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Semantics(
                        label:
                            '${skill.title}，${skill.readOnly ? '只读' : '需确认'}，查看详情',
                        excludeSemantics: true,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // 技能名放不下时权限标签换行，不把名字挤成省略号。
                            Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 6,
                              runSpacing: 2,
                              children: [
                                AnimatedDefaultTextStyle(
                                  duration: const Duration(milliseconds: 200),
                                  style: TextStyle(
                                    fontSize: 16.5,
                                    height: 1.25,
                                    color: on ? ink : ios.secondary,
                                  ),
                                  child: Text(
                                    skill.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                AnimatedOpacity(
                                  opacity: on ? 1 : .65,
                                  duration: const Duration(milliseconds: 200),
                                  child: SkillPermTag(skill.readOnly),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              skill.blurb,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                color: ios.secondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onToggle(!on),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 64),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 10, 16, 10),
              child: Center(
                child: Semantics(
                  label: '${skill.title}开关',
                  toggled: on,
                  child: IosSwitch(
                    key: ValueKey('skill-switch-${skill.name}'),
                    value: on,
                    onChanged: onToggle,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
