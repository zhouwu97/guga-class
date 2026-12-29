part of 'assistant.dart';

extension _MemoryHost on _AssistantState {
  void _dismissMemoryGuide() {
    if (_guideVisible) ScaffoldMessenger.of(context).removeCurrentSnackBar();
    _guideVisible = false;
  }

  void _showMemoryGuide() {
    if (!mounted || !widget.active || _guidePrefs == null || memoryGuideSeen) {
      return;
    }
    memoryGuideSeen = true;
    notice(
      !memoryEnabled
          ? '记忆已关闭。可在「管理记忆」中了解和调整。'
          : autoMemory
          ? '自动记忆已开启，可在消息下撤销。发送记忆前会先征得接口授权。'
          : '自动记忆已关闭。可在「管理记忆」中了解和调整。',
    );
    _guideVisible = true;
    // 总开关关闭时，旧会话回放保持只读，离开页面时才保存引导标记。
    if (memoryEnabled) unawaited(_saveGuide());
  }

  Future<void> _saveGuide() async {
    final original = _guidePrefs;
    if (original == null || !memoryGuideSeen) return;
    _guidePrefs = null;
    try {
      await storage.savePrefs({...original, 'memory_guide_seen': true});
    } catch (_) {
      if (mounted) notice('未能保存引导状态');
    }
  }

  bool get _canDisplayMemory =>
      aiBuiltinEnabled &&
      !incognito &&
      term.id == termId &&
      memoryEnabled &&
      memory?.readOnlyProtected == false &&
      capabilityPolicy.allows(AiCapability.readMemory);

  Future<void> _refreshMemoryCache() async {
    if (!mounted || !_canDisplayMemory) return;
    final epoch = _memoryEpoch;
    try {
      final list = await memory!.load();
      if (!mounted || epoch != _memoryEpoch || !_canDisplayMemory) return;
      setState(() {
        _memoryById
          ..clear()
          ..addAll({for (final m in list) m.id: m});
        _restoreNotices();
        for (final changes in savedMemories.values) {
          changes.removeWhere(
            (n) => !n.undone && !_memoryById.containsKey(n.item.id),
          );
        }
      });
    } catch (_) {}
  }

  bool get _reviewIdle =>
      _foreground == null && !_preparing && _background == null;

  void _wakeReview() {
    if (!_reviewIdle) return;
    _reviewWait?.complete();
    _reviewWait = null;
  }

  Future<void> _awaitDelivery() async {
    if (!mounted || _reviewIdle) return;
    await (_reviewWait ??= Completer<void>()).future;
  }

  Future<void> _recoverReviews() async {
    try {
      await Future.wait([_preferencesReady, _profilesReady]);
      if (!mounted ||
          !memoryReviewSeen ||
          !_buildMemoryPolicy()
              .evaluate(MemoryOperation.periodicReview)
              .isAllowed) {
        return;
      }
      await for (final record in storage.newestEncrypted()) {
        if (!mounted || incognito) return;
        if (record.term != termId ||
            record.reviewJob == null ||
            record.id == session.id) {
          continue;
        }
        _queueReview(record);
      }
    } catch (_) {
      // 解不开的会话没有整理资格，不能为此读取旧明文存档。
    }
  }

  void _queueReview(
    ChatSession target, {
    ModelAdapter? adapter,
    Future<void>? afterSummary,
  }) {
    final reviewer = periodicReviewer;
    final e = endpoint;
    final job = target.reviewJob;
    if (!memoryReviewSeen ||
        reviewer == null ||
        e == null ||
        job == null ||
        job['route'] != ModelAdapter.identity(e)) {
      return;
    }
    final version = storage.versionOf(target.id);
    MemoryPolicy? current() {
      if (!mounted ||
          incognito ||
          endpoint != e ||
          term.id != target.term ||
          (!identical(session, target) &&
              (session.id == target.id ||
                  storage.versionOf(target.id) != version))) {
        return null;
      }
      final policy = _buildMemoryPolicy(reviewSession: target.id);
      return policy.evaluate(MemoryOperation.periodicReview).isAllowed
          ? policy
          : null;
    }

    reviewer.schedule(target.id, () async {
      // 到达闲置线或切走时可能仍在写摘要。等同轮预写结算后，再核对授权和费用。
      if (afterSummary != null) await afterSummary;
      await _awaitDelivery();
      final policy = current();
      if (policy == null ||
          !identical(job, target.reviewJob) ||
          !reviewer.shouldTrigger(target, policy) ||
          (job['after'] as int? ?? 0) > DateTime.now().millisecondsSinceEpoch) {
        return;
      }
      final index = job['answer'];
      if (index is! int ||
          index < target.historyFrom ||
          index >= target.messages.length) {
        return;
      }
      final answer = target.messages[index];
      final metrics = answer['runMetrics'];
      final remaining = PeriodicMemoryReviewer.smallBudget(
        profiles.taskLimits,
        spentMicros: metrics is Map
            ? (metrics['estimatedMicros'] as int? ?? 0)
            : 0,
      );
      if (remaining == null) return;
      try {
        final result = await reviewer.runIfDue(
          session: target,
          endpoint: e,
          policy: policy,
          currentPolicy: current,
          // 重启补审或接着处理下一批时没有前台运行对象，仍沿用同一接口的已确认协议。
          adapter: adapter ?? profiles.adapterFor(e),
          budget: remaining,
          canCommit: () => _reviewIdle,
          waitForIdle: _awaitDelivery,
        );
        await _awaitDelivery();
        if (current() == null ||
            !identical(target.messages.elementAtOrNull(index), answer)) {
          return;
        }
        final delta = result.usage;
        if (metrics is Map && delta.isNotEmpty) {
          for (final entry in delta.entries) {
            metrics[entry.key] = (metrics[entry.key] ?? 0) + entry.value;
          }
          for (final (key, label) in const [
            ('modelRequests', 'reviewRequests'),
            ('inputTokens', 'reviewInputTokens'),
            ('outputTokens', 'reviewOutputTokens'),
            ('reportedTokens', 'reviewTokens'),
          ]) {
            if (delta[key] != null) {
              metrics[label] = (metrics[label] ?? 0) + delta[key]!;
            }
          }
          if (result.unknownRequests > 0) {
            metrics['reviewUnknownRequests'] =
                (metrics['reviewUnknownRequests'] ?? 0) +
                result.unknownRequests;
          }
        }
        DecisionDiagnostics.logMemoryReview(
          requests: delta['modelRequests'] ?? 0,
          totalTokens: result.reportedTokens,
          inputTokens: delta['inputTokens'],
          outputTokens: delta['outputTokens'],
          unknownRequests: result.unknownRequests,
        );
        if (identical(target.reviewJob, job)) {
          if (result.executed && !reviewer.shouldTrigger(target, policy)) {
            target.reviewJob = null;
          } else {
            job.remove('budget');
            if (!result.executed) {
              final failures = ((job['failures'] as int? ?? 0) + 1).clamp(1, 6);
              job['failures'] = failures;
              job['after'] = DateTime.now()
                  .add(Duration(minutes: 5 << (failures - 1)))
                  .millisecondsSinceEpoch;
            }
          }
        }
        if (result.changes.isNotEmpty) {
          setState(() {
            for (final change in result.changes) {
              for (final old in change.merged) {
                _memoryById.remove(old.id);
              }
              _memoryById[change.item.id] = change.item;
            }
            if (identical(session, target)) _restoreNotices();
          });
        }
        // 只写原会话。切走后不在新页面发消息，也不保存尚未提交的新提问。
        await storage.save(target);
        if (result.executed && identical(target.reviewJob, job)) {
          _queueReview(target);
        }
      } finally {
        remaining.cancel();
      }
    });
  }

  void _restoreNotices() {
    if (!_canDisplayMemory) return;
    final rows = session.messages;
    for (final item in _memoryById.values) {
      final ev = item.evidence;
      if (item.source != MemorySource.periodic &&
              item.source != MemorySource.explicit ||
          ev == null ||
          ev.sessionId != session.id ||
          !_buildMemoryPolicy().canAccessScope(
            scope: item.scope.name,
            itemWorkspaceId: item.workspaceId,
            itemSessionId: item.sessionId,
          )) {
        continue;
      }
      final id = ev.messageId;
      final i = id != null && id.startsWith('m')
          ? int.tryParse(id.substring(1))
          : null;
      if (i == null ||
          i < session.accessFrom ||
          i + 1 >= rows.length ||
          rows[i]['sentAt'] != ev.timestamp ||
          rows[i].containsKey('continues') ||
          rows[i]['role'] != 'user' ||
          rows[i + 1]['role'] != 'assistant' ||
          ev.quote == null ||
          !(rows[i]['content'] as String).contains(ev.quote!)) {
        continue;
      }
      if (item.revision > 1 && item.undoItems.isEmpty) continue;
      final list = savedMemories[rows[i + 1]] ??= [];
      if (list.any((n) => n.item.id == item.id)) continue;
      list.add(
        SavedMemoryNotice(
          item: item,
          previous: item.undoItems.firstOrNull,
          merged: item.undoItems.skip(1).toList(),
          updatedExisting: item.undoItems.isNotEmpty,
        ),
      );
    }
  }

  MemoryPolicy _buildMemoryPolicy({
    String? providerUrl,
    _PageTurn? owner,
    String? reviewSession,
  }) => MemoryPolicy(
    builtinEnabled: aiBuiltinEnabled,
    incognito: owner?.temporary ?? incognito,
    temporaryPersonalization:
        (owner?.target ?? session).temporaryPersonalization,
    memoryEnabled: memoryEnabled && memoryReviewSeen,
    autoMemory: autoMemory && memoryReviewSeen,
    referenceChats: referenceChats && memoryReviewSeen,
    credentials: profiles.reservedTokens,
    periodicReviewTurns: periodicReviewTurns,
    providerUrl: providerUrl ?? endpoint?.url,
    consents: owner?.consents ?? providerConsents,
    capabilities: capabilityPolicy,
    activeWorkspaceId: owner?.target.term ?? termId,
    activeSessionId: reviewSession ?? owner?.target.id ?? session.id,
    storeReadOnlyProtected: memory?.readOnlyProtected ?? false,
  );
}
