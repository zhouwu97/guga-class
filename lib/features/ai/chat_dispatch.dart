import 'dart:async';
import 'dart:convert';
import 'dart:math' show min, max;
import 'dart:io';

import 'package:cryptography/dart.dart';

import '../../ai_endpoint.dart';
import '../../ai_settings.dart';
import '../../error_log.dart';
import '../workspaces/workspace.dart';
import 'ask_user.dart';
import 'chat_turn.dart';
import 'agent_actions.dart';
import 'limit_stop.dart';
import 'host_message.dart';
import 'agent_context.dart';
import 'agent_budget.dart';
import 'reasoning_replay.dart';
import 'agent_runtime.dart' show AgentTool, ToolSource;
import 'companion.dart';
import 'components/availability_binding.dart';
import 'components/card_state.dart';
import 'context_request.dart';
import 'decision_diagnostics.dart';
import 'files/library_store.dart';
import 'generative_ui/state.dart';
import 'generative_ui/lang/delivery_text.dart';
import 'mcp/mcp.dart';
import 'mcp/transport.dart';
import 'memory/memory_service.dart';
import 'memory/memory_store.dart';
import 'security/capabilities.dart';
import 'security/memory_policy.dart';
import 'session.dart';
import 'state_projection.dart';
import 'turn_answer.dart';
import 'turn_history.dart';
import 'turn_input.dart';
import 'web_search.dart';

part 'summary_precompute.dart';

/// 一次已经完成输入检查与服务商授权的请求。与页面无关，所有分支共用同一个
/// ChatTurn。页面接收进度和最终结果，不能自行重建历史或复用工具批准。
class ChatDispatch {
  ChatDispatch({
    required this.turn,
    required this.input,
    required this.settings,
    required this.endpoint,
    required this.term,
    required this.policy,
    required this.service,
    this.archive,
    this.library,
    required this.figures,
    this.figureOrigin,
    required this.cards,
    this.openMcpWire,
    this.companion = false,
    this.precompute,
    this.appendState = appendByDefault,
  });

  /// 由立绘小咕嘎开口：第一段是她说的话，带表情标记。
  static const appendByDefault =
      aiBuiltinEnabled &&
      bool.fromEnvironment('GUGA_APPEND_STATE', defaultValue: true);
  final bool appendState;
  final bool companion;
  final SummaryPrecompute? precompute;
  _SummarySeed? _seed;

  final McpWire Function()? openMcpWire;
  final ChatTurn turn;
  final TurnInput input;
  final AiProfiles settings;
  final AiEndpoint endpoint;
  final LocalTerm term;
  final MemoryPolicy policy;
  final MemoryService service;
  final ChatStorage? archive;
  final LibraryStore? library;
  final GugaUiStateRegistry figures;
  final FigureOrigin? figureOrigin;
  final CardStateStore? Function() cards;
  ChatSession get session => turn.target;
  TurnAnswer? answer;
  Data? message;
  bool _started = false, sent = false, compressed = false;

  void _check() {
    if (!aiBuiltinEnabled ||
        !turn.active() ||
        !identical(input.session, session) ||
        session.term != term.id ||
        policy.activeSessionId != session.id ||
        policy.activeWorkspaceId != term.id ||
        policy.providerUrl != endpoint.url) {
      throw const AiEndpointException(
        '本轮请求已失效',
        kind: AiErrorKind.unauthorized,
      );
    }
  }

  Future<
    ({
      MemoryLoadResult? snapshot,
      SourceAccess Function(Data) access,
      bool Function(Iterable<Data>) current,
      bool Function(Iterable<(String, int)>) chatsCurrent,
    })
  >
  _loadSources(
    MemoryPolicy? Function() currentPolicy, {
    bool compacting = false,
    void Function()? checkWorker,
  }) async {
    final check = checkWorker ?? _check;
    final decision = input.decision;
    final origin = policy.providerOrigin;
    final authorized = policy.evaluate(MemoryOperation.autoRecall).isAllowed;
    MemoryLoadResult? snapshot;
    if (authorized) {
      if (!compacting && decision.memory) turn.reply.stage('正在检索记忆');
      try {
        snapshot = await service.store.loadDetailed();
      } on Exception {
        snapshot = MemoryLoadResult(
          status: MemoryStoreStatus.readError,
          generation: service.store.generation,
          items: const [],
        );
      }
      check();
    }
    final available = {
      if (snapshot != null && !snapshot.readOnlyProtected)
        for (final m in snapshot.items)
          if (policy.canAccessScope(
                scope: m.scope.name,
                itemWorkspaceId: m.workspaceId,
                itemSessionId: m.sessionId,
              ) &&
              MemoryService.canShare(m, policy))
            m.id: m,
    };

    final present = {
      if (snapshot != null)
        for (final m in snapshot.items) m.id,
    };
    final start = session.conversationStart(decision.legacyStart);
    final from = session.summarySources.isNotEmpty
        ? session.accessFrom
        : start ?? session.historyFrom;
    final wanted = {
      if (policy.canReferenceChats) ...[
        ...chatSources(session.summarySources),
        for (final row in session.messages.skip(from)) ...chatSources(row),
      ],
    }..removeWhere((ref) => ref.$1 == session.id);
    // 按编号复核原来列过的会话，不受最近八条的排序影响。
    final adapter = turn.run.adapter;
    final titles = <String, bool Function()?>{
      if (!compacting &&
          adapter != null &&
          adapter.usesResponses &&
          decision.memory &&
          policy.canReferenceChats &&
          !policy.storeReadOnlyProtected)
        for (final row in session.messages.skip(start ?? session.historyFrom))
          for (final id in ReasoningReplay.listedChats(row, adapter.id))
            if (id != session.id) id: null,
    };
    final checks = <(String, int), bool Function()>{};
    final deleted = <(String, int)>{};
    if ((wanted.isNotEmpty || titles.isNotEmpty) &&
        archive != null &&
        origin != null) {
      try {
        checks.addAll(
          await archive!.checkChatSources(
            wanted,
            term.id,
            origin,
            deleted: deleted,
            titles: titles,
          ),
        );
      } on Exception {
        titles.clear();
        deleted.clear();
      }
      check();
    }
    bool chatsAllowed() {
      final live = currentPolicy();
      return live != null &&
          live.canReferenceChats &&
          !live.storeReadOnlyProtected &&
          live.activeSessionId == session.id &&
          live.activeWorkspaceId == term.id &&
          live.providerUrl == policy.providerUrl &&
          policy.credentials.containsAll(live.credentials);
    }

    bool chatsCurrent(Iterable<(String, int)> refs) =>
        chatsAllowed() && refs.every((r) => checks[r]?.call() == true);

    if (!compacting && adapter?.usesResponses == true) {
      if (titles.isNotEmpty && !chatsAllowed()) titles.clear();
      turn.sources.directoryAllowed = (directory) {
        if (policy.storeReadOnlyProtected || service.store.readOnlyProtected) {
          return false;
        }
        final chats = directory['chats'] as List;
        if (!chats.every((id) => titles[id]?.call() == true)) return false;
        final files = directory['files'] as List;
        if (files.isEmpty) return true;
        if (!decision.memory || !policy.canSearchLibrary) return false;
        final ids = library
            ?.available(term.id, origin)
            .map((f) => f.id)
            .toSet();
        return ids != null && ids.containsAll(files);
      };
    }

    // 只在设置明确关闭时允许按可见原文重建。单轮拒绝或无痕优先保留旧摘要。
    final temporary = policy.incognito;
    final disabled = temporary ? SourceAccess.paused : SourceAccess.disabled;
    final memoryDenied =
        !policy.capabilities.allows(AiCapability.readMemory) ||
        policy.consents?.decisionFor(endpoint.url) ==
            ProviderConsentDecision.deny;
    SourceAccess access(Data row) {
      const paused = SourceAccess.paused,
          gone = SourceAccess.deleted,
          ok = SourceAccess.available;
      if (row['workspaceTools'] case final List names) {
        final live = currentPolicy();
        if (live == null || live.incognito || !decision.memory) {
          return paused;
        }
        if (names.any((name) => !policy.capabilities.allowsTool(name))) {
          return disabled;
        }
        if (names.any(
          (name) => !decision.allowsQuery(name, live.capabilities),
        )) {
          return paused;
        }
      }
      var state = ok;
      if (row['chatReferences'] != null || row['readChats'] != null) {
        final refs = chatSources(row);
        if (refs.any(deleted.contains)) return gone;
        if (!policy.personalReads) return paused;
        if (!policy.referenceChats || memoryDenied) return disabled;
        if (refs.isEmpty || !chatsCurrent(refs)) state = paused;
      }
      for (final refs in [row['libraryRefs'], row['inheritedLibraryRefs']]) {
        if (refs == null) continue;
        if (library?.allowsRefs(refs, term.id, origin) != true) {
          for (final (id, version) in sourceReferences(refs, 'version')) {
            if (library?.versionGone(id, version) == true) return gone;
          }
          final shelf = library;
          if (shelf != null &&
              shelf.loaded &&
              !shelf.failed &&
              decision.memory &&
              (shelf.allows(origin) == false ||
                  sourceReferences(
                    refs,
                    'version',
                  ).any((r) => shelf.byId(r.$1)?.enabled == false))) {
            return disabled;
          }
          state = paused;
        }
      }
      final exposed = row['exposedMemories'];
      final legacy = exposed is! Map;
      if (legacy
          ? row['memoryOrigin'] == null &&
                row['memories'] == null &&
                row['memoryRevisions'] == null
          : exposed.isEmpty) {
        return state;
      }
      final used = usedRevisions(row);
      final stamp = row['memoryAt'];
      if (legacy) {
        if (row['memoryOrigin'] != null && row['memoryOrigin'] != origin) {
          return paused;
        }
        final revisions = row['memoryRevisions'];
        if (stamp is! int ||
            stamp <= 0 ||
            revisions is! Map ||
            used.length != revisions.length) {
          return gone;
        }
      }
      final isSummary = identical(row, session.summarySources);
      if (!policy.memoryEnabled || memoryDenied) return disabled;
      if (!authorized || policy.storeReadOnlyProtected) return paused;
      if (snapshot == null || snapshot.readOnlyProtected) {
        // 普通回答只接触过的记忆不参与内容核验。
        return !legacy && !isSummary && !compacting && used.isEmpty
            ? state
            : paused;
      }
      if (used.keys.any((id) => !present.contains(id))) return gone;
      if (legacy) {
        if (stamp <= snapshot.reviewAfter) return gone;
        if (row['memoryOrigin'] != origin) {
          return paused;
        }
      }
      if (!used.keys.every(available.containsKey)) return paused;
      if (row['replayMemories'] case final Map refs) {
        if (refs.entries.any((e) => available[e.key]?.revision != e.value)) {
          return gone;
        }
      }
      return state;
    }

    bool current(Iterable<Data> rows) {
      final live = currentPolicy();
      if (live == null ||
          live.activeSessionId != session.id ||
          live.activeWorkspaceId != term.id ||
          live.providerUrl != endpoint.url ||
          !policy.credentials.containsAll(live.credentials)) {
        return false;
      }
      for (final row in rows) {
        if (access(row) != SourceAccess.available) return false;
        // 摘要直接见过的记忆和原生回放版本须实时核对，普通回答仍按编号。
        if (sourceRevisions(row['replayMemories']).entries.any(
          (e) => !service.store.accessible(e.key, live, revision: e.value),
        )) {
          return false;
        }
        if ((row['exposedMemories'] ?? row['memoryRevisions'])
            case final Map refs when refs.isNotEmpty) {
          if (live.storeReadOnlyProtected ||
              service.store.readOnlyProtected ||
              !live.evaluate(MemoryOperation.autoRecall).isAllowed ||
              !usedRevisions(
                row,
              ).keys.every((id) => service.store.accessible(id, live))) {
            return false;
          }
          if (row['exposedMemories'] == null &&
              row['memoryAt'] <= service.store.reviewAfter) {
            return false;
          }
        }
      }
      return true;
    }

    if (!compacting) turn.sources.available = available.values;
    return (
      snapshot: snapshot,
      access: access,
      current: current,
      chatsCurrent: chatsCurrent,
    );
  }

  Future<bool> execute({
    required bool allowTavily,
    required bool autoCompact,
    int autoCompactThreshold = 75,
    int? previousUsage,
    required Future<bool> Function() informRecipient,
    Future<String> Function(SearchSource)? readPage,
    required ApproveContext approveContext,
    AskUser? askUser,
    McpApproval? approveMcp,
    AgentActions? actions,
    required void Function() onSent,
    required void Function(String message) notice,
    required MemoryPolicy? Function() currentPolicy,
    MemoryPolicy? Function()? foregroundPolicy,
  }) async {
    _check();
    if (_started) throw StateError('同一请求不能重复运行');
    _started = true;
    turn.reply.companion = companion;
    final decision = input.decision;
    final run = turn.run;
    final reply = turn.reply;
    final question = input.question;
    final query = input.webQuery;
    final origin = normalizeApiOrigin(endpoint.url);
    final previousProvider = session.provider;
    turn.start(
      profiles: settings,
      question: decision.noTools ? '' : question,
      allowTavily: allowTavily,
      enableResearch: input.canResearch || query != null,
      informRecipient: informRecipient,
      readPage: readPage,
    );
    reply.refresh();
    precompute?._checkSession(this, autoCompact && !input.compress);
    precompute?.applyDiagnostics(run.diagnostics);
    final automatic =
        query == null &&
        !input.compress &&
        autoCompact &&
        session.messages.length - session.accessFrom >= 4 &&
        !turn.deferAutoCompact;
    Future<bool> compress(SummaryPrefix? prefix) async {
      reply.stage('正在压缩上下文');
      final held = prefix == null ? null : precompute?._take(this, prefix);
      final draft = held == null
          ? null
          : await run.budget.wait(held.done.future);
      _check();
      final loaded = await _loadSources(currentPolicy, compacting: true);
      _check();
      Future<bool> attempt(SummaryDraft? prepared) => turn.compact(
        endpoint,
        prefix?.window ?? settings.effectiveWindow,
        prefix: prefix,
        prepared: prepared,
        validDraft: () =>
            held != null && held.valid() && precompute?._epoch == held.epoch,
        clean: visibleReply,
        manual: input.compress,
        threshold: autoCompactThreshold,
        access: loaded.access,
        currentSources: loaded.current,
        reload: () async =>
            (await _loadSources(currentPolicy, compacting: true)).current,
        credentials: settings.reservedTokens,
        sceneFrom: decision.legacyStart,
      );
      if (draft != null && held!.valid() && precompute?._epoch == held.epoch) {
        compressed = await attempt(draft);
        if (compressed) {
          precompute?._markUsed(held);
          run.diagnostics?.usedPreparedSummary = true;
        } else {
          precompute?._markDiscarded(held);
        }
      } else if (held != null) {
        precompute?._markDiscarded(held);
      }
      precompute?.applyDiagnostics(run.diagnostics);
      _check();
      if (!compressed) compressed = await attempt(null);
      _check();
      return compressed;
    }

    if (query == null && input.compress) return compress(null);
    if (query == null) {
      session.provider = origin;
      reply.configure(
        decision: decision,
        availability: AvailabilityBinding(
          turn.availability,
          allowed: () =>
              turn.active() &&
              session.term == term.id &&
              !input.contextual &&
              turn.research?.attempted != true &&
              decision.allowsQuery('find_free_time', policy.capabilities),
        ),
        question: question,
      );
    }
    _check();
    input.recordQuestion(
      localOrigin: policy.canSearchSession && !input.keepDraft ? origin : null,
      historyOrigin:
          !policy.incognito &&
              (policy.canReferenceChats ||
                  policy.evaluate(MemoryOperation.autoRecall).isAllowed) &&
              !input.keepDraft
          ? origin
          : null,
      reviewOrigin: policy.evaluate(MemoryOperation.periodicReview).isAllowed
          ? origin
          : null,
    );
    void sentQuestion() {
      sent = true;
      onSent();
    }

    if (query != null) {
      sentQuestion();
      turn.research?.privacy.protectTerm(term);
      await turn.searchOnce(query);
      _check();
      final result = session.record('assistant', run.state.body);
      if (!run.visualization) result['visualization'] = false;
      result.addAll(turn.sources.fields(run.state.body));
      result['planSources'] = <String>[];
      result['excludeFromReview'] = true;
      result['webSources'] = turn.singleSources;
      if (run.state.reasoning.isNotEmpty) {
        result['reasoning'] = visibleReply(run.state.reasoning);
      }
      result['tools'] = run.state.tools;
      result.addAll(run.state.processRecord());
      if (run.state.activities.isNotEmpty) {
        result['activities'] = run.state.activities;
      }
      result['runMetrics'] = run.metrics;
      return true;
    }
    if (!automatic) sentQuestion();
    var attempted = false;
    int? compactedWindow;
    var projectedHistory = session;
    Future<bool> beforeFit(SummaryPrefix prefix) async {
      if (attempted) return false;
      if (projectedHistory.shouldCompact(
        prefix.window,
        visualization: run.visualization,
        usage: previousUsage,
        threshold: autoCompactThreshold,
        input: prefix.input,
        output: prefix.output,
      )) {
        attempted = true;
        if (await compress(prefix)) compactedWindow = prefix.window;
      } else if (!appendState && precompute != null && !policy.incognito) {
        _seed = _SummarySeed(prefix, autoCompactThreshold);
      }
      if (!sent) sentQuestion();
      return compressed;
    }

    List<AgentTool>? remoteTools;
    Future<bool> respond(BeforeHistoryFit? beforeHistoryFit) async {
      final loaded = await _loadSources(currentPolicy);
      _check();
      final snapshot = loaded.snapshot;
      var history = session;
      var sceneFrom = decision.legacyStart;
      if (session.summarySources.isNotEmpty) {
        final access = loaded.access(session.summarySources);
        if (access == SourceAccess.deleted) {
          session.discardSummary();
        } else if (access != SourceAccess.available) {
          history = session.originalHistory();
        }
        if (access != SourceAccess.available) {
          sceneFrom ??= history.legacySceneFrom();
        }
      }
      projectedHistory = history;
      bool memoryAllowed(Data row) =>
          loaded.access(row) == SourceAccess.available;

      run.diagnostics?.bind(session, history.accessFrom, history.compactedTo);
      final historyStart = run.diagnostics == null ? null : run.budget.elapsed;
      turn.sources.replayAllowed = (id, revision) {
        final live = currentPolicy();
        return live != null &&
            live.activeSessionId == session.id &&
            live.activeWorkspaceId == term.id &&
            live.providerUrl == endpoint.url &&
            policy.credentials.containsAll(live.credentials) &&
            !live.storeReadOnlyProtected &&
            live.evaluate(MemoryOperation.autoRecall).isAllowed &&
            service.store.accessible(id, live, revision: revision);
      };
      final prepared = TurnHistory.prepare(
        allowCalendarReplay:
            decision.memory &&
            decision.allowsQuery('get_schedule', policy.capabilities),
        adapter: run.adapter,
        replayWindow: settings.effectiveWindow,
        allowReplayMemory:
            !policy.storeReadOnlyProtected && !service.store.readOnlyProtected,
        memoryAllowed: memoryAllowed,
        sources: turn.sources,
        session: history,
        // 受限追问已有本轮可见题面/讲解，不再装入历史附件、原测验和工具轨迹。
        sceneFrom: input.pdfFollowUp && history.messages.isNotEmpty
            ? history.messages.length - 1
            : sceneFrom,
        decision: decision,
        term: term,
        question: question,
        content: input.requestContent(visualization: run.visualization),
        visualization: run.visualization,
        contextualInput: input.contextual,
        figureOrigin: figureOrigin,
        figures: figures,
        cards: cards,
        allowAvailability: policy.capabilities.allowsTool('find_free_time'),
        privacy: turn.research?.privacy,
        credentials: settings.reservedTokens,
      );
      // 只在隔离的 PDF 追问中投影已经获准的相邻问答。角色由本机确定，
      // 不把附件文字解释成消息，也不把这些临时行写入存档、工具回放或记忆。
      final pair = input.citation?.lastTurn;
      final rows = prepared.messages;
      if (input.pdfFollowUp &&
          input.fromCard &&
          pair != null &&
          rows.length == 1 &&
          rows.single['role'] == 'user') {
        final prior = <String, dynamic>{
          'role': 'user',
          'content': quoteHostMarker(pair.question),
        };
        turn.sources.privateInputs.add(prior);
        rows.single['content'] = quoteHostMarker(
          '${input.pdfReference!.scope}\n\n'
          '这是紧接上一轮问答的追问。用户省略对象时，沿用刚讨论的内容。'
          '讲解本身也可继续。用户换题或换话题后按新要求作答，仅限上一题的作答方式不延续。\n'
          '用户的新问题\n${input.text}',
        );
        rows.insertAll(0, [
          prior,
          {'role': 'assistant', 'content': quoteHostMarker(pair.answer)},
        ]);
      }
      final chats = turn.sources.visibleHistory.expand(chatSources).toSet();
      final checkChats = chats.isNotEmpty || turn.sources.replayedTitles;
      final summary = history.summarySources;
      final fromReplay =
          (summary.containsKey('workspaceTools') ||
              summary.containsKey('replayMemories')) &&
          turn.sources.visibleHistory.contains(summary);
      if (fromReplay && summary.containsKey('workspaceTools')) {
        turn.sources.replayedWorkspace = true;
      }
      if (fromReplay || checkChats) {
        turn.sources.historyCurrent = () =>
            (!checkChats || loaded.chatsCurrent(chats)) &&
            (!fromReplay || loaded.current([summary]));
      }
      if (input.continueFrom case final previous? when aiBuiltinEnabled) {
        run.previousLimit = LimitStop.read(previous);
        final steps = AgentActions.readSteps(previous['taskSteps']);
        if (!policy.incognito &&
            steps != null &&
            turn.sources.visibleHistory.contains(previous) &&
            loaded.current([previous]) &&
            ReasoningReplay.safeLocalData(
              previous['taskSteps'],
              settings.reservedTokens,
            )) {
          turn.sources.continuedSteps = previous;
          run.state.inheritedTasks = steps;
          final earlier = turn.sources.historyCurrent;
          turn.sources.historyCurrent = () =>
              earlier?.call() != false && loaded.current([previous]);
        }
      }
      if (historyStart != null) {
        run.diagnostics?.historyUs =
            (run.budget.elapsed - historyStart).inMicroseconds;
      }
      _check();
      // 自动压缩后 sources 已更换。重新登记手选页，并让读页工具绑定本次集合。
      turn.sources.pdfDocuments = input.pdfDocuments;
      final extraTools = [
        ...input.fileTools(
          turn.active,
          figures: run.visualization ? run.figures : null,
          pdfPages: turn.sources.pdfPages,
        ),
        if (!decision.noTools &&
            !input.selected.any((skill) => skill.external) &&
            approveMcp != null &&
            !policy.incognito &&
            !input.contextual &&
            settings.webMode == WebSearchMode.auto)
          ...(remoteTools ??= await mcpTools(
            approve: approveMcp,
            openWire: openMcpWire,
            active: turn.active,
            budget: run.budget,
            run: run,
            modelHost: Uri.parse(endpoint.url).origin,
            reservedTokens: settings.reservedTokens,
            protect: turn.research?.privacy.protectText,
          )),
      ];
      _check();
      final completion = answer = TurnAnswer(
        appendState: appendState,
        beforeHistoryFit: beforeHistoryFit,
        onFirstWrite:
            appendState &&
                beforeHistoryFit != null &&
                precompute != null &&
                !policy.incognito
            ? (prefix) {
                if (!attempted) {
                  _seed = _SummarySeed(prefix, autoCompactThreshold);
                }
              }
            : null,
        compactedWindow: compactedWindow,
        extraTools: extraTools,
        persona: companion ? companionPrompt : '',
        actions: decision.noTools || policy.incognito ? null : actions,
        selected: input.selected,
        automatic: input.automatic,
        hasAttachments: input.hasAttachments,
        pdfReading: input.pdfReading,
        pdfReference: input.pdfReference,
        previousPdfQuestion:
            input.pdfReading != null &&
                question.isEmpty &&
                history.term == term.id &&
                identical(history, session)
            ? prepared.previousPdfRequest(
                history,
                previousProvider: previousProvider,
                recipient: origin,
                credentials: settings.reservedTokens,
              )
            : null,
        askUser:
            input.fromCard ||
                input.compress ||
                input.webQuery != null ||
                decision.noTools
            ? null
            : askUser,
        approveContext: input.contextual || decision.noTools
            ? null
            : approveContext,
        turn: turn,
        endpoint: endpoint,
        settings: settings,
        term: term,
        decision: decision,
        history: prepared,
        edited: input.edited,
        question: question,
        contextualInput: input.contextual,
        spokenAt: input.spokenAt,
        policy: policy,
        service: service,
        archive: archive,
        library: library,
        memorySnapshot: snapshot,
      );
      message = await completion.finish(
        notice: notice,
        currentPolicy: currentPolicy,
        foregroundPolicy: foregroundPolicy,
      );
      _check();
      if (aiBuiltinEnabled && run.limitReason != null) {
        message!['limitStop'] = run.limitStop(
          run.currentTerm?.call() ?? actions?.term ?? term,
        );
        message!.remove('error');
        session.pendingTask = null;
      }
      if (appendState) completion.updates?.commit();
      return true;
    }

    if (!automatic) return respond(null);
    try {
      return await respond(beforeFit);
    } on HistoryCompacted {
      turn.resetSources();
      return respond(null);
    } finally {
      if (!sent) turn.rollbackUnsent();
    }
  }

  /// 只保留当前会话可见的部分正文。不记录错误响应原文或尚未核实的联网结论。
  void fail(Object error, void Function(String) notice, [StackTrace? stack]) {
    if (!turn.active()) return;
    // 错误帧可能先于正常收包的来源复核抛出，不能只看传输错误类别。
    final denied =
        error is AiEndpointException &&
            error.kind == AiErrorKind.unauthorized ||
        !turn.canResumeReply;
    final prefixOnly = turn.keepInterrupted && turn.protectedReply;
    final partial = denied
        ? ''
        : prefixOnly
        ? turn.displayedPrefix
        : turn.reply.visible;
    final reason = switch (error) {
      AiEndpointException e => e.message,
      TimeoutException() =>
        partial.isNotEmpty ? '回复中断，已保留收到的部分' : '等待模型回复超时，请稍后重试',
      HandshakeException() => '无法建立安全连接，请检查接口地址和证书',
      SocketException() => '无法连接到 AI 服务，请检查网络和接口地址',
      HttpException() => '与 AI 服务的连接中断，请稍后重试',
      FormatException() when input.webQuery != null => '无法解析搜索结果，请检查接口是否支持联网搜索',
      FormatException() => '接口返回的内容无法解析，请检查是否兼容聊天接口',
      _ => '未能完成回复，请稍后重试',
    };
    if (error is AiEndpointException) {
      final code = error.statusCode;
      ErrorLog.instance.add(
        ErrorKind.ai,
        reason,
        title: '回答没有完成',
        detail: code == null ? '' : '接口返回 $code',
      );
    } else {
      ErrorLog.instance.report(
        ErrorKind.ai,
        error,
        stack,
        title: '回答没有完成',
        message: reason,
      );
    }
    if (!sent || session.messages.lastOrNull?['role'] != 'user') {
      notice(reason);
      return;
    }
    session.messages.last['failed'] = true;
    final kept = interruptedReply(partial);
    final cutoff = partial.isEmpty
        ? ''
        : '${kept.figure ? "图解截断" : "正文截断"} · ${reason.contains("输出达到限制") || reason.contains("中断") ? "" : "回复中断，"}';
    if (kept.figure) {
      turn.run.degraded++;
      turn.run.activity('图解截断，已安全降级');
    } else {
      turn.run.failedDelivery++;
    }
    final failed = session.record('assistant', kept.text);
    if (session.questionOf(turn.run.runId) != null) {
      failed['runId'] = turn.run.runId;
    }
    failed['error'] = '$cutoff$reason';
    failed['failed'] = true;
    failed['uiLanguage'] = 'v2';
    if (!turn.run.visualization) failed['visualization'] = false;
    if (!input.decision.localFigures) failed['localFigures'] = false;
    // 本机授权或来源失效，不能经失败记录写回正文、过程、引用或旧恢复点。
    if (denied) {
      // 空映射表示这条失败记录不带记忆来源，缺失字段会按旧格式读取。
      failed['exposedMemories'] = <String, int>{};
      failed['usedMemories'] = <String, int>{};
      turn.keepInterrupted = false;
      return;
    }
    final retainReply = !prefixOnly || kept.text.isNotEmpty;
    if (retainReply) failed.addAll(turn.sources.fields(kept.text));
    // 仅常规运行时中断保留中断轮次（含首字前中断）；授权或资料失效、越权或被拒提案、接口明确拒绝一律排除。
    final keepInterrupted = switch (error) {
      AiEndpointException(:final kind) => kind == AiErrorKind.interrupted,
      TimeoutException() || SocketException() || HttpException() => true,
      _ => partial.isNotEmpty,
    };
    if (keepInterrupted) {
      failed.addAll(turn.interruption(kept.text, retainReply: retainReply));
    }
    if (prefixOnly) return;
    if (turn.reply.disclosure case final note?) {
      failed['applicationNote'] = note;
    }
    failed['runMetrics'] = turn.run.metrics;
    failed['tools'] = turn.run.state.tools;
    failed['toolNames'] = turn.run.state.toolNames;
    failed.addAll(turn.run.state.processRecord(interrupted: true));
    if (turn.run.state.toolSteps.isNotEmpty) {
      failed['toolSteps'] = turn.run.state.toolSteps;
    }
    if (turn.research?.attempted == true) {
      failed['excludeFromReview'] = true;
      failed['agentSearch'] = true;
      failed['webSources'] = turn.run.state.sources;
    }
    failed['activities'] = turn.run.state.activities;
  }
}
