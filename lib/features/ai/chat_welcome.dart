part of 'assistant.dart';

extension _ChatWelcome on _AssistantState {
  void _selectSuggestion(AiSkill skill) {
    _suggestion = input.text;
    _draftSkill = skill;
  }

  // ───────────────────────── 空态 ─────────────────────────

  int remainingToday() {
    final day = schoolToday();
    final week = teachingWeekOf(term, day);
    if (week == null) return 0;
    final now = DateTime.now().toUtc().add(const Duration(hours: 8));
    final clock =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    final periods = term.periodsOn(day);
    return term.blocks.where((c) {
      if (c.weekday != day.weekday || !c.isActiveInWeek(week)) return false;
      final end =
          term.customClock(c)?.$2 ??
          periods.ends.elementAtOrNull(c.endSection - 1);
      return end == null || end.compareTo(clock) > 0;
    }).length;
  }

  String greeting() {
    final hour = DateTime.now().toUtc().add(const Duration(hours: 8)).hour;
    final hello = hour < 5
        ? '夜深了'
        : hour < 11
        ? '早上好'
        : hour < 13
        ? '中午好'
        : hour < 18
        ? '下午好'
        : '晚上好';
    if (!external && term.blocks.isEmpty && term.exams.isEmpty) {
      return '今天想学点什么？';
    }
    final n = remainingToday();
    return '$hello，${n > 0 ? '今天还有 $n 节课' : '今天没课了'}';
  }

  /// 今天还没上完的下一节课：「14:50 大学英语听说」。
  String? nextClass() {
    final day = calendarDate(schoolToday());
    final date = DateTime.parse(day);
    final week = teachingWeekOf(term, date);
    if (week == null) return null;
    final now = DateTime.now().toUtc().add(const Duration(hours: 8));
    final clock =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    final periods = term.periodsOn(date);
    (String, String)? best;
    for (final c in term.blocks) {
      if (c.weekday != date.weekday || !c.isActiveInWeek(week)) continue;
      final start =
          term.customClock(c)?.$1 ??
          periods.starts.elementAtOrNull(c.startSection - 1);
      if (start == null || start.compareTo(clock) <= 0) continue;
      if (best == null || start.compareTo(best.$1) < 0) best = (start, c.name);
    }
    return best == null ? null : '${best.$1} ${best.$2}';
  }

  /// 最近一场考试；没有待考就不显示，免得和标题重复说课表名。
  String? examLine() {
    final today = calendarDate(schoolToday());
    final next = term.exams.where((e) => e.date.compareTo(today) >= 0).toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    if (next.isEmpty) return null;
    final e = next.first;
    final days = DateTime.parse(
      e.date,
    ).difference(DateTime.parse(today)).inDays;
    const week = ['一', '二', '三', '四', '五', '六', '日'];
    final when = days == 0
        ? '今天'
        : days == 1
        ? '明天'
        : '周${week[DateTime.parse(e.date).weekday - 1]}';
    return '$when有 ${e.name} 考试${days > 1 ? ' · 还有 $days 天' : ''}';
  }

  bool get _welcomeIdle => input.text.trim().isEmpty && _shown.isEmpty;

  // 立绘页收起键盘后也可能仍有编辑中的草稿。
  List<(AiIcons, String, VoidCallback)> _suggestions() {
    if (!_welcomeIdle) return const [];
    final next = nextClass();
    return _welcomeItems(next, next == null ? examLine() : null);
  }

  List<(AiIcons, String, VoidCallback)> _welcomeItems(
    String? next,
    String? exam,
  ) {
    return external
        ? [
            (AiIcons.edit, '复制课表提示词', copyPrompt),
            if (aiBuiltinEnabled) (AiIcons.book, '复习', reviewInChat),
            if (aiBuiltinEnabled) (AiIcons.server, '设置 AI 接口', settings),
            if (!aiBuiltinEnabled) (AiIcons.import, '粘贴外部 AI 的回复', beginTyping),
          ]
        : [
            (
              AiIcons.image,
              '识别课表截图或通知',
              () {
                input.text = '请识别图片中的课程和考试，整理为待确认的变动。';
                _selectSuggestion(AiSkill.scan);
                attach();
              },
            ),
            if (aiBuiltinEnabled) (AiIcons.book, '复习', reviewInChat),
            if (next == null && exam == null)
              (
                AiIcons.clock,
                '找出下周的空闲时间',
                () {
                  input.text = '下周有哪些至少连续两小时的空闲时间？';
                  _selectSuggestion(AiSkill.freeTime);
                  beginTyping();
                },
              ),
            if (next != null)
              (
                AiIcons.swap,
                '按通知调整课程',
                () {
                  input.text = '我收到一条调课通知：';
                  _selectSuggestion(AiSkill.adjust);
                  beginTyping();
                },
              ),
            if (exam != null)
              (
                AiIcons.exam,
                '按考试安排复习计划',
                () {
                  input.text = '查询未来两周的考试和空闲时间，生成一份可交互的 HTML 复习计划。';
                  _selectSuggestion(AiSkill.study);
                  beginTyping();
                },
              ),
          ];
  }

  Widget welcome(EdgeInsets pad) {
    final ios = IosColors.of(context);
    if (aiBuiltinEnabled && incognito) {
      return Center(
        child: SingleChildScrollView(
          padding: pad,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '临时对话',
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.3,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                session.temporaryPersonalization
                    ? '可以参考记忆和旧对话。\n这次的内容不保存，也不会记住。'
                    : '不使用记忆和旧对话。\n这次的内容不保存，也不会记住。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14.5,
                  height: 1.6,
                  color: ios.secondary,
                ),
              ),
            ],
          ),
        ),
      );
    }
    final next = nextClass();
    final exam = next == null ? examLine() : null;
    final suggestions = _welcomeItems(next, exam);
    // 让视口在布局阶段分配空白，避免随键盘高度逐帧重建问候语和建议项。
    return CustomScrollView(
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Padding(
            padding: pad,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Spacer(flex: 3),
                AiRise(
                  key: ValueKey('greet-${session.id}'),
                  child: Text(
                    greeting(),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -.2,
                    ),
                  ),
                ),
                if (next != null || exam != null) ...[
                  const SizedBox(height: 12),
                  Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: ios.fill,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text.rich(
                        TextSpan(
                          style: TextStyle(
                            fontSize: 12.5,
                            color: ios.secondary,
                          ),
                          children: [
                            TextSpan(text: next != null ? '下一节  ' : ''),
                            TextSpan(
                              text: next ?? exam,
                              style: TextStyle(
                                color: ink,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
                const Spacer(flex: 4),
                // 打字时问候语留在原处，建议项随输入卡展开淡出，
                // 不会在输入卡上沿被切掉一半。只重建这一段的透明度和位移。
                AnimatedBuilder(
                  animation: Listenable.merge([_composerMotion, input]),
                  builder: (context, child) {
                    if (!_welcomeIdle) {
                      return const SizedBox.shrink();
                    }
                    final t = docked ? _shape.value : 0.0;
                    final fade = 1 - const Interval(0, .5).transform(t);
                    return IgnorePointer(
                      ignoring: t > .5,
                      child: Opacity(
                        key: const ValueKey('guga-welcome-suggestions'),
                        opacity: fade,
                        child: Transform.translate(
                          offset: Offset(0, 8 * (1 - fade)),
                          child: child,
                        ),
                      ),
                    );
                  },
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final (i, (icon, label, onTap))
                          in suggestions.indexed)
                        AiRise(
                          key: ValueKey('sug-${session.id}-$i'),
                          delay: Duration(milliseconds: 60 + 40 * i),
                          child: AiPressable(
                            scale: .985,
                            onTap: busy ? null : onTap,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 10,
                              ),
                              child: Row(
                                children: [
                                  AiIcon(
                                    icon,
                                    size: 21,
                                    color: ink.withValues(alpha: .8),
                                  ),
                                  const SizedBox(width: 15),
                                  Expanded(
                                    child: Text(
                                      label,
                                      style: const TextStyle(fontSize: 16),
                                    ),
                                  ),
                                ],
                              ),
                            ),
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
    );
  }
}
