part of 'assistant.dart';

/// 取出和编辑都在当前会话同步改修订号。存储层按调用顺序加密写入快照。
extension _QueueHost on _AssistantState {
  ChatQueue get _queue => session.queueFor(incognito: incognito);

  bool get _canDispatch =>
      mounted &&
      widget.active &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      termId == term.id &&
      termId == session.term &&
      !external;
  bool get _waitingForCard =>
      _asking ||
      pending.isNotEmpty ||
      _confirmations.values.any((v) => v.isNotEmpty) ||
      _resolvingMemory > 0;

  String? _invalidQueuedText(String text) {
    if (text.trim().isEmpty) return '请输入内容';
    if (TurnInput.containsCredential(profiles, text)) return '请先移除密钥';
    if (estimateTokens(text) > profiles.effectiveWindow) return '内容太长，请缩短后再试';
    return null;
  }

  Future<bool> _saveQueued() {
    if (incognito) return Future.value(true);
    final owner = _foreground;
    if (owner == null) return _persistSession(session);
    final turn = owner.turn;
    final interrupted = turn.sent ? turn.interruptedCopy() : null;
    if (interrupted != null) turn.keepInterrupted = true;
    // 首轮没有已提交消息也要写。已发送的用户消息和队列对账编号必须一起保存。
    final copy = interrupted ?? turn.committedCopy();
    copy.pendingTask = owner.recovery?.pending;
    return _persistSession(copy);
  }

  void _pauseQueue() {
    final q = _queue;
    if (q.items.isEmpty) return;
    q.pause();
    if (mounted) setState(() {});
  }

  AiSkill? _queuedSkill(QueuedMessage item) =>
      AiSkill.values.where((skill) => skill.name == item.skill).firstOrNull;

  Future<void> _enqueue() async {
    if (!_canDispatch || _turn == null || _addingQueue) return;
    if (_shown.isNotEmpty) return notice('带附件的消息不能排队，请等回复结束再发');
    final q = _queue;
    if (q.full) return notice('最多排三条，草稿已保留');
    final text = input.text;
    if (_invalidQueuedText(text) case final reason?) return notice(reason);
    final selected = _draftSkill;
    final item = q.enqueue(text.trim(), skill: selected?.name);
    if (item == null) return;
    setState(() => _addingQueue = true);
    final saved = await _saveQueued();
    _addingQueue = false;
    if (!mounted || !identical(q, _queue)) return;
    setState(() {
      if (!saved) {
        q.withdraw(item);
        q.pause();
      } else if (input.text == text && _draftSkill == selected) {
        _draftSkill = null;
        _suggestion = '';
        input.clear();
      }
    });
    if (saved) unawaited(_sendNext());
  }

  Future<void> _withdraw(QueuedMessage item) async {
    final target = session;
    final q = _queue;
    final draft = input.text;
    if (draft.isNotEmpty) {
      final append = await showIosDialog<bool>(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: const Text('输入框里已有草稿'),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('追加到草稿'),
            ),
          ],
        ),
      );
      if (!mounted ||
          append != true ||
          !identical(target, session) ||
          !identical(_queue, q) ||
          input.text != draft) {
        return;
      }
    }
    final text = draft.isEmpty ? item.text : '$draft\n${item.text}';
    if (estimateTokens(text) > profiles.effectiveWindow) {
      return notice('草稿太长，请先整理输入框');
    }
    if (!q.withdraw(item)) return notice('这条消息已变动，请先查看对话');
    setState(
      () => input.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      ),
    );
    if (draft.isEmpty) {
      if (_queuedSkill(item) case final skill?) _selectSuggestion(skill);
    }
    final saved = await _saveQueued();
    if (!mounted || !identical(q, _queue)) return;
    if (!saved) return _pauseQueue();
    await _sendNext();
  }

  /// 这里是唯一的发送入口。领取后即锁住这条修订，不能在等写盘时重复领取。
  Future<void> _sendNext([QueuedMessage? immediate]) async {
    if (!_canDispatch || saving || _addingQueue) return;
    final previous = _foreground;
    if (previous != null && immediate == null ||
        previous == null && _preparing) {
      return;
    }
    final target = session;
    final q = _queue;
    final claim = q.claim(
      immediate: immediate,
      editingId: _editingQueue?.id,
      waitingForCard: _waitingForCard,
    );
    if (claim == null) return;
    if (claim.skill != null && _queuedSkill(claim) == null) {
      q.returnUnsent(claim);
      _pauseQueue();
      await _saveQueued();
      if (mounted && identical(q, _queue)) notice('找不到这条消息选的技能，已暂停排队。请撤回后重新选择');
      return;
    }
    final route = endpoint;
    final epoch = _memoryEpoch;
    bool current() =>
        mounted &&
        identical(session, target) &&
        identical(q, _queue) &&
        epoch == _memoryEpoch &&
        !q.paused &&
        q.items.contains(claim) &&
        route == endpoint &&
        _canDispatch;
    setState(() {});
    try {
      if (previous != null) {
        // 同步锁定旧轮再停。这里与手动停止分开，绝不能停止后来启动的轮次。
        if (!identical(previous, _foreground) ||
            !previous.turn.sent ||
            !previous.turn.active()) {
          return;
        }
        _abortTurn(rebuild: true, userStop: true);
        providerConsents.clearOnce();
        await previous.finished.future;
        if (!current() || busy) return;
      }
      if (!_canDispatch ||
          !await _saveQueued() ||
          !current() ||
          busy ||
          _waitingForCard) {
        return;
      }
      if (_invalidQueuedText(claim.text) case final reason?) {
        return notice(reason);
      }
      await request(queued: claim);
    } finally {
      // onSent 会将编号与用户行一起取走。只退回确定尚未发送的领取。
      if (mounted &&
          identical(target, session) &&
          identical(q, _queue) &&
          q.returnUnsent(claim)) {
        setState(() {});
        await _saveQueued();
      }
    }
  }

  Widget _queueArea(BuildContext context, {required double bottom}) {
    final q = _queue;
    final media = MediaQuery.of(context);
    final room =
        media.size.height -
        math.max(media.viewInsets.bottom, bottom) -
        media.viewPadding.top;
    return Padding(
      padding: EdgeInsets.fromLTRB(12, 4, 12, bottom + 8),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: math.max(60, math.min(room * .4, room - 250)),
        ),
        child: TextFieldTapRegion(
          child: QueueComposer(
            key: ValueKey(q.owner),
            items: q.items,
            paused: q.paused,
            waitingForCard: _waitingForCard,
            onEditingChanged: (item, editing) {
              if (!mounted || !identical(q, _queue)) return;
              if (editing) {
                _editingQueue = item;
              } else if (identical(_editingQueue, item)) {
                _editingQueue = null;
                unawaited(_sendNext());
              }
            },
            onEdit: (item, text) {
              if (_invalidQueuedText(text) case final reason?) return reason;
              if (!identical(q, _queue) || q.edit(item, text.trim()) == null) {
                return '这条消息已变动';
              }
              setState(() {});
              unawaited(
                _saveQueued().then((saved) {
                  if (!saved && mounted && identical(q, _queue)) _pauseQueue();
                }),
              );
              return null;
            },
            onWithdraw: _withdraw,
            onSendNow: _sendNext,
            onResume: () {
              if (!identical(q, _queue)) return;
              setState(q.resume);
              unawaited(_sendNext());
            },
          ),
        ),
      ),
    );
  }
}
