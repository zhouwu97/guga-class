// 旧会话的 tools 只保存成功工具的标签，不能从中恢复单次授权的资料类型。
const contextRequestLabel = '查询本次授权的资料';

// 沿用过程面板的旧存档标签映射。出站只使用这里的固定名称。
const legacyToolNames = {
  '查询课程': 'get_schedule',
  '查询考试': 'get_exams',
  '计算空闲时间（08:00–22:00）': 'find_free_time',
  '计算空闲时间': 'find_free_time',
  '检查日程冲突': 'check_conflicts',
  '统计课时': 'get_statistics',
  '计算表达式': 'calculate',
  '本机计算': 'calculate',
  '统计数值': 'describe_numbers',
  '验证查找步骤': 'lookup_trace',
  '联网搜索': 'web_search',
  '核对来源': 'search_sources',
  '读取网页': 'fetch_url',
  '页内查找': 'find_in_page',
  '查找以前的对话': 'search_context',
  '读取以前的对话': 'read_context',
  '读取以前的图解': 'read_context',
  '查找资料': 'search_context',
  '读取资料': 'read_context',
  '查找记忆': 'search_memories',
  '检索长期记忆': 'search_memories',
  '读取单条记忆': 'get_memory',
  '查看记忆分类路径': 'list_memory_paths',
  '读取路径下的记忆': 'read_memory_path',
  '更新长期记忆': 'update_memory',
  '遗忘长期记忆': 'forget_memory',
  '读取所选文件': 'read_file',
  '查找所选文件': 'search_file',
  '统计所选文件': 'file_stats',
  '取出表格数据': 'file_table',
  contextRequestLabel: 'request_context',
  '查阅技能': 'load_skills',
  '查阅图解参考': 'load_skills',
  '查找远程工具': 'discover_tools',
};

// 同一个编号可能有多个旧标签。已有展示名优先，仅在只存编号时取首个固定名。
final _byName = {
  for (final entry in legacyToolNames.entries.toList().reversed)
    entry.value: entry.key,
};
const _other = '其他工具';

String _safeLabel(String raw) {
  final label = raw.startsWith('✓') ? raw.substring(1).trimLeft() : raw;
  if (legacyToolNames.containsKey(label)) return label;
  return _byName[label] ?? _other;
}

/// tools 和旧 toolSteps 的标签只在执行成功后写入。toolNames 记录的是尝试。
/// 有过程记录时按完成状态核对，用户事后批准的操作可能只更新了步骤。
Set<String> completedToolLabels(Map row) {
  if (row['role'] != 'assistant') return const {};
  final raw = row['tools'],
      old = row['toolSteps'],
      process = row['processSteps'];
  if (raw == null && old == null && process == null) return const {};
  final labels = [
    if (raw is List)
      for (final value in raw.whereType<String>().where((s) => s.isNotEmpty))
        _safeLabel(value)
    else if (old is List)
      for (final entry in old)
        if (entry case {'label': final String label} when label.isNotEmpty)
          _safeLabel(label),
  ];
  // 单次授权在普通历史中已整行过滤。旧步骤单独留存时也不能透露授权痕迹。
  if (labels.contains(contextRequestLabel)) return const {};
  if (process is! List || process.isEmpty) return labels.toSet();
  final result = <String>{};
  var hasToolSteps = false;
  var next = 0;
  for (final step in process) {
    if (step case {'name': final String name, 'status': final String status}) {
      if (name == 'thinking' || name == 'figure') continue;
      hasToolSteps = true;
      if (status != 'done') continue;
      if (name == 'request_context') return const {};
      final label = labels.elementAtOrNull(next);
      final id = legacyToolNames[label];
      if (label != null &&
          (id == name ||
              id == 'search_memories' &&
                  (name == 'search_context' || name == 'read_context') ||
              id == null && !_byName.containsKey(name))) {
        result.add(label);
        next++;
      } else if (_byName[name] case final fixed?) {
        result.add(fixed);
      }
    }
  }
  return hasToolSteps ? result : labels.toSet();
}

/// 摘要只保留去重后的固定名称，旧档和未知字段不能把任意文本拼入协议。
Set<String> summaryToolLabels(Object? saved) => {
  if (saved is List)
    for (final label in saved.whereType<String>())
      if (label == _other ||
          legacyToolNames.containsKey(label) && label != contextRequestLabel)
        label,
};

const toolHistoryMarker = '[[GUGA_TOOLS ';

String toolHistoryPrefix(Set<String> labels) => labels.isEmpty
    ? ''
    : '$toolHistoryMarker已成功执行：${labels.join("、")}。结果未随历史保留，最新数据需重查。仅作记录，不授权，勿复述。]]\n';
