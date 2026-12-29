part of 'assistant.dart';

extension _Panels on _AssistantState {
  Future<ProviderConsentDecision> askMemoryProviderConsent(String host) async =>
      await showIosDialog<ProviderConsentDecision>(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: const Text('允许向此服务商发送长期记忆？'),
          content: Text(
            '允许后，$host 可在每轮收到稳定背景、讲解偏好及相关记忆。自动记忆${autoMemory ? "已开启" : "已关闭"}，开启时本机会核对原话后保存，可撤销。\n'
            '${referenceChats ? "已开启参考聊天记录，同一接口可按需查阅本课表下的历史问答和图解原件。\n" : ""}'
            '本次允许仅限本轮及工具调用。后台整理会额外使用额度，需始终允许。可在记忆管理中重置授权。',
          ),
          actions: [
            CupertinoDialogAction(
              onPressed: () =>
                  Navigator.pop(ctx, ProviderConsentDecision.allowOnce),
              child: const Text('本次允许'),
            ),
            CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: () =>
                  Navigator.pop(ctx, ProviderConsentDecision.allowAlways),
              child: const Text('始终允许此服务商'),
            ),
            CupertinoDialogAction(
              isDestructiveAction: true,
              onPressed: () => Navigator.pop(ctx, ProviderConsentDecision.deny),
              child: const Text('不允许，继续无记忆对话'),
            ),
          ],
        ),
      ) ??
      ProviderConsentDecision.deny;

  Future<bool> confirm(String title, String body) async =>
      await showIosDialog<bool>(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('继续'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> copyPrompt() async {
    await Clipboard.setData(ClipboardData(text: aiImportPrompt(term)));
    notice('已复制含课表和考试信息的提示词');
  }

  /// AI 接口是二级页（设计稿 11），从右边推进来，左上是返回键。
  Future<void> settings() async {
    _periodicReviewer?.cancel();
    if (!aiBuiltinEnabled) return;
    await Navigator.push(
      context,
      aiRoute<void>(context, (_) => const AiSettingsPage()),
    );
    if (mounted) await loadSettings();
  }

  void externalImport() =>
      Navigator.push(context, aiRoute(context, (_) => AiImportPage(store)));

  /// 毛玻璃底部面板，内容是一串 iOS 分组。
  /// 质感 v2 的弹层：曲线 (.32,.72,0,1) 500ms 上滑，背后整页压暗 18% 并缩到 0.97。
  Future<T?> aiSheet<T>(WidgetBuilder builder, {bool scroll = false}) async {
    final still = MediaQuery.disableAnimationsOf(context);
    Animation<double>? bound;
    void follow() => sink.value = bound!.value;
    try {
      return await showModalBottomSheet<T>(
        context: context,
        isScrollControlled: scroll,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        barrierColor: Colors.black.withValues(alpha: .18),
        sheetAnimationStyle: AnimationStyle(
          duration: Duration(milliseconds: still ? 0 : 500),
          reverseDuration: Duration(milliseconds: still ? 0 : 320),
          curve: const Cubic(.32, .72, 0, 1),
          reverseCurve: Curves.easeInCubic,
        ),
        builder: (ctx) {
          final a = ModalRoute.of(ctx)?.animation;
          if (a != null && bound == null && !still) {
            bound = a..addListener(follow);
          }
          return builder(ctx);
        },
      );
    } finally {
      bound?.removeListener(follow);
      sink.value = 0;
    }
  }

  Future<T?> frosted<T>(
    List<Widget> Function(BuildContext, StateSetter) build,
  ) => aiSheet<T>(scroll: true, (ctx) {
    final night = Theme.of(ctx).brightness == Brightness.dark;
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 30, sigmaY: 30),
        child: ColoredBox(
          color: night ? const Color(0xEB1E2126) : const Color(0xEBF4F4F7),
          child: SafeArea(
            top: false,
            child: StatefulBuilder(
              builder: (c, update) => SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        margin: const EdgeInsets.symmetric(vertical: 8),
                        width: 36,
                        height: 5,
                        decoration: BoxDecoration(
                          color: IosColors.of(
                            c,
                          ).secondary.withValues(alpha: .4),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                    ...build(c, update),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  });

  Widget sheetTitle(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
    ),
  );

  String profileName(Map<String, dynamic> p, int i) =>
      (p['name'] as String?)?.trim().isNotEmpty == true
      ? p['name']
      : Uri.tryParse('${p['url'] ?? ''}')?.host.isNotEmpty == true
      ? Uri.parse(p['url']).host
      : '接口 ${i + 1}';

  Future<void> savePrefs() async {
    if (memoryGuideSeen) _guidePrefs = null;
    try {
      await storage.savePrefs({
        'pet': pet,
        if (!autoCompact) 'auto_compact': false,
        if (autoCompactThreshold != 75)
          'auto_compact_threshold': autoCompactThreshold,
        if (aiBuiltinEnabled && disabledSkills.isNotEmpty)
          'disabled_skills': [for (final s in disabledSkills) s.name],
        if (aiBuiltinEnabled && !memoryEnabled) 'memory_enabled': false,
        if (aiBuiltinEnabled) 'visualization': visualization,
        if (aiBuiltinEnabled) 'auto_memory': autoMemory,
        if (aiBuiltinEnabled) 'reference_chats': referenceChats,
        if (aiBuiltinEnabled && memoryReviewSeen) 'memory_review_seen': true,
        if (aiBuiltinEnabled && memoryGuideSeen) 'memory_guide_seen': true,
        if (aiBuiltinEnabled && periodicReviewTurns > 0)
          'periodic_review_turns': periodicReviewTurns,
        if (aiBuiltinEnabled && capabilityPolicy.disabled.isNotEmpty)
          'disabled_capabilities': capabilityPolicy.serializeDisabled(),
        if (aiBuiltinEnabled) 'provider_consents': providerConsents.toJson(),
      });
    } catch (_) {
      if (mounted) notice('设置未能保存，重启后请重新核对权限');
    }
  }

  Future<void> savePet(String value) async {
    setState(() {
      pet = value;
      _livePetFailed = false;
      _syncLivePet();
    });
    await savePrefs();
  }

  Future<void> saveDisabledSkills(Set<AiSkill> value) async {
    setState(() => disabledSkills = value);
    await savePrefs();
  }

  Future<void> saveMemoryEnabled(bool value) async {
    _invalidateSessionAccess();
    setState(() {
      memoryEnabled = value;
      _syncMemoryAccess();
    });
    await savePrefs();
  }

  void _syncMemoryAccess() {
    if (_canDisplayMemory) {
      unawaited(_refreshMemoryCache());
    } else {
      _memoryById.clear();
      savedMemories.clear();
    }
  }

  Future<void> saveAutoMemory(bool value) async {
    _invalidateSessionAccess();
    setState(() => autoMemory = value);
    await savePrefs();
  }

  Future<void> saveCapabilityPolicy(AiCapabilityPolicy next) async {
    _invalidateSessionAccess();
    setState(() {
      capabilityPolicy = next;
      _syncMemoryAccess();
    });
    await savePrefs();
  }

  Future<void> skillManager() async {
    if (!aiBuiltinEnabled) return;
    final here = ModalRoute.of(context);
    await Navigator.push(
      context,
      aiRoute<void>(
        context,
        (_) => SkillManagerPage(
          disabled: disabledSkills,
          userSkillStore: _skillStore,
          onChanged: saveDisabledSkills,
          // 试用技能：回到对话，把示例问题填进输入框，等用户自己发送。
          onSelect: _selectSuggestion,
          onTry: (text) {
            _draftSkill = null;
            Navigator.popUntil(context, (r) => r == here || r.isFirst);
            input.value = TextEditingValue(
              text: text,
              selection: TextSelection.collapsed(offset: text.length),
            );
            beginTyping();
          },
        ),
      ),
    );
  }

  Future<void> memoryManager() async {
    if (!aiBuiltinEnabled) return;
    final workspaceNames = {for (final t in store.book.tables) t.id: t.name};
    await Navigator.push(
      context,
      aiRoute<void>(
        context,
        (_) => MemoryPage(
          store: memory!,
          memoryEnabled: memoryEnabled,
          onMemoryEnabledChanged: saveMemoryEnabled,
          autoMemory: autoMemory,
          onAutoMemoryChanged: saveAutoMemory,
          referenceChats: referenceChats,
          onReferenceChatsChanged: (value) {
            _invalidateSessionAccess();
            setState(() => referenceChats = value);
            savePrefs();
          },
          activeWorkspaceId: termId,
          workspaceNames: workspaceNames,
          consents: providerConsents,
          onConsentsChanged: () {
            setState(() => _invalidateSessionAccess());
            savePrefs();
          },
        ),
      ),
    );
    _recheckMemorySources();
    await _refreshMemoryCache();
  }

  Future<void> studyPlansManager() async {
    if (!aiBuiltinEnabled) return;
    await Navigator.push(
      context,
      aiRoute<void>(
        context,
        (_) => StudyPlansPage(
          store: studyPlans!,
          term: term,
          onAskReplan: (plan) {
            input.text = '请结合我的课表冲突，重新安排复习计划「${plan.title}」。';
            beginTyping();
          },
        ),
      ),
    );
  }

  Future<void> editSavedMemory(SavedMemoryNotice item) async {
    if (!aiBuiltinEnabled || item.undone) return;
    final edited = await showIosInput(
      context,
      title: '编辑记忆',
      value: item.item.text,
      placeholder: '记忆内容',
    );
    if (edited == null || edited.trim().isEmpty || !mounted) return;
    try {
      final next = item.item.copyWith(text: edited.trim());
      final updated = await memory!.updateItem(
        next,
        expectedRevision: item.item.revision,
      );
      if (!mounted) return;
      setState(() {
        item.item = updated;
        _memoryById[updated.id] = updated;
      });
      notice('已更新记忆');
    } on FormatException catch (e) {
      notice(e.message);
    } catch (_) {
      notice('记忆更新失败');
    }
  }

  Future<void> undoSavedMemory(SavedMemoryNotice item) async {
    if (!aiBuiltinEnabled || item.undone) return;
    final bool ok;
    try {
      ok = await memory!.undoChange(
        itemId: item.item.id,
        expectedRevision: item.item.revision,
        previous: item.previous,
        merged: item.merged,
      );
    } catch (_) {
      notice('未能撤销记忆，请重试');
      return;
    }
    if (!mounted) return;
    if (!ok) {
      notice('该记忆已被后续修改，无法撤销旧变更');
      return;
    }
    setState(() => item.undone = true);
    await _refreshMemoryCache();
    notice('已撤销记忆');
  }

  void toggleIncognito() {
    if (!aiBuiltinEnabled || saving) return;
    final next = !incognito;
    switchSession(
      ChatSession(termId)..temporaryPersonalization = next,
      temporary: next,
      keepDraft: _blankChat,
    );
    if (!next) notice('已退出临时对话');
  }

  bool _messageCanAct(Data message, int index) =>
      mounted &&
      aiBuiltinEnabled &&
      widget.active &&
      term.id == termId &&
      identical(session.messages.elementAtOrNull(index), message) &&
      message['role'] == 'assistant' &&
      message['failed'] != true &&
      message['externalTool'] != true &&
      message['insufficientEvidence'] != true;

  Future<bool> _previewPlan(
    Data message,
    int index,
    String key,
    StudyPlan Function(String origin) create, {
    bool previewOnly = false,
  }) async {
    final epoch = _memoryEpoch;
    bool current() =>
        _messageCanAct(message, index) &&
        epoch == _memoryEpoch &&
        !busy &&
        !_preparing &&
        capabilityPolicy.allowsTool('check_conflicts');
    if (_previewing || !current()) return false;
    final origin = PlanConfirmation.origin(message, session.id, index, key);
    final confirmation = PlanConfirmation(
      workspace: store,
      initial: create(origin),
      allowSave: !previewOnly && !incognito,
      current: current,
    );
    _previewing = true;
    try {
      final plan = await showModalBottomSheet<StudyPlan>(
        context: context,
        backgroundColor: Colors.transparent,
        useSafeArea: true,
        isScrollControlled: true,
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.86,
          maxWidth: 600,
        ),
        builder: (_) => StudyPlanPreview(
          plan: confirmation.initial,
          workspace: confirmation.workspace,
          revision: confirmation.revision,
          allowSave: confirmation.allowSave,
          previewOnly: previewOnly,
          validFor: PlanConfirmation.lifetime,
        ),
      );
      if (plan == null || !current() || incognito || studyPlans == null) {
        return false;
      }
      await confirmation.confirm(plan, studyPlans!);
      if (current()) notice('已保存到复习计划，可在侧栏查看');
      return true;
    } on PlanAlreadySaved {
      if (current()) notice('这份计划已保存在侧栏');
    } on StateError {
      if (current()) notice('课表或会话已变化，请重新预览计划');
    } catch (_) {
      if (current()) notice('保存计划失败，请稍后重试');
    } finally {
      _previewing = false;
    }
    return false;
  }

  GugaCardActions _cardActions(Data message, int index) => GugaCardActions(
    onOpenExam: (exam) async {
      if (widget.onOpenExam != null) {
        widget.onOpenExam!(exam);
        return;
      }
      final names = <String>{
        for (final b in term.blocks)
          if (b.name.trim().isNotEmpty) b.name.trim(),
      }.toList()..sort();
      await showExamSheet(
        context,
        exam: exam,
        courseNames: names,
        onSave: (saved) async {
          await store.change((b) => b.active.saveExam(saved));
        },
        onDelete: (id) async {
          await store.change((b) => b.active.removeExam(id));
        },
      );
    },
    onOpenSchedule: (date) {
      final parsed = DateTime.tryParse(date);
      if (widget.onOpenSchedule != null) {
        widget.onOpenSchedule!(parsed);
      } else {
        Navigator.maybePop(context);
      }
    },
    planButton: '预览与调整',
    onSaveStudyPlan: (spec) => _previewPlan(
      message,
      index,
      spec.cardKey,
      (origin) => draftStudyPlan(
        spec,
        termId,
        origin: origin,
        sourceUrls: planSourceUrls(message),
      ),
    ),
    onReplanStudyPlan: (spec) {
      input.text = '请重新安排「${spec.title}」，避开现有课程冲突并调整时间段。';
      beginTyping();
    },
  );

  bool _draftFromReplay(Data message, int index, String question) {
    if (!_messageCanAct(message, index) ||
        busy ||
        _requestBlocked ||
        external ||
        session.hasQueuedMessages ||
        message['agentSearch'] == true ||
        message['webQuery'] == true) {
      return false;
    }
    // request 同步领取保存后的操作或占用本轮预算，重复点击不会再次发送。
    unawaited(request(followUp: question));
    return true;
  }

  void hidePet() {
    dismissPetSpeech();
    savePet('off');
    notice(aiBuiltinEnabled ? '已隐藏小咕嘎，可在「配置」里重新打开' : '已隐藏小咕嘎，可在右上角「···」里重新打开');
  }

  Future<void> petMenu() async {
    final moved = (petPos - .84).abs() > .08;
    final v = await showIosActions(
      context,
      title: '小咕嘎',
      message: '点我说话、连点摸头、左右拖动在对话框上散步。',
      actions: ['摸摸头', if (!external) '看看明天的课', if (moved) '回到右侧', '隐藏小咕嘎'],
      destructive: const {'隐藏小咕嘎'},
    );
    if (!mounted || v == null) return;
    switch (v) {
      case '摸摸头':
        petController.pet();
        onPetInteract(PetInteraction.combo);
      case '看看明天的课':
        askFromPet('明天有哪些课？几点开始，在哪个教室？');
      case '回到右侧':
        setState(() => petPos = .84);
        petController.hop();
      case '隐藏小咕嘎':
        hidePet();
    }
  }

  /// 没有立绘可选时沿用原来的叫法。
  String get _pixelPet => livePetAllowed ? '像素小咕嘎' : '小咕嘎';

  /// 陪伴形象现在实际显示的是哪个。
  String get petLabel => pet == 'off'
      ? '不显示'
      : livePet != null
      ? '立绘小咕嘎'
      : _pixelPet;

  Future<void> choosePet(BuildContext ctx) async {
    final v = await showIosActions(
      ctx,
      title: '陪伴形象',
      message: livePetAllowed
          ? '跟着回复换动作。只在 AI 页显示。'
          : '坐在输入框上，跟着回复换动作。只在 AI 页显示。',
      actions: [if (livePetAllowed) '立绘小咕嘎', _pixelPet, '不显示'],
      selected: petLabel,
      subtitles: {'立绘小咕嘎': '测试功能，会动的立绘，比像素版耗电', _pixelPet: '咕嘎图标里的猫耳女仆'},
    );
    if (v != null) {
      await savePet(switch (v) {
        '不显示' => 'off',
        '立绘小咕嘎' => 'live',
        _ => 'guga',
      });
    }
  }

  Future<void> _settingsPage(
    String title,
    List<Widget> Function(BuildContext, StateSetter) rows,
  ) => Navigator.push<void>(
    context,
    aiRoute<void>(
      context,
      (ctx) => Scaffold(
        backgroundColor: IosColors.of(ctx).page,
        appBar: IosSettingsBar(title, actions: const []),
        body: SafeArea(
          top: false,
          child: StatefulBuilder(
            builder: (ctx, update) => ListView(
              padding: const EdgeInsets.only(bottom: 32),
              children: rows(ctx, update),
            ),
          ),
        ),
      ),
    ),
  );

  Future<void> _capabilities() async {
    await _settingsPage(
      '能力权限',
      (ctx, update) => [
        const SizedBox(height: 16),
        IosGroup(
          footer: '这些权限同样适用于自由对话。课表变更仍需你确认。',
          children: [
            for (final cap in AiCapability.values)
              IosRow(
                title: cap.title,
                subtitle: cap.description,
                trailing: IosSwitch(
                  value: capabilityPolicy.allows(cap),
                  onChanged: (v) async {
                    final next = Set<AiCapability>.from(
                      capabilityPolicy.disabled,
                    );
                    if (v) {
                      next.remove(cap);
                    } else {
                      next.add(cap);
                    }
                    await saveCapabilityPolicy(
                      AiCapabilityPolicy(disabled: next),
                    );
                    if (ctx.mounted) update(() {});
                  },
                ),
              ),
          ],
        ),
      ],
    );
  }

  /// 存课表文件里的设置，失败时提示。
  Future<void> _saved(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      notice('未能保存设置，请重试');
    }
  }

  Future<void> configPage() async {
    if (!aiBuiltinEnabled) return;
    Future<void> change(
      BuildContext ctx,
      StateSetter update,
      void Function() fn, {
      bool recheckedWindow = false,
    }) async {
      if (!ctx.mounted || !mounted) return;
      _summaries.cancel();
      usage = null;
      fn();
      try {
        await profiles.persist(recheckedWindow: recheckedWindow);
      } catch (_) {
        notice('未能保存设置，请重试');
      }
      if (mounted) await loadSettings();
      if (ctx.mounted) update(() {});
    }

    await _settingsPage('AI 设置', (ctx, update) {
      final e = endpoint;
      Future<void> open(Future<void> Function() page) async {
        await page();
        if (ctx.mounted) update(() {});
      }

      return [
        IosGroup(
          header: '对话',
          children: [
            if (e != null) ...[
              if (profiles.items.length > 1)
                IosRow(
                  icon: Icons.dns_rounded,
                  title: '接口',
                  value: profileName(profiles.active, 0),
                  onTap: () async {
                    final names = [
                      for (final (i, p) in profiles.items.indexed)
                        '${i + 1}. ${profileName(p, i)}',
                    ];
                    final v = await showIosActions(
                      ctx,
                      title: '接口',
                      actions: names,
                      selected: names.first,
                    );
                    final i = v == null ? -1 : names.indexOf(v);
                    if (i > 0 && ctx.mounted) {
                      await change(ctx, update, () {
                        profiles.items.insert(0, profiles.items.removeAt(i));
                      });
                    }
                  },
                ),
              IosRow(
                icon: Icons.bubble_chart_rounded,
                title: '模型',
                value: shortModel(e.model),
                onTap: () => open(chooseModel),
              ),
              if (effortOptions(e).isNotEmpty)
                IosRow(
                  icon: Icons.tune_rounded,
                  title: '思考强度',
                  value: effortLabels[selectedEffort(e)],
                  onTap: () async {
                    final v = await showEffortPicker(ctx, e);
                    if (v != null && ctx.mounted) {
                      await open(() => saveEffort(v));
                    }
                  },
                ),
            ],
            IosRow(
              icon: Icons.key_rounded,
              title: '管理接口与 API Key',
              onTap: () => open(settings),
            ),
            if (e != null)
              IosRow(
                icon: Icons.speed_rounded,
                title: '任务预算与恢复',
                onTap: () async {
                  var rechecked = false;
                  final limits = await Navigator.push<TaskLimits>(
                    ctx,
                    aiRoute(
                      ctx,
                      (_) => TaskSettingsPage(
                        initial: profiles.taskLimits,
                        model: e.model,
                        window: profiles.limit,
                        feedbackWindow: profiles.feedbackWindow,
                        onWindowRechecked: () => rechecked = true,
                      ),
                    ),
                  );
                  if (limits != null && ctx.mounted && endpoint == e) {
                    await change(ctx, update, () {
                      profiles.active['taskLimits'] = {
                        ...?profiles.active['taskLimits'] as Map?,
                        e.model: limits.toJson(),
                      };
                    }, recheckedWindow: rechecked);
                  }
                },
              ),
            IosRow(
              icon: Icons.extension_outlined,
              title: '远程工具 · MCP',
              onTap: () => Navigator.push(
                ctx,
                aiRoute<void>(
                  ctx,
                  (_) => McpSettingsPage(
                    modelHost: e == null ? '' : Uri.parse(e.url).origin,
                    reservedTokens: profiles.reservedTokens,
                  ),
                ),
              ),
            ),
          ],
        ),
        IosGroup(
          header: '个性化',
          children: [
            IosRow(
              key: const ValueKey('guga-ai-theme'),
              icon: Icons.palette_rounded,
              tint: const Color(0xFF5E5CE6),
              title: '主题',
              subtitle: themeSummary(store.book),
              onTap: () => open(
                () => Navigator.push<void>(
                  ctx,
                  aiRoute(ctx, (_) => ThemePage(store: store, guard: _saved)),
                ),
              ),
            ),
            if (aiBuiltinEnabled)
              IosRow(
                icon: Icons.visibility_outlined,
                tint: const Color(0xff7061cf),
                title: '可视化',
                subtitleWidget: const Text('新回答可显示图解和网页', maxLines: 3),
                trailing: IosSwitch(
                  key: const ValueKey('config-visualization-switch'),
                  value: visualization,
                  onChanged: (v) async {
                    _summaries.cancel();
                    setState(() => visualization = v);
                    update(() {});
                    await savePrefs();
                  },
                ),
              ),
            IosRow(
              icon: Icons.bookmark_rounded,
              tint: const Color(0xff7061cf),
              title: '记忆',
              trailing: IosSwitch(
                key: const ValueKey('config-memory-switch'),
                value: memoryEnabled,
                onChanged: (v) async {
                  await saveMemoryEnabled(v);
                  if (ctx.mounted) update(() {});
                },
              ),
            ),
            IosRow(
              icon: Icons.collections_bookmark_rounded,
              tint: const Color(0xff7061cf),
              title: '管理记忆',
              onTap: () => open(memoryManager),
            ),
            if (library case final files?)
              ListenableBuilder(
                listenable: files,
                builder: (_, _) => IosRow(
                  key: const ValueKey('config-library'),
                  icon: Icons.folder_open_rounded,
                  tint: const Color(0xff7061cf),
                  title: '资料库',
                  value: files.loaded && !files.failed && files.files.isNotEmpty
                      ? '${files.files.length} 个文件'
                      : null,
                  onTap: () => open(libraryManager),
                ),
              ),
            IosRow(
              leading: const SizedBox(
                width: 38,
                child: Center(
                  child: GugaPet(
                    mood: PetMood.sleep,
                    size: 30,
                    interactive: false,
                  ),
                ),
              ),
              title: '陪伴形象',
              value: petLabel,
              onTap: () => open(() => choosePet(ctx)),
            ),
          ],
        ),
        const SizedBox(height: 16),
        IosGroup(
          children: [
            IosRow(
              icon: Icons.shield_outlined,
              tint: const Color(0xff35836d),
              title: '能力权限',
              onTap: _capabilities,
            ),
          ],
        ),
      ];
    });
  }

  Future<void> chooseModel() async {
    final e = endpoint;
    if (e == null) return;
    final v = await showModelPicker(
      context,
      e.model,
      List<String>.from(profiles.active['models'] ?? []),
    );
    if (v == null || v == e.model || !mounted) return;
    _summaries.cancel();
    usage = null;
    _abortBackground();
    profiles.active['model'] = v;
    profiles.active['effort'] = profiles.endpoint?.effort;
    await profiles.persist();
    if (mounted) await loadSettings();
  }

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

  /// ☰ 侧栏（设计稿 8）：整屏抽屉，主界面被推到右边露出一条；大标题、入口、分隔线、
  /// 本课表的对话（置顶在前、当前项灰底），底部是配置圆钮和黑色「新对话」。
  Future<void> sidebar() async {
    _dismissMemoryGuide();
    // 扫描目录或停留在抽屉期间可能刚好完成回复，始终操作同一个会话对象。
    final background = _background?.target;
    List<ChatSession> items;
    try {
      items = [
        for (final s in await storage.list(termId))
          s.id == session.id
              ? session
              : s.id == background?.id
              ? background!
              : s,
      ];
    } catch (_) {
      items = [];
    }
    if (!mounted || saving) return;
    var query = '';
    var searching = false;
    ConversationSearch? index;
    var preparing = false;
    void sortItems() {
      items.sort(
        (a, b) => a.pinned == b.pinned
            ? b.updated.compareTo(a.updated)
            : a.pinned
            ? -1
            : 1,
      );
    }

    sortItems();
    List<ChatSession> filter() => query.isEmpty
        ? items
        : items
              .where(
                (s) =>
                    index?.matches(s, query) ??
                    s.title.toLowerCase().contains(query),
              )
              .toList();
    var rows = items;
    VoidCallback? after;
    // 质感 v2：真实页面被推到右边并压暗（AiBackdrop 跟着 drawerC 走），
    // 抽屉从 -30% 视差滑入；曲线 (.32,.72,0,1) 420ms，可以跟手拖。
    const curve = Cubic(.32, .72, 0, 1);
    final still = MediaQuery.disableAnimationsOf(context);
    Duration span(int ms) => Duration(milliseconds: still ? 0 : ms);
    drawerC.value = 0;
    drawerC.animateTo(1, duration: span(420), curve: curve);
    var closing = false;
    final next = await showIosOverlay<ChatSession>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.transparent,
      transitionDuration: Duration.zero,
      pageBuilder: (ctx, anim, _) {
        final ios = IosColors.of(ctx);
        final pad = MediaQuery.paddingOf(ctx);
        final drawer = AiBackdrop.drawerWidth(ctx);
        Future<void> close([ChatSession? result]) async {
          if (closing) return;
          closing = true;
          await drawerC.animateTo(0, duration: span(320), curve: curve);
          if (ctx.mounted) Navigator.pop(ctx, result);
        }

        void go(VoidCallback fn) {
          after = fn;
          close();
        }

        void drag(DragUpdateDetails d) {
          if (!closing) drawerC.value -= d.primaryDelta! / drawer;
        }

        void release(DragEndDetails d) {
          final v = d.primaryVelocity ?? 0;
          if (v < -300 || (v <= 300 && drawerC.value < .5)) {
            close();
          } else {
            drawerC.animateTo(1, duration: span(260), curve: curve);
          }
        }

        Widget nav(AiIcons icon, String label, VoidCallback fn) => AiPressable(
          scale: .985,
          onTap: () => go(fn),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 11),
            child: Row(
              children: [
                AiIcon(icon, size: 21, color: ink),
                const SizedBox(width: 14),
                Flexible(
                  child: Text(label, style: const TextStyle(fontSize: 16.5)),
                ),
              ],
            ),
          ),
        );

        return StatefulBuilder(
          builder: (ctx, update) {
            void changeQuery(String value) {
              final wasEmpty = query.isEmpty;
              query = value.trim().toLowerCase();
              final next = filter();
              if (wasEmpty != query.isEmpty || !listEquals(rows, next)) {
                update(() => rows = next);
              }
            }

            final list = Material(
              color: paper,
              child: Padding(
                padding: EdgeInsets.only(top: pad.top),
                child: SizedBox(
                  width: drawer,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(24, 12, 14, 8),
                        child: searching
                            ? Row(
                                children: [
                                  Expanded(
                                    child: CupertinoSearchTextField(
                                      autofocus: true,
                                      placeholder: '搜索对话',
                                      onChanged: changeQuery,
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: () => update(() {
                                      searching = false;
                                      query = '';
                                      rows = items;
                                    }),
                                    child: const Text('取消'),
                                  ),
                                ],
                              )
                            : Row(
                                children: [
                                  const Expanded(
                                    child: Text(
                                      '咕嘎 AI',
                                      style: TextStyle(
                                        fontSize: 30,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: -.5,
                                      ),
                                    ),
                                  ),
                                  glassButton(AiIcons.search, '搜索对话', () async {
                                    update(() => searching = true);
                                    if (index != null || preparing) return;
                                    preparing = true;
                                    try {
                                      final ready =
                                          await ConversationSearch.build(items);
                                      if (!ctx.mounted || closing) return;
                                      update(() {
                                        index = ready;
                                        rows = filter();
                                      });
                                    } catch (_) {
                                      if (!ctx.mounted || closing) return;
                                      update(() {
                                        preparing = false;
                                      });
                                    }
                                  }, dimension: 40),
                                ],
                              ),
                      ),
                      if (!searching) ...[
                        if (aiBuiltinEnabled) ...[
                          nav(AiIcons.server, 'AI 接口', settings),
                          nav(AiIcons.brain, '记忆', memoryManager),
                          if (library != null)
                            nav(AiIcons.folder, '资料库', libraryManager),
                          nav(AiIcons.book, '复习计划', studyPlansManager),
                          nav(AiIcons.book, '互动复习', studyHub),
                        ],
                        nav(AiIcons.import, '外部 AI 导入', externalImport),
                        Container(
                          height: .5,
                          margin: const EdgeInsets.fromLTRB(24, 8, 24, 6),
                          color: ios.separator,
                        ),
                      ],
                      Padding(
                        padding: const EdgeInsets.fromLTRB(24, 8, 24, 4),
                        child: Text(
                          '我的对话',
                          style: TextStyle(fontSize: 13, color: ios.secondary),
                        ),
                      ),
                      Expanded(
                        child: rows.isEmpty
                            ? Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  24,
                                  10,
                                  24,
                                  0,
                                ),
                                child: Text(
                                  query.isEmpty
                                      ? '还没有对话'
                                      : index != null
                                      ? '没有找到'
                                      : preparing
                                      ? '正在搜索…'
                                      : '搜索未完成，请重新打开搜索',
                                  style: TextStyle(
                                    fontSize: 15,
                                    color: ios.secondary,
                                  ),
                                ),
                              )
                            : ListView.builder(
                                padding: const EdgeInsets.fromLTRB(
                                  10,
                                  0,
                                  10,
                                  96,
                                ),
                                itemCount: rows.length,
                                itemBuilder: (_, i) {
                                  final s = rows[i];
                                  final cur = s.id == session.id;
                                  return AiPressable(
                                    scale: .985,
                                    onTap: () => close(s),
                                    onLongPress: () async {
                                      final a = await showIosActions(
                                        ctx,
                                        title: s.title,
                                        actions: [
                                          s.pinned ? '取消置顶' : '置顶',
                                          '重命名',
                                          '删除',
                                        ],
                                        destructive: const {'删除'},
                                      );
                                      if (a == null || !mounted) return;
                                      if (a == '删除') {
                                        await remove(s);
                                        items.remove(s);
                                      } else if (a == '重命名') {
                                        await rename(s);
                                      } else {
                                        await togglePin(s);
                                      }
                                      if (ctx.mounted) {
                                        update(() {
                                          sortItems();
                                          rows = filter();
                                        });
                                      }
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 10,
                                      ),
                                      decoration: BoxDecoration(
                                        color: cur ? ios.fill : null,
                                        borderRadius: BorderRadius.circular(16),
                                      ),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              s.pendingTask != null
                                                  ? '待继续 · ${s.title}'
                                                  : s.title.isEmpty
                                                  ? '未命名对话'
                                                  : s.title,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: 16,
                                              ),
                                            ),
                                          ),
                                          if (s.pinned)
                                            Icon(
                                              Icons.push_pin_outlined,
                                              size: 15,
                                              color: ios.secondary,
                                            ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            );
            return PopScope(
              canPop: false,
              onPopInvokedWithResult: (did, _) {
                if (!did) close();
              },
              child: GestureDetector(
                onHorizontalDragUpdate: drag,
                onHorizontalDragEnd: release,
                child: AnimatedBuilder(
                  animation: drawerC,
                  builder: (ctx, _) {
                    final v = drawerC.value;
                    return Material(
                      type: MaterialType.transparency,
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: FractionalTranslation(
                              translation: Offset((v - 1) * .3, 0),
                              child: Opacity(
                                opacity: v.clamp(0.0, 1.0),
                                child: Align(
                                  alignment: Alignment.topLeft,
                                  child: list,
                                ),
                              ),
                            ),
                          ),
                          // 右边露出的是被推开的真实页面（画在下层），这里只接点按收起。
                          Positioned(
                            top: 0,
                            bottom: 0,
                            left: drawer * v,
                            right: 0,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: close,
                            ),
                          ),
                          // 底部：配置圆钮 + 黑色「新对话」。
                          Positioned(
                            left: 20,
                            width: drawer - 40,
                            bottom: pad.bottom + 24,
                            child: Opacity(
                              opacity: v.clamp(0.0, 1.0),
                              child: Row(
                                children: [
                                  glassButton(
                                    AiIcons.gear,
                                    aiBuiltinEnabled ? '配置' : '陪伴形象',
                                    () => go(
                                      aiBuiltinEnabled
                                          ? _openSettings
                                          : () => choosePet(context),
                                    ),
                                  ),
                                  const Spacer(),
                                  AiPressable(
                                    scale: .96,
                                    onTap: () => go(
                                      () => switchSession(ChatSession(termId)),
                                    ),
                                    child: Container(
                                      height: 50,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 22,
                                      ),
                                      decoration: ShapeDecoration(
                                        color: ink,
                                        shape: const StadiumBorder(),
                                      ),
                                      child: Row(
                                        children: [
                                          AiIcon(
                                            AiIcons.edit,
                                            size: 19,
                                            color: paper,
                                          ),
                                          const SizedBox(width: 8),
                                          Text(
                                            '新对话',
                                            style: TextStyle(
                                              fontSize: 15,
                                              fontWeight: FontWeight.w600,
                                              color: paper,
                                            ),
                                          ),
                                        ],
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
                  },
                ),
              ),
            );
          },
        );
      },
    );
    drawerC.value = 0;
    if (!mounted) return;
    if (next != null) {
      if (next.id != session.id) switchSession(next);
      if (session.id == next.id && session.pendingTask != null) {
        await resumeTask();
      }
    }
    after?.call();
  }
}
