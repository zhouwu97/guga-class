import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;

import '../../../ui.dart';
import '../generative_ui/renderer.dart' show gugaTextColor;
import '../glass.dart';
import 'quiz.dart';
import 'trace_graph.dart';
import 'trace_lesson.dart';

/// 对话里的推演只在本机步进。题面从下一步取，图、答案和解释只读已揭晓帧。
class TraceView extends StatefulWidget {
  const TraceView({super.key, required this.lesson, this.bottomInset = 0});
  final TraceLesson lesson;
  final double bottomInset;

  @override
  State<TraceView> createState() => _TraceViewState();
}

class _TraceViewState extends State<TraceView> {
  late var player = TracePlayer(widget.lesson);
  final _feedback = GlobalKey();

  @override
  void didUpdateWidget(TraceView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lesson != widget.lesson) {
      player = TracePlayer(widget.lesson);
    }
  }

  void move(VoidCallback update) {
    setState(update);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 短推演保留标题，长推演优先让本步解析和下一次操作露出输入栏。
      final box = context.findRenderObject();
      final position = Scrollable.maybeOf(context)?.position;
      if (position == null || box is! RenderBox || !box.hasSize) return;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) return;
      final top = viewport.getOffsetToReveal(box, 0).offset;
      final bottom =
          viewport.getOffsetToReveal(box, 1).offset + widget.bottomInset;
      final feedback = _feedback.currentContext?.findRenderObject();
      final limit = feedback == null
          ? top
          : viewport.getOffsetToReveal(feedback, 0).offset - 12;
      final offset = math
          .min(math.max(top, bottom), limit)
          .clamp(position.minScrollExtent, position.maxScrollExtent);
      if (MediaQuery.disableAnimationsOf(context)) {
        position.jumpTo(offset);
      } else {
        position.animateTo(
          offset,
          curve: Curves.easeOutCubic,
          duration: const Duration(milliseconds: 220),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final accent = gugaTextColor('blue', dark: ios.dark);
    final detail = TextStyle(fontSize: 14, height: 1.5, color: ios.secondary);
    final lesson = widget.lesson;
    final data = player.current;
    final shown = player.revealed;
    final next = player.next;
    final prediction = player.prediction;
    final advance = StudyButton(
      player.done
          ? '重新开始'
          : player.needsChoice
          ? '请先选择'
          : player.guess != null
          ? '揭晓答案'
          : '下一步',
      player.needsChoice
          ? null
          : () => move(player.done ? player.restart : player.advance),
      key: ValueKey(player.done ? 'trace-restart' : 'trace-next'),
      primary: true,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            lesson.title,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${player.step} / ${data.steps.length} 步',
                  style: detail,
                ),
              ),
              if (shown != null && !player.done)
                AiPressable(
                  key: const ValueKey('trace-restart'),
                  onTap: () => move(player.restart),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Text('重来', style: detail),
                  ),
                )
              else
                const SizedBox(height: 41),
            ],
          ),
          const SizedBox(height: 8),
          StudyMeter(player.step, data.steps.length, '推演进度'),
          if (lesson.cases.length > 1) ...[
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(lesson.parameter, style: detail),
                for (final (i, item) in lesson.cases.indexed)
                  _Option(
                    key: ValueKey('trace-case-$i'),
                    text: item.name,
                    selected: player.caseIndex == i,
                    onTap: () => move(() => player.selectCase(i)),
                    compact: true,
                  ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          if (lesson.kind == 'graph')
            TraceGraph(
              key: ObjectKey(data),
              data: data,
              values: player.values,
              active: shown?.active ?? const [],
              links: shown?.links ?? const [],
            )
          else
            _Cells(
              key: ObjectKey(data),
              data: data,
              cols: lesson.kind == 'array' ? player.values.length : data.cols,
              values: player.values,
              active: shown?.active ?? const [],
            ),
          if (shown != null) ...[
            const SizedBox(height: 16),
            Semantics(
              key: _feedback,
              liveRegion: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (shown.ask.isNotEmpty) ...[
                    Text(
                      player.correct == true
                          ? '猜对了 · ${shown.choices[prediction!]}'
                          : '${prediction == null ? '' : '你选了 ${shown.choices[prediction]}，'}'
                                '正确答案是 ${shown.answers.map((i) => shown.choices[i]).join(' 或 ')}',
                      style: TextStyle(
                        color: player.correct == true
                            ? gugaTextColor('green', dark: ios.dark)
                            : accent,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 5),
                  ],
                  Text(
                    shown.why,
                    style: const TextStyle(fontSize: 16, height: 1.55),
                  ),
                ],
              ),
            ),
          ],
          if (next != null && next.ask.isNotEmpty) ...[
            if (shown != null)
              Divider(height: 32, thickness: .6, color: ios.separator)
            else
              const SizedBox(height: 22),
            Text(
              next.ask,
              style: const TextStyle(
                fontSize: 17,
                height: 1.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (i, choice) in next.choices.indexed)
                  _Option(
                    key: ValueKey('trace-guess-$i'),
                    text: choice,
                    selected: player.guess == i,
                    onTap: () => setState(() => player.predict(i)),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 20),
          if (shown == null)
            advance
          else
            StudyActions(
              StudyButton(
                '上一步',
                () => move(player.back),
                key: const ValueKey('trace-back'),
                muted: true,
              ),
              advance,
            ),
        ],
      ),
    );
  }
}

class _Option extends StatelessWidget {
  const _Option({
    super.key,
    required this.text,
    required this.selected,
    required this.onTap,
    this.compact = false,
  });
  final String text;
  final bool selected, compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    final color = compact ? ink : gugaTextColor('blue', dark: ios.dark);
    return Semantics(
      selected: selected,
      button: true,
      child: AiPressable(
        scale: .97,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minWidth: 54, minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: selected ? color.withValues(alpha: .09) : null,
            borderRadius: BorderRadius.circular(compact ? 22 : 14),
            border: Border.all(color: selected ? color : ios.separator),
          ),
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15,
              height: 1.45,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? color : ink,
            ),
          ),
        ),
      ),
    );
  }
}

/// 窄屏保持行列关系。用实际文字宽度决定列宽，长内容折行，整表可横移。
class _Cells extends StatefulWidget {
  const _Cells({
    super.key,
    required this.data,
    required this.cols,
    required this.values,
    required this.active,
  });
  final TraceCase data;
  final int cols;
  final List<String> values;
  final List<int> active;

  @override
  State<_Cells> createState() => _CellsState();
}

class _CellsState extends State<_Cells> {
  final focus = GlobalKey();

  @override
  void didUpdateWidget(_Cells oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active == oldWidget.active) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final cell = focus.currentContext;
      if (cell == null) return;
      final box = cell.findRenderObject();
      if (box == null) return;
      // 只横移到本步高亮列，纵向留给整条推演定位。
      Scrollable.of(cell, axis: Axis.horizontal).position.ensureVisible(
        box,
        alignment: .5,
        duration: MediaQuery.disableAnimationsOf(cell)
            ? Duration.zero
            : const Duration(milliseconds: 180),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data, values = widget.values, active = widget.active;
    final ios = IosColors.of(context);
    if (values.isEmpty) {
      return Text(
        '空序列',
        textAlign: TextAlign.center,
        style: TextStyle(color: ios.secondary),
      );
    }
    final cols = widget.cols;
    final ink = Theme.of(context).colorScheme.onSurface;
    final accent = gugaTextColor('blue', dark: ios.dark);
    const style = TextStyle(
      fontSize: 17,
      height: 1.35,
      fontWeight: FontWeight.w600,
    );
    final scale = MediaQuery.textScalerOf(context);
    final width = [...values, ...data.labels]
        .map(
          (s) => TextPainter.computeWidth(
            text: TextSpan(
              text: s,
              style: DefaultTextStyle.of(context).style.merge(style),
            ),
            textDirection: Directionality.of(context),
            textScaler: scale,
          ),
        )
        .reduce(math.max);
    final colWidth = (width + 18).clamp(46.0, 148.0);
    Widget cell(int i) {
      final marked = active.contains(i);
      final label = data.labelAt(i);
      return Semantics(
        key: (active.lastOrNull ?? 0) == i ? focus : null,
        selected: marked,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 14),
          child: Column(
            children: [
              if (label.isNotEmpty) ...[
                Text(
                  label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: marked ? accent : ios.secondary,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 5),
              ],
              Text(
                values[i],
                textAlign: TextAlign.center,
                style: style.copyWith(color: marked ? accent : ink),
              ),
            ],
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final tableWidth = math.max(constraints.maxWidth, colWidth * cols);
        final grid = SingleChildScrollView(
          primary: false,
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: tableWidth,
            child: Table(
              defaultVerticalAlignment:
                  TableCellVerticalAlignment.intrinsicHeight,
              children: [
                for (var start = 0; start < values.length; start += cols)
                  TableRow(
                    children: [
                      for (var i = start; i < start + cols; i++)
                        Container(
                          margin: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            color: active.contains(i)
                                ? accent.withValues(alpha: .12)
                                : ink.withValues(alpha: .055),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          alignment: Alignment.center,
                          child: cell(i),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        );
        if (tableWidth <= constraints.maxWidth) return grid;
        return Column(
          children: [
            grid,
            const SizedBox(height: 6),
            Text(
              '左右滑动查看更多',
              style: TextStyle(fontSize: 12, color: ios.secondary),
            ),
          ],
        );
      },
    );
  }
}
