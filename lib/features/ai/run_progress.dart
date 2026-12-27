import 'package:flutter/material.dart';

import '../../ios.dart';
import 'agent_run.dart';
import 'glass.dart';
import 'process_step.dart';
import 'search_view.dart';

const _warning = Color(0xffe08a00);
const _failure = Color(0xffe5484d);

class _Palette {
  _Palette(BuildContext context) : ios = IosColors.of(context);
  final IosColors ios;
  Color get ink => ios.dark ? const Color(0xfff2f2f4) : const Color(0xff1c1c1e);
  Color get sub => ios.dark ? const Color(0xff8e8e93) : const Color(0xff8a8a8e);
  Color get accent =>
      ios.dark ? const Color(0xff5d9bff) : const Color(0xff2f7cf6);
  Color get well => ios.dark ? ios.cell : const Color(0xfff4f4f6);
}

/// 流式与回放共用布局。显式开合优先于正文到达时的自动收起。
class RunProgress extends StatefulWidget {
  const RunProgress(
    this.progress, {
    super.key,
    this.open,
    this.onChanged,
    this.details,
    this.notice,
    this.interrupted = false,
  });
  final bool? open;
  final ValueChanged<bool>? onChanged;
  final AgentRunView progress;
  final WidgetBuilder? details;
  final String? notice;
  final bool interrupted;

  @override
  State<RunProgress> createState() => _RunProgressState();
}

class _RunProgressState extends State<RunProgress> {
  late bool? _open = widget.open;
  final _unfolded = <int>{};
  final _hiddenWindows = <int>{};

  @override
  Widget build(BuildContext context) {
    final v = widget.progress;
    final p = _Palette(context);
    final still = MediaQuery.disableAnimationsOf(context);
    final live = widget.details == null;
    final steps = v.processSteps;
    final expandable = steps.isNotEmpty || (!live && v.tasks.isNotEmpty);
    final waiting =
        v.awaitingApproval || steps.any((s) => s.status == StepStatus.waiting);
    final expanded =
        expandable && (_open ?? (waiting || (live && v.body.isEmpty)));
    final failures = steps.where((s) => s.status == StepStatus.failed).length;
    final verbs = {
      for (final s in steps)
        if (!s.thought) s.verb,
    };
    final thought = steps.any((s) => s.thought);
    final tools = steps.where((s) => !s.thought).length;
    final asking =
        live &&
        steps.any(
          (s) => s.name == 'ask_user' && s.status == StepStatus.running,
        );
    final active =
        live &&
        !asking &&
        (v.figurePending || steps.isEmpty || (v.body.isEmpty && expanded));
    final countSteps =
        !active &&
        !waiting &&
        !asking &&
        (verbs.length > 3 || tools > verbs.length);
    final label = asking
        ? '等你回答'
        : waiting
        ? '等待你确认 · ${v.seconds} 秒'
        : active
        ? '${v.thinking && !v.figurePending ? "正在思考" : v.stage} · ${v.seconds} 秒'
        : [
            ?widget.notice,
            if (thought) '思考 ${(v.thinkingMs / 1000).round()} 秒',
            if (verbs.isNotEmpty) verbs.take(3).join('、'),
            if (steps.isEmpty && v.tasks.isNotEmpty) '任务清单',
          ].join(' · ');
    final total = countSteps ? ' 等 ${steps.length} 步' : '';
    // 用户没让做就直说，不标成红色的失败。
    final acted = steps.where((s) => !s.thought).lastOrNull;
    final skipped =
        failures == 0 &&
        acted?.status == StepStatus.skipped &&
        acted!.reason.isNotEmpty;
    final suffix = waiting || asking
        ? ''
        : failures > 0
        ? ' · $failures 步失败'
        : skipped
        ? ' · ${acted.reason}'
        : '';
    final color = waiting ? _warning : p.sub;
    final header = _button(
      key: ValueKey(live ? 'agent-progress' : 'saved-progress'),
      label: '$label$total$suffix',
      expanded: expanded,
      tap: !expandable
          ? null
          : () {
              setState(() => _open = !expanded);
              widget.onChanged?.call(!expanded);
            },
      child: Row(
        children: [
          if (waiting || !live)
            SizedBox.square(
              dimension: 20,
              child: Icon(
                waiting || widget.notice != null || widget.interrupted
                    ? Icons.error_outline
                    : Icons.check_circle_outline_rounded,
                size: 16,
                color: color,
              ),
            )
          else
            _star(p.accent),
          const SizedBox(width: 6),
          Flexible(
            child: active && !still && !waiting
                ? AiShimmerLabel(label, size: 14, color: p.sub)
                : Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: color,
                    ),
                  ),
          ),
          if (total.isNotEmpty)
            Text(
              total,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: p.sub,
              ),
            ),
          if (suffix.isNotEmpty)
            Text(
              suffix,
              style: TextStyle(
                fontSize: 13,
                color: failures > 0 ? _failure : p.sub,
              ),
            ),
          if (expandable)
            Icon(
              expanded
                  ? Icons.keyboard_arrow_up_rounded
                  : Icons.keyboard_arrow_down_rounded,
              size: 17,
              color: color,
            ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (live) header else Tooltip(message: '查看过程', child: header),
        if (v.tasks.isNotEmpty && (live || expanded))
          _TaskList(
            v.tasks,
            unfinished: live
                ? null
                : widget.interrupted
                ? '停止时未完成'
                : '未标记完成',
          ),
        if (expanded) ...[
          const SizedBox(height: 2),
          for (final (i, step) in steps.indexed) _row(i, step, v),
          if (widget.details case final details?)
            Padding(
              padding: const EdgeInsets.only(left: 30),
              child: _button(
                label: _footer(v),
                tap: () => showProcessDetails(
                  context,
                  v.toolSteps,
                  v.sources,
                  details,
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _footer(v),
                    style: TextStyle(fontSize: 12, color: p.sub),
                  ),
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _row(int index, ProcessStep step, AgentRunView view) {
    final toggled = step.thought && step.status == StepStatus.running
        ? _hiddenWindows
        : _unfolded;
    return _StepRow(
      step: step,
      reasoning: view.reasoning,
      sources: view.sources,
      open: toggled.contains(index),
      toggle: () => setState(() {
        if (!toggled.remove(index)) toggled.add(index);
      }),
    );
  }

  String _footer(AgentRunView view) => [
    if (view.metrics['elapsedMs'] case final int ms)
      '${(ms / 1000).toStringAsFixed(1)} 秒',
    if (view.metrics['modelRequests'] case final int n) '模型请求 $n 次',
    '详细信息 ›',
  ].join(' · ');
}

Widget _button({
  Key? key,
  required String label,
  bool? expanded,
  required VoidCallback? tap,
  required Widget child,
}) => Semantics(
  key: key,
  container: true,
  button: tap != null,
  expanded: tap == null ? null : expanded,
  label: label,
  onTap: tap,
  excludeSemantics: true,
  child: IosPressable(
    onTap: tap,
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 34),
      child: child,
    ),
  ),
);

/// 只在实时回复中显示进行中。回放沿用原清单，不替模型判定任务已完成。
class _TaskList extends StatelessWidget {
  const _TaskList(this.tasks, {required this.unfinished});
  final List<TaskStep> tasks;
  final String? unfinished;

  String _status(TaskStatus status) => switch (status) {
    TaskStatus.todo => '未开始',
    TaskStatus.doing => unfinished ?? '进行中',
    TaskStatus.done => '已完成',
    TaskStatus.skipped => '已跳过',
  };

  @override
  Widget build(BuildContext context) {
    final p = _Palette(context);
    final still = MediaQuery.disableAnimationsOf(context);
    return Container(
      margin: const EdgeInsets.only(top: 4, bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 9, 14, 9),
      decoration: BoxDecoration(
        color: p.well,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final task in tasks)
            Semantics(
              label: '${task.title}，${_status(task.status)}',
              excludeSemantics: true,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox.square(
                      dimension: 20,
                      child: switch (task.status) {
                        TaskStatus.done => Icon(
                          Icons.check_circle_rounded,
                          size: 18,
                          color: p.accent,
                        ),
                        TaskStatus.doing when unfinished == null => Padding(
                          padding: const EdgeInsets.all(3),
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: p.accent,
                            backgroundColor: p.ios.fill,
                            value: still ? .3 : null,
                          ),
                        ),
                        TaskStatus.skipped => Icon(
                          Icons.remove_circle_outline_rounded,
                          size: 18,
                          color: p.sub,
                        ),
                        TaskStatus.todo || TaskStatus.doing => Icon(
                          Icons.radio_button_unchecked_rounded,
                          size: 18,
                          color: p.sub,
                        ),
                      },
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        task.status == TaskStatus.doing && unfinished != null
                            ? '${task.title} · $unfinished'
                            : task.title,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.4,
                          fontWeight: task.status == TaskStatus.doing
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: task.status == TaskStatus.doing
                              ? p.ink
                              : p.sub,
                          decoration: task.status == TaskStatus.skipped
                              ? TextDecoration.lineThrough
                              : null,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({
    required this.step,
    required this.reasoning,
    required this.sources,
    required this.open,
    required this.toggle,
  });
  final ProcessStep step;
  final String reasoning;
  final List sources;
  final bool open;
  final VoidCallback toggle;

  @override
  Widget build(BuildContext context) {
    final p = _Palette(context);
    final running = step.status == StepStatus.running;
    final liveThought = step.thought && running;
    final thought = step.thought ? step.thoughtText(reasoning) : '';
    final summary = step.thought
        ? (running ? '' : thought.split('\n').first)
        : step.summary;
    final verb = liveThought ? '思考中' : step.verb;
    final status = switch (step.status) {
      StepStatus.running => '进行中',
      StepStatus.waiting => '等待确认',
      StepStatus.failed => '失败',
      StepStatus.skipped => '没有做',
      StepStatus.done => '已完成',
    };
    final count =
        const {StepStatus.failed, StepStatus.skipped}.contains(step.status)
        ? step.reason
        : step.count;
    // 改课表没改成的原因是一整句，放不进行尾，另起一行。
    final note = step.writes && step.status == StepStatus.failed ? count : '';
    final label = [
      verb,
      if (summary.isNotEmpty) summary,
      status,
      if (count.isNotEmpty) count,
    ].join('，');
    final show = liveThought ? !open : open;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _button(
          label: label,
          expanded: show,
          tap: toggle,
          child: Row(
            children: [
              Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: p.ios.fill,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: step.thought
                    ? _star(p.accent)
                    : Icon(_icon(step.verb), size: 15, color: p.sub),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: verb,
                        style: TextStyle(
                          fontWeight: FontWeight.w500,
                          color: p.ink,
                        ),
                      ),
                      if (summary.isNotEmpty)
                        TextSpan(
                          text: ' · $summary',
                          style: TextStyle(color: p.sub),
                        ),
                    ],
                  ),
                  style: const TextStyle(fontSize: 14),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              if (count.isNotEmpty && note.isEmpty) ...[
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth:
                        MediaQuery.sizeOf(context).width *
                        (step.name == 'search_context' ? .45 : .28),
                  ),
                  child: Text(
                    count,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: p.sub),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              switch (step.status) {
                StepStatus.running => SizedBox.square(
                  dimension: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: p.accent,
                    backgroundColor: p.ios.fill,
                    value: MediaQuery.disableAnimationsOf(context) ? .3 : null,
                  ),
                ),
                StepStatus.waiting => Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: _warning.withValues(alpha: .12),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: const Text(
                    '等待确认',
                    style: TextStyle(
                      color: _warning,
                      fontSize: 12,
                      height: 1.33,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                StepStatus.failed => const Icon(
                  Icons.close_rounded,
                  color: _failure,
                  size: 15,
                ),
                StepStatus.skipped => Icon(
                  Icons.remove_rounded,
                  color: p.sub,
                  size: 15,
                ),
                StepStatus.done => Icon(
                  show
                      ? Icons.keyboard_arrow_up_rounded
                      : step.thought
                      ? Icons.keyboard_arrow_down_rounded
                      : Icons.check_rounded,
                  color: p.sub,
                  size: 15,
                ),
              },
            ],
          ),
        ),
        if (note.isNotEmpty && !show)
          Padding(
            padding: const EdgeInsets.fromLTRB(30, 0, 0, 6),
            child: ExcludeSemantics(
              child: Text(
                note,
                style: TextStyle(fontSize: 13, height: 1.45, color: p.sub),
              ),
            ),
          ),
        if (show)
          if (liveThought)
            _ThoughtWindow(thought)
          else
            Container(
              margin: const EdgeInsets.fromLTRB(30, 2, 0, 4),
              padding: EdgeInsets.symmetric(
                horizontal: 12,
                vertical: step.refs.isNotEmpty && step.verb == '搜索' ? 4 : 8,
              ),
              decoration: BoxDecoration(
                color: p.well,
                borderRadius: BorderRadius.circular(10),
              ),
              child: step.refs.isNotEmpty && step.verb == '搜索'
                  ? SourceDisclosure(sources, step.refs.toSet(), inline: true)
                  : SelectableText(
                      step.thought
                          ? thought
                          : [
                              if (summary.isNotEmpty)
                                summary
                              else if (step.name == 'read_context')
                                step.verb
                              else
                                step.name,
                              if (count.isNotEmpty) count else status,
                            ].join(' · '),
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.55,
                        color: p.ink,
                      ),
                    ),
            ),
      ],
    );
  }
}

/// 固定三行，超出时依靠底部对齐裁掉较早的文字，无需驱动滚动控制器。
class _ThoughtWindow extends StatelessWidget {
  const _ThoughtWindow(this.text);
  final String text;
  @override
  Widget build(BuildContext context) {
    final p = _Palette(context);
    final height = MediaQuery.textScalerOf(context).scale(13) * 21 / 13 * 3;
    const style = TextStyle(fontSize: 13, height: 21 / 13);
    final tail = text.length <= 768 ? text : text.substring(text.length - 768);
    return Container(
      margin: const EdgeInsets.fromLTRB(9, 0, 0, 6),
      padding: const EdgeInsets.fromLTRB(19, 2, 0, 2),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(width: 2, color: p.ios.separator)),
      ),
      child: SizedBox(
        height: height,
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x8cffffff), Colors.white],
            stops: [.30, .36],
          ).createShader,
          child: ClipRect(
            child: OverflowBox(
              maxHeight: double.infinity,
              alignment: Alignment.bottomLeft,
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: height),
                child: Text(
                  tail,
                  style: style.copyWith(color: p.sub),
                  strutStyle: StrutStyle.fromTextStyle(
                    style,
                    forceStrutHeight: true,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

IconData _icon(String verb) => switch (verb) {
  '查课表' || '查考试' => Icons.calendar_today_outlined,
  '找空闲' || '查冲突' => Icons.schedule_rounded,
  '改课表' => Icons.edit_calendar_outlined,
  '排计划' || '查计划' => Icons.checklist_rounded,
  '查对话' => Icons.chat_bubble_outline_rounded,
  '记住' || '忘记' || '查记忆' => Icons.bookmark_border_rounded,
  '读文件' || '读取' || '申请资料' => Icons.description_outlined,
  '搜索' || '查找远程工具' => Icons.search_rounded,
  '读网页' => Icons.language,
  '计算' => Icons.functions_rounded,
  '图解' || '统计' => Icons.bar_chart_rounded,
  '载入技能' => Icons.menu_book_outlined,
  _ => Icons.build_outlined,
};

Widget _star(Color color) =>
    CustomPaint(size: const Size.square(20), painter: _Star(color));

class _Star extends CustomPainter {
  const _Star(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      Path()
        ..moveTo(10, 3.4)
        ..quadraticBezierTo(10.9, 9.1, 16.6, 10)
        ..quadraticBezierTo(10.9, 10.9, 10, 16.6)
        ..quadraticBezierTo(9.1, 10.9, 3.4, 10)
        ..quadraticBezierTo(9.1, 9.1, 10, 3.4)
        ..close(),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_Star oldDelegate) => oldDelegate.color != color;
}

/// 当前回答可以继续。后面接上新一轮时只保留当时的清单。
class LimitProgress extends StatelessWidget {
  const LimitProgress({
    super.key,
    required this.tasks,
    required this.onContinue,
    this.running = false,
    this.history = false,
    this.changed = false,
  });
  final List<TaskStep> tasks;
  final VoidCallback? onContinue;
  final bool running, history, changed;

  @override
  Widget build(BuildContext context) {
    if (history && tasks.isEmpty) return const SizedBox.shrink();
    final p = _Palette(context);
    final done = tasks.where((s) => s.status == TaskStatus.done).length;
    final color = p.ios.dark ? Colors.white : Colors.black;
    return Container(
      margin: const EdgeInsets.only(top: 4, bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: p.ios.cell,
        border: Border.all(color: p.ios.separator, width: .5),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!history)
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 32),
              child: Row(
                children: [
                  AiIcon(
                    running ? AiIcons.taskList : AiIcons.pauseCircle,
                    size: 16,
                    color: p.ink,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      running ? '继续中' : '先做到这里',
                      style: TextStyle(
                        color: p.ink,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (tasks.isNotEmpty)
                    Flexible(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Text(
                          '已完成 $done / ${tasks.length}',
                          style: TextStyle(
                            color: p.ios.secondary,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          for (final (i, task) in tasks.indexed)
            Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(vertical: 9),
              decoration: BoxDecoration(
                border: i == 0
                    ? null
                    : Border(
                        top: BorderSide(color: p.ios.separator, width: .5),
                      ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 21,
                    height: 21,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: task.status == TaskStatus.done ? p.accent : null,
                      border: Border.all(
                        color: task.status == TaskStatus.done
                            ? p.accent
                            : p.ios.chevron,
                        width: 1.6,
                      ),
                    ),
                    child: task.status == TaskStatus.done
                        ? const Center(
                            child: AiIcon(
                              AiIcons.tick,
                              size: 12,
                              width: 3,
                              color: Colors.white,
                            ),
                          )
                        : null,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      task.title,
                      style: TextStyle(
                        fontSize: 14.5,
                        height: 1.45,
                        decoration: task.status == TaskStatus.skipped
                            ? TextDecoration.lineThrough
                            : null,
                        color: p.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (!history && !running) ...[
            const SizedBox(height: 10),
            AiPressable(
              onTap: onContinue,
              scale: .98,
              child: Container(
                alignment: Alignment.center,
                constraints: const BoxConstraints(minHeight: 44),
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '继续',
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: p.ios.dark ? Colors.black : Colors.white,
                  ),
                ),
              ),
            ),
            if (changed || tasks.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  [
                    if (changed) '课表在这之后改过，继续时会重新核对。',
                    if (tasks.isNotEmpty) '继续会再发送请求，按你的接口计费。',
                  ].join(),
                  style: TextStyle(
                    color: p.ios.secondary,
                    fontSize: 12.5,
                    height: 1.5,
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
