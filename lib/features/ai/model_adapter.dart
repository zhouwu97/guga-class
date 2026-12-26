import 'dart:convert';
import 'dart:math' as math;

import 'package:cryptography/dart.dart';

import '../../ai_endpoint.dart';
import 'reply_intent.dart';
import 'report.dart';

enum ReasoningHistory {
  normal,
  fill,
  omit,
  responses;

  bool get replay => this == fill || this == responses;
}

/// 本轮只持有白名单字段。索引包括兼容网关的路径，不包括密钥或会话。
class ModelAdapter {
  ModelAdapter(AiEndpoint endpoint, {Object? saved, this.activity})
    : id = identity(endpoint),
      _official = officialHost(Uri.parse(endpoint.url.trim()).host),
      _initial = effortFields(endpoint) {
    if (saved is! Map) return;
    for (final key in const [
      ..._flags,
      'responses',
      'responseSummary',
      'responseEffort',
      'reasoning_content',
      'reasoningSpace',
    ]) {
      // 旧记录可能把通用请求错误当成了参数拒绝。
      if (key == 'thinking' &&
          saved[key] == false &&
          saved['thinkingRejected'] != true) {
        continue;
      }
      if (saved[key] case final bool value) _profile[key] = value;
    }
    for (final key in _numbers) {
      if (saved[key] case final int n when n >= 0) _profile[key] = n;
    }
    final feedback = savedFeedback(saved);
    if (feedback != 0) _profile['feedbackWindow'] = feedback;
  }

  static String identity(AiEndpoint e) => base64Url.encode(
    const DartSha256()
        .hashSync(
          utf8.encode(
            jsonEncode([chatCompletionsUri(e.url).toString(), e.model]),
          ),
        )
        .bytes,
  );

  static const _flags = [
    'reasoning_effort',
    'thinking',
    'stream_options',
    'tool_choice',
    'max_tokens',
  ];
  static const _numbers = [
    'toolAttempts',
    'toolSuccesses',
    'firstMs',
    'turnMs',
    'reportedWindow',
    'verifiedWindow',
    'windowRevision',
    'truncatedOutput',
  ];
  final String id;
  final Map<String, dynamic> _initial;
  final void Function(String)? activity;
  final _profile = <String, Object>{};
  final metrics = <String, int>{};
  bool _clearedRejection = false;
  bool get shouldRemember => _profile.isNotEmpty || _clearedRejection;
  Map<String, Object> get snapshot => Map.unmodifiable({
    ..._profile,
    if (_profile['thinking'] == false) 'thinkingRejected': true,
  });
  int? firstContentMs;

  static bool officialHost(String host) =>
      host == 'api.openai.com' || host.endsWith('.api.openai.com');

  final bool _official;
  bool get usesResponses => _official || _profile['responses'] == true;
  void confirmResponses() => _profile['responses'] = true;

  void rejectResponseSummary() {
    _profile['responseSummary'] = false;
    activity?.call('接口不提供思考摘要，略过摘要后重试');
  }

  void responseConnectionAccepted() {
    if (_profile['responseEffort'] == false) _profile['responseEffort'] = true;
  }

  void rejectResponseEffort() {
    _profile['responseEffort'] = false;
    activity?.call('接口拒绝 reasoning.effort，去掉后重试');
  }

  bool offers(String field) => _profile[field] != false;
  // 接口接受过 max_tokens 只说明它识别该字段。只有未带上限的回答被截断，
  // 才记录该接口和型号实际遇到的限制。预留包括推理在内的输出空间。
  void defaultTruncated(int tokens) {
    _profile['truncatedOutput'] = tokens;
  }

  int? raisedOutput(int room) {
    if (!offers('max_tokens')) return null;
    final target = math.min(32000, room);
    final prior = _profile['truncatedOutput'] as int?;
    return prior != null && prior < target ? target : null;
  }

  bool _disabled = false;
  bool get disabled => _disabled;
  Map<String, dynamic> get effort => _disabled
      ? const {
          'thinking': {'type': 'disabled'},
        }
      : {
          for (final entry in _initial.entries)
            if (offers(entry.key)) entry.key: entry.value,
        };

  ReasoningHistory get reasoningHistory {
    if (usesResponses) return ReasoningHistory.responses;
    if (_disabled) return ReasoningHistory.normal;
    if (_profile['reasoning_content'] == false) return ReasoningHistory.omit;
    if (_profile['reasoning_content'] == true ||
        effort['thinking']?['type'] == 'enabled') {
      return ReasoningHistory.fill;
    }
    return ReasoningHistory.normal;
  }

  bool get rejectsSpace =>
      !usesResponses && _profile['reasoningSpace'] == false;

  void disableThinking() {
    _disabled = true;
    activity?.call('历史缺少思考内容，本次关闭思考');
  }

  void connectionAccepted() {
    // 清掉最后一条拒绝记录时也要把空画像写回。
    _clearedRejection = rejectsSpace || _profile['reasoning_content'] == false;
    _profile.remove('reasoningSpace');
    if (_profile['reasoning_content'] == false) {
      _profile.remove('reasoning_content');
    }
  }

  static const historyError = '接口要求带回历史思考内容，这段对话无法继续，请新建对话或更换模型';

  void rejectHistory(
    String detail,
    Set<ReasoningHistory> tried, {
    required bool padded,
  }) {
    final current = reasoningHistory;
    tried.add(current);
    final unsupported = rejectsParameter(detail);
    final next = unsupported ? ReasoningHistory.omit : ReasoningHistory.fill;
    if (!unsupported && current == ReasoningHistory.fill) {
      _profile['reasoning_content'] = true;
      if (padded) _profile['reasoningSpace'] = false;
      disableThinking();
      return;
    }
    if (tried.contains(next)) throw const AiEndpointException(historyError);
    _profile['reasoning_content'] = !unsupported;
    activity?.call(
      unsupported
          ? '接口不接受 reasoning_content，去掉后重试'
          : '接口要求 reasoning_content，补齐后重试',
    );
  }

  void _count(String key) =>
      metrics.update(key, (n) => n + 1, ifAbsent: () => 1);

  /// 仅记录实际写入的参数。Responses 的 reasoning.effort 与聊天字段分开。
  void sent(Map<String, dynamic> fields, {bool responses = false}) {
    final level = fields['reasoning_effort'];
    final thought = fields.containsKey('thinking');
    final detail = [
      if (level != null)
        "${responses ? 'reasoning.effort' : 'reasoning_effort'}=$level",
      if (thought) 'thinking.type=${fields['thinking']['type']}',
      if (level == null && !thought) '未发送思考参数',
    ];
    final skipped = [
      if (!responses)
        for (final key in _initial.keys)
          if (!offers(key)) key,
    ];
    final observed = !responses && _initial.keys.any(_profile.containsKey);
    final source = skipped.isNotEmpty
        ? '已观测接口拒绝，略过 ${skipped.join("、")}'
        : observed
        ? '已观测接口接受'
        : '初始配置';
    _count('parameterRecords');
    _count(level == null ? 'withoutEffort' : 'effort_$level');
    if (thought) _count('withThinking');
    activity?.call(
      '请求 ${metrics["parameterRecords"]} · ${detail.join("，")}（$source）',
    );
  }

  void accepted(Map<String, dynamic> fields) {
    for (final key in _flags) {
      if (key == 'thinking' && fields[key]?['type'] == 'disabled') continue;
      if (fields.containsKey(key)) _profile[key] = true;
    }
  }

  /// 只在接口明确拒绝该字段时学习。优先采信结构化参数名，忽略错误里回显的其他字段。
  static String rejectionDetail(String body) {
    try {
      final data = jsonDecode(body);
      final error = data is Map ? data['error'] ?? data : data;
      if (error is String) return error.toLowerCase();
      if (error is Map) {
        final param = error['param'];
        if (param is String &&
            param.isNotEmpty &&
            !param.contains('reasoning_content')) {
          return 'unsupported ${param.toLowerCase()}';
        }
        final parts = [
          if (error['detail'] case final List issues)
            for (final issue in issues)
              if (issue case {'loc': final List loc})
                if (loc.whereType<String>().lastOrNull case final name?)
                  issue['type'] == 'extra_forbidden'
                      ? 'unsupported $name'
                      : '$name ${issue['type']} ${issue['msg']}',
        ];
        if (parts.isNotEmpty) return parts.join(' ').toLowerCase();
        return [
          param,
          error['code'],
          error['type'],
          error['message'],
          error['detail'],
        ].whereType<String>().join(' ').toLowerCase();
      }
      return '';
    } on FormatException {
      // 兼容纯文本错误。
    }
    return body.toLowerCase();
  }

  /// 不从超时、鉴权或无关的 4xx 猜测能力。不保存服务端错误原文。
  bool rejectEffort(int status, String body, {bool retry = true}) {
    final sent = effort;
    if (sent.isEmpty || status != 400 && status != 422) return false;
    body = rejectionDetail(body);
    if (_disabled ||
        body.contains('reasoning_content') ||
        !rejectsEffort(status, body)) {
      return false;
    }
    final thinking = RegExp(
      r'\bthinking\b',
      caseSensitive: false,
    ).hasMatch(body);
    final reasoning = RegExp(
      r'\breasoning(?:[_ ]effort)?\b',
      caseSensitive: false,
    ).hasMatch(body);
    var refused = false;
    for (final field in sent.keys) {
      if (field == 'thinking' ? !thinking : !reasoning) continue;
      _profile[field] = false;
      refused = true;
      if (retry) {
        fallback(field, '去掉该思考参数重试');
      } else {
        activity?.call('接口拒绝 $field，已记录，本次不重发');
      }
    }
    return refused;
  }

  void fallback(String field, String action) {
    if (_flags.contains(field)) _profile[field] = false;
    _count(switch (field) {
      'stream_options' => 'streamFallbacks',
      'max_tokens' => 'outputFallbacks',
      'tools' => 'toolFallbacks',
      'context' => 'contextFallbacks',
      _ => 'effortFallbacks',
    });
    activity?.call('接口拒绝 $field，$action');
  }

  void toolResult(bool success) {
    void add(String key) => _profile[key] = (_profile[key] as int? ?? 0) + 1;
    add('toolAttempts');
    if (success) add('toolSuccesses');
  }

  // 旧档的 reportedWindow 只说明接口报过错，不代表缩窗后成功收到了回复。
  static int savedFeedback(Object? record) => switch (record) {
    {'feedbackWindow': final int n} when n >= 1024 && n <= 10000000 => n,
    _ => 0,
  };

  int get feedbackWindow => savedFeedback(_profile);
  int? _pendingWindow;

  void reportedWindow(int limit) {
    _profile['reportedWindow'] = limit;
    _pendingWindow = limit;
  }

  void confirmWindow(int limit) {
    if (limit != _pendingWindow || limit < 1024 || limit > 10000000) return;
    _pendingWindow = null;
    if (feedbackWindow == 0 || limit < feedbackWindow) {
      _profile['feedbackWindow'] = limit;
    }
  }

  int get windowRevision => _profile['windowRevision'] as int? ?? 0;
  int get verifiedWindow => _profile['verifiedWindow'] as int? ?? 0;

  void verifyWindow(int limit, {bool rechecked = false}) {
    if (limit >= 1024 && limit <= 10000000) {
      if (rechecked) {
        _profile['windowRevision'] = windowRevision + 1;
        _profile.remove('feedbackWindow');
        _pendingWindow = null;
      }
      _profile['verifiedWindow'] = limit;
    } else {
      _profile.remove('verifiedWindow');
    }
  }

  /// 成功整轮的指数移动平均。兼容重试和工具轮都包含在首字与总耗时中。
  void completed({int? firstMs, required int turnMs}) {
    void sample(String key, int value) {
      final previous = _profile[key] as int?;
      _profile[key] = previous == null
          ? value
          : (3 * previous + value + 2) ~/ 4;
    }

    if (firstMs != null) sample('firstMs', firstMs);
    sample('turnMs', turnMs);
  }
}

/// 只读明确的交付形式、开放能力和本轮中间结果，不据题材分配权限。
class ModelPlan {
  ModelPlan(
    String question, {
    required bool tools,
    required bool research,
    required int ceiling,
    bool story = false,
  }) : steps = tools ? ceiling : 1 {
    final code =
        ReplyIntent.keepSvgCode(question) ||
        RegExp(
          r'(?:写|提供|给我|生成|输出|返回)(?:出|一份|一段|完整的?|可运行的?|\s)*(?:源?代码|程序)|\b(?:write|generate|return) (?:the |complete |working )*code\b',
          caseSensitive: false,
        ).hasMatch(question);
    final interactive =
        !ReplyIntent.declined(question) &&
        RegExp(
          r'(?:请|做|给我|用|提供|生成|展示|制作)(?:一个|一份|可|出|\s)*(?:交互|互动|可调)|\b(?:make|build|show|create) (?:an? )?interactive\b',
          caseSensitive: false,
        ).hasMatch(question);
    final multiple =
        research ||
        RegExp(
          r'(?:请|要|做|进行|分)(?:多步|分步|深入|多轮|多来源)(?:检索|研究|调查|查询|核对)|\b(?:research in depth|compare sources|multi-step research)\b',
          caseSensitive: false,
        ).hasMatch(question);
    // 多节图文报告沿用长输出档，不增加工具轮数或绕过用户的费用、输出与上下文限制。
    report = !story && !code && ReportWriting.requested(question);
    output = code || interactive || report
        ? 8192
        : multiple
        ? 6144
        : 4096;
  }

  late final bool report;
  int steps;
  late int output;
  void observe(int round) {
    if (round < 1) return;
    output = math.max(output, round == 1 ? 5120 : 6144);
  }
}
