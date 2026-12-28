import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;

import '../../../ui.dart';
import '../generative_ui/renderer.dart' show gugaTextColor;
import '../glass.dart';
import 'course.dart';

/// 窄屏或大字模式下整行放置操作，避免胶囊里的标签换行。
class StudyActions extends StatelessWidget {
  const StudyActions(this.first, this.second, {super.key});
  final StudyButton first, second;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final n = first.label.length > second.label.length
          ? first.label.length
          : second.label.length;
      final width = MediaQuery.textScalerOf(context).scale(15) * n + 38;
      if (constraints.maxWidth < width * 2 + 10) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [first, const SizedBox(height: 10), second],
        );
      }
      return Row(
        children: [
          Expanded(child: first),
          const SizedBox(width: 10),
          Expanded(child: second),
        ],
      );
    },
  );
}

class StudyButton extends StatelessWidget {
  const StudyButton(
    this.label,
    this.action, {
    super.key,
    this.primary = false,
    this.muted = false,
  });
  final String label;
  final VoidCallback action;
  final bool primary, muted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AiPressable(
      onTap: action,
      scale: .97,
      child: Container(
        constraints: BoxConstraints(minHeight: primary || muted ? 48 : 44),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: primary
              ? scheme.onSurface
              : muted
              ? scheme.onSurface.withValues(alpha: .075)
              : null,
          borderRadius: BorderRadius.circular(26),
          border: primary || muted
              ? null
              : Border.all(color: IosColors.of(context).separator),
        ),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15,
              height: 1.4,
              fontWeight: FontWeight.w600,
              color: primary
                  ? (IosColors.of(context).dark ? Colors.black : Colors.white)
                  : scheme.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}

class StudyMeter extends StatelessWidget {
  const StudyMeter(this.count, this.total, this.label, {super.key});
  final int count, total;
  final String label;
  @override
  Widget build(BuildContext context) => LinearProgressIndicator(
    value: count / total,
    semanticsLabel: label,
    color: Theme.of(context).colorScheme.onSurface,
    backgroundColor: IosColors.of(context).fill,
    borderRadius: BorderRadius.circular(3),
    minHeight: 4,
  );
}

enum _Mode { first, retry, mistakes, review, result }

class StudyQuiz extends StatefulWidget {
  StudyQuiz({
    required this.book,
    required this.index,
    required this.next,
    required this.nextLabel,
    this.draft,
    this.bottomInset = 0,
  }) : super(key: ValueKey((book, index)));
  final StudyBook book;
  final int index;
  final double bottomInset;
  final VoidCallback next;
  final String nextLabel;
  final ValueChanged<String>? draft;

  @override
  State<StudyQuiz> createState() => _StudyQuizState();
}

class _StudyQuizState extends State<StudyQuiz> {
  LessonProgress get chapter => widget.book.chapters[widget.index];
  List<StudyQuestion> get questions => chapter.lesson.questions;
  late _Mode mode;
  late int position;
  final feedback = GlobalKey();
  final attempts = <int, int>{};
  String? lastResult;

  bool get review => mode == _Mode.review;
  Map<int, int> get answers =>
      mode == _Mode.first || review ? chapter.picks : attempts;
  List<int> get order => mode == _Mode.mistakes
      ? chapter.mistakes
      : List.generate(questions.length, (i) => i);
  int get current => order[position];
  int get correct =>
      answers.entries.where((e) => questions[e.key].correct == e.value).length;

  @override
  void initState() {
    super.initState();
    mode = chapter.finished ? _Mode.result : _Mode.first;
    position = chapter.finished
        ? 0
        : order.firstWhere((i) => !chapter.picks.containsKey(i));
  }

  // 离开对话去清单答题后，内联视图也应直接显示成绩。
  @override
  void didUpdateWidget(StudyQuiz oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (mode == _Mode.first &&
        chapter.finished &&
        ModalRoute.of(context)?.isCurrent == false) {
      mode = _Mode.result;
    }
  }

  bool expanded = true;
  void show(_Mode target, [int at = 0]) {
    setState(() {
      if (mode != target) attempts.clear();
      mode = target;
      position = at;
      expanded = true;
    });
    reveal();
  }

  // 短题留住题干，长题优先露出判定。对话底栏会覆盖一部分滚动视口。
  void reveal({bool afterChoice = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final scroll = Scrollable.maybeOf(context)?.position;
      final box = context.findRenderObject();
      if (scroll == null || box is! RenderBox || !box.hasSize) return;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) return;
      final start = viewport.getOffsetToReveal(box, 0).offset - 12;
      var dest = start;
      if (afterChoice) {
        final panel = feedback.currentContext?.findRenderObject();
        if (panel == null) return;
        final end =
            viewport.getOffsetToReveal(box, 1).offset + widget.bottomInset + 12;
        if (end <= scroll.pixels) return;
        final top = viewport.getOffsetToReveal(panel, 0).offset - 12;
        dest = end.clamp(start, top);
      } else if (start >= scroll.pixels &&
          start < scroll.pixels + scroll.viewportDimension * .3) {
        return;
      }
      final offset = dest.clamp(scroll.minScrollExtent, scroll.maxScrollExtent);
      if (MediaQuery.disableAnimationsOf(context)) {
        scroll.jumpTo(offset);
      } else {
        scroll.animateTo(
          offset,
          duration: const Duration(milliseconds: 230),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void choose(int choice) {
    if (answers.containsKey(current)) return;
    if (mode == _Mode.first) {
      widget.book.choose(widget.index, current, choice);
    } else {
      attempts[current] = choice;
      if (attempts.length == order.length) {
        lastResult =
            '本次${mode == _Mode.mistakes ? "回练" : "重测"}答对 $correct / ${order.length} 题';
      }
    }
    setState(() {});
    reveal(afterChoice: true);
  }

  void next() {
    if (review) {
      show(mode, position + 1);
    } else if (answers.length == order.length) {
      show(_Mode.result);
    } else {
      final indices = order;
      var i = position;
      do {
        i = (i + 1) % indices.length;
      } while (answers.containsKey(indices[i]));
      show(mode, i);
    }
  }

  Future<void> selectQuestion() async {
    final labels = [
      for (final i in order)
        '第 ${i + 1} 题 · ${!answers.containsKey(i)
            ? "待作答"
            : answers[i] == questions[i].correct
            ? "答对"
            : "答错"}',
    ];
    final name = await showIosActions(
      context,
      title: '选择题目',
      actions: labels,
      selected: labels[position],
    );
    if (mounted && name != null) show(mode, labels.indexOf(name));
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final label = switch (mode) {
      _Mode.mistakes => '回练错题',
      _Mode.review => '复习解析',
      _Mode.retry => '重新测试',
      _ => '随堂测试',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  label,
                  style: const TextStyle(
                    fontSize: 20,
                    height: 1.4,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            if (mode != _Mode.result)
              AiPressable(
                tooltip: '选择题目',
                onTap: selectQuestion,
                child: SizedBox.square(
                  dimension: 44,
                  child: Center(
                    child: AiIcon(
                      AiIcons.taskList,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (mode == _Mode.result) ...result(ios) else ...question(ios),
      ],
    );
  }

  String letter(int i) => String.fromCharCode(65 + i);
  List<Widget> question(IosColors ios) {
    final q = questions[current];
    final pick = answers[current];
    final n = review ? position + 1 : answers.length;
    final count = order.length;
    final complete = !review && n == count;
    final ok = pick == q.correct;
    final muted = TextStyle(fontSize: 14, height: 1.5, color: ios.secondary);
    return [
      Wrap(
        spacing: 10,
        runSpacing: 4,
        alignment: WrapAlignment.spaceBetween,
        children: [
          Text('${review ? "复习" : "已答"} $n / $count 题', style: muted),
          Text(review ? '首次答对 $correct 题' : '答对 $correct 题', style: muted),
        ],
      ),
      const SizedBox(height: 10),
      StudyMeter(n, count, review ? '复习进度' : '作答进度'),
      const SizedBox(height: 20),
      Semantics(
        liveRegion: true,
        header: true,
        child: Text(
          '${current + 1}. ${q.question}',
          style: const TextStyle(
            fontSize: 17,
            height: 1.6,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      const SizedBox(height: 16),
      for (final (i, value) in q.answers.indexed) ...[
        if (i > 0) const SizedBox(height: 10),
        option(ios, value, i, pick, q.correct),
      ],
      if (widget.draft case final draft? when pick == null) ...[
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: StudyButton(
            '引用原题要提示',
            () => draft(
              chapter.quote(widget.book.course.title, current, hint: true),
            ),
          ),
        ),
      ],
      if (pick != null) ...[
        const SizedBox(height: 16),
        Column(
          key: feedback,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(
                    ok
                        ? (review ? '首次答对' : '回答正确')
                        : '${review ? "首次答错" : "回答有误"}，正确答案是 ${letter(q.correct)}',
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.5,
                      fontWeight: FontWeight.w600,
                      color: gugaTextColor(
                        ok ? 'green' : 'red',
                        dark: ios.dark,
                      ),
                    ),
                  ),
                ),
                StudyButton(expanded ? '收起解析' : '展开解析', () {
                  setState(() => expanded = !expanded);
                  if (expanded) reveal(afterChoice: true);
                }),
              ],
            ),
            if (expanded) ...[
              const SizedBox(height: 10),
              Text(
                q.explanation,
                style: const TextStyle(fontSize: 16, height: 1.65),
              ),
            ],
            if (widget.draft != null || !review || position + 1 < count)
              Padding(
                padding: const EdgeInsets.only(top: 18),
                child: actions(complete, !review || position + 1 < count),
              ),
          ],
        ),
      ],
      if (review || (mode != _Mode.first && !complete)) ...[
        const SizedBox(height: 12),
        StudyButton('返回成绩', () => show(_Mode.result)),
      ],
    ];
  }

  Widget actions(bool complete, bool canAdvance) {
    final nextButton = StudyButton(
      complete ? '查看成绩' : '下一题',
      next,
      primary: true,
    );
    final draft = widget.draft;
    if (draft == null) return nextButton;
    final ask = StudyButton(
      '引用原题追问',
      () =>
          draft(chapter.quote(widget.book.course.title, current, hint: false)),
      muted: true,
    );
    return canAdvance ? StudyActions(ask, nextButton) : ask;
  }

  Widget option(IosColors ios, String value, int i, int? pick, int answer) {
    final selected = pick == i;
    final right = pick != null && i == answer;
    final mark = right || selected
        ? gugaTextColor(right ? 'green' : 'red', dark: ios.dark)
        : null;
    final action = pick == null ? () => choose(i) : null;
    return Semantics(
      key: ValueKey('study-option-$i'),
      button: true,
      enabled: action != null,
      selected: selected,
      onTap: action,
      excludeSemantics: true,
      label:
          '${letter(i)}，$value${right
              ? "，正确答案"
              : selected
              ? "，回答有误"
              : ""}',
      child: IosPressable(
        onTap: action,
        pressedScale: .98,
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 14),
          decoration: BoxDecoration(
            color: mark?.withValues(alpha: .08),
            border: Border.all(
              color: mark?.withValues(alpha: .36) ?? ios.separator,
            ),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                letter(i),
                style: TextStyle(
                  color: mark ?? ios.secondary,
                  fontWeight: FontWeight.w600,
                  fontSize: 16,
                  height: 1.5,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  value,
                  style: const TextStyle(fontSize: 16, height: 1.5),
                ),
              ),
              if (mark != null) ...[
                const SizedBox(width: 8),
                Icon(
                  right ? Icons.check_rounded : Icons.close_rounded,
                  color: mark,
                  size: 22,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> result(IosColors ios) {
    final mistakes = chapter.mistakes;
    return [
      const SizedBox(height: 8),
      Semantics(
        liveRegion: true,
        child: Text(
          chapter.result,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            height: 1.5,
          ),
        ),
      ),
      if (lastResult != null)
        Text(lastResult!, style: const TextStyle(fontSize: 16, height: 1.6)),
      const SizedBox(height: 8),
      Text(
        mistakes.isEmpty
            ? '全部答对'
            : '第 ${mistakes.map((i) => i + 1).join("、")} 题需要复习',
        style: TextStyle(fontSize: 15, color: ios.secondary, height: 1.5),
      ),
      const SizedBox(height: 18),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (mistakes.isNotEmpty)
            StudyButton('回练错题', () => show(_Mode.mistakes)),
          StudyButton('复习解析', () => show(_Mode.review)),
          StudyButton('重新测试', () => show(_Mode.retry)),
        ],
      ),
      const SizedBox(height: 18),
      StudyButton(widget.nextLabel, widget.next, primary: true),
      if (widget.draft case final draft?) ...[
        const SizedBox(height: 10),
        StudyButton(
          '用成绩和题干起草追问',
          () => draft(chapter.followUp(widget.book.course.title)),
        ),
      ],
    ];
  }
}
