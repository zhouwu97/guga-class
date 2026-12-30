part of 'assistant.dart';

extension _PetHost on _AssistantState {
  void _hideWords(Data message) => setState(() => _petHidden = message);
  void _showWords(Data message) => setState(() => _petHidden = null);

  PetMood get mood {
    if (_turn != null) {
      return live.value.awaitingApproval ? PetMood.wait : PetMood.work;
    }
    if (session.messages.isNotEmpty &&
        pending.containsKey(session.messages.last)) {
      return PetMood.wait;
    }
    if (cheering) return PetMood.done;
    if (typing || focus.hasFocus || input.text.trim().isNotEmpty) {
      return PetMood.listen;
    }
    return PetMood.sleep;
  }

  // ───────── 立绘小咕嘎 ─────────

  bool get _wantsLivePet => pet == 'live' && livePetAllowed && !_livePetFailed;

  /// 按设置和开发者模式建立或收掉立绘，在 setState 里调用。
  void _syncLivePet() {
    final old = livePet;
    if ((old != null) == _wantsLivePet) return;
    if (old != null) {
      livePet = null;
      // 舞台这一帧还挂着，等它卸下来再释放模型。
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      return;
    }
    final next = LivePetController();
    next.addListener(() {
      if (!mounted || !next.failed || livePet != next) return;
      setState(() {
        _livePetFailed = true;
        _syncLivePet();
      });
      notice('立绘小咕嘎没能加载，先换回像素版');
    });
    livePet = next;
  }

  void _speakAlong() {
    if (_turn != null) {
      livePet
        ?..doing(_petTask)
        ..sync(mood);
      _edgesSoon();
    }
    if (_turn case final turn?) {
      livePet?.face = turn.reply.face ?? PetFace.calm;
      final length = _saying.words.length;
      if (length > _spoken) livePet?.say();
      _spoken = length;
    }
  }

  /// 说完停一会儿回到平静；没答完就难过着，等用户处理。
  void _faceAfter({required bool failed}) {
    _spoken = 0;
    _petCalm?.cancel();
    if (failed) {
      livePet?.face = PetFace.sad;
    } else if (livePet?.face != PetFace.sad) {
      _petCalm = Timer(const Duration(milliseconds: 3500), () {
        if (mounted && _turn == null) livePet?.face = PetFace.calm;
      });
    }
  }

  /// 抽屉展开或收起。列表只在抽屉里挂载，位置由 [_revealLog] 定。
  void _petOpened() {
    if (!mounted) return;
    setState(() {
      if (!_petOpen.value) _petHidden = null;
    });
    if (!_petOpen.value) _pausedFollow = false;
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 她正在做的事，取自这一轮真实的步骤。
  String get _petTask {
    final view = live.value;
    if (view.awaitingApproval) return '等你确认';
    final step = view.processSteps
        .where((s) => !s.thought && s.status == StepStatus.running)
        .lastOrNull;
    return switch (step?.verb) {
      null => view.body.isEmpty ? '在想' : '在回答你',
      '载入技能' || '查找远程工具' => '在想',
      '工具' || '远程工具' => '在用工具',
      '记住' => '在记下来',
      final verb => '在$verb',
    };
  }

  /// 对话小窗里她旁边的气泡：只在有事时出现。
  Widget _petStatusBubble(LivePetController pet) => ListenableBuilder(
    listenable: Listenable.merge([pet.label, live]),
    builder: (context, _) {
      final ios = IosColors.of(context);
      final last = session.messages.lastOrNull;
      final failed =
          !busy &&
          session.messages.length > session.historyFrom + 1 &&
          last?['role'] == 'assistant' &&
          last?['failed'] == true;
      final resting = pet.resting;
      final retry =
          failed && resting && !external && canRetryAnswer(session, last!);
      final text = !resting
          ? pet.label.value
          : failed
          ? '没答完'
          : '';
      final detail = retry
          ? '点我重试'
          : _turn != null && live.value.body.isEmpty && !pet.reacting
          ? '${live.value.seconds} 秒'
          : '';
      return AnimatedSwitcher(
        duration: const Duration(milliseconds: 180),
        // 换字时原地换，只有出现和收起才淡入淡出。
        child: text.isEmpty
            ? const SizedBox.shrink()
            : GestureDetector(
                key: const ValueKey('guga-pet-status'),
                onTap: retry ? () => request(retryExplanation: last) : null,
                child: Semantics(
                  button: retry,
                  child: AiGlass(
                    radius: 16,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 7, 13, 8),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _petDot(
                                failed && resting
                                    ? const Color(0xffff453a)
                                    : null,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  text,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    height: 1.35,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (detail.isNotEmpty)
                            Text(
                              detail,
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.4,
                                color: ios.secondary,
                                fontFeatures: const [
                                  ui.FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
      );
    },
  );

  Widget _petDot([Color? color]) => DecoratedBox(
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color:
          color ??
          switch (mood) {
            PetMood.work => Theme.of(context).colorScheme.primary,
            PetMood.wait => const Color(0xffff9f0a),
            _ => const Color(0xff34c759),
          },
    ),
    child: const SizedBox.square(dimension: 7),
  );

  void onLivePetInteract(PetInteraction kind) {
    if (kind == PetInteraction.combo) return;
    onPetInteract(kind);
  }

  void showPetSpeech(
    PetSpeech speech, {
    Duration duration = const Duration(milliseconds: 3200),
  }) {
    petSpeechTimer?.cancel();
    setState(() => petSpeech = speech);
    petSpeechTimer = Timer(duration, () {
      if (mounted) setState(() => petSpeech = null);
    });
  }

  void dismissPetSpeech() {
    petSpeechTimer?.cancel();
    if (petSpeech != null) setState(() => petSpeech = null);
  }

  void askFromPet(String prompt) {
    dismissPetSpeech();
    input.text = prompt;
    beginTyping();
  }

  void onPetInteract(PetInteraction kind) {
    if (kind == PetInteraction.dragEnd) {
      showPetSpeech(
        PetSpeech(
          petPos < .25
              ? '挪到左边坐好啦～'
              : petPos > .75
              ? '回到右边啦，随时叫我'
              : '这里视野真不错～',
        ),
        duration: const Duration(milliseconds: 2000),
      );
      return;
    }
    if (kind == PetInteraction.combo) {
      const combos = ['呜喵～再摸要睡着啦', '被你摸精神了，今天想查什么课？', '咕噜噜…好舒服呀'];
      showPetSpeech(PetSpeech(combos[petTapCount++ % combos.length]));
      return;
    }
    final step = petTapCount++;
    switch (mood) {
      case PetMood.work:
        const lines = ['正在帮你翻课表，马上就好～', '努力思考中，别急别急'];
        showPetSpeech(PetSpeech(lines[step % lines.length]));
      case PetMood.wait:
        showPetSpeech(const PetSpeech('上面有课表变动等你确认哦'));
      case PetMood.done:
        showPetSpeech(const PetSpeech('搞定啦！还需要调整什么吗？'));
      case PetMood.listen:
        const lines = ['我在听，写完发给我就行～', '慢慢写，我帮你看着课表'];
        showPetSpeech(PetSpeech(lines[step % lines.length]));
      case PetMood.sleep:
        final next = nextClass();
        final exam = examLine();
        final pool = external
            ? <PetSpeech>[
                if (next != null) PetSpeech('下节 $next，记得提前出发哦'),
                if (exam != null) PetSpeech('$exam，加油复习呀'),
                if (remainingToday() == 0) const PetSpeech('今天没课啦，摸会儿鱼吧～'),
                PetSpeech(
                  '要复制课表提示词给外部 AI 吗？',
                  onTap: () {
                    dismissPetSpeech();
                    copyPrompt();
                  },
                ),
                _idleTip,
              ]
            : <PetSpeech>[
                if (next != null)
                  PetSpeech(
                    '下节 $next，要看看安排吗？',
                    onTap: () => askFromPet('今天剩下的课程和空闲时间怎么安排比较合适？'),
                  ),
                if (exam != null)
                  PetSpeech(
                    '$exam，要排复习计划吗？',
                    onTap: () => askFromPet('查询未来两周的考试和空闲时间，生成一份复习计划。'),
                  ),
                if (remainingToday() == 0)
                  PetSpeech(
                    '今天没课啦，看看明天有什么课？',
                    onTap: () => askFromPet('明天有哪些课？几点开始，在哪个教室？'),
                  ),
                _idleTip,
                PetSpeech(
                  '喵～要帮你找下周空闲时间吗？',
                  onTap: () => askFromPet('下周有哪些至少连续两小时的空闲时间？'),
                ),
              ];
        showPetSpeech(pool[step % pool.length]);
    }
  }

  PetSpeech get _idleTip =>
      PetSpeech(livePet == null ? '呼…被戳醒了！左右拖我可以散步哦' : '我在呢，按住我可以摸头哦');

  Widget buildPetRail({required bool visible}) => GugaPetRail(
    visible: visible,
    mood: mood,
    size: 56,
    position: petPos,
    onPositionChanged: (v) => setState(() => petPos = v),
    speech: petSpeech,
    controller: petController,
    onInteract: onPetInteract,
    onDismissSpeech: dismissPetSpeech,
    onLongPress: petMenu,
  );

  void _stand(bool on) {
    if (_petStanding == on && (widget.dock?.standing.value ?? on) == on) return;
    _petStanding = on;
    // 底栏和本页同一帧构建，等这一帧结束再通知它。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.dock?.standing.value = _petStanding;
    });
  }

  /// 立绘小咕嘎的状态：名字、小圆点和正在做什么。
  Widget _livePetStatus(LivePetController pet) => ValueListenableBuilder(
    valueListenable: pet.label,
    builder: (context, label, _) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          incognito ? '临时对话' : '小咕嘎',
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        const SizedBox(width: 8),
        _petDot(),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13.5,
              color: IosColors.of(context).secondary,
            ),
          ),
        ),
      ],
    ),
  );
}
