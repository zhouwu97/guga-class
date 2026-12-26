import 'dart:convert' show jsonEncode;
import 'dart:io' show IOException;

import '../../ai_endpoint.dart';
import '../../ai_import.dart' show AiChange;
import '../../ai_settings.dart';
import '../workspaces/workspace.dart';
import 'agent.dart';
import 'agent_actions.dart';
import 'agent_context.dart';
import 'agent_runtime.dart';
import 'chat_turn.dart';
import 'context_request.dart';
import 'decision_diagnostics.dart';
import 'generative_ui/decision_marker.dart';
import 'generative_ui/figure_context.dart';
import 'generative_ui/lang/repair.dart';
import 'context_search.dart';
import 'files/library_store.dart';
import 'lesson_topic.dart';
import 'memory/chat_evidence.dart';
import 'memory/memory_evidence.dart';
import 'memory/memory_model.dart';
import 'memory/memory_protocol.dart';
import 'memory/memory_recall.dart';
import 'memory/memory_service.dart';
import 'memory/memory_store.dart';
import 'reasoning_replay.dart';
import 'reply_protocol.dart';
import 'security/capabilities.dart';
import 'security/memory_policy.dart';
import 'security/repair_privacy.dart';
import 'session.dart';
import 'state_projection.dart';
import 'model_adapter.dart';
import 'skills.dart';
import 'turn_decision.dart';
import 'turn_history.dart';
import 'turn_input.dart';
import 'user_skills.dart';
import 'web_search.dart';

/// 一次正式回答。只消费本轮授权、历史副本和工具结果，页面只负责交互和展示。
/// 所有后续步骤均使用同一预算、会话与取消信号，不从界面重新取得会话。
class TurnAnswer {
  TurnAnswer({
    this.beforeHistoryFit,
    this.onFirstWrite,
    this.toolScope = '',
    this.appendState = false,
    this.compactedWindow,
    required this.approveContext,
    required this.turn,
    required this.endpoint,
    required this.settings,
    required this.term,
    required this.decision,
    required this.history,
    this.previousTopic,
    this.continuedLessonRunId,
    this.retry = false,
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
    this.actions,
    this.persona = '',
  });

  /// 立绘小咕嘎的说话方式，没开时为空。
  final String persona;

  final BeforeHistoryFit? beforeHistoryFit;
  final void Function(SummaryPrefix)? onFirstWrite;
  final bool appendState;
  final String toolScope;
  StateProjection? updates;
  final int? compactedWindow;
  final ChatTurn turn;
  final ApproveContext? approveContext;
  final AiEndpoint endpoint;
  final AiProfiles settings;
  final LocalTerm term;
  final TurnDecision decision;
  final TurnHistory history;
  final LessonTopic? previousTopic;
  final String? continuedLessonRunId;
  final bool retry, edited;
  final String question;
  final bool contextualInput;
  final DateTime spokenAt;
  final MemoryPolicy policy;
  final MemoryService service;
  final ChatStorage? archive;
  final LibraryStore? library;
  ChatEvidence evidence = const ChatEvidence();
  ContextSearch? _search;
  int? _historyRevision;
  bool get _evidenceCurrent =>
      evidence.section.isEmpty || archive?.historyRevision == _historyRevision;
  bool _memoriesCurrent() => turn.sources.memoriesCurrent(
    service.store.reviewAfter,
    (id) => service.store.accessible(
      id,
      policy,
      evidence: turn.sources.localOrigins[id]?.evidence,
    ),
  );
  final List<AgentTool> extraTools;

  /// 本轮可以动手时提供。确认写入后课表以它为准。
  final AgentActions? actions;
  LocalTerm get _now => actions?.term ?? term;
  final List<UserSkill> selected, automatic;
  final bool hasAttachments;
  bool get _remote =>
      turn.run.state.toolNames.any((name) => name.startsWith('mcp_'));
  final proposed = <PendingMemoryConfirmation>[];
  List<AiChange> changes = const [];
  final cache = <String, MemoryItem>{};
  int? usage;
  bool get canReview =>
      !turn.run.usedUserSkill &&
      selected.isEmpty &&
      proposed.isEmpty &&
      changes.isEmpty &&
      !retry &&
      !edited &&
      !TurnInput.containsCredential(settings, question) &&
      ((_attempted || _remote || hasAttachments) ||
          !_insufficient &&
              !contextualInput &&
              turn.run.state.toolNames.every(ContextSearch.isLookup)) &&
      policy.evaluate(MemoryOperation.periodicReview).isAllowed;
  int _savedCount = 0;
  final MemoryLoadResult? memorySnapshot;
  bool _coreOnly = false;
  List<MemoryChange> saved = const [];
  bool get _auto =>
      selected.isEmpty &&
      !turn.run.usedUserSkill &&
      memorySnapshot?.readOnlyProtected == false &&
      !retry &&
      !edited &&
      !contextualInput &&
      !_attempted &&
      !explicitMemoryIntent(question) &&
      !declinesMemoryStorage(question) &&
      !TurnInput.containsCredential(settings, question) &&
      _allowed(MemoryOperation.autoWrite);
  bool get _canPropose =>
      _auto &&
      !_insufficient &&
      proposed.isEmpty &&
      turn.run.state.toolNames.every(ContextSearch.isLookup);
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

  void _check({bool checkState = true}) {
    if (turn.reply.historyCurrent?.call() == false ||
        (checkState && updates?.current == false)) {
      turn.run.present('');
      throw const AiEndpointException('本次授权或历史资料已变化，请重新发送');
    }
    if (!turn.active() ||
        !_evidenceCurrent ||
        term.id != _session.term ||
        policy.activeWorkspaceId != term.id ||
        policy.activeSessionId != _session.id ||
        policy.providerUrl != endpoint.url) {
      throw const AiEndpointException('本轮请求已失效');
    }
  }

  Future<void> _recall(void Function(String) notice) async {
    if (!_allowed(MemoryOperation.autoRecall)) return;
    final loaded = memorySnapshot;
    if (loaded == null) return;
    _check();
    _historyRevision = archive?.historyRevision;
    if (loaded.readOnlyProtected) {
      notice('记忆库处于只读保护态，已暂停记忆写入');
      return;
    }
    final available = loaded.items
        .where((m) => MemoryService.canShare(m, policy))
        .toList();
    final result = recallMemoriesHierarchical(
      available,
      skill: decision.effectiveSkill,
      query: question,
      recentContext: history.recent,
      previouslyUsed: {
        for (final row in turn.sources.visibleHistory)
          for (final entry in usedRevisions(row).entries)
            (entry.key, entry.value),
      },
      requireRelevanceForUnpinnedUser: true,
      workspaceId: term.id,
      sessionId: _session.id,
    );
    if (result.overflow) notice('核心画像已达上限，请在「管理记忆」中精简或置顶');
    final disk = archive;
    if (disk != null &&
        policy.referenceChats &&
        decision.recallsChats &&
        ChatEvidence.needed(question) &&
        !TurnInput.containsCredential(settings, question)) {
      final watch = Stopwatch()..start();
      try {
        evidence = await ChatEvidence.retrieve(
          storage: disk,
          policy: policy,
          query: question,
          reviewAfter: loaded.reviewAfter,
          tombstones: loaded.tombstones,
          memories: available,
          current: turn.active,
        );
      } on Exception {
        notice('未能检索聊天记录');
      }
      _check();
      turn.run.activity(
        '参考聊天记录 · ${evidence.sources.length} 个对话 · ${watch.elapsedMicroseconds} µs',
      );
      if (evidence.section.isNotEmpty) {
        turn.research?.privacy.protectText(evidence.section, quotable: true);
      }
    }
    _section = [
      if (result.section.isNotEmpty) result.section,
      if (evidence.section.isNotEmpty) evidence.section,
    ].join('\n');
    _coreOnly =
        result.userMemories.isNotEmpty &&
        result.contextMemories.isEmpty &&
        evidence.sources.isEmpty;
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
        toolScope: toolScope,
        scope: StateUpdate.digest([
          decision.story,
          decision.scene.from,
          decision.avoidSchedule,
          decision.refusesMemory,
          decision.refusesChats,
          decision.schedule,
          decision.noTools,
          allowMemory,
          policy.referenceChats,
          policy.autoMemory,
          policy.incognito,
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
        evidence: evidence.section,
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
            decision.recallsSession &&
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
        _evidenceCurrent &&
        replayCurrent();
    final search =
        settings.endpoint == null ||
            contextualInput ||
            decision.story ||
            decision.noTools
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
            evidence: evidence,
            answerSources: turn.sources,
            // 只在实际拿到候选或目录后绑定可见会话。仅发布工具不应中断后台回答。
            onAccess: () => reply.historyCurrent = historyCurrent,
            onFigure: (source) =>
                candidate = FigureEditTarget(source, historyCurrent),
          );
    _search = search;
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
        budget: compactedWindow ?? settings.effectiveWindow,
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
        approveContext: approveContext,
        capabilities: policy.capabilities,
        memorySection: _section,
        currentPolicy: currentPolicy,
        sourceCurrent: sourcesCurrent,
        memoryCurrent: memorySnapshot == null
            ? null
            : () {
                final live = currentPolicy();
                return live != null &&
                    live.providerUrl == endpoint.url &&
                    live.activeWorkspaceId == term.id &&
                    live.activeSessionId == _session.id &&
                    policy.credentials.containsAll(live.credentials) &&
                    live.evaluate(MemoryOperation.autoRecall).isAllowed &&
                    (evidence.section.isEmpty || live.referenceChats);
              },
        decision: decision,
        run: turn.run,
        research: turn.research,
        onStage: reply.stage,
        automaticCandidates: _auto,
        memoryService: service,
        userText: question,
        spokenAt: spokenAt,
        stillActive: turn.active,
        memoryPolicy: policy,
        sessionId: _session.id,
        onPendingMemoryConfirmation: proposed.add,
        onMemorySaved: (n) => _savedCount += n,
        onTool: (_) {},
        onToolRound: reply.nextRound,
        onLookup: reply.verifiedLookup,
        previousLookup: history.lookup,
        previousTopic: previousTopic,
        onFreeTime: turn.availability.observe,
        update: reply.update,
      ),
    );
    if (candidate?.sent == true) reply.edit = candidate;
    return answer;
  }

  void _checkEvidence(Completion answer, String previous) {
    final review = turn.review;
    final refs = turn.research?.sources ?? const <SearchSource>[];
    final badCitation =
        _researched && !WebSearchResult(answer.text, refs).referencesMatch();
    _insufficient =
        review.missing || (_attempted && !_researched) || badCitation;
    if (!_insufficient && !review.needsReview) return;
    // 末段不可信时只保留经独立复核的前文。通知仍须专门核验，不带回业务卡。
    answer.text = [
      if (previous.isNotEmpty &&
          !review.needsReview &&
          WebSearchResult(previous, refs).referencesMatch())
        ReplyProtocol(question).present(previous, streaming: false),
      if (badCitation)
        '这段回答的引用与本轮检索结果不符，已保留实际取得的来源供核对。'
      else if (review.needsReview)
        review.summary(refs)
      else
        '本轮未取得联网证据，不能据此给出联网结论。',
      if (decision.guidance.isNotEmpty)
        if (_insufficient || !decision.guidance.contains(AiSkill.study))
          turn.availability.localReport
        else
          turn.availability.preview(answer.text),
    ].join('\n\n');
  }

  // 只核对允许自动写入的用户原话。纯回查轮可作证，工具结果与助手回复都不作证。
  bool _eligibleEarlier(int i) {
    final rows = _session.messages;
    if (i < _session.historyFrom || i + 1 >= rows.length) return false;
    final q = rows[i], a = rows[i + 1];
    final stamp = q['sentAt'];
    final names = a['toolNames'];
    final lookupOnly = ContextSearch.onlyLookups(names);
    return q['role'] == 'user' &&
        a['role'] == 'assistant' &&
        q['autoOrigin'] != null &&
        q['autoOrigin'] == policy.providerOrigin &&
        stamp is int &&
        stamp > memorySnapshot!.reviewAfter &&
        stamp <= spokenAt.millisecondsSinceEpoch &&
        q['content'] is String &&
        !TurnInput.containsCredential(settings, q['content']) &&
        !declinesMemoryStorage(q['content']) &&
        (lookupOnly ||
            names == null &&
                !(a['tools'] is List && (a['tools'] as List).isNotEmpty)) &&
        [q, a].every(
          (m) =>
              ChatSession.inConversation(m) &&
              !ChatSession.privateInput(m) &&
              m['excludeFromReview'] != true &&
              m['scene'] == null &&
              m['story'] != true &&
              m['status'] == null,
        );
  }

  MemoryProposal _proposal(MemoryDraft draft, int index) {
    final current = (
      draft: draft,
      input: question,
      index: index,
      spokenAt: spokenAt,
    );
    // 本轮有匹配但被否定、转述或引用时，不能翻找旧消息来绕过拦截。
    if (alignEvidence(draft.text, question) != null) return current;
    for (var i = index - 2; i >= _session.historyFrom; i--) {
      if (!_eligibleEarlier(i)) continue;
      final row = _session.messages[i];
      final input = row['content'] as String;
      if (alignEvidence(draft.text, input) != null) {
        return (
          draft: draft,
          input: input,
          index: i,
          spokenAt: DateTime.fromMillisecondsSinceEpoch(row['sentAt'] as int),
        );
      }
    }
    return current;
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
    if (_canPropose) {
      _session.messages.last['autoOrigin'] = policy.providerOrigin;
    }
    final fields = turn.sources.fields(content);
    final message = <String, dynamic>{
      'role': 'assistant',
      'content': content,
      ...fields,
      ...state.processRecord(),
      if (state.toolSteps.isNotEmpty) 'toolSteps': state.toolSteps,
      if (!decision.localFigures) 'localFigures': false,
      'uiLanguage': 'v2',
      'runId': run.runId,
      if (_insufficient) 'insufficientEvidence': true,
      if (exclude || hasAttachments) 'excludeFromReview': true,
      if (_remote) 'externalTool': true,
      if (_researched) ...{
        'agentSearch': true,
        'webSources': turn.research!.records(content),
        if (_insufficient || turn.review.needsReview)
          'planSources': [
            if (!_insufficient)
              for (final source in turn.research!.sources)
                if (turn.review.accepts(source.uri)) source.uri.toString(),
          ],
      } else if (_attempted)
        'webQuery': true,
      if (decision.startsTopic && decision.openConversation ||
          continuedLessonRunId != null ||
          state.figures > 0 ||
          retry)
        'explanation': true,
      if (decision.story) ...{'story': true, 'excludeFromReview': true},
      if (decision.startsTopic) 'startsTopic': true,
      'tools': state.tools,
      // tools 只有成功步骤的展示名。保留实际派发的编号，含等待确认和未完成的调用。
      if (state.toolNames.isNotEmpty) 'toolNames': state.toolNames,
      if (turn.sources.hasWeb &&
          (changes.isNotEmpty || state.toolNames.contains(AgentActions.change)))
        'webInContext': true,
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
          for (final change in saved) change.item.id: change.item.revision,
          ...sourceRevisions(fields['exposedMemories']),
        },
        if (_coreOnly && updates?.sentRelated != true) 'coreOnly': true,
      },
      if (evidence.sources.isNotEmpty) 'chatReferences': evidence.sources,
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
  }) async {
    _check();
    await _recall(notice);
    _check();
    final Completion answer;
    try {
      answer = await _complete(currentPolicy);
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
    final toolHistory = answer.toolHistory;
    answer.toolHistory = const [];
    final previous = turn.reply.assemble(answer);
    final external = _attempted || _remote;
    final kinds = decision.proposalKinds(
      question,
      imported: turn.run.usedImportedSkill,
    );
    if (previous.isNotEmpty) {
      validatedChanges(
        turn.reply.edit != null ? stripEditBusiness(answer.text) : answer.text,
        _now,
        kinds,
        policy.capabilities,
        external: external,
      );
    }
    _checkEvidence(answer, previous);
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
      if (decision.story) RepairSource.story,
      if (hasAttachments) RepairSource.attachment,
      if (contextualInput || evidence.sources.isNotEmpty) RepairSource.context,
      if (_remote) RepairSource.remote,
      if (_attempted || turn.review.needsReview) RepairSource.search,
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
                ? currentPolicy()
                : null,
            sources: {...sources, ...turn.reply.repairSources},
            recalled: _sentMemories,
            credentials: settings.reservedTokens,
            protected: turn.research?.privacy,
            resent: [
              if (turn.reply.edit case final edit? when edit.current()) ...[
                edit.source,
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
    // 拼接、去协议和卡片校验均可能改变正文，只允许最终通过的对象进入确认队列。
    changes = validatedChanges(
      content,
      _now,
      kinds,
      policy.capabilities,
      external: external,
    );
    if (_recalled.isNotEmpty && !policy.incognito) {
      try {
        await service.store.recordUsage(
          [for (final item in _recalled) item.id],
          canCommit: () =>
              turn.active() && turn.reply.historyCurrent?.call() != false,
        );
      } on Exception {
        // 使用统计不影响回复或记忆本身。
      } on StateError {
        _check();
      }
    }
    _check();
    if (_canPropose &&
        hadMemory &&
        !audit.before.any((r) => r.editFailure != null)) {
      final index = _session.messages.length - 1;
      final sources = <MemoryProposal>[];
      bool current() {
        final live = currentPolicy();
        final row = _session.messages.elementAtOrNull(index);
        return turn.active() &&
            turn.reply.historyCurrent?.call() != false &&
            live != null &&
            live.activeWorkspaceId == term.id &&
            live.activeSessionId == _session.id &&
            live.providerUrl == endpoint.url &&
            live.evaluate(MemoryOperation.autoWrite).isAllowed &&
            row?['role'] == 'user' &&
            row?['content'] == question &&
            row?['failed'] != true &&
            sources.every(
              (p) =>
                  p.index == index ||
                  _eligibleEarlier(p.index) &&
                      _session.messages[p.index]['content'] == p.input &&
                      _session.messages[p.index]['sentAt'] ==
                          p.spokenAt.millisecondsSinceEpoch,
            );
      }

      try {
        final proposals = parseMemoryPayloads(
          modelText,
          allowAuto: true,
          workspaceId: term.id,
        ).auto;
        for (final draft in proposals.take(16)) {
          sources.add(_proposal(draft, index));
        }
        final beforeSave = service.store.contentGeneration;
        final outcome = await service.candidates(
          snapshot: memorySnapshot!,
          policy: policy,
          current: current,
          proposals: sources,
          currentIndex: index,
        );
        saved = outcome.saved;
        turn.sources.changed({
          for (final change in saved) change.item.id: change.item.revision,
        });
        if (saved.isNotEmpty) _search?.didSaveMemory(beforeSave);
        _savedCount += saved.length;
        for (final change in saved) {
          cache[change.item.id] = change.item;
        }
      } catch (_) {
        if (turn.active()) notice('本次自动记忆未保存');
      }
      _check(checkState: saved.isEmpty);
    }
    var body = content;
    if (body.trim().isEmpty) {
      body = emptyReplyFallback(
        savedCount: _savedCount,
        pendingConfirmations: proposed.length,
        hadMemoryPayload: hadMemory,
      );
    } else if (_savedCount == 0 &&
        proposed.isEmpty &&
        !body.endsWith(unsavedMemoryNote) &&
        promisesFutureMemory(body)) {
      body = '$body\n$unsavedMemoryNote';
    }
    final message = _record(body, hadMemory: hadMemory);
    if (audit.delivered.isNotEmpty) {
      if (sources.isNotEmpty || turn.reply.repairSources.isNotEmpty) {
        message['privateFigures'] = true;
      } else if (turn.run.state.tools.isNotEmpty) {
        message['publicFigureTools'] = true;
      }
      HistoryFigure.inMessage(message, checked: audit.delivered);
    }
    ReasoningReplay.save(
      turn.run.adapter,
      _session.messages[_session.messages.length - 2],
      message,
      answer.reasoning,
      turn.sources,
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
    if (decision.openConversation &&
        sources.isEmpty &&
        _sentMemories.isEmpty &&
        !_insufficient &&
        turn.run.state.toolNames.isEmpty) {
      _session.lastLessonRunId = decision.startsTopic
          ? turn.run.runId
          : continuedLessonRunId;
    }
    return message;
  }
}
