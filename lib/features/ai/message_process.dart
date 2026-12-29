part of 'assistant.dart';

extension _MessageProcess on _AssistantState {
  Widget process(int index, Data m) {
    // A1 把使用时的名称快照存放在对应的提问上。打开历史时无需再读技能库。
    final question = aiBuiltinEnabled && index > 0
        ? session.messages[index - 1]
        : null;
    String? userSkills;
    if (question case {'role': 'user', 'userSkills': final List refs}) {
      final names = [
        for (final ref in refs)
          if (ref case {'name': final String name} when name.isNotEmpty) name,
      ];
      if (names.isNotEmpty) {
        final label = namedSkillRefs(question) == null ? '已加载' : '已选择';
        userSkills = '$label：${names.join("、")}';
      }
    }
    final next = session.messages.elementAtOrNull(index + 1);
    final hasCard =
        aiBuiltinEnabled &&
        LimitStop.read(m) != null &&
        (next == null || next['continues'] == m['runId']);
    return _savedProcess(m, userSkills, hideTasks: hasCard);
  }

  Widget _savedProcess(Data m, String? userSkills, {bool hideTasks = false}) {
    final tasks = AgentActions.readSteps(m['taskSteps']) ?? const <TaskStep>[];
    // 只列了清单时没有过程行，避免旧档兼容逻辑把更新清单又列成一次查询。
    final steps = tasks.isNotEmpty && m['processSteps'] == null
        ? <ProcessStep>[]
        : ProcessStep.read(m);
    if (steps.isNotEmpty || !hideTasks && tasks.isNotEmpty) {
      // 离开会话会撤销确认卡，重开存档时只更新显示，保留回查限制。
      if (m['pendingMemory'] == true && !_confirmations.unresolved(m)) {
        for (final (i, step) in steps.indexed) {
          if (step.waitingMemory) steps[i] = step.cancelled;
        }
      }
      final metrics = <String, int>{
        if (m['runMetrics'] case final Map data)
          for (final entry in data.entries)
            if (entry.key is String && entry.value is int)
              entry.key: entry.value,
      };
      return RunProgress(
        AgentRunView(
          metrics: metrics,
          processSteps: steps,
          tasks: hideTasks ? const [] : tasks,
          thinkingMs: m['thinkingMs'] is int
              ? m['thinkingMs']
              : metrics['firstTextMs'] ?? 0,
          seconds: (metrics['elapsedMs'] ?? 0) ~/ 1000,
          reasoning: m['reasoning'] is String ? m['reasoning'] : '',
          toolSteps: m['toolSteps'] is List
              ? (m['toolSteps'] as List).whereType<Data>().toList()
              : const [],
          sources: m['webSources'] is List
              ? (m['webSources'] as List).whereType<Data>().toList()
              : const [],
        ),
        key: ObjectKey(m),
        open: _processOpen[m],
        onChanged: (open) => _processOpen[m] = open,
        interrupted: m['failed'] == true || m['stopped'] == true,
        notice: m['insufficientEvidence'] == true
            ? '联网证据不足'
            : m['stopped'] == true
            ? '已停止'
            : m['failed'] == true
            ? '未完成'
            : null,
        details: (_) => _activityRecord(m, userSkills, inSheet: true),
      );
    }
    return _activityRecord(m, userSkills);
  }

  Widget _activityRecord(Data m, String? userSkills, {bool inSheet = false}) {
    final ios = IosColors.of(context);
    final List tools = m['tools'] ?? const [];
    final List activities = m['activities'] ?? tools;
    final failed =
        m['failed'] == true ||
        m['stopped'] == true ||
        m['insufficientEvidence'] == true;
    final metrics = m['runMetrics'];
    final ms = metrics is Map ? metrics['elapsedMs'] : null;
    final first = metrics is Map ? metrics['firstTextMs'] : null;
    final count = metrics is Map ? metrics['figures'] : null;
    final String? thought = m['reasoning'];
    final skill = aiBuiltinEnabled
        ? AiSkill.byName(m['skill'] as String?)
        : null;
    final List memories = aiBuiltinEnabled
        ? (m['memories'] ?? const [])
        : const [];
    final showSkill = skill != null && skill != AiSkill.free;
    if (!failed &&
        activities.isEmpty &&
        thought == null &&
        !showSkill &&
        userSkills == null &&
        memories.isEmpty &&
        ms == null) {
      return const SizedBox.shrink();
    }
    final open = opened.contains(m);
    final style = TextStyle(fontSize: 13, color: ios.secondary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!inSheet)
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () =>
                setState(() => open ? opened.remove(m) : opened.add(m)),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    failed
                        ? Icons.info_outline_rounded
                        : Icons.check_circle_outline_rounded,
                    size: 15,
                    color: ios.secondary,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      [
                        if (m['insufficientEvidence'] == true)
                          '联网证据不足'
                        else if (failed)
                          (m['stopped'] == true ? '已停止' : '未完成')
                        else
                          '已完成',
                        if (ms is int) '${(ms / 1000).toStringAsFixed(1)} 秒',
                        if (tools.isNotEmpty)
                          ms == null
                              ? '${tools.length} 次查询'
                              : '${tools.length} 次调用',
                        if (m['webSources'] case final List refs)
                          '${refs.length} 个来源',
                        if (memories.isNotEmpty) '引用了 ${memories.length} 条记忆',
                        if (thought != null) '思考过',
                      ].join(' · '),
                      style: style,
                    ),
                  ),
                  Icon(
                    open
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 18,
                    color: ios.secondary,
                  ),
                ],
              ),
            ),
          ),
        if (open || inSheet)
          Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.only(left: 12),
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: ios.separator, width: 2)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (skill != null && (userSkills == null || showSkill))
                  Text('技能 · ${skill.title}', style: style),
                if (userSkills != null) Text(userSkills, style: style),
                if (inSheet && ms is int)
                  Text(
                    '总耗时 · ${(ms / 1000).toStringAsFixed(1)} 秒',
                    style: style,
                  ),
                if (first is int)
                  Text(
                    '首次显示正文 · ${(first / 1000).toStringAsFixed(1)} 秒',
                    style: style,
                  ),
                if (metrics is Map) ...[
                  if (metrics['modelRequests'] case final int n when n > 0)
                    Text('模型请求 $n 次', style: style),
                  if (metrics['reviewRequests'] case final int n when n > 0)
                    Text(
                      '其中后台整理记忆 $n 次${metrics['reviewInputTokens'] != null ? ' · 输入 ${metrics['reviewInputTokens']}、输出 ${metrics['reviewOutputTokens']} token' : ''}',
                      style: style,
                    ),
                  if (metrics['compatibilityRetries'] case final int n
                      when n > 0)
                    Text('其中兼容重试 $n 次', style: style),
                  if (metrics['repairRequests'] case final int n when n > 0)
                    Text('其中图解修订 $n 次', style: style),
                  if (metrics['repairSucceeded'] case final int fixed
                      when fixed > 0 ||
                          metrics['safeDegraded'] != 0 ||
                          metrics['deliveryFailed'] != 0)
                    Text(
                      '修复成功 $fixed · 安全降级 ${metrics["safeDegraded"]} · 仍然失败 ${metrics["deliveryFailed"]}',
                      style: style,
                    ),
                  if (metrics['inspectionUs'] case final int us when us > 0)
                    Text(
                      '本地检查 ${(us / 1000).toStringAsFixed(1)} 毫秒，离屏 ${metrics["layoutFrames"]} 帧',
                      style: style,
                    ),
                  if (metrics['reportedTokens'] case final int n)
                    Text('供应商已报告 $n Token', style: style),
                  if (metrics['estimatedMicros'] case final int cost)
                    Text(
                      '模型费用估计 ${(cost / 1000000).toStringAsFixed(5)}',
                      style: style,
                    ),
                  if (metrics['firstFigureMs'] case final int t)
                    Text(
                      '首张图解就绪 · ${(t / 1000).toStringAsFixed(1)} 秒',
                      style: style,
                    ),
                ],
                if (count is int && count > 0)
                  Text('互动图解 · $count 张', style: style),
                for (final t in activities)
                  if (!inSheet || !tools.contains(t)) Text('$t', style: style),
                for (final mem in memories)
                  if (mem is Map)
                    Builder(
                      builder: (_) {
                        final id = mem['id'] is String
                            ? mem['id'] as String
                            : '';
                        final item = _memoryById[id];
                        final liveMem =
                            item != null &&
                                _canDisplayMemory &&
                                !item.isExpired() &&
                                _buildMemoryPolicy().canAccessScope(
                                  scope: item.scope.name,
                                  itemSessionId: item.sessionId,
                                  itemWorkspaceId: item.workspaceId,
                                )
                            ? item
                            : null;
                        final cat =
                            liveMem?.category.title ??
                            (mem['category'] is String
                                ? mem['category'] as String
                                : '记忆');
                        // 优先按 ID 从加密记忆库读取；已删除或无原文时显示「已删除的记忆」
                        final body = liveMem?.text ?? '已删除或不可访问的记忆';
                        return Text('记忆 · [$cat] $body', style: style);
                      },
                    ),
                if (thought != null)
                  if (inSheet)
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: const Text('查看思考摘要'),
                      children: [SelectableText(thought, style: style)],
                    )
                  else
                    SelectableText(thought, style: style),
              ],
            ),
          ),
      ],
    );
  }
}
