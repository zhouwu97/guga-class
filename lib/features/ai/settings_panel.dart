part of 'assistant.dart';

extension _SettingsPanel on _AssistantState {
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
}
