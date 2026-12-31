import 'dart:convert' show jsonEncode;
import 'dart:io' show IOException;

import '../../ai_endpoint.dart';
import '../../ai_import.dart' show AiChange;
import '../../ai_settings.dart';
import '../workspaces/workspace.dart';
import 'agent.dart';
import 'figure_data.dart';
import 'agent_actions.dart';
import 'agent_context.dart';
import 'agent_runtime.dart';
import 'ask_user.dart';
import 'chat_turn.dart';
import 'context_request.dart';
import 'decision_diagnostics.dart';
import 'generative_ui/decision_marker.dart';
import 'generative_ui/figure_context.dart';
import 'generative_ui/lang/repair.dart';
import 'context_search.dart';
import 'files/library_store.dart';
import 'memory/chat_evidence.dart';
import 'memory/memory_model.dart';
import 'memory/memory_protocol.dart';
import 'memory/memory_recall.dart';
import 'memory/memory_service.dart';
import 'memory/memory_store.dart';
import 'plain_reply.dart';
import 'reasoning_replay.dart';
import 'responses_replay.dart';
import 'security/capabilities.dart';
import 'security/memory_policy.dart';
import 'security/repair_privacy.dart';
import 'session.dart';
import 'state_projection.dart';
import 'model_adapter.dart';
import 'turn_access.dart';
import 'turn_history.dart';
import 'turn_input.dart';
import 'files/pdf_reading.dart';
import 'user_skills.dart';

/// 一次正式回答。只消费本轮授权、历史副本和工具结果，页面只负责交互和展示。
/// 所有后续步骤均使用同一预算、会话与取消信号，不从界面重新取得会话。
class TurnAnswer {
  TurnAnswer({
    this.beforeHistoryFit,
    this.onFirstWrite,
    this.appendState = false,
    this.compactedWindow,
    required this.approveContext,
    this.askUser,
    required this.turn,
    required this.endpoint,
    required this.settings,
    required this.term,
    required this.decision,
    required this.history,
    this.edited = false,
    required this.question,
    required this.contextualInput,
    required this.spokenAt,
    required this.policy,
    required this.service,
    this.archive,
    this.library,
    this.memorySnapshot,
    this.extraTools = const [],
    this.selected = const [],
    this.automatic = const [],
    this.hasAttachments = false,
    this.pdfReading,
    this.pdfReference,
    this.previousPdfQuestion,
    this.actions,
    this.persona = '',
  });

  /// 立绘小咕嘎的说话方式，没开时为空。
  final String persona;

  final BeforeHistoryFit? beforeHistoryFit;
  final void Function(SummaryPrefix)? onFirstWrite;
  final bool appendState;
  StateProjection? updates;
  final int? compactedWindow;
  final ChatTurn turn;
  final ApproveContext? approveContext;
  final AskUser? askUser;
  final AiEndpoint endpoint;
  final AiProfiles settings;
  final LocalTerm term;
  final TurnAccess decision;
  final TurnHistory history;
  final bool edited;
  final String question;
  final bool contextualInput;
  final DateTime spokenAt;
  final MemoryPolicy policy;
  final MemoryService service;
  final ChatStorage? archive;
  final LibraryStore? library;
  ContextSearch? _search;
  Map<String, String> get chatTitles => _search?.chatTitles ?? const {};
  // 导入可沿用编号和版本。已送出的记忆还要核对它所依据的原话。
  late final _evidence = {
    for (final item in turn.sources.available)
      if (item.originalUserEvidence case final evidence?) item.id: evidence,
  };
  bool _memoryAccessible(String id) => service.store.accessible(
    id,
    policy,
    evidence: turn.sources.localOrigins[id]?.evidence ?? _evidence[id],
  );
  bool get memoryInputsCurrent => turn.sources.memoryInputsCurrent(
    service.store.reviewAfter,
    _memoryAccessible,
  );
  bool _memoriesCurrent() => turn.sources.memoriesCurrent(
    service.store.reviewAfter,
    _memoryAccessible,
  );
  final List<AgentTool> extraTools;

  /// 本轮可以动手时提供。确认写入后课表以它为准。
  final AgentActions? actions;
  LocalTerm get _now => actions?.term ?? term;
  final List<UserSkill> selected, automatic;
  final bool hasAttachments;
  final PdfReading? pdfReading;
  final PdfPageReference? pdfReference;
  final String? previousPdfQuestion;
  bool get usedLibrary => _search?.usedLibrary == true;
  bool get _remote =>
      turn.run.state.toolNames.any((name) => name.startsWith('mcp_'));
  final proposed = <PendingMemoryConfirmation>[];
  List<AiChange> changes = const [];
  final cache = <String, MemoryItem>{};
  int? usage;
  bool get canReview =>
      turn.run.previousLimit == null &&
      turn.run.limitReason == null &&
      !turn.run.usedUserSkill &&
      selected.isEmpty &&
      proposed.isEmpty &&
      changes.isEmpty &&
      !TurnInput.containsCredential(settings, question) &&
      policy.evaluate(MemoryOperation.periodicReview).isAllowed;
  // 旧调用方只统计主回答内直接写入的变更。后台变更由整理入口返回。
  final saved = <MemoryChange>[];
  int _savedCount = 0;
  final MemoryLoadResult? memorySnapshot;
  bool _coreOnly = false;
  List<MemoryItem> get _sentMemories =>
      updates?.sentItems.toList() ?? _recalled;
  var _recalled = const <MemoryItem>[];
  String _section = '';
  bool _insufficient = false;

  ChatSession get _session => turn.target;
  bool get _attempted => turn.research?.attempted == true;
  bool get _researched => turn.research?.used == true;
  bool _allowed(MemoryOperation op) =>
      !hasAttachments &&
      !_remote &&
      decision.memory &&
      policy.evaluate(op).isAllowed;

  void _check() {
    if (turn.reply.historyCurrent?.call() == false ||
        updates?.current == false) {
      turn.run.present('');
      throw const AiEndpointException(
        '本次授权或历史资料已变化，请重新发送',
        kind: AiErrorKind.unauthorized,
      );
    }
    if (!turn.active() ||
        term.id != _session.term ||
        policy.activeWorkspaceId != term.id ||
        policy.activeSessionId != _session.id ||
        policy.providerUrl != endpoint.url) {
      throw const AiEndpointException(
        '本轮请求已失效',
        kind: AiErrorKind.unauthorized,
      );
    }
  }

  Future<void> _recall(void Function(String) notice) async {
    if (!_allowed(MemoryOperation.autoRecall)) return;
    final loaded = memorySnapshot;
    if (loaded == null) return;
    _check();
    if (loaded.readOnlyProtected) {
      notice('记忆库处于只读保护态，已暂停记忆写入');
      return;
    }
    final available = loaded.items
        .where((m) => MemoryService.canShare(m, policy))
        .toList();
    final result = recallMemoriesHierarchical(
      available,
      skill: decision.skill,
      query: question,
      previouslyUsed: {
        for (final row in turn.sources.visibleHistory)
          for (final entry in usedRevisions(row).entries)
            (entry.key, entry.value),
      },
      maxTokens: overviewTokens(compactedWindow ?? settings.effectiveWindow),
      workspaceId: term.id,
      sessionId: _session.id,
    );
    _section = result.section;
    _coreOnly =
        result.userMemories.isNotEmpty && result.contextMemories.isEmpty;
    turn.sources.recalled = result;
    _recalled = result.all;
    turn.run.activity('检索记忆 · ${_recalled.length} 条相关记录');
    for (final m in _recalled) {
      cache[m.id] = m;
    }
    turn.research?.privacy.protectValues(
      _recalled.map((m) => m.text),
      quotable: true,
    );
  }

  Future<Completion> _complete(MemoryPolicy? Function() currentPolicy) async {
    final reply = turn.reply;
    var candidate = history.edit;
    reply.pendingEdit = () => candidate;
    if (appendState) {
      final allowMemory =
          _allowed(MemoryOperation.autoRecall) &&
          memorySnapshot?.readOnlyProtected == false;
      final transient =
          policy.incognito ||
          policy.consents?.decisionFor(endpoint.url) ==
              ProviderConsentDecision.allowOnce;
      updates = StateProjection(
        session: _session,
        route: ModelAdapter.identity(endpoint),
        scope: StateUpdate.digest([
          if (!turn.run.visualization) 'plain',
          decision.legacyStart,
          decision.schedule,
          decision.noTools,
          allowMemory,
          policy.referenceChats,
          policy.autoMemory,
          policy.incognito,
          if (policy.incognito) policy.personalReads,
          policy.capabilities.disabled.map((c) => c.name).toList()..sort(),
        ]),
        persistent: !transient,
        authorized: (calendar) {
          final live = currentPolicy();
          return live != null &&
              live.activeSessionId == _session.id &&
              live.activeWorkspaceId == term.id &&
              live.providerUrl == endpoint.url &&
              live.incognito == policy.incognito &&
              live.personalReads == policy.personalReads &&
              settings.endpoint == endpoint &&
              policy.credentials.containsAll(live.credentials) &&
              (!calendar ||
                  !live.capabilities.disabled.contains(
                    AiCapability.readSchedule,
                  ));
        },
        positions: history.positions,
        available: allowMemory ? turn.sources.available : const [],
        recall: allowMemory ? turn.sources.recalled : null,
        evidence: '',
        allows: (id, revision) =>
            turn.sources.replayAllowed?.call(id, revision) == true,
      );
    }
    final checks = <bool Function()>[];
    bool historyCurrent() => checks.every((valid) => valid());
    if (turn.sources.historyCurrent case final valid?) {
      checks.add(valid);
      reply.historyCurrent = historyCurrent;
    }
    final files = [
      for (final row in turn.sources.visibleHistory) ...[
        if (row['libraryRefs'] case final List refs) ...refs,
        if (row['inheritedLibraryRefs'] case final List refs) ...refs,
      ],
    ];
    if (files.isNotEmpty) {
      checks.add(
        () =>
            library?.allowsRefs(files, term.id, policy.providerOrigin) == true,
      );
      reply.historyCurrent = historyCurrent;
    }
    if (candidate case final target?) {
      // 发送前由 runAgent 对入窗原件核验。缩窗重发不再引用它时解除依赖。
      checks.add(() => !target.sent || target.current());
      reply.historyCurrent = historyCurrent;
    }
    final credentials = settings.reservedTokens;
    final replayCurrent = ReasoningReplay.guard(
      history.messages,
      now: () => _now,
      authorized: (names) {
        final live = currentPolicy();
        return live != null &&
            !live.incognito &&
            live.activeSessionId == _session.id &&
            live.activeWorkspaceId == term.id &&
            live.providerUrl == endpoint.url &&
            settings.endpoint == endpoint &&
            credentials.containsAll(settings.reservedTokens) &&
            policy.credentials.containsAll(live.credentials) &&
            decision.memory &&
            names.every(
              (name) =>
                  AgentTool.sourceFor(name) == ToolSource.calculation ||
                  decision.allowsQuery(name, live.capabilities),
            );
      },
    );
    bool sourcesCurrent() =>
        historyCurrent() &&
        updates?.current != false &&
        _memoriesCurrent() &&
        replayCurrent();
    turn.sources.canResumeReply = () =>
        sourcesCurrent() &&
        (!turn.sources.hasMemory ||
            currentPolicy()?.evaluate(MemoryOperation.autoRecall).isAllowed ==
                true);
    final search =
        settings.endpoint == null || contextualInput || decision.noTools
        ? null
        : ContextSearch(
            session: _session,
            archive: archive,
            library: library,
            policy: policy,
            service: service,
            live: currentPolicy,
            credentials: credentials,
            decision: decision,
            evidence: const ChatEvidence(),
            answerSources: turn.sources,
            // 只在实际拿到候选或目录后绑定可见会话。仅发布工具不应中断后台回答。
            onAccess: () => reply.historyCurrent = historyCurrent,
            onFigure: (source) =>
                candidate = FigureEditTarget(source, historyCurrent),
          );
    _search = search;
    turn.interruptedSources = (partial) {
      final refs = search?.libraryRefs(partial) ?? const [];
      return {
        if (_remote) 'externalTool': true,
        if (search?.usedArchive == true) 'contextRead': true,
        if (refs.isNotEmpty) 'libraryRefs': refs,
        if (_recalled.isNotEmpty || turn.sources.hasMemory) ...{
          'memoryOrigin': policy.providerOrigin,
          'memoryAt': spokenAt.millisecondsSinceEpoch,
          'memoryRevisions': {
            for (final item in _recalled) item.id: item.revision,
            ...sourceRevisions(turn.sources.fields(partial)['exposedMemories']),
          },
        },
      };
    };
    if (search != null) {
      checks.add(
        () =>
            !search.used && !search.hasDirectory && !search.listsFiles ||
            search.current &&
                settings.endpoint == endpoint &&
                credentials.containsAll(settings.reservedTokens),
      );
    }
    if (edited) turn.run.diagnostics?.replan(ReplanReason.userCorrection);
    final answer = await turn.run.budget.wait(
      runAgent(
        turn.client,
        endpoint,
        term,
        history.messages,
        updates: updates,
        beforeHistoryFit: beforeHistoryFit,
        onFirstWrite: onFirstWrite,
        figurePrivacy: history.figurePrivacy,
        figureEdit: () => candidate,
        budget:
            compactedWindow ??
            (pdfReading == null
                ? settings.effectiveWindow
                : settings.fullPdfWindow),
        extraTools: extraTools,
        selected: selected,
        automatic: automatic,
        onLoaded: (skills) {
          _session.messages.last
            ..['userSkills'] = [for (final skill in skills) skill.reference]
            ..['userSkillsAuto'] = true;
          _excludeFromReview();
        },
        contextSearch: search,
        answerSources: turn.sources,
        actions: actions,
        persona: persona,
        hasAttachments: contextualInput,
        pdfReading: pdfReading,
        pdfReference: pdfReference,
        previousPdfQuestion: previousPdfQuestion,
        approveContext: approveContext,
        askUser: askUser,
        capabilities: policy.capabilities,
        memorySection: _section,
        currentPolicy: currentPolicy,
        sourceCurrent: sourcesCurrent,
        reservedTokens: credentials,
        memoryCurrent: memorySnapshot == null
            ? null
            : () {
                final live = currentPolicy();
                return live != null &&
                    live.providerUrl == endpoint.url &&
                    live.activeWorkspaceId == term.id &&
                    live.activeSessionId == _session.id &&
                    policy.credentials.containsAll(live.credentials) &&
                    live.evaluate(MemoryOperation.autoRecall).isAllowed;
              },
        decision: decision,
        run: turn.run,
        research: turn.research,
        onStage: reply.stage,
        memoryService: service,
        userText: question,
        memoryMessageIndex: _session.messages.length - 1,
        spokenAt: spokenAt,
        stillActive: turn.active,
        memoryPolicy: policy,
        sessionId: _session.id,
        onPendingMemoryConfirmation: proposed.add,
        onMemorySaved: (n) => _savedCount += n,
        onTool: (_) {},
        onToolRound: reply.nextRound,
        includeStudyPrefix: reply.includeStudyPrefix,
        previousNote: _session.messages.length >= 2
            ? _session.messages[_session.messages.length - 2]['applicationNote']
            : null,
        onDisclosure: (note) => reply.disclosure = note,
        onLookup: reply.verifiedLookup,
        onFreeTime: turn.availability.observe,
        update: reply.update,
      ),
    );
    if (candidate?.sent == true) reply.edit = candidate;
    return answer;
  }

  // 自动审查继续看 excludeFromReview。主动回查还需知道输入本身是否已被排除。
  // 同一轮可能先加载技能又调用其他工具，只记录第一次排除前的状态。
  void _excludeFromReview() {
    final user = _session.messages.last;
    user['reviewExcludedByReply'] ??= user['excludeFromReview'] != true;
    user['excludeFromReview'] = true;
  }

  Data _record(String content, {required bool hadMemory}) {
    final run = turn.run;
    final state = run.state;
    // 只读过文件的回答仍可用于追问，由文件的当前状态决定能否再发送。
    final contextRead = _search?.usedArchive == true;
    final libraryRefs = _search?.libraryRefs(content) ?? const [];
    // 已核实的公开检索仍由 webQuery / webSources 隔离自动审查。
    // 不覆盖输入侧已有的排除标记，主动回查还要逐项核验实际工具来源。
    final exclude = _remote || _attempted && (!_researched || _insufficient);
    if (state.tools.contains(contextRequestLabel)) {
      _session.messages.last.remove('reviewOrigin');
      _session.messages.last.remove('typedReviewOrigin');
    }
    if (exclude || state.tools.contains(contextRequestLabel)) {
      _excludeFromReview();
    }
    if (_attempted || _remote) {
      final user = _session.messages.last;
      if (_attempted) user['webQuery'] = true;
      if (_remote) user['externalTool'] = true;
    }
    if (!canReview) {
      _session.messages.last.remove('reviewOrigin');
      _session.messages.last.remove('typedReviewOrigin');
    }
    final fields = turn.sources.fields(content);
    final message = <String, dynamic>{
      'role': 'assistant',
      'content': content,
      ...fields,
      ...state.processRecord(),
      if (state.toolSteps.isNotEmpty) 'toolSteps': state.toolSteps,
      if (!decision.localFigures) 'localFigures': false,
      if (run.figures.imagesIn(content) case final List<String> images
          when images.isNotEmpty)
        'figureImages': images,
      'uiLanguage': 'v2',
      if (!run.visualization) 'visualization': false,
      'runId': run.runId,
      if (_insufficient) 'insufficientEvidence': true,
      if (turn.reply.disclosure case final note?) 'applicationNote': note,
      if (turn.reply.studyCheckFor(content) case final checks?)
        'studyCheck': checks,
      if (content.trim().isEmpty &&
          proposed.isEmpty &&
          _savedCount == 0 &&
          turn.reply.disclosure == null)
        'error': '未收到可交付的正文',
      if (exclude || hasAttachments) 'excludeFromReview': true,
      if (_remote) 'externalTool': true,
      if (_researched) ...{
        'agentSearch': true,
        'webSources': turn.research!.records(content),
        'planSources': [
          if (!_insufficient)
            for (final record in turn.research!.records(content))
              if (record['evidence'] != null && record['claim'] != null)
                record['url'],
        ],
      } else if (_attempted)
        'webQuery': true,
      'tools': state.tools,
      // tools 只有成功步骤的展示名。保留实际派发的编号，含等待确认和未完成的调用。
      if (state.toolNames.isNotEmpty) 'toolNames': state.toolNames,
      if (turn.sources.hasWeb &&
          (changes.isNotEmpty || state.toolNames.contains(AgentActions.change)))
        'webInContext': true,
      if (contextualInput || usedLibrary) 'externalContent': true,
      if (decision.userAttachment && changes.isNotEmpty)
        'attachmentProposal': true,
      if (proposed.isNotEmpty) 'pendingMemory': true,
      if (contextRead || fields['readChats'] != null) 'contextRead': true,
      if (libraryRefs.isNotEmpty) 'libraryRefs': libraryRefs,
      if (state.activities.isNotEmpty) 'activities': state.activities,
      'runMetrics': run.metrics,
      'skill': decision.skill.name,
      if (state.reasoning.isNotEmpty)
        'reasoning': withoutMemoryPayload(
          stripGugaUiDecisionMarker(state.reasoning),
        ),
      if (turn.sources.hasMemory ||
          _recalled.isNotEmpty ||
          hadMemory ||
          proposed.isNotEmpty ||
          state.toolNames.any((name) => name.contains('memor'))) ...{
        'memoryOrigin': policy.providerOrigin,
        'memoryAt': spokenAt.millisecondsSinceEpoch,
        'memoryRevisions': {
          for (final item in _recalled) item.id: item.revision,
          ...sourceRevisions(fields['exposedMemories']),
        },
        if (_coreOnly && updates?.sentRelated != true) 'coreOnly': true,
      },
      if (_sentMemories.isNotEmpty)
        'memories': [
          for (final item in _sentMemories)
            {
              'id': item.id,
              'category': item.category.title,
              'type': item.type.name,
              'scope': item.scope.name,
            },
        ],
    };
    _session.messages.add(message);
    return message;
  }

  Future<Data> finish({
    required void Function(String) notice,
    required MemoryPolicy? Function() currentPolicy,
    MemoryPolicy? Function()? foregroundPolicy,
  }) async {
    final forWrite = foregroundPolicy ?? currentPolicy;
    _check();
    await _recall(notice);
    _check();
    Completion answer;
    try {
      answer = await _complete(currentPolicy);
    } on LimitWithoutAnswer {
      // 保留工具调用前已交付的正文，仍经组装、来源核对和撤销恢复点。
      answer = Completion()..finished = true;
    } on IOException {
      // 关闭连接也可能是本轮超时的结果。若依赖的来源已经失效，
      // 走与正常收包相同的撤回和提示；只有有效请求才上报传输错误。
      turn.run.budget.check();
      _check();
      rethrow;
    }
    _check();
    usage = answer.contextUsage;
    final finalText = answer.text;
    final native = ResponsesReplay.take(answer);
    final toolHistory = native?.tools ?? answer.toolHistory;
    answer.toolHistory = const [];
    final previous = turn.reply.assemble(answer);
    final external = _attempted || _remote;
    final kinds = decision.proposalKinds(imported: turn.run.usedImportedSkill);
    if (previous.isNotEmpty) {
      validatedChanges(
        turn.reply.edit != null ? stripEditBusiness(answer.text) : answer.text,
        _now,
        kinds,
        policy.capabilities,
        external: external,
      );
    }
    // 错号只剥离该编号。包括工具前的正文在内，只要仍有一处可核对的引用，就保留来源资格。
    _insufficient =
        _attempted &&
        (!_researched ||
            turn.reply.removedCitation &&
                !turn.research!
                    .records(answer.text)
                    .any((source) => source['claim'] != null));
    if (answer.interrupted) {
      final reason = answer.finishReason == 'length' ? '输出达到限制' : '回复中断';
      turn.run.activity('$reason，已保留收到的正文');
      notice('$reason，已保留收到的正文，可继续提问让它接着写');
    }
    // 正文交付后可能进入记忆提交或辅助请求，先撤销可继续状态。
    if (turn.run.checkpoint != null) {
      await turn.run.beforeDispatch(unsafe: true);
    }
    _check();
    final modelText = stripGugaUiDecisionMarker(answer.text);
    final hadMemory =
        withoutMemoryPayload(modelText).trim() != modelText.trim();
    final budget = turn.run.budget;
    final sources = {
      if (turn.run.recheckedLocal) RepairSource.localTool,
      if (hasAttachments) RepairSource.attachment,
      if (contextualInput || _search?.usedArchive == true) RepairSource.context,
      if (_remote) RepairSource.remote,
      if (_attempted) RepairSource.search,
      if (hadMemory) RepairSource.memoryProtocol,
    };
    final audit = GugaReplyAudit();
    final content = await budget.wait(
      turn.reply.finalize(
        answer,
        audit: audit,
        question: question,
        budget: settings.effectiveWindow,
        repair: (prompt) => repairUiCompletion(
          turn.client,
          endpoint,
          prompt,
          turn.active,
          privacy: RepairPrivacy(
            adapter: turn.run.modelFor(endpoint),
            endpoint: endpoint,
            prompt: prompt,
            workspace: term.id,
            session: _session.id,
            current: () =>
                turn.active() &&
                    _session.term == term.id &&
                    settings.endpoint == endpoint &&
                    updates?.current != false &&
                    _memoriesCurrent()
                ? forWrite()
                : null,
            sources: {...sources, ...turn.reply.repairSources},
            recalled: _sentMemories,
            credentials: settings.reservedTokens,
            protected: turn.research?.privacy,
            resent: [
              if (turn.reply.edit case final edit? when edit.current()) ...[
                if (edit.originals.isEmpty)
                  edit.source
                else
                  ...edit.originals.values,
                jsonEncode(question),
              ],
            ],
            history: _session.messages
                .take(_session.messages.length - 1)
                .map((row) => row['content'])
                .whereType<String>(),
          ),
          budget: budget,
          singleRequest: true,
          maxTokens: repairOutputLimit(prompt, settings.effectiveWindow),
        ),
      ),
    );
    _check();
    if (audit.notice case final notice?) {
      turn.reply.disclosure = (turn.reply.disclosure ?? '') + notice;
    }
    // 拼接、去协议和卡片校验均可能改变正文，只允许最终通过的对象进入确认队列。
    changes = validatedChanges(
      content,
      _now,
      kinds,
      policy.capabilities,
      external: external,
    );
    final reads = turn.sources.toolReads;
    if (reads.isNotEmpty && !policy.incognito) {
      try {
        await service.store.recordUsage(
          reads.keys,
          revisions: reads,
          canCommit: () =>
              turn.active() &&
              forWrite() != null &&
              turn.reply.historyCurrent?.call() != false,
        );
      } on Exception {
        // 使用统计不影响回复或记忆本身。
      } on StateError {
        _check();
      }
    }
    _check();
    if (audit.before.any((r) => r.editFailure != null)) {
      _session.messages.last.remove('reviewOrigin');
      _session.messages.last.remove('typedReviewOrigin');
    }
    final live = proposed.isEmpty ? null : forWrite();
    if (proposed.isNotEmpty &&
        proposed.every((p) => p.automatic) &&
        proposed.fold<int>(0, (n, p) => n + p.count) <= 3 &&
        !external &&
        !contextualInput &&
        !hasAttachments &&
        !turn.run.usedUserSkill &&
        _search?.usedLibrary != true &&
        !answer.interrupted &&
        live != null &&
        live.evaluate(MemoryOperation.autoWrite).isAllowed) {
      bool current() {
        final now = forWrite();
        return turn.active() &&
            turn.reply.historyCurrent?.call() != false &&
            updates?.current != false &&
            now != null &&
            now.providerUrl == live.providerUrl &&
            now.activeSessionId == live.activeSessionId &&
            now.activeWorkspaceId == live.activeWorkspaceId &&
            live.credentials.containsAll(now.credentials) &&
            now.evaluate(MemoryOperation.autoWrite).isAllowed;
      }

      final result = await service.saveOnDelivery(
        proposed,
        policy: live,
        current: current,
      );
      proposed.clear();
      turn.run.settleMemorySteps(result.ok);
      if (result.ok) {
        saved.addAll(result.saved);
        _savedCount += result.savedCount;
        for (final change in saved) {
          cache[change.item.id] = change.item;
        }
      } else {
        _check();
        notice('记忆未更新，原话或授权已变化');
      }
    }
    // 工具返回后才发现整轮需要确认，补登记实际展示的确认卡。
    for (final action in proposed) {
      if (action.automatic) turn.run.requestApproval('memory');
    }
    final memoryWrite = turn.run.state.toolNames.any(
      (name) => name == 'update_memory' || name == 'forget_memory',
    );
    if (memoryWrite && _savedCount == 0 && proposed.isEmpty) {
      turn.reply.disclosure = ActionReceipts.withMemoryFailure(
        turn.reply.disclosure,
      );
    }
    final message = _record(content, hadMemory: hadMemory);
    if (answer.interrupted) {
      message.addAll(turn.interruption(content));
      if (_researched && !_insufficient) message.remove('unverifiedWeb');
    }
    if (FigureData.hasBindings(content)) {
      message['privateFigures'] = true;
    }
    if (audit.delivered.isNotEmpty) {
      if (message['privateFigures'] == true ||
          sources.isNotEmpty ||
          turn.reply.repairSources.isNotEmpty) {
        message['privateFigures'] = true;
      } else if (turn.run.state.tools.isNotEmpty) {
        message['publicFigureTools'] = true;
      }
      HistoryFigure.inMessage(message, checked: audit.delivered);
    }
    ResponsesReplay.prune(_session.messages, turn.run.adapter);
    if (answer.studyCheck != null ||
        answer.interrupted ||
        turn.run.budget.attempted('ask_user') ||
        turn.run.budget.questionErrors > 0) {
      return message;
    }
    // 回放协议要求原始内容逐字一致。若交付时移除了可视化内容，
    // 不要通过原始推理或工具轨迹把它重新写进存档。
    if (!turn.run.visualization &&
        [
          finalText,
          answer.reasoning,
          answer.summary,
          ?answer.progressText,
          for (final row in toolHistory)
            if (row['role'] == 'assistant') ...[
              if (row['content'] case final String text) text,
              if (row['reasoning_content'] case final String text) text,
            ],
        ].any((text) => plainReply(text, allowCards: false) != text)) {
      return message;
    }
    ReasoningReplay.save(
      turn.run.adapter,
      _session.messages[_session.messages.length - 2],
      message,
      turn.run.adapter?.usesResponses == true
          ? (policy.incognito || hadMemory || turn.run.usedUserSkill
                ? ''
                : native?.text ?? '')
          : answer.reasoning,
      turn.sources,
      encrypted: native?.encrypted,
      calendarSource: updates?.calendarSource,
      receivedCalendar: updates?.includesCalendar == true,
      tools:
          !hadMemory &&
              !turn.run.usedUserSkill &&
              !policy.incognito &&
              _search?.hasDirectory != true &&
              _search?.listsFiles != true &&
              _search?.used != true &&
              changes.isEmpty &&
              !contextualInput &&
              audit.delivered.isEmpty
          ? toolHistory
          : const [],
      finalText: finalText,
      term: term,
      sessionId: _session.id,
      allExams: actions != null,
      credentials: settings.reservedTokens,
      protected: history.protected,
    );
    return message;
  }
}
