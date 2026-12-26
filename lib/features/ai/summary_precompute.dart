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
  _PendingSummary(this.epoch, this.valid, this.end, this.window);
  final int epoch, end, window;
  final bool Function() valid;
  final done = Completer<SummaryDraft?>();
  ChatTurn? worker;
  void stop() {
    worker?.stop();
    if (!done.isCompleted) done.complete(null);
  }
}

/// 单个对话页至多持有一份候选。切换会话、失去授权或进后台时直接销毁。
class SummaryPrecompute {
  _PendingSummary? _held;
  int _epoch = 0, _failures = 0;
  ChatSession? _session;
  int? _boundary, _start;
  String? _last;
  AiEndpoint? _endpoint;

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
    held?.stop();
  }

  void _checkSession(ChatDispatch d, bool enabled) {
    final session = d.session;
    if (!identical(session, _session) ||
        _endpoint != d.endpoint ||
        session.compactedTo != _boundary ||
        session.accessFrom != _start) {
      cancel();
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
    final total = max(
      d.answer?.usage ?? 0,
      seed.input + estimateTokens(answer['content'] as String),
    );
    if (total < ceiling - lead || s.messages.length - s.historyFrom < 6) return;
    final end = s.automaticSplit(
      seed.window,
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
    final held = _held = _PendingSummary(epoch, valid, end, seed.window);
    _last = original;
    budget.onSent = () {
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
      if (identical(_held, held)) {
        if (valid()) {
          if (budget.remainingModels < delivered.remainingModels) {
            account(budget);
          }
          if (draft == null) {
            _failures++;
            _held = null;
          }
        } else {
          draft = null;
          _held = null;
        }
      }
      if (!held.done.isCompleted) held.done.complete(draft);
    }
  }
}
