import 'dart:convert';

import '../workspaces/workspace.dart' show LocalTerm, schoolToday;
import 'agent_runtime.dart';
import 'decision_diagnostics.dart';
import 'security/capabilities.dart';
import 'security/memory_policy.dart';
import 'session.dart';
import 'turn_access.dart';

enum ContextSource {
  courses('课程安排', 'get_schedule'),
  exams('考试安排', 'get_exams'),
  availability('空闲时段', 'find_free_time');

  const ContextSource(this.label, this.tool);
  final String label, tool;
}

typedef ApproveContext = Future<bool> Function(ContextRequest request);

/// 授权框只展示本轮输入里的原文和本机确定的范围。模型不能提供确认文案、
/// 数据接收方或自由格式的二次查询。请求没有写操作，也不能列出整个记忆库。
class ContextRequest {
  const ContextRequest._(this.source, this.basis, this.range);
  final ContextSource source;
  final String basis;
  final Map<String, String> range;
  String get title => '允许本次使用${source.label}？';
  String description(String host) {
    final scope = '${range["from"]} 至 ${range["to"]} 的${source.label}';
    return '你提到「$basis」。将查询$scope 并发送给 $host，仅用于本轮回答。取消后可继续一般讲解。';
  }

  static ContextRequest? parse(
    Data args,
    String question,
    Set<ContextSource> sources,
  ) {
    if (args.keys.any(
      (k) => !const {'source', 'basis', 'from', 'to'}.contains(k),
    )) {
      return null;
    }
    final source = sources.where((s) => s.name == args['source']).firstOrNull;
    final basis = args['basis'];
    if (source == null ||
        basis is! String ||
        basis.trim() != basis ||
        basis.length < 2 ||
        basis.length > 80 ||
        RegExp(
          r'[\x00-\x1f\x7f\u200b-\u200f\u202a-\u202e\u2066-\u2069]',
        ).hasMatch(basis) ||
        !question.contains(basis)) {
      return null;
    }
    String date(DateTime d) => d.toIso8601String().substring(0, 10);
    DateTime? day(Object? value) {
      if (value is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
        return null;
      }
      final parsed = DateTime.tryParse('${value}T00:00:00Z');
      return parsed != null && date(parsed) == value ? parsed : null;
    }

    final today = schoolToday();
    final start = args.containsKey('from')
        ? day(args['from'])
        : DateTime.utc(today.year, today.month, today.day);
    if (start == null) return null;
    final end = args.containsKey('to')
        ? day(args['to'])
        : start.add(const Duration(days: 6));
    if (end == null ||
        end.isBefore(start) ||
        end.difference(start).inDays > 30) {
      return null;
    }
    return ContextRequest._(
      source,
      basis,
      Map.unmodifiable({'from': date(start), 'to': date(end)}),
    );
  }
}

/// 没有直接开放私人数据的讲解仍能提出一次只读需求。只有当前用户明确
/// 批准后才执行对应的真实查询。拒绝或无效请求消耗机会，避免循环弹窗。
class ContextRequestTool {
  ContextRequestTool({
    required this.decision,
    required this.hostCapabilities,
    this.directTools = const {},
    required this.policy,
    this.currentPolicy,
    this.term,
    required this.approve,
    required this.active,
    required this.question,
    required this.query,
    required this.protect,
  });
  final TurnAccess decision;
  final AiCapabilityPolicy hostCapabilities;
  final Set<String> directTools;
  final MemoryPolicy policy;
  final MemoryPolicy? Function()? currentPolicy;
  final LocalTerm? term;
  final ApproveContext approve;
  final bool Function() active;
  final String question;
  final String Function(String tool, Data range) query;
  final void Function(String result) protect;
  bool _used = false;
  bool _read = false;
  bool get read => _read;
  static const name = 'request_context';
  Set<ContextSource> get _sources => _allowed(policy);
  Set<ContextSource> _allowed(MemoryPolicy policy) {
    if (!policy.builtinEnabled) {
      return const {};
    }
    return {
      if (!decision.contextualInput && !policy.incognito)
        for (final source in ContextSource.values)
          if (!directTools.contains(source.tool) &&
              decision.readTools.contains(source.tool) &&
              hostCapabilities.allowsTool(source.tool) &&
              policy.capabilities.allowsTool(source.tool))
            source,
    };
  }

  // 审批只供一次查询。发包复核只比对该来源，不调用工具、不再次申请。
  ContextSource? _source;
  bool Function()? _unchanged;
  bool _authorized(ContextSource source) {
    final live = currentPolicy == null ? policy : currentPolicy!();
    return live != null &&
        live.activeWorkspaceId == policy.activeWorkspaceId &&
        live.activeSessionId == policy.activeSessionId &&
        live.providerUrl == policy.providerUrl &&
        live.incognito == policy.incognito &&
        _allowed(live).contains(source);
  }

  ReplanReason? get invalidReason {
    final source = _source;
    if (source == null) return null;
    if (!_authorized(source)) return ReplanReason.authorizationChanged;
    return _unchanged?.call() == false ? ReplanReason.sourceInvalidated : null;
  }

  bool get available => !_used && active() && _sources.isNotEmpty;
  AgentTool get tool => AgentTool(
    toolSchema(
      name,
      '只有本轮用户明确需要结合个人情况、现有工具不足时，才申请一次只读查询。basis 必须逐字引用表达该需求的当轮原话，2 至 80 字。日期可选 YYYY-MM-DD，默认今天起 7 天，最长 31 天。拒绝或失败则仅给通用解释，不猜测个人情况。',
      {
        'source': {
          'type': 'string',
          'enum': [for (final s in _sources) s.name],
          'description': _sources.map((s) => '${s.name}=${s.label}').join('，'),
        },
        'basis': {'type': 'string'},
        'from': {'type': 'string'},
        'to': {'type': 'string'},
      },
      optional: const {'from', 'to'},
    ),
    contextRequestLabel,
    execute,
  );

  Future<String> execute(Data args) async {
    if (!available) return toolError('本轮没有可用的只读授权');
    _used = true;
    final request = ContextRequest.parse(args, question, _sources);
    if (request == null) return toolError('资料类别、用户原话或日期无效');
    if (!await approve(request) || !active() || !_authorized(request.source)) {
      return toolError('未获得本次授权，请只给一般讲解');
    }
    _read = true;
    if (term case final t?) {
      String version() => jsonEncode([
        if (request.source != ContextSource.exams) ...[
          t.start.toIso8601String(),
          t.weeks,
          t.starts,
          t.ends,
          for (final p in t.datedPeriods) p.data,
          for (final c in t.courses) c.toJson(),
          for (final o in t.overrides) o.toJson(),
        ],
        if (request.source != ContextSource.courses)
          for (final e in t.exams) e.toJson(),
      ]);
      final original = version();
      _unchanged = () => version() == original;
    }
    final result = query(request.source.tool, request.range);
    if (!active()) return toolError('本轮已结束');
    protect(result);
    final data = jsonDecode(result);
    if (data is Map && data.containsKey('error')) {
      return toolError('未获得所需的本机资料');
    }
    _source = request.source;
    return jsonEncode({'source': request.source.name, 'data': data});
  }
}
