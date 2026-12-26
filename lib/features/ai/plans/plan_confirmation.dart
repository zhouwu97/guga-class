import 'dart:convert';

import '../../workspaces/workspace.dart';
import '../generative_ui/actions.dart' show StudyPlanDraft;
import '../tools.dart';
import '../web_search.dart' show SearchSource;
import 'study_plan_model.dart';
import 'study_plan_store.dart';

/// 生成式规划器只提供任务和时长。用用户点预览时的可用时段安排草稿，
/// 无法容纳的任务留空给用户调整，不缩短任务、不越过请求的天数。
StudyPlan scheduleStudyDraft(
  StudyPlanDraft draft,
  LocalTerm term, {
  required String origin,
  DateTime? now,
  List<StudyTask> fixed = const [],
  List<Event> busy = const [],
}) {
  final instant = now ?? DateTime.now();
  final today = schoolToday(instant);
  final local = instant.toUtc().add(const Duration(hours: 8));
  final firstMinute = ((local.hour * 60 + local.minute + 15) ~/ 15) * 15;
  final from = DateTime.utc(today.year, today.month, today.day);
  final to = from.add(Duration(days: draft.days - 1));
  // 已经指定时间的任务先占位，其余的再往空档里排。
  final gaps = freeTimeByDay(
    [
      ...events(term),
      ...busy,
      for (final t in fixed)
        (day: t.date!, start: t.start!, end: t.end!, title: t.title),
    ],
    from,
    to,
  );
  final used = {for (final date in gaps.keys) date: 0};
  final tasks = [...fixed];
  for (final item in draft.tasks) {
    final days = gaps.keys.toList()
      ..sort((a, b) {
        final order = used[a]!.compareTo(used[b]!);
        return order != 0 ? order : a.compareTo(b);
      });
    String? date;
    int? start;
    for (final day in days) {
      final slots = gaps[day]!;
      for (var i = 0; i < slots.length; i++) {
        final gap = slots[i];
        final earliest = day == calendarDate(from) ? firstMinute : 0;
        final begin = gap.start < earliest ? earliest : gap.start;
        final end = begin + item.minutes;
        if (end > gap.end) continue;
        date = day;
        start = begin;
        used[day] = used[day]! + item.minutes;
        slots[i] = (start: end, end: gap.end);
        break;
      }
      if (date != null) break;
    }
    tasks.add(
      StudyTask.create(
        subject: item.subject,
        title: item.title,
        date: date,
        plannedMinutes: item.minutes,
        start: start == null ? null : slotClock(start),
        end: start == null ? null : slotClock(start + item.minutes),
      ),
    );
  }
  return StudyPlan.create(
    origin: origin,
    workspaceId: term.id,
    title: draft.title,
    startDate: calendarDate(from),
    endDate: calendarDate(to),
    tasks: tasks,
    now: instant,
  );
}

/// 引用只接受本轮工具写入的结果，正文、按钮和模型自填的引用没有写入权。
List<String> planSourceUrls(Map<String, dynamic> message) {
  final selected = message['planSources'];
  if (message['agentSearch'] != true ||
      message['failed'] == true ||
      message['insufficientEvidence'] == true) {
    return const [];
  }
  return {
    if (message['webSources'] case final List raw)
      for (final source in raw.map(SearchSource.read).whereType<SearchSource>())
        if (selected is List && selected.contains(source.uri.toString()))
          source.uri.toString(),
  }.toList(growable: false);
}

/// 与某一次实际打开的预览绑定。丢弃预览不会产生写操作。
class PlanConfirmation {
  PlanConfirmation({
    required this.workspace,
    required this.initial,
    required this.allowSave,
    required this.current,
  }) : revision = workspace.revision;

  final WorkspaceStore workspace;
  final StudyPlan initial;
  final bool allowSave;
  final bool Function() current;
  final int revision;
  static const lifetime = Duration(minutes: 5);
  final Stopwatch _elapsed = Stopwatch()..start();
  bool _consumed = false;

  static String origin(
    Map<String, dynamic> message,
    String sessionId,
    int index,
    String key,
  ) => jsonEncode([message['runId'] ?? sessionId, index, key]);

  bool get active =>
      _elapsed.elapsed < lifetime &&
      current() &&
      workspace.revision == revision &&
      workspace.book.active.id == initial.workspaceId;

  Future<void> confirm(StudyPlan edited, StudyPlanStore store) async {
    if (_consumed) throw StateError('确认已使用');
    _consumed = true;
    // 只准修改预览中开放的时段字段，来源和任务身份在打开时已经固定。
    if (!allowSave ||
        !active ||
        initial.origin == null ||
        edited.id != initial.id ||
        edited.tasks.isEmpty ||
        edited.tasks.length != initial.tasks.length) {
      throw StateError('确认已失效');
    }
    final tasks = <StudyTask>[];
    for (var i = 0; i < edited.tasks.length; i++) {
      final before = initial.tasks[i];
      final after = edited.tasks[i];
      if (before.id != after.id || !after.hasValidSlot) {
        throw StateError('请重新预览计划');
      }
      tasks.add(
        before.copyWith(
          date: after.date,
          start: after.start,
          end: after.end,
          plannedMinutes: after.plannedMinutes,
        ),
      );
    }
    final dates = tasks.map((t) => t.date!).toList()..sort();
    final plan = initial.copyWith(
      tasks: tasks,
      startDate: dates.first,
      endDate: dates.last,
    );
    bool valid() =>
        active && detectStudyPlanConflicts(plan, workspace.book.active).isEmpty;
    if (!valid()) throw StateError('计划时段已变化');
    await store.savePlan(plan, canCommit: valid);
  }
}
