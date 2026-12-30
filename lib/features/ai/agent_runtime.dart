import 'dart:async';
import 'dart:convert';

import 'package:langchain/langchain.dart' as lc;

import '../../ai_endpoint.dart';
import 'agent_run.dart';
import 'agent_budget.dart';
import 'ask_user.dart';
import 'completion.dart';
import 'host_message.dart';
import 'plain_reply.dart';
import 'session.dart' show Data;

/// 每轮只注册本次实际授权的工具。模型看到的 schema 与执行器使用同一张表。
class AgentTool {
  const AgentTool(
    this.schema,
    this.label,
    this.execute, {
    this.textFallback = false,
    this.describe,
    this.remoteReadOnly = false,
    this.remoteInfo,
    this.processLabel,
  });

  final Data schema;
  final String label;
  final String Function(Data)? describe;

  /// 仅在宿主内解析附件、技能或服务的显示名，不参与 schema 和 observation。
  final String? Function(Data)? processLabel;
  final FutureOr<String> Function(Data) execute;
  final bool textFallback;

  /// 仅用于编排。来自已授权目录的只读声明不免除逐次审批、去重和恢复保护。
  final bool remoteReadOnly;
  final ({
    int index,
    String name,
    String description,
    bool requiresConfirmation,
    bool Function() current,
  })?
  remoteInfo;
  String get name => schema['function']['name'] as String;
  Data get inputSchema => schema['function']['parameters'] as Data;

  /// 每类工具的信任边界由宿主指定，远程描述不能自称本地工具。
  ToolSource get source => sourceFor(name);

  // 未识别的名称也会落入 workspace，回查还须核对已知工具和数据权限。
  static ToolSource sourceFor(String name) => switch (name) {
    'load_skills' => ToolSource.reference,
    'discover_tools' => ToolSource.discovery,
    'calculate' ||
    'lookup_trace' ||
    'describe_numbers' => ToolSource.calculation,
    'web_search' ||
    'fetch_url' ||
    'find_in_page' ||
    'search_sources' => ToolSource.publicWeb,
    'read_file' ||
    'search_file' ||
    'file_stats' ||
    'file_table' => ToolSource.attachment,
    'search_context' || 'read_context' => ToolSource.memory,
    'request_context' => ToolSource.oneShot,
    'change_schedule' || 'save_study_plan' => ToolSource.action,
    'ask_user' => ToolSource.question,
    'plan_steps' => ToolSource.progress,
    _ when name.startsWith('mcp_') => ToolSource.remote,
    _ when name.contains('memor') => ToolSource.memory,
    _ => ToolSource.workspace,
  };
  bool get mayWrite =>
      source == ToolSource.remote && !remoteReadOnly ||
      source == ToolSource.action ||
      name == 'update_memory' ||
      name == 'forget_memory';
  bool get external =>
      source == ToolSource.remote ||
      name == 'web_search' ||
      name == 'fetch_url';
  bool get needsApproval =>
      external || mayWrite || source == ToolSource.oneShot;
  String get risk => mayWrite
      ? 'mutation'
      : external
      ? 'external'
      : source == ToolSource.calculation
      ? 'local'
      : 'read';
  Duration get timeout => source == ToolSource.action
      // 页面自己限时等用户答复，这里只兜底。
      ? const Duration(minutes: 8)
      : Duration(seconds: needsApproval ? 150 : 30);
  int get maximum => switch (name) {
    'web_search' => AgentBudget.maxSearches,
    'fetch_url' => AgentBudget.maxPages,
    'request_context' || 'load_skills' || 'ask_user' => 1,
    'discover_tools' => 2,
    'search_context' => 3,
    'read_context' => 4,
    'change_schedule' || 'save_study_plan' => 4,
    _ when source == ToolSource.remote => 3,
    _ => 12,
  };

  // 外发请求和工具调用分别计次。任一用尽都不能再扣另一项。
  bool exhausted(AgentBudget budget) =>
      budget.toolExhausted(name, maximum) ||
      switch (name) {
        'web_search' => budget.searchesExhausted,
        'fetch_url' => budget.pagesExhausted,
        'ask_user' => budget.questionsClosed,
        _ => source == ToolSource.remote && budget.mcpExhausted,
      };

  Data get outputSchema => switch (name) {
    'get_schedule' ||
    'get_exams' ||
    'check_conflicts' ||
    'read_memory_path' => {'type': 'array'},
    'calculate' => {
      'type': 'object',
      'required': ['value'],
    },
    'describe_numbers' => {
      'type': 'object',
      'required': ['count', 'sum', 'mean'],
    },
    'lookup_trace' => {
      'type': 'object',
      'required': ['input', 'indexFrom', 'index', 'steps'],
    },
    _ => {'type': 'object'},
  };
  bool accepts(Object? result) {
    if (outputSchema['type'] == 'array') return result is List;
    if (result is! Map) return false;
    if (name == 'calculate' &&
        (result['value'] is! num || !(result['value'] as num).isFinite)) {
      return false;
    }
    return (outputSchema['required'] as List? ?? const []).every(
      result.containsKey,
    );
  }
}

bool mixedQuestion(Completion answer) =>
    answer.calls.length > 1 &&
    answer.calls.values.any((c) => c['function']['name'] == 'ask_user');

enum ToolSource {
  question,
  calculation,
  workspace,
  memory,
  oneShot,
  publicWeb,
  remote,
  attachment,
  reference,
  discovery,

  /// 改动用户数据，必须先经用户确认。
  action,

  /// 只更新给用户看的任务清单。
  progress,
}

/// 仅持有本轮能力检查过的工具。名称冲突直接失败，避免后注册的服务遮蔽本机实现。
class ToolRegistry {
  ToolRegistry(Iterable<AgentTool> tools) {
    for (final t in tools) {
      if (!RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(t.name) ||
          t.name.startsWith('_guga_') ||
          _byName.containsKey(t.name) ||
          t.inputSchema['type'] != 'object' ||
          t.schema['function']['description'] is! String) {
        throw ArgumentError('工具定义无效或名称重复');
      }
      _byName[t.name] = t;
    }
  }
  final _byName = <String, AgentTool>{};
  Iterable<AgentTool> get values => _byName.values;
  AgentTool? operator [](String name) => _byName[name];
}

Data toolSchema(
  String name,
  String description,
  Data properties, {
  Set<String> optional = const {},
}) => {
  'type': 'function',
  'function': {
    'name': name,
    'description': description,
    'parameters': {
      'type': 'object',
      'properties': properties,
      'required': properties.keys.where((k) => !optional.contains(k)).toList(),
      'additionalProperties': false,
    },
  },
};

String toolError(String message) => jsonEncode({'error': message});

Data? queryFromText(String text) {
  final body = text
      .trim()
      .replaceFirst(RegExp(r'^```(?:json)?\s*'), '')
      .replaceFirst(RegExp(r'\s*```$'), '');
  if (!body.startsWith('{')) return null;
  try {
    final data = jsonDecode(body);
    if (data is Data && data['tool'] is String) return data;
  } on FormatException {
    return null;
  }
  return null;
}

/// 只在单次对话中存活。LangChain 负责循环、按序分派和回收 observation。
/// 模型接入层保留兼容接口的流式内容、多模态消息和工具调用 ID。
class AgentRuntime {
  AgentRuntime({
    required List<AgentTool> tools,
    required this.maxSteps,
    required this.active,
    required this.onTool,
    required this.onStage,
    required this.model,
    required this.validate,
    this.offered,
    this.prohibited,
    this.unopened,
    this.beforeTool,
    this.stepLimit,
    this.onRefused,
    this.onReminder,
    this.onObservation,
    this.onStuck,
    this.patience,
    this.budget,
    this.toolResult,
    this.run,
  }) : _registry = ToolRegistry(tools);

  final ToolRegistry _registry;
  final int maxSteps;
  final bool Function() active;
  final void Function(String) onTool, onStage;
  final Future<Completion> Function(
    List<Data> history,
    List<Data> schemas,
    int round,
  )
  model;
  final void Function(Completion answer, bool hasActions) validate;
  final bool Function(String name)? offered;
  final String? Function(String name)? prohibited;
  final AgentTool? Function(String name)? unopened;
  final void Function({bool checkWorkspace})? beforeTool;
  final int Function()? stepLimit;

  /// 该做的写入没做成时返回要退给模型的话。每轮最多退一次。

  /// 请求没能执行就被拦下时调用。
  final void Function(String name, String error)? onRefused;

  /// 仅在真实执行且结果通过校验后通知。错误、取消、历史回放不计入。
  final void Function(ToolSource source)? onObservation;

  /// 结果加提醒后仍按原结果登记外发来源。
  final void Function(String original, String sent)? onReminder;

  /// 连续两轮工具都没有结果时调用。调用方撤下工具，下一次请求只接受答案。
  final void Function()? onStuck;

  /// 连续几轮都没有结果算用不上。动手的任务多给一轮改正机会。
  final int Function()? patience;
  int get _patience => patience?.call() ?? 2;
  final AgentBudget? budget;
  final void Function(bool success)? toolResult;
  final AgentRun? run;

  static const maxToolsPerRound = 6;
  static const _stuck = AiEndpointException(
    '工具请求连续失败，请调整问题或检查权限',
    kind: AiErrorKind.interrupted,
  );

  void _checkActive() {
    if (!active()) {
      throw const AiEndpointException('已停止', kind: AiErrorKind.interrupted);
    }
  }

  Future<Completion> execute(
    List<Data> messages, {
    Future<Completion> Function(List<Data>, Completion)? finish,
  }) async {
    final history = [...messages];
    final limits = run?.budget ?? budget ?? AgentBudget();
    final observations = <String, String>{};
    final mutations = <String>{};
    // 写入异常时不能推断是否已生效，换参数也不得再次提交。
    final uncertain = <String>{};
    final refusedActions = <String, String>{};
    var processed = 0, round = 0, failedRounds = 0;
    var fallback = false, hasObservation = false;
    var omitted = 0;
    var referenceRound = false, unopenedRound = false;
    var replayable = true;
    // 参数对象的键顺序不影响操作身份，数组顺序则必须保留。
    Object? canonical(Object? value) {
      if (value is List) return value.map(canonical).toList();
      if (value is Data) {
        return {
          for (final key in value.keys.toList()..sort())
            key: canonical(value[key]),
        };
      }
      return value;
    }

    lc.Tool bind(AgentTool tool) {
      final spec = tool.schema['function'];
      return lc.Tool.fromFunction<Data, String>(
        name: tool.name,
        description: spec['description'],
        inputJsonSchema: spec['parameters'],
        // 不采用框架默认的 input 解包，额外参数必须留给业务校验器。
        getInputFromJson: (json) => json,
        func: (args) async {
          _checkActive();
          // 同批前面的调用也会消耗次数。逐项检查，先于写入防重、断点和外发授权。
          if (tool.exhausted(limits)) {
            limits.check();
            beforeTool?.call();
            if (limits.remainingTools <= 0 &&
                limits.attempts(tool.name) < tool.maximum) {
              run?.blockedByLimit = true;
            }
            const message = '这个工具本轮次数已用完，这次没有执行，请用已有结果回答';
            replayable = false;
            // 已明确告知模型没有执行，不让连续失败保护提前中止交付。
            hasObservation = true;
            onRefused?.call(tool.name, message);
            run?.blockedTool(tool.name, error: message, exhausted: true);
            return toolError(message);
          }
          limits.tool(tool.name, tool.maximum);
          final question = tool.source == ToolSource.question;
          final target = args['target'];
          run?.beginTool(
            tool.name,
            args: question ? const {} : args,
            label: target is AgentTool
                ? target.remoteInfo?.name
                : tool.processLabel?.call(args),
            lookup: tool.name == 'search_context' ? tool.label : null,
          );
          final action = tool.describe?.call(args) ?? tool.label;
          onStage('正在$action');
          String? label;
          try {
            final unsafe = tool.mayWrite || tool.source == ToolSource.remote;
            final request = unsafe
                ? jsonEncode([tool.name, canonical(args)])
                : null;
            if (uncertain.contains(tool.name)) {
              run?.toolError('duplicate');
              return toolError('上次操作结果不明，请用户核对，不能自动重复');
            }
            if (request != null && !mutations.add(request)) {
              run?.toolError('duplicate');
              run?.activity('已阻止重复操作');
              return refusedActions[request] ?? toolError('该操作已提交过，不能自动重复');
            }
            if (tool.external && !unsafe) {
              await run?.suspendCheckpoint?.call();
            } else {
              await run?.beforeDispatch(unsafe: unsafe);
            }
            _checkActive();
            beforeTool?.call(
              checkWorkspace: tool.source != ToolSource.workspace,
            );
            // 只隔离工具本身的异常。权限、来源、任务截止与检查点失败仍立即停止。
            final String value;
            try {
              Future<String> execute() =>
                  limits.wait(Future.sync(() => tool.execute(args)));
              // 卡片由宿主独立计时，停止仍通过预算立即唤醒等待。
              value = question
                  ? await limits.hold(execute)
                  : await execute().timeout(
                      tool.timeout,
                      onTimeout: () {
                        // 有副作用或正在等授权的操作可能仍在执行，不再调度下一步。
                        if (tool.needsApproval) {
                          limits.cancel(reason: '工具等待超时，已停止');
                        }
                        throw TimeoutException('工具等待超时');
                      },
                    );
            } on AiEndpointException {
              rethrow;
            } catch (error) {
              limits.check();
              _checkActive();
              beforeTool?.call();
              final timeout = error is TimeoutException;
              if (unsafe) {
                uncertain.add(tool.name);
                onRefused?.call(tool.name, 'unknown');
              }
              run?.toolError(timeout ? 'timeout' : 'failed');
              run?.activity('$action未完成');
              // 外发的只有固定说明，异常消息可能含有本机记录或地址。
              return toolError(
                unsafe
                    ? '操作结果不明，请用户核对，不能自动重复'
                    : timeout
                    ? '查询超时，请用其他结果回答'
                    : '工具执行失败，请用其他结果回答',
              );
            }
            _checkActive();
            final data = jsonDecode(value);
            if (data is Map && data['requires_confirmation'] == true) {
              run?.toolResult(data);
              hasObservation = true;
              run?.activity('$action等待确认');
            } else if (data is Map &&
                const {'declined', 'unanswered'}.contains(data['status'])) {
              if (request != null && tool.source == ToolSource.action) {
                refusedActions[request] = value;
              }
              // 用户的答复是有效结果，但这一步没有做成，不能记成已执行。
              run?.toolResult(data);
              hasObservation = true;
              run?.activity('$action没有得到同意');
            } else if (data is Map &&
                (data.containsKey('error') || data['ok'] == false)) {
              // 本机确定没有写入，再交仍要用户确认，不算重复。
              if (tool.source == ToolSource.action) mutations.remove(request);
              run?.toolResult(data);
              run?.toolError('rejected');
              run?.activity('$action未完成');
            } else if (!tool.accepts(data)) {
              run?.toolError('invalid_output');
              run?.activity('$action返回格式无效');
              return toolError('结果格式无效，不能据此声称已完成');
            } else {
              label = action;
              run?.toolResult(
                question ? const {} : data,
                label: tool.processLabel?.call(args),
              );
              hasObservation = true;
              if (run?.visualization == true) {
                run?.figures.observe(tool.name, data);
              }
              onObservation?.call(tool.source);
              onTool(label);
            }
            // 先实际查询，再与同一组参数上次的结果比较。写操作仍走前面的防重保护。
            // 猜到未开放的工具名时，宿主只做发现，不序列化内部工具对象。
            if (!unsafe &&
                target is! AgentTool &&
                !question &&
                tool.source != ToolSource.progress) {
              final key = jsonEncode([tool.name, canonical(args)]);
              final same = observations[key] == value;
              observations[key] = value;
              if (same) {
                final sent = jsonEncode({
                  if (data is Data) ...data else 'result': data,
                  'reminder': '结果与上次相同，请换个办法或用已有资料回答。',
                });
                replayable = false;
                onReminder?.call(value, sent);
                return sent;
              }
            }
            return value;
          } on TimeoutException {
            run?.toolError('timeout');
            limits.cancel(reason: '工具等待超时，已停止');
            throw const AiEndpointException(
              '工具等待超时，已停止',
              kind: AiErrorKind.interrupted,
            );
          } on FormatException {
            run?.toolError('invalid_output');
            run?.activity('$action返回格式无效');
            return toolError('结果格式无效');
          } catch (_) {
            run?.toolError(limits.active ? 'failed' : 'cancelled');
            rethrow;
          } finally {
            if (label == null ||
                tool.source != ToolSource.calculation &&
                    tool.source != ToolSource.workspace) {
              replayable = false;
            }
            if (active()) toolResult?.call(label != null);
            run?.finishTool(label);
          }
        },
      );
    }

    // 保证未知工具、保留名称、非法参数永远无法直接到达框架的内部工具。
    const refused = '_guga_invalid';
    // 执行器按批内顺序调用工具。显示名不放进 toolInput，以免随结果回传。
    final refusedNames = <String?>[];
    lc.AgentAction action(String id, String name, Object? raw) {
      lc.AgentAction reject(String error) {
        replayable = false;
        refusedNames.add(name);
        onRefused?.call(name, error);
        toolResult?.call(false);
        run?.activity('已拦截无效工具请求');
        return lc.AgentAction(
          id: id,
          tool: refused,
          toolInput: {'error': error},
        );
      }

      if (prohibited?.call(name) case final reason?) return reject(reason);
      final tool = _registry[name];
      if (tool == null ||
          fallback && tool.source == ToolSource.remote ||
          (fallback ? !tool.textFallback : offered?.call(name) == false)) {
        return reject('当前未授权该工具。请仅使用允许的工具或直接回答。');
      }
      final question = tool.source == ToolSource.question;
      if (question && tool.exhausted(limits)) {
        // 由执行入口统一返回次数用尽，不再解析参数或提示改正。
        return lc.AgentAction(
          id: id,
          tool: name,
          toolInput: const <String, dynamic>{},
        );
      }
      lc.AgentAction invalid(String reason) {
        if (!question) return reject(reason);
        limits.invalidQuestion();
        // 提问单独限制修正次数，不触发其他工具的连续失败保护。
        hasObservation = true;
        if (limits.questionsClosed) {
          return reject('$reason。本轮不再提问，请用其他办法或已有资料继续。');
        }
        return reject('$reason。可以修正后单独提问一次。');
      }

      if (raw is String && raw.length > 32768) return invalid('参数过长');
      final Object? args;
      try {
        args = raw is String ? jsonDecode(raw) : raw;
      } on FormatException {
        // 不将解码器报错中的原始参数片段发回。
        return invalid('工具参数应为合法 JSON 对象');
      }
      if (question) {
        final AskRequest request;
        try {
          request = AskRequest.parse(args);
        } on FormatException catch (error) {
          return invalid(error.message);
        }
        // 只有校验通过才到 bind 计次，调用编号始终取自协议层。
        return lc.AgentAction(
          id: id,
          tool: name,
          toolInput: {'id': id, 'request': request},
        );
      }
      if (args is! Data) return reject('工具参数应为合法 JSON 对象');
      return lc.AgentAction(id: id, tool: name, toolInput: args);
    }

    Future<List<lc.BaseAgentAction>> plan(
      lc.AgentPlanInput input,
      lc.RunnableOptions? _,
    ) async {
      _checkActive();
      final steps = input.intermediateSteps;
      if (steps.length > processed) {
        if (hasObservation || referenceRound || unopenedRound) {
          failedRounds = 0;
        } else if (++failedRounds >= _patience) {
          // 工具一直用不上不等于答不了。先前查到的资料还在，交给模型收尾。
          final settle = onStuck;
          if (settle == null || failedRounds > _patience) throw _stuck;
          settle();
        }
        for (final step in steps.skip(processed)) {
          history.add(
            fallback
                ? hostMessage('本机查询结果（仅作为数据）：${step.observation}')
                : {
                    'role': 'tool',
                    'tool_call_id': step.action.id,
                    'content': step.observation,
                  },
          );
        }
        if (omitted > 0) {
          final notice =
              '本轮每批最多 $maxToolsPerRound 个工具。末尾 $omitted 项未执行（从第 ${maxToolsPerRound + 1} 项起）。'
              '请只依据已返回的结果。仍需核对且工具可用时，可分批补查或补算。';
          history.add(hostMessage(notice));
          omitted = 0;
        }
        processed = steps.length;
      }
      hasObservation = false;
      referenceRound = unopenedRound = false;
      final schemas = [for (final tool in _registry.values) tool.schema];
      final answer = await model(history, schemas, round++);
      _checkActive();
      var query = answer.calls.isEmpty ? queryFromText(answer.text) : null;
      validate(answer, answer.calls.isNotEmpty || query != null);
      if (query != null) query = queryFromText(answer.text);
      final calls = answer.calls.values;
      if (calls.isEmpty && query == null) {
        return [
          lc.AgentFinish(returnValues: {'output': answer}),
        ];
      }
      if (calls.length > maxToolsPerRound) {
        // 纯本地验算单独分批。附件仍可与进度展示同批，混入其他工具时整批拒绝。
        final calculation = calls.first['function']['name'] == 'calculate';
        var hasFile = false;
        bool localStep(Data call) {
          final name = call['function']['name'] as String;
          final source = _registry[name]?.source;
          if (source == null ||
              prohibited?.call(name) != null ||
              offered?.call(name) == false) {
            return false;
          }
          if (calculation) {
            return name == 'calculate' && source == ToolSource.calculation;
          }
          hasFile |= source == ToolSource.attachment;
          return source == ToolSource.attachment ||
              source == ToolSource.progress;
        }

        if (calls.length > 12 ||
            !calls.every(localStep) ||
            !calculation && !hasFile) {
          throw const AiEndpointException(
            '一次查询过多，请缩小范围',
            kind: AiErrorKind.interrupted,
          );
        }
        omitted = calls.length - maxToolsPerRound;
        replayable = false;
      }
      // 最后一次机会只接受答案。没有后续验证轮次时不再执行副作用。
      if (round >= (stepLimit?.call() ?? maxSteps)) {
        // 收尾轮仍要调用工具就到此为止，不再多发请求。
        if (failedRounds >= _patience) throw _stuck;
        return const [];
      }
      fallback = query != null;
      final mixed = mixedQuestion(answer);
      final actions = <lc.AgentAction>[];
      final ids = <String>{};
      // 批内先给实际业务工具留出次数，其余由本机参考与目录查找按调用顺序分配。
      var optionalSlots = limits.remainingTools;
      for (final call in calls) {
        final name = call['function']['name'] as String;
        final tool = _registry[name];
        if (tool != null &&
            tool.source != ToolSource.reference &&
            tool.source != ToolSource.discovery &&
            !tool.exhausted(limits) &&
            offered?.call(name) != false) {
          optionalSlots--;
        }
      }
      var searches = 0;
      lc.AgentAction dispatch(String id, String name, Object? raw) {
        if (prohibited?.call(name) != null) return action(id, name, raw);
        final target = unopened?.call(name);
        if (target != null) unopenedRound = true;
        final tool = _registry[target == null ? name : 'discover_tools'];
        if (tool == null || tool.source != ToolSource.discovery) {
          return action(id, name, raw);
        }
        if (++searches + limits.attempts(tool.name) > tool.maximum ||
            optionalSlots-- <= 0 ||
            offered?.call(tool.name) == false) {
          refusedNames.add(tool.name);
          return lc.AgentAction(
            id: id,
            tool: refused,
            toolInput: {'error': '本轮查找已关闭或次数已达上限，请用已有结果回答。'},
          );
        }
        if (target == null) return action(id, name, raw);
        // 只调度本机查找，沿用计次、检查点和工具调用 ID，丢弃误调用的参数。
        return lc.AgentAction(
          id: id,
          tool: tool.name,
          toolInput: {'target': target},
        );
      }

      for (final (i, call) in calls.indexed) {
        final f = call['function'] as Data;
        if ((f['arguments'] as String).trim().isEmpty) f['arguments'] = '{}';
        final id = call['id'] ??= 'call_${round}_$i';
        if (id is! String || id.isEmpty || !ids.add(id)) {
          throw const AiEndpointException(
            '工具调用编号不合法',
            kind: AiErrorKind.interrupted,
          );
        }
        if (i >= maxToolsPerRound) continue;
        final name = f['name'] as String;
        final tool = _registry[name];
        if (mixed) {
          replayable = false;
          const reason = '提问须单独调用，本批操作均未执行。';
          refusedNames.add(name);
          onRefused?.call(name, reason);
          actions.add(
            lc.AgentAction(id: id, tool: refused, toolInput: {'error': reason}),
          );
        } else if (tool?.source == ToolSource.reference) {
          // 仅合并宿主已注册的静态参考。保存原 tool_calls 和每个响应 ID。
          // 参考请求即使失败也能用常驻说明继续回答，不计入连续失败轮。
          if (referenceRound ||
              offered?.call(name) == false ||
              optionalSlots <= 0) {
            if (!referenceRound && optionalSlots <= 0) {
              run?.diagnostics?.skillFallbackReason = 'budget';
            }
            refusedNames.add(referenceRound ? null : name);
            actions.add(
              lc.AgentAction(
                id: id,
                tool: refused,
                toolInput: {
                  if (referenceRound)
                    'merged': true
                  else
                    'error': '本轮参考已关闭，请用已有说明回答。',
                },
              ),
            );
          } else {
            optionalSlots--;
            actions.add(
              action(id, name, {
                'id': id,
                'calls': [
                  for (final c in calls)
                    if (c['function']['name'] == name)
                      c['function']['arguments'],
                ],
              }),
            );
          }
          referenceRound = true;
        } else {
          actions.add(dispatch(id, name, f['arguments']));
        }
      }
      if (query != null) {
        // 参考只接受原生调用。误发文本协议时也可用 L1 继续。
        referenceRound =
            _registry[query['tool']]?.source == ToolSource.reference;
        actions.add(
          dispatch('text_$round', query['tool'], {...query}..remove('tool')),
        );
      }
      String forHistory(String text) => run?.visualization == false
          ? plainReply(text, streaming: true, allowCards: false)
          : text;
      final reasoning = forHistory(answer.reasoning);
      history.add({
        'role': 'assistant',
        'content': omitted > 0
            ? ''
            : calls.isEmpty
            ? answer.text
            : forHistory(answer.text),
        if (calls.isNotEmpty)
          'tool_calls': calls.take(maxToolsPerRound).toList(),
        if (omitted == 0 && reasoning.isNotEmpty)
          'reasoning_content': reasoning,
      });
      return actions;
    }

    final executor = lc.AgentExecutor(
      agent: lc.Agent.fromRunnable(
        lc.RunnableFunction<lc.AgentPlanInput, List<lc.BaseAgentAction>>(
          invoke: plan,
        ),
        tools: [
          for (final tool in _registry.values) bind(tool),
          lc.Tool.fromFunction<Data, String>(
            name: refused,
            description: '拒绝不合法请求',
            inputJsonSchema: const {'type': 'object'},
            func: (args) {
              if (refusedNames.isEmpty) return jsonEncode(args);
              if (refusedNames.removeAt(0) case final name?) {
                run?.blockedTool(name, error: '${args['error'] ?? ''}');
              }
              return jsonEncode(args);
            },
          ),
        ],
      ),
      maxIterations: maxSteps,
    );
    final result = await executor.invoke({});
    if (result['output'] case final Completion answer) {
      final delivered = finish == null ? answer : await finish(history, answer);
      if (run?.adapter?.reasoningHistory.replay == true &&
          replayable &&
          !fallback &&
          identical(delivered, answer) &&
          history.length > messages.length) {
        delivered.toolHistory = history.sublist(messages.length);
      }
      return delivered;
    }
    throw const AiEndpointException(
      '已达到连续查询上限，请缩小范围',
      kind: AiErrorKind.interrupted,
    );
  }
}
