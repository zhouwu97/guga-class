import 'dart:convert';

import '../../ai_endpoint.dart' show aiBuiltinEnabled;
import '../workspaces/workspace.dart';
import 'agent_budget.dart';
import 'session.dart';
import 'tools.dart' show toolNames;

/// 只保存可重新核对的查询范围。结果、工具调用编号和授权都不跨轮。
class LimitStop {
  static const prompt = '继续完成上面没做完的部分。';
  static const plans = 'get_study_plans';
  static const maxBytes = 16384;
  static String fingerprint(LocalTerm term) =>
      StateUpdate.digest(term.toJson());

  static Data? query(String name, Map args, bool allExams) {
    final normalized = <String, dynamic>{};
    if (name == plans) {
      if (args.keys.any((k) => k != 'plan_id' && k != 'offset') || allExams) {
        return null;
      }
      if (args.containsKey('plan_id')) {
        final id = args['plan_id'];
        if (id is! String || id.isEmpty || id.length > 128 || id.trim() != id) {
          return null;
        }
        normalized['plan_id'] = id;
      }
      if (args.containsKey('offset')) {
        final offset = args['offset'];
        if (offset is! int || offset < 0 || normalized.isEmpty) return null;
        if (offset > 0) normalized['offset'] = offset;
      }
    } else {
      if (!toolNames.containsKey(name) ||
          args.keys.any((k) => k != 'from' && k != 'to')) {
        return null;
      }
      for (final key in ['from', 'to']) {
        if (!args.containsKey(key)) continue;
        final raw = args[key];
        if (raw is! String || raw.length != 10) return null;
        final day = DateTime.tryParse(raw);
        if (day == null || calendarDate(day) != raw) return null;
        normalized[key] = raw;
      }
      if (normalized.length == 2) {
        DateTime utc(String date) => DateTime.parse('${date}T00:00:00Z');
        final days = utc(
          normalized['to'],
        ).difference(utc(normalized['from'])).inDays;
        if (days < 0 || days > 30) return null;
      }
    }
    return {'name': name, 'args': normalized, 'allExams': allExams};
  }

  static Data? read(Data message) {
    if (!aiBuiltinEnabled ||
        message['role'] != 'assistant' ||
        message['stopped'] == true ||
        message['runId'] is! String ||
        (message['runId'] as String).isEmpty) {
      return null;
    }
    final raw = message['limitStop'];
    if (raw is! Data ||
        raw.length != 3 ||
        !const {'time', 'models', 'tools'}.contains(raw['reason'])) {
      return null;
    }
    final digest = raw['schedule'], list = raw['queries'];
    if (digest is! String ||
        digest.length != 44 ||
        list is! List ||
        list.length > AgentBudget.maxTools) {
      return null;
    }
    try {
      if (base64Url.encode(base64Url.decode(digest)) != digest ||
          !digest.endsWith('=') ||
          digest.endsWith('==')) {
        return null;
      }
    } on FormatException {
      return null;
    }
    final seen = <String>{};
    for (final item in list) {
      if (item is! Data ||
          item.length != 3 ||
          item['name'] is! String ||
          item['args'] is! Map ||
          item['allExams'] is! bool) {
        return null;
      }
      final clean = query(item['name'], item['args'], item['allExams']);
      if (clean == null ||
          !seen.add(jsonEncode([clean['name'], clean['args']]))) {
        return null;
      }
    }
    return raw;
  }
}
