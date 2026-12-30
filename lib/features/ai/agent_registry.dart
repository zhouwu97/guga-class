part of 'agent.dart';

/// 兼容接口可能发送空串、对象或无效 JSON。错误仅返回给模型，不计作成功查询。
/// 独立校验 [AiCapabilityPolicy]，自由对话也无法绕过被关闭的能力权限。
String executeQuery(
  LocalTerm term,
  AiSkill skill,
  String name,
  Object? raw,
  void Function(String) onTool, {
  AiCapabilityPolicy capabilities = AiCapabilityPolicy.allowAll,
  Set<String>? queries,
  bool allExams = false,
  bool calendarOnDemand = false,
}) {
  String error(String reason) => jsonEncode({
    'error': reason,
    'allowed': capabilities.allowedTools(skill.scope, queries).toList(),
    'retry': '核对工具和日期后重试，无法修正时请询问用户。',
  });
  if (!toolNames.containsKey(name)) return error('未知工具');
  if (!skill.scope.tools.contains(name) ||
      (queries != null && !queries.contains(name))) {
    return error('当前技能不允许该查询');
  }
  if (!capabilities.allowsTool(name)) return error('当前能力权限已禁用该查询');
  try {
    final args = raw is String
        ? (raw.trim().isEmpty ? <String, dynamic>{} : jsonDecode(raw))
        : raw ?? <String, dynamic>{};
    if (calendarOnDemand &&
        name == 'get_schedule' &&
        args is Data &&
        args.containsKey('view')) {
      if (args.length != 1 || args['view'] != 'calendar') {
        return error('校历只传 view=calendar。课程按日期查询，不传 view。');
      }
      final calendar = calendarPrompt(term);
      onTool(toolNames[name]!);
      return jsonEncode([
        {'calendar': calendar},
      ]);
    }
    if (args is! Data || args.keys.any((k) => k != 'from' && k != 'to')) {
      return error('参数应为仅含可选 from 和 to 的对象');
    }
    final result = queryTerm(term, name, args, allExams: allExams);
    onTool(toolNames[name]!);
    return result;
  } on FormatException catch (e) {
    return error(
      raw is String && e.source != null ? '参数 JSON 格式错误' : e.message,
    );
  }
}

({List<AgentTool> fileTools, List<AgentTool> remoteTools}) _extraTools({
  required List<AgentTool> extraTools,
  required bool hasAttachments,
  required bool visualization,
  required bool extended,
  required bool imported,
  required bool matchingSession,
  required MemoryPolicy? memoryPolicy,
  required AgentResearch? web,
}) {
  final fileTools = hasAttachments
      ? snapshotTools(
          extraTools.where(
            (t) =>
                t.source == ToolSource.attachment &&
                (visualization || t.name != 'file_table'),
          ),
        )
      : const <AgentTool>[];
  final remoteTools =
      extraTools.isNotEmpty &&
          extended &&
          !imported &&
          !hasAttachments &&
          matchingSession &&
          memoryPolicy?.incognito != true &&
          web?.preferSearch != true
      ? snapshotTools(
          extraTools.where(
            (t) =>
                t.source == ToolSource.remote &&
                t.remoteInfo?.current() != false,
          ),
        )
      : const <AgentTool>[];
  return (fileTools: fileTools, remoteTools: remoteTools);
}

AgentTool _askTool(
  AskUser askUser,
  AnswerSources? answerSources,
  SearchPrivacy privacy,
) => AgentTool(askUserSchema, '询问你', (call) async {
  final request = call['request'] as AskRequest;
  answerSources?.captureQuestion();
  final result = await askUser(call['id'], request);
  if (!identical(result.request, request)) {
    throw const AiEndpointException('提问已失效', kind: AiErrorKind.unauthorized);
  }
  for (final answer in result.answers) {
    privacy.answered([...answer.selected, ?answer.custom]);
  }
  return result.encode();
});

AgentTool _taskTool(AgentRun? run) =>
    AgentTool(AgentActions.stepsSchema, '更新任务清单', (args) {
      final steps = AgentActions.readSteps(args['steps']);
      if (steps == null) return toolError('清单应有 1 到 12 步，每步写 title 和 status');
      run?.showTasks(steps);
      return '{"ok":true}';
    });
