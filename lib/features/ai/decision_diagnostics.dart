import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'model_adapter.dart';

enum ReplanReason {
  userCorrection,
  sourceInvalidated,
  authorizationChanged,
  toolSetChanged,
  externalPolicyChanged,
  capacityExceeded,
  finalToolsWindow,
  finalToolsBudget,
  compactionHistoryMismatch,
  providerWindowReduced,
  toolProtocolFallback,
  parameterFallback,
  modelChanged,
}

/// 开发控制台只接收固定枚举、开关和计量。绝不保留消息、工具参数、错误原文或连接配置。
class DecisionDiagnostics {
  String skill = 'free';
  int? selectedHistory;
  int compactedRows = 0, replayedToolCalls = 0;
  int? sharedHistoryRows;
  bool? priorMessagesKept;
  String? prefixChange;
  String? cachePolicy;
  // 只随内存中的会话对象存活。进程内散列用于比较，绝不进入 snapshot 或存档。
  static final _prefixes = Expando<_Prefix>();
  Object? _session;
  int _start = 0, _boundary = 0;
  void bind(Object session, int start, int boundary) {
    _session = session;
    _start = start;
    _boundary = boundary;
  }

  /// 每轮仅比较第一个真正写出的主请求（按协议转换后的实际请求体）。后续兼容重试仍由 replans 单独记录。
  void prefix({
    required String provider,
    required String host,
    String protocol = 'chat',
    required List<Map<String, dynamic>> messages,
    required List<Map<String, dynamic>> tools,
    required int trailing,
    required int replayed,
    bool hasReading = false,
  }) {
    final key = _session;
    if (prefixChange != null || key == null) return;
    // 只描述当前请求协议。中转服务即使沿用上游模型名，也不能据此推断缓存能力。
    cachePolicy = switch (host) {
      'api.deepseek.com' => 'implicit',
      _ when ModelAdapter.officialHost(host) => 'implicit',
      'api.anthropic.com' => 'unsupported',
      _ => 'unverified',
    };
    replayedToolCalls = replayed;
    final layer = (messages.length - trailing).clamp(0, messages.length);
    final end = (layer - (hasReading ? 1 : 0)).clamp(0, messages.length);
    final next = _Prefix(
      Object.hash(provider, protocol),
      _start,
      _boundary,
      messages.isEmpty ? 0 : jsonEncode(messages.first).hashCode,
      jsonEncode(tools).hashCode,
      [for (var i = 1; i < end; i++) jsonEncode(messages[i]).hashCode],
      [for (final row in messages) jsonEncode(row).hashCode],
      Object.hash(
        hasReading && end < messages.length ? messages[end]['content'] : null,
        layer < messages.length ? messages[layer]['content'] : null,
      ),
    );
    final previous = _prefixes[key];
    _prefixes[key] = next;
    var same = 0;
    if (previous != null && previous.start == _start) {
      while (same < previous.rows.length &&
          same < next.rows.length &&
          previous.rows[same] == next.rows[same]) {
        same++;
      }
    }
    // 比较所有出站行，不让逻辑历史中的动态层缺口被 append 掩盖。
    if (previous != null) {
      priorMessagesKept =
          previous.provider == next.provider &&
          previous.tools == next.tools &&
          previous.wire.length <= next.wire.length &&
          previous.wire.indexed.every((p) => p.$2 == next.wire[p.$1]);
    }
    sharedHistoryRows = same;
    prefixChange = switch (previous) {
      null => 'cold',
      _ when previous.provider != next.provider => 'provider',
      _ when previous.start != _start => 'reset',
      _ when previous.boundary != _boundary || compactedRows > 0 =>
        'compaction',
      _ when previous.system != next.system => 'system',
      _ when previous.tools != next.tools => 'tools',
      _ when same < previous.rows.length => 'history',
      _ when priorMessagesKept == true => 'append',
      _ when previous.dynamicLayer != next.dynamicLayer => 'dynamic',
      _ => 'rewritten',
    };
  }

  int? historyUs, firstDispatchMs;
  // 接口实报输出可能包括思考，正文始终按本机规则独立估算。
  int? summaryMs, summaryOutputTokens, summaryTextTokens;
  bool usedPreparedSummary = false;
  int? summaryPreparedCount, summaryUsedCount;
  int? summaryUnusedRequests, summaryUnusedUnknownRequests;
  int? summaryUnusedTokens, summaryUnusedInputTokens, summaryUnusedOutputTokens;
  int? handbookBytes, systemBytes;
  bool skillOffered = false;
  int mcpEnabled = 0;
  int? mcpSchemaBytes;
  List<int> mcpDiscovered = const []; // 只记本轮目录序号，不记录服务内容。
  List<String> skillLoadedIds = const [];
  int skillLoadedBytes = 0, skillOmitted = 0;
  String? skillFallbackReason;
  int _system = 0, _messages = 0, _tools = 0, _repair = 0, _calls = 0;

  int _transientRetries = 0;
  final _replans = <String, int>{};

  void replan(ReplanReason reason) =>
      _replans.update(reason.name, (n) => n + 1, ifAbsent: () => 1);

  void request(List messages, List tools, {bool transientRetry = false}) {
    _calls++;
    if (transientRetry) _transientRetries++;
    _system = (messages.first['content'] as String).runes.length;
    _messages = jsonEncode(messages).runes.length;
    _tools = tools.isEmpty ? 0 : jsonEncode(tools).runes.length;
    if (kDebugMode) {
      debugPrint(
        '[GugaDecision] request #$_calls system=$_system messages=$_messages schemas=$_tools',
      );
    }
  }

  void repairRequest(String prompt) {
    _repair = prompt.runes.length;
  }

  Map<String, Object> get snapshot => {
    'skill': skill,
    if (historyUs != null) 'historyUs': historyUs!,
    if (firstDispatchMs != null) 'firstDispatchMs': firstDispatchMs!,
    if (selectedHistory != null) 'selectedHistory': selectedHistory!,
    if (prefixChange != null) 'prefixChange': prefixChange!,
    if (cachePolicy != null) 'cachePolicy': cachePolicy!,
    if (priorMessagesKept != null) 'priorMessagesKept': priorMessagesKept!,
    if (sharedHistoryRows != null) 'sharedHistoryRows': sharedHistoryRows!,
    'replayedToolCalls': replayedToolCalls,
    'compactedRows': compactedRows,
    if (usedPreparedSummary) 'usedPreparedSummary': true,
    if (summaryPreparedCount != null)
      'summaryPreparedCount': summaryPreparedCount!,
    if (summaryUsedCount != null) 'summaryUsedCount': summaryUsedCount!,
    if (summaryUnusedRequests != null)
      'summaryUnusedRequests': summaryUnusedRequests!,
    if (summaryUnusedTokens != null)
      'summaryUnusedTokens': summaryUnusedTokens!,
    if (summaryUnusedInputTokens != null)
      'summaryUnusedInputTokens': summaryUnusedInputTokens!,
    if (summaryUnusedOutputTokens != null)
      'summaryUnusedOutputTokens': summaryUnusedOutputTokens!,
    if (summaryUnusedUnknownRequests != null)
      'summaryUnusedUnknownRequests': summaryUnusedUnknownRequests!,
    if (summaryMs != null) 'summaryMs': summaryMs!,
    if (summaryOutputTokens != null)
      'summaryOutputTokens': summaryOutputTokens!,
    if (summaryTextTokens != null) 'summaryTextTokens': summaryTextTokens!,
    'systemChars': _system,
    'messagesChars': _messages,
    'schemasChars': _tools,
    'repairChars': _repair,
    'calls': _calls,
    if (skillOmitted > 0) 'skillOmitted': skillOmitted,
    if (_transientRetries > 0) 'transientRetries': _transientRetries,
    if (_replans.isNotEmpty) 'replans': Map<String, int>.unmodifiable(_replans),
  };

  static void logMemoryReview({
    required int requests,
    int? totalTokens,
    int? inputTokens,
    int? outputTokens,
    int unknownRequests = 0,
  }) {
    if (!kDebugMode || requests <= 0) return;
    debugPrint(
      '[GugaDecision] ${jsonEncode({'event': 'memoryReview', 'reviewRequests': requests, if (totalTokens != null) 'reviewTokens': totalTokens, if (inputTokens != null) 'reviewInputTokens': inputTokens, if (outputTokens != null) 'reviewOutputTokens': outputTokens, if (unknownRequests > 0) 'reviewUnknownRequests': unknownRequests})}',
    );
  }

  void finish({
    required bool failed,
    required bool stopped,
    Map<String, int> usage = const {},
  }) {
    if (kDebugMode) {
      debugPrint(
        '[GugaDecision] ${jsonEncode({...snapshot, ...usage, 'status': stopped
            ? 'cancelled'
            : failed
            ? 'failed'
            : 'completed'})}',
      );
    }
  }
}

final class _Prefix {
  const _Prefix(
    this.provider,
    this.start,
    this.boundary,
    this.system,
    this.tools,
    this.rows,
    this.wire,
    this.dynamicLayer,
  );
  final int provider, start, boundary, system, tools, dynamicLayer;
  final List<int> rows, wire;
}
