import 'dart:convert';

import 'completion.dart' show Completion;
import 'model_adapter.dart';
import 'session.dart' show Data, StateUpdate;

/// 一次输出可能有多条 reasoning，但接口只报告一次总用量。密文独立于
/// 可读布局和工具轨迹，布局中的指纹把每组密文和用量绑定到原来的位置。
final class ResponseCiphers {
  static const segmentLimit = 64 * 1024;
  static const turnLimit = 256 * 1024;
  static const sessionLimit = 512 * 1024;
  static const _trimTarget = sessionLimit ~/ 2;

  final Data blocks = {};
  int _bytes = 0;

  static List<String> values(List<Data> items) => [
    for (final item in items)
      if (item['type'] == 'reasoning') item['encrypted_content'] as String,
  ];

  // 每条都有约 2300 字符的固定开销，剩余部分实测约 10–16 字符/token。
  static int estimate(Iterable<String> values) => values.fold(
    0,
    (total, s) => total + (s.length <= 2300 ? 1 : (s.length - 2300 + 11) ~/ 12),
  );

  static int? _size(List values) {
    var size = 0;
    for (final value in values) {
      if (value is! String ||
          value.isEmpty ||
          value.length > segmentLimit - size) {
        return null;
      }
      size += utf8.encode(value).length;
      if (size > segmentLimit) return null;
    }
    return size;
  }

  String? add(List<String> values, int tokens) {
    if (values.isEmpty) return null;
    final size = _size(values);
    if (size == null || _bytes + size > turnLimit) return null;
    final block = [tokens, values];
    final key = StateUpdate.digest(block);
    blocks[key] = block;
    _bytes += size;
    return key;
  }

  String detachLegacy(String layout) {
    final parts = jsonDecode(layout);
    if (parts is! List) throw const FormatException();
    final steps = parts.whereType<Data>().where(
      (p) => p['type'] == 'reasoning',
    );
    final values = steps
        .map((p) => p['encrypted_content'])
        .whereType<String>()
        .toList();
    if (values.isEmpty) return layout;
    if (values.length != steps.length) throw const FormatException();
    final ref = add(values, estimate(values));
    if (ref == null) throw const FormatException();
    for (final step in steps) {
      step
        ..remove('encrypted_content')
        ..['ref'] = ref;
    }
    return jsonEncode(parts);
  }

  static int? size(Object? blocks) {
    // 32 行轨迹最多容纳 16 次工具往返，另有最后一次输出。
    if (blocks is! Data || blocks.isEmpty || blocks.length > 17) return null;
    var bytes = 0;
    for (final entry in blocks.entries) {
      if (entry.value case [
        final int tokens,
        final List values,
      ] when entry.key.length == 44 && tokens >= 0 && values.isNotEmpty) {
        final length = _size(values);
        if (length == null || bytes + length > turnLimit) return null;
        bytes += length;
      } else {
        return null;
      }
    }
    return bytes;
  }

  // 旧档仍可读取内嵌密文。新档只删除密文表，保留已绑定的问答与工具顺序。
  static bool trim(List<Data> messages, int from) {
    var changed = false;
    var total = 0;
    int? trimThrough;
    void dropCiphers(int i, Data replay) {
      messages[i] = {
        ...messages[i],
        'replay': Data.of(replay)..remove('encrypted'),
      };
      changed = true;
    }

    for (var i = messages.length - 1; i >= 0; i--) {
      final row = messages[i];
      final replay = row['replay'];
      if (replay is! Data || replay['responses'] == null) continue;
      if (i < from) {
        messages[i] = Data.of(row)..remove('replay');
        changed = true;
      } else if (replay.containsKey('encrypted')) {
        final bytes = size(replay['encrypted']);
        if (bytes == null) {
          dropCiphers(i, replay);
          continue;
        }
        total += bytes;
        // 先记下最近 256 KiB 的边界，只有总量超过 512 KiB 才整批释放旧轮。
        if (total > _trimTarget) trimThrough ??= i;
      }
    }
    if (total > sessionLimit && trimThrough != null) {
      for (var i = from; i <= trimThrough; i++) {
        final replay = messages[i]['replay'];
        if (replay is Data &&
            replay['responses'] != null &&
            replay.containsKey('encrypted')) {
          dropCiphers(i, replay);
        }
      }
    }
    return changed;
  }
}

/// 只在同一次发送的已授权副本上识别这种布局。普通历史中的字符串即使
/// 恰好是合法 JSON，也不能借此生成原生调用、插入指令或跨协议带出密文。
final class ResponsesReplay {
  // 独立于 Completion 的正文、摘要和普通工具历史，仅在正式交付时取出一次。
  static final _pending =
      Expando<({String text, List<Data> tools, Data encrypted})>();
  static void stage(
    Completion answer,
    String text,
    List<Data> tools,
    Data encrypted,
  ) {
    _pending[answer] = (text: text, tools: tools, encrypted: encrypted);
  }

  static ({String text, List<Data> tools, Data encrypted})? take(
    Completion answer,
  ) {
    final value = _pending[answer];
    _pending[answer] = null;
    return value;
  }

  static final _authorized = Expando<Map<String, Data>>();
  static final _rejected = Expando<bool>();
  static final _retired = Expando<Set<Data>>();

  static void retire(ModelAdapter adapter, Data replay) {
    if (replay['encrypted'] != null) {
      (_retired[adapter] ??= Set.identity()).add(replay);
    }
  }

  // 出站按布局查原件。裁掉的引用必须同时从投影移除，否则重复输出的
  // 另一轮可能用相同的布局键把密文补回来。存档原布局仍用于核实问答绑定。
  static String project(String layout, Map replay) {
    if (!layout.contains('"ref"')) return layout;
    try {
      final parts = jsonDecode(layout);
      if (parts is! List) return layout;
      final before = parts.length;
      parts.removeWhere(
        (part) =>
            part is Map &&
            part['type'] == 'reasoning' &&
            replay['encrypted']?[part['ref']] == null,
      );
      return parts.length == before ? layout : jsonEncode(parts);
    } on FormatException {
      return layout;
    }
  }

  static void authorize(
    ModelAdapter adapter,
    Data replay,
    String layout,
    List<Data> steps,
  ) {
    final permitted = _authorized[adapter] ??= {};
    permitted[layout] = replay;
    for (final step in steps) {
      if (step['role'] == 'assistant') {
        final projected = project(step['reasoning_content'], replay);
        step['reasoning_content'] = projected;
        permitted[projected] = replay;
      }
    }
  }

  static Data? source(ModelAdapter adapter, Object? layout) =>
      _authorized[adapter]?[layout];

  // 布局已计入普通消息的估算，只补一份密文的思考用量。
  static int extra(String layout, Map replay) {
    if (replay['encrypted'] == null || !layout.contains('"ref"')) return 0;
    try {
      final parts = jsonDecode(layout);
      if (parts is! List) return 0;
      for (final part in parts.whereType<Map>()) {
        if (part['type'] != 'reasoning') continue;
        if (part['ref'] case final String ref) {
          return replay['encrypted']?[ref]?[0] as int? ?? 0;
        }
      }
      return 0;
    } on FormatException {
      return 0;
    }
  }

  static int rowExtra(ModelAdapter adapter, Data row) {
    final layout = row['reasoning_content'];
    if (layout is! String) return 0;
    final replay = source(adapter, layout);
    return replay == null ? 0 : extra(layout, replay);
  }

  static int turnExtra(Data replay) {
    if (replay['encrypted'] == null) return 0;
    var total = extra(replay['text'], replay);
    final events = replay['trace']?['events'];
    if (events is String) {
      try {
        final rows = jsonDecode(events);
        if (rows is List) {
          for (final row in rows.whereType<Map>()) {
            if (row['reasoning_content'] case final String layout) {
              total += extra(layout, replay);
            }
          }
        }
      } on FormatException {
        // 残缺轨迹由还原校验拒绝。
      }
    }
    return total;
  }

  static void reject(Iterable<Data> sources) {
    for (final replay in sources) {
      _rejected[replay] = true;
    }
  }

  // 等最后一次授权检查结束再从原会话清理，重发期间仍可核实调用与结果的配对。
  static void prune(Iterable<Data> messages, ModelAdapter? adapter) {
    final retired = adapter == null ? null : _retired[adapter];
    for (final row in messages) {
      final replay = row['replay'];
      if (replay is! Data) continue;
      if (_rejected[replay] == true || retired?.contains(replay) == true) {
        row['replay'] = Data.of(replay)..remove('encrypted');
      }
    }
    retired?.clear();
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
          entry.remove('ref');
          entry.remove('id');
        }
      }
      return jsonEncode(data);
    } on FormatException {
      return value;
    }
  }

  /// 只存输出顺序、进度和思考项。正文按长度切分，调用来自校验过的工具轨迹。
  static String pack(List<Data> items, String? ref) => jsonEncode([
    for (final item in items)
      if (item['type'] != 'reasoning' || ref != null)
        switch (item['type']) {
          'function_call' => null,
          'reasoning' => {...item, 'ref': ref}..remove('encrypted_content'),
          _ =>
            item['phase'] == 'commentary'
                ? item['content']
                : [item['phase'], (item['content'] as String).length],
        },
  ]);

  static List<Data>? unpack(
    String layout,
    String body,
    List calls, {
    Data? encrypted,
  }) {
    final Object? parts;
    try {
      parts = jsonDecode(layout);
    } on FormatException {
      return null;
    }
    if (parts is! List || parts.isEmpty) return null;
    final result = <Data>[];
    int next = 0, start = 0, cipher = 0;
    List? values;
    for (final part in parts) {
      switch (part) {
        case null:
          if (next >= calls.length) return null;
          result.add(call(calls[next++]));
        case {
          'type': 'reasoning',
          'summary': final List summary,
          'ref': final String ref,
        }:
          final block = encrypted?[ref];
          if (block == null) continue;
          if (values == null) {
            if (StateUpdate.digest(block) != ref) continue;
            values = block[1] as List;
          }
          final opaque = values.elementAtOrNull(cipher++);
          if (opaque is! String ||
              opaque.isEmpty ||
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
