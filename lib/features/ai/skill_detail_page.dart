import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../ios.dart';
import 'skills.dart';
import 'tools.dart';

/// 技能页的展示文案和配色，只用于界面；技能本身的数据、权限和路由仍在 [AiSkill]。
extension SkillLook on AiSkill {
  Color get color => switch (this) {
    AiSkill.free => const Color(0xFF2F7CF6),
    AiSkill.scan => const Color(0xFF7A5AF0),
    AiSkill.adjust => const Color(0xFFFF9800),
    AiSkill.agenda => const Color(0xFF26A69A),
    AiSkill.freeTime => const Color(0xFF00B35A),
    AiSkill.study => const Color(0xFF5C6BC0),
    AiSkill.exams => const Color(0xFFFF5252),
    AiSkill.stats => const Color(0xFF29A3E0),
  };

  IconData get glyph => switch (this) {
    AiSkill.free => Icons.chat_bubble_outline_rounded,
    AiSkill.scan => Icons.document_scanner_outlined,
    AiSkill.adjust => Icons.swap_horiz_rounded,
    AiSkill.agenda => Icons.calendar_today_rounded,
    AiSkill.freeTime => Icons.schedule_rounded,
    AiSkill.study => Icons.menu_book_outlined,
    AiSkill.exams => Icons.assignment_outlined,
    AiSkill.stats => Icons.bar_chart_rounded,
  };

  /// 列表页的分组；自由对话单独放在「默认」卡片里。
  String get group => switch (this) {
    AiSkill.free => '默认',
    AiSkill.scan || AiSkill.adjust || AiSkill.agenda => '课表',
    AiSkill.freeTime || AiSkill.study => '时间',
    AiSkill.exams || AiSkill.stats => '考试与统计',
  };

  /// 列表行里的一句话简介。
  String get blurb => switch (this) {
    AiSkill.free => '其他技能用不上时由它接手，课表相关的问题都可以问',
    AiSkill.scan => '从截图或通知提取课程与考试',
    AiSkill.adjust => '停课、调课、换教室，自动查冲突',
    AiSkill.agenda => '按日期列出课程、考试和教室',
    AiSkill.freeTime => '在 08:00–22:00 找连续空档',
    AiSkill.study => '结合考试和空档排复习计划',
    AiSkill.exams => '考试倒计时，增改或取消考试',
    AiSkill.stats => '按课程统计本学期课时',
  };

  /// 详情页「它会做什么」。
  String get about => switch (this) {
    AiSkill.free =>
      '课表相关的问题都可以问。咕嘎会按需查询课表和考试来回答，只有你明确要求改动时，才会列出变动请你确认。其他技能都用不上时，由它接手。',
    AiSkill.scan => '发一张教务系统截图、课表照片或通知，咕嘎会识别其中的课程和考试，和现有课表比对后列出要新增的内容，等你确认再保存。',
    AiSkill.adjust => '把停课、调课或换教室的通知交给咕嘎，它会找到对应的课，检查新时间有没有冲突，再把变动列给你确认。',
    AiSkill.agenda => '按日期查看课程、考试和上课教室，适合出门前看一眼今天要去哪。',
    AiSkill.freeTime => '在每天 08:00–22:00 之间，找出没有课也没有考试的连续时间段，适合约人或排自习。',
    AiSkill.study => '根据接下来的考试和你的空闲时间，排出一份复习计划。只给建议，不修改课表。',
    AiSkill.exams => '查看每场考试的倒计时、时间和地点。也可以让咕嘎新增、修改或取消考试，保存前会先请你确认，并检查是否和课程冲突。',
    AiSkill.stats => '按课程统计本学期或指定日期范围内的课时数，方便核对学分和出勤。',
  };

  /// 详情页「可以这样问」，第一条也是「在对话中试用」填入的文字。
  List<String> get asks => switch (this) {
    AiSkill.free => const ['这周三下午有什么课？', '帮我把周五的实验课挪到下周'],
    AiSkill.scan => const ['识别这张教务截图里的课程', '把这条考试通知加进课表'],
    AiSkill.adjust => const ['周四 3–4 节的高数换到 B204', '下周一的英语停课一次'],
    AiSkill.agenda => const ['明天有哪些课和考试？', '下周三在哪个教室上课？'],
    AiSkill.freeTime => const ['下周有哪些至少两小时的空闲？', '周末哪天下午有空？'],
    AiSkill.study => const ['按考试安排未来两周的复习', '生成一份可交互的复习计划'],
    AiSkill.exams => const ['离下一场考试还有几天？', '把线代考试改到 12 月 26 日上午'],
    AiSkill.stats => const ['这学期每门课一共多少课时？', '本周一共上几节课？'],
  };

  /// 按 [toolNames] 的顺序列出用到的工具。
  List<String> get toolKeys => [
    for (final key in toolNames.keys)
      if (allowed.contains(key)) key,
  ];

  /// 技能名、简介和工具中文名拼在一起，供搜索。
  String get searchText => [
    title,
    summary,
    blurb,
    about,
    for (final key in allowed) toolNames[key] ?? key,
  ].join(' ').toLowerCase();
}

/// 列表页分组顺序。
const skillGroups = ['课表', '时间', '考试与统计'];

/// 工具的中文名（去掉括号里的时段说明，详情页里另有说明）。
String toolLabel(String key) =>
    (toolNames[key] ?? key).replaceAll('（08:00–22:00）', '');

IconData _toolIcon(String key) => switch (key) {
  'get_schedule' => Icons.calendar_today_rounded,
  'get_exams' => Icons.assignment_outlined,
  'find_free_time' => Icons.schedule_rounded,
  'check_conflicts' => Icons.warning_amber_rounded,
  'get_statistics' => Icons.bar_chart_rounded,
  _ => Icons.build_outlined,
};

/// 技能图标：列表和详情共用同一个 Hero，进详情时图标放大飞过去。
class SkillTile extends StatelessWidget {
  const SkillTile(this.skill, {super.key, required this.size, this.icon});
  final AiSkill skill;
  final double size;

  /// 图标尺寸，默认按 [IosTile] 的比例。
  final double? icon;

  @override
  Widget build(BuildContext context) => Hero(
    tag: 'skill-tile-${skill.name}',
    child: SizedBox.square(
      dimension: size,
      child: FittedBox(
        child: IosTile(
          null,
          skill.color,
          size: size,
          child: Icon(
            skill.glyph,
            size: icon ?? size * .64,
            color: Colors.white,
          ),
        ),
      ),
    ),
  );
}

/// 权限小标签：只读绿、需确认橙；深浅色各一套固定色。
class SkillPermTag extends StatelessWidget {
  const SkillPermTag(this.readOnly, {super.key});
  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    final dark = IosColors.of(context).dark;
    final (bg, fg) = readOnly
        ? dark
              ? (
                  const Color(0xFF30D158).withValues(alpha: .18),
                  const Color(0xFF5DD87D),
                )
              : (
                  const Color(0xFF34C759).withValues(alpha: .14),
                  const Color(0xFF1E7B34),
                )
        : dark
        ? (
            const Color(0xFFFF9F0A).withValues(alpha: .20),
            const Color(0xFFFFB547),
          )
        : (
            const Color(0xFFFF9500).withValues(alpha: .15),
            const Color(0xFFA14F00),
          );
    return SkillTag(readOnly ? '只读' : '需确认', background: bg, foreground: fg);
  }
}

/// 18 高的小圆角标签。
class SkillTag extends StatelessWidget {
  const SkillTag(
    this.label, {
    super.key,
    required this.background,
    required this.foreground,
  });
  final String label;
  final Color background, foreground;

  @override
  // 至少 18 高，系统字号放大时跟着长高，不把字裁掉。
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(6),
    ),
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 18),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Align(
          widthFactor: 1,
          heightFactor: 1,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              height: 1.1,
              fontWeight: FontWeight.w600,
              color: foreground,
            ),
          ),
        ),
      ),
    ),
  );
}

/// 分组里的一行自定义内容；继承 [IosRow] 只为让 [IosGroup] 的分隔线从文字处开始。
class _GroupLine extends IosRow {
  const _GroupLine({required this.child, this.pad = 16, super.onTap})
    : super(title: '');
  final Widget child;
  final double pad;

  @override
  double get inset => pad;

  @override
  Widget build(BuildContext context) =>
      IosPressable(onTap: onTap, child: child);
}

/// 技能详情页。开关和列表页共用 [disabled] 这一份状态，返回列表时立即一致。
class SkillDetailPage extends StatefulWidget {
  const SkillDetailPage({
    super.key,
    required this.skill,
    required this.disabled,
    required this.onToggle,
    this.onTry,
  });

  final AiSkill skill;
  final ValueListenable<Set<AiSkill>> disabled;
  final void Function(AiSkill skill, bool enabled) onToggle;

  /// 回到对话并把文字填进输入框（不发送）；为空时不显示试用入口。
  final ValueChanged<String>? onTry;

  @override
  State<SkillDetailPage> createState() => _SkillDetailPageState();
}

class _SkillDetailPageState extends State<SkillDetailPage> {
  final _scroll = ScrollController();
  bool _pinned = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  void _onScroll() {
    final next = _scroll.hasClients && _scroll.offset > 132;
    if (next != _pinned) setState(() => _pinned = next);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  AiSkill get skill => widget.skill;
  ValueChanged<String>? get onTry => widget.onTry;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final tools = skill.toolKeys;
    final bottom = MediaQuery.paddingOf(context).bottom;

    return Scaffold(
      backgroundColor: ios.page,
      // 顶部只留返回键；上滑过头图后再淡入技能名，对齐原生 iOS 详情页习惯。
      appBar: IosSettingsBar(
        skill.title,
        actions: const [],
        showTitle: _pinned,
      ),
      body: ValueListenableBuilder<Set<AiSkill>>(
        valueListenable: widget.disabled,
        builder: (context, off, _) {
          final on = !skill.toggleable || !off.contains(skill);
          return ListView(
            controller: _scroll,
            padding: EdgeInsets.only(bottom: bottom + 32),
            children: [
              _header(context, ios, tools.length),
              if (onTry != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 26, 16, 0),
                  child: _TryButton(onTap: () => onTry!(skill.asks.first)),
                ),
              Container(
                margin: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                constraints: const BoxConstraints(minHeight: 56),
                padding: const EdgeInsets.only(left: 16, right: 12),
                decoration: BoxDecoration(
                  color: ios.cell,
                  borderRadius: BorderRadius.circular(iosCellRadius),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '启用这个技能',
                        style: TextStyle(
                          fontSize: 16.5,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    if (skill.toggleable)
                      Semantics(
                        label: '启用${skill.title}',
                        toggled: on,
                        child: IosSwitch(
                          key: ValueKey('skill-detail-switch-${skill.name}'),
                          value: on,
                          onChanged: (v) => widget.onToggle(skill, v),
                        ),
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: ios.dark
                                    ? const Color(0xFF30D158)
                                    : const Color(0xFF34C759),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '始终开启',
                              style: TextStyle(
                                fontSize: 16,
                                color: ios.secondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              const IosHeader('它会做什么'),
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 16),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: ios.cell,
                  borderRadius: BorderRadius.circular(iosCellRadius),
                ),
                child: Text(
                  skill.about,
                  style: TextStyle(
                    fontSize: 15,
                    height: 1.55,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              IosGroup(header: '权限', children: [_permission(context, ios)]),
              IosGroup(
                header: '用到的工具 · ${tools.length}',
                children: [for (final key in tools) _tool(context, ios, key)],
              ),
              IosGroup(
                header: '可以这样问',
                children: [
                  for (final ask in skill.asks) _ask(context, scheme, ask),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(36, 10, 36, 0),
                child: Text(
                  skill.toggleable
                      ? '这是咕嘎 AI 自带的技能。关掉后咕嘎不再自动挑选或点名使用它，相关提问交给自由对话。'
                            '要禁止读取或改动，请到 AI 设置 → 能力权限。'
                      : '自由对话负责兜底，不能关闭。',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.45,
                    color: ios.secondary,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _header(BuildContext context, IosColors ios, int toolCount) => Column(
    children: [
      const SizedBox(height: 4),
      // 图标下面垫一层同色柔光，比平铺的方块更有层次。
      DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(21),
          boxShadow: [
            BoxShadow(
              color: skill.color.withValues(alpha: ios.dark ? .28 : .32),
              blurRadius: 24,
              spreadRadius: -4,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: SkillTile(skill, size: 76, icon: 40),
      ),
      const SizedBox(height: 16),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Text(
          skill.title,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 26,
            height: 1.2,
            fontWeight: FontWeight.w700,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
      ),
      const SizedBox(height: 8),
      // 窄屏或大字号放不下一行时，权限标签换到下一行。
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 6,
          children: [
            Text(
              '内置技能 · $toolCount 个工具',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: ios.secondary),
            ),
            SkillPermTag(skill.readOnly),
          ],
        ),
      ),
    ],
  );

  Widget _permission(BuildContext context, IosColors ios) {
    final ro = skill.readOnly;
    return _GroupLine(
      pad: 60,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Row(
          children: [
            IosTile(
              ro ? Icons.visibility_outlined : Icons.verified_user_outlined,
              ro ? const Color(0xFF34C759) : const Color(0xFFFF9500),
              size: 32,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ro ? '只读' : '改动前会问你',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    ro ? '只查询课表和考试，不会改动任何内容。' : '咕嘎会先列出要改的内容，你点确认后才保存。',
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.35,
                      color: ios.secondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tool(BuildContext context, IosColors ios, String key) => _GroupLine(
    pad: 58,
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: ios.fill,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(_toolIcon(key), size: 17, color: ios.secondary),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    toolLabel(key),
                    style: TextStyle(
                      fontSize: 16,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    key,
                    style: TextStyle(
                      fontSize: 12,
                      fontFamily: 'monospace',
                      fontFamilyFallback: const [
                        'Menlo',
                        'Consolas',
                        'Roboto Mono',
                      ],
                      color: ios.secondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _ask(BuildContext context, ColorScheme scheme, String ask) =>
      _GroupLine(
        onTap: onTry == null ? null : () => onTry!(ask),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '“$ask”',
                    style: TextStyle(
                      fontSize: 15.5,
                      height: 1.35,
                      color: scheme.primary,
                    ),
                  ),
                ),
                if (onTry != null) ...[
                  const SizedBox(width: 10),
                  Icon(
                    Icons.north_east_rounded,
                    size: 18,
                    color: scheme.primary.withValues(alpha: .75),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
}

class _TryButton extends StatelessWidget {
  const _TryButton({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = IosColors.of(context).dark;
    return IosPressable(
      onTap: onTap,
      pressedScale: .97,
      child: Container(
        height: 52,
        decoration: BoxDecoration(
          color: scheme.primary,
          borderRadius: BorderRadius.circular(26),
          boxShadow: [
            BoxShadow(
              // 深色墨黑主题的主色接近纯白，不用亮色投影避免发虚。
              color: dark
                  ? Colors.black.withValues(alpha: .28)
                  : scheme.primary.withValues(alpha: .22),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.chat_bubble_outline_rounded,
              size: 20,
              color: scheme.onPrimary,
            ),
            const SizedBox(width: 8),
            Text(
              '在对话中试用',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: scheme.onPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
