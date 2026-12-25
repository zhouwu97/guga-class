import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:ag_ui/ag_ui.dart' as ag;
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/ai_import.dart';
import 'package:guga_schedule/ai_settings.dart';
import 'package:guga_schedule/features/ai/agent_actions.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/agent_reply.dart';
import 'package:guga_schedule/features/ai/chat_dispatch.dart';
import 'package:guga_schedule/features/ai/chat_turn.dart';
import 'package:guga_schedule/features/ai/completion.dart';
import 'package:guga_schedule/features/ai/files/document.dart';
import 'package:guga_schedule/features/ai/files/library_store.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/repair.dart';
import 'package:guga_schedule/features/ai/generative_ui/state.dart';
import 'package:guga_schedule/features/ai/memory/memory_service.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/ai/plans/study_plan_model.dart';
import 'package:guga_schedule/features/ai/prompt_skills.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/security/repair_privacy.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/token_usage.dart';
import 'package:guga_schedule/features/ai/turn_input.dart';
import 'package:guga_schedule/features/ai/user_skills.dart';
import 'package:guga_schedule/features/ai/web_search.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'eval_csv.dart';
import 'eval_mcp.dart';
import 'eval_probe.dart';

typedef EvalAnswer = ({String original, String body, GugaReplyAudit? audit});
const evalSkillsVariant = hybridSkillsEnabled ? 'B' : 'A';

// 评测进程只复用该接口的能力观测，不访问应用的系统安全存储。
class EvalProfiles extends AiProfiles {
  EvalProfiles(this.endpoint, {this.mcpMode, this.mcpPadKB = 0, int? window})
    : super([
        {
          'key': endpoint.key,
          'web_mode': mcpMode == null && !webStub ? 'off' : 'auto',
          if (window != null) ...{
            'model': endpoint.model,
            'limit': window,
            'customLimit': true,
            'taskLimits': {
              endpoint.model: {'window': window},
            },
          },
        },
      ]);

  /// GUGA_EVAL_WEB=1 时开放联网工具，但只接本机固定资料，不真正上网。
  /// 用来核对回查后能否检索，以及检索词有没有带出个人资料。
  static final webStub = Platform.environment['GUGA_EVAL_WEB'] == '1';
  final webSent = <String>[];

  @override
  SearchProvider searchProvider(
    HttpClient client, {
    bool allowTavily = false,
    void Function({required bool responses})? beforeSearch,
    void Function(String)? onSummary,
    void Function(int, int)? onSearchUsage,
    void Function(TokenUsage?)? onSearchReport,
    int? maxSearchOutputTokens,
    void Function(String?)? onSearchEffort,
  }) => webStub
      ? _FixedSearch(webSent)
      : super.searchProvider(
          client,
          allowTavily: allowTavily,
          beforeSearch: beforeSearch,
          onSummary: onSummary,
          onSearchUsage: onSearchUsage,
          onSearchReport: onSearchReport,
          maxSearchOutputTokens: maxSearchOutputTokens,
          onSearchEffort: onSearchEffort,
        );

  @override
  final AiEndpoint endpoint;
  final String? mcpMode;
  final int mcpPadKB;
  Map<String, Object> _observations = {};

  // 每轮开始时取值。接口反馈只改变实际窗口，续跑仍按原配置核对。
  Map<String, int> get windowRecord {
    final configured = AiProfiles.windowFor(limit, taskLimits.window);
    final effective = effectiveWindow;
    return {
      'effectiveWindow': effective,
      if (effective < configured) 'configuredWindow': configured,
    };
  }

  @override
  ModelAdapter adapterFor(AiEndpoint e, {void Function(String)? activity}) =>
      _Adapter(e, saved: _observations, activity: activity);

  @override
  Future<void> remember(AiEndpoint e, ModelAdapter adapter) async {
    _observations = adapter.snapshot;
  }
}

class _FixedSearch implements SearchProvider {
  _FixedSearch(this.sent);
  final List<String> sent;
  @override
  String get host => 'docs.example.org';
  @override
  Future<WebSearchResult> search(
    String query, {
    required void Function(String) onStage,
    required bool Function() active,
  }) async {
    sent.add(query);
    final source = SearchSource(
      '$query（评测固定资料）',
      Uri.parse('https://docs.example.org/notice/${sent.length}'),
    );
    return WebSearchResult(
      '评测固定资料：寒假 2027 年 1 月 16 日开始，2 月 28 日报到，3 月 1 日上课。',
      [source],
    );
  }
}

// 部分型号在 effort 为空时仍会选择首档。none 必须同时约束聊天与修图信封。
class _Adapter extends ModelAdapter {
  _Adapter(super.endpoint, {super.saved, super.activity})
    : omit = endpoint.effort == 'none';
  final bool omit;

  @override
  bool offers(String field) =>
      !(omit && (field == 'thinking' || field == 'reasoning_effort')) &&
      super.offers(field);
}

class _Http extends HttpOverrides {}

String evalSafeText(String text, AiEndpoint endpoint) {
  for (final value in [endpoint.url.trim(), endpoint.key]) {
    if (value.isNotEmpty) text = text.replaceAll(value, '***');
  }
  return text;
}

Object? _safeExport(Object? value, AiEndpoint endpoint) => switch (value) {
  String() => evalSafeText(value, endpoint),
  List() => [for (final item in value) _safeExport(item, endpoint)],
  Map() => value.map((key, item) => MapEntry(key, _safeExport(item, endpoint))),
  _ => value,
};

Future<TokenUsage?> sendEvalProbe(
  AiEndpoint endpoint,
  List<Map<String, String>> messages,
) async {
  final client = HttpOverrides.runWithHttpOverrides(HttpClient.new, _Http());
  Future<(int, TokenUsage?)> post(Map<String, dynamic> options) async {
    final request = await client.postUrl(chatCompletionsUri(endpoint.url));
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    request.headers.set(
      HttpHeaders.authorizationHeader,
      'Bearer ${endpoint.key}',
    );
    request.add(
      utf8.encode(
        jsonEncode({'model': endpoint.model, ...options, 'messages': messages}),
      ),
    );
    final response = await request.close();
    if (response.statusCode != 200) {
      await response.drain<void>();
      return (response.statusCode, null);
    }
    final data = jsonDecode(await response.transform(utf8.decoder).join());
    return (
      response.statusCode,
      data is Map ? TokenUsage.parse(data['usage']) : null,
    );
  }

  try {
    final effort = endpoint.effort == 'none'
        ? <String, dynamic>{}
        : effortFields(endpoint);
    return await probeWithRetry(
      effort,
      post,
    ).timeout(const Duration(seconds: 30));
  } on Exception {
    return null;
  } finally {
    client.close(force: true);
  }
}

// 在交付边界留存原始回复和同一次交付的诊断，不重复执行校验或记忆操作。
class _Capture extends AgentReply {
  _Capture({required super.run, required super.active})
    : super(publish: (_) {});
  String original = '';
  String? responseModel;
  GugaReplyAudit? audit;
  Object? repairFailure;
  int? finalizeStartMs;
  final delivery = Stopwatch(), revision = Stopwatch();

  @override
  Future<String> finalize(
    Completion answer, {
    required String question,
    required int budget,
    GugaReplyAudit? audit,
    required Future<String> Function(String prompt) repair,
  }) async {
    original = answer.text;
    responseModel = answer.responseModel;
    this.audit = audit;
    finalizeStartMs = run.budget.elapsed.inMilliseconds;
    delivery.start();
    try {
      return await super.finalize(
        answer,
        question: question,
        budget: budget,
        audit: audit,
        repair: (prompt) async {
          revision.start();
          try {
            return await repair(prompt);
          } on RepairDenied {
            rethrow;
          } on Object catch (e) {
            repairFailure = e;
            rethrow;
          } finally {
            revision.stop();
          }
        },
      );
    } finally {
      delivery.stop();
    }
  }
}

class _Turn extends ChatTurn {
  _Turn(ChatSession session, Duration? timeout, {required super.directMcp})
    : super(
        target: session,
        budget: timeout == null
            ? AgentBudget()
            : AgentBudget(deadline: timeout),
        isCurrent: () => true,
        publish: (_) {},
        onTimeout: () {},
      );

  _Capture? _capture;
  @override
  _Capture get reply => _capture ??= _Capture(run: run, active: active);
}

// 在密文副本上真正执行撤销。不能消费后续轮次要引用的记忆或推进原库的遗忘边界。
Future<bool> _canUndo(MemoryStore store, List<MemoryChange> saved) async {
  if (saved.isEmpty) return false;
  final copy = MemoryStore(
    root: await store.root!.createTemp('undo-'),
    keyProvider: store.keyProvider,
  );
  await (await store.file()).copy((await copy.file()).path);
  for (final change in saved.reversed) {
    if (!await copy.undoChange(
      itemId: change.item.id,
      expectedRevision: change.item.revision,
      previous: change.previous,
    )) {
      return false;
    }
  }
  return true;
}

/// GUGA_EVAL_ACT=approve 或 decline：给一份固定课表并开放动手工具，模拟用户同意或拒绝。
/// 写入只发生在这道题的内存课表里，逐轮记录提交了什么、改成了什么。
class _Act {
  _Act(this.approve);
  final bool approve;
  final log = <Map<String, dynamic>>[];
  LocalTerm term = _seed();
  final plans = <StudyPlan>[];

  static _Act? fromEnvironment() =>
      switch (Platform.environment['GUGA_EVAL_ACT']) {
        null || '' => null,
        'approve' => _Act(true),
        'decline' => _Act(false),
        _ => throw const FormatException('GUGA_EVAL_ACT 仅支持 approve 或 decline'),
      };

  /// 今天在第 13 周。三门考试在两到三周后。
  static LocalTerm _seed() {
    final today = schoolToday();
    DateTime day(int n) => DateTime(today.year, today.month, today.day + n);
    final t = Workbook.initial().active
      ..start = day(-today.weekday + 1 - 12 * 7)
      ..weeks = 18;
    for (final (name, weekday, from, room) in const [
      ('线性代数', 1, 1, '一教101'),
      ('线性代数', 3, 3, '一教101'),
      ('大学物理', 2, 5, '理学楼110'),
      ('大学物理', 4, 1, '理学楼110'),
      ('数据结构', 2, 1, '二教305'),
      ('数据结构', 5, 3, '二教305'),
      ('大学英语', 3, 5, '三教201'),
    ]) {
      t.saveManual((
        name: name,
        weekday: weekday,
        startSection: from,
        endSection: from + 1,
        weeks: [for (var i = 1; i <= 18; i++) i],
        teacher: null,
        location: room,
        note: null,
      ));
    }
    for (final (name, n, start, end) in const [
      ('线性代数', 15, '09:00', '11:00'),
      ('大学物理', 17, '14:00', '16:00'),
      ('数据结构', 20, '09:00', '11:00'),
    ]) {
      t.saveExam(
        LocalExam(
          id: localId(),
          name: name,
          date: calendarDate(day(n)),
          start: start,
          end: end,
        ),
      );
    }
    return t;
  }

  late final actions = AgentActions(
    read: () => term,
    plans: () => plans,
    confirmChanges: (items) async {
      final old = term;
      log.add({
        'kind': 'change',
        'approved': approve,
        'items': [
          for (final (title, detail, tag) in items.map(
            (c) => describeChange(c, old),
          ))
            '${tag ?? '新增'} $title $detail',
        ],
      });
      if (approve) {
        final next = LocalTerm.read(old.toJson());
        for (final item in items) {
          item.applyTo(next);
        }
        term = next;
      }
      return (
        reply: approve ? ActionReply.applied : ActionReply.declined,
        applied: approve ? items : const <AiChange>[],
        term: term,
      );
    },
    confirmPlan: (plan) async {
      log.add({
        'kind': 'plan',
        'approved': approve,
        'items': [
          for (final t in plan.tasks)
            '${t.date} ${t.start}–${t.end} ${t.subject} ${t.title}',
        ],
      });
      if (approve) {
        plans
          ..removeWhere((p) => p.id == plan.id)
          ..add(plan);
      }
      return (
        reply: approve ? ActionReply.applied : ActionReply.declined,
        plan: approve ? plan : null,
      );
    },
  );
}

// GUGA_EVAL_LIBRARY 指向一个目录，其中的文件作为用户资料库，已授权当前接口。
Future<LibraryStore?> _library(
  Directory root,
  List<int> key,
  String term,
  String url,
) async {
  final source = Platform.environment['GUGA_EVAL_LIBRARY'];
  if (source == null) return null;
  final store = LibraryStore(
    root: Directory('${root.path}/library'),
    keyProvider: () async => key,
  );
  final files = [
    await for (final f in Directory(source).list())
      if (f is File) f,
  ]..sort((a, b) => a.path.compareTo(b.path));
  for (final file in files) {
    final name = file.uri.pathSegments.last;
    await store.add(
      name,
      SelectedDocument.parse(
        name.split('.').last.toLowerCase(),
        await file.readAsBytes(),
      ),
      workspaceId: term,
    );
  }
  await store.setAllowed(normalizeApiOrigin(url)!, true);
  return store;
}

Future<EvalAnswer> askEvalCase(
  EvalProfiles profiles,
  EvalCase task,
  File file,
  Duration? timeout,
  GugaFrameCheck render,
  List<Data> turns,
) async {
  final mode = profiles.mcpMode;
  if (mode != null && mode != 'direct' && mode != 'discover') {
    throw const FormatException('GUGA_EVAL_MCP 仅支持 direct 或 discover');
  }
  final act = _Act.fromEnvironment();
  final term = act?.term ?? LocalTerm.create('空白学期');
  final endpoint = profiles.endpoint;
  final root = await file.parent.createTemp('.eval-memory-');
  final random = Random.secure();
  final key = List.generate(32, (_) => random.nextInt(256));
  final store = MemoryStore(root: root, keyProvider: () async => key);
  final service = MemoryService(store: store);
  // 每道题独立存档。换会话保留同一工作区和接口，题目结束时随临时目录清除。
  final referenceChats =
      Platform.environment['GUGA_EVAL_REFERENCE_CHATS'] == '1';
  final archive = referenceChats
      ? ChatStorage(
          root: Directory('${root.path}/chats'),
          keyProvider: () async => key,
        )
      : null;
  final consents = ProviderConsentStore();
  if (task.memory || referenceChats) {
    consents.record(endpoint.url, ProviderConsentDecision.allowAlways);
  }
  // GUGA_EVAL_USER_SKILLS 指向含 user_skills.json 的目录，用于评测自定义技能。
  final skillRoot = Platform.environment['GUGA_EVAL_USER_SKILLS'];
  final skills = skillRoot == null
      ? const <UserSkill>[]
      : await UserSkillStore(root: Directory(skillRoot)).list();
  final library = await _library(root, key, term.id, endpoint.url);
  late ChatSession session;
  late GugaUiStateRegistry figures;
  late EvalAnswer answer;
  var number = 0;
  int? usage;
  try {
    for (final (i, q) in task.questions.indexed) {
      if (i == 0 || task.starts.contains(i + 1)) {
        session = ChatSession(term.id);
        figures = GugaUiStateRegistry();
        usage = null;
        number++;
      }
      final target = i == task.questions.length - 1
          ? file
          : File('${file.path}.prior-${i + 1}.md');
      final mcp = mode == null
          ? null
          : EvalMcp(Uri.parse(endpoint.url), padKB: profiles.mcpPadKB);
      final turn = HttpOverrides.runWithHttpOverrides(
        () => _Turn(session, timeout, directMcp: mode == 'direct'),
        _Http(),
      );
      final policy = MemoryPolicy(
        providerUrl: endpoint.url,
        activeWorkspaceId: term.id,
        activeSessionId: session.id,
        autoMemory: task.memory,
        memoryEnabled: task.memory || referenceChats,
        referenceChats: referenceChats,
        consents: consents,
        credentials: profiles.reservedTokens,
      );
      final row = <String, dynamic>{
        'turn': i + 1,
        'session': number,
        'status': 'request_failed',
        'effort': endpoint.effort,
        'configuredModel': endpoint.model,
        ...profiles.windowRecord,
        'startedAt': DateTime.now().toUtc().toIso8601String(),
      };
      turns.add(row);
      // 只记录工具名、请求序号与结果类别。等待确认、拒绝和中止不视为成功。
      final outcomes = <String, Data>{};
      final events = turn.run.events.listen((event) {
        switch (event) {
          case ag.ToolCallStartEvent(:final toolCallId, :final toolCallName):
            outcomes[toolCallId] = {
              'name': toolCallName,
              'request': turn.run.budget.counts['modelRequests'],
              'result': 'unconfirmed',
            };
          case ag.CustomEvent(
            name: 'guga.tool_error',
            value: {'toolCallId': final String id},
          ):
            outcomes[id]?['result'] = 'failed';
          case ag.ToolCallResultEvent(:final toolCallId):
            outcomes[toolCallId]?['result'] = 'success';
          default:
            break;
        }
      });
      profiles.webSent.clear();
      act?.log.clear();
      var finished = false;
      ChatDispatch? dispatch;
      try {
        final input = TurnInput.prepare(
          session: session,
          input: q,
          profiles: profiles,
          files: const [],
          disabled: const {},
          notice: (_) {},
          userSkills: skills,
        );
        if (input == null) throw const FormatException('无法准备本轮问题');
        dispatch = ChatDispatch(
          turn: turn,
          input: input,
          settings: profiles,
          endpoint: endpoint,
          term: act?.term ?? term,
          policy: policy,
          service: service,
          archive: archive,
          library: library,
          figures: figures,
          cards: () => null,
          openMcpWire: mcp == null ? null : () => mcp,
          // GUGA_EVAL_COMPANION=1 时按立绘小咕嘎的说话方式回答。
          companion: Platform.environment['GUGA_EVAL_COMPANION'] == '1',
        );
        turn.reply.renderCheck = render;
        await dispatch.execute(
          allowTavily: false,
          actions: act?.actions,
          approveMcp: mcp == null ? null : (_) async => true,
          autoCompact:
              task.expectCompact &&
              session.shouldCompact(profiles.effectiveWindow, usage: usage),
          informRecipient: () async => EvalProfiles.webStub,
          // 默认拒绝单次授权；GUGA_EVAL_APPROVE_CONTEXT=1 时模拟用户同意，用于评测按需回查。
          approveContext: (_) async =>
              Platform.environment['GUGA_EVAL_APPROVE_CONTEXT'] == '1',
          onSent: () {},
          notice: (_) {},
          currentPolicy: () => policy,
        );
        usage = dispatch.answer?.usage;
        final message = dispatch.message!;
        final changes = dispatch.answer!.saved;
        final body = evalSafeText(message['content'] as String, endpoint);
        final capture = turn.reply;
        answer = (
          original: evalSafeText(capture.original, endpoint),
          body: body,
          audit: capture.audit,
        );
        row.addAll({
          'answer': body,
          'face': turn.reply.face?.label,
          if (body != answer.original) 'original': answer.original,
          'memoryCount': (message['memories'] as List?)?.length ?? 0,
          'remembered': [for (final change in changes) change.item.text],
          if (library != null) 'libraryRefs': message['libraryRefs'],
        });
        finished = turn.finish(success: capture.repairFailure == null);
        if (!finished) {
          throw const AiEndpointException('本轮请求已失效');
        }
        if (archive != null) await archive.save(session);
        await target.writeAsString(answer.original);
        var delivered = target;
        if (body != answer.original) {
          delivered = File('${target.path}.final.md');
          await delivered.writeAsString(body);
        }
        row['answerFile'] = delivered.uri.pathSegments.last;
        row['undoAvailable'] = await _canUndo(store, changes);
        if (capture.repairFailure case final error?) throw error;
        row['status'] = 'completed';
      } finally {
        if (!finished) turn.finish(success: false);
        await events.cancel();
        final m = turn.run.metrics;
        final budget = turn.run.budget;
        final capture = turn.reply;
        final diagnostics = turn.run.diagnostics;
        final snapshot = diagnostics?.snapshot;
        final usage = budget.usageCounts;
        row.addAll({
          if (dispatch != null) 'compressed': dispatch.compressed,
          'inputTokens': budget.snapshot['input'],
          'responseModel': capture.responseModel,
          'toolOutcomes': outcomes.values.toList(),
          'reasoningHistory': turn.run.adapter?.reasoningHistory.name,
          for (final key in const [
            'cachePolicy',
            'prefixChange',
            'sharedHistoryRows',
            'replayedToolCalls',
            'compactedRows',
            'selectedHistory',
            'replans',
          ])
            if (snapshot?[key] != null) key: snapshot![key],
          if (EvalProfiles.webStub) ...{
            'webSent': [...profiles.webSent],
            'toolNames': [...turn.run.state.toolNames],
          },
          if (act != null) ...{
            'acts': [...act.log],
            'tasks': [
              for (final t in turn.run.state.tasks)
                '${t.status.name} ${t.title}',
            ],
            'steps': [
              for (final s in turn.run.state.processSteps)
                if (!s.thought)
                  '${s.verb} ${s.status.name} ${s.count}${s.reason}'.trim(),
            ],
          },
          'skillsVariant': evalSkillsVariant,
          if (mcp != null) ...{
            'mcpMode': mode,
            'mcpEnabled': diagnostics?.mcpEnabled,
            'mcpSchemaBytes': diagnostics?.mcpSchemaBytes,
            'mcpDiscoverCalls': budget.attempts('discover_tools'),
            'mcpDiscovered': diagnostics?.mcpDiscovered
                .map(EvalMcp.name)
                .toList(),
            'mcpCalled': mcp.called,
          },
          'handbookBytes': diagnostics?.handbookBytes,
          'systemBytes': diagnostics?.systemBytes,
          'skillOffered': diagnostics?.skillOffered,
          'skillLoadedIds': diagnostics?.skillLoadedIds,
          'skillLoadBatches': diagnostics == null
              ? null
              : diagnostics.skillLoadedIds.isEmpty
              ? 0
              : 1,
          'skillLoadedBytes': diagnostics?.skillLoadedBytes,
          'skillFallbackReason': diagnostics?.skillFallbackReason,
          if (budget.observeUsage) ...{
            ...usage,
            'requestUsage': budget.requestUsage,
            ...evalCacheRates(usage),
          } else
            'reportedInputTokens': m['inputTokens'],
          'firstTextMs': m['firstTextMs'],
          'elapsedMs': m['elapsedMs'],
          'modelRequests': m['modelRequests'],
          // 用同一轮预算的起点记录写包、首次内容和交付开始时刻。
          // 交付总耗时包含修复等待，inspectionUs 只统计本地检查，含布局。
          'historyUs': diagnostics?.historyUs,
          'firstDispatchMs': diagnostics?.firstDispatchMs,
          'firstContentMs': turn.run.adapter?.firstContentMs,
          'finalizeStartMs': capture.finalizeStartMs,
          'finalizeUs': capture.delivery.elapsedMicroseconds,
          'repairUs': capture.revision.elapsedMicroseconds,
          'repairRequests': m['repairRequests'],
          'inspectionUs': m['inspectionUs'],
          'layoutUs': m['layoutUs'],
          'layoutFrames': m['layoutFrames'],
          'firstFailureStage': capture.audit?.before
              .where((r) => r.failed)
              .firstOrNull
              ?.stage,
          'parameters': {
            for (final e in m.entries)
              if (e.key.startsWith('effort_') ||
                  e.key.endsWith('Fallbacks') ||
                  e.key == 'withThinking' ||
                  e.key == 'withoutEffort')
                e.key: e.value,
          },
        });
        if (row['status'] != 'completed' || i == task.questions.length - 1) {
          row['taskPassed'] = task.passed(turns);
        }
        row.updateAll((_, value) => _safeExport(value, endpoint));
      }
    }
    return answer;
  } finally {
    await root.delete(recursive: true);
  }
}
