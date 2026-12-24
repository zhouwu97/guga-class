import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../../glass_dock.dart';
import '../../../ios.dart';
import '../../workspaces/workspace.dart';
import 'study_plan_model.dart';
import 'study_plan_store.dart';

/// 独立复习计划与任务管理页（数据来自 StudyPlanStore，冲突实时对照 LocalTerm 计算）。
class StudyPlansPage extends StatefulWidget {
  const StudyPlansPage({
    super.key,
    required this.store,
    required this.term,
    this.onAskReplan,
  });

  final StudyPlanStore store;
  final LocalTerm term;
  final ValueChanged<StudyPlan>? onAskReplan;

  @override
  State<StudyPlansPage> createState() => _StudyPlansPageState();
}

class _StudyPlansPageState extends State<StudyPlansPage> {
  bool _showArchived = false;

  @override
  void initState() {
    super.initState();
    widget.store.load();
  }

  Future<void> _renamePlan(StudyPlan plan) async {
    final next = await showIosInput(
      context,
      title: '编辑计划标题',
      value: plan.title,
      placeholder: '复习计划名称',
    );
    if (next == null || next.trim().isEmpty || !mounted) return;
    await widget.store.savePlan(
      plan.copyWith(
        title: next.trim(),
        revisionSummary: '重命名为「${next.trim()}」',
      ),
    );
    if (mounted) showDockToast(context, '已更新计划标题');
  }

  Future<void> _deletePlan(StudyPlan plan) async {
    final ok = await showIosDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text('删除「${plan.title}」？'),
        content: const Text('删除后该计划及任务进度将从本机移除。'),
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
    if (ok == true) {
      await widget.store.deletePlan(plan.id);
      if (mounted) showDockToast(context, '已删除计划');
    }
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final bottom = MediaQuery.paddingOf(context).bottom;

    return Scaffold(
      backgroundColor: ios.page,
      appBar: const IosSettingsBar('复习计划', actions: []),
      body: ListenableBuilder(
        listenable: widget.store,
        builder: (context, _) {
          final plans = widget.store.plansFor(
            widget.term.id,
            includeArchived: _showArchived,
          );
          return ListView(
            padding: EdgeInsets.only(bottom: bottom + 32),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                child: CupertinoSlidingSegmentedControl<bool>(
                  groupValue: _showArchived,
                  children: const {
                    false: Padding(
                      padding: EdgeInsets.symmetric(horizontal: 14),
                      child: Text('进行中'),
                    ),
                    true: Padding(
                      padding: EdgeInsets.symmetric(horizontal: 14),
                      child: Text('包含已归档'),
                    ),
                  },
                  onValueChanged: (v) {
                    if (v != null) setState(() => _showArchived = v);
                  },
                ),
              ),
              if (plans.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 28,
                    vertical: 56,
                  ),
                  child: Column(
                    children: [
                      Text(
                        widget.store.loadFailed ? '暂时无法读取复习计划' : '还没有保存的复习计划',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                          color: ios.secondary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        widget.store.loadFailed
                            ? '原文件已保留，请检查设备存储后再试。'
                            : '让咕嘎 AI 生成复习计划或交互规划器后，点「保存计划」即可在这里管理进度与冲突',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 13, color: ios.secondary),
                      ),
                    ],
                  ),
                )
              else
                for (final plan in plans)
                  _PlanCard(
                    plan: plan,
                    conflicts: detectStudyPlanConflicts(plan, widget.term),
                    onToggleTask: (taskId) =>
                        widget.store.toggleTask(plan.id, taskId),
                    onRename: () => _renamePlan(plan),
                    onArchive: () =>
                        widget.store.setArchived(plan.id, !plan.archived),
                    onDelete: () => _deletePlan(plan),
                    onReplan: widget.onAskReplan == null
                        ? null
                        : () {
                            Navigator.pop(context);
                            widget.onAskReplan!(plan);
                          },
                  ),
            ],
          );
        },
      ),
    );
  }
}

class _PlanCard extends StatelessWidget {
  const _PlanCard({
    required this.plan,
    required this.conflicts,
    required this.onToggleTask,
    required this.onRename,
    required this.onArchive,
    required this.onDelete,
    this.onReplan,
  });

  final StudyPlan plan;
  final List<StudyPlanConflict> conflicts;
  final ValueChanged<String> onToggleTask;
  final VoidCallback onRename;
  final VoidCallback onArchive;
  final VoidCallback onDelete;
  final VoidCallback? onReplan;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final conflictTaskIds = {for (final c in conflicts) c.taskId};

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: dark ? ios.cell : Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: ios.separator, width: .6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      plan.title,
                      style: const TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '${plan.startDate} 至 ${plan.endDate} · ${plan.completedCount}/${plan.tasks.length} 已完成${plan.archived ? ' · 已归档' : ''}',
                      style: TextStyle(fontSize: 12.5, color: ios.secondary),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '更多操作',
                onPressed: () async {
                  final choice = await showIosActions(
                    context,
                    title: plan.title,
                    actions: [
                      '重命名',
                      if (onReplan != null) '让 AI 重新安排',
                      plan.archived ? '取消归档' : '归档计划',
                      '删除计划',
                    ],
                    destructive: const {'删除计划'},
                  );
                  switch (choice) {
                    case '重命名':
                      onRename();
                    case '让 AI 重新安排':
                      onReplan?.call();
                    case '归档计划':
                    case '取消归档':
                      onArchive();
                    case '删除计划':
                      onDelete();
                  }
                },
                icon: Icon(Icons.more_horiz_rounded, color: ios.secondary),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: plan.completionRatio,
              minHeight: 6,
              backgroundColor: ios.fill,
              color: accent,
            ),
          ),
          if (conflicts.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xffff9500).withValues(alpha: .12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '检测到 ${conflicts.length} 处冲突：${conflicts.first.description}',
                style: const TextStyle(
                  fontSize: 12.5,
                  color: Color(0xffc96f00),
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          for (final (i, task) in plan.tasks.indexed) ...[
            if (i > 0) Divider(height: .5, thickness: .5, color: ios.separator),
            IosPressable(
              onTap: () => onToggleTask(task.id),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 9),
                child: Row(
                  children: [
                    Icon(
                      task.completed
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      size: 21,
                      color: task.completed ? accent : ios.secondary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${task.subject} · ${task.title}',
                            style: TextStyle(
                              fontSize: 14.5,
                              decoration: task.completed
                                  ? TextDecoration.lineThrough
                                  : null,
                              color: task.completed ? ios.secondary : null,
                            ),
                          ),
                          Text(
                            [
                              if (task.date != null) task.date!,
                              if (task.start != null && task.end != null)
                                '${task.start}–${task.end}',
                              '${task.plannedMinutes} 分钟',
                              if (conflictTaskIds.contains(task.id)) '有冲突',
                            ].join(' · '),
                            style: TextStyle(
                              fontSize: 12,
                              color: conflictTaskIds.contains(task.id)
                                  ? const Color(0xffc96f00)
                                  : ios.secondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
