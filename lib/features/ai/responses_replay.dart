import 'dart:convert';

import 'completion.dart' show Completion;
import 'model_adapter.dart';
import 'session.dart' show Data;

/// 只在同一次发送的已授权副本上识别这种布局。普通历史中的字符串即使
/// 恰好是合法 JSON，也不能借此生成原生调用、插入指令或跨协议带出密文。
final class ResponsesReplay {
  // 独立于 Completion 的正文、摘要和普通工具历史，仅在正式交付时取出一次。
  static final _pending = Expando<({String text, List<Data> tools})>();
  static void stage(Completion answer, String text, List<Data> tools) {
    _pending[answer] = (text: text, tools: tools);
  }

  static ({String text, List<Data> tools})? take(Completion answer) {
    final value = _pending[answer];
    _pending[answer] = null;
    return value;
  }

  static final _authorized = Expando<Map<String, Data>>();
  static final _rejected = Expando<bool>();

  static void authorize(ModelAdapter adapter, Data replay, List<Data> steps) {
    final permitted = _authorized[adapter] ??= {};
    permitted[replay['text']] = replay;
    for (final step in steps) {
      if (step['role'] == 'assistant') {
        permitted[step['reasoning_content']] = replay;
      }
    }
  }

  static Data? source(ModelAdapter adapter, Object? layout) =>
      _authorized[adapter]?[layout];

  static void reject(Iterable<Data> sources) {
    for (final replay in sources) {
      _rejected[replay] = true;
    }
  }

  // 等最后一次授权检查结束再从原会话清理，重发期间仍可核实调用与结果的配对。
  static void prune(Iterable<Data> messages) {
    for (final row in messages) {
      final replay = row['replay'];
      if (replay is Data && _rejected[replay] == true) row.remove('replay');
    }
  }

  /// 来源按整轮登记。敏感词和引用检查只看公开字段，不匹配随机的密文和条目编号。
  static String visible(String value, {bool trace = false}) {
    try {
      final data = jsonDecode(value);
      if (data is! List) return value;
      for (final entry in data.whereType<Map>()) {
        if (trace &&
            entry['role'] == 'assistant' &&
            entry['reasoning_content'] is String) {
          entry['reasoning_content'] = visible(entry['reasoning_content']);
        } else if (!trace && entry['type'] == 'reasoning') {
          entry.remove('encrypted_content');
          entry.remove('id');
        }
      }
      return jsonEncode(data);
    } on FormatException {
      return value;
    }
  }

  /// 只存输出顺序、进度和思考项。正文按长度切分，调用来自校验过的工具轨迹。
  static String pack(List<Data> items) => jsonEncode([
    for (final item in items)
      switch (item['type']) {
        'function_call' => null,
        'reasoning' => item,
        _ =>
          item['phase'] == 'commentary'
              ? item['content']
              : [item['phase'], (item['content'] as String).length],
      },
  ]);

  static List<Data>? unpack(String layout, String body, List calls) {
    final Object? parts;
    try {
      parts = jsonDecode(layout);
    } on FormatException {
      return null;
    }
    if (parts is! List || parts.isEmpty) return null;
    final result = <Data>[];
    int next = 0, start = 0;
    for (final part in parts) {
      switch (part) {
        case null:
          if (next >= calls.length) return null;
          result.add(call(calls[next++]));
        case {
          'type': 'reasoning',
          'encrypted_content': final String opaque,
          'summary': final List summary,
        }:
          if (opaque.isEmpty ||
              !summary.every(
                (item) =>
                    item is Map &&
                    item['type'] == 'summary_text' &&
                    item['text'] is String,
              )) {
            return null;
          }
          result.add({
            'type': 'reasoning',
            if (part['id'] is String) 'id': part['id'],
            'summary': [
              for (final item in summary)
                {'type': 'summary_text', 'text': item['text']},
            ],
            'encrypted_content': opaque,
          });
        case final String progress:
          result.add({
            'type': 'message',
            'role': 'assistant',
            'content': progress,
            'phase': 'commentary',
          });
        case [final phase, final int length]:
          if ((phase != null && phase != 'final_answer') ||
              length <= 0 ||
              start + length > body.length) {
            return null;
          }
          result.add({
            'type': 'message',
            'role': 'assistant',
            'content': body.substring(start, start + length),
            if (phase != null) 'phase': phase,
          });
          start += length;
        default:
          return null;
      }
    }
    return start == body.length && next == calls.length ? result : null;
  }

  static Data call(Map call) => {
    'type': 'function_call',
    'call_id': call['id'],
    'name': call['function']['name'],
    'arguments': call['function']['arguments'],
  };
}
