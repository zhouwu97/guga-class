part of 'assistant.dart';

extension _MessageView on _AssistantState {
  // ───────────────────────── 消息 ─────────────────────────

  // 仅旧版本写入过 lesson 元数据。新回复统一经 Answer 在原围栏处渲染。
  Widget _storedLessonCard(LearningExample lesson, int index) => Padding(
    key: ValueKey('lesson-$index-${lesson.name}'),
    padding: const EdgeInsets.only(bottom: 12),
    child: replayLesson(
      lesson,
      GugaUiStateRegistry.scopeKey(
        workspaceId: termId,
        sessionId: session.id,
        messageId: 'm$index',
        cardId: 'lesson-${lesson.name}',
      ),
      activeUiRegistry,
    ),
  );

  String _displayReply(int index, Data message, String text) {
    final body = visibleReply(withoutPayload(text));
    if (!isReadOnlyReplay(message) || index == 0 || !body.contains('```')) {
      return body;
    }
    return ReplayDecoder().replayDrawings(body);
  }

  Widget _stoppedEntry(StoppedTurn stopped) {
    final ios = IosColors.of(context);
    final partial = stopped.partial.isEmpty
        ? ''
        : (aiBuiltinEnabled
              ? visibleReply(withoutPayload(stopped.partial))
              : withoutPayload(stopped.partial));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        UserMessage(
          key: ObjectKey(stopped),
          text: stopped.text,
          sentAt: stopped.sentAt,
          images: stopped.images,
          loadImage: _image,
          onEdit: saving || external ? null : () => _editStopped(stopped),
        ),
        const SizedBox(height: 6),
        if (stopped.process case final record?) _savedProcess(record, null),
        if (partial.isNotEmpty) ...[
          Answer(
            partial,
            uiLanguage: stopped.uiLanguage,
            visualization: stopped.visualization,
            temporary: incognito,
            images: stopped.figureImages,
            stopped: true,
            studyTailRemoved:
                session.messages.lastOrNull?['studyTailRemoved'] == true,
            studyBuilder:
                aiBuiltinEnabled &&
                    _replacesStopped(stopped) &&
                    session.messages.last['content'] == stopped.partial
                ? (body, index) =>
                      _studyReader(session.messages.length - 1, body, index)
                : null,
            toolSteps: stopped.toolSteps,
            sources: stopped.sources,
            verifiedLinks: stopped.sources.isEmpty
                ? null
                : _verifiedLinks(stopped.sources),
            term: stopped.localFigures ? term : null,
            capabilities: capabilityPolicy,
          ),
          const SizedBox(height: 6),
        ],
        if (stopped.process?['applicationNote'] case final String note)
          Text(
            '应用说明：$note',
            style: TextStyle(fontSize: 13, color: ios.secondary),
          ),
        if (stopped.reason case final reason? when reason != '已停止')
          Text(reason, style: TextStyle(fontSize: 13, color: ios.secondary)),
        Row(
          children: [
            Icon(Icons.stop_circle_outlined, size: 15, color: ios.secondary),
            const SizedBox(width: 6),
            if (stopped.process == null)
              Text('已停止', style: TextStyle(fontSize: 13, color: ios.secondary)),
            if (partial.isNotEmpty)
              IconButton(
                tooltip: '复制回答',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.copy_rounded, size: 17, color: ios.secondary),
                onPressed: () => Clipboard.setData(
                  ClipboardData(
                    text: aiBuiltinEnabled
                        ? copyableReply(
                            partial,
                            uiLanguage: stopped.uiLanguage,
                            sources: stopped.sources,
                            applicationNote:
                                stopped.process?['applicationNote'] as String?,
                          )
                        : withoutDataFigures(partial),
                  ),
                ),
              ),
            if (!external) ...[
              const SizedBox(width: 4),
              TextButton(
                onPressed: saving || _preparing
                    ? null
                    : () => _resendStopped(stopped),
                child: const Text('重新发送'),
              ),
            ],
          ],
        ),
        const SizedBox(height: 14),
      ],
    );
  }

  // 围栏先闭合时即可交互。流式内容和最终气泡共用本轮的控件读数。
  ({GugaUiStateRegistry registry, String scope})? _figureControls(
    String? messageId,
  ) {
    if (!aiBuiltinEnabled || messageId == null) {
      return null;
    }
    return (
      registry: activeUiRegistry,
      scope: GugaUiStateRegistry.scopeKey(
        workspaceId: termId,
        sessionId: session.id,
        messageId: messageId,
        cardId: 'guga',
      ),
    );
  }

  // 只定位本次勾选并已写入的考试。撤销、换课表或再次编辑后不沿用旧日期。
  DateTime? _appliedExamDay(Data message) {
    DateTime? first;
    for (final item in checked[message] ?? const <AiChange>{}) {
      final day = item.exam?.parsedDate;
      if (item.deleting || day == null || teachingWeekOf(term, day) == null) {
        continue;
      }
      if (first == null || day.isBefore(first)) first = day;
    }
    return first;
  }

  /// 刚写入课表的回答：查看和撤销。
  List<Widget> _undoButtons(Data m) =>
      undo?.message == m && undo?.revision == store.revision
      ? [
          if (widget.onOpenSchedule != null)
            if (_appliedExamDay(m) case final day?)
              TextButton(
                onPressed: busy ? null : () => widget.onOpenSchedule!(day),
                child: const Text('在课表查看'),
              ),
          TextButton(onPressed: busy ? null : revert, child: const Text('撤销')),
        ]
      : const [];

  /// 没答完或格式不对时能做的事，只给最后一条。
  List<Widget> _retryButtons(int i, Data m) => [
    if (!external &&
        i == session.messages.length - 1 &&
        i > session.historyFrom &&
        m['failed'] == true &&
        canRetryAnswer(session, m))
      TextButton(
        onPressed: busy ? null : () => request(retryExplanation: m),
        child: const Text('重试回答'),
      )
    else if (!external &&
        LimitStop.read(m) == null &&
        (i < 1 || !session.messages[i - 1].containsKey('continues')) &&
        i == session.messages.length - 1 &&
        (m['failed'] == true || m['error'] != null))
      TextButton(
        onPressed: busy
            ? null
            : () {
                if (m['failed'] == true && i > 0) {
                  _restoreInput(session.messages[i - 1]);
                } else {
                  input.text = '请修正 JSON：${m["error"]}';
                }
              },
        child: Text(m['failed'] == true ? '恢复输入' : '修正格式'),
      ),
  ];

  Widget _limitProgress(int index, Data message, Data stop) {
    final rows = session.messages;
    if (index > 0 && StudyQuote.sentExplanation(rows[index - 1])) {
      return const SizedBox.shrink();
    }
    final last = index == rows.length - 1;
    final followed = !last && rows[index + 1]['continues'] == message['runId'];
    final running = followed && index == rows.length - 2 && _turn != null;
    if (!last && !followed || last && index < session.historyFrom + 1) {
      return const SizedBox.shrink();
    }
    return LimitProgress(
      tasks: AgentActions.readSteps(message['taskSteps']) ?? const [],
      running: running,
      history: !last && !running,
      changed: last && stop['schedule'] != LimitStop.fingerprint(term),
      onContinue: busy || external
          ? null
          : () => request(continueFrom: message),
    );
  }

  Widget message(int i) {
    final m = session.messages[i];
    if (aiBuiltinEnabled && m['role'] == 'user' && m.containsKey('continues')) {
      return const SizedBox.shrink();
    }
    final language = savedUiLanguage(m['uiLanguage']);
    final user = m['role'] == 'user';
    final steps = m['toolSteps'] is List ? m['toolSteps'] as List : const [];
    final researched = m['agentSearch'] == true && m['webSources'] is List;
    final canFollowUp =
        m['agentSearch'] != true &&
        m['webQuery'] != true &&
        m['interrupted'] != true &&
        m['stopped'] != true &&
        _messageCanAct(m, i);
    final String text = m['content'];
    final ios = IosColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final small = TextStyle(color: ios.secondary, fontSize: 13);
    return Column(
      key: !user && i == session.messages.length - 1 && _turn == null
          ? _petAnswer
          : null,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (user)
          UserMessage(
            key: ObjectKey(m),
            text: originalInput(m),
            pdfScope: pdfScopeLabel(m),
            sentAt: m['sentAt'] is int ? m['sentAt'] as int : null,
            images: messageImages(m),
            loadImage: _image,
            onEdit: saving || external || StudyQuote.sentExplanation(m)
                ? null
                : () => editMessage(i),
            onResend: saving || external || StudyQuote.sentExplanation(m)
                ? null
                : () => resendMessage(i),
          )
        else ...[
          process(i, m),
          if (aiBuiltinEnabled)
            if (LearningExample.stored(m['lesson']) case final lesson?)
              _storedLessonCard(lesson, i),
          if (aiBuiltinEnabled && !researched && m['webSources'] is List)
            SearchReply(text, m['webSources'] as List)
          else
            Answer(
              aiBuiltinEnabled
                  ? _displayReply(i, m, text)
                  : withoutPayload(text),
              uiLanguage: language,
              visualization: m['visualization'] != false,
              studyTailRemoved: m['studyTailRemoved'] == true,
              studyBuilder: aiBuiltinEnabled
                  ? (body, index) => _studyReader(i, body, index)
                  : null,
              traceBuilder: aiBuiltinEnabled
                  ? (body, index) => _traceReader(i, body, index)
                  : null,
              question: switch (session.questionOf(m['runId'])) {
                final result? => QuestionCard.history(
                  result,
                  stopped: m['stopped'] == true,
                ),
                null => null,
              },
              toolSteps: steps,
              sources: researched ? m['webSources'] as List : const [],
              firstFigureKey: i == session.messages.length - 1 && _turn == null
                  ? _finishedFigure
                  : null,
              figureControls: _figureControls(m['runId'] as String? ?? 'm$i'),
              term: m['localFigures'] == false ? null : term,
              capabilities: capabilityPolicy,
              verifiedLinks: researched || m['webQuery'] == true
                  ? _verifiedLinks(m['webSources'] ?? const [])
                  : null,
              cardBuilder: aiBuiltinEnabled
                  ? (body, fallback) =>
                        _nativeCard(body, fallback, message: m, index: i)
                  : null,
              temporary: incognito,
              images: FigureImages.approved(m['figureImages']),
              stopped: m['stopped'] == true || m['interrupted'] == true,
              figureNumber: (source) =>
                  TurnHistory.figureNumber(session, i, source),
              onDraftPrompt: canFollowUp
                  ? (value, index, source) => _draftFromReplay(
                      m,
                      i,
                      value,
                      figure: (index: index, source: source),
                    )
                  : null,
              uiBuilder: aiBuiltinEnabled && isReadOnlyReplay(m)
                  ? (body, blockIndex, blockStreaming, fallback) =>
                        replayFigure(
                          body: body,
                          scope: GugaUiStateRegistry.scopeKey(
                            workspaceId: termId,
                            sessionId: session.id,
                            messageId: 'm$i',
                            cardId: 'ui$blockIndex',
                          ),
                          registry: activeUiRegistry,
                          cards: replayCards,
                          draft: !canFollowUp
                              ? null
                              : (value) => _draftFromReplay(m, i, value),
                          fallback: fallback,
                          term: term,
                          capabilities: capabilityPolicy,
                        )
                  : null,
            ),
          if (aiBuiltinEnabled)
            if (LimitStop.read(m) case final stop?) _limitProgress(i, m, stop),
          if (aiBuiltinEnabled && researched && steps.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: SearchReply('', m['webSources'] as List),
            ),
          if (aiBuiltinEnabled &&
              m['failed'] != true &&
              m['lesson'] == LearningExample.paths.name)
            StairsCheck(
              choice: _answers[m],
              onSelect: (n) {
                setState(() => _answers[m] = n);
                // 练习在最后一轮时给新出现的反馈留出空间。
                if (i == session.messages.length - 1) bottom();
              },
            ),
          if (aiBuiltinEnabled)
            for (final action
                in _confirmations[m] ?? const <PendingMemoryConfirmation>[])
              _memoryAsk(m, action),
          if (aiBuiltinEnabled)
            for (final (id, stamp) in chatSources(m))
              if (id != session.id && _buildMemoryPolicy().canReferenceChats)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '参考聊天记录 · ${_chatTitles[id] ?? DateTime.fromMillisecondsSinceEpoch(stamp).toLocal().toString().split(".").first}',
                    style: TextStyle(
                      fontSize: 12,
                      color: IosColors.of(context).secondary,
                    ),
                  ),
                ),
          ?_librarySources(m),
          if (_canDisplayMemory)
            for (final n in savedMemories[m] ?? const <SavedMemoryNotice>[])
              if (!n.item.isExpired())
                MemorySavedCard(
                  notice: n,
                  onEdit: () => editSavedMemory(n),
                  onUndo: () => undoSavedMemory(n),
                ),
          if (pending.containsKey(m))
            proposal(m)
          else if (m['status'] case final String status)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  Icon(
                    status.startsWith('已应用')
                        ? Icons.check_circle_rounded
                        : Icons.info_outline_rounded,
                    size: 16,
                    color: status.startsWith('已应用')
                        ? const Color(0xff1f8f3f)
                        : ios.secondary,
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      status == pendingOperationStatus
                          ? '原提案已过期，请重新生成'
                          : status,
                      style: small,
                    ),
                  ),
                ],
              ),
            ),
          if (m['applied'] case final List changes when m['status'] != '已撤销')
            for (final item in changes)
              Padding(
                padding: const EdgeInsets.only(left: 21),
                child: Text('$item', style: small.copyWith(fontSize: 12)),
              ),
          if (m['applicationNote'] case final String note)
            Text('应用说明：$note', style: small),
          if (m['stopped'] == true && !m.containsKey('processSteps'))
            Text('已停止', style: small),
          if (m['error'] != null && m['stopped'] != true)
            Text(m['error'], style: TextStyle(color: scheme.error)),
          Row(
            children: [
              if (!aiBuiltinEnabled ||
                  text.isNotEmpty ||
                  m['applicationNote'] != null ||
                  LimitStop.read(m) == null)
                IconButton(
                  tooltip: '复制回答',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.copy_rounded,
                    size: 17,
                    color: ios.secondary,
                  ),
                  onPressed: () => Clipboard.setData(
                    ClipboardData(
                      text: aiBuiltinEnabled
                          ? copyableReply(
                              visibleReply(text),
                              applicationNote: m['applicationNote'] as String?,
                              uiLanguage: language,
                              sources: m['webSources'] is List
                                  ? m['webSources'] as List
                                  : const [],
                            )
                          : withoutDataFigures(text),
                    ),
                  ),
                ),
              if (_documentExplanation(i, m) case final body?)
                IconButton(
                  tooltip: '引用说明',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.format_quote_rounded,
                    size: 20,
                    color: ios.secondary,
                  ),
                  onPressed: () => _quoteExplanation(i, m, body),
                ),
              ..._undoButtons(m),
              if (i == 0 ||
                  !StudyQuote.sentExplanation(session.messages[i - 1]))
                ..._retryButtons(i, m),
            ],
          ),
        ],
        if (i + 1 == session.compactedTo)
          TextButton(
            onPressed: contextPanel,
            child: Text(
              session.summary.isEmpty ? '以上内容不会再发送' : '已压缩前 ${i + 1} 条消息',
            ),
          ),
        SizedBox(height: user ? 6 : 14),
      ],
    );
  }

  Widget _nativeCard(
    String body,
    WidgetBuilder fallback, {
    Data? message,
    required int index,
  }) {
    if (message?['failed'] == true ||
        message?['externalTool'] == true ||
        (message == null &&
            _turn?.run.state.toolNames.any((n) => n.startsWith('mcp_')) ==
                true) ||
        message?['insufficientEvidence'] == true) {
      return const SizedBox.shrink();
    }
    final streaming = message == null;
    final researched = message?['agentSearch'] == true;
    final free = availabilityRequest('guga-card', body) != null;
    Widget render() {
      final canRead =
          term.id == termId && capabilityPolicy.allowsTool('find_free_time');
      final tools = streaming ? _turn?.run.state.tools : message['tools'];
      final queried =
          tools is List && tools.contains(toolNames['find_free_time']);
      if (free &&
          (!canRead ||
              researched ||
              ((streaming || !isReadOnlyReplay(message)) && !queried) ||
              message?['failed'] == true ||
              message?['insufficientEvidence'] == true)) {
        return const Text('本轮无法展示本机空档。');
      }
      final actions =
          message == null ||
              isReadOnlyReplay(message) ||
              !_messageCanAct(message, index)
          ? const GugaCardActions()
          : _cardActions(message, index);
      return GugaCardRenderer(
        raw: body,
        term: term,
        capabilities: capabilityPolicy,
        state: message != null && isReadOnlyReplay(message)
            ? replayCards
            : cardState!,
        workspaceId: termId,
        sessionId: session.id,
        messageId: 'm$index',
        runId: streaming ? _turn?.run.runId : message['runId'] as String?,
        allowFreeTime: canRead,
        streaming: streaming,
        actions: researched
            ? GugaCardActions(
                planButton: '预览与调整',
                onSaveStudyPlan: actions.onSaveStudyPlan,
              )
            : actions,
        fallback: fallback,
      );
    }

    return free
        ? ListenableBuilder(listenable: store, builder: (_, _) => render())
        : render();
  }

  Widget? _liveQuestion() {
    final owner = _foreground;
    if (owner == null) return null;
    final q = owner.question;
    if (q == null) {
      final result = owner.target.questionOf(owner.turn.run.runId);
      return result == null ? null : QuestionCard.history(result);
    }
    return QuestionCard(
      key: ObjectKey(q),
      request: q.request,
      draft: q.draft,
      expiresAt: q.expires,
      canSubmit: () => _canAnswer(owner, q),
      containsCredential: (value) =>
          TurnInput.containsCredential(profiles, value),
      onResult: (value) {
        if (_canAnswer(owner, q)) q.finish(value);
      },
    );
  }

  /// 等待状态与正文分开保存，避免正文里的对勾、阶段字样被误作进度。
  Widget streaming() => ValueListenableBuilder(
    valueListenable: live,
    builder: (context, progress, _) {
      // 恢复应用或切回对话后，先等正文随当前页绘制，才算已交付。
      final turn = _turn;
      if (turn != null && ModalRoute.isCurrentOf(context) == true) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              identical(_turn, turn) &&
              WidgetsBinding.instance.lifecycleState ==
                  AppLifecycleState.resumed) {
            turn.displayedBody = progress.body;
          }
        });
      }
      final researched = progress.sources.isNotEmpty;
      final question = _liveQuestion();
      const language = UiLanguage.v2;
      return Column(
        key: _petAnswer,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RunProgress(
            progress,
            key: ValueKey(_turn?.run.runId),
            open: _runOpen,
            onChanged: (open) => _runOpen = open,
          ),
          if (progress.body.isNotEmpty || question != null)
            Answer(
              progress.body,
              question: question,
              toolSteps: progress.toolSteps,
              sources: progress.sources,
              streaming: true,
              studyPhase: progress.studyPhase,
              firstFigureKey: _streamFigure,
              temporary: incognito,
              images: _turn?.run.figures.images ?? const {},
              onRenderError: _turn?.reply.recordRenderError,
              cardBuilder: aiBuiltinEnabled
                  ? (body, fallback) => _nativeCard(
                      body,
                      fallback,
                      index: session.messages.length,
                    )
                  : null,
              uiLanguage: language,
              visualization: _turn?.run.visualization ?? visualization,
              figureControls: _figureControls(_turn?.run.runId),
              term: _turn?.reply.localFigures == true ? term : null,
              capabilities: capabilityPolicy,
              verifiedLinks: researched
                  ? _verifiedLinks(progress.sources)
                  : null,
            ),
          if (_foreground case final owner?)
            ListenableBuilder(
              // 课表在别处变了，确认卡要立刻显示已过期。
              listenable: Listenable.merge([owner.ask, store]),
              builder: (_, _) => switch (owner.ask.value) {
                null => const SizedBox.shrink(),
                final ask when ask.plan != null => planProposal(ask.plan!, ask),
                final ask => proposal(null, ask),
              },
            ),
        ],
      );
    },
  );

  Set<String> _verifiedLinks(List sources) => {
    for (final source
        in sources.map(SearchSource.read).whereType<SearchSource>().take(16))
      source.uri.toString(),
  };
}
