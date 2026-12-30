part of 'assistant.dart';

extension _ChatSidebar on _AssistantState {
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
    late final hasPractice = _courses().isNotEmpty;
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
                          nav(AiIcons.edit, '复习', reviewInChat),
                          if (hasPractice)
                            nav(AiIcons.book, '练习记录', practiceRecords),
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
