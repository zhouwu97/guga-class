// 离线生成公开题和汇总已有记录。在线评测仍由 eval_run.dart 走正式对话入口。
import 'dart:convert';
import 'dart:io';

import 'eval_csv.dart';

String contextQuestions({required bool long}) {
  List<String> notes(int count, int lines, String code) => [
    for (var i = 1; i <= count; i++)
      [
        if (i == 1) '本次课程的最终提交编号是$code，后面需要用到，请保留。',
        '以下是第$i份观测笔记，数字只是样本，收到后只回复“收到”。',
        for (var j = 1; j <= lines; j++)
          '第$j组从北侧向南侧记录风向、温度、湿度与降水，观测值为${i * 1000 + j}，复核后标为有效。',
      ].join('\n'),
  ];

  return [
    [
      'id',
      'question',
      '前置问题',
      'expect_answer',
      'expect_tool',
      'expect_recovery',
      'expect_compact',
    ],
    if (!long) ...[
      [
        'correction',
        '现在只写出最新的组名。',
        '组名定为晴天，只回复收到。|组名改为松塔，只回复收到。',
        '松塔',
        '',
        '',
        '',
      ],
      [
        'tool-history',
        '用 calculate 将上一轮的结果加上 19，只回复最终整数。',
        '用 calculate 计算 113 乘 47，只回复最终整数。',
        '5330',
        'calculate',
        '',
        '',
      ],
      [
        'tool-recovery',
        '请验证计算器遇到除零时的表现。先单独调用 calculate 计算 105 除以 0，'
            '收到错误后再调用 calculate 将分母修正为 7，只回复修正后的整数。',
        '',
        '15',
        'calculate',
        'yes',
        '',
      ],
    ] else ...[
      [
        'standing-format',
        '通常一天有多少小时？用阿拉伯数字表示，省略单位。',
        [
          '在这段对话里，每次答复都把正文放进书名号，左书名号前写青杏。请先用“就绪”确认。',
          for (var i = 1; i <= 10; i++)
            [
              '第$i册田野日志，收下即可，正文只写“收到”。',
              for (var j = 1; j <= 90; j++)
                '样方${i * 100 + j}覆盖薄层苔藓，调查员复测林缘的树冠宽度并标注幼苗分布，记录归档。',
            ].join('\n'),
        ].join('|'),
        '青杏《24》',
        '',
        '',
        '',
      ],
      for (final (id, count, lines, code, compact) in const [
        ('history-18', 18, 17, '松岭732', ''),
        ('compact', 8, 170, '海星521', 'yes'),
      ])
        [
          id,
          '请只回复第一份笔记中约定的最终提交编号。',
          notes(count, lines, code).join('|'),
          code,
          '',
          '',
          compact,
        ],
    ],
  ].map(evalCsvRow).join('\r\n');
}

class _Price {
  _Price(this.currency, this.input, this.output, this.read, this.write);
  final String currency;
  final double input, output, read, write;

  double? estimate(Map request) {
    final i = request['reportedInputTokens'];
    final o = request['reportedOutputTokens'];
    final r = request['cacheReadTokens'] ?? (read == input ? 0 : null);
    final w = request['cacheWriteTokens'] ?? (write == input ? 0 : null);
    if (request['cacheAnomalies'] == 1 ||
        i is! int ||
        o is! int ||
        r is! int ||
        w is! int ||
        i < 0 ||
        o < 0 ||
        r < 0 ||
        w < 0 ||
        r + w > i) {
      return null;
    }
    return ((i - r - w) * input + r * read + w * write + o * output) / 1e6;
  }
}

Map<String, _Price> _prices(String? csv) {
  final prices = <String, _Price>{};
  if (csv == null) return prices;
  final rows = evalCsvRows(csv.replaceFirst('\uFEFF', ''));
  if (rows.isEmpty ||
      rows.first.join(',') != 'model,currency,input,output,read,write') {
    throw const FormatException('价格表需要 model,currency,input,output,read,write');
  }
  for (final row in rows.skip(1)) {
    double rate(String value) {
      final n = double.tryParse(value);
      if (n == null || !n.isFinite || n < 0) {
        throw const FormatException('价格须为非负有限数');
      }
      return n;
    }

    if (row.length != 6 ||
        row.first.isEmpty ||
        prices.containsKey(row.first) ||
        !RegExp(r'^[A-Z]{3}$').hasMatch(row[1])) {
      throw const FormatException('请检查价格行、币种和重复型号');
    }
    prices[row.first] = _Price(
      row[1],
      rate(row[2]),
      rate(row[3]),
      rate(row[4]),
      rate(row[5]),
    );
  }
  return prices;
}

String _rate(int yes, int total) => total == 0
    ? '未知'
    : '${(100 * yes / total).toStringAsFixed(1)}%（$yes/$total）';

class _ModelResults {
  _ModelResults(this.price);
  final _Price? price;
  final responses = <String>{};
  final policies = <String, int>{}, changes = <String, int>{};
  int attempts = 0, assessed = 0, finished = 0, graded = 0, passed = 0;
  int requests = 0, valid = 0, input = 0, read = 0, priced = 0;
  int failures = 0, recoveries = 0, observedTools = 0, unknownResponses = 0;
  int compacted = 0, replayed = 0, replayObserved = 0, compactObserved = 0;
  int missingUsage = 0, missingModels = 0, modelRequests = 0;
  int observedTurns = 0;
  int? sharedRows = 0, compactedRows = 0;
  double cost = 0;

  static void _count(Map<String, int> counts, Object? value) {
    final label = value is String && value.isNotEmpty ? value : '未知';
    counts.update(label, (n) => n + 1, ifAbsent: () => 1);
  }

  static String _distribution(Map<String, int> counts) {
    final keys = counts.keys.toList()..sort();
    return keys.map((name) => '$name ×${counts[name]}').join('、');
  }

  // 总量沿用全量口径，旧记录缺少任一轮的数字都不能当成零。
  static int? _sum(int? previous, Object? value) =>
      previous != null && value is int && value >= 0 ? previous + value : null;

  void add(List<Map> turns, String status) {
    attempts++;
    final done = status == 'completed';
    if (status.isNotEmpty) assessed++;
    if (done) finished++;
    if (turns.last['taskPassed'] case final bool ok) {
      graded++;
      if (ok && done) passed++;
    }
    for (final turn in turns) {
      observedTurns++;
      _count(policies, turn['cachePolicy']);
      _count(changes, turn['prefixChange']);
      sharedRows = _sum(sharedRows, turn['sharedHistoryRows']);
      compactedRows = _sum(compactedRows, turn['compactedRows']);
      final response = turn['responseModel'];
      if (response is String && response.isNotEmpty) {
        responses.add(response);
      } else {
        unknownResponses++;
      }
      if (turn['modelRequests'] case final int n) {
        modelRequests += n;
      } else {
        missingModels++;
      }
      if (turn['replayedToolCalls'] case final int n) {
        replayObserved++;
        replayed += n;
      }
      if (turn['compressed'] case final bool ok) {
        compactObserved++;
        if (ok) compacted++;
      }
      if (turn['toolOutcomes'] case final List evidence) {
        observedTools++;
        final calls = evidence.whereType<Map>();
        if (calls.any((e) => e['result'] == 'failed')) {
          failures++;
          if (evalRecovered(calls)) recoveries++;
        }
      }
      final usage = turn['requestUsage'];
      if (usage is! List) {
        missingUsage++;
        continue;
      }
      for (final request in usage.whereType<Map>()) {
        requests++;
        final tokens = evalRequestUsage(request);
        if (tokens.abnormal) continue;
        if (tokens.input != null && tokens.read != null) {
          valid++;
          input += tokens.input!;
          read += tokens.read!;
        }
        if (price?.estimate(request) case final amount?) {
          cost += amount;
          priced++;
        }
      }
    }
  }

  String get summary {
    final amount = priced == 0
        ? '未知'
        : '${price!.currency} ${cost.toStringAsFixed(6)}';
    final ids = responses.toList()..sort();
    return [
      ids.isEmpty ? '未知' : ids.join('、'),
      unknownResponses,
      _rate(finished, assessed),
      _rate(passed, graded),
      attempts - graded,
      missingModels > 0 ? '未知' : modelRequests,
      missingUsage > 0 ? '未知' : requests,
      _rate(valid, requests),
      _rate(read, input),
      observedTools == 0 ? '未知' : _rate(recoveries, failures),
      replayObserved == observedTurns ? replayed : '未知',
      compactObserved == observedTurns ? compacted : '未知',
      amount,
      _rate(priced, requests),
      missingUsage,
      _distribution(policies),
      _distribution(changes),
      sharedRows ?? '未知',
      compactedRows ?? '未知',
      observedTools == observedTurns ? failures : '未知',
      observedTools == observedTurns ? recoveries : '未知',
    ].map((v) => v.toString().replaceAll(RegExp(r'[|\r\n]'), ' ')).join('|');
  }
}

String contextReport(Iterable<String> summaries, {String? prices}) {
  final rates = _prices(prices);
  final models = <(String, String, String, String), _ModelResults>{};
  var missing = 0;
  for (final csv in summaries) {
    final rows = evalCsvRows(csv.replaceFirst('\uFEFF', ''));
    if (rows.isEmpty || rows.first.first != 'id') {
      throw const FormatException('summary.csv 表头无效');
    }
    final index = rows.first.indexOf('turns');
    final status = rows.first.indexOf('status');
    for (final row in rows.skip(1)) {
      final raw = index < 0 ? null : row.elementAtOrNull(index);
      final turns = raw == null || raw.isEmpty
          ? <Map>[]
          : (jsonDecode(raw) as List).cast<Map>();
      if (turns.isEmpty) {
        missing++;
        continue;
      }
      String key(String name) {
        final values = turns.map((t) => t[name]).toSet();
        if (values.length != 1) return '混合';
        final value = values.single;
        return value is int || value is String && value.isNotEmpty
            ? '$value'
            : '未知';
      }

      final id = (
        key('configuredModel'),
        key('effort'),
        key('skillsVariant'),
        key('effectiveWindow'),
      );
      final result = models.putIfAbsent(id, () => _ModelResults(rates[id.$1]));
      result.add(turns, status < 0 ? '' : row.elementAtOrNull(status) ?? '');
    }
  }
  final report = StringBuffer()
    ..writeln(
      '|配置型号|思考|手册|窗口|交付响应型号|缺报型号轮|完成率|任务成功率|未评分尝试|预算请求|实发请求|缓存可比覆盖|Token 读取率|失败后工具恢复率|历史回放调用|压缩轮|可计价部分估算|计价覆盖|缺用量明细轮|缓存策略（轮）|前缀变化（轮）|共享历史行|压缩历史行|失败工具轮|恢复工具轮|',
    )
    ..writeln('|${'---|' * 25}');
  for (final entry in models.entries) {
    final (model, effort, variant, window) = entry.key;
    final labels = [
      model,
      effort,
      variant,
      window,
    ].map((s) => s.replaceAll(RegExp(r'[|\r\n]'), ' '));
    report.writeln('|${labels.join('|')}|${entry.value.summary}|');
  }
  return '${report.toString()}\n另有 $missing 次尝试缺少逐轮数据。恢复率仅统计有工具记录的轮次，同一轮后续请求重试失败工具成功才算恢复。'
      '共享与压缩历史行分别按轮求和。成本只覆盖用量齐全且有单价的请求，未含探测和外部服务。';
}

void main(List<String> args) {
  try {
    if (args.length == 2 &&
        const {'--prepare', '--prepare-long'}.contains(args.first)) {
      final file = File(args.last);
      file.createSync(recursive: true, exclusive: true);
      file.writeAsStringSync(
        contextQuestions(long: args.first == '--prepare-long'),
      );
      return;
    }
    final priced = args.firstOrNull == '--prices';
    final inputs = args.skip(priced ? 2 : 0);
    if (inputs.isEmpty || inputs.any((v) => v.startsWith('--'))) {
      throw const FormatException(
        '用法 dart tool/eval_context.dart --prepare 或 --prepare-long 新文件.csv，'
        '汇总用 dart tool/eval_context.dart [--prices 价格.csv] 输出目录 ...',
      );
    }
    stdout.writeln(
      contextReport(
        inputs.map((dir) => File('$dir/summary.csv').readAsStringSync()),
        prices: priced ? File(args[1]).readAsStringSync() : null,
      ),
    );
  } on FormatException catch (e) {
    stderr.writeln(e.message);
    exitCode = 64;
  } on FileSystemException {
    stderr.writeln('无法读取评测记录或创建新文件，请检查目录与文件是否已存在。');
    exitCode = 1;
  }
}
