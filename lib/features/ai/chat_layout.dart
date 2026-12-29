part of 'assistant.dart';

extension _ChatLayout on _AssistantState {
  void _trackKeyboard(double keyboard, double drawerHeight) {
    if (_awaitKeyboard?.isActive == true && keyboard <= widget.bottomInset) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_awaitKeyboard?.isActive == true) _foldComposer();
      });
    }
    final dockBottom = math.max(0.0, widget.bottomInset - GugaDock.height);
    if (typing && keyboard > dockBottom && (!_photosOpen || _photosYield)) {
      sawKeyboard = true;
    }
    // 记住键盘高度，选图抽屉照这个高度出现，切换时输入框不跳。
    if (keyboard > _keyboardMemory && keyboard > 120) {
      _keyboardMemory = keyboard;
    }
    if (_photosYield && keyboard >= drawerHeight - 2) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_photosYield) _closePhotos();
      });
    }
    // 键盘退到底栏下沿时就可收拢，不必等待输入法最后几像素的回弹。
    if (typing &&
        sawKeyboard &&
        keyboard <= dockBottom &&
        docked &&
        !menuOpen &&
        !_photosOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && sawKeyboard && !menuOpen && !_photosOpen) endTyping();
      });
    }
  }

  /// 点空白处：收起选图抽屉或输入框。
  void _tapBlank() {
    if (_photosOpen) {
      final drawer = _drawerKey.currentState;
      drawer == null ? _closePhotos() : drawer.close();
      return;
    }
    if ((typing || focus.hasFocus) && !menuOpen) endTyping();
  }

  Widget _contextHint() => AiGlass(
    radius: 16,
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: contextPanel,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Text(
            '上下文较长 · 查看压缩选项',
            style: TextStyle(
              fontSize: 13,
              color: IosColors.of(context).secondary,
            ),
          ),
        ),
      ),
    ),
  );

  Widget page(BuildContext context) {
    final ios = IosColors.of(context);
    final safe = MediaQuery.viewPaddingOf(context);
    final top = safe.top;
    final height = MediaQuery.sizeOf(context).height;
    final drawerHeight = _drawerHeight(height, safe.bottom);
    _sheetSpace = height - top;
    final hasStopped = _stopped != null && _stopped!.sessionId == session.id;
    final storedCount =
        session.messages.length -
        (hasStopped && _replacesStopped(_stopped!) ? 2 : 0);
    final empty = session.messages.isEmpty && _turn == null && !hasStopped;
    // 换了会话（新对话、打开历史）时直接切换；同一会话发出第一条消息才淡化。
    final sessionChanged = _pageSession != null && _pageSession != session.id;
    _pageSession = session.id;
    final still = MediaQuery.disableAnimationsOf(context);
    final livePet = this.livePet;
    // 屏幕太矮时，对话里不放她。
    final petRoom = livePet != null && (empty || height >= 600);
    final withComposer =
        !petRoom &&
        (!docked || (widget.active && (typing || _composerMotion.value > 0)));
    final base = docked ? widget.bottomInset : safe.bottom;
    // 常驻输入框占去的高度也算进底部。
    final lift = base + 8 + (petRoom ? LivePetScene.composerHeight + 8 : 0);
    _stand(petRoom);
    if (petRoom) {
      _edgesSoon();
      _restWords(
        empty || _turn != null || hasStopped || composing || _petOpen.value
            ? null
            : _petLast,
      );
    }
    final showPet =
        livePet == null &&
        (empty || (docked ? typing : focus.hasFocus)) &&
        pet != 'off' &&
        !menuOpen &&
        widget.active &&
        (!docked || widget.fieldShown || typing);
    final inset = docked ? 16.0 : 12.0;
    // 输入卡收到底栏时高度刚好是 base，移除它时补回相同的留白。
    final hasQueue = aiBuiltinEnabled && session.hasQueuedMessages;
    final reserve = withComposer || hasQueue ? 0.0 : base;
    final pad = empty
        // 欢迎区本身已从 top + 56 开始，这里只补上原来多出的 8。
        ? EdgeInsets.fromLTRB(18, 8, 18, reserve + (showPet ? 74 : 22))
        : EdgeInsets.fromLTRB(
            18,
            petRoom ? 38 : 12,
            18,
            petRoom ? lift + 20 : reserve + (docked ? 8 : 2),
          );

    // 只让输入卡外的留白跟随键盘。当前页面内容变化时这两个局部缓存也会更新。
    final showBar = widget.showBack && !widget.fieldShown && !typing;
    late final bar = AiGlass(
      radius: 24,
      raised: true,
      child: SizedBox(height: 48, child: compactBar(context)),
    );
    late final regular = composer(small: false);
    late final compact = composer(small: true);
    final menuBarrier = menuOpen
        ? Listener(
            behavior: HitTestBehavior.opaque,
            child: _menu == _ComposerMenu.effort
                ? BackdropFilter(
                    filter: ui.ImageFilter.blur(sigmaX: 3, sigmaY: 3),
                    child: ColoredBox(color: paper.withValues(alpha: .2)),
                  )
                : null,
          )
        : null;
    final menu = menuOpen
        ? SingleChildScrollView(
            primary: false,
            child: composerMenu(withComposer: withComposer || petRoom),
          )
        : null;
    Widget chatLayout({required List<Widget> children}) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: Stack(children: children)),
        if (hasQueue && !petRoom)
          Builder(
            builder: (ctx) => _queueArea(
              ctx,
              bottom: withComposer
                  ? 0
                  : math.max(base, MediaQuery.viewInsetsOf(ctx).bottom),
            ),
          ),
        // 有附件时保留缩略图和滚动位置，重新弹出键盘的首帧无需再创建整条图片列表。
        if (withComposer || !petRoom && _items.isNotEmpty)
          Offstage(
            offstage: !withComposer,
            child: TickerMode(
              enabled: withComposer,
              child: ExcludeFocusTraversal(
                excluding: !withComposer,
                child: ValueListenableBuilder<double>(
                  valueListenable: _sheetPx,
                  builder: (context, sheet, _) {
                    final keyboard = withComposer
                        ? MediaQuery.viewInsetsOf(context).bottom
                        : 0.0;
                    if (withComposer) _trackKeyboard(keyboard, drawerHeight);
                    // 输入法动画的首尾几帧比底栏矮，保持原位直到键盘追上输入框。
                    final bottom = _photosOpen
                        ? math.max(keyboard, math.min(sheet, drawerHeight))
                        : math.max(base, keyboard);
                    // 底栏模式量到键盘高度后，一次输入只选一次，键盘升到一半时
                    // 不再换一套内边距和行数。
                    final small = docked && _keyboardMemory > 120
                        ? _compactLocked ??= height - _keyboardMemory < 450
                        : height - keyboard < 450;
                    final content = small ? compact : regular;
                    if (docked) {
                      return _dockedComposer(
                        ios,
                        inset,
                        keyboard,
                        bottom,
                        content,
                      );
                    }
                    return Padding(
                      padding: EdgeInsets.fromLTRB(inset, 0, inset, bottom + 8),
                      child: TextFieldTapRegion(
                        key: const ValueKey('guga-composer-region'),
                        child: showBar
                            ? bar
                            : DecoratedBox(
                                decoration: _cardDecoration(ios, 24),
                                child: content,
                              ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
      ],
    );
    Widget messages() => Listener(
      onPointerDown: (_) => _pointerDown = true,
      onPointerUp: (_) => _releasePointer(),
      onPointerCancel: (_) => _releasePointer(),
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (event) =>
            event.depth == 0 && _onScrollMetrics(event.metrics),
        child: NotificationListener<ScrollNotification>(
          onNotification: (event) =>
              event.depth == 0 && _onScrollNotification(event),
          child: FigureThumbnailScope(
            session: !incognito && aiBuiltinEnabled ? session.id : null,
            active: widget.active,
            approved: (url) =>
                _turn?.run.figures.images.contains(url) == true ||
                hasStopped && _stopped?.figureImages.contains(url) == true ||
                session.messages.any(
                  (m) =>
                      m['role'] == 'assistant' &&
                      m['figureImages'] is List &&
                      (m['figureImages'] as List).take(40).contains(url),
                ),
            child: Builder(
              builder: (context) {
                // 输入卡和待发区会自行避让。收起时让图内编辑框看到真实视口，
                // 浮动底栏被键盘盖住的部分不重复计入列表末尾留白。
                final keyboard = withComposer || hasQueue || petRoom
                    ? 0.0
                    : MediaQuery.viewInsetsOf(context).bottom;
                return Padding(
                  padding: EdgeInsets.only(bottom: keyboard),
                  child: ChatTimeline(
                    key: ValueKey(session.id),
                    controller: scroll,
                    padding: pad.copyWith(
                      bottom: pad.bottom - math.min(reserve, keyboard),
                    ),
                    count: storedCount + (_turn != null || hasStopped ? 1 : 0),
                    buildEntry: (_, i) => i < storedCount
                        ? message(i)
                        : (_turn != null
                              ? streaming()
                              : _stoppedEntry(_stopped!)),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    return PopScope(
      canPop:
          !saving &&
          !menuOpen &&
          !_photosOpen &&
          !(docked && typing) &&
          !(petRoom && !empty && _petOpen.value),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_photosOpen) {
          final drawer = _drawerKey.currentState;
          drawer == null ? _closePhotos() : drawer.collapseOrClose();
        } else if (menuOpen) {
          closeMenu();
        } else if (docked && typing) {
          endTyping();
        } else if (petRoom && _petOpen.value) {
          _petOpen.value = false;
        }
      },
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        backgroundColor: paper,
        body: Stack(
          children: [
            Positioned.fill(
              child: chatLayout(
                children: [
                  Positioned.fill(
                    top: empty ? 0 : top + 56,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: _tapBlank,
                      child: petRoom
                          ? const SizedBox.expand()
                          // 欢迎区和对话的内容区上沿都在 top + 56，发出第一条消息时
                          // 两者在原位交叉淡化，容器不跳。
                          : Padding(
                              padding: EdgeInsets.only(
                                top: empty ? top + 56 : 0,
                              ),
                              child: AnimatedSwitcher(
                                duration: sessionChanged || still
                                    ? Duration.zero
                                    : const Duration(milliseconds: 220),
                                switchInCurve: Curves.easeOut,
                                switchOutCurve: Curves.easeIn,
                                layoutBuilder: (current, previous) => Stack(
                                  fit: StackFit.expand,
                                  children: [...previous, ?current],
                                ),
                                transitionBuilder: (child, animation) =>
                                    FadeTransition(
                                      opacity: animation,
                                      child: SlideTransition(
                                        position: Tween(
                                          begin: const Offset(0, -.015),
                                          end: Offset.zero,
                                        ).animate(animation),
                                        child: child,
                                      ),
                                    ),
                                child: empty
                                    ? KeyedSubtree(
                                        key: ValueKey('welcome-${session.id}'),
                                        child: welcome(pad),
                                      )
                                    : KeyedSubtree(
                                        // 对话列表只能有一份：它的滚动控制器和内部 GlobalKey 不能同时挂两次，
                                        // 换会话时由 ChatTimeline 自己按会话重建。
                                        key: const ValueKey('chat'),
                                        child: messages(),
                                      ),
                              ),
                            ),
                    ),
                  ),
                  if (petRoom)
                    Positioned.fill(
                      child: LivePetScene(
                        controller: livePet,
                        mood: mood,
                        active: widget.active,
                        chat: !empty,
                        open: _petOpen,
                        asking: _asking,
                        talk: _petTalk,
                        log: (_) => messages(),
                        title: session.title,
                        status: _petStatusBubble(livePet),
                        paper: paper,
                        top: top + 56,
                        bottom: base + 8,
                        menu: menu,
                        menuBarrier: menuBarrier,
                        composer: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (hasQueue) _queueArea(context, bottom: 0),
                            _petComposer(small: height < 700),
                          ],
                        ),
                        lift: _sheetPx,
                        liftMost: _photosOpen ? drawerHeight : 0,
                        onKeyboard: (keyboard) =>
                            _trackKeyboard(keyboard, drawerHeight),
                        onReveal: _revealLog,
                        speech: petSpeech,
                        onInteract: onLivePetInteract,
                        onDismissSpeech: dismissPetSpeech,
                        onMiss: _tapBlank,
                      ),
                    ),
                  // 正文可以从悬浮底栏下方滚过，仅在列表末尾为最后一条消息留出空间。
                  if (!empty && !withComposer && !petRoom && !hasQueue)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: lift,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                paper.withValues(alpha: 0),
                                paper.withValues(alpha: .72),
                                paper,
                              ],
                              stops: const [0, .42, .72],
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (!empty && !typing && !menuOpen)
                    Positioned(
                      bottom: withComposer ? 4 : lift + 4,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: ValueListenableBuilder(
                          valueListenable: _showLatest,
                          builder: (context, show, _) =>
                              !show || petRoom && !_petOpen.value
                              ? const SizedBox.shrink()
                              : AiGlass(
                                  radius: 24,
                                  menu: true,
                                  child: Material(
                                    type: MaterialType.transparency,
                                    child: IconButton(
                                      tooltip: '跳到最新回复',
                                      icon: const Icon(
                                        Icons.arrow_downward_rounded,
                                        size: 20,
                                      ),
                                      onPressed: _toLatest,
                                    ),
                                  ),
                                ),
                        ),
                      ),
                    ),
                  if (empty && !petRoom)
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      height: top + 62,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [paper, paper.withValues(alpha: 0)],
                              stops: const [.55, 1],
                            ),
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    top: top + 6,
                    left: 14,
                    right: 14,
                    child: Row(
                      children: [
                        if (widget.showBack)
                          const AiGlass(radius: 22, child: BackButton()),
                        glassButton(
                          AiIcons.menu,
                          '对话列表',
                          saving ? null : sidebar,
                          key: const ValueKey('guga-ai-sidebar'),
                        ),
                        Expanded(child: Center(child: titlePill())),
                        SizedBox(
                          height: 44,
                          child: AiGlass(
                            radius: 22,
                            // 成对按钮按下只压暗，不缩放。
                            child: Row(
                              children: [
                                AiPressable(
                                  scale: 1,
                                  radius: 22,
                                  tooltip: _blankChat
                                      ? (incognito ? '退出临时对话' : '临时对话')
                                      : '新对话',
                                  onTap: saving
                                      ? null
                                      : _blankChat
                                      ? toggleIncognito
                                      : () =>
                                            switchSession(ChatSession(termId)),
                                  child: SizedBox(
                                    width: aiBuiltinEnabled ? 44 : 46,
                                    height: 44,
                                    child: Center(
                                      child: AiIcon(
                                        _blankChat
                                            ? AiIcons.temporary
                                            : AiIcons.edit,
                                        color: _blankChat && incognito
                                            ? Theme.of(
                                                context,
                                              ).colorScheme.primary
                                            : ink,
                                      ),
                                    ),
                                  ),
                                ),
                                AiPressable(
                                  scale: 1,
                                  radius: 22,
                                  tooltip: '更多',
                                  onTap: saving ? null : more,
                                  child: SizedBox(
                                    width: aiBuiltinEnabled ? 44 : 46,
                                    height: 44,
                                    child: Center(
                                      child: AiIcon(AiIcons.more, color: ink),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!petRoom && menuBarrier != null)
                    Positioned.fill(child: menuBarrier),
                  // 小咕嘎悬在输入框上沿，轨道不为正文留空，只有角色和气泡响应触摸。
                  AnimatedBuilder(
                    animation: _expansion,
                    child: TextFieldTapRegion(
                      child: buildPetRail(visible: showPet),
                    ),
                    builder: (_, child) {
                      final folded = 1 - _expansion.value;
                      return Positioned(
                        left: inset + 18 + (AiDock.gap - 4) * folded,
                        right: inset + 18 - 4 * folded,
                        bottom: withComposer ? -3 : base - 3,
                        child: child!,
                      );
                    },
                  ),
                  if (!petRoom)
                    Builder(
                      key: const ValueKey('guga-composer-stack'),
                      builder: (context) => Positioned(
                        top: menuOpen ? top + 4 : null,
                        left: inset,
                        right: inset,
                        bottom: withComposer ? 0 : (showPet ? base + 56 : lift),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.end,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (!external &&
                                !busy &&
                                !menuOpen &&
                                tokens > _contextWindow * .75)
                              Center(
                                child: Padding(
                                  padding: const EdgeInsets.only(bottom: 6),
                                  child: _contextHint(),
                                ),
                              ),
                            if (menu != null) Flexible(child: menu),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (_photosOpen)
              Positioned(
                top: top,
                left: 0,
                right: 0,
                bottom: 0,
                child: PhotoDrawer(
                  key: _drawerKey,
                  library: _photoLibrary,
                  thumbs: _thumbs,
                  controller: _sheet,
                  half: (drawerHeight / _sheetSpace).clamp(.2, .9),
                  instant: _photosInstant,
                  selected: [
                    for (final i in _shown)
                      if (i.photo case final p?) p.id,
                  ],
                  remaining: _remainingAttachments,
                  original: _originalImages,
                  onOriginal: _setOriginal,
                  onToggle: _togglePhoto,
                  onClose: _closePhotos,
                  onDone: () {
                    final drawer = _drawerKey.currentState;
                    drawer == null ? _closePhotos() : drawer.close();
                  },
                  onCamera: () => _pickSystemImages(true),
                  onSystemPicker: () {
                    _closePhotos();
                    _pickSystemImages(false);
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _titleText() => Text(
    incognito ? '临时对话' : (session.title.isEmpty ? '咕嘎 AI' : session.title),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
  );

  bool get _blankChat =>
      aiBuiltinEnabled &&
      session.messages.isEmpty &&
      !session.choiceLocked &&
      _turn == null &&
      _stopped == null &&
      !session.hasQueuedMessages &&
      session.pendingTask == null;

  Future<void> _choosePersonalization() async {
    if (!_blankChat || !incognito || _preparing || saving) return;
    final target = session;
    final selected = await showAiMenu<bool>(
      context,
      top: MediaQuery.paddingOf(context).top + 54,
      centered: true,
      entries: [
        AiMenuEntry(
          true,
          '使用个性化',
          Icons.check,
          subtitle: '参考长期记忆和旧对话',
          checked: target.temporaryPersonalization,
        ),
        null,
        AiMenuEntry(
          false,
          '不使用',
          Icons.check,
          subtitle: '记忆和旧对话都不会发送',
          checked: !target.temporaryPersonalization,
        ),
      ],
    );
    if (!mounted ||
        selected == null ||
        !identical(session, target) ||
        !_blankChat ||
        _preparing ||
        saving ||
        !incognito) {
      return;
    }
    setState(() => target.temporaryPersonalization = selected);
  }

  Widget titlePill() {
    if (aiBuiltinEnabled && incognito) {
      final editable = _blankChat;
      final sub = IosColors.of(context).secondary;
      final pill = AiGlass(
        radius: 22,
        child: Container(
          height: 44,
          constraints: const BoxConstraints(maxWidth: 190),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '临时对话',
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      session.temporaryPersonalization ? '个性化：开' : '个性化：关',
                      style: TextStyle(fontSize: 11.5, height: 1.2, color: sub),
                    ),
                    if (editable) ...[
                      const SizedBox(width: 2),
                      Icon(Icons.keyboard_arrow_down, size: 11, color: sub),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      );
      if (!editable) return pill;
      return AiPressable(
        radius: 22,
        onTap: _choosePersonalization,
        child: pill,
      );
    }
    final pet = livePet;
    if (pet == null ||
        session.messages.isEmpty &&
            _turn == null &&
            _stopped?.sessionId != session.id) {
      return _titleGlass(pet == null ? _titleText() : _livePetStatus(pet));
    }
    // 面对面时和首页一样显示状态；抽屉展开后她的头占着这里，标题在抽屉上。
    return ValueListenableBuilder(
      valueListenable: _petOpen,
      builder: (_, open, _) => MediaQuery.sizeOf(context).height < 600
          ? _titleGlass(_titleText())
          : IgnorePointer(
              ignoring: open,
              child: ExcludeSemantics(
                excluding: open,
                child: AnimatedOpacity(
                  opacity: open ? 0 : 1,
                  duration: const Duration(milliseconds: 180),
                  child: _titleGlass(_livePetStatus(pet)),
                ),
              ),
            ),
    );
  }

  Widget _titleGlass(Widget child) => GestureDetector(
    onTap: session.messages.isEmpty || saving || incognito ? null : rename,
    child: AiGlass(
      radius: 22,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 190),
          child: child,
        ),
      ),
    ),
  );
}
