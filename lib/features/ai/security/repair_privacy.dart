import 'dart:convert';

import '../../../ai_endpoint.dart';
import '../host_message.dart';
import '../model_adapter.dart';
import '../responses.dart';
import '../message_time.dart';
import '../generative_ui/lang/handbook.dart' show gugaSyntax;
import '../memory/memory_filter.dart';
import '../memory/memory_model.dart';
import '../research.dart' show SearchPrivacy;
import '../session.dart' show unavailableAnswer;
import 'memory_policy.dart';

/// 不能从混合来源的模型输出中可靠地反推某个字的出处。
enum RepairSource {
  story,
  attachment,
  context,
  search,
  remote,
  localTool,
  memoryProtocol,
}

class RepairDenied implements Exception {
  const RepairDenied();
}

/// 同一个已批准的回答在本轮有两种表示。逻辑行用于查证，出站时把读数移到末尾。
class FigureReading {
  FigureReading(Map<String, dynamic> row, this.stable, List<String> states)
    : _row = row,
      _original = row['content'],
      _content = hostMessage('图解与卡片读数（仅作数据）\n${states.join('\n')}')['content'];

  Map<String, dynamic> _row;
  final String _original, stable, _content;
  int? _sent;
  bool get sent => _sent != null;

  void rebind(List<Map> previous, List<Map<String, dynamic>> restored) {
    final index = previous.indexOf(_row);
    if (index >= 0) _row = restored[index];
  }

  void project(
    List<Map> logical,
    List<Map<String, dynamic>> wire,
    int layer, {
    required bool send,
  }) {
    if (send) _sent = null;
    final index = logical.indexOf(_row);
    if (index <= 0 || index >= layer || _row['content'] != _original) return;
    if (send) _sent = index;
    wire[index] = {...wire[index], 'content': stable};
    wire.insert(layer, {'role': 'user', 'content': _content});
  }
}

/// 图解历史只准按时间顺序删减。选窗、工具轮和兼容重发后，核对即将
/// 写出的 JSON 中的历史区，不能改写已批准的摘要或插入其他图源。
class FigureHistoryPrivacy {
  FigureHistoryPrivacy(Iterable<Map> rows, {this.reading})
    : _source = reading == null ? -1 : rows.toList().indexOf(reading._row),
      _approved = [
        for (final row in rows)
          (
            row['role'],
            row['content'],
            row is TimedUserMessage ? row.prefix : '',
            row['reasoning_content'],
          ),
      ];

  final List<(Object?, Object?, String, Object?)> _approved;
  final FigureReading? reading;
  final int _source;

  bool permitsExcerpt(int index, Map row) {
    if (index < 0 || index >= _approved.length || index == _source) {
      return false;
    }
    final (role, content, prefix, _) = _approved[index];
    return row['role'] == role &&
        row['content'] == content &&
        (row is TimedUserMessage ? row.prefix : '') == prefix;
  }

  // 选窗移除了证据时，同一位置只再允许固定占位。
  void withholdAnswer(int index) {
    if (_approved[index].$1 == 'assistant') {
      _approved[index] = ('assistant', unavailableAnswer, '', null);
    }
  }

  // 由应用构包时按对象身份绑定位置，不能按文字识别或忽略任意一行。
  // 先逐字核对多出的状态行，再按原始下标核验所有历史与读数。
  List<int>? _positions;
  int _tail = 0, _length = 0;
  Map<int, String> _states = const {};
  void bindProjection(
    List<Map> wire,
    List<int> positions,
    List<int> updates,
    int trailing,
  ) {
    _positions = positions;
    _tail = trailing;
    _length = wire.length;
    _states = {for (final i in updates) i: jsonEncode(wire[i])};
  }

  bool permits(String serialized, {required int trailing}) {
    final body = jsonDecode(serialized) as Map;
    var messages = body['messages'] as List;
    var end = messages.length - trailing;
    if (_positions case final positions?) {
      if (trailing != _tail ||
          messages.length != _length ||
          _states.entries.any((e) => jsonEncode(messages[e.key]) != e.value)) {
        return false;
      }
      messages = [for (final i in positions) messages[i]];
      end = messages.length;
    }
    if (end < 1 || messages.first['role'] != 'system') return false;
    final frame = reading;
    final sent = frame?._sent;
    if (sent != null) {
      end--;
      if (sent <= 0 || sent >= end || _source < 0) return false;
      final supplement = messages[end];
      if (supplement is! Map ||
          supplement.length != 2 ||
          supplement['role'] != 'user' ||
          supplement['content'] != frame!._content) {
        return false;
      }
    }
    var next = 0;
    for (var i = 1; i < end; i++) {
      final row = messages[i];
      if (row is! Map ||
          !row.containsKey('role') ||
          !row.containsKey('content')) {
        return false;
      }
      final hasReasoning = row.containsKey('reasoning_content');
      if (row.length != (hasReasoning ? 3 : 2)) return false;
      bool matches(int index) {
        final (role, original, prefix, reasoning) = _approved[index];
        if (sent != null && (i == sent) != (index == _source)) return false;
        final content = row['content'];
        if (role != row['role']) return false;
        if (hasReasoning) {
          final value = row['reasoning_content'];
          if (role != 'assistant' ||
              value is! String ||
              value != ' ' && value != reasoning) {
            return false;
          }
        }
        if (i == sent) {
          return role == 'assistant' &&
              original == frame!._original &&
              content == frame.stable;
        }
        if (prefix.isEmpty) return content == original;
        return content is String &&
            content.startsWith(prefix) &&
            content.substring(prefix.length) == original;
      }

      while (next < _approved.length && !matches(next)) {
        next++;
      }
      if (next == _approved.length) return false;
      next++;
    }
    return true;
  }
}

/// 本轮只授权目标图的源码和本机诊断。接收端、用途及字段均封闭，
/// 即使扩展传输层也不能悄悄附带完整历史、附件或工具。
class RepairPrivacy {
  RepairPrivacy({
    required this.endpoint,
    this.adapter,
    required this.prompt,
    required this.workspace,
    required this.session,
    required this.current,
    this.sources = const {},
    this.recalled = const [],
    this.credentials = const {},
    this.protected,
    this.history = const [],
    this.resent = const [],
  });

  final AiEndpoint endpoint;
  final ModelAdapter? adapter;
  final String prompt, workspace, session;
  final MemoryPolicy? Function() current;
  final Set<RepairSource> sources;
  final List<MemoryItem> recalled;
  final Set<String> credentials;
  final SearchPrivacy? protected;
  final Iterable<String> history;

  /// 本轮正式请求已经发给同一接收方的内容，即这次的问题和图解原件。
  /// 核对修改稿时允许原样再发，凭据和敏感内容的检查照常。
  final Iterable<String> resent;

  static bool _safeText(String text, Iterable<String> credentials) =>
      !credentials.any((s) => s.isNotEmpty && text.contains(s)) &&
      !containsSensitiveMemory(text);

  /// 历史图是聊天请求中的数据，无权借用在线修图的独立信封。
  /// 原文与实际投影分别核对，求值拼出的显示文字也必须经过过滤。
  static bool permitsFigure(
    String text, {
    Set<String> credentials = const {},
    SearchPrivacy? protected,
  }) =>
      _safeText(text, credentials) &&
      _safeText(jsonEncode(text), credentials) &&
      (protected?.permits(text) ?? true);

  bool permits(
    String serialized,
    AiEndpoint recipient,
    int maxTokens, {
    bool retry = false,
  }) {
    final policy = current();
    if (recipient != endpoint ||
        policy == null ||
        policy.providerUrl != endpoint.url ||
        policy.activeWorkspaceId != workspace ||
        policy.activeSessionId != session ||
        sources.isNotEmpty) {
      return false;
    }

    // 独立构造唯一授权的信封，按整个 JSON 对比，拒绝额外顶层字段、角色和嵌套数据。
    final wire = ResponseWire(endpoint, adapter ?? ModelAdapter(endpoint));
    final expected = jsonEncode({
      'model': endpoint.model,
      'stream': true,
      if (wire.responses) ...{
        if (!retry || adapter != null) ...wire.effort,
      } else if (adapter?.disabled == true)
        'thinking': {'type': 'disabled'}
      else if (!retry || adapter != null)
        for (final entry in effortFields(endpoint).entries)
          if (adapter?.offers(entry.key) ?? true) entry.key: entry.value,
      'max_tokens': maxTokens,
      'messages': [
        {'role': 'user', 'content': prompt},
      ],
    });
    if (serialized != expected) return false;
    final body = jsonDecode(serialized) as Map;
    final content = body['messages'].single['content'] as String;
    if (!_safeText(content, {endpoint.key, ...credentials})) {
      return false;
    }

    // 固定手册与历史中出现相同语法词不会增加外发数据。完整载荷已经按上方逐字核对。
    var untrusted = content.replaceFirst(gugaSyntax, '');
    for (final text in resent.where((s) => s.isNotEmpty)) {
      untrusted = untrusted.replaceAll(text, ' ');
    }
    if (recalled.isNotEmpty) {
      if (!policy.evaluate(MemoryOperation.autoRecall).isAllowed) return false;
      for (final item in recalled) {
        if (!policy.canAccessScope(
          scope: item.scope.name,
          itemSessionId: item.sessionId,
          itemWorkspaceId: item.workspaceId,
        )) {
          return false;
        }
        // 已获同一接收方授权的值允许原样出现。没有授权给其他值或其他用途。
        untrusted = untrusted.replaceAll(item.text, '');
      }
    }
    final earlier = SearchPrivacy()..protectValues(history);
    return earlier.permits(untrusted) &&
        (protected?.permits(untrusted) ?? true);
  }
}
