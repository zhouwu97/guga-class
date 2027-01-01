part of 'assistant.dart';

/// 立绘小咕嘎面对面说话的部分：她说哪一句、身前放什么卡片、常驻的输入框。
extension _PetFacing on _AssistantState {
  /// 这一轮她嘴上说的和要放进卡片的。
  Spoken get _saying => Spoken.of(withoutPayload(_turn?.reply.saying ?? ''));

  Data? get _petLast {
    final last = session.messages.lastOrNull;
    return last?['role'] == 'assistant' ? last : null;
  }

  /// 有事等用户处理，说过的话不能自己收起来。
  bool _petHolds(Data m) =>
      m['failed'] == true ||
      m['error'] != null ||
      pending.containsKey(m) ||
      (_confirmations[m]?.isNotEmpty ?? false);

  Spoken _petSaid(Data m) {
    final whole = '${m['content']}', from = m['saidFrom'];
    final text = from is int && from > 0 && from < whole.length
        ? whole.substring(from)
        : whole;
    final said = Spoken.of(
      aiBuiltinEnabled
          ? visibleReply(withoutPayload(text))
          : withoutPayload(text),
    );
    if (said.words.isNotEmpty) return said;
    return Spoken(
      pending.containsKey(m)
          ? '帮你理好了，看一下对不对。'
          : said.detail.isEmpty && m['lesson'] == null
          ? '好了。'
          : '写在卡片里了，点开看看。',
      said.detail,
    );
  }

  /// 说完停一会儿收起，留「再看刚才那句」。话越长停得越久。
  void _restWords(Data? message) {
    if (identical(message, _petShown) && _petHush?.isActive == true) return;
    _petHush?.cancel();
    _petHush = null;
    _petShown = message;
    if (message == null ||
        message == _petHidden ||
        !widget.active ||
        _petHolds(message) ||
        MediaQuery.accessibleNavigationOf(context)) {
      return;
    }
    final said = _petSaid(message);
    final chars = said.words.runes.length + said.detail.length.clamp(0, 180);
    _petHush = Timer(Duration(milliseconds: 9000 + chars * 60), () {
      if (!mounted || _turn != null || _petOpen.value) return;
      _hideWords(message);
    });
  }

  /// 打开完整对话，[seek] 为真时停在刚才那条回答的开头。
  void _openLog({bool seek = false}) {
    _petSeek = seek;
    _petOpen.value = true;
  }

  /// 抽屉刚挂上列表：先到末尾，要定位时再退回那条回答的开头。
  void _revealLog() {
    final seek = _petSeek;
    _petSeek = false;
    if (!scroll.hasClients) return;
    _jumpTo(scroll.position.maxScrollExtent);
    if (!seek) {
      _preferBottom = true;
      _pausedFollow = false;
      return bottom(force: true);
    }
    _pausedFollow = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        final box = _petAnswer.currentContext?.findRenderObject();
        if (!mounted || !scroll.hasClients || box is! RenderBox) return;
        final port = RenderAbstractViewport.maybeOf(box);
        if (port == null || !box.attached) return;
        _jumpTo(port.getOffsetToReveal(box, 0).offset - 38);
        _updateEdges();
      })
      ..ensureVisualUpdate();
  }

  /// 首页她开口说的第一句。
  String _petHello() {
    if (external) return '还没接上 AI 服务。先设置接口，或者把别处的回复粘给我。';
    final hello = greeting();
    if (term.blocks.isEmpty && term.exams.isEmpty) return hello;
    final next = nextClass();
    if (next != null) return '$hello，下节 $next。';
    if (remainingToday() > 0) return '$hello。';
    final day = schoolToday().add(const Duration(days: 1));
    final week = teachingWeekOf(term, day);
    final lessons = [
      if (week != null)
        for (final c in term.blocks)
          if (c.weekday == day.weekday && c.isActiveInWeek(week))
            term.customClock(c)?.$1 ??
                term.periodsOn(day).starts.elementAtOrNull(c.startSection - 1),
    ].nonNulls.toList()..sort();
    if (lessons.isNotEmpty) {
      return '${hello.split('，').first}，明天有 ${lessons.length} 节课，'
          '第一节 ${lessons.first}。';
    }
    final exam = examLine();
    return exam == null ? '$hello。' : '$hello，$exam。';
  }

  /// 用户刚说的话，她开口后收起。
  String _askedNow() {
    if (_turn?.sent != true) return '';
    for (final m in session.messages.reversed) {
      if (m.containsKey('continues') || m['role'] != 'user') continue;
      final text = originalInput(m).trim();
      return text.isEmpty && m['hasImages'] == true ? '［图片］' : text;
    }
    return '';
  }

  /// 她身前的全部内容，自下而上叠在输入框上方。
  Widget _petTalk(Widget grip) {
    if (_turn != null) {
      return ListenableBuilder(
        listenable: Listenable.merge([live, ?_foreground?.ask, store]),
        builder: (context, _) {
          final speech = _turn?.reply.speech;
          final said = Spoken.of(withoutPayload(speech?.text ?? ''));
          final ask = _foreground?.ask.value;
          final running = live.value.processSteps.any(
            (s) => !s.thought && s.status == StepStatus.running,
          );
          final title = Spoken.titleOf(said.detail);
          return PetTalk(
            grip: grip,
            question: said.words.isEmpty ? _askedNow() : '',
            words: said.words,
            studyWait: said.detail.isEmpty ? speech?.studyWait : null,
            doing: said.words.isEmpty && said.detail.isEmpty || running
                ? _petTask
                : '',
            onWords: () => _openLog(seek: true),
            cards: ask == null && said.detail.isEmpty
                ? null
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    spacing: 8,
                    children: [
                      if (said.detail.isNotEmpty) _detailCard(title, '正在写…'),
                      if (ask != null)
                        PetCard(
                          child: ask.plan == null
                              ? proposal(null, ask, true)
                              : planProposal(ask.plan!, ask, true),
                        ),
                    ],
                  ),
          );
        },
      );
    }
    final stopped = _stopped?.sessionId == session.id ? _stopped : null;
    if (stopped != null) {
      final said = Spoken.of(visibleReply(withoutPayload(stopped.partial)));
      final title = Spoken.titleOf(said.detail);
      return PetTalk(
        grip: grip,
        words: composing
            ? ''
            : said.words.isEmpty
            ? stopped.reason ?? '好，先停在这里。'
            : said.words,
        onWords: () => _openLog(seek: true),
        cards: composing
            ? null
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  if (said.detail.isNotEmpty) _detailCard(title, '停在一半了'),
                  if (!external)
                    PetCard(
                      padding: const EdgeInsets.fromLTRB(18, 4, 8, 4),
                      child: _noteRow('已停止', [
                        TextButton(
                          onPressed: saving || _preparing
                              ? null
                              : () => _resendStopped(stopped),
                          child: const Text('重新发送'),
                        ),
                      ]),
                    ),
                ],
              ),
      );
    }
    final last = _petLast;
    if (last == null) {
      final home = session.messages.isEmpty;
      return PetTalk(
        grip: home ? const SizedBox.shrink() : grip,
        words: home && !composing ? _petHello() : '',
        cards: home && !composing ? _petIdeas() : null,
        onAgain: home || composing ? null : _openLog,
      );
    }
    final hidden =
        !_petHolds(last) && (composing || identical(last, _petHidden));
    if (hidden) {
      return PetTalk(
        grip: grip,
        onAgain: composing ? null : () => _showWords(last),
      );
    }
    final said = _petSaid(last);
    return PetTalk(
      grip: grip,
      words: said.words,
      onWords: () => _openLog(seek: true),
      cards: _petCards(last, said),
    );
  }

  /// 回答附带的内容：正文、确认、写入结果、记忆、出错时能做的事。
  Widget? _petCards(Data m, Spoken said) {
    final i = session.messages.length - 1;
    final sources = m['webSources'] is List
        ? (m['webSources'] as List).length
        : 0;
    final failed = m['failed'] == true || m['error'] != null;
    final lesson = aiBuiltinEnabled
        ? LearningExample.stored(m['lesson'])
        : null;
    final waiting = pending.containsKey(m);
    final status = waiting ? null : m['status'] as String?;
    final cards = [
      if (said.detail.isNotEmpty || lesson != null || sources > 0)
        if (said.detail.isNotEmpty &&
            Spoken.fits(said.detail) &&
            lesson == null &&
            sources == 0)
          PetCard(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
            child: Answer(
              said.detail,
              uiLanguage: savedUiLanguage(m['uiLanguage']),
              term: m['localFigures'] == false ? null : term,
              capabilities: capabilityPolicy,
            ),
          )
        else
          _detailCard(
            lesson != null
                ? '互动讲解'
                : said.detail.isEmpty
                ? '参考来源'
                : Spoken.titleOf(said.detail),
            [if (sources > 0) '$sources 个来源', '点开看完整内容'].join(' · '),
          ),
      if (waiting) PetCard(child: proposal(m, null, true)),
      if (status != null)
        PetCard(
          padding: const EdgeInsets.fromLTRB(18, 4, 8, 4),
          child: _noteRow(
            status == pendingOperationStatus ? '原提案已过期，请重新生成' : status,
            _undoButtons(m),
            done: status.startsWith('已应用'),
            detail: status == '已撤销' || m['applied'] is! List
                ? ''
                : (m['applied'] as List).join('\n'),
          ),
        ),
      if (aiBuiltinEnabled)
        for (final action
            in _confirmations[m] ?? const <PendingMemoryConfirmation>[])
          _memoryAsk(m, action),
      for (final n in savedMemories[m] ?? const <SavedMemoryNotice>[])
        MemorySavedCard(
          notice: n,
          onEdit: () => editSavedMemory(n),
          onUndo: () => undoSavedMemory(n),
        ),
      if (failed)
        if (_retryButtons(i, m) case final buttons when buttons.isNotEmpty)
          PetCard(
            padding: const EdgeInsets.fromLTRB(18, 4, 8, 4),
            child: _noteRow(m['error'] as String? ?? '没答完', buttons),
          ),
      if (!external && tokens > _contextWindow * .75)
        Center(child: _contextHint()),
    ];
    return cards.isEmpty
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: cards,
          );
  }

  Widget _detailCard(String title, String note) {
    final ios = IosColors.of(context);
    return PetCard(
      key: const ValueKey('guga-pet-detail'),
      onTap: () => _openLog(seek: true),
      padding: const EdgeInsets.fromLTRB(20, 13, 14, 13),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title.isEmpty ? '详细内容' : title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    height: 1.4,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  note,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.5,
                    color: ios.secondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Icon(Icons.chevron_right_rounded, size: 22, color: ios.secondary),
        ],
      ),
    );
  }

  Widget _noteRow(
    String text,
    List<Widget> buttons, {
    bool done = false,
    String detail = '',
  }) {
    final ios = IosColors.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Row(
        children: [
          if (done) ...[
            const Icon(
              Icons.check_circle_rounded,
              size: 18,
              color: Color(0xff1f8f3f),
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text, style: const TextStyle(fontSize: 15, height: 1.5)),
                if (detail.isNotEmpty)
                  Text(
                    detail,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.5,
                      color: ios.secondary,
                    ),
                  ),
              ],
            ),
          ),
          ...buttons,
        ],
      ),
    );
  }

  /// 首页的建议，横着排，直接浮在她身前。
  Widget _petIdeas() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    clipBehavior: Clip.none,
    child: Row(
      spacing: 8,
      children: [
        for (final (_, label, onTap) in _suggestions())
          AiPressable(
            scale: .97,
            onTap: busy ? null : onTap,
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
              decoration: PetCard.decoration(context, 22),
              child: Text(label, style: const TextStyle(fontSize: 14)),
            ),
          ),
      ],
    ),
  );

  /// 她在场时常驻的输入框：不和标签栏互相切换，键盘弹起时贴住键盘。
  Widget _petComposer({required bool small}) {
    final hasModel = endpoint != null;
    final expanded = hasModel && composing;
    final compact = hasModel && !expanded;
    return TextFieldTapRegion(
      key: const ValueKey('guga-composer-region'),
      child: DecoratedBox(
        decoration: PetCard.decoration(context, 26),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_items.isNotEmpty) attachments(),
              if (_savable.isNotEmpty) _saveRow(IosColors.of(context)),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (!expanded) ...[
                    const SizedBox(width: 4),
                    TapRegion(
                      groupId: _menuRegion,
                      child: AiPressable(
                        tooltip: '添加附件',
                        onTap: busy ? null : attach,
                        child: SizedBox(
                          width: 44,
                          height: 52,
                          child: Center(
                            child: AnimatedRotation(
                              turns: _photosOpen ? .125 : 0,
                              duration: const Duration(milliseconds: 220),
                              curve: Curves.easeOutBack,
                              child: AiIcon(AiIcons.plus, size: 22, color: ink),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  Expanded(
                    key: const ValueKey('pet-draft'),
                    flex: 5,
                    child: Padding(
                      padding: expanded
                          ? const EdgeInsets.fromLTRB(18, 14, 18, 0)
                          : const EdgeInsets.symmetric(vertical: 14),
                      child: _inputField(
                        key: const ValueKey('guga-ai-input'),
                        // 首次聚焦时键盘沿用收起状态的输入类型，始终允许换行。
                        maxLines: compact || small ? 2 : 4,
                        hint: external
                            ? '粘贴 AI 回复…'
                            : compact
                            ? '问问课表'
                            : '和小咕嘎说点什么',
                      ),
                    ),
                  ),
                  if (!expanded) ...[
                    if (hasModel)
                      Expanded(
                        flex: 6,
                        child: SizedBox(
                          height: 52,
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: effortChip(context),
                          ),
                        ),
                      ),
                    const SizedBox(width: 6),
                    SizedBox(height: 52, child: Center(child: sendButton())),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
              if (expanded) _composerTools(IosColors.of(context), small: small),
            ],
          ),
        ),
      ),
    );
  }
}
