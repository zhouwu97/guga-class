part of 'assistant.dart';

extension _SessionMenu on _AssistantState {
  String kilo(int n) => n >= 1000 ? '${(n / 1000).toStringAsFixed(1)}k' : '$n';

  Future<void> contextPanel() async {
    await _preferencesReady;
    if (!mounted) return;
    final action = await frosted<String>((ctx, update) {
      final ios = IosColors.of(ctx);
      final scheme = Theme.of(ctx).colorScheme;
      final ratio = (tokens / _contextWindow).clamp(0.0, 1.0);
      return [
        sheetTitle('上下文'),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 6, 24, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: kilo(tokens),
                      style: const TextStyle(
                        fontSize: 32,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.6,
                      ),
                    ),
                    TextSpan(
                      text: ' / ${kilo(_contextWindow)} Token',
                      style: TextStyle(fontSize: 15, color: ios.secondary),
                    ),
                  ],
                ),
              ),
              Text(
                usage == null ? '按文字估算' : '上次请求的实际用量',
                style: TextStyle(fontSize: 12, color: ios.secondary),
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: ratio,
                  minHeight: 8,
                  backgroundColor: ios.fill,
                  color: ratio > .75 ? Colors.orange : scheme.onSurface,
                ),
              ),
            ],
          ),
        ),
        IosGroup(
          children: [
            IosRow(title: '历史消息', value: '${session.messages.length} 条'),
            IosRow(
              title: '参与对话',
              value: '${session.estimatedMessageCount} 条（含摘要）',
            ),
            if (session.summary.isNotEmpty)
              IosRow(
                title: '当前摘要',
                value: '${kilo(estimateTokens(session.summary))} Token',
                onTap: () => showIosDialog<void>(
                  context: ctx,
                  barrierDismissible: true,
                  builder: (d) => CupertinoAlertDialog(
                    title: const Text('当前摘要'),
                    content: SingleChildScrollView(
                      child: Text(session.summary),
                    ),
                    actions: [
                      CupertinoDialogAction(
                        onPressed: () => Navigator.pop(d),
                        child: const Text('好'),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        if (!external) ...[
          IosGroup(
            footer:
                '达到 40K Token 或设定比例时自动压缩，窗口余量不足时会提前压缩。接近上限时会在后台提前整理，额外调用当前接口，即使摘要没用上也会产生费用。保留近期原文和早期短问答，本地历史不变。窗口不超过 8,192 Token 时只节选。',
            children: [
              IosRow(
                title: '自动压缩',
                trailing: IosSwitch(
                  value: autoCompact,
                  onChanged: (v) {
                    if (!v) _summaries.cancel();
                    update(() => autoCompact = v);
                    unawaited(savePrefs());
                  },
                ),
              ),
              if (autoCompact)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Text('压缩时机', style: TextStyle(color: ios.secondary)),
                          const Spacer(),
                          Text('$autoCompactThreshold%'),
                        ],
                      ),
                      Slider(
                        value: autoCompactThreshold.toDouble(),
                        min: 25,
                        max: 95,
                        divisions: 14,
                        label: '$autoCompactThreshold%',
                        onChanged: (v) =>
                            update(() => autoCompactThreshold = v.round()),
                        onChangeEnd: (_) {
                          _summaries.cancel();
                          unawaited(savePrefs());
                        },
                      ),
                    ],
                  ),
                ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: SizedBox(
              height: 50,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: scheme.onSurface,
                  foregroundColor: Theme.of(ctx).brightness == Brightness.dark
                      ? ios.page
                      : Colors.white,
                  disabledBackgroundColor: ios.fill,
                  shape: const StadiumBorder(),
                ),
                onPressed: !busy && session.split > session.compactedTo
                    ? () => Navigator.pop(ctx, 'compact')
                    : null,
                child: const Text(
                  '压缩上下文',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ),
        ],
        TextButton(
          style: TextButton.styleFrom(foregroundColor: scheme.error),
          onPressed: () => Navigator.pop(ctx, 'reset'),
          child: const Text('清空上下文，保留历史'),
        ),
      ];
    });
    if (!mounted) return;
    if (action == 'reset') {
      final hadTask = session.pendingTask != null;
      resetContext();
      if (session.messages.isNotEmpty || hadTask) await persist();
    } else if (action == 'compact') {
      await request(compress: true);
    }
  }

  Future<void> _saveSessionMeta(ChatSession s) async {
    final owner = _background?.target.id == s.id ? _background : _foreground;
    if (owner != null && s.id == owner.target.id) {
      owner.target
        ..title = s.title
        ..pinned = s.pinned;
      final running = owner.turn;
      running.syncTitle(s.title);
      if (running.keepInterrupted) return _saveInterrupted(owner);
      if (!running.hasCommittedMessages && !owner.target.hasQueuedMessages) {
        return;
      }
      final copy = running.committedCopy();
      await storage.save(copy);
      s.updated = copy.updated;
      return;
    }
    if (s.id == session.id) {
      session
        ..title = s.title
        ..pinned = s.pinned;
      await persist();
    } else {
      await storage.save(s);
    }
  }

  Future<void> rename([ChatSession? target]) async {
    final s = target ?? session;
    final name = await showIosInput(
      context,
      title: '重命名对话',
      value: s.title,
      placeholder: '对话名称',
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    setState(() => s.title = name.trim());
    await _saveSessionMeta(s);
  }

  Future<void> togglePin([ChatSession? target]) async {
    final s = target ?? session;
    setState(() => s.pinned = !s.pinned);
    await _saveSessionMeta(s);
  }

  Future<void> remove([ChatSession? target]) async {
    final s = target ?? session;
    var deleteDerivedMemories = false;
    if (aiBuiltinEnabled && !incognito) {
      final allMems = await memory!.load();
      final derivedCount = allMems
          .where((m) => m.sessionId == s.id || m.evidence?.sessionId == s.id)
          .length;
      if (derivedCount > 0 && mounted) {
        final choice = await showIosActions(
          context,
          title: '删除对话',
          message: '此对话派生了 $derivedCount 条长期记忆。删除对话与删除记忆是独立操作。',
          actions: const ['仅删除对话（保留记忆）', '同时删除对话和派生记忆'],
          destructive: const {'同时删除对话和派生记忆'},
        );
        if (choice == null || !mounted) return;
        deleteDerivedMemories = choice == '同时删除对话和派生记忆';
      }
    }
    if (s.id == session.id) _abortTurn(rebuild: true, deleting: true);
    if (s.id == _background?.target.id) _abortBackground(deleting: true);
    try {
      _chatTitles.remove(s.id);
      await storage.save(s, delete: true);
      for (final ref in s.messages.expand(messageImages)) {
        _imageCache.remove(ref.id);
      }
      unawaited(storage.pruneImages().catchError((Object _) => 0));
      if (deleteDerivedMemories) {
        await memory!.removeBySession(s.id);
        await _refreshMemoryCache();
      }
    } catch (_) {
      return notice('删除失败');
    }
    _uiRegistry.clearSession(s.id);
    if (mounted && s.id == session.id) switchSession(ChatSession(termId));
    notice(deleteDerivedMemories ? '已删除对话及派生记忆' : '已删除对话');
  }

  /// 右上角 ···（设计稿 7）：顶部写对话名，对话操作、上下文、外部 AI 各一组，删除标红放最后。
  Future<void> more() async {
    _dismissMemoryGuide();
    final has = session.messages.isNotEmpty;
    final pct = (tokens / _contextWindow * 100).clamp(0, 100);
    final v = await showAiMenu<String>(
      context,
      top: MediaQuery.paddingOf(context).top + 56,
      title: has
          ? (incognito
                ? '临时对话'
                : (session.title.isEmpty ? '未命名对话' : session.title))
          : (incognito ? '临时对话' : null),
      entries: [
        if (has && !incognito) ...[
          const AiMenuEntry('rename', '重命名', Icons.edit_outlined),
          AiMenuEntry(
            'pin',
            session.pinned ? '取消置顶' : '置顶',
            Icons.push_pin_outlined,
          ),
          null,
        ],
        ...[
          if (aiBuiltinEnabled)
            AiMenuEntry(
              'incognito',
              incognito ? '退出临时对话' : '临时对话',
              Icons.visibility_off_outlined,
              trailing: incognito ? '进行中' : null,
            ),
          AiMenuEntry(
            'context',
            '上下文',
            Icons.layers_outlined,
            trailing: '${pct.toStringAsFixed(pct < 10 ? 1 : 0)}%',
          ),
          if (has && !busy && !external)
            const AiMenuEntry(
              'compact',
              '压缩上下文',
              Icons.close_fullscreen_rounded,
            ),
          if (aiBuiltinEnabled)
            AiMenuEntry(
              'skills',
              '技能',
              Icons.auto_awesome_outlined,
              trailing: disabledSkills.isEmpty
                  ? '${AiSkill.values.length} 个'
                  : '${AiSkill.values.length - disabledSkills.length}/${AiSkill.values.length}',
            ),
        ],
        if (!aiBuiltinEnabled)
          const AiMenuEntry('pet', '陪伴形象', Icons.pets_outlined),
        null,
        const AiMenuEntry('prompt', '复制课表提示词', Icons.copy_rounded),
        const AiMenuEntry(
          'external',
          '外部 AI 导入',
          Icons.content_paste_go_rounded,
        ),
        if (has && !incognito) ...[
          null,
          const AiMenuEntry(
            'delete',
            '删除',
            Icons.delete_outline_rounded,
            red: true,
          ),
        ],
      ],
    );
    if (!mounted) return;
    switch (v) {
      case 'incognito':
        toggleIncognito();
      case 'rename':
        await rename();
      case 'pin':
        await togglePin();
      case 'context':
        await contextPanel();
      case 'compact':
        await request(compress: true);
      case 'skills':
        await skillManager();
      case 'config':
        await _openSettings();
      case 'pet':
        await choosePet(context);
      case 'prompt':
        await copyPrompt();
      case 'external':
        externalImport();
      case 'delete':
        await remove();
    }
  }
}
