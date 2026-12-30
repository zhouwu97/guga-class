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
}
