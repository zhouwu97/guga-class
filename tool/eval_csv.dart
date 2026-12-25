import 'package:guga_schedule/features/ai/token_usage.dart';

// 追加在旧逐轮表末尾。reportedInputTokens 复用旧列，避免改变已有列的位置。
const evalUsageFields = [
  'estimatedInputTokens',
  'reportedOutputTokens',
  'cacheReadTokens',
  'cacheWriteTokens',
  'usageRequests',
  'reportedRequests',
  'cacheComparableRequests',
  'cacheComparableInputTokens',
  'cacheComparableReadTokens',
  'cacheAnomalies',
  'cacheHitRate',
  'requestUsage',
];

const evalCacheFields = [
  'cacheHitRequests',
  'cacheZeroRequests',
  'cacheUnknownRequests',
  'cacheUnknownInputTokens',
  'cacheEstimatedUnknownInputTokens',
  'cacheCoverage',
  'cacheRequestHitRate',
  'cacheHitRateUnknownZero',
  'cacheUnknownRate',
];

Map<String, double> evalCacheRates(Map<String, int> counts) {
  int n(String key) => counts[key] ?? 0;
  final total = n('usageRequests');
  final hits = n('cacheHitRequests');
  final valid = hits + n('cacheZeroRequests');
  final input = n('cacheComparableInputTokens');
  final read = n('cacheComparableReadTokens');
  final withUnknown = input + n('cacheUnknownInputTokens');
  return {
    if (total > 0) 'cacheCoverage': valid / total,
    if (valid > 0) 'cacheRequestHitRate': hits / valid,
    if (input > 0) 'cacheHitRate': read / input,
    if (withUnknown > 0) 'cacheHitRateUnknownZero': read / withUnknown,
    if (total > 0) 'cacheUnknownRate': n('cacheUnknownRequests') / total,
  };
}

// 旧表中的可比列可能使用过不同规则。只从原始用量重算，不把未上报当成零。
TokenUsage evalRequestUsage(Map row) {
  var abnormal = row['cacheAnomalies'] == 1;
  int? tokens(String key) {
    final value = row[key];
    if (value == null) return null;
    if (value is int && value >= 0) return value;
    abnormal = true;
    return null;
  }

  return TokenUsage(
    input: tokens('reportedInputTokens'),
    read: tokens('cacheReadTokens'),
    write: tokens('cacheWriteTokens'),
    ambiguous: abnormal,
  );
}

void restoreEvalCache(Map turn) {
  final rows = turn['requestUsage'];
  if (rows is! List) return;
  final requests = <Map<String, int>>[];
  for (final row in rows.whereType<Map>()) {
    final counts = evalRequestUsage(row).counts..remove('reportedRequests');
    row.remove('cacheHitRequests');
    row.remove('cacheZeroRequests');
    row.remove('cacheUnknownRequests');
    row.remove('cacheComparableRequests');
    row.remove('cacheComparableReadTokens');
    row.remove('cacheComparableInputTokens');
    row.addAll(counts);
    requests.add({
      for (final key in row.keys)
        if (key is String && row[key] is int) key: row[key] as int,
    });
  }
  final sums = TokenUsage.summarize(requests);
  for (final field in evalCacheFields) {
    turn.remove(field);
  }
  turn.remove('cacheHitRate');
  turn.remove('cacheComparableReadTokens');
  turn.remove('cacheComparableInputTokens');
  turn.addAll(sums);
  turn.addAll(evalCacheRates(sums));
}

// 评测输入和汇总共用同一套 CSV 转义。
Iterable<List<String>> evalCsvRows(String csv) sync* {
  final row = <String>[];
  final field = StringBuffer();
  var quoted = false;
  for (var i = 0; i <= csv.length; i++) {
    final c = i < csv.length ? csv[i] : '\n';
    if (c == '"') {
      if (quoted && i + 1 < csv.length && csv[i + 1] == '"') {
        field.write('"');
        i++;
      } else {
        quoted = !quoted;
      }
    } else if (!quoted && (c == ',' || c == '\n' || c == '\r')) {
      row.add(field.toString().trim());
      field.clear();
      if (c != ',') {
        if (row.any((v) => v.isNotEmpty)) yield List.of(row);
        row.clear();
      }
    } else {
      field.write(c);
    }
  }
  if (quoted) throw const FormatException('CSV 引号未闭合');
}

String evalCsvRow(Iterable<Object> fields) =>
    fields.map((v) => '"${v.toString().replaceAll('"', '""')}"').join(',');

/// 一个 id 是独立任务。换会话只清空历史，任务间不共享记忆。
class EvalCase {
  EvalCase(
    this.questions, {
    this.starts = const {},
    this.memory = false,
    this.expectedAnswer = '',
    this.expectedTool = '',
    this.expectRecovery = false,
    this.expectCompact = false,
  });
  final List<String> questions;
  final Set<int> starts;
  final bool memory;
  final String expectedAnswer, expectedTool;
  final bool expectRecovery, expectCompact;

  /// 只给带标准答案的题判分。前置轮失败、未完成或缺少要求的工具证据均不通过。
  bool? passed(List<Map<String, dynamic>> turns) {
    if (expectedAnswer.isEmpty) return null;
    if (turns.length != questions.length ||
        turns.any((t) => t['status'] != 'completed') ||
        (turns.last['answer'] as String?)?.trim() != expectedAnswer) {
      return false;
    }
    if (expectCompact && !turns.any((t) => t['compressed'] == true)) {
      return false;
    }
    if (expectedTool.isEmpty) return true;
    var recovered = false;
    for (final turn in turns) {
      final evidence = turn['toolOutcomes'];
      if (evidence is! List) return false;
      final calls = evidence.whereType<Map>().where(
        (call) => call['name'] == expectedTool,
      );
      if (!calls.any((call) => call['result'] == 'success')) return false;
      recovered |= evalRecovered(calls);
    }
    return !expectRecovery || recovered;
  }
}

// 同批并列调用尚未看到失败结果。只有后一次模型请求重用同一工具成功才算恢复。
bool evalRecovered(Iterable<Map> calls) {
  final failures = <String, int>{};
  for (final call in calls) {
    final name = call['name'], request = call['request'];
    if (name is! String || name.isEmpty || request is! int || request < 1) {
      continue;
    }
    if (call['result'] == 'failed') failures[name] ??= request;
    if (call['result'] == 'success' && request > (failures[name] ?? request)) {
      return true;
    }
  }
  return false;
}

Map<String, EvalCase> evalCases(
  List<List<String>> rows,
  Map<String, String> expected,
) {
  if (rows.isEmpty) throw const FormatException('CSV 为空');
  final header = rows.first;
  if (!header.contains('id') || !header.contains('question')) {
    throw const FormatException('必须包含 id 和 question 列');
  }
  final seen = <String>{};
  final result = <String, EvalCase>{};
  for (final (i, row) in rows.skip(1).indexed) {
    String read(String name) {
      final index = header.indexOf(name);
      return index < 0 ? '' : row.elementAtOrNull(index) ?? '';
    }

    final id = read('id');
    final question = read('question');
    final line = '第 ${i + 2} 行';
    if (!RegExp(
          r'^[\p{L}\p{N}_-][\p{L}\p{N}_.-]{0,95}$',
          unicode: true,
        ).hasMatch(id) ||
        !seen.add(id.toLowerCase()) ||
        question.isEmpty) {
      throw FormatException('$line id 无效、重复或缺少问题');
    }
    if (header.contains('expect_visual')) {
      final value = read('expect_visual').toLowerCase();
      if (!{'yes', 'maybe', 'no'}.contains(value)) {
        throw FormatException('$line expect_visual 必须为 yes、maybe 或 no');
      }
      expected[id] = value;
    }
    final questions = [
      for (final q in read('前置问题').split('|'))
        if (q.trim().isNotEmpty) q.trim(),
      question,
    ];
    bool flag(String key) {
      final value = read(key).toLowerCase();
      if (!{'', 'yes', 'no'}.contains(value)) {
        throw FormatException('$line $key必须为 yes、no 或空');
      }
      return value == 'yes';
    }

    final expectedAnswer = read('expect_answer');
    final expectedTool = read('expect_tool');
    final recovery = flag('expect_recovery');
    final compact = flag('expect_compact');
    if (expectedAnswer.isEmpty && (expectedTool.isNotEmpty || compact) ||
        recovery && expectedTool.isEmpty) {
      throw FormatException(
        '$line 工具或压缩验收需填写 expect_answer，恢复验收还需填写 expect_tool',
      );
    }
    final starts = <int>{};
    if (read('新会话').isNotEmpty) {
      for (final value in read('新会话').split('|')) {
        final turn = int.tryParse(value.trim(), radix: 10);
        if (turn == null ||
            turn < 2 ||
            turn > questions.length ||
            !starts.add(turn)) {
          throw FormatException('$line 新会话须用 | 分隔不重复的轮号（从第 2 轮起）');
        }
      }
    }
    result[id] = EvalCase(
      questions,
      starts: starts,
      memory: flag('记忆'),
      expectedAnswer: expectedAnswer,
      expectedTool: expectedTool,
      expectRecovery: recovery,
      expectCompact: compact,
    );
  }
  return result;
}
