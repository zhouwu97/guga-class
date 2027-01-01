import 'dart:math' show max;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;

import '../../../ui.dart';
import '../generative_ui/renderer.dart' show gugaTextColor;
import '../glass.dart';
import 'course.dart';
import 'text.dart';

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
    this.color,
  });
  final String label;
  final VoidCallback? action;
  final bool primary, muted;
  final Color? color;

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
          color: action == null
              ? IosColors.of(context).fill
              : primary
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
              color: action == null
                  ? IosColors.of(context).secondary
                  : primary
                  ? (IosColors.of(context).dark ? Colors.black : Colors.white)
                  : color ?? scheme.onSurface,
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
    this.next,
    this.draft,
    this.inline = false,
    this.bottomInset = 0,
  }) : super(key: ValueKey((book, index)));
  final StudyBook book;
  final bool inline;
  final int index;
  final double bottomInset;
  final VoidCallback? next;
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
  final _stem = GlobalKey();
  final attempts = <int, int>{};
  Object? retryToken;
  List<int> practice = const [];
  bool showOthers = false;
  bool finishedHere = false;
  final hints = <int>{};
  final paperItems = <int, GlobalKey>{};

  bool get review => mode == _Mode.review;
  bool get answeringPaper =>
      chapter.lesson.exam && !review && mode != _Mode.result;
  Map<int, int> get answers =>
      mode == _Mode.first || review ? chapter.picks : attempts;
  List<int> get order => mode == _Mode.mistakes
      ? practice
      : List.generate(questions.length, (i) => i);
  int get current => order[position];

  @override
  void initState() {
    super.initState();
    mode = chapter.finished ? _Mode.result : _Mode.first;
    position = chapter.finished || answeringPaper
        ? 0
        : order.firstWhere((i) => !chapter.picks.containsKey(i));
    if (widget.inline) widget.book.visibleQuestion = _visibleQuestion;
  }

  @override
  void dispose() {
    if (retryToken case final token?) {
      final book = widget.book;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        book.setRetryActive(token, false);
      });
    }
    if (widget.book.visibleQuestion == _visibleQuestion) {
      widget.book.visibleQuestion = null;
    }
    super.dispose();
  }

  // 列表会预建下方题卡。仅在追问时核对当前题干是否实际处于可见区域。
  StudyQuestion? _visibleQuestion() {
    if (!mounted ||
        mode == _Mode.result ||
        answeringPaper ||
        widget.draft == null ||
        ModalRoute.of(context)?.isCurrent == false) {
      return null;
    }
    final box = _stem.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final RenderObject? frame = RenderAbstractViewport.maybeOf(box);
    if (frame is! RenderBox || !frame.hasSize) return null;
    final top = box.localToGlobal(Offset.zero, ancestor: frame).dy;
    if (!top.isFinite ||
        top < 0 ||
        top + box.size.height > frame.size.height - widget.bottomInset) {
      return null;
    }
    return questions[current];
  }

  // 清单里完成的题要同步成绩。在这里答完再打开原页，回来仍应看到这道题的解析。
  @override
  void didUpdateWidget(StudyQuiz oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (mode == _Mode.first && chapter.finished && !finishedHere) {
      mode = _Mode.result;
    }
  }

  void show(_Mode target, [int at = 0]) {
    if (target == _Mode.retry && mode != target) {
      final token = retryToken = Object();
      widget.book.setRetryActive(token, true);
    } else if (target != _Mode.retry) {
      endRetry();
    }
    setState(() {
      if (mode != target &&
          (target == _Mode.retry || target == _Mode.mistakes)) {
        attempts.clear();
      }
      mode = target;
      position = at;
      showOthers = false;
      hints.clear();
    });
    widget.book.onQuestion?.call(
      mode == _Mode.result || answeringPaper ? null : questions[current],
    );
    reveal();
  }

  void endRetry() {
    if (retryToken case final token?) {
      retryToken = null;
      widget.book.setRetryActive(token, false);
    }
  }

  void recordAttempt() {
    final complete = attempts.length == order.length;
    widget.book.recordAttempt(
      widget.index,
      attempts,
      retry: mode == _Mode.retry,
      complete: complete,
    );
    if (complete) endRetry();
  }

  // 短题留住题干，长题优先露出判定。对话底栏会覆盖一部分滚动视口。
  void reveal({bool afterChoice = false, int? paperIndex}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final scroll = Scrollable.maybeOf(context)?.position;
      final target = paperIndex == null
          ? context
          : paperItems[paperIndex]?.currentContext;
      final box = target?.findRenderObject();
      if (scroll == null || box is! RenderBox || !box.hasSize) return;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) return;
      // 对话和课程页的视口起点不同，只避让实际覆盖列表的顶栏部分。
      var margin = 12.0;
      if (viewport case RenderBox frame when paperIndex != null) {
        final bar = MediaQuery.viewPaddingOf(context).top + kToolbarHeight;
        final top = frame.localToGlobal(Offset.zero).dy;
        if (bar > top) margin += bar - top;
      }
      final start = viewport.getOffsetToReveal(box, 0).offset - margin;
      var dest = start;
      if (afterChoice) {
        final panel = feedback.currentContext?.findRenderObject();
        if (panel == null) return;
        final end =
            viewport.getOffsetToReveal(box, 1).offset + widget.bottomInset + 12;
        if (end <= scroll.pixels) return;
        final top = viewport.getOffsetToReveal(panel, 0).offset - 12;
        dest = end.clamp(start, top);
      } else if (paperIndex == null &&
          start >= scroll.pixels &&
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
    if (paperIndex != null) WidgetsBinding.instance.ensureVisualUpdate();
  }

  void choose(int choice) {
    if (answers.containsKey(current)) return;
    widget.book.onQuestion?.call(questions[current]);
    if (mode == _Mode.first) {
      widget.book.choose(widget.index, current, choice);
      finishedHere = chapter.finished;
    } else {
      attempts[current] = choice;
      recordAttempt();
    }
    setState(() {});
    reveal(afterChoice: true);
  }

  void pickOnPaper(int i, int choice) {
    if (!answeringPaper) return;
    widget.book.onQuestion?.call(questions[i]);
    if (mode == _Mode.first) {
      widget.book.choose(widget.index, i, choice);
    } else {
      attempts[i] = choice;
    }
    setState(() {});
  }

  void submitPaper() {
    if (!answeringPaper || answers.length != order.length) return;
    if (mode == _Mode.first) {
      widget.book.submit(widget.index);
      if (!chapter.finished) return;
    } else {
      recordAttempt();
    }
    show(_Mode.result);
  }

  void next() {
    if (review) {
      if (position + 1 == order.length) return show(_Mode.result);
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
            : answeringPaper
            ? "已选"
            : answers[i] == questions[i].correct
            ? "答对"
            : "答错"}',
    ];
    final name = await showIosActions(
      context,
      title: '选择题目',
      actions: [...labels, if (mode != _Mode.first && !answeringPaper) '返回成绩'],
      // 整卷没有唯一当前题，菜单里的对勾也容易让人误以为已经判分。
      selected: answeringPaper ? null : labels[position],
    );
    if (!mounted || name == null) return;
    if (name == '返回成绩') return show(_Mode.result);
    final at = labels.indexOf(name);
    if (!answeringPaper) return show(mode, at);
    reveal(paperIndex: order[at]);
  }

  void practiceQuestions(List<int> indices) {
    // 改对后待练集合会缩小，本轮顺序在进入时固定。
    practice = indices;
    show(_Mode.mistakes);
  }

  Future<void> resultMenu() async {
    final action = await showIosActions(
      context,
      actions: [
        '复习解析',
        if (chapter.practiceMistakes.isNotEmpty) '回练全部错题',
        '重新测试',
        if (widget.draft != null) '用成绩追问',
      ],
    );
    if (!mounted || mode != _Mode.result) return;
    switch (action) {
      case '复习解析':
        show(_Mode.review);
      case '回练全部错题':
        practiceQuestions(chapter.practiceMistakes);
      case '重新测试':
        show(_Mode.retry);
      case '用成绩追问':
        widget.draft?.call(chapter.followUp(widget.book.course.title));
    }
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final label = switch (mode) {
      _Mode.mistakes => '回练错题',
      _Mode.review => '复习解析',
      _Mode.retry => '重新测试',
      _Mode.result =>
        '${chapter.retried ? "首次" : ""}答对 ${chapter.score} / ${questions.length}',
      _Mode.first => chapter.lesson.exam ? '整卷测试' : '练一练',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                liveRegion: mode == _Mode.result,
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
            if (mode == _Mode.result)
              AiPressable(
                tooltip: '成绩操作',
                onTap: resultMenu,
                child: SizedBox.square(
                  dimension: 44,
                  child: Icon(Icons.more_horiz_rounded, color: ios.secondary),
                ),
              )
            else
              AiPressable(
                tooltip: '选择题目',
                onTap: selectQuestion,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Row(
                    children: [
                      Text(
                        '${answeringPaper ? answers.length : position + 1} / ${order.length}',
                        style: TextStyle(fontSize: 15, color: ios.secondary),
                      ),
                      Icon(
                        Icons.keyboard_arrow_down_rounded,
                        color: ios.secondary,
                        size: 20,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        if (mode != _Mode.result) const SizedBox(height: 4),
        if (mode == _Mode.result)
          ...result(ios)
        else if (answeringPaper)
          ...paper(ios)
        else
          ...question(ios),
      ],
    );
  }

  String letter(int i) => String.fromCharCode(65 + i);

  // 联题可能共用条件。只回看本组未同屏的前题题干，不带选项、选择和解析。
  List<Widget> previousPrompts(IosColors ios, List<int> visible) {
    final last = visible.fold(0, max);
    final shown = visible.toSet();
    final hidden = [
      for (var i = 0; i < last; i++)
        if (!shown.contains(i)) i,
    ];
    if (hidden.isEmpty) return const [];
    return [
      const SizedBox(height: 8),
      KeyedSubtree(
        key: ValueKey((mode, last)),
        child: IosDisclosure(
          title: '查看前题题干',
          expandedTitle: '收起前题题干',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 20,
            children: [
              for (final i in hidden)
                StudyText(
                  questions[i].question,
                  prefix: '${i + 1}. ',
                  style: TextStyle(
                    color: ios.secondary,
                    fontSize: 15,
                    height: 1.6,
                  ),
                ),
            ],
          ),
        ),
      ),
    ];
  }

  List<Widget> paper(IosColors ios) {
    final indices = order;
    final picks = answers;
    final count = indices.length;
    final missing = indices.where((i) => !picks.containsKey(i)).firstOrNull;
    final complete = missing == null;
    final muted = TextStyle(fontSize: 14, height: 1.5, color: ios.secondary);
    return [
      StudyMeter(picks.length, count, '作答进度'),
      if (mode == _Mode.mistakes) ...previousPrompts(ios, indices),
      for (final i in indices) ...[
        // 直达首题时列表已到顶，仍要给悬浮导航留出空间。
        SizedBox(height: i == indices.first ? 30 : 22),
        Semantics(
          key: paperItems.putIfAbsent(i, GlobalKey.new),
          header: true,
          child: StudyText(
            questions[i].question,
            prefix: '${i + 1}. ',
            style: const TextStyle(
              fontSize: 17,
              height: 1.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(height: 6),
        for (final (j, value) in questions[i].answers.indexed) ...[
          const SizedBox(height: 10),
          option(ios, value, j, picks[i], null, paperIndex: i),
        ],
        // 错题回练沿用整卷布局，只有这时可以在交卷前看提示。
        if (mode == _Mode.mistakes) ...hint(ios, i),
      ],
      const SizedBox(height: 22),
      if (missing != null) ...[
        AiPressable(
          onTap: () => reveal(paperIndex: missing),
          scale: .98,
          radius: 12,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            alignment: Alignment.center,
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              children: [
                Text('还剩 ${count - picks.length} 题未作答', style: muted),
                Text(
                  '前往第 ${missing + 1} 题',
                  style: muted.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
      ],
      Semantics(
        button: true,
        enabled: complete,
        child: StudyButton(
          '交卷查看成绩',
          complete ? submitPaper : null,
          primary: true,
        ),
      ),
      if (mode != _Mode.first) ...[
        const SizedBox(height: 12),
        StudyButton(
          picks.isEmpty ? '返回成绩' : '放弃本轮，返回成绩',
          () => show(_Mode.result),
          muted: true,
        ),
      ],
    ];
  }

  List<Widget> hint(IosColors ios, int index) {
    final q = questions[index];
    final text = q.hint;
    final draft = widget.draft;
    if (text == null && draft == null) return const [];
    final visible = hints.contains(index);
    return [
      const SizedBox(height: 14),
      Align(
        alignment: Alignment.centerLeft,
        child: StudyButton(
          text == null
              ? '问提示'
              : visible
              ? '收起提示'
              : '看提示',
          () {
            widget.book.onQuestion?.call(q);
            if (text == null) {
              draft!(
                chapter.quote(widget.book.course.title, index, hint: true),
              );
            } else {
              setState(() {
                if (visible) {
                  hints.remove(index);
                } else {
                  hints.add(index);
                }
              });
            }
          },
        ),
      ),
      if (text != null && visible) ...[
        const SizedBox(height: 12),
        StudyText(
          text,
          style: TextStyle(fontSize: 15, height: 1.6, color: ios.secondary),
        ),
      ],
    ];
  }

  List<Widget> sourceLink(StudyQuestion q) {
    if (q.file == null || q.page == null) return const [];
    final source = widget.book.pageSource?.call(q.file!, q.page!);
    if (source == null) return const [];
    final label =
        widget.book.pageLabel?.call(q.file!, q.page!) ?? '第 ${q.page} 页';
    return [
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerLeft,
        child: source.open == null
            ? Text(
                label,
                style: TextStyle(
                  color: IosColors.of(context).secondary,
                  fontSize: 15,
                ),
              )
            : StudyButton(
                '看原页 · $label',
                source.open,
                color: Theme.of(context).colorScheme.primary,
              ),
      ),
    ];
  }

  Widget verdict(StudyQuestion q, int pick) {
    final ok = pick == q.correct;
    final answer = '正确答案是 ${letter(q.correct)}';
    final miss = q.miss?[pick];
    return Semantics(
      liveRegion: true,
      excludeSemantics: true,
      label:
          '${ok ? "回答正确" : "回答有误"}，$answer${!ok && miss != null ? "，$miss" : ""}',
      child: Text(
        ok ? '回答正确' : miss ?? '回答有误，$answer',
        style: const TextStyle(
          fontSize: 16,
          height: 1.6,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  List<Widget> question(IosColors ios) {
    final q = questions[current];
    final pick = answers[current];
    final n = review ? position + 1 : answers.length;
    final count = order.length;
    final complete = !review && n == count;
    final others = q.answers.length - (pick == q.correct ? 1 : 2);
    final visible = [
      for (var i = 0; i < q.answers.length; i++)
        if (pick == null || showOthers || i == pick || i == q.correct) i,
    ];
    return [
      StudyMeter(n, count, review ? '复习进度' : '作答进度'),
      if (mode == _Mode.mistakes || review) ...previousPrompts(ios, [current]),
      const SizedBox(height: 20),
      Semantics(
        key: _stem,
        liveRegion: true,
        header: true,
        child: StudyText(
          q.question,
          style: const TextStyle(
            fontSize: 17,
            height: 1.6,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      const SizedBox(height: 16),
      for (final i in visible) ...[
        if (i != visible.first) const SizedBox(height: 10),
        option(ios, q.answers[i], i, pick, q.correct),
      ],
      if (pick == null || review && chapter.lesson.exam) ...hint(ios, current),
      if (pick != null) ...[
        if (others > 0)
          Align(
            alignment: Alignment.centerLeft,
            child: AiPressable(
              onTap: () => setState(() => showOthers = !showOthers),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        showOthers ? '收起其余选项' : '其余 $others 个选项',
                        style: TextStyle(fontSize: 15, color: ios.secondary),
                      ),
                    ),
                    Icon(
                      showOthers
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      size: 20,
                      color: ios.secondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        SizedBox(height: others > 0 ? 6 : 16),
        Column(
          key: feedback,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            verdict(q, pick),
            StudyText(
              q.explanation,
              style: const TextStyle(fontSize: 16, height: 1.65),
            ),
            ...sourceLink(q),
            const SizedBox(height: 18),
            actions(complete),
            if (pick != q.correct) ...similarPractice(current),
          ],
        ),
      ],
    ];
  }

  List<Widget> similarPractice(int index) => [
    if (widget.draft case final draft?) ...[
      const SizedBox(height: 20),
      Divider(height: 1, thickness: .6, color: IosColors.of(context).separator),
      AiPressable(
        onTap: () {
          widget.book.onQuestion?.call(questions[index]);
          final text = chapter.similar(index);
          if (text.isNotEmpty) draft(text);
        },
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '换一道类似题',
                  style: TextStyle(
                    fontSize: 14,
                    color: IosColors.of(context).secondary,
                  ),
                ),
              ),
              Icon(
                Icons.arrow_forward_ios_rounded,
                size: 15,
                color: IosColors.of(context).secondary,
              ),
            ],
          ),
        ),
      ),
    ],
  ];

  Widget actions(bool complete) {
    final nextButton = StudyButton(
      review && position + 1 == order.length
          ? '返回成绩'
          : complete
          ? '查看成绩'
          : '下一题',
      next,
      primary: true,
    );
    final draft = widget.draft;
    if (draft == null) return nextButton;
    final ask = StudyButton(
      '问这道题',
      () =>
          draft(chapter.quote(widget.book.course.title, current, hint: false)),
    );
    return StudyActions(ask, nextButton);
  }

  Widget option(
    IosColors ios,
    String value,
    int i,
    int? pick,
    int? answer, {
    int? paperIndex,
  }) {
    final selected = pick == i;
    final right = paperIndex == null && pick != null && i == answer;
    final mark = paperIndex != null
        ? (selected ? Theme.of(context).colorScheme.onSurface : null)
        : right || selected
        ? gugaTextColor(right ? 'green' : 'red', dark: ios.dark)
        : null;
    final action = paperIndex != null
        ? () => pickOnPaper(paperIndex, i)
        : pick == null
        ? () => choose(i)
        : null;
    return Semantics(
      key: ValueKey(
        paperIndex == null ? 'study-option-$i' : 'paper-$paperIndex-$i',
      ),
      button: true,
      enabled: action != null,
      selected: selected,
      onTap: action,
      excludeSemantics: true,
      label:
          '${letter(i)}，${StudyText.spoken(value)}${paperIndex != null
              ? ""
              : right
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
                child: StudyText(
                  value,
                  onCodeTap: action,
                  style: const TextStyle(fontSize: 16, height: 1.5),
                ),
              ),
              if (mark != null) ...[
                const SizedBox(width: 8),
                Icon(
                  paperIndex != null
                      ? Icons.radio_button_checked_rounded
                      : right
                      ? Icons.check_rounded
                      : Icons.close_rounded,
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
    final pending = chapter.remainingMistakes;
    final topics = <String, List<int>>{};
    for (final (i, q) in questions.indexed) {
      if (q.topic case final topic?) {
        final list = topics.putIfAbsent(topic, () => []);
        if (pending.contains(i)) list.add(i);
      }
    }
    final ordered = [
      ...topics.entries.where((e) => e.value.isNotEmpty),
      ...topics.entries.where((e) => e.value.isEmpty),
    ];
    final focus = ordered.firstOrNull?.value.isNotEmpty == true
        ? ordered.first.key
        : null;
    final next = widget.next;
    final muted = TextStyle(fontSize: 15, color: ios.secondary, height: 1.5);
    final subtitle = focus != null
        ? '$focus还不稳，先补这个'
        : pending.isNotEmpty
        ? '第 ${pending.map((i) => i + 1).join("、")} 题需要复习'
        : chapter.practiceMistakes.isEmpty
        ? '全部答对'
        : '错题已改对';
    return [
      if (chapter.attemptResult case final result?)
        Text(result, style: const TextStyle(fontSize: 16, height: 1.6)),
      Text(subtitle, style: muted),
      if (topics.isNotEmpty) ...[
        const SizedBox(height: 14),
        for (final entry in ordered) ...[
          Divider(height: 1, thickness: .6, color: ios.separator),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    entry.key,
                    style: const TextStyle(fontSize: 16, height: 1.6),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  entry.value.isEmpty ? '已掌握' : '要再练',
                  style: TextStyle(
                    fontSize: 16,
                    height: 1.6,
                    color: gugaTextColor(
                      entry.value.isEmpty ? 'green' : 'red',
                      dark: ios.dark,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        Divider(height: 1, thickness: .6, color: ios.separator),
      ],
      if (chapter.lesson.exam) ...paperReview(ios),
      if (pending.isNotEmpty) ...[
        const SizedBox(height: 20),
        StudyButton(
          focus == null ? '回练错题' : '练$focus',
          () => practiceQuestions(focus == null ? pending : topics[focus]!),
          primary: true,
        ),
      ],
      if (next != null) ...[
        SizedBox(height: pending.isEmpty ? 20 : 10),
        StudyButton('继续下一课', next, primary: pending.isEmpty),
      ],
    ];
  }

  List<Widget> paperReview(IosColors ios) {
    final marked = chapter.lastPicks;
    // AI 主题里的 IosRow 使用主色画图标，普通页面则用 tint 作白色图标的底色。
    ThemeData markTheme(String tone) {
      final theme = Theme.of(context);
      return theme.copyWith(
        colorScheme: theme.colorScheme.copyWith(
          primary: gugaTextColor(tone, dark: ios.dark),
        ),
      );
    }

    late final right = markTheme('green'), wrong = markTheme('red');
    return [
      const SizedBox(height: 8),
      for (final (i, q) in questions.indexed)
        if (marked[i] case final pick?)
          Theme(
            data: pick == q.correct ? right : wrong,
            child: IosDisclosure(
              icon: pick == q.correct
                  ? Icons.check_rounded
                  : Icons.close_rounded,
              tint: gugaTextColor(
                pick == q.correct ? 'green' : 'red',
                dark: false,
              ),
              title: pick == q.correct
                  ? '第 ${i + 1} 题 · ${letter(pick)} 正确'
                  : '第 ${i + 1} 题 · 选了 ${letter(pick)}，正确答案是 ${letter(q.correct)}',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  StudyText(
                    q.question,
                    style: const TextStyle(fontSize: 16, height: 1.6),
                  ),
                  if (pick != q.correct && q.miss != null) verdict(q, pick),
                  for (final index in [if (pick != q.correct) pick, q.correct])
                    StudyText(
                      q.answers[index],
                      prefix: index == q.correct ? '正确答案是' : '你选了',
                      suffix: '。',
                      style: const TextStyle(fontSize: 16, height: 1.6),
                    ),
                  StudyText(
                    q.explanation,
                    style: const TextStyle(fontSize: 16, height: 1.6),
                  ),
                  ...sourceLink(q),
                  if (pick != q.correct) ...similarPractice(i),
                ],
              ),
            ),
          ),
    ];
  }
}
