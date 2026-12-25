import 'agent_runtime.dart';
import 'session.dart' show Data;

/// 附件和 MCP 由宿主注入。只冻结当轮已授权的声明，执行函数和动态授权仍指向原服务。
/// 不缓存其他会话的工具，也不改调用者的顺序或参数。
List<AgentTool> snapshotTools(Iterable<AgentTool> tools) {
  Object? copy(Object? value) {
    if (value is Map) {
      return Map<String, dynamic>.unmodifiable({
        for (final key in value.keys.cast<String>().toList()..sort())
          key: copy(value[key]),
      });
    }
    // 默认值等数组具有顺序语义。
    if (value is List) return List.unmodifiable(value.map(copy));
    return value;
  }

  final result = [
    for (final t in tools)
      AgentTool(
        copy(t.schema) as Data,
        t.label,
        t.execute,
        textFallback: t.textFallback,
        describe: t.describe,
        processLabel: t.processLabel,
        remoteReadOnly: t.remoteReadOnly,
        remoteInfo: t.remoteInfo,
      ),
  ];
  // 同一服务保持原目录的数字顺序（第 2 项在第 10 项之前）。
  String order(AgentTool tool) => tool.name.replaceFirstMapped(
    RegExp(r'_([0-9]+)$'),
    (m) => '_${m[1]!.padLeft(10, '0')}',
  );
  result.sort((a, b) {
    final byName = order(a).compareTo(order(b));
    return byName != 0 ? byName : a.name.compareTo(b.name);
  });
  return result;
}
