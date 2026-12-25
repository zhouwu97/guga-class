import 'dart:convert';

import 'package:guga_schedule/features/ai/agent_context.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/handbook.dart';
import 'package:guga_schedule/features/ai/host_message.dart';
import 'package:guga_schedule/features/ai/session.dart';

const _prefix = '$hostMarker\n本轮说明\n';

bool _isLayer(Object? row) =>
    row is Map &&
    row['role'] == 'user' &&
    row['content'] is String &&
    (row['content'] as String).startsWith(_prefix);

// 固定说明必须完整，动态说明只能由应用以单独一条用户消息发送。
int _layerIndex(List rows) {
  final index = rows.indexWhere(_isLayer);
  if (index < 1 ||
      rows.indexWhere(_isLayer, index + 1) >= 0 ||
      rows[index].length != 2 ||
      rows.first['role'] != 'system' ||
      rows.first.length != 2 ||
      !HandbookLevel.values.any(
        (level) => [false, true].any(
          (hybrid) =>
              rows.first['content'] ==
              level.compose(AgentContext.standing, hybrid: hybrid),
        ),
      )) {
    throw StateError('主请求应有固定系统说明和唯一一条本轮说明');
  }
  return index;
}

String turnInstructions(List rows) =>
    (rows[_layerIndex(rows)]['content'] as String).substring(_prefix.length);

List<Data> conversationRows(List rows) =>
    List<Data>.of(rows.cast<Data>())..removeAt(_layerIndex(rows));

String combinedInstructions(List rows) {
  final instructions = turnInstructions(rows);
  final system = rows.first['content'] as String;
  return system.substring(0, system.length - AgentContext.standing.length) +
      instructions;
}

int get layerBytes =>
    utf8.encode(jsonEncode(AgentContext.standing)).length -
    2 +
    utf8.encode(',${jsonEncode(hostMessage('本轮说明\n'))}').length;

/// 冻结包只撤销说明分层。直接替换原字符串的两处字节，保留其他字段的原始编码。
String beforeLayers(String raw) {
  final rows = jsonDecode(raw)['messages'] as List;
  if (!rows.any(_isLayer)) return raw;
  final index = _layerIndex(rows);
  final header = jsonEncode({
    'role': 'system',
    'content': rows.first['content'],
  });
  final layer =
      ',${jsonEncode({'role': 'user', 'content': rows[index]['content']})}';
  final start = raw.indexOf('"messages":[') + '"messages":['.length;
  final offset = raw.indexOf(layer, start + header.length);
  if (!raw.startsWith(header, start) ||
      offset < 0 ||
      layer.allMatches(raw).length != 1) {
    throw StateError('分层请求中的系统说明或本轮说明字节不匹配');
  }
  final old = jsonEncode({
    'role': 'system',
    'content': combinedInstructions(rows),
  });
  return raw
      .replaceRange(offset, offset + layer.length, '')
      .replaceRange(start, start + header.length, old);
}
