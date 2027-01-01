part of 'assistant.dart';

class _PendingDelivery {
  _PendingDelivery(this.message, this.inputsCurrent);
  final Data message;
  final bool Function() inputsCurrent;
  ChatSession? replacement;
  bool get valid => replacement == null && inputsCurrent();
}

/// 只管理页面与轮次的归属、交接和落盘。模型调度和单轮回滚仍由 ChatDispatch、ChatTurn 负责。
extension _SessionLifecycle on _AssistantState {
  void resetContext() {
    _invalidateSessionAccess(includeBackground: false);
    setState(() {
      session.reset();
      _stopped = null;
      usage = null;
      pending.clear();
      checked.clear();
      stamps.clear();
    });
  }

  void switchSession(
    ChatSession next, {
    bool temporary = false,
    bool keepDraft = false,
    bool keepBudget = false,
  }) {
    if (saving) return;
    _petOpen.value = false;
    _petHidden = null;
    livePet?.face = PetFace.calm;
    final normal = !incognito && !temporary;
    if (!temporary &&
        _background?.target.id == next.id &&
        _background?.turn.sources.canResumeReply?.call() == false) {
      _abortBackground();
    }
    final returning = !temporary && _background?.target.id == next.id
        ? _background
        : null;
    final leaving = normal && _turn?.sent == true ? _foreground : null;
    if (leaving != null && _background != null && returning == null) {
      return notice('两个对话都在回复中，请等待其中一个完成或先停止回复');
    }
    _queue.pause();
    // 切走时尚未触发 onSent 的领取还没有成为用户消息，原位归还并暂停。
    for (final item in _queue.items) {
      if (item.state == QueueState.sending && _queue.returnUnsent(item)) {
        unawaited(_saveQueued());
      }
    }
    _editingQueue = null;
    final leavingIncognito = incognito && !(aiBuiltinEnabled && temporary);
    if (leavingIncognito) {
      for (final id in _volatileImages.keys) {
        _imageCache.remove(id);
      }
      _volatileImages.clear();
      _incognitoCardState?.clearEphemeral();
      _incognitoCardState?.dispose();
      _incognitoCardState = null;
      _incognitoUiRegistry?.disposeAll();
      _incognitoUiRegistry = null;
      _temporaryStudies = null;
    }
    if (leaving != null) {
      unawaited(_saveInterrupted(leaving));
      leaving.consents.clearOnce();
      _foreground = null;
      _activeBudget = null;
    }
    _invalidateSessionAccess(
      cancelBudget: !keepBudget,
      // 已分离的普通会话有自己的授权快照，不继承当前页的临时状态。
      includeBackground: false,
      keepReviews: normal,
    );
    if (returning != null) _background = null;
    if (leaving != null) _background = leaving;
    setState(() {
      _foreground = returning;
      if (returning != null) _activeBudget = returning.turn.run.budget;
      session = returning?.target ?? next;
      live.value = returning?.turn.run.view ?? const AgentRunView();
      _runOpen = null;
      _stopped = null;
      _pausedFollow = false;
      _preferBottom = false;
      _figureOffset = null;
      _pointerDown = false;
      _userDragging = false;
      _manualScrollDir = 0;
      incognito = aiBuiltinEnabled && temporary;
      if (incognito) _saveFiles = false;
      usage = null;
      if (!keepDraft) {
        input.clear();
        _clearAttachments();
        _saveFiles = false;
        _photosOpen = false;
      }
      undo = null;
      pending.clear();
      checked.clear();
      stamps.clear();
      opened.clear();
      _answers.clear();
      savedMemories.clear();
      _chatTitles.clear();
      _restoreNotices();
    });
    if (normal) {
      if (next.reviewJob != null) _queueReview(next);
      _periodicReviewer?.flush();
    }
    bottom(force: true);
  }

  void _handleSessionLifecycle(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _recheckMemorySources();
      for (final owner in [_foreground, _background]) {
        final q = owner?.question;
        if (q != null && !DateTime.now().isBefore(q.expires)) q.expire();
      }
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _savingTurn?.waitingAction = null;
      _pauseQueue();
    } else if (state == AppLifecycleState.resumed && _turn == null) {
      unawaited(_sendNext());
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _summaries.stopWriting();
    }
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _periodicReviewer?.flush();
    }
    if (state == AppLifecycleState.paused) unawaited(_saveGuide());
    if (state == AppLifecycleState.paused &&
        (_turn != null || _background != null)) {
      // 已发出的一轮在后台继续，回到前台照常显示。只撤销待确认的记忆写入，
      // 并先把问题落盘，系统在后台回收进程时不会连问题带会话一起丢掉。
      _confirmations.rejectAll();
      if (_foreground case final running?) {
        unawaited(_saveInterrupted(running));
      } else {
        _invalidateSessionAccess(
          includeBackground: false,
          preserveSummary: true,
          keepReviews: true,
        );
      }
      if (_background case final running?) {
        unawaited(_saveInterrupted(running));
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      final kept = _captureRunning();
      _invalidateSessionAccess(
        rebuild: true,
        includeBackground: state == AppLifecycleState.detached,
        preserveSummary: state == AppLifecycleState.paused,
        keepReviews: state == AppLifecycleState.paused,
      );
      if (kept != null && mounted) setState(() => _stopped = kept);
    }
  }

  void _abortTurn({
    bool cancelBudget = true,
    bool rebuild = false,
    bool deleting = false,
    bool preserveSummary = false,
    bool userStop = false,
  }) {
    if (!preserveSummary) _summaries.cancel();
    if (cancelBudget) {
      _activeBudget?.cancel();
      _activeBudget = null;
      _savingTurn?.waitingAction = null;
      _savingTurn = null;
    }
    final running = _foreground;
    if (running == null) return;
    // 工作区切换通知中仍可能点到旧页面的停止键。停止属于原会话，
    // 即使页面已不能继续接收回答，也要保留用户的停止操作。
    final leaving = userStop && term.id != running.target.term;
    final keepStop = userStop && (leaving || running.turn.canResumeReply);
    if (userStop && !keepStop) running.turn.keepInterrupted = true;
    _foreground = null;
    _cancel(running, deleting: deleting, userStop: keepStop, leaving: leaving);
    if (rebuild && mounted) setState(() {});
  }

  void _cancel(
    _PageTurn running, {
    bool deleting = false,
    bool userStop = false,
    bool leaving = false,
  }) {
    final turn = running.turn;
    final question = running.question;
    if (question != null && !question.result.isCompleted) {
      final closed = question.request.end(AskStatus.dismissed);
      running.target.recordQuestion(question.runId, closed);
      question.finish(closed);
    }
    final recovery = running.recovery;
    // 已保存的中断问题在内存中也要保留，否则切回后再发送会覆盖磁盘上的问题。
    final keep =
        !deleting &&
            turn.sent &&
            (userStop || running.keepRow || turn.keepInterrupted)
        ? turn.interruptedCopy(
            reason: userStop ? '已停止' : null,
            retainReply: userStop,
            leaving: leaving,
          )
        : null;
    if (keep != null) {
      turn.keepInterrupted = true;
    } else if (!deleting && recovery != null) {
      unawaited(
        recovery.discard().catchError((Object _) {
          if (mounted) notice('未能清除本次恢复点');
        }),
      );
    }
    turn.finish(success: false);
    if (keep != null) {
      _restoreInterrupted(running.target, keep);
      if (!running.temporary) unawaited(_persistSession(running.target));
    }
  }

  void _restoreInterrupted(ChatSession target, ChatSession copy) {
    target
      ..messages = copy.messages
      ..provider = copy.provider
      ..title = copy.title
      ..pendingTask = null;
  }

  void _abortBackground({bool deleting = false}) {
    final running = _background;
    _background = null;
    if (running != null) _cancel(running, deleting: deleting);
  }

  void _invalidateSessionAccess({
    bool cancelBudget = true,
    bool rebuild = false,
    bool includeBackground = true,
    bool keepReviews = false,
    bool preserveSummary = false,
  }) {
    if (!keepReviews) {
      _periodicReviewer?.cancel();
    }
    _memoryEpoch++;
    if (_lastPdfLesson != null) {
      _lastPdfLesson = null;
      // 暂停可能没有活跃请求触发重建，清单里的解析页也须撤下入口。避开标签切换的构建期。
      final messages = session.messages;
      scheduleMicrotask(() => _studyShelf.refreshPages(messages));
    }
    _queue.pause();
    _abortTurn(
      cancelBudget: cancelBudget,
      rebuild: rebuild,
      preserveSummary: preserveSummary,
    );
    if (includeBackground) {
      _accessEpoch++;
      _abortBackground();
      // 后台完成时，页面或已打开的侧栏仍可能持有正在写盘的会话对象。
      // 撤权要同步撤回这份正文，不能让它随下一次普通保存重新出现。
      for (final turn in _pendingDeliveries.keys) {
        _withdrawDelivery(turn);
      }
      _pendingDeliveries.clear();
      _chatTitles.clear();
    }
    providerConsents.clearOnce();
    _confirmations.rejectAll();
  }

  Future<void> _saveInterrupted(_PageTurn running) async {
    if (running.temporary || !running.turn.sent) return;
    final copy = running.turn.interruptedCopy();
    if (copy == null) return;
    running.turn.keepInterrupted = true;
    copy.pendingTask = running.recovery?.pending;
    await _persistSession(copy);
  }

  /// 本轮被打断时保留问题，和手动停止一样可以重发或修改。
  StoppedTurn? _captureRunning() {
    final running = _turn;
    if (_foreground?.keepRow == true && running?.sent == true) return null;
    if (running == null || !identical(running.target, session)) return null;
    final leaving = !widget.active || term.id != running.target.term;
    if (!leaving && !running.canResumeReply) return null;
    final stopped = running.captureStopped(leaving: leaving);
    if (stopped?.process case final record?) _processOpen[record] = _runOpen;
    return stopped;
  }

  // 返回前台或关闭记忆管理页时同步检查。不能等写盘结束才收起正文和复制入口。
  void _recheckMemorySources() {
    if (!mounted) return;
    final turn = _turn;
    if (turn != null && turn.sent && !turn.canResumeReply) {
      turn.keepInterrupted = true;
      _abortTurn(rebuild: true);
    }
    for (final entry in _pendingDeliveries.entries) {
      final delivery = entry.value;
      if (delivery.replacement == null && !delivery.inputsCurrent()) {
        if (_withdrawDelivery(entry.key) != null &&
            identical(session, entry.key.target)) {
          setState(() {});
        }
      }
    }
  }

  ChatSession? _withdrawDelivery(ChatTurn turn) {
    final target = turn.target;
    final delivery = _pendingDeliveries[turn];
    if (delivery == null) return null;
    if (delivery.replacement != null) return delivery.replacement;
    final message = delivery.message;
    if (!identical(target.messages.lastOrNull, message)) return null;
    final copy = turn.interruptedCopy(retainReply: false);
    if (copy == null) return null;
    pending.remove(message);
    checked.remove(message);
    stamps.remove(message);
    if (target.reviewJob?['answer'] == target.messages.length - 1) {
      target.reviewJob = null;
    }
    turn.rollbackUnsent();
    _restoreInterrupted(target, copy);
    copy.pendingTask = null;
    delivery.replacement = copy;
    return copy;
  }

  // 后台回答收尾时已释放任务槽。提交仍须核对原接口和授权，不能只看当前页面。
  Future<bool> _saveTurnResult(
    ChatTurn turn,
    ChatSession result,
    AiEndpoint? backgroundProvider,
    bool Function() memoryInputsCurrent,
  ) async {
    if (backgroundProvider == null) return _persistSession(result);
    final access = _accessEpoch;
    if (turn.target.messages.lastOrNull case final message? when turn.sent) {
      _pendingDeliveries[turn] = _PendingDelivery(message, memoryInputsCurrent);
    }
    try {
      final disk = storage;
      late final int version;
      bool current() =>
          mounted &&
          widget.active &&
          access == _accessEpoch &&
          term.id == result.term &&
          endpoint == backgroundProvider &&
          disk.versionOf(result.id) == version;
      var replacing = false;
      var accepted = false;
      final write = disk.saveWithSanitizer(
        result,
        stripInternalProtocol: aiBuiltinEnabled ? visibleReply : null,
        cancelBeforeCommit: () {
          if (!current()) return true;
          if (replacing) return false;
          accepted = _pendingDeliveries[turn]?.valid ?? memoryInputsCurrent();
          return !accepted;
        },
        replacementOnCancel: () {
          // 只有本轮仍拥有的快照可退回到原问题。切号、删除或新一轮写入直接取消。
          if (!current()) return null;
          final safe = _withdrawDelivery(turn);
          if (safe == null) return null;
          replacing = true;
          if (identical(session, turn.target)) setState(() {});
          return safe;
        },
      );
      version = disk.versionOf(result.id);
      await write;
      return current() && accepted;
    } catch (_) {
      notice('会话保存失败，请检查可用空间');
      return false;
    } finally {
      _pendingDeliveries.remove(turn);
    }
  }

  Future<void> persist() async {
    if (incognito) return;
    await _persistSession(session);
  }

  Future<bool> _persistSession(ChatSession target) async {
    try {
      target.sanitize(
        stripInternalProtocol: aiBuiltinEnabled ? visibleReply : null,
      );
      await storage.save(target);
      return true;
    } catch (_) {
      notice('会话保存失败，请检查可用空间');
      return false;
    }
  }
}
