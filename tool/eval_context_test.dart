import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/completion.dart';
import 'package:guga_schedule/features/ai/session.dart';

import 'eval_context.dart' show contextQuestions, contextReport;
import 'eval_csv.dart';
import 'eval_run.dart' show evalWindow;

void main() {
  test('交付型号仅接受同一流内一致、格式受限的标识', () {
    final result = Completion();
    expect(result.responseModel, isNull);
    result.add({'model': 'vendor/alpha-1.5:latest'});
    result.add({'choices': []});
    result.add({'model': 'vendor/alpha-1.5:latest'});
    expect(result.responseModel, 'vendor/alpha-1.5:latest');
    result.add({'model': 'other-model'});
    result.add({'model': 'vendor/alpha-1.5:latest'});
    expect(result.responseModel, isNull);
    for (final invalid in ['id\nextra', 'x' * 129, 1, '']) {
      expect((Completion()..add({'model': invalid})).responseModel, isNull);
    }
  });

  test('长题覆盖旧选窗和自动压缩阈值，仅标记压缩题开启自动压缩', () {
    expect(evalWindow(null), isNull);
    expect(evalWindow('64000'), 64000);
    for (final input in ['0', '1023', '10000001', '128k']) {
      expect(() => evalWindow(input), throwsFormatException);
    }
    final tasks = evalCases(
      evalCsvRows(contextQuestions(long: true)).toList(),
      {},
    );
    final history = tasks['history-18']!, compact = tasks['compact']!;
    final format = tasks['standing-format']!;
    expect(format.questions, hasLength(12));
    expect(format.expectCompact, isFalse);
    expect(estimateTokens(format.questions.join()), greaterThan(32000));
    expect(format.questions.first, contains('青杏'));
    expect(format.questions.skip(1).join(), isNot(contains('青杏')));
    final replies = [
      for (final _ in format.questions)
        <String, dynamic>{'status': 'completed'},
    ];
    replies.last['answer'] = '24';
    expect(format.passed(replies), isFalse);
    replies.last['answer'] = '青杏《24》';
    expect(format.passed(replies), isTrue);
    expect(history.questions, hasLength(19));
    expect(
      estimateTokens(history.questions.join()),
      inInclusiveRange(12001, 39000),
    );
    expect(history.expectCompact, isFalse);
    expect(estimateTokens(compact.questions.join()), greaterThan(40000));
    expect(compact.expectCompact, isTrue);
    final turns = [
      for (final _ in compact.questions)
        <String, dynamic>{'status': 'completed'},
    ];
    turns.last['answer'] = compact.expectedAnswer;
    expect(compact.passed(turns), isFalse);
    turns.first['compressed'] = true;
    expect(compact.passed(turns), isTrue);
    expect(EvalCase(['无标准答案']).passed(turns), isNull);
    expect(
      () => evalCases([
        ['id', 'question', 'expect_recovery'],
        ['x', 'y', 'yes'],
      ], {}),
      throwsFormatException,
    );
  });

  test('同批调用、其他工具、等待确认、回答错误和中断均不能通过恢复题', () {
    final task = evalCases(
      evalCsvRows(contextQuestions(long: false)).toList(),
      {},
    )['tool-recovery']!;
    final retry = <String, dynamic>{
      'name': 'calculate',
      'request': 2,
      'result': 'success',
    };
    final turn = <String, dynamic>{
      'status': 'completed',
      'answer': '15',
      'toolOutcomes': [
        {'name': 'calculate', 'request': 1, 'result': 'failed'},
        retry,
      ],
    };
    expect(task.passed([turn]), isTrue);
    for (final (target, key, value) in [
      (retry, 'request', 1),
      (retry, 'name', 'other'),
      (retry, 'result', 'unconfirmed'),
      (turn, 'answer', '15或16'),
      (turn, 'status', 'request_failed'),
    ]) {
      final old = target[key];
      target[key] = value;
      expect(task.passed([turn]), isFalse);
      target[key] = old;
    }
    expect(task.passed([]), isFalse);
    turn.remove('toolOutcomes');
    expect(task.passed([turn]), isFalse);
  });

  test('多目录按配置型号、手册和档位汇总全部尝试，旧记录、异常和缺报不能补造费用', () {
    String sample(String name, String status, List<Map> usage) =>
        'id,status,turns\n${evalCsvRow([
          'trial',
          status,
          jsonEncode([
            {'configuredModel': name, 'responseModel': 'actual', 'skillsVariant': 'A', 'effort': 'high', 'answer': 'private response', 'taskPassed': status == 'completed', 'modelRequests': usage.length, 'requestUsage': usage},
          ]),
        ])}';
    final records = [
      sample('a', 'completed', [
        {
          'reportedInputTokens': 100,
          'reportedOutputTokens': 5,
          'cacheReadTokens': 50,
          'cacheWriteTokens': 10,
        },
        {
          'reportedInputTokens': 100,
          'reportedOutputTokens': 3,
          'cacheReadTokens': 128,
        },
      ]),
      sample('a', 'request_failed', [
        {'reportedInputTokens': 300, 'cacheReadTokens': 0},
      ]),
      sample('b', 'completed', [
        {'reportedInputTokens': 50, 'reportedOutputTokens': 1},
      ]),
      'id,status\nold,completed',
    ];
    const prices =
        'model,currency,input,output,read,write\na,CNY,10,20,1,5\nb,USD,1,1,0.5,1';
    final report = contextReport(records, prices: prices);
    expect(
      report,
      contains(
        '|a|high|A|未知|actual|0|50.0%（1/2）|50.0%（1/2）|0|3|3|66.7%（2/3）|12.5%（50/400）|',
      ),
    );
    expect(report, contains('CNY 0.000600|33.3%（1/3）'));
    expect(report, contains('|b|high|A|未知|actual|0|100.0%（1/1）|100.0%（1/1）'));
    expect(report, isNot(contains('USD ')));
    expect(report, contains('1 次尝试缺少逐轮数据'));
    expect(report, isNot(contains('private response')));
    expect(report, contains('|未知 ×2|未知 ×2|未知|未知|未知|未知|'));
    expect(
      () => contextReport(records, prices: '$prices\na,CNY,1,1,1,1'),
      throwsFormatException,
    );
  });

  test('旧尝试缺失的计量显示未知，中断和同批并发不误判工具恢复', () {
    String record(String id, List<Map> turns) =>
        evalCsvRow([id, 'request_failed', jsonEncode(turns)]);
    const observed = {
      'configuredModel': 'demo',
      'cachePolicy': 'unverified',
      'prefixChange': 'cold',
      'sharedHistoryRows': 0,
      'compactedRows': 0,
      'requestUsage': <Map>[],
      'modelRequests': 0,
      'toolOutcomes': [
        {'name': 'calculate', 'request': 1, 'result': 'failed'},
        {'name': 'calculate', 'request': 1, 'result': 'success'},
      ],
    };
    final report = contextReport([
      [
        'id,status,turns',
        record('old', [
          observed,
          {'configuredModel': 'demo'},
        ]),
        record('cancelled', [
          {...observed, 'configuredModel': 'cancelled'},
        ]),
      ].join('\n'),
    ]);
    expect(report, contains('|unverified ×1、未知 ×1|cold ×1、未知 ×1|未知|未知|未知|未知|'));
    expect(report, contains('|unverified ×1|cold ×1|0|0|1|0|'));
    expect(report, contains('|0.0%（0/1）|'));
  });

  test('旧表即使有可比列也要按原始读写量重新核对缓存和计价', () {
    final requests = [
      for (final raw in [
        {'reportedInputTokens': 100, 'cacheReadTokens': 20},
        {
          'reportedInputTokens': 100,
          'cacheReadTokens': 80,
          'cacheWriteTokens': 21,
        },
        {'reportedInputTokens': 100},
        {'cacheReadTokens': 30},
      ])
        <String, dynamic>{
          ...raw,
          'reportedOutputTokens': 10,
          'cacheHitRequests': 1,
          'cacheComparableRequests': 1,
          'cacheComparableInputTokens': 200,
          'cacheComparableReadTokens': 150,
        },
    ];
    final turn = <String, dynamic>{
      'configuredModel': 'legacy',
      'requestUsage': requests,
      'cacheHitRequests': 4,
      'cacheHitRate': 0.75,
    };
    final report = contextReport([
      'id,status,turns\n${evalCsvRow([
        'old',
        'completed',
        jsonEncode([turn]),
      ])}',
    ], prices: 'model,currency,input,output,read,write\nlegacy,CNY,1,1,0.5,1');
    expect(report, contains('|4|25.0%（1/4）|20.0%（20/100）|'));
    expect(report, contains('|CNY 0.000100|25.0%（1/4）|'));
    restoreEvalCache(turn);
    expect(turn['cacheAnomalies'], 1);
    expect(turn['cacheHitRate'], .2);
    expect(turn['cacheComparableRequests'], 1);
    expect(requests[1], isNot(contains('cacheHitRequests')));
    expect(requests[1], isNot(contains('cacheComparableRequests')));
  });

  test('通过正式评测命令验证本机工具失败、修正、压缩和实际交付型号', () async {
    final dir = Directory('build/lang-smoke')..createSync(recursive: true);
    final root = dir.createTempSync('agent-');
    addTearDown(() => root.deleteSync(recursive: true));
    final out = Directory('${root.path}/out');
    final short = evalCsvRows(contextQuestions(long: false)).toList();
    final long = evalCsvRows(contextQuestions(long: true)).toList();
    final csv = File('${root.path}/input.csv')
      ..writeAsStringSync(
        [
          short.first,
          short.last,
          short[2],
          long.last,
          [
            'after-compact',
            '模拟压缩成功后主请求失败',
            '这是独立的补充笔记，记录了一次长时间的现场实验，内容足以压缩为一句话。|第二段笔记|第三段笔记',
            '收到',
            '',
            '',
            'yes',
          ],
        ].map(evalCsvRow).join('\r\n'),
      );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var sent = 0;
    int? firstBatch;
    final results = <Map>[];
    final followup = <Map>[];
    server.listen((req) async {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final messages = body['messages'] as List;
      final question = messages.last['content'].toString();
      if (question.contains('独立的补充笔记')) firstBatch ??= sent;
      sent++;
      if (question.contains('模拟压缩成功后主请求失败')) {
        req.response.statusCode = HttpStatus.badRequest;
        req.response.write('{"error":{"message":"fixture error"}}');
        await req.response.close();
        return;
      }
      if (sent == 3) {
        for (final row in messages.where((m) => m['role'] == 'tool')) {
          results.add(jsonDecode(row['content']));
        }
      }
      if (sent == 6) followup.addAll(messages.cast<Map>());
      final answer = switch (sent) {
        1 || 2 || 4 || 6 => {
          'tool_calls': [
            {
              'id': 'c$sent',
              'type': 'function',
              'function': {
                'name': 'calculate',
                'arguments': jsonEncode({
                  'expr': {
                    'op': switch (sent) {
                      4 => 'mul',
                      6 => 'add',
                      _ => 'div',
                    },
                    'args': switch (sent) {
                      4 => [113, 47],
                      6 => [5311, 19],
                      _ => [105, sent == 1 ? 0 : 7],
                    },
                  },
                }),
              },
            },
          ],
        },
        3 => {'content': '15'},
        5 => {'content': '5311'},
        7 => {'content': '5330'},
        _ => {
          'content':
              messages.last['content'].toString().contains('观测笔记') &&
                  !messages.last['content'].toString().contains('只做摘要')
              ? '收到'
              : jsonEncode(messages).contains('海星521')
              ? '海星521'
              : '缺少编号',
        },
      };
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'model': 'actual-model',
          'choices': [
            {
              'message': {...answer, 'reasoning_content': 'phase-$sent'},
            },
          ],
          'usage': {
            'prompt_tokens': question.contains('第三段笔记') ? 41000 : 800,
            'prompt_cache_hit_tokens': 400,
            'completion_tokens': 3,
          },
        }),
      );
      await req.response.close();
    });
    final run = await Process.run(
      'dart',
      ['tool/eval_run.dart', csv.path, 'v2', out.path],
      includeParentEnvironment: false,
      environment: {
        for (final e in Platform.environment.entries)
          if (!e.key.toUpperCase().startsWith('GUGA_EVAL_')) e.key: e.value,
        'GUGA_EVAL_BASE_URL': 'http://127.0.0.1:${server.port}/v1',
        'GUGA_EVAL_API_KEY': 'loopback-only-8093',
        'GUGA_EVAL_MODEL': 'deepseek-v4-pro',
        'GUGA_EVAL_WINDOW': '64000',
        'GUGA_EVAL_SMOKE': '1',
      },
      runInShell: Platform.isWindows,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
    expect(results, hasLength(2), reason: '${run.stdout}\n${run.stderr}');
    expect(results.first.containsKey('error'), isTrue);
    expect(results.last['value'], 15);
    expect(
      followup
          .where((m) => m['role'] == 'assistant')
          .map((m) => m['reasoning_content']),
      ['phase-4', 'phase-5'],
    );
    expect(
      followup.singleWhere((m) => m['role'] == 'tool')['tool_call_id'],
      'c4',
    );
    final summary = File('${out.path}/summary.csv').readAsStringSync();
    final rows = evalCsvRows(
      File('${out.path}/turns.csv').readAsStringSync(),
    ).toList();
    final allTurns = [
      for (final row in rows.skip(1)) Map.fromIterables(rows.first, row),
    ];
    final failure = allTurns.last;
    expect(failure['id'], 'after-compact');
    expect(failure['status'], 'request_failed');
    expect(failure['taskPassed'], 'false');
    expect(failure['compressed'], 'true');
    expect(failure['compactedRows'], '2');
    expect(failure['modelRequests'], '2');
    expect(failure['usageRequests'], '2');
    expect(failure['responseModel'], isEmpty);
    expect(contextReport([summary]), contains('|75.0%（3/4）|75.0%（3/4）|'));
    final turns = allTurns.where((r) => r['id'] != 'after-compact').toList();
    expect(turns, hasLength(12));
    expect(turns.map((t) => t['responseModel']), everyElement('actual-model'));
    expect(turns.map((t) => t['cachePolicy']), everyElement('unverified'));
    expect(turns.where((t) => t['prefixChange'] == 'cold'), hasLength(3));
    expect(turns.where((t) => t['prefixChange'] == 'append'), isNotEmpty);
    expect(turns.where((t) => t['prefixChange'] == 'compaction'), isNotEmpty);
    expect(jsonDecode(turns.first['toolOutcomes']!), [
      {'name': 'calculate', 'request': 1, 'result': 'failed'},
      {'name': 'calculate', 'request': 2, 'result': 'success'},
    ]);
    expect(turns[2]['replayedToolCalls'], '1');
    int total(String key) =>
        turns.fold(0, (sum, t) => sum + int.parse(t[key]!));
    final compressed = turns.where((t) => t['compressed'] == 'true').length;
    expect(compressed, greaterThan(0));
    expect(total('compactedRows'), greaterThan(0));
    expect(total('sharedHistoryRows'), greaterThan(0));
    final successfulRequests = firstBatch!;
    expect(sent, successfulRequests + 5);
    expect(successfulRequests, 16 + compressed);
    expect(total('usageRequests'), successfulRequests);
    expect(total('modelRequests'), successfulRequests);
    expect(total('reportedInputTokens'), 800 * successfulRequests);
    expect(total('cacheReadTokens'), 400 * successfulRequests);
    expect(total('reportedOutputTokens'), 3 * successfulRequests);
    final succeeded = evalCsvRows(
      summary,
    ).where((row) => row.first != 'after-compact').map(evalCsvRow).join('\r\n');
    final report = contextReport([succeeded]);
    expect(
      report,
      contains(
        '|deepseek-v4-pro|low|A|64000|actual-model|0|100.0%（3/3）|100.0%（3/3）|',
      ),
      reason: '${run.stdout}\n${run.stderr}\n$report',
    );
    expect(report, contains('|100.0%（1/1）|'));
    expect(
      report,
      contains(
        '|$successfulRequests|$successfulRequests|100.0%（$successfulRequests/$successfulRequests）|50.0%（${400 * successfulRequests}/${800 * successfulRequests}）|',
      ),
    );
    expect(report, contains('|unverified ×12|'));
    expect(report, contains('compaction ×$compressed'));
    expect(
      report,
      contains('|${total('sharedHistoryRows')}|${total('compactedRows')}|1|1|'),
    );
    final priced = contextReport(
      [succeeded],
      prices:
          'model,currency,input,output,read,write\ndeepseek-v4-pro,CNY,2,10,1,2',
    );
    expect(
      priced,
      contains(
        '|CNY ${(0.00123 * successfulRequests).toStringAsFixed(6)}|100.0%（$successfulRequests/$successfulRequests）|',
      ),
    );
    expect(summary, isNot(contains('loopback-only-8093')));
    expect(summary, isNot(contains('除零错误')));
    expect(summary, isNot(contains('phase-4')));
  }, timeout: const Timeout(Duration(minutes: 3)));
}
