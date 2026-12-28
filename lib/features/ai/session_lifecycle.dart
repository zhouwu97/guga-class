part of 'assistant.dart';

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
    _foreground = null;
    _cancel(running, deleting: deleting, userStop: userStop);
    if (rebuild && mounted) setState(() {});
  }

  void _cancel(
    _PageTurn running, {
    bool deleting = false,
    bool userStop = false,
  }) {
    final turn = running.turn;
    final question = running.question;
    if (question != null && !question.result.isCompleted) {
      final closed = question.request.end(AskStatus.dismissed);
      running.target.recordQuestion(question.runId, closed);
      question.finish(closed);
    }
    final recovery = running.recovery;
    // 回滚暂存消息之前先截取安全片段。队列已转为用户消息，不能随回滚消失。
    final keep = !deleting && (userStop || running.keepRow) && turn.sent
        ? turn.interruptedCopy(reason: '已停止', retainReply: userStop)
        : null;
    if (keep != null) {
      turn.keepInterrupted = true;
    } else if (!deleting && turn.keepInterrupted) {
      unawaited(_saveInterrupted(running, stopped: true));
    } else if (!deleting && recovery != null) {
      unawaited(
        recovery.discard().catchError((Object _) {
          if (mounted) notice('未能清除本次恢复点');
        }),
      );
    }
    turn.finish(success: false);
    if (keep != null) {
      running.target
        ..messages = keep.messages
        ..provider = keep.provider
        ..title = keep.title
        ..pendingTask = null;
      if (!running.temporary) unawaited(_persistSession(running.target));
    }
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
    _queue.pause();
    _abortTurn(
      cancelBudget: cancelBudget,
      rebuild: rebuild,
      preserveSummary: preserveSummary,
    );
    if (includeBackground) {
      _accessEpoch++;
      _abortBackground();
      _chatTitles.clear();
    }
    providerConsents.clearOnce();
    _confirmations.rejectAll();
  }

  Future<void> _saveInterrupted(
    _PageTurn running, {
    bool stopped = false,
  }) async {
    if (running.temporary || !running.turn.sent) return;
    // 普通切走或应用暂停前，前台对话已经交付的片段可以保留。
    // 分离后收到的内容仍须按来源核对，撤权时不保留本次响应。
    final delivered = identical(_foreground, running);
    final copy = running.turn.interruptedCopy(
      reason: stopped ? '已停止' : null,
      retainReply: stopped ? false : (delivered ? true : null),
    );
    if (copy == null) return;
    running.turn.keepInterrupted = true;
    if (!stopped) copy.pendingTask = running.recovery?.pending;
    await _persistSession(copy);
  }

  /// 本轮被打断时保留问题，和手动停止一样可以重发或修改。
  StoppedTurn? _captureRunning() {
    final running = _turn;
    if (_foreground?.keepRow == true && running?.sent == true) return null;
    if (running == null || !identical(running.target, session)) return null;
    final stopped = running.captureStopped();
    if (stopped?.process case final record?) _processOpen[record] = _runOpen;
    return stopped;
  }

  // 后台回答收尾时已释放任务槽。提交仍须核对原接口和授权，不能只看当前页面。
  Future<bool> _saveTurnResult(
    ChatSession result,
    AiEndpoint? backgroundProvider,
  ) {
    if (backgroundProvider == null) return _persistSession(result);
    final access = _accessEpoch;
    return _persistSession(
      result,
      current: () =>
          mounted &&
          widget.active &&
          access == _accessEpoch &&
          term.id == result.term &&
          endpoint == backgroundProvider,
    );
  }

  Future<void> persist() async {
    if (incognito) return;
    await _persistSession(session);
  }

  Future<bool> _persistSession(
    ChatSession target, {
    bool Function()? current,
  }) async {
    try {
      if (current != null) {
        // 切走的对话已保留中断快照。只允许仍有效的回答覆盖它。
        final disk = storage;
        late final int version;
        var cancelled = false;
        final write = disk.saveWithSanitizer(
          target,
          stripInternalProtocol: aiBuiltinEnabled ? visibleReply : null,
          cancelBeforeCommit: () =>
              cancelled = !current() || disk.versionOf(target.id) != version,
        );
        version = disk.versionOf(target.id);
        await write;
        return !cancelled && current();
      }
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
