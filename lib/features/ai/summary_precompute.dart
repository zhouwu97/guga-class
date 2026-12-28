part of 'chat_dispatch.dart';

/// 只保留这一轮已经获准的协议与历史。后台不能复用已结束的回答、预算或授权闭包。
class _SummarySeed {
  _SummarySeed(SummaryPrefix first, this.threshold)
    : window = first.window,
      input = first.input,
      output = first.output,
      room = first.historyRoom(),
      updates = first.updates,
      written = first.written,
      header = first.header,
      tools = [...first.tools],
      history = [...first.history],
      revisions = first.revisions;
  final int window, input, output, threshold, room;
  final Data header;
  final Map<Data, ProjectedUpdate> updates;
  final String? written;
  final List<Data> tools, history;
  final Map<Data, Map<String, int>> revisions;

  SummaryPrefix prefix(AiEndpoint endpoint, void Function() authorize) {
    final projection = AgentContext('', history.length, null)
      ..replayTools = {
        for (final tool in tools)
          if (tool['function']?['name'] case final String name) name,
      };
    return (
      endpoint: endpoint,
      header: header,
      written: written,
      revisions: revisions,
      updates: updates,
      tools: tools,
      history: history,
      input: input,
      output: output,
      window: window,
      historyRoom: () => room,
      authorize: authorize,
      project: projection.projectHistoryRow,
      padded: history.any(
        (r) => r['role'] == 'assistant' && r['reasoning_content'] == null,
      ),
    );
  }
}

class _PendingSummary {
  _PendingSummary(
    this.epoch,
    this.statsGeneration,
    this.valid,
    this.end,
    this.window,
    this.dispatch,
  );
  final int epoch, statsGeneration, end, window;
  final ChatDispatch dispatch;
  final bool Function() valid;
  final done = Completer<SummaryDraft?>();
  ChatTurn? worker;
  bool prepared = false,
      used = false,
      discarded = false,
      settled = false,
      accounted = false;
  int requests = 0, unknownRequests = 0;
  int? reportedTokens, inputTokens, outputTokens;
  Map<String, int> get runMetrics => {
    if (prepared) 'summaryPreparedCount': 1,
    if (used) 'summaryUsedCount': 1,
    if (discarded && requests > 0) ...{
      'summaryUnusedRequests': requests,
      if (reportedTokens != null) 'summaryUnusedTokens': reportedTokens!,
      if (inputTokens != null) 'summaryUnusedInputTokens': inputTokens!,
      if (outputTokens != null) 'summaryUnusedOutputTokens': outputTokens!,
      if (unknownRequests > 0) 'summaryUnusedUnknownRequests': unknownRequests,
    },
  };
  void stop() {
    worker?.stop();
    if (!done.isCompleted) done.complete(null);
  }
}

/// 单个对话页至多持有一份候选。切换会话、失去授权或进后台时直接销毁。
class SummaryPrecompute {
  _PendingSummary? _held;
  final _runMetricsByDispatch = Expando<Map<String, int>>();
  int _epoch = 0, _failures = 0, _statsGeneration = 0;
  int _prepared = 0, _used = 0, _unusedRequests = 0, _unusedUnknownRequests = 0;
  int? _unusedTokens, _unusedInputTokens, _unusedOutputTokens;
  ChatSession? _session;
  int? _boundary, _start;
  String? _last;
  AiEndpoint? _endpoint;

  int get preparedCount => _prepared;
  int get usedCount => _used;
  int get unusedRequests => _unusedRequests;
  int get unusedUnknownRequests => _unusedUnknownRequests;
  int? get unusedTokens => _unusedTokens;
  int? get unusedInputTokens => _unusedInputTokens;
  int? get unusedOutputTokens => _unusedOutputTokens;

  /// 只输出本轮预写自身产生的增量数字，避免写进多条消息后按消息加总重复计算。
  Map<String, int> metricsFor(ChatDispatch d) =>
      _runMetricsByDispatch[d] ?? const {};

  /// 只输出本会话累计数字（仅用于内存诊断）；接口未返回用量时省略 token 字段。
  Map<String, int> get metrics => {
    if (_prepared > 0 || _used > 0) ...{
      'summaryPreparedCount': _prepared,
      'summaryUsedCount': _used,
    },
    if (_unusedRequests > 0) 'summaryUnusedRequests': _unusedRequests,
    if (_unusedTokens != null) 'summaryUnusedTokens': _unusedTokens!,
    if (_unusedInputTokens != null)
      'summaryUnusedInputTokens': _unusedInputTokens!,
    if (_unusedOutputTokens != null)
      'summaryUnusedOutputTokens': _unusedOutputTokens!,
    if (_unusedUnknownRequests > 0)
      'summaryUnusedUnknownRequests': _unusedUnknownRequests,
  };

  void applyDiagnostics(DecisionDiagnostics? diagnostics) {
    if (diagnostics == null) return;
    if (_prepared > 0 || _used > 0) {
      diagnostics.summaryPreparedCount = _prepared;
      diagnostics.summaryUsedCount = _used;
    }
    if (_unusedRequests > 0) {
      diagnostics.summaryUnusedRequests = _unusedRequests;
    }
    diagnostics.summaryUnusedTokens = _unusedTokens;
    diagnostics.summaryUnusedInputTokens = _unusedInputTokens;
    diagnostics.summaryUnusedOutputTokens = _unusedOutputTokens;
    if (_unusedUnknownRequests > 0) {
      diagnostics.summaryUnusedUnknownRequests = _unusedUnknownRequests;
    }
  }

  void _resetStats() {
    _statsGeneration++;
    _prepared = _used = _unusedRequests = _unusedUnknownRequests = 0;
    _unusedTokens = _unusedInputTokens = _unusedOutputTokens = null;
  }

  void _recordUsage(
    _PendingSummary held,
    AgentBudget budget,
    Map<String, int> priorCounts,
    int priorObserved,
  ) {
    final now = budget.counts;
    final reqDelta =
        (now['modelRequests'] ?? 0) - (priorCounts['modelRequests'] ?? 0);
    if (reqDelta <= 0) return;
    held.requests = reqDelta;
    final inDelta =
        (now['inputTokens'] ?? 0) - (priorCounts['inputTokens'] ?? 0);
    final outDelta =
        (now['outputTokens'] ?? 0) - (priorCounts['outputTokens'] ?? 0);
    final totalDelta =
        (now['reportedTokens'] ?? 0) - (priorCounts['reportedTokens'] ?? 0);
    final observedDelta =
        (budget.usageCounts['reportedRequests'] ?? 0) - priorObserved;
    final hasTokens = totalDelta > 0 || inDelta > 0 || outDelta > 0;
    if (inDelta > 0) held.inputTokens = inDelta;
    if (outDelta > 0) held.outputTokens = outDelta;
    if (totalDelta > 0) held.reportedTokens = totalDelta;
    held.unknownRequests = budget.observeUsage
        ? (reqDelta - observedDelta).clamp(0, reqDelta)
        : hasTokens
        ? 0
        : reqDelta;
  }

  void _finalize(_PendingSummary held) {
    if (held.accounted || !held.settled || (!held.used && !held.discarded)) {
      return;
    }
    held.accounted = true;
    if (!held.used) {
      _runMetricsByDispatch[held.dispatch] = held.runMetrics;
    } else {
      _runMetricsByDispatch[held.dispatch] = {
        if (held.prepared) 'summaryPreparedCount': 1,
      };
    }
    if (held.statsGeneration != _statsGeneration || held.used) return;
    if (held.requests <= 0) return;
    _unusedRequests += held.requests;
    _unusedUnknownRequests += held.unknownRequests;
    if (held.reportedTokens != null) {
      _unusedTokens = (_unusedTokens ?? 0) + held.reportedTokens!;
    }
    if (held.inputTokens != null) {
      _unusedInputTokens = (_unusedInputTokens ?? 0) + held.inputTokens!;
    }
    if (held.outputTokens != null) {
      _unusedOutputTokens = (_unusedOutputTokens ?? 0) + held.outputTokens!;
    }
  }

  void _markUsed(_PendingSummary held) {
    if (held.used || held.discarded) return;
    held.used = true;
    if (held.statsGeneration == _statsGeneration) _used++;
    if (identical(_held, held)) _held = null;
    _finalize(held);
  }

  void _markDiscarded(_PendingSummary held) {
    if (held.used || held.discarded) return;
    held.discarded = true;
    // 保持原有占位与去重语义：采用失败后不清空 _held/_last，避免下一轮重复预写同一段。
    _finalize(held);
  }

  /// 退到系统后台只中止网络请求。已完成的候选仍须经过采用前的完整复核。
  void stopWriting() {
    if (_held?.worker != null) cancel();
  }

  void cancel() {
    _epoch++;
    final held = _held;
    _held = null;
    _session = null;
    _endpoint = null;
    _last = null;
    if (held != null && !held.used) {
      held.discarded = true;
      held.stop();
      _finalize(held);
    } else {
      held?.stop();
    }
  }

  void _checkSession(ChatDispatch d, bool enabled) {
    final session = d.session;
    final switched =
        !identical(session, _session) ||
        _endpoint != d.endpoint ||
        session.accessFrom != _start;
    if (switched || session.compactedTo != _boundary) {
      cancel();
      if (switched) _resetStats();
      _session = session;
      _endpoint = d.endpoint;
      _boundary = session.compactedTo;
      _start = session.accessFrom;
      _last = null;
      _failures = 0;
    }
    if (!enabled || d.policy.incognito || _held?.valid() == false) cancel();
  }

  _PendingSummary? _take(ChatDispatch d, SummaryPrefix prefix) {
    final held = _held;
    _failures = 0;
    if (held == null) return null;
    if (!held.valid() ||
        held.window != prefix.window ||
        d.session.messages.length <= held.end) {
      cancel();
      return null;
    }
    // 停止本轮也要结束正在等待的网络请求。旧轮次的正常结束不能取消下一份。
    d.turn.run.budget.whenCancelled.then((_) {
      if (identical(_held, held)) cancel();
    });
    return held;
  }

  /// 由宿主在回答成功落盘后启动。返回值只用于收尾，不在发送路径等待。
  Future<void> schedule(
    ChatDispatch d, {
    required MemoryPolicy? Function() currentPolicy,
    required void Function(AgentBudget budget) account,
  }) async {
    final seed = d._seed;
    final s = d.session;
    final answer = d.message;
    if (seed == null ||
        answer == null ||
        !identical(s.messages.lastOrNull, answer) ||
        seed.window <= 8192 ||
        d.turn.deferAutoCompact ||
        seed.room < 512 ||
        d.policy.incognito ||
        d.policy.consents?.decisionFor(d.endpoint.url) ==
            ProviderConsentDecision.allowOnce ||
        currentPolicy() == null) {
      return;
    }
    _checkSession(d, true);
    if (_held != null || _failures >= 2) return;
    // 参考 session/compaction.ts 的提前量。小窗口从固定开销和上次压缩
    // 后保留的原文起算，最多提前本周期可增长空间的一半。
    final ceiling = ChatSession.compactionCeiling(
      seed.window,
      seed.threshold,
      seed.output,
    );
    final base = seed.window - seed.output - seed.room;
    final cycleStart =
        base +
        (s.compactedTo > s.accessFrom
            ? seed.window * 16 ~/ 100 + estimateTokens(s.summary)
            : 0);
    final lead = min(60000, max(0, ceiling - cycleStart) ~/ 2);
    final total = max(d.answer?.usage ?? 0, seed.input + s.lastAnswerTokens);
    if (total < ceiling - lead || s.messages.length - s.historyFrom < 6) return;
    final end = s.automaticSplit(
      seed.window,
      visualization: d.turn.run.visualization,
      threshold: seed.threshold,
      historyRoom: max(0, seed.room - min(2048, seed.window ~/ 8)),
    );
    if (end <= s.historyFrom || end > s.messages.length - 2) return;
    final delivered = d.turn.run.budget;
    if (delivered.remainingModels < 1 ||
        !delivered.canAfford(seed.input, 4096)) {
      return;
    }
    late final AgentBudget budget;
    try {
      budget = AgentBudget.restore(delivered.snapshot, delivered.policy);
    } on Exception {
      return;
    }

    String stamp() => base64Url.encode(
      const DartSha256()
          .hashSync(
            utf8.encode(
              jsonEncode([
                s.accessFrom,
                s.compactedTo,
                s.summary,
                s.summarySources,
                for (final u in s.stateUpdates)
                  if (u.index < end)
                    [
                      u.index,
                      u.renderHash,
                      u.scope,
                      u.route,
                      u.profile,
                      u.related,
                    ],
                s.messages.skip(s.accessFrom).take(end - s.accessFrom).toList(),
              ]),
            ),
          )
          .bytes,
    );
    final original = stamp();
    if (_last == original) return;
    final store = d.service.store;
    final versions = <String, int>{};
    bool memoriesCurrent(MemoryPolicy live) =>
        versions.isEmpty ||
        live.evaluate(MemoryOperation.autoRecall).isAllowed &&
            versions.entries.every(
              (e) => store.accessible(e.key, live, revision: e.value),
            );
    final settings = d.settings;
    final credentials = settings.reservedTokens.toSet();
    final consent = d.policy.consents?.decisionFor(d.endpoint.url);
    final epoch = ++_epoch;
    bool valid() {
      if (epoch != _epoch ||
          s.messages.length < end ||
          s.accessFrom > end ||
          settings.endpoint != d.endpoint ||
          settings.effectiveWindow != seed.window ||
          !credentials.containsAll(settings.reservedTokens)) {
        return false;
      }
      final live = currentPolicy();
      return live != null &&
          !live.incognito &&
          live.activeSessionId == s.id &&
          live.activeWorkspaceId == s.term &&
          live.providerUrl == d.endpoint.url &&
          d.policy.credentials.containsAll(live.credentials) &&
          memoriesCurrent(live) &&
          live.memoryEnabled == d.policy.memoryEnabled &&
          live.referenceChats == d.policy.referenceChats &&
          live.consents?.decisionFor(d.endpoint.url) == consent &&
          jsonEncode(live.capabilities.serializeDisabled()) ==
              jsonEncode(d.policy.capabilities.serializeDisabled()) &&
          original == stamp();
    }

    if (!valid()) return;
    final priorCounts = budget.counts;
    final priorObserved = budget.usageCounts['reportedRequests'] ?? 0;
    final held = _held = _PendingSummary(
      epoch,
      _statsGeneration,
      valid,
      end,
      seed.window,
      d,
    );
    _last = original;
    budget.onSent = () {
      _recordUsage(held, budget, priorCounts, priorObserved);
      if (identical(_held, held) && valid()) account(budget);
    };
    void memoryChanged() {
      if (!identical(_held, held) || versions.isEmpty) return;
      final live = currentPolicy();
      if (live == null || !memoriesCurrent(live)) cancel();
    }

    SummaryDraft? draft;
    store.contentChanges.addListener(memoryChanged);
    try {
      final worker = held.worker = ChatTurn(
        target: ChatCheckpoint(s).committedCopy(),
        visualization: d.turn.run.visualization,
        budget: budget,
        isCurrent: valid,
        publish: (_) {},
        onTimeout: () {},
      );
      worker.run.start();
      worker.run.adapter = settings.adapterFor(d.endpoint);
      worker.sources.replayAllowed = (id, revision) {
        final live = currentPolicy();
        return live != null &&
            live.evaluate(MemoryOperation.autoRecall).isAllowed &&
            d.service.store.accessible(id, live, revision: revision);
      };
      final guard = ReasoningReplay.guard(
        seed.history,
        now: () => d.term,
        authorized: (names) {
          final live = currentPolicy();
          return live != null &&
              d.input.decision.memory &&
              names.every(
                (n) =>
                    AgentTool.sourceFor(n) == ToolSource.calculation ||
                    d.input.decision.allowsQuery(n, live.capabilities),
              );
        },
      );
      void check() {
        if (!worker.active() || !guard()) {
          throw const AiEndpointException(
            '后台整理已失效',
            kind: AiErrorKind.unauthorized,
          );
        }
      }

      final loaded = await d._loadSources(
        currentPolicy,
        compacting: true,
        checkWorker: check,
      );
      check();
      await worker.compact(
        d.endpoint,
        seed.window,
        clean: visibleReply,
        manual: false,
        prefix: seed.prefix(d.endpoint, check),
        threshold: seed.threshold,
        sceneFrom: d.input.decision.legacyStart,
        credentials: credentials,
        access: loaded.access,
        currentSources: loaded.current,
        reload: () async => (await d._loadSources(
          currentPolicy,
          compacting: true,
          checkWorker: check,
        )).current,
        // 只绑定真正送入摘要的回答依据和回放来源。采用前仍重读并核对完整投影。
        onProjectedMemories: (ids) {
          if (ids.isEmpty) return;
          if (loaded.snapshot case final snapshot?) {
            for (final item in snapshot.items) {
              if (ids.contains(item.id)) versions[item.id] = item.revision;
            }
          }
          if (!ids.every(versions.containsKey)) {
            throw const AiEndpointException(
              '后台整理已失效',
              kind: AiErrorKind.unauthorized,
            );
          }
        },
        onPrepared: (value) {
          if (value.end == end) draft = value;
        },
      );
      check();
    } catch (_) {
      // 预计算失败不影响已交付的回答，也不触发前台三轮暂停。
      draft = null;
    } finally {
      store.contentChanges.removeListener(memoryChanged);
      budget.onSent = null;
      held.worker?.finish(success: draft != null);
      held.worker = null;
      _recordUsage(held, budget, priorCounts, priorObserved);
      held.settled = true;
      if (identical(_held, held)) {
        if (valid()) {
          if (draft != null) {
            held.prepared = true;
            if (held.statsGeneration == _statsGeneration) _prepared++;
          } else {
            held.discarded = true;
            _failures++;
            _held = null;
          }
          if (budget.remainingModels < delivered.remainingModels) {
            _runMetricsByDispatch[held.dispatch] = held.runMetrics;
            account(budget);
          }
        } else {
          draft = null;
          held.discarded = true;
          _held = null;
        }
      } else if (!held.used) {
        held.discarded = true;
      }
      _finalize(held);
      if (!held.done.isCompleted) held.done.complete(draft);
    }
  }
}
