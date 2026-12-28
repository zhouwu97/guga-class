import 'package:flutter/cupertino.dart' show CupertinoActivityIndicator;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../ui.dart';
import '../ai_theme.dart';
import '../generative_ui/lang/lang_view.dart';
import '../glass.dart';
import 'course.dart';
import 'dijkstra_view.dart';
import 'quiz.dart';
import 'sample.dart';
import 'topic.dart';

Future<void> openDijkstraLab(BuildContext context) => Navigator.push(
  context,
  aiRoute<void>(
    context,
    (_) => const _StudyPage('Dijkstra 最短路径', body: DijkstraView()),
  ),
);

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
  const _StudyRow(
    this.title,
    this.detail,
    this.onTap, {
    this.icon,
    this.loading = false,
  });
  final String title, detail;
  final VoidCallback onTap;
  final AiIcons? icon;
  final bool loading;

  @override
  Widget build(BuildContext context) => AiPressable(
    onTap: loading ? null : onTap,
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
          if (loading)
            const CupertinoActivityIndicator()
          else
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

/// 只有主动点按才回到输入框。设置与选附件沿用宿主入口。
enum StudyAction { settings, attach }

typedef StudyItem = ({StudyBook book, String origin, bool canAsk});

class StudyHub extends StatefulWidget {
  const StudyHub({
    super.key,
    required this.items,
    required this.configured,
    required this.visualization,
    required this.attached,
    required this.temporary,
    required this.sample,
  });
  final List<StudyItem> items;
  final bool configured, visualization, attached, temporary;
  final Future<StudyItem> Function() sample;

  @override
  State<StudyHub> createState() => _StudyHubState();
}

class _StudyHubState extends State<StudyHub> {
  final topic = TextEditingController();
  bool loading = false;
  String? error;
  @override
  void dispose() {
    topic.dispose();
    super.dispose();
  }

  void create({bool quiz = false, bool trace = false}) {
    final subject = topic.text.trim();
    if (subject.isEmpty && !widget.attached) {
      setState(() => error = '请输入要学的主题，或先添加学习资料。');
      return;
    }
    final prompt = [
      if (widget.attached)
        '只根据本次附件，先读取相关内容并标明出处。读不到或材料不足就先问我，不要沿用旧资料。'
      else
        '请开始新的学习主题，不沿用之前的材料和题目。',
      if (subject.isNotEmpty) '本次主题是「$subject」。',
      if (trace)
        '请做一个交互推演，让我逐步观察变化、先猜再揭晓，并能切换输入对比。'
      else if (quiz)
        '请出一组 5 道单选随堂测试题，逐题作答后再展示答案和解析。'
      else
        '请生成互动复习课程，分成 3 课。每课先讲要点，举一个例子，再给 2 道带解析的随堂测试题。',
    ].join();
    Navigator.pop(context, prompt);
  }

  Future<void> open(StudyItem item) async {
    final draft = await Navigator.push(
      context,
      aiRoute<String>(
        context,
        (_) => StudyOutline(item, temporary: widget.temporary),
      ),
    );
    if (mounted && draft != null) {
      Navigator.pop(context, (StudyIntent.quote, draft));
    }
  }

  Future<void> sample() async {
    setState(() => loading = true);
    try {
      final item = await widget.sample();
      if (mounted) await open(item);
    } catch (_) {
      if (mounted) showDockToast(context, '无法读取本机进度，请重试');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final hint = _hint(context);
    final scheme = Theme.of(context).colorScheme;
    void settings() => Navigator.pop(context, StudyAction.settings);
    return _StudyPage(
      '互动复习',
      action: widget.configured
          ? (icon: AiIcons.gear, label: 'AI 设置', onTap: settings)
          : null,
      body: ListView.builder(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(22, 26, 22, 40),
        itemCount: widget.items.length + 2,
        itemBuilder: (context, i) {
          if (i == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('今天想学什么？', style: _heading),
                const SizedBox(height: 18),
                if (!widget.configured)
                  _StudyRow(
                    '设置 AI 接口',
                    '连接模型后，可按主题或资料学习。',
                    settings,
                    icon: AiIcons.server,
                  )
                else if (!widget.visualization)
                  _StudyRow(
                    '开启可视化',
                    '开启后可生成互动课程，也可以在对话中用文字学习。',
                    settings,
                    icon: AiIcons.gear,
                  )
                else ...[
                  TextField(
                    controller: topic,
                    minLines: 2,
                    maxLines: 5,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => create(),
                    style: const TextStyle(fontSize: 16, height: 1.55),
                    decoration: InputDecoration(
                      hintText: widget.attached
                          ? '想复习资料里的哪一部分？（选填）'
                          : '输入主题，例如叙述视角',
                      hintMaxLines: 2,
                      hintStyle: TextStyle(color: ios.secondary),
                      filled: true,
                      fillColor: ios.dark
                          ? ios.cell
                          : scheme.onSurface.withValues(alpha: .045),
                      contentPadding: const EdgeInsets.all(17),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(20),
                        borderSide: BorderSide.none,
                      ),
                    ),
                    onChanged: (_) {
                      if (error != null) setState(() => error = null);
                    },
                  ),
                  if (error case final message?)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          message,
                          style: hint.copyWith(color: scheme.error),
                        ),
                      ),
                    ),
                  const SizedBox(height: 14),
                  StudyActions(
                    StudyButton('生成互动课程', create, primary: true),
                    StudyButton(
                      '只出随堂测试',
                      () => create(quiz: true),
                      muted: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    widget.attached ? '使用本次附件，确认草稿后再发送。' : '先生成对话草稿，确认后再发送。',
                    style: hint.copyWith(fontSize: 13),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 18),
                  _StudyRow(
                    '交互推演',
                    '逐步观察变化，先猜再揭晓',
                    () => create(trace: true),
                    icon: AiIcons.chart,
                  ),
                  if (!widget.attached) ...[
                    _StudyRow(
                      '用学习资料开始',
                      '选择讲义或题库，按内容出题',
                      () => Navigator.pop(context, (
                        StudyAction.attach,
                        topic.text.trim(),
                      )),
                      icon: AiIcons.folder,
                    ),
                  ],
                ],
              ],
            );
          }
          final demo = i > widget.items.length;
          final heading = demo ? '离线示例' : '本次对话';
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (demo || i == 1) ...[
                Divider(height: 36, thickness: .6, color: ios.separator),
                Text(heading, style: _section),
                const SizedBox(height: 4),
              ] else
                Divider(
                  height: 1,
                  indent: 36,
                  thickness: .6,
                  color: ios.separator,
                ),
              if (demo) ...[
                _StudyRow(
                  sampleCourse.title,
                  '6 课 · 互动实验与 48 道练习',
                  sample,
                  icon: AiIcons.book,
                  loading: loading,
                ),
                Divider(
                  height: 1,
                  indent: 36,
                  thickness: .6,
                  color: ios.separator,
                ),
                _StudyRow(
                  'Dijkstra 最短路径',
                  '调整边权，猜下一个确定的点',
                  () => openDijkstraLab(context),
                  icon: AiIcons.swap,
                ),
              ] else
                course(widget.items[i - 1]),
            ],
          );
        },
      ),
    );
  }

  Widget course(StudyItem item) => ListenableBuilder(
    listenable: item.book,
    builder: (context, _) => _StudyRow(
      item.book.course.title,
      '${item.book.completed}/${item.book.chapters.length} 课 · ${item.origin}',
      () => open(item),
      icon: AiIcons.book,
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
          final picked = book.chapters.fold(0, (n, c) => n + c.picks.length);
          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 19, 20, 40),
            children: [
              Text(book.course.title, style: _heading),
              const SizedBox(height: 7),
              Text(
                identical(book.course, sampleCourse)
                    ? '离线实验课，每课含一个实验和 8 道练习。'
                    : item.origin,
                style: hint,
              ),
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
                temporary ? '临时对话只在本次保留进度。' : '答完一课自动勾选，手动勾选不影响成绩。',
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

  @override
  State<StudyReader> createState() => _StudyReaderState();
}

class _StudyReaderState extends State<StudyReader> {
  late int index = widget.initial;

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
                StudyButton('复习清单', widget.outline),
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
          if (previous != null && previous.finished) ...[
            if (previous.mistakes.isEmpty)
              Text('上一课${previous.result}', style: muted)
            else
              IosDisclosure(
                title: '上一课 · ${previous.mistakes.length} 个易错点',
                child: Text(
                  [
                    for (final m in previous.mistakes)
                      '${previous.lesson.questions[m].question}\n${previous.lesson.questions[m].explanation}',
                  ].join('\n\n'),
                  style: const TextStyle(height: 1.55),
                ),
              ),
            const SizedBox(height: 12),
          ],
          Text(
            lesson.title,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 22,
              height: 1.35,
            ),
          ),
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
            next: advance,
            draft: widget.draft,
            bottomInset: widget.bottomInset,
            nextLabel: last ? '查看课程复盘' : '带成绩进入第 ${index + 2} 课',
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
