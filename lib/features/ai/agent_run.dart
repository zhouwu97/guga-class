import 'dart:async';
import 'dart:convert';

import 'package:ag_ui/ag_ui.dart' as ag;
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:uuid/uuid.dart';

import 'figure_data.dart';
import 'agent_budget.dart';
import 'limit_stop.dart';
import 'session.dart' show Data;
import '../workspaces/workspace.dart' show LocalTerm;
import '../../ai_endpoint.dart';
import '../../error_log.dart';
import 'model_adapter.dart';
import 'generative_ui/lang/reply_blocks.dart';
import 'decision_diagnostics.dart';
import 'plain_reply.dart';
import 'process_step.dart';
import 'study/course.dart' show StudyPhase, studyPreview;

/// 由 AG-UI 事件归并的界面快照。只显示服务商公开返回的说明与本机执行记录。
class AgentRunView {
  static const editingFigure = '正在修改图解';
  static const checkingFigure = '正在核对图解';
  bool get figurePending => stage == editingFigure || stage == checkingFigure;

  const AgentRunView({
    this.body = '',
    this.stage = '正在准备',
    this.tools = const [],
    this.toolSteps = const [],
    this.processSteps = const [],
    this.studyPhase = StudyPhase.drafting,
    this.thinkingMs = 0,
    this.seconds = 0,
    this.figures = 0,
    this.sources = const [],
    this.reasoning = '',
    this.thinking = false,
    this.activities = const [],
    this.metrics = const {},
    this.awaitingApproval = false,
    this.tasks = const [],
  });

  final String body, stage;
  final List<TaskStep> tasks;
  final Map<String, int> metrics;
  final bool awaitingApproval;
  final List<String> tools;
  final List<Map<String, dynamic>> toolSteps;
  final List<ProcessStep> processSteps;
  final StudyPhase? studyPhase;
  final int thinkingMs;
  final int seconds, figures;
  final List<Map<String, dynamic>> sources;
  final String reasoning;
  final bool thinking;
  final List<String> activities;
}

class AgentRunState {
  String _stage = '正在准备';
  final _body = StringBuffer();
  final _tools = <String>[];
  // 位置和公开检索词只用于本地消息，不写入工具事件或计量日志。
  final _toolSteps = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> get toolSteps => List.unmodifiable(_toolSteps);
  final _toolNames = <String>[];
  final _process = <ProcessStep>[];
  List<TaskStep> _tasks = const [];
  // 旧清单在上段卡片里显示。新一段只直播新清单，未更新时沿用旧清单归档。
  List<TaskStep> inheritedTasks = const [];
  List<TaskStep> get tasks => _tasks.isEmpty ? inheritedTasks : _tasks;
  List<ProcessStep> get processSteps => List.unmodifiable(_process);

  // 补发仍在出题。核对结束到题卡交付之间，不再显示等待提示。
  StudyPhase? _studyPhase = StudyPhase.drafting;
  StudyPhase? get studyPhase => ended ? null : _studyPhase;

  final _thinkingTime = Stopwatch();
  int? _toolIndex, _thoughtIndex;

  void _updateTool(ProcessStep Function(ProcessStep) update) {
    if (_toolIndex case final i?) _process[i] = update(_process[i]);
  }

  /// 和正文引用位置、AG-UI 事件及计量分离。未完成轮次不能回放成仍在执行。
  Map<String, dynamic> processRecord({bool interrupted = false}) {
    final rows = <Map<String, dynamic>>[];
    for (final step in _process) {
      // 失败快照不持久化思考原文，也不留下失效的原文索引。
      if (interrupted && step.thought) continue;
      final pending =
          step.status == StepStatus.running ||
          step.status == StepStatus.waiting;
      rows.add(
        interrupted && pending && step.name == 'ask_user'
            ? step.withResult(status: StepStatus.skipped).toJson()
            : interrupted && pending
            ? step.withResult(status: StepStatus.failed, reason: '已中断').toJson()
            : step.toJson(),
      );
    }
    return {
      if (rows.isNotEmpty) 'processSteps': rows,
      if (tasks.isNotEmpty) 'taskSteps': [for (final t in tasks) t.toJson()],
      if (!interrupted && _thoughtIndex != null)
        'thinkingMs': _thinkingTime.elapsedMilliseconds,
    };
  }

  final _activities = <String>[];
  final _reasoning = StringBuffer();
  String? _openReasoning;
  final _sources = <Map<String, dynamic>>[];
  int _figures = 0;
  String _preview = '';
  bool _ended = false;
  String? _openText;
  String? _pendingTool;
  final _approvals = <String>{};
  bool get awaitingApproval => _approvals.isNotEmpty;

  bool get ended => _ended;
  String get stage => _stage;
  String get body => _preview.isEmpty ? _body.toString() : '$_body$_preview';
  int get figures => _figures;
  List<String> get tools => List.unmodifiable(_tools);
  List<String> get toolNames => List.unmodifiable(_toolNames);
  List<String> get activities => List.unmodifiable(_activities);
  String get reasoning => _reasoning.toString();
  bool get thinking => _openReasoning != null;
  List<Map<String, dynamic>> get sources => List.unmodifiable(_sources);

  void apply(ag.BaseEvent event) {
    if (_ended) return;
    switch (event) {
      case ag.StepStartedEvent(:final stepName):
        _stage = stepName;
      case ag.ReasoningMessageStartEvent(:final messageId):
        _openReasoning = messageId;
        if (_reasoning.isNotEmpty) _reasoning.write('\n\n');
        _thinkingTime.start();
        _thoughtIndex = _process.length;
        _process.add(
          ProcessStep(
            'thinking',
            '思考',
            status: StepStatus.running,
            start: _reasoning.length,
          ),
        );
      case ag.ReasoningMessageContentEvent(:final messageId, :final delta)
          when messageId == _openReasoning:
        _reasoning.write(delta);
      case ag.ReasoningMessageEndEvent(:final messageId)
          when messageId == _openReasoning:
        _openReasoning = null;
        _thinkingTime.stop();
        final i = _thoughtIndex!;
        _process[i] = _process[i].withResult(
          status: StepStatus.done,
          end: _reasoning.length,
        );
      case ag.TextMessageStartEvent(:final messageId):
        _openText = messageId;
      case ag.TextMessageContentEvent(:final messageId, :final delta)
          when messageId == _openText:
        _body.write(delta);
      case ag.TextMessageEndEvent(:final messageId) when messageId == _openText:
        _openText = null;
      case ag.ToolCallStartEvent(:final toolCallId, :final toolCallName):
        _pendingTool = toolCallId;
        _toolNames.add(toolCallName);
      case ag.ToolCallResultEvent(:final toolCallId, :final content)
          when toolCallId == _pendingTool:
        if (content.isNotEmpty) {
          _tools.add(content);
          _activities.add(content);
        }
        _pendingTool = null;
      case ag.CustomEvent(name: 'guga.activity', value: final String label):
        _activities.add(label);
        if (ProcessStep.figure(label) case final step?) _process.add(step);
      case ag.CustomEvent(
        name: 'guga.approval_required',
        value: final String operation,
      ):
        _approvals.add(operation);
        _updateTool((step) => step.withResult(status: StepStatus.waiting));
      case ag.CustomEvent(
        name: 'guga.approval_resolved',
        value: final Map result,
      ):
        _approvals.remove(result['operation']);
        _updateTool(
          (step) => result['approved'] == true
              ? step.withResult(status: StepStatus.running)
              : step.withResult(status: StepStatus.failed, reason: '未授权'),
        );
      case ag.CustomEvent(name: 'guga.tasks', value: final List<TaskStep> list):
        _tasks = List.unmodifiable(list);
      case ag.CustomEvent(name: 'guga.reset'):
        _openText = null;
        _body.clear();
        _preview = '';
        _figures = 0;
      case ag.CustomEvent(
        name: 'guga.figure_preview',
        value: final String preview,
      ):
        _preview = preview;
      case ag.CustomEvent(name: 'guga.figure', value: final String block):
        _figures++;
        _body.write(block);
      case ag.CustomEvent(
        name: 'guga.source',
        value: final Map<String, dynamic> source,
      ):
        final index = _sources.indexWhere((s) => s['url'] == source['url']);
        if (index >= 0 && source['url'] != null) {
          _sources[index] = Map.unmodifiable({..._sources[index], ...source});
        } else if (_sources.length < 16 && index < 0) {
          _sources.add(Map.unmodifiable(source));
        }
      case ag.RunFinishedEvent() || ag.RunErrorEvent():
        _approvals.clear();
        _ended = true;
      default:
        break;
    }
  }

  AgentRunView snapshot(int seconds, [Map<String, int> metrics = const {}]) =>
      AgentRunView(
        metrics: metrics,
        awaitingApproval: awaitingApproval,
        tasks: _tasks,
        body: body,
        stage: _stage,
        tools: tools,
        toolSteps: toolSteps,
        processSteps: processSteps,
        studyPhase: studyPhase,
        thinkingMs: _thinkingTime.elapsedMilliseconds,
        figures: _figures,
        seconds: seconds,
        sources: sources,
        reasoning: reasoning,
        thinking: _openReasoning != null,
        activities: activities,
      );
}

/// 使用 AG-UI 的事件类型组织本机运行。既有模型适配器仍负责供应商协议，
/// 手机不上报事件、不新增中转服务器。每轮单独创建并结束。
class AgentRun {
  AgentRun(
    this.threadId, {
    AgentBudget? budget,
    this.directMcp = false,
    this.visualization = true,
  }) : budget = budget ?? AgentBudget();
  final bool directMcp;

  /// 在发送时确定，流式输出、中止和最终归档使用同一种格式。
  final bool visualization;
  final AgentBudget budget;

  /// 本轮可在图解里按名引用的真实数据。
  final figures = FigureData();
  // 区分主任务截止、单次接口错误与交付后的辅助请求。
  bool mainPending = false, blockedByLimit = false;
  // 停止时只能取已排除分歧的副本。临时请求、验算结果和重出指令不进事件流。
  ({String text, List<bool> checks})? studySnapshot;
  bool studyTailRemoved = false;

  void studyStep({bool? completed}) {
    if (!aiBuiltinEnabled || state.ended) return;
    state._studyPhase = completed == null ? StudyPhase.checking : null;
    if (completed == null) {
      state._process.add(
        const ProcessStep('study_check', '核对练习', status: StepStatus.running),
      );
    } else {
      final index = state._process.lastIndexWhere(
        (s) => s.name == 'study_check',
      );
      if (index >= 0) {
        state._process[index] = state._process[index].withResult(
          status: completed ? StepStatus.done : StepStatus.skipped,
        );
      }
    }
  }

  // 原回答的推理也可能复述已被撤下的题，不能再从过程面板或存档读回。
  void discardStudyReasoning() {
    state._reasoning.clear();
    state._thoughtIndex = null;
    state._process.removeWhere((step) => step.thought);
  }

  // 工具位置按流式空围栏计数。交付时依次换回实际长度，包括整组撤下后的提示。
  void alignStudySteps(int start, int length) {
    for (final (i, step) in state._toolSteps.indexed) {
      final at = step['at'] as int;
      if (at >= start + studyPreview.length) {
        state._toolSteps[i] = {
          ...step,
          'at': at + length - studyPreview.length,
        };
      }
    }
  }

  String? limitReason;
  bool recheckedLocal = false;
  Data? previousLimit;
  LocalTerm Function()? currentTerm;

  // 同一课表的编辑取最新版本。切到另一张课表后只读本轮开始时的对象。
  static LocalTerm Function() termReader(
    LocalTerm initial,
    LocalTerm Function() active,
  ) => () {
    final current = active();
    return current.id == initial.id ? current : initial;
  };

  final _queries = <String, Data>{};
  void rememberQuery(String name, Data args, bool allExams) {
    final normalized = Data.from(args)..removeWhere((_, v) => v == null);
    if (name == LimitStop.plans && normalized['plan_id'] == null) {
      normalized.remove('offset');
    }
    final query = LimitStop.query(name, normalized, allExams);
    if (query == null || _queries.length >= AgentBudget.maxTools) return;
    _queries[jsonEncode([name, query['args']])] = query;
  }

  bool get timeStop => mainPending && budget.deadlineHit;
  Data? limitStop(LocalTerm term) {
    final reason = timeStop ? 'time' : limitReason;
    if (!aiBuiltinEnabled || reason == null) return null;
    return {
      'reason': reason,
      'schedule': LimitStop.fingerprint(term),
      'queries': _queries.values.toList(),
    };
  }

  bool usedUserSkill = false;
  bool usedImportedSkill = false;
  ModelAdapter? adapter;
  ModelAdapter modelFor(AiEndpoint endpoint) {
    if (adapter?.id != ModelAdapter.identity(endpoint)) {
      adapter = ModelAdapter(endpoint, activity: activity);
    }
    return adapter!;
  }

  final String threadId;
  final runId = const Uuid().v4();
  final state = AgentRunState();
  final diagnostics = kDebugMode ? DecisionDiagnostics() : null;
  final _events = StreamController<ag.BaseEvent>.broadcast(sync: true);
  final _elapsed = Stopwatch();
  int _sequence = 0;
  String? _textId, _step, _toolId;
  String? _reasoningId;
  String _publicThought = '';
  int? _firstTextMs, _firstFigureMs;
  int repaired = 0, degraded = 0, failedDelivery = 0;
  int inspectionMicros = 0, layoutMicros = 0, layoutFrames = 0;
  Future<void> Function({required bool unsafe})? checkpoint;
  Future<void> Function()? suspendCheckpoint;
  Future<void> beforeDispatch({bool unsafe = false}) async {
    await checkpoint?.call(unsafe: unsafe);
    budget.check();
  }

  bool _started = false;
  Stream<ag.BaseEvent> get events => _events.stream;
  bool get pendingWeb =>
      _toolId != null &&
      const {'web_search', 'fetch_url'}.contains(state._toolNames.lastOrNull);
  AgentRunView get view => state.snapshot(_elapsed.elapsed.inSeconds, metrics);

  void _emit(ag.BaseEvent event) {
    if (state.ended) return;
    state.apply(event);
    _events.add(event);
  }

  void start() {
    if (_started) return;
    _started = true;
    _elapsed.start();
    _emit(ag.RunStartedEvent(threadId: threadId, runId: runId));
    stage('正在准备');
  }

  void stage(String name) {
    if (state.ended || name == _step) return;
    if (_step case final String old) _emit(ag.StepFinishedEvent(stepName: old));
    _step = name;
    _emit(ag.StepStartedEvent(stepName: name));
  }

  void _endText() {
    if (_textId case final String id) {
      _emit(ag.TextMessageEndEvent(messageId: id));
    }
    _textId = null;
  }

  /// 传入当前模型轮次已清理的累计推理说明。只有实际返回非空内容才开段。
  void reason(String value) {
    if (!visualization) {
      value = plainReply(value, streaming: true, allowCards: false);
    }
    if (state.ended || value.isEmpty || !value.startsWith(_publicThought)) {
      return;
    }
    final delta = value.substring(_publicThought.length);
    if (delta.isEmpty) return;
    if (_reasoningId == null) {
      _endText();
      _reasoningId = '$runId-q${_sequence++}';
      _emit(ag.ReasoningStartEvent(messageId: _reasoningId!));
      _emit(ag.ReasoningMessageStartEvent(messageId: _reasoningId!));
    }
    _publicThought = value;
    _emit(
      ag.ReasoningMessageContentEvent(messageId: _reasoningId!, delta: delta),
    );
  }

  void endReasoning() {
    if (_reasoningId case final String id) {
      _emit(ag.ReasoningMessageEndEvent(messageId: id));
      _emit(ag.ReasoningEndEvent(messageId: id));
      _reasoningId = null;
      _publicThought = '';
    }
  }

  void activity(String label) {
    _emit(ag.CustomEvent(name: 'guga.activity', value: label));
  }

  void showTasks(List<TaskStep> tasks) {
    _emit(ag.CustomEvent(name: 'guga.tasks', value: tasks));
  }

  bool _approvalRequested = false;
  bool get approvalRequested => _approvalRequested;

  void requestApproval(String operation) {
    _approvalRequested = true;
    _emit(ag.CustomEvent(name: 'guga.approval_required', value: operation));
  }

  void resolveApproval(String operation, bool approved) {
    _emit(
      ag.CustomEvent(
        name: 'guga.approval_resolved',
        value: {
          'operation': operation,
          'approved': approved,
          if (_toolId != null) 'toolCallId': _toolId,
        },
      ),
    );
  }

  /// 工具退回时的完整原因。只有改课表和存计划的会进错误日志，
  /// 其他工具的原文可能带有对话或网页内容，只记归类后的原因。
  String _rejection = '';

  void _logStep(ProcessStep step, String detail) {
    // 用户没有同意或自己停下的不是错误。
    if (const {'未授权', '已取消'}.contains(step.reason)) return;
    ErrorLog.instance.add(
      ErrorKind.ai,
      step.reason,
      title: '${step.verb}没成功',
      detail: [step.name, if (step.writes) detail].join('\n').trim(),
    );
  }

  void toolError(String reason) {
    if (_toolId == null || state.ended) return;
    state._updateTool(
      (step) => step.withResult(
        status: StepStatus.failed,
        reason: step.reason.isNotEmpty
            ? step.reason
            : switch (reason) {
                'duplicate' => '重复操作',
                'timeout' => '等待超时',
                'invalid_output' => '结果无效',
                'cancelled' => '已取消',
                'rejected' => '未完成',
                _ => '调用失败',
              },
      ),
    );
    _emit(
      ag.CustomEvent(
        name: 'guga.tool_error',
        value: {'toolCallId': _toolId, 'reason': reason},
      ),
    );
    if (state._toolIndex case final i? when reason != 'cancelled') {
      _logStep(state._process[i], _rejection);
    }
    _rejection = '';
  }

  void artifact(String type) {
    _emit(
      ag.CustomEvent(
        name: 'guga.artifact_created',
        value: {'type': type, 'runId': runId},
      ),
    );
  }

  void _text(String delta) {
    if (delta.isEmpty) return;
    _firstTextMs ??= _elapsed.elapsedMilliseconds;
    if (_textId == null) {
      _textId = '$runId-m${_sequence++}';
      _emit(ag.TextMessageStartEvent(messageId: _textId!));
    }
    _emit(ag.TextMessageContentEvent(messageId: _textId!, delta: delta));
  }

  /// 调用方提供清理协议标记后的累计正文，包含可能还在流式拼接的图解。
  /// 图解有独立的事件，Markdown 不会提前收到未闭合的组件片段。
  void present(String next) {
    if (state.ended) return;
    final current = state.body;
    if (current == next) return;
    // 未闭合的图解单独保存预览。闭合时从块头发出一次完整事件，
    // 无需重置前面的图或把已显示过的源码再拼进正文。
    var offset = state._body.length;
    if (!next.startsWith(state._body.toString())) {
      _endText();
      _emit(const ag.CustomEvent(name: 'guga.reset', value: null));
      offset = 0;
    } else if (state._preview.isNotEmpty) {
      _emit(const ag.CustomEvent(name: 'guga.figure_preview', value: ''));
    }
    if (visualization && (next.contains('```') || next.contains('~~~'))) {
      for (final block in replyBlocks(next, streaming: true)) {
        if (block.end <= offset || block.raw || block.language != 'guga') {
          continue;
        }
        if (block.start < offset) {
          // 分片可能在围栏名中间，前缀此前按普通文本呈现。
          _endText();
          _emit(const ag.CustomEvent(name: 'guga.reset', value: null));
          present(next);
          return;
        }
        _text(next.substring(offset, block.start));
        _endText();
        final wire = next.substring(block.start, block.end);
        if (block.incomplete) {
          _emit(ag.CustomEvent(name: 'guga.figure_preview', value: wire));
          return;
        }
        _firstFigureMs ??= _elapsed.elapsedMilliseconds;
        final id = '$runId-f${_sequence++}';
        _emit(ag.CustomEvent(name: 'guga.figure_start', value: id));
        _emit(ag.CustomEvent(name: 'guga.figure', value: wire));
        _emit(ag.CustomEvent(name: 'guga.figure_end', value: id));
        artifact('guga');
        offset = block.end;
      }
    }
    // 保留可能成为图解的行首，避免下一片到达后回卷已完成图块。
    final head = next.lastIndexOf('\n') + 1;
    if (visualization && head >= offset && head < next.length) {
      final tail = next.substring(head);
      if (RegExp(
        r'^ {0,3}(?:`{1,2}|~{1,2}|(?:`{3,}|~{3,})(?:g(?:u(?:g(?:a)?)?)?)?)\s*$',
        caseSensitive: false,
      ).hasMatch(tail)) {
        _text(next.substring(offset, head));
        _emit(ag.CustomEvent(name: 'guga.figure_preview', value: tail));
        return;
      }
    }
    _text(next.substring(offset));
  }

  // 只缓存本轮已签发候选的显示文字，句柄不写入消息、事件或诊断。
  final _contextTitles = <String, String>{};

  /// 参数仅用于本地摘要。AG-UI 事件仍然只接收工具名及可读结论。
  void beginTool(
    String name, {
    Map<String, dynamic> args = const {},
    String? label,
    String? lookup,
  }) {
    if (state.ended) return;
    endReasoning();
    _endText();
    finishTool();
    _toolId = '$runId-t${_sequence++}';
    if (name == 'plan_steps') {
      // 清单本身就显示在过程里，不再占一行。
      _emit(ag.ToolCallStartEvent(toolCallId: _toolId!, toolCallName: name));
      return;
    }
    state._toolIndex = state._process.length;
    var row = ProcessStep.tool(
      name,
      args,
      label: name == 'read_context' ? _contextTitles[args['id']] : label,
      lookup: lookup,
      sources: state.sources,
    );
    if (name == 'search_sources' && row.summary.isEmpty) {
      // 核对来源调用没有参数，复用本轮已获准且拿到来源的检索词。
      final queries = {
        for (final s in state._process)
          if (s.name == 'web_search' && s.refs.isNotEmpty) s.summary,
      };
      row = row.withResult(summary: queries.join('、'));
    }
    state._process.add(row);
    _emit(ag.ToolCallStartEvent(toolCallId: _toolId!, toolCallName: name));
  }

  void toolResult(Object? data, {String? label}) {
    if (state.ended) return;
    state._updateTool((step) {
      if (data is Map &&
          (data['requires_confirmation'] == true ||
              data['pending_delivery'] == true)) {
        return step.withResult(status: StepStatus.waiting);
      }
      if (data is Map && (data.containsKey('error') || data['ok'] == false)) {
        final error = data['error'];
        if (error is! String || step.reason.isNotEmpty) return step;
        _rejection = error;
        final reason = switch (error) {
          // 后面几句是写给模型的，用户只看第一句。
          _ when step.writes => error.split('。').first,
          _ when error.contains('资料不可用') || error.contains('失效') => '资料不可用',
          _ when error.contains('超时') => '网络超时',
          _ when error.contains('来源') => '无可用来源',
          _ when error.contains('拒绝') || error.contains('授权') => '未授权',
          _ when error.contains('参数') || error.contains('格式') => '参数无效',
          _ when error.contains('重复') => '重复操作',
          _ => '未完成',
        };
        return step.withResult(status: StepStatus.failed, reason: reason);
      }
      if (step.name == 'search_context') {
        _contextTitles.addAll(ProcessStep.contextTitles(data));
      }
      return step.completed(data, label: label);
    });
  }

  void blockedTool(String name, {String error = '', bool exhausted = false}) {
    if (!state.ended) {
      var step = ProcessStep.blocked(name);
      if (exhausted) {
        step = step.withResult(status: StepStatus.skipped, reason: '次数已用完');
      }
      state._process.add(step);
      _logStep(step, error);
      if (exhausted) activity(step.reason);
    }
  }

  void settleMemorySteps(bool saved) {
    for (final (i, step) in state._process.indexed) {
      if (step.waitingMemory) {
        state._process[i] = step.withResult(
          status: saved ? StepStatus.done : StepStatus.failed,
          reason: saved ? '' : '更新失败',
        );
      }
    }
  }

  void cancelMemorySteps() {
    for (final (i, step) in state._process.indexed) {
      if (step.waitingMemory) state._process[i] = step.cancelled;
    }
  }

  Map<String, dynamic>? _webStep;
  void webStep(Iterable<int> refs, {String? query}) {
    if (_toolId != null) {
      state._updateTool(
        (step) => step.withResult(summary: query, refs: refs.toList()),
      );
      _webStep = {if (query != null) 'query': query, 'refs': refs.toList()};
    }
  }

  /// 每个边界只加前方最后一个围栏末尾的累计位移，不把标记混进正文。
  void alignSteps(String before, String after) {
    if (before == after || state._toolSteps.isEmpty) return;
    final old = replyBlocks(before).toList(),
        current = replyBlocks(after).toList();
    for (final (i, step) in state._toolSteps.indexed) {
      final at = step['at'] as int;
      var offset = at;
      for (
        var j = 0;
        j < old.length && j < current.length && old[j].end <= at;
        j++
      ) {
        offset = at + current[j].end - old[j].end;
      }
      state._toolSteps[i] = {...step, 'at': offset.clamp(0, after.length)};
    }
  }

  void finishTool([String? label]) {
    final id = _toolId;
    if (state.ended || id == null) return;
    endReasoning();
    _emit(ag.ToolCallEndEvent(toolCallId: id));
    final web = _webStep;
    _webStep = null;
    state._updateTool(
      (step) => step.status != StepStatus.running
          ? step
          : label == null
          ? step.withResult(status: StepStatus.failed, reason: '已中断')
          : step.completed(null),
    );
    state._toolIndex = null;
    if (label != null) {
      state._toolSteps.add({
        'at': state.body.length,
        'label': label,
        if (state._toolNames.lastOrNull == 'ask_user') 'question': true,
        ...?web,
      });
      _emit(
        ag.ToolCallResultEvent(
          messageId: '$runId-r${_sequence++}',
          toolCallId: id,
          content: label,
        ),
      );
    }
    _toolId = null;
  }

  void source(Map<String, dynamic> value) {
    _emit(
      ag.CustomEvent(
        name: 'guga.source',
        value: Map<String, dynamic>.unmodifiable(value),
      ),
    );
  }

  /// 仅保存计时和实际数量。会话自己的正文、来源和工具名各自只保存一次。
  Map<String, int> get metrics => {
    'repairRequests': 0,
    ...budget.counts,
    ...?adapter?.metrics,
    'repairSucceeded': repaired,
    'safeDegraded': degraded,
    'deliveryFailed': failedDelivery,
    'inspectionUs': inspectionMicros,
    'layoutUs': layoutMicros,
    'layoutFrames': layoutFrames,
    'elapsedMs': _elapsed.elapsedMilliseconds,
    if (_firstFigureMs != null) 'firstFigureMs': _firstFigureMs!,
    if (_firstTextMs != null) 'firstTextMs': _firstTextMs!,
    if (state.figures > 0) 'figures': state.figures,
    if (state.sources.isNotEmpty) 'sources': state.sources.length,
  };

  void finish({bool failed = false, bool stopped = false}) {
    if (state.ended) return;
    budget.cancel();
    endReasoning();
    _endText();
    finishTool();
    _contextTitles.clear();
    if (_step case final String name) {
      _emit(ag.StepFinishedEvent(stepName: name));
    }
    _elapsed.stop();
    if (stopped) {
      _emit(const ag.CustomEvent(name: 'guga.cancelled', value: null));
    }
    diagnostics?.finish(
      failed: failed,
      stopped: stopped,
      usage: budget.usageCounts,
    );
    _emit(
      failed || stopped
          ? ag.RunErrorEvent(
              message: stopped ? '已停止' : '本轮未完成',
              code: stopped ? 'cancelled' : 'failed',
            )
          : ag.RunFinishedEvent(threadId: threadId, runId: runId),
    );
    unawaited(_events.close());
  }
}
