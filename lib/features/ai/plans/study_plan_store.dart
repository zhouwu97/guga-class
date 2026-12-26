import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'study_plan_model.dart';

class PlanAlreadySaved implements Exception {
  const PlanAlreadySaved();
}

/// 独立复习计划与任务业务存储（ApplicationSupportDirectory/ai_plans/plans.json）。
/// 不使用长期记忆替代业务数据，也不混入课表分享文件；任务完成状态一律由本地数据决定。
class StudyPlanStore extends ChangeNotifier {
  StudyPlanStore({this.root, this.ephemeral = false});

  factory StudyPlanStore.ephemeral() => StudyPlanStore(ephemeral: true);

  final Directory? root;
  final bool ephemeral;
  final List<StudyPlan> _plans = [];
  // 页面被替换时新旧仓库可能同时存在，真实文件共用串行队列。
  static Future<void>? _diskTail;
  Future<void>? _memoryTail;
  bool _closed = false;
  bool _loadFailed = false;
  bool get loadFailed => _loadFailed;

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }

  bool _loaded = false;

  List<StudyPlan> plansFor(
    String workspaceId, {
    bool includeArchived = false,
  }) => [
    for (final p in _plans)
      if (p.workspaceId == workspaceId && (includeArchived || !p.archived)) p,
  ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  StudyPlan? byId(String id) {
    for (final p in _plans) {
      if (p.id == id) return p;
    }
    return null;
  }

  Future<File> file() async {
    final dir =
        root ??
        Directory('${(await getApplicationSupportDirectory()).path}/ai_plans');
    return File('${dir.path}/plans.json');
  }

  Future<T> _serialize<T>(Future<T> Function() action) {
    final tail = ephemeral ? _memoryTail : _diskTail;
    final task = (tail ?? Future<void>.value()).then((_) => action());
    final next = task.then<void>((_) {}, onError: (_) {});
    if (ephemeral) {
      _memoryTail = next;
    } else {
      _diskTail = next;
      next.then((_) {
        if (identical(_diskTail, next)) _diskTail = null;
      });
    }
    return task;
  }

  void _publish(List<StudyPlan> plans) {
    _plans
      ..clear()
      ..addAll(plans);
    _loaded = true;
    _loadFailed = false;
    if (!_closed) notifyListeners();
  }

  Future<List<StudyPlan>> _read() async {
    if (ephemeral) return [..._plans];
    final f = await file();
    if (!await f.exists()) return [];
    final data = jsonDecode(await f.readAsString());
    if (data is! Map ||
        data['plans'] is! List ||
        (data['v'] != null && data['v'] != 1)) {
      throw const FormatException('无法读取计划格式');
    }
    final ids = <String>{};
    final plans = <StudyPlan>[];
    for (final row in data['plans'] as List) {
      if (row is! Map<String, dynamic> ||
          row['tasks'] is! List ||
          (row['tasks'] as List).any((t) => t is! Map)) {
        throw const FormatException('计划记录损坏');
      }
      final plan = StudyPlan.fromJson(row);
      if (plan.id.isEmpty ||
          !ids.add(plan.id) ||
          plan.workspaceId.isEmpty ||
          plan.tasks.any((t) => t.id.isEmpty)) {
        throw const FormatException('无效的计划标识');
      }
      plans.add(plan);
    }
    return plans;
  }

  Future<void> load({bool force = false}) => _serialize(() async {
    if (_loaded && !force) return;
    try {
      _publish(await _read());
    } on Exception {
      _loaded = false;
      _loadFailed = true;
      if (!_closed) notifyListeners();
    }
  });

  /// 每次写入都在队列内读最新磁盘版本，失败时不发布任何暂存的修改。
  Future<void> _commit(
    List<StudyPlan> next, {
    bool Function()? canCommit,
  }) async {
    void check() {
      if (_closed || (canCommit != null && !canCommit())) {
        throw StateError('计划预览已失效');
      }
    }

    check();
    if (!ephemeral) {
      final f = await file();
      await f.parent.create(recursive: true);
      final payload = jsonEncode({
        'v': 1,
        'plans': [for (final p in next) p.toJson()],
      });
      final pending = File('${f.path}.tmp');
      try {
        await pending.writeAsString(payload, flush: true);
        check();
        pending.renameSync(f.path);
      } finally {
        if (pending.existsSync()) pending.deleteSync();
      }
    }
    _publish(next);
  }

  Future<StudyPlan> savePlan(StudyPlan plan, {bool Function()? canCommit}) =>
      _serialize(() async {
        if (canCommit != null && !canCommit()) throw StateError('计划预览已失效');
        final next = await _read();
        if (plan.origin != null &&
            next.any(
              (p) =>
                  p.workspaceId == plan.workspaceId &&
                  p.origin == plan.origin &&
                  (p.id != plan.id || canCommit != null),
            )) {
          throw const PlanAlreadySaved();
        }
        final idx = next.indexWhere((p) => p.id == plan.id);
        if (idx >= 0 && canCommit != null) throw const PlanAlreadySaved();
        if (idx >= 0) {
          next[idx] = plan;
        } else {
          next.add(plan);
        }
        await _commit(next, canCommit: canCommit);
        return plan;
      });

  /// 排队期间，另一页或另一存储实例可能已经改过同一份计划。
  Future<void> replaceConfirmed(
    StudyPlan previous,
    StudyPlan next, {
    required bool Function() canCommit,
  }) => _serialize(() async {
    final rows = await _read();
    final index = rows.indexWhere((p) => p.id == previous.id);
    if (index < 0 ||
        next.id != previous.id ||
        next.workspaceId != previous.workspaceId ||
        next.origin != previous.origin ||
        jsonEncode(rows[index].toJson()) != jsonEncode(previous.toJson()) ||
        !canCommit()) {
      throw StateError('计划已变化，请重新确认');
    }
    rows[index] = next;
    await _commit(rows, canCommit: canCommit);
  });

  Future<StudyPlan?> toggleTask(
    String planId,
    String taskId, {
    DateTime? now,
  }) => _serialize(() async {
    final next = await _read();
    final idx = next.indexWhere((p) => p.id == planId);
    if (idx < 0) return null;
    final plan = next[idx];
    final clock = now ?? DateTime.now();
    StudyTask? toggled;
    final nextTasks = [
      for (final t in plan.tasks)
        if (t.id == taskId)
          toggled = t.copyWith(
            completed: !t.completed,
            completedAt: !t.completed ? clock.millisecondsSinceEpoch : null,
            clearCompletedAt: t.completed,
          )
        else
          t,
    ];
    if (toggled == null) return plan;
    final updated = plan.copyWith(
      tasks: nextTasks,
      revisionSummary:
          '${toggled.completed ? '完成' : '取消完成'}任务「${toggled.title}」',
      now: clock,
    );
    next[idx] = updated;
    await _commit(next);
    return updated;
  });

  Future<StudyPlan?> rescheduleTask({
    required String planId,
    required String taskId,
    required String date,
    required String start,
    required String end,
    DateTime? now,
  }) => _serialize(() async {
    final next = await _read();
    final idx = next.indexWhere((p) => p.id == planId);
    if (idx < 0) return null;
    final plan = next[idx];
    StudyTask? moved;
    final nextTasks = [
      for (final t in plan.tasks)
        if (t.id == taskId)
          moved = t.copyWith(
            date: date,
            start: start,
            end: end,
            plannedMinutes: studySlotDuration(start, end),
          )
        else
          t,
    ];
    if (moved == null) return plan;
    if (!moved.hasValidSlot) throw const FormatException('无效的计划时段');
    final updated = plan.copyWith(
      tasks: nextTasks,
      revisionSummary: '改期任务「${moved.title}」至 $date $start–$end',
      now: now,
    );
    next[idx] = updated;
    await _commit(next);
    return updated;
  });

  Future<StudyPlan?> setArchived(
    String planId,
    bool archived, {
    DateTime? now,
  }) => _serialize(() async {
    final next = await _read();
    final idx = next.indexWhere((p) => p.id == planId);
    if (idx < 0) return null;
    final updated = next[idx].copyWith(
      archived: archived,
      revisionSummary: archived ? '归档计划' : '恢复计划',
      now: now,
    );
    next[idx] = updated;
    await _commit(next);
    return updated;
  });

  Future<void> deletePlan(String planId) => _serialize(() async {
    final next = await _read();
    next.removeWhere((p) => p.id == planId);
    await _commit(next);
  });
}
