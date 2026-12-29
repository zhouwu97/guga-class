part of 'assistant.dart';

/// 一次性记忆提议与所属消息、过程行和过期计时器一起登记和清理。
class _MemoryConfirmations {
  final _pending = <Data, List<PendingMemoryConfirmation>>{};
  final _approvalRows = Expando<int>();
  final _expiry = <PendingMemoryConfirmation, Timer>{};
  final _unresolved = <Data, int>{};
  int _resolving = 0;

  List<PendingMemoryConfirmation>? operator [](Data message) =>
      _pending[message];
  bool unresolved(Data message) => _unresolved.containsKey(message);
  bool get blocksQueue =>
      _resolving > 0 || _pending.values.any((actions) => actions.isNotEmpty);

  void add(
    Data message,
    PendingMemoryConfirmation action,
    VoidCallback expired,
  ) {
    final rows = ProcessStep.read(message);
    final pending = [
      for (final (i, s) in rows.indexed)
        if (s.waitingMemory) i,
    ];
    _approvalRows[action] = pending.elementAtOrNull(
      _pending[message]?.length ?? 0,
    );
    (_pending[message] ??= []).add(action);
    _unresolved[message] = (_unresolved[message] ?? 0) + 1;
    _expiry[action] = Timer(action.expires.difference(DateTime.now()), expired);
  }

  // 点击和过期可能在同一帧到达。只有先领取的入口可以处理这次提议。
  bool claim(Data message, PendingMemoryConfirmation action) {
    if (_pending[message]?.remove(action) != true) return false;
    _expiry.remove(action)?.cancel();
    _resolving++;
    return true;
  }

  void finish() => _resolving--;

  void reject(Data? message, Iterable<PendingMemoryConfirmation> actions) {
    if (message != null) _cancelWaitingRows(message);
    for (final action in actions) {
      action.reject();
      _expiry.remove(action)?.cancel();
      _pending[message]?.remove(action);
    }
  }

  void rejectAll() {
    for (final message in _pending.keys) {
      _cancelWaitingRows(message);
    }
    for (final entry in _expiry.entries) {
      entry.key.reject();
      entry.value.cancel();
    }
    _expiry.clear();
    _pending.clear();
    _unresolved.clear();
  }

  void _cancelWaitingRows(Data message) {
    final rows = ProcessStep.read(message);
    if (!rows.any((s) => s.waitingMemory)) return;
    message['processSteps'] = [
      for (final s in rows) (s.waitingMemory ? s.cancelled : s).toJson(),
    ];
  }

  // 超时、离开会话或写入失败只关闭操作入口，仍然只允许回查用户的问题。
  bool record(
    Data message,
    PendingMemoryConfirmation action, {
    required bool resolved,
    String? failure,
  }) {
    final remaining = _unresolved[message];
    if (remaining == null) return false;
    var changed = false;
    if (resolved) {
      if (remaining > 1) {
        _unresolved[message] = remaining - 1;
      } else {
        _unresolved.remove(message);
        changed = message.remove('pendingMemory') == true;
      }
    }
    if (failure != null &&
        (message['toolNames'] as List? ?? const []).any(
          (e) => e == 'update_memory' || e == 'forget_memory',
        )) {
      message['applicationNote'] = ActionReceipts.withMemoryFailure(
        message['applicationNote'] as String?,
      );
      changed = true;
    }
    final i = _approvalRows[action];
    final steps = ProcessStep.read(message);
    if (i != null && i < steps.length && steps[i].waitingMemory) {
      steps[i] = steps[i].withResult(
        status: failure == null ? StepStatus.done : StepStatus.failed,
        reason: failure ?? '',
      );
      message['processSteps'] = [for (final step in steps) step.toJson()];
      changed = true;
    }
    return changed;
  }
}

extension _MemoryConfirmationHost on _AssistantState {
  void _queueConfirmation(Data message, PendingMemoryConfirmation action) {
    _confirmations.add(message, action, () {
      if (mounted) _resolveMemory(message, action, null);
    });
  }

  Future<void> _resolveMemory(
    Data message,
    PendingMemoryConfirmation action,
    bool? accept,
  ) async {
    if (!_confirmations.claim(message, action)) return;
    setState(() {});

    void settled({required bool resolved, String? failure}) {
      if (!mounted || !session.messages.contains(message)) return;
      final changed = _confirmations.record(
        message,
        action,
        resolved: resolved,
        failure: failure,
      );
      if (changed && !busy) unawaited(persist());
    }

    try {
      if (accept != true) {
        action.reject();
        settled(
          resolved: accept == false,
          failure: accept == false ? '已拒绝' : '已过期',
        );
        return;
      }
      final epoch = _memoryEpoch;
      bool current() =>
          mounted &&
          widget.active &&
          term.id == termId &&
          epoch == _memoryEpoch &&
          _confirmations.unresolved(message) &&
          session.messages.contains(message);
      try {
        final outcome = await memoryService!.confirm(
          action,
          policy: _buildMemoryPolicy(),
          stillActive: current,
        );
        if (!current()) return;
        notice(outcome.message);
        settled(resolved: outcome.ok, failure: outcome.ok ? null : '更新失败');
        if (outcome.ok) {
          // 内容已经落盘，先同步确认状态。缓存重读期间仍需阻止下一轮发送。
          setState(() {});
          await _refreshMemoryCache();
        }
      } catch (_) {
        settled(resolved: false, failure: '更新失败');
        if (current()) notice('记忆更新失败');
      }
    } finally {
      _confirmations.finish();
      if (mounted) {
        setState(() {});
        unawaited(_sendNext());
      }
    }
  }

  Widget _memoryAsk(Data m, PendingMemoryConfirmation action) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          const Text('记忆变更 · 5 分钟内有效'),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 180),
            child: SingleChildScrollView(child: Text(action.summary)),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => _resolveMemory(m, action, false),
                child: const Text('拒绝'),
              ),
              TextButton(
                onPressed: () => _resolveMemory(m, action, true),
                child: const Text('确认变更'),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}
