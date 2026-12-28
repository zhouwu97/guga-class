import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../ai_import.dart';
import '../workspaces/workspace.dart';
import 'agent_runtime.dart';
import 'generative_ui/actions.dart' show StudyPlanDraft;
import 'generative_ui/figure_notice.dart';
import 'plans/plan_confirmation.dart' show scheduleStudyDraft;
import 'plans/study_plan_model.dart';
import 'process_step.dart';
import 'security/capabilities.dart';
import 'session.dart' show Data;
import 'tools.dart';

/// 用户对一次修改的答复。没等到答复和写入失败都不算同意。
enum ActionReply { applied, declined, unanswered, failed }

typedef ChangeReceipt = ({
  ActionReply reply,
  List<AiChange> applied,
  LocalTerm term,
});
typedef PlanReceipt = ({ActionReply reply, StudyPlan? plan});

/// 本轮的写入回执。禁用执行器时也要记录模型误报的写入。
class ActionReceipts {
  /// 每个工具最近一次提交没有写入的原因。用户答复过就算有了结论。
  /// 模型怎么说都不算，回答收尾前以这里为准。
  final _unwritten = <String>{};
  bool _applied = false;
  static const _uncertain = '写入结果未能确认，请核对。';
  bool _unknown = false;
  void uncertain() {
    _unknown = true;
  }

  static const _imported = '使用导入的技能时不能改课表。去掉这个技能再说一次就行。';
  bool _blockedBySkill = false;
  void rejectImportedChange() {
    _blockedBySkill = true;
  }

  static const _memory = '记忆没有更新。';
  static const _none = '课表没有改动。', _partial = '还有修改没有写入课表。', _plan = '复习计划没有保存。';
  static String withMemoryFailure(String? note) =>
      note?.endsWith(_memory) == true ? note! : (note ?? '') + _memory;
  static String? previous(Object? stored) {
    if (stored is! String || stored.isEmpty) return null;
    if (stored.length > 160) return null;
    var rest = stored;
    // 按交付顺序只接受完整的固定说明。
    for (final first in [_none, _partial, _uncertain]) {
      if (rest.startsWith(first)) {
        rest = rest.substring(first.length);
        break;
      }
    }
    if (rest.startsWith(_plan)) rest = rest.substring(_plan.length);
    if (rest.startsWith(_imported)) rest = rest.substring(_imported.length);
    if (rest.endsWith(_memory)) {
      rest = rest.substring(0, rest.length - _memory.length);
    }
    if (rest.isEmpty || FigureNotice.valid(rest)) return '上轮应用说明：$stored';
    return null;
  }

  void settle(String tool, String result) {
    final data = jsonDecode(result);
    // 已有项无需写入，也不能冲掉同轮其他操作的失败说明。
    if (data is Map && data['status'] == 'exists') return;
    if (data is Map &&
        tool == AgentActions.change &&
        data['status'] == 'applied') {
      _applied = true;
      if (data['not_applied'] == null) {
        _unwritten.remove(tool);
        return;
      }
    } else if (data is Map &&
        tool == AgentActions.plan &&
        data['status'] == 'saved') {
      _unwritten.remove(tool);
      return;
    }
    _unwritten.add(tool);
  }

  String? get disclosure {
    final notes = [
      if (_unknown)
        _uncertain
      else ...[
        if (_unwritten.contains(AgentActions.change))
          _applied ? _partial : _none,
        if (_unwritten.contains(AgentActions.plan)) _plan,
      ],
      if (_blockedBySkill) _imported,
    ];
    return notes.isEmpty ? null : notes.join();
  }
}

/// 让模型在同一轮里动手，并看到真实结果再决定下一步。
/// 这里只负责核对参数、整理回执。弹确认、写入和撤销都由页面完成，
/// 没有用户点头，任何工具都不能改动数据。
class AgentActions extends ActionReceipts {
  AgentActions({
    required this.read,
    required this.confirmChanges,
    this.confirmPlan,
    this.plans,
  });

  static const change = 'change_schedule',
      plan = 'save_study_plan',
      listing = 'get_study_plans',
      steps = 'plan_steps';

  /// 只供逐包冻结的旧测试关闭，用来核对不动手的请求一字未变。
  @visibleForTesting
  static bool enabled = true;

  static bool writes(String name) => name == change || name == plan;

  /// 读取此刻的课表。确认写入后，后面的查询和核对都以新课表为准。
  final LocalTerm Function() read;
  LocalTerm get term => read();

  final Future<ChangeReceipt> Function(List<AiChange> items) confirmChanges;

  /// 与已有计划编号相同时表示修改那一份。
  final Future<PlanReceipt> Function(StudyPlan plan)? confirmPlan;
  final List<StudyPlan> Function()? plans;

  static Data changeSchema(Set<ChangeKind> kinds) {
    final add = kinds.contains(ChangeKind.addCourse);
    final adjust = kinds.contains(ChangeKind.adjustCourse);
    final exam = kinds.contains(ChangeKind.addExam);
    final edit = kinds.contains(ChangeKind.editExam);
    Data text([String? note]) => {'type': 'string', 'description': ?note};
    Data whole([String? note]) => {'type': 'integer', 'description': ?note};
    Data rows(Data fields) => {
      'type': 'array',
      'items': {
        'type': 'object',
        'properties': fields,
        'required': ['op', 'name'],
        'additionalProperties': false,
      },
    };
    return toolSchema(
      change,
      '修改课表或考试。今天已经过去的时间不能再安排。用户提出要改就调用，同一件事的改动一次交齐。'
      '本机核对后请用户确认，同意的部分才写入，返回实际结果。返回 error 时按原因改正再交。'
      '缺少必要信息先追问，不要猜。',
      {
        if (add || adjust)
          'courses': rows({
            'op': {
              'type': 'string',
              'enum': [
                if (add) 'add',
                if (adjust) ...['move', 'cancel', 'restore', 'delete'],
              ],
              'description': [
                if (add) 'add 新增',
                if (adjust)
                  'move 调课或换教室，cancel 停课，'
                      'restore 把这次调课、停课、换教室恢复原样，delete 删除整门手动课',
              ].join('，'),
            },
            'name': text(adjust ? '已有课程写课表里的全名，不知道先查课表' : null),
            'date': text('原来或新增的上课日期 YYYY-MM-DD，可代替 weekday 和 weeks'),
            'weekday': whole('1 到 7'),
            'weeks': {
              'type': 'array',
              'items': {'type': 'integer'},
            },
            'start_section': whole(),
            'end_section': whole(),
            'location': text(adjust ? '新增或换到的教室' : null),
            if (add) 'teacher': text(),
            if (adjust) ...{
              'to_date': text('调到的日期 YYYY-MM-DD'),
              'to_weekday': whole(),
              'to_start_section': whole(),
              'to_end_section': whole(),
            },
          }),
        if (exam || edit)
          'exams': rows({
            'op': {
              'type': 'string',
              'enum': [
                if (exam) 'add',
                if (edit) ...['update', 'delete'],
              ],
            },
            if (edit) 'id': text('查询考试得到的 id，修改和删除时填写'),
            'name': text(),
            if (edit) 'from_date': text('修改前的日期'),
            'date': text('YYYY-MM-DD'),
            'start': text('HH:mm'),
            'end': text('HH:mm'),
            'location': text(),
            'seat': text(),
            'note': text(),
          }),
      },
      optional: const {'courses', 'exams'},
    );
  }

  static final planSchema = toolSchema(
    plan,
    '把复习或学习任务排进空闲时间并保存为复习计划。先查清考试和空闲再调用。'
    '只写 date 时本机在那天找空档，每天的量有要求就逐项写 date。对钟点也有要求再写 start。'
    '都不写就在 08:00–22:00 的空档里自动排。'
    '保存前请用户确认，返回实际排好的时间。返回 error 时按原因调整再交。'
    '修改已有计划时带 plan_id，tasks 写改后全部没完成的任务，已完成的自动保留。',
    {
      'plan_id': {'type': 'string', 'description': '查询计划得到的 id，新建时不写'},
      'title': {'type': 'string'},
      'days': {'type': 'integer', 'description': '从今天起排几天，1 到 90'},
      'tasks': {
        'type': 'array',
        'items': {
          'type': 'object',
          'properties': {
            'subject': {'type': 'string'},
            'title': {'type': 'string', 'description': '具体做什么，不超过 160 字'},
            'minutes': {'type': 'integer', 'description': '5 到 720'},
            'date': {'type': 'string', 'description': 'YYYY-MM-DD'},
            'start': {'type': 'string', 'description': 'HH:mm，要同时写 date'},
          },
          'required': ['subject', 'title', 'minutes'],
          'additionalProperties': false,
        },
      },
    },
    optional: const {'plan_id'},
  );

  static final plansSchema = toolSchema(
    listing,
    '查全部计划和完成情况。合计不超过40项直接返回任务，否则用 plan_id 查看，每页最多40项。remaining 大于0时用 offset 续读，修改前读全。',
    const {
      'plan_id': {'type': 'string', 'description': '简表中的 id'},
      'offset': {'type': 'integer', 'minimum': 0, 'description': '已读任务数'},
    },
    optional: const {'plan_id', 'offset'},
  );

  String listPlans([Data args = const {}]) {
    final all = plans?.call() ?? const <StudyPlan>[];
    Data brief(StudyPlan p) => {
      'id': p.id,
      'title': p.title,
      'start': p.startDate,
      'end': p.endDate,
      'task_count': p.tasks.length,
      'completed': p.completedCount,
    };
    const limit = 40;
    Data detail(StudyPlan plan, int offset) {
      final page = plan.tasks.skip(offset).take(limit).toList();
      return {
        ...brief(plan),
        'tasks': [
          for (final t in page)
            {
              'date': ?t.date,
              'start': ?t.start,
              'subject': t.subject,
              'title': t.title,
              'minutes': t.plannedMinutes,
              'done': t.completed,
            },
        ],
        'remaining': plan.tasks.length - offset - page.length,
      };
    }

    final id = args['plan_id'];
    if (id == null) {
      final inline =
          all.fold<int>(0, (count, p) => count + p.tasks.length) <= limit;
      return jsonEncode({
        'total': all.length,
        'plans': [for (final p in all) inline ? detail(p, 0) : brief(p)],
      });
    }
    final plan = all.where((p) => p.id == id).firstOrNull;
    if (plan == null) return toolError('没有找到该计划，请重新查看计划编号');
    final offset = args['offset'] ?? 0;
    if (offset is! int || offset < 0 || offset > plan.tasks.length) {
      return toolError('请按已经读取的任务数填写 offset');
    }
    return jsonEncode(detail(plan, offset));
  }

  static final stepsSchema = toolSchema(
    steps,
    '给用户看的任务清单。任务要分三步以上才用，与第一批工具同时调用；'
    '每完成一步，在下一批调用里带上更新后的完整清单。简单问题不用。',
    {
      'steps': {
        'type': 'array',
        'items': {
          'type': 'object',
          'properties': {
            'title': {'type': 'string', 'description': '不超过 20 字'},
            'status': {
              'type': 'string',
              'enum': ['todo', 'doing', 'done', 'skipped'],
            },
          },
          'required': ['title', 'status'],
          'additionalProperties': false,
        },
      },
    },
  );

  static List<TaskStep>? readSteps(Object? raw) {
    if (raw is! List || raw.isEmpty || raw.length > 12) return null;
    final steps = [for (final row in raw) ?TaskStep.read(row)];
    return steps.length == raw.length ? steps : null;
  }

  // 批量入口可能复用回调。只在一轮开始时清理，工具循环和传输重试都不重置。
  void beginTurn() {
    _refusals.clear();
    _unwritten.clear();
    _unknown = false;
    _applied = false;
    _blockedBySkill = false;
  }

  // 只记原操作对象，不记用户拒绝的目标参数。
  final _refusals = <Record, ActionReply>{};

  static Iterable<Record> _targets(AiChange item) sync* {
    if (item.course case final course?) {
      yield ('addCourse', course.name);
    } else if (item.exam case final exam?) {
      yield item.previous == null
          ? ('addExam', exam.name)
          : ('exam', item.previous!.id, item.deleting);
    } else if (item.rule case final rule?) {
      for (final week in item.weeks) {
        yield ('restore', rule.id, week);
      }
    } else {
      final block = item.block!;
      if (item.deleting) {
        yield ('delete', block.courseKey);
      } else {
        for (final week in item.weeks) {
          yield (
            item.type,
            block.courseKey,
            block.meetingKey,
            block.weekday,
            block.startSection,
            week,
          );
        }
      }
    }
  }

  void _remember(Iterable<Record> keys, ActionReply reply) {
    if (reply == ActionReply.declined || reply == ActionReply.unanswered) {
      for (final key in keys) {
        _refusals[key] = reply;
      }
    }
  }

  // 只比较新增内容。调课、删除及修改仍按原目标和版本核对。
  bool _exists(LocalTerm snapshot, AiChange item) {
    if (item.course case final draft?) {
      return snapshot.courses.any(
        (course) =>
            course.name == draft.name &&
            course.meetings.any(
              (meeting) =>
                  (meeting.teacher ?? course.teacher ?? '') ==
                      (draft.teacher ?? '') &&
                  (meeting.room ?? '') == (draft.location ?? '') &&
                  (meeting.note ?? '') == (draft.note ?? '') &&
                  meeting.weekday == draft.weekday &&
                  meeting.startSection == draft.startSection &&
                  meeting.endSection == draft.endSection &&
                  meeting.weeks.length == draft.weeks.length &&
                  meeting.weeks.containsAll(draft.weeks),
            ),
      );
    }
    final exam = item.exam;
    if (exam == null || item.previous != null || item.deleting) return false;
    String fields(LocalExam e) => jsonEncode(e.toJson()..remove('id'));
    return snapshot.exams.any((old) => fields(old) == fields(exam));
  }

  /// 只核对和确认，写入由 [confirmChanges] 完成。
  Future<String> submitChanges(
    Data args, {
    required bool Function(AiChange) allowed,
  }) async {
    final List<AiChange> items;
    final old = term;
    try {
      items = parseAiReply(
        jsonEncode({
          'courses': args['courses'] ?? const [],
          'exams': args['exams'] ?? const [],
        }),
        old,
      );
    } on FormatException catch (e) {
      return toolError('${e.message}。没有修改，可查询后改正再交。');
    }
    if (!items.every(allowed)) return toolError('本轮不能做这类修改，没有提交');
    final changes = items.where((item) => !_exists(old, item)).toList();
    if (changes.isEmpty) {
      return jsonEncode({'status': 'exists', 'message': '课表里已经有了，没有重复新增。'});
    }
    final blocked = changes
        .where((item) => _targets(item).any(_refusals.containsKey))
        .toSet();
    final pending = changes.where((item) => !blocked.contains(item)).toList();
    if (pending.isEmpty && blocked.isNotEmpty) {
      return _refused(
        _targets(blocked.first).map((key) => _refusals[key]).nonNulls.first,
      );
    }
    final before = conflicts(events(old)).toSet();
    try {
      final copy = LocalTerm.read(old.toJson());
      for (final item in pending) {
        item.applyTo(copy);
      }
      copy.validateSchedule();
    } catch (_) {
      return toolError('这些改动互相冲突，或与已有的调课重复，没有修改。请重新查询课表后再交。');
    }
    final receipt = await confirmChanges(pending);
    if (receipt.reply != ActionReply.applied) {
      _remember(pending.expand(_targets), receipt.reply);
      return _refused(receipt.reply);
    }
    _remember(
      pending.where((item) => !receipt.applied.contains(item)).expand(_targets),
      ActionReply.declined,
    );
    String line(AiChange item) {
      final (title, detail, tag) = describeChange(item, old);
      return '${tag ?? '新增'} $title $detail';
    }

    final fresh = conflicts(
      events(receipt.term),
    ).where((c) => !before.contains(c)).take(6).toList();
    return jsonEncode({
      'status': 'applied',
      'applied': [for (final item in receipt.applied) line(item)],
      if (receipt.applied.length < changes.length)
        'not_applied': [
          for (final item in changes)
            if (!receipt.applied.contains(item)) line(item),
        ],
      if (changes.length < items.length) 'existing': '相同课程或考试已经有了，没有重复新增。',
      if (blocked.isNotEmpty) 'message': '曾拒绝或未确认的操作未再提交，请直接说明。',
      'new_conflicts': fresh,
    });
  }

  Future<String> submitPlan(Data args) async {
    final confirm = confirmPlan;
    if (confirm == null) return toolError('当前不能保存复习计划');
    final StudyPlan? draft;
    try {
      draft = _draft(args);
    } on FormatException catch (e) {
      return toolError('${e.message}。没有保存。');
    }
    if (draft == null) {
      return jsonEncode({'status': 'exists', 'message': '相同的复习计划已经有了，没有重复保存。'});
    }
    final key = ('plan', args['plan_id']);
    if (_refusals[key] case final reply?) return _refused(reply);
    final receipt = await confirm(draft);
    _remember([key], receipt.reply);
    final saved = receipt.plan;
    if (receipt.reply != ActionReply.applied || saved == null) {
      return _refused(receipt.reply);
    }
    return jsonEncode({
      'status': 'saved',
      'title': saved.title,
      'tasks': [
        for (final t in saved.tasks)
          if (!t.completed)
            '${t.date} ${t.start}–${t.end} ${t.subject} ${t.title}',
      ],
      'where': '侧栏「复习计划」',
    });
  }

  bool _sameTasks(List rows, List<StudyTask> tasks) {
    if (rows.length != tasks.length) return false;
    final left = [...tasks];
    // 先匹配有固定时间的项，保留重复任务的数量。
    for (final specificity in [2, 1, 0]) {
      for (final row in rows) {
        if (row is! Map ||
            row['subject'] is! String ||
            row['title'] is! String ||
            row['minutes'] is! int) {
          return false;
        }
        if ((row['start'] != null
                ? 2
                : row['date'] != null
                ? 1
                : 0) !=
            specificity) {
          continue;
        }
        final i = left.indexWhere(
          (item) =>
              item.subject == row['subject'].trim() &&
              item.title == row['title'].trim() &&
              item.plannedMinutes == row['minutes'] &&
              (row['date'] == null || item.date == row['date']) &&
              (row['start'] == null || item.start == row['start']),
        );
        if (i < 0) return false;
        left.removeAt(i);
      }
    }
    return left.isEmpty;
  }

  // 只有新建内容与已保存计划完全相同时才返回空，无需再排期或确认。
  StudyPlan? _draft(Data args) {
    final title = args['title'], days = args['days'], rows = args['tasks'];
    if (title is! String || title.trim().isEmpty || title.length > 80) {
      throw const FormatException('计划缺少标题');
    }
    if (days is! int || days < 1 || days > 90) {
      throw const FormatException('days 应为 1 到 90 的整数');
    }
    if (rows is! List || rows.isEmpty || rows.length > 32) {
      throw const FormatException('tasks 应有 1 到 32 项');
    }
    final now = term;
    final id = args['plan_id'], existing = plans?.call() ?? const <StudyPlan>[];
    final old = id == null
        ? null
        : existing.where((p) => p.id == id).firstOrNull;
    if (id != null && old == null) {
      throw const FormatException('没有这份计划，请先查询已有计划');
    }
    // 在自动排期之前比较指定的任务，避免已有计划占用了原时段后被排到另一天。
    if (id == null &&
        existing.any(
          (p) => p.title == title.trim() && _sameTasks(rows, p.tasks),
        )) {
      return null;
    }
    // 别的计划里没做完的任务也占着时间。
    final busy = [
      for (final p in existing)
        if (p.id != old?.id)
          for (final t in p.tasks)
            if (!t.completed && t.hasValidSlot)
              (
                day: t.date!,
                start: t.start!,
                end: t.end!,
                title: '计划 ${t.subject}',
              ),
    ];
    final loose = <({String subject, String title, int minutes})>[];
    final dated = <({int index, int minutes, String date})>[];
    final fixed = <StudyTask>[];
    final today = calendarDate(schoolToday());
    final clock = DateTime.now().toUtc().add(const Duration(hours: 8));
    final minute = clock.hour * 60 + clock.minute;
    StudyTask at(int index, String date, int from, int minutes) =>
        StudyTask.create(
          subject: rows[index]['subject'],
          title: rows[index]['title'],
          date: date,
          start: slotClock(from),
          end: slotClock(from + minutes),
          plannedMinutes: minutes,
        );
    for (final (i, row) in rows.indexed) {
      final label = '第 ${i + 1} 项任务';
      if (row is! Map ||
          row['subject'] is! String ||
          row['title'] is! String ||
          (row['subject'] as String).trim().isEmpty) {
        throw FormatException('$label缺少科目或内容');
      }
      if ((row['subject'] as String).length > 80 ||
          (row['title'] as String).length > 160) {
        throw FormatException('$label的科目不能超过 80 字，内容不能超过 160 字');
      }
      final minutes = row['minutes'];
      if (minutes is! int || minutes < 5 || minutes > 720) {
        throw FormatException('$label的分钟数应为 5 到 720');
      }
      final date = row['date'], start = row['start'];
      if (date == null && start == null) {
        loose.add((
          subject: (row['subject'] as String).trim(),
          title: (row['title'] as String).trim(),
          minutes: minutes,
        ));
        continue;
      }
      if (date is! String || !validStudyDate(date)) {
        throw FormatException('$label的 date 格式应为 YYYY-MM-DD');
      }
      final from = clockMinutes(start is String ? start : null);
      if (start != null && from == null) {
        throw FormatException('$label的 start 格式应为 HH:mm');
      }
      if (date.compareTo(today) < 0 ||
          date == today && from != null && from < minute) {
        throw FormatException('$label的时间已经过去');
      }
      if (from == null) {
        dated.add((index: i, minutes: minutes, date: date));
      } else if (from + minutes >= 24 * 60) {
        throw FormatException('$label超出当天');
      } else {
        fixed.add(at(i, date, from, minutes));
      }
    }
    // 钟点固定的先占位，再给只定了日期的找当天最早的空档。
    for (final task in dated) {
      final day = DateTime.parse('${task.date}T00:00:00Z');
      final gaps = freeTimeByDay(
        [
          ...events(now),
          ...busy,
          for (final t in fixed)
            (day: t.date!, start: t.start!, end: t.end!, title: t.title),
        ],
        day,
        day,
      )[task.date]!;
      final earliest = task.date == today ? ((minute + 15) ~/ 15) * 15 : 0;
      final slot = [
        for (final gap in gaps)
          (start: gap.start < earliest ? earliest : gap.start, end: gap.end),
      ].where((gap) => gap.start + task.minutes <= gap.end).firstOrNull;
      if (slot == null) {
        throw FormatException(
          '${task.date} 放不下第 ${task.index + 1} 项任务的 ${task.minutes} 分钟，可换一天或拆短',
        );
      }
      fixed.add(at(task.index, task.date, slot.start, task.minutes));
    }
    final draft = scheduleStudyDraft(
      StudyPlanDraft(title.trim(), days, loose),
      now,
      origin: 'agent-${localId()}',
      fixed: fixed,
      busy: busy,
    );
    final homeless = draft.tasks.where((t) => !t.hasValidSlot).toList();
    if (homeless.isNotEmpty) {
      throw FormatException(
        '$days 天内的空闲放不下：${homeless.map((t) => '${t.subject} ${t.title} ${t.plannedMinutes} 分钟').join('；')}。可拆短、减少或延长天数',
      );
    }
    final clashes = detectStudyPlanConflicts(draft, now);
    if (clashes.isNotEmpty) {
      throw FormatException(
        '时间有冲突：${clashes.take(6).map((c) => c.description).join('；')}',
      );
    }
    for (final t in fixed) {
      final other = busy
          .where(
            (b) =>
                b.day == t.date &&
                b.start.compareTo(t.end!) < 0 &&
                t.start!.compareTo(b.end) < 0,
          )
          .firstOrNull;
      if (other != null) {
        throw FormatException(
          '${t.date} ${t.start} 与已有${other.title} ${other.start}–${other.end} 冲突',
        );
      }
    }
    if (old == null) return draft;
    final before = {
      for (final t in old.tasks)
        if (!t.completed) (t.subject, t.title): t,
    };
    final tasks = [
      ...old.tasks.where((t) => t.completed),
      for (final t in draft.tasks)
        before
                .remove((t.subject, t.title))
                ?.copyWith(
                  date: t.date,
                  start: t.start,
                  end: t.end,
                  plannedMinutes: t.plannedMinutes,
                ) ??
            t,
    ];
    final dates = [for (final t in tasks) ?t.date]..sort();
    return old.copyWith(
      title: draft.title,
      tasks: tasks,
      startDate: dates.first,
      endDate: dates.last,
    );
  }

  static String _refused(ActionReply reply) => switch (reply) {
    ActionReply.declined => jsonEncode({
      'status': 'declined',
      'message': '用户已拒绝，请直接说明没有写入，不要再提交。',
    }),
    ActionReply.unanswered => jsonEncode({
      'status': 'unanswered',
      'message': '用户没有回应确认，请直接说明没有写入，不要再提交。',
    }),
    _ => toolError('没有写入，课表可能刚被改过。请重新查询后再交。'),
  };
}
