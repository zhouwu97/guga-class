import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../ui.dart';
import '../ai_theme.dart';
import '../generative_ui/lang/lang_view.dart';
import '../glass.dart';
import '../memory/memory_filter.dart' show containsSensitiveMemory;
import 'course.dart';
import 'quiz.dart';
import 'sample.dart';
import 'text.dart';

// 学习页沿用 AI 对话的纸面、标题胶囊与独立返回键。
class _StudyPage extends StatelessWidget {
  const _StudyPage(this.title, {required this.body, this.action});
  final String title;
  final Widget body;
  final ({AiIcons icon, String label, VoidCallback onTap})? action;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    Widget button(String label, Widget icon, VoidCallback onTap) => AiPressable(
      tooltip: label,
      onTap: onTap,
      child: AiGlass(
        radius: 22,
        child: SizedBox.square(dimension: 44, child: Center(child: icon)),
      ),
    );
    return Scaffold(
      backgroundColor: ios.dark ? ios.page : Colors.white,
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 700),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
                  child: Row(
                    children: [
                      button(
                        MaterialLocalizations.of(context).backButtonTooltip,
                        Icon(
                          Icons.arrow_back_ios_new_rounded,
                          size: 19,
                          color: ink,
                        ),
                        () => Navigator.maybePop(context),
                      ),
                      Expanded(
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: AiGlass(
                              radius: 22,
                              child: Container(
                                constraints: const BoxConstraints(
                                  maxWidth: 222,
                                  minHeight: 44,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 10,
                                ),
                                child: Center(
                                  widthFactor: 1,
                                  heightFactor: 1,
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 15.5,
                                      fontWeight: FontWeight.w600,
                                      height: 1.35,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (action case final a?)
                        button(a.label, AiIcon(a.icon, color: ink), a.onTap)
                      else
                        const SizedBox(width: 44),
                    ],
                  ),
                ),
                Expanded(child: body),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

const _heading = TextStyle(
  fontSize: 24,
  height: 1.35,
  fontWeight: FontWeight.w700,
);
const _section = TextStyle(
  fontSize: 17,
  fontWeight: FontWeight.w600,
  height: 1.45,
);
const _rowTitle = TextStyle(
  fontSize: 16,
  height: 1.45,
  fontWeight: FontWeight.w500,
);
TextStyle _hint(BuildContext context) => TextStyle(
  fontSize: 14,
  color: IosColors.of(context).secondary,
  height: 1.5,
);

class _StudyRow extends StatelessWidget {
  const _StudyRow(this.title, this.detail, this.onTap, {this.icon});
  final String title, detail;
  final VoidCallback onTap;
  final AiIcons? icon;

  @override
  Widget build(BuildContext context) => AiPressable(
    onTap: onTap,
    scale: .985,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 13),
      child: Row(
        children: [
          if (icon case final glyph?) ...[
            AiIcon(glyph, color: Theme.of(context).colorScheme.onSurface),
            const SizedBox(width: 14),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: _rowTitle),
                const SizedBox(height: 3),
                Text(detail, style: _hint(context)),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Icon(
            Icons.arrow_forward_ios_rounded,
            size: 15,
            color: IosColors.of(context).secondary,
          ),
        ],
      ),
    ),
  );
}

typedef StudyItem = ({StudyBook book, String origin, bool canAsk});

/// 只列出当前对话已有的课程，打开时沿用原卡片权限和进度。
class StudyRecords extends StatelessWidget {
  const StudyRecords(this.items, {super.key, required this.temporary});
  final List<StudyItem> items;
  final bool temporary;

  Future<void> open(BuildContext context, StudyItem item) async {
    final draft = await Navigator.push(
      context,
      aiRoute<String>(context, (_) => StudyOutline(item, temporary: temporary)),
    );
    if (context.mounted && draft != null) {
      Navigator.pop(context, (book: item.book, text: draft));
    }
  }

  @override
  Widget build(BuildContext context) => _StudyPage(
    '练习记录',
    body: ListView.separated(
      padding: const EdgeInsets.fromLTRB(22, 10, 22, 40),
      itemCount: items.length,
      separatorBuilder: (context, _) => Divider(
        height: 1,
        indent: 36,
        thickness: .6,
        color: IosColors.of(context).separator,
      ),
      itemBuilder: (context, i) {
        final item = items[i];
        return ListenableBuilder(
          listenable: item.book,
          builder: (context, _) => _StudyRow(
            item.book.course.title,
            '${item.book.completed}/${item.book.chapters.length} 课 · ${item.origin}',
            () => open(context, item),
            icon: AiIcons.book,
          ),
        );
      },
    ),
  );
}

class StudyOutline extends StatelessWidget {
  const StudyOutline(this.item, {super.key, this.temporary = false});
  final StudyItem item;
  final bool temporary;
  StudyBook get book => item.book;

  Future<void> copy(BuildContext context) async {
    try {
      await Clipboard.setData(ClipboardData(text: book.outline()));
      if (context.mounted) showDockToast(context, '已复制提纲与复盘');
    } catch (_) {
      if (context.mounted) showDockToast(context, '复制失败，请重试');
    }
  }

  Future<void> open(BuildContext context, int i) async {
    final draft = await Navigator.push(
      context,
      aiRoute<String>(
        context,
        (ctx) => _StudyPage(
          book.course.title,
          action: (icon: AiIcons.copy, label: '复制提纲', onTap: () => copy(ctx)),
          body: StudyReader(
            item,
            initial: i,
            outline: () => Navigator.maybePop(ctx),
            draft: item.canAsk ? (text) => Navigator.pop(ctx, text) : null,
          ),
        ),
      ),
    );
    if (context.mounted && draft != null) Navigator.pop(context, draft);
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final hint = _hint(context);
    return _StudyPage(
      '复习清单',
      action: (icon: AiIcons.copy, label: '复制提纲', onTap: () => copy(context)),
      body: ListenableBuilder(
        listenable: book,
        builder: (context, _) {
          final total = book.chapters.length;
          final minutes = book.remainingMinutes;
          final wrong = book.chapters.expand((c) => c.mistakes).length;
          final picked = book.chapters
              .where((c) => c.graded)
              .fold(0, (n, c) => n + c.picks.length);
          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 19, 20, 40),
            children: [
              Text(book.course.title, style: _heading),
              const SizedBox(height: 7),
              Text(item.origin, style: hint),
              const SizedBox(height: 21),
              Wrap(
                spacing: 10,
                runSpacing: 4,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Text(
                    '已完成 ${book.completed} / $total 课',
                    style: const TextStyle(
                      fontSize: 14,
                      height: 1.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (minutes > 0) Text('剩余约 $minutes 分钟', style: hint),
                ],
              ),
              const SizedBox(height: 9),
              StudyMeter(book.completed, total, '课程进度'),
              if (picked > 0) ...[
                const SizedBox(height: 12),
                Text(
                  '首轮已答 $picked 题 · 答对 ${picked - wrong} 题 · 错题 $wrong 道',
                  style: hint,
                ),
              ],
              for (final (i, c) in book.chapters.indexed) ...[
                if (i == 0 || c.lesson.section != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 24, bottom: 4),
                    child: Semantics(
                      header: true,
                      child: Text(c.lesson.section ?? '课程目录', style: _section),
                    ),
                  )
                else
                  Divider(
                    height: 1,
                    indent: 48,
                    thickness: .6,
                    color: ios.separator,
                  ),
                chapter(context, i, c),
              ],
              const SizedBox(height: 15),
              Text(
                temporary
                    ? '临时对话只在本次保留进度。'
                    : book.chapters.any((c) => c.lesson.exam)
                    ? '整卷交卷后计分，手动勾选不影响成绩。'
                    : '答完一课自动勾选，手动勾选不影响成绩。',
                style: hint.copyWith(fontSize: 13),
              ),
              if (wrong > 0) ...[
                Divider(height: 42, thickness: .6, color: ios.separator),
                const Text('错题回顾', style: _section),
                for (final (i, c) in book.chapters.indexed)
                  if (c.mistakes.isNotEmpty)
                    _StudyRow(
                      c.lesson.title,
                      '${c.mistakes.length} 道错题 · 查看解析与回练',
                      () => open(context, i),
                      icon: AiIcons.retry,
                    ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget chapter(BuildContext context, int i, LessonProgress c) {
    final ios = IosColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    final detail = [
      ?c.lesson.level,
      if (c.lesson.minutes case final minutes?) '$minutes 分钟',
      if (c.finished)
        c.result
      else if (c.picks.isNotEmpty)
        '已答 ${c.picks.length} / ${c.lesson.questions.length} 题'
      else if (c.lesson.lab == null)
        '${c.lesson.questions.length} 道题',
    ].join(' · ');
    return Row(
      children: [
        Semantics(
          checked: c.checked,
          label: '第 ${i + 1} 课完成状态',
          child: AiPressable(
            key: ValueKey('check-lesson-$i'),
            onTap: () => book.toggle(i),
            child: SizedBox.square(
              dimension: 48,
              child: Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: c.checked ? ink : Colors.transparent,
                    border: Border.all(
                      color: c.checked ? ink : ios.secondary,
                      width: 1.45,
                    ),
                  ),
                  child: c.checked
                      ? AiIcon(
                          AiIcons.tick,
                          width: 2.5,
                          color: ios.dark ? ios.page : Colors.white,
                        )
                      : null,
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: _StudyRow(
            '${i + 1}. ${c.lesson.title}',
            detail,
            () => open(context, i),
          ),
        ),
      ],
    );
  }
}

/// 对话里的课程和单独学习页共用一份首轮记录。切课时只重建当前课的视图。
class StudyReader extends StatefulWidget {
  StudyReader(
    this.item, {
    required this.outline,
    this.draft,
    this.canQuoteTitle,
    this.startTopic,
    this.continueLesson,
    this.initial = 0,
    this.inline = false,
    this.bottomInset = 0,
  }) : super(key: ObjectKey(item.book));
  final StudyItem item;
  final VoidCallback outline;
  final int initial;
  final bool inline;
  final double bottomInset;
  final ValueChanged<String>? draft;
  final bool Function(String title)? canQuoteTitle;
  final ValueChanged<String>? startTopic;
  final VoidCallback? continueLesson;

  @override
  State<StudyReader> createState() => _StudyReaderState();
}

class _StudyReaderState extends State<StudyReader> {
  late int index = widget.initial;

  Future<void> startTopic(String title) async {
    final draft = widget.startTopic;
    final result = await showIosActions(
      context,
      title: title,
      message: '只用这个标题开始新话题，不带原材料、题目和成绩。草稿可修改，发送后可以连续追问。',
      actions: const ['按标题起草'],
    );
    if (!mounted ||
        result == null ||
        title != widget.item.book.course.lessons[index].title) {
      return;
    }
    if (widget.startTopic != null) draft?.call(title);
  }

  void advance() {
    if (index + 1 == widget.item.book.chapters.length) {
      widget.outline();
      return;
    }
    setState(() => index++);
    if (widget.inline) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          Scrollable.ensureVisible(
            context,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
            duration: const Duration(milliseconds: 220),
          );
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = widget.item.book;
    final ios = IosColors.of(context);
    final muted = TextStyle(fontSize: 14, color: ios.secondary, height: 1.5);
    final lesson = book.course.lessons[index];
    final previous = index > 0 ? book.chapters[index - 1] : null;
    final total = book.chapters.length;
    final last = index + 1 == total;
    final canQuote =
        widget.inline &&
        widget.draft != null &&
        widget.item.canAsk &&
        !containsSensitiveMemory(lesson.title) &&
        widget.canQuoteTitle?.call(lesson.title) == true;
    final heading = Text(
      lesson.title,
      style: const TextStyle(
        fontWeight: FontWeight.w700,
        fontSize: 22,
        height: 1.35,
      ),
    );
    final content = ListenableBuilder(
      listenable: book,
      builder: (context, _) => Column(
        key: ValueKey(index),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.inline) ...[
            Wrap(
              spacing: 10,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  total > 1
                      ? '${book.course.title} · 第 ${index + 1}/$total 课'
                      : '互动复习',
                  style: muted,
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (canQuote)
                      StudyButton(
                        '引用本课',
                        () => widget.draft!(
                          '我想接着学这一课。标题仅供参考。\n${jsonEncode(lesson.title)}\n',
                        ),
                      ),
                    StudyButton('复习清单', widget.outline),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),
          ] else ...[
            Text(
              [
                '第 ${index + 1} / $total 课',
                ?lesson.level,
                if (lesson.minutes case final minutes?) '约 $minutes 分钟',
              ].join(' · '),
              style: muted,
            ),
            const SizedBox(height: 8),
          ],
          if (book.unchecked)
            Text('这组题未经核对', style: muted.copyWith(fontSize: 13)),
          if (previous != null && previous.finished) ...[
            if (previous.mistakes.isEmpty)
              Text('上一课${previous.result}', style: muted)
            else
              IosDisclosure(
                title: '上一课 · ${previous.mistakes.length} 个易错点',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final m in previous.mistakes) ...[
                      if (m != previous.mistakes.first)
                        const SizedBox(height: 16),
                      StudyText(
                        previous.lesson.questions[m].question,
                        style: const TextStyle(height: 1.55),
                      ),
                      StudyText(
                        previous.lesson.questions[m].explanation,
                        style: const TextStyle(height: 1.55),
                      ),
                    ],
                  ],
                ),
              ),
            const SizedBox(height: 12),
          ],
          if (canQuote && widget.startTopic != null)
            AiPressable(
              tooltip: '按标题继续',
              onTap: () => startTopic(lesson.title),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Row(
                  children: [
                    Expanded(child: heading),
                    const SizedBox(width: 10),
                    Icon(
                      Icons.arrow_forward_ios_rounded,
                      size: 16,
                      color: ios.secondary,
                    ),
                  ],
                ),
              ),
            )
          else
            heading,
          if (lesson.overview.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              lesson.overview,
              style: const TextStyle(fontSize: 16, height: 1.65),
            ),
          ],
          if (sampleLabs[lesson.lab] case final lab?) ...[
            const SizedBox(height: 16),
            GugaLangView(lab),
          ],
          if (lesson.lab != null &&
              (lesson.steps.isNotEmpty || lesson.formulas.isNotEmpty)) ...[
            const SizedBox(height: 16),
            Container(
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: ios.dark
                    ? ios.cell
                    : Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: .04),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                children: [
                  if (lesson.steps.isNotEmpty)
                    IosDisclosure(
                      title: '分步例题',
                      expandedTitle: '收起例题',
                      child: Text(
                        [
                          for (final (i, s) in lesson.steps.indexed)
                            '${i + 1}. $s',
                        ].join('\n\n'),
                        style: const TextStyle(fontSize: 16, height: 1.6),
                      ),
                    ),
                  if (lesson.steps.isNotEmpty && lesson.formulas.isNotEmpty)
                    Divider(
                      indent: 16,
                      endIndent: 16,
                      thickness: .5,
                      height: 1,
                      color: ios.separator,
                    ),
                  if (lesson.formulas.isNotEmpty)
                    IosDisclosure(
                      title: '公式小抄',
                      child: Text(
                        lesson.formulas.join('\n\n'),
                        style: const TextStyle(fontSize: 16, height: 1.6),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 24),
          ] else ...[
            if (lesson.steps.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(top: 14),
                padding: const EdgeInsets.only(left: 14),
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(color: ios.separator, width: 3),
                  ),
                ),
                child: Text(
                  lesson.steps.single,
                  style: const TextStyle(fontSize: 16, height: 1.6),
                ),
              ),
            Divider(color: ios.separator, thickness: .6, height: 40),
          ],
          StudyQuiz(
            book: book,
            index: index,
            inline: widget.inline,
            next: !last
                ? advance
                : canQuote
                ? widget.continueLesson
                : null,
            draft: widget.draft,
            bottomInset: widget.bottomInset,
          ),
        ],
      ),
    );
    if (widget.inline) return content;
    return SingleChildScrollView(
      key: ValueKey(index),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 44),
      child: content,
    );
  }
}
