import '../../ai_import.dart';
import 'glass.dart';
import 'security/capabilities.dart';

/// 只有斜线命令或界面显选才采用对应的操作范围。
enum AiSkill {
  free(
    '自由对话',
    AiIcons.chat,
    '按需查询课表与考试，明确要求时才提议修改',
    '',
    '按需查询，只有用户明确要求时才提议修改。',
    OperationScope.open,
  ),
  scan(
    '识别课表',
    AiIcons.image,
    '从截图或通知提取新增课程与考试',
    '请识别图片中的课程和考试，整理为待确认的变动。',
    '从截图或文本提取新增课程与考试，按作息换算节次。模糊字段先问清，避免重复添加，只输出新增提案。',
    OperationScope.additions,
  ),
  adjust(
    '处理调课',
    AiIcons.swap,
    '按通知停课、调课或换教室，自动核对冲突',
    '请根据以下通知调整课程：',
    '查询原课程，核对日期、周次与节次。区分单次停课与整门删除，列出调整前后及冲突，只能提议修改已有课程。',
    OperationScope.adjustments,
  ),
  agenda(
    '查询日程',
    AiIcons.calendar,
    '按日期列出课程、考试与教室安排',
    '今天有哪些课程和考试？',
    '查询课程和考试，按日期、起止时间、地点列出 Markdown 日程。区分没有安排和查询失败。',
    OperationScope.agenda,
  ),
  freeTime(
    '查找空闲',
    AiIcons.clock,
    '在 08:00–22:00 范围内查找连续空档',
    '下周有哪些至少连续两小时的空闲时间？',
    '先调用 find_free_time，按用户时长和时段筛选，简述结论和 08:00–22:00 计算范围。用 free_time 展示可筛选时段，避免重复列出相同数据。用户只要文字时直接列出满足条件的时段。查询失败要明确说明。',
    OperationScope.availability,
  ),
  exams(
    '考试助手',
    AiIcons.exam,
    '查看考试倒计时，或按要求增改取消考试',
    '未来 30 天有哪些考试？还剩几天？',
    '按日期列出考试、地点和倒计时。仅用户要求新增、修改或取消考试时才输出考试提案。修改前核对原考试 ID。',
    OperationScope.exams,
  ),
  study(
    '复习规划',
    AiIcons.book,
    '结合考试和空档安排复习计划，不修改课表',
    '查询未来两周的考试和空闲时间，生成一份可预览和保存的复习计划。',
    '先查考试和可用时间，再安排学习与休息，避开课程考试。优先生成 study_plan 原生卡片，每项列出具体日期、起止时间、科目和任务。由用户预览确认后保存，计划不写入课表。',
    OperationScope.study,
  ),
  stats(
    '课时统计',
    AiIcons.chart,
    '统计全学期或指定时段各门课的总课时',
    '统计这学期各门课的总课时。',
    '调用课时统计工具，按课程列出总课时数与占比。默认统计全学期，有明确日期范围时再传起止日期。统计结果不写入课表。',
    OperationScope.statistics,
  );

  const AiSkill(
    this.title,
    this.icon,
    this.summary,
    this.example,
    this.prompt,
    this.scope,
  );

  final String title, summary, example, prompt;
  final AiIcons icon;
  final OperationScope scope;

  String promptFor({required bool visualization}) => visualization
      ? prompt
      : switch (this) {
          freeTime =>
            '先调用 find_free_time，按用户时长和时段筛选，简述结论和 08:00–22:00 计算范围。直接列出满足条件的时段。查询失败要明确说明。',
          study =>
            '先查考试和可用时间，再安排学习与休息，避开课程考试。每项列出具体日期、起止时间、科目和任务。保存计划须经用户确认，计划不写入课表。',
          _ => prompt,
        };

  Set<String> get allowed => scope.tools;
  bool get needsConfirm => scope.changes.isNotEmpty;

  bool get readOnly => !needsConfirm;

  /// `free` 是兜底技能，始终启用。
  bool get toggleable => this != free;

  static AiSkill? byName(String? name) {
    if (name == null) return null;
    for (final skill in values) {
      if (skill.name == name) return skill;
    }
    return null;
  }

  static Set<AiSkill> parseDisabled(Object? raw) {
    if (raw is! List) return {};
    return {
      for (final item in raw)
        if (item is String)
          if (byName(item) case final s? when s.toggleable) s,
    };
  }

  bool permits(AiChange change) =>
      scope.changes.contains(ChangeKind.of(change));

  static AiSkill? command(String input) {
    final text = input.trimLeft();
    if (!text.startsWith('/')) return null;
    final name = text.substring(1).split(RegExp(r'\s')).first;
    return values.where((s) => s.title == name).firstOrNull;
  }
}
