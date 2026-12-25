// flutter test --no-pub tool/eval_smoke_test.dart
// 仅启动回环服务，子进程覆盖全部连接配置。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/completion.dart';
import 'package:guga_schedule/features/ai/token_usage.dart';

import '../test/fixtures/ai_clock.dart';
import '../test/fixtures/ai_layers.dart'
    show conversationRows, turnInstructions;
import 'eval_csv.dart';
import 'eval_probe.dart';
import 'eval_worker_test.dart' show evalFailureMessage;

class _FailingClient extends Fake implements HttpClient {
  _FailingClient(this.failure);
  final Object failure;

  @override
  Future<HttpClientRequest> postUrl(Uri url) async => throw failure;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async => throw failure;
}

void main() {
  test('探测非 200 只重试一次，重试移除上限与全部思考参数，200 缺报不重试', () async {
    const effort = {
      'reasoning_effort': 'high',
      'thinking': {'type': 'enabled'},
    };
    for (final status in [200, 400, 503]) {
      final options = <Map>[];
      final usage = await probeWithRetry(effort, (fields) async {
        options.add(fields);
        if (options.length == 1) return (status, const TokenUsage(input: 0));
        return (status == 400 ? 200 : 503, const TokenUsage(input: 7));
      });
      expect(options, [
        {...effort, 'max_tokens': 512},
        if (status != 200) {},
      ]);
      expect(usage?.input, status == 400 ? 7 : null);
    }
  });

  test('探测输入为零或缺失时只报未知，不把缺报说成前后读数不一致', () async {
    final probe = EvalProbe();
    final replies = [
      const TokenUsage(input: 0, output: 0),
      const TokenUsage(input: 3000, read: 0),
      const TokenUsage(input: 0, read: 0),
      const TokenUsage(read: 2000),
      const TokenUsage(input: 3000, read: 2000),
      const TokenUsage(output: 8),
    ];
    Future<TokenUsage?> send(List<Map<String, String>> _) async =>
        replies.removeAt(0);
    await probe.start(send, check: true);
    await probe.finish(send);
    expect(probe.reads, [0, null, null, 2000]);
    expect(probe.report, contains('额外输入 未知 / 未知'));
    expect(probe.report, contains('不可比'));
    expect(probe.report, contains('没有取得读数'));
    expect(probe.report, isNot(contains('前后读数不一致')));
    expect(probe.report, contains('本接口的缓存数据不可用于对比'));
    final partial = EvalProbe();
    await partial.start((_) async => const TokenUsage(input: 1));
    await partial.finish((_) async => const TokenUsage(input: 0));
    expect(partial.report, contains('额外输入 0 / 未知'));
    expect(partial.report, contains('没有取得读数'));
    expect(partial.report, isNot(contains('前后读数不一致')));
  });

  test('不同运行的自检前缀不同，批内不变，报告和续跑状态均不保存标识', () async {
    Future<String> prefix() async {
      final packets = <String>[];
      final probe = EvalProbe();
      await probe.start((messages) async {
        packets.add(messages.first['content']!);
        return const TokenUsage(input: 3000, read: 2000);
      }, check: true);
      expect(packets.skip(1).toSet(), hasLength(1));
      final id = packets[1].split(' ').first;
      expect(id, isNotEmpty);
      expect(probe.report, isNot(contains(id)));
      expect(jsonEncode(probe.toJson()), isNot(contains(id)));
      return id;
    }

    expect(await prefix(), isNot(await prefix()));
  });

  test('批次探测只追加固定对话，区分前后漂移、跨批漂移和自检不稳定', () async {
    final packets = <List>[];
    final replies = [
      const TokenUsage(input: 12),
      for (final read in [0, 2048, 0, 2048])
        TokenUsage(input: 3000, read: read),
      const TokenUsage(input: 13),
    ];
    Future<TokenUsage?> send(List<Map<String, String>> messages) async {
      packets.add(List.of(messages));
      return replies.removeAt(0);
    }

    final probe = EvalProbe();
    await probe.start(send, check: true);
    final restored = EvalProbe.fromJson(jsonDecode(jsonEncode(probe.toJson())));
    await restored.finish(send);
    expect(packets, hasLength(6));
    expect(packets.first, [
      {'role': 'user', 'content': '1'},
    ]);
    expect(packets.last, packets.first);
    expect(packets[1].first['content'].length, greaterThan(4000));
    for (var i = 2; i <= 4; i++) {
      expect(packets[i].take(packets[i].length - 2), packets[i - 1]);
    }
    expect(restored.report, contains('额外输入 11 / 12'));
    expect(restored.report, contains('不可比'));
    expect(restored.report, contains('前后读数不一致'));
    expect(restored.report, isNot(contains('没有取得读数')));
    expect(restored.report, contains('本接口的缓存数据不可用于对比'));
    final next = EvalProbe(baseline: 9);
    replies.addAll([const TokenUsage(input: 12), const TokenUsage(input: 12)]);
    await next.start(send);
    await next.finish(send);
    expect(packets, hasLength(8));
    expect(next.report, contains('不可比'));
    expect(next.report, contains('与对照读数不一致'));
    expect(next.report, isNot(contains('本接口的缓存数据不可用于对比')));
    final falling = EvalProbe();
    replies.addAll([
      const TokenUsage(input: 12),
      for (final read in [3200, 2048, 1024, 2048])
        TokenUsage(input: 3000, read: read),
      const TokenUsage(input: 12),
    ]);
    await falling.start(send, check: true);
    await falling.finish(send);
    expect(falling.report, contains('异常'));
    expect(falling.report, contains('本接口的缓存数据不可用于对比'));
    final stable = EvalProbe();
    replies.addAll([
      const TokenUsage(input: 12),
      for (final read in [0, 2048, 2048, 2176])
        TokenUsage(input: 3000, read: read),
      const TokenUsage(input: 12),
    ]);
    await stable.start(send, check: true);
    await stable.finish(send);
    expect(stable.report, isNot(contains('不可比')));
    expect(stable.report, isNot(contains('本接口的缓存数据不可用于对比')));
  });

  test('M4-23 评测 B 记录实际批量装载，禁止混档和无效档位', () async {
    final dir = Directory('build/lang-smoke')..createSync(recursive: true);
    final root = dir.createTempSync('skills-');
    final out = '${root.path}/out';
    final file = File('${root.path}/in.csv')
      ..writeAsStringSync('id,question\nx,说明一下\n');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final packets = <Map>[];
    server.listen((req) async {
      packets.add(jsonDecode(await utf8.decoder.bind(req).join()) as Map);
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'choices': [
            {
              'message': packets.length == 1
                  ? {
                      'tool_calls': [
                        {
                          'type': 'function',
                          'id': 'one',
                          'function': {
                            'name': 'load_skills',
                            'arguments':
                                '{"ids":["visual-examples","visual-detail"]}',
                          },
                        },
                        {
                          'type': 'function',
                          'id': 'two',
                          'function': {
                            'name': 'discover_tools',
                            'arguments': '{"query":"馆藏"}',
                          },
                        },
                      ],
                    }
                  : {'content': '已回答'},
            },
          ],
        }),
      );
      await req.response.close();
    });
    Future<ProcessResult> run(
      String variant, {
      bool resume = false,
      String pad = '32',
    }) => Process.run(
      'dart',
      ['tool/eval_run.dart', if (resume) '--resume', file.path, 'v2', out],
      environment: {
        'GUGA_EVAL_SMOKE': '1',
        'GUGA_EVAL_BASE_URL': 'http://127.0.0.1:${server.port}/v1',
        'GUGA_EVAL_API_KEY': 'local',
        'GUGA_EVAL_MODEL': 'mock',
        'GUGA_EVAL_SKILLS': variant,
        'GUGA_EVAL_MCP': 'discover',
        'GUGA_EVAL_MCP_PAD': pad,
      },
      runInShell: Platform.isWindows,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    for (final pad in ['19', '65', '24.5', 'abc']) {
      final invalid = await run('B', pad: pad);
      expect(invalid.exitCode, 64, reason: 'PAD=$pad');
      expect(invalid.stderr, contains('GUGA_EVAL_MCP_PAD'));
      expect(packets, isEmpty);
    }
    final b = await run('B');
    expect(b.exitCode, 0, reason: '${b.stdout}\n${b.stderr}');
    expect(packets, hasLength(2));
    final initial = packets.first['messages'] as List;
    final followUp = packets.last['messages'] as List;
    expect(conversationRows(initial), hasLength(2));
    expect(
      jsonEncode(followUp.take(initial.length).toList()),
      jsonEncode(initial),
    );
    expect(turnInstructions(followUp), contains('本轮开放的格式与操作：'));
    final metrics = File('$out/metrics.md').readAsStringSync();
    expect(metrics, contains('有效上报覆盖率 0.0%（0/2）'));
    expect(metrics, contains('未知请求占比 100.0%（2/2）'));
    expect(metrics, contains('请求命中率 无可计算数据'));
    expect(metrics, contains('Token 命中率（仅有效上报） 无可计算数据'));
    final turns = evalCsvRows(
      File('$out/turns.csv').readAsStringSync(),
    ).toList();
    final row = Map.fromIterables(turns.first, turns.last);
    expect(row['skillsVariant'], 'B');
    expect(int.parse(row['handbookBytes']!), inInclusiveRange(1, 7600));
    expect(
      int.parse(row['systemBytes']!),
      utf8.encode(packets.first['messages'].first['content']).length,
    );
    expect(row['skillOffered'], 'true');
    expect(jsonDecode(row['skillLoadedIds']!), [
      'visual-detail',
      'visual-examples',
    ]);
    expect(row['skillLoadBatches'], '1');
    expect(row['skillLoadedBytes'], '6880');
    expect(row['skillFallbackReason'], '');
    expect(row['mcpMode'], 'discover');
    expect(row['mcpEnabled'], '40');
    expect(row['mcpDiscoverCalls'], '1');
    expect(jsonDecode(row['mcpDiscovered']!), contains('library_search'));
    expect(jsonDecode(row['mcpCalled']!), isEmpty);
    final schema = (packets.first['tools'] as List).singleWhere(
      (t) => t['function']['name'] == 'discover_tools',
    );
    expect(
      row['mcpSchemaBytes'],
      utf8.encode(jsonEncode(schema)).length.toString(),
    );
    expect((await run('B', resume: true)).exitCode, 0);
    expect(packets, hasLength(2));
    for (final resume in [true, false]) {
      expect((await run('A', resume: resume)).exitCode, 64);
    }
    // 模拟只恢复 summary 的目录，仍必须用逐轮档位阻止混写。
    File('$out/metrics.md').renameSync('${root.path}/saved-metrics.md');
    File('$out/.skillsVariant').renameSync('${root.path}/saved-variant');
    expect((await run('A', resume: true)).exitCode, 64);
    expect((await run('C')).exitCode, 64);
    expect(packets, hasLength(2));
  }, timeout: const Timeout(Duration(minutes: 2)));
  test('M4 S4 旧 CSV 同会话、多个换会话边界及无效配置', () {
    EvalCase read(String csv) =>
        evalCases(evalCsvRows(csv).toList(), {}).values.single;
    final old = read('id,question,前置问题,expect_visual\nx,丙,甲|乙,no');
    expect(old.questions, ['甲', '乙', '丙']);
    expect(old.memory, isFalse);
    expect(old.starts, isEmpty);
    const header = 'id,question,前置问题,新会话,记忆\nx,丁,甲|乙|丙,';
    expect(read('${header}2|4,yes').starts, {2, 4});
    for (final value in ['1,yes', '5,no', '3|3,yes', '2|,', '2,true']) {
      expect(() => read('$header$value'), throwsFormatException);
    }
  });
  for (final effort in ['none', 'high', null]) {
    test(
      'M4 S4 S5 CLI ${effort ?? "默认"} 逐轮请求、换会话与记忆隔离',
      () async {
        final root = Directory('build/lang-smoke')..createSync(recursive: true);
        final dir = root.createTempSync('turns-');
        final out = '${dir.path}/out';
        const fact = '我一直喜欢先看图再看文字说明';
        final input = File('${dir.path}/input.csv')
          ..writeAsStringSync(
            'id,question,前置问题,expect_visual,新会话,记忆\n'
            'sample,怎样整理访谈录音？,$fact|接着讲,no,3,yes\n'
            'other,换个例子,,maybe,,no\n',
          );
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final bodies = <String, Map>{};
        server.listen((request) async {
          final body =
              jsonDecode(await utf8.decoder.bind(request).join()) as Map;
          final q = clockBody(body['messages'].last['content']);
          bodies[q] = body;
          final reply = q == fact
              ? '好的。\n```json\n{"memory_candidates":[{"category":"preference","text":"$fact"}]}\n```'
              : '示例回复。';
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': reply},
                },
              ],
              'usage': {
                'prompt_tokens': 123,
                'completion_tokens': 8,
                'total_tokens': 131,
                if (q == fact) 'prompt_tokens_details': {'cached_tokens': 0},
                if (q == '接着讲') 'prompt_tokens_details': {'cached_tokens': 246},
                if (q == '怎样整理访谈录音？') ...{
                  'prompt_cache_hit_tokens': 82,
                  'prompt_tokens_details': {'cache_write_tokens': 17},
                },
              },
            }),
          );
          await request.response.close();
        });
        final result = await Process.run(
          'dart',
          [
            'tool/eval_run.dart',
            if (effort != null) ...['--effort', effort],
            if (effort == 'high') ...['--concurrency', '2'],
            input.path,
            'v2',
            out,
          ],
          environment: {
            'GUGA_EVAL_SMOKE': '1',
            'GUGA_EVAL_CACHE_CHECK': '1',
            'GUGA_EVAL_BASE_URL': 'http://127.0.0.1:${server.port}/v1',
            'GUGA_EVAL_API_KEY': 'local-eval-only',
            'GUGA_EVAL_MODEL': 'deepseek-v4-pro',
          },
          runInShell: Platform.isWindows,
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
        expect(bodies, hasLength(4));
        for (final body in bodies.values) {
          if (effort == 'none') {
            expect(body.keys, isNot(contains('thinking')));
            expect(body.keys, isNot(contains('reasoning_effort')));
          } else {
            expect(body['reasoning_effort'], effort ?? 'low');
            expect(body['thinking'], {'type': 'enabled'});
          }
        }
        final initial = bodies[fact]!['messages'] as List;
        final followUp = bodies['接着讲']!['messages'] as List;
        expect(conversationRows(initial), hasLength(2));
        final history = conversationRows(followUp);
        expect(history, hasLength(4));
        expect(history[1], initial.last);
        expect(history[2]['role'], 'assistant');
        expect(history[2]['content'], '好的。');
        expect(history.last['content'], sentText('接着讲'));
        final fresh = bodies['怎样整理访谈录音？']!['messages'] as List;
        expect(conversationRows(fresh), hasLength(2));
        expect(turnInstructions(fresh), contains(fact));
        expect(jsonEncode(conversationRows(fresh)), isNot(contains(fact)));
        for (final rows in [initial, followUp, fresh]) {
          expect(jsonEncode(rows.first), jsonEncode(initial.first));
          expect(rows.first['content'], isNot(contains(fact)));
          expect(rows.first['content'], isNot(contains('本轮开放的格式与操作：')));
          expect(turnInstructions(rows), contains('本轮开放的格式与操作：'));
        }
        expect(jsonEncode(bodies['换个例子']), isNot(contains(fact)));
        final metrics = File('$out/metrics.md').readAsStringSync();
        expect(
          metrics.split('\n').take(4).join(),
          contains('effort=${effort ?? "low"}'),
        );
        final rows = evalCsvRows(
          File('$out/turns.csv').readAsStringSync(),
        ).toList();
        final turns = rows
            .skip(1)
            .map((r) => Map.fromIterables(rows.first, r))
            .toList();
        expect(turns.map((r) => r['id']), [
          'sample',
          'sample',
          'sample',
          'other',
        ]);
        expect(turns.map((r) => r['session']), ['1', '1', '2', '1']);
        expect(turns.map((r) => r['turn']), ['1', '2', '3', '1']);
        expect(turns.first['remembered'], contains(fact));
        expect(turns.first['undoAvailable'], 'true');
        expect(turns.first['answer'], '好的。');
        expect(turns.first['original'], contains('memory_candidates'));
        expect(metrics, contains('|sample|1|2|3|completed|123|'));
        expect(turns[2]['memoryCount'], '1');
        expect(turns.last['memoryCount'], '0');
        expect(turns.last['undoAvailable'], 'false');
        expect(turns.first['cacheReadTokens'], '0');
        expect(turns.first['cacheHitRate'], '0.0');
        expect(turns[1]['cacheHitRate'], '');
        expect(turns[1]['cacheReadTokens'], '246');
        expect(turns[1]['cacheComparableRequests'], '0');
        expect(turns[1]['cacheAnomalies'], '1');
        expect(turns[2]['cacheHitRequests'], '1');
        expect(turns.first['cacheZeroRequests'], '1');
        expect(turns.last['cacheUnknownRequests'], '1');
        expect(metrics, contains('有效上报覆盖率 50.0%（2/4）'));
        expect(metrics, contains('请求命中率 50.0%（1/2）'));
        expect(metrics, contains('未知请求占比 25.0%（1/4）'));
        expect(metrics, contains('Token 命中率（仅有效上报） 33.3%（82/246）'));
        expect(metrics, contains('Token 命中率（未知按零） 22.2%（82/369）'));
        for (final file in Directory(out).listSync().whereType<File>()) {
          final text = utf8.decode(
            file.readAsBytesSync(),
            allowMalformed: true,
          );
          expect(text, isNot(contains('local-eval-only')));
          expect(text, isNot(contains('127.0.0.1:${server.port}')));
        }
        expect(turns.last['cacheReadTokens'], '');
        expect(turns.last['cacheHitRate'], '');
        expect(turns.last['cacheComparableRequests'], '0');
        for (final row in turns) {
          expect(row['skillsVariant'], 'A');
          expect(row['skillOffered'], 'false');
          expect(row['handbookBytes'], '12708');
          expect(row['usageRequests'], '1');
          expect(row['reportedRequests'], '1');
          expect(row['reportedOutputTokens'], '8');
          expect(row['cacheWriteTokens'], row == turns[2] ? '17' : '');
          expect(int.parse(row['estimatedInputTokens']!), greaterThan(0));
          expect(
            jsonDecode(row['requestUsage']!).single['reportedInputTokens'],
            123,
          );
          expect(row['status'], 'completed');
          expect(row['inputTokens'], '123');
          expect(row['reportedInputTokens'], '123');
          expect(row['modelRequests'], '1');
          expect(row['repairRequests'], '0');
          expect(row['repairUs'], '0');
          expect(row['firstFailureStage'], isEmpty);
          expect(int.parse(row['historyUs']!), isNonNegative);
          expect(int.parse(row['finalizeUs']!), greaterThan(0));
          expect(
            int.parse(row['firstContentMs']!),
            inInclusiveRange(
              int.parse(row['firstDispatchMs']!),
              int.parse(row['finalizeStartMs']!),
            ),
          );
          expect(
            int.parse(row['firstTextMs']!),
            inInclusiveRange(0, int.parse(row['elapsedMs']!)),
          );
          expect(File('$out/${row["answerFile"]}').existsSync(), isTrue);
        }
        expect(
          Directory(
            out,
          ).listSync().where((e) => e.path.contains('.eval-memory-')),
          isEmpty,
        );
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }

  test('M1 S8 公开原文和独立失败样本的汇总与实际渲染一致', () async {
    final root = Directory(
      'build/lang-smoke/outcomes-${DateTime.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    final sample = File(
      'test/fixtures/empty-figure-projectile.md',
    ).readAsStringSync();
    final input = File('${root.path}/input.csv')
      ..writeAsStringSync('id,question\nfixed,示例一\nsafe,示例二\nfailed,示例三\n');
    const corrected = '''```guga
{@state angle=35}{@const speed=20}{@const g=9.81}
<slider min={0} max={90} label="Angle" unit="°" bind:value={angle}/>
<metric label="Range" unit="m" value={speed*speed*Math.sin(2*angle*Math.PI/180)/g}/>
```''';
    final responses = [
      sample,
      corrected,
      sample,
      '```guga\n{@state angle=35}\n```',
      '```guga\n<unknown/>\n```',
      '```guga\n<unknown/>\n```',
    ];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var count = 0;
    server.listen((req) async {
      await req.drain<void>();
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'choices': [
            {
              'message': {'content': responses[count++]},
            },
          ],
        }),
      );
      await req.response.close();
    });
    final out = '${root.path}/out';
    Future<ProcessResult> run(String path, {bool resume = false}) =>
        Process.run(
          'dart',
          [
            'tool/eval_run.dart',
            if (resume) '--resume',
            input.path,
            'v2',
            path,
          ],
          environment: {
            'GUGA_EVAL_SMOKE': '1',
            'GUGA_EVAL_BASE_URL': 'http://127.0.0.1:${server.port}/v1',
            'GUGA_EVAL_API_KEY': 'local-only',
            'GUGA_EVAL_MODEL': 'mock',
          },
          runInShell: Platform.isWindows,
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
    final result = await run(out);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    expect(count, 6);
    final csv = evalCsvRows(
      File('$out/summary.csv').readAsStringSync(),
    ).toList();
    final rows = csv
        .skip(1)
        .map((r) => Map.fromIterables(csv.first, r))
        .toList();
    expect(rows.map((r) => r['repairSucceeded']), ['true', 'false', 'false']);
    expect(rows.map((r) => r['successAfter']), ['1', '0', '0']);
    expect(rows.map((r) => r['repairedFigures']), ['1', '0', '0']);
    expect(rows.map((r) => r['safeDegraded']), ['0', '1', '0']);
    expect(rows.map((r) => r['deliveryFailed']), ['0', '0', '1']);
    final metrics = File('$out/metrics.md').readAsStringSync();
    for (final outcome in ['修复成功', '安全降级', '仍然失败']) {
      expect(metrics, contains('$outcome次数：1'));
    }
    expect(metrics, contains('修复触发次数：3'));
    expect(metrics, contains('修复触发次数：3 轮'));
    expect(metrics, contains('修复成功次数：1 轮'));
    expect(metrics, contains('修复成功图数：1 张'));
    expect(metrics, contains('渲染成功率（最终）：33.3%（1/3）'));
    // 旧汇总曾在最终 0 张图可见时仍记修复成功。续跑要同时校正表行和汇总。
    final legacy = Directory('${root.path}/legacy')..createSync();
    final file = File('${legacy.path}/summary.csv');
    final width = csv.first.indexOf('repairedFigures');
    for (final row in csv.skip(1)) {
      row[csv.first.indexOf('repairSucceeded')] = 'true';
    }
    file.writeAsStringSync(
      csv.map((r) => evalCsvRow(r.take(width))).join('\r\n'),
    );
    final resumed = await run(legacy.path, resume: true);
    expect(resumed.exitCode, 0, reason: '${resumed.stdout}\n${resumed.stderr}');
    expect(count, 6);
    final converted = evalCsvRows(file.readAsStringSync()).toList();
    expect(
      converted.skip(1).map((r) => r[csv.first.indexOf('repairSucceeded')]),
      ['true', 'false', 'false'],
    );
    for (final row in converted.skip(1)) {
      expect(row, hasLength(converted.first.length));
    }
    final report = File('${legacy.path}/metrics.md').readAsStringSync();
    expect(report, contains('修复成功次数：1'));
    expect(report, contains('仍然失败次数：2'));
    expect(report, contains('3 轮旧记录缺少送修图数'));
    expect(report, contains('有效上报覆盖率 无可计算数据'));

    // 旧表保留了请求明细，但曾将超额读取计入比值。
    final oldTurns = csv.first.indexOf('turns');
    csv[1][oldTurns] = jsonEncode([
      {
        'cacheHitRate': 2.0,
        'cacheComparableRequests': 1,
        'cacheComparableReadTokens': 20,
        'cacheComparableInputTokens': 10,
        'requestUsage': [
          {
            'reportedInputTokens': 10,
            'cacheReadTokens': 20,
            'cacheAnomalies': 1,
          },
        ],
      },
    ]);
    file.writeAsStringSync(csv.map(evalCsvRow).join('\r\n'));
    final rerun = await run(legacy.path, resume: true);
    expect(rerun.exitCode, 0, reason: '${rerun.stdout}\n${rerun.stderr}');
    expect(count, 6);
    final rebuilt = evalCsvRows(
      File('${legacy.path}/turns.csv').readAsStringSync(),
    ).toList();
    final first = Map.fromIterables(rebuilt.first, rebuilt[1]);
    expect(first['cacheHitRate'], '');
    expect(first['cacheComparableRequests'], '0');
    expect(first['cacheAnomalies'], '1');
    expect(first['cacheReadTokens'], '20');

    // M2A S10。一轮有两张图修复成功，轮数与图数不能共用分母。
    input.writeAsStringSync('id,question\npair,同时修复\n');
    responses.addAll([
      '```guga\n<unknown/>\n```\n\n```guga\n<bad/>\n```',
      '```guga\n<text>甲</text>\n```\n\n```guga\n<text>乙</text>\n```',
    ]);
    final pair = '${root.path}/pair';
    final resultPair = await run(pair);
    expect(
      resultPair.exitCode,
      0,
      reason: '${resultPair.stdout}\n${resultPair.stderr}',
    );
    expect(count, 8);
    final resultMetrics = File('$pair/metrics.md').readAsStringSync();
    expect(resultMetrics, contains('修复触发次数：1 轮'));
    expect(resultMetrics, contains('修复成功次数：1 轮'));
    expect(resultMetrics, contains('送修图数：2 张'));
    expect(resultMetrics, contains('修复成功图数：2 张'));
    stdout.writeln(resultMetrics);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('离线模拟异常不回显密钥，保留评测需要的状态和模型诊断', () async {
    const endpoint = (
      url: 'https://example.invalid/v1',
      key: 'test-secret-never-print',
      model: 'mock',
      effort: null,
    );
    final safe = isNot(contains(endpoint.key));
    final protectedError = throwsA(
      isA<AiEndpointException>().having((e) => e.message, 'message', safe),
    );
    for (final error in [
      HttpException('断开 ${endpoint.key}'),
      TlsException('失败 ${endpoint.key}'),
      ArgumentError.value(endpoint.key, 'Authorization'),
      FormatException('接口格式错误', endpoint.key),
    ]) {
      final client = _FailingClient(error);
      expect(evalFailureMessage(error), safe);
      await expectLater(testAiConnection(client, endpoint), protectedError);
      await expectLater(askAiEndpoint(client, endpoint, '测试'), protectedError);
      await expectLater(
        listAiModels(client, endpoint.url, endpoint.key),
        protectedError,
      );
    }
    final unknown = StateError('敏感请求头 ${endpoint.key}');
    expect(evalFailureMessage(unknown), safe);
    await expectLater(
      testAiConnection(_FailingClient(unknown), endpoint),
      protectedError,
    );
    final missing = completionProblem(400, 'model_not_found ${endpoint.key}');
    expect(missing.modelMissing, isTrue);
    expect(missing.statusCode, 400);
    expect(evalFailureMessage(missing), safe);
    expect(completionProblem(402, endpoint.key).statusCode, 402);
  });

  test('三进程分片、续跑、致命错误和评测超时', () async {
    final root = Directory(
      'build/lang-smoke/parallel-${DateTime.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    final input = File('${root.path}/input.csv')
      ..writeAsStringSync(
        'id,question,前置问题,expect_visual\na,a,,yes\nb,b,先看甲|再看乙,maybe\nc,c,,no\nd,d,,yes\ne,e,,maybe\nf,f,,no\n',
      );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var action = 'normal', active = 0, maximum = 0;
    final seen = <String>[];
    server.listen((req) async {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final question = clockBody(body['messages'].last['content']);
      if (question == 'b') {
        expect(
          conversationRows(body['messages']).length,
          greaterThanOrEqualTo(6),
        );
      }
      seen.add(question);
      active++;
      if (active > maximum) maximum = active;
      try {
        if (action == 'fatal' && question == 'b') {
          await Future<void>.delayed(const Duration(seconds: 1));
          req.response.statusCode = 402;
          req.response.write('{"error":"余额不足"}');
        } else {
          await Future<void>.delayed(
            Duration(
              milliseconds: action == 'timeout'
                  ? 1500
                  : action == 'fatal'
                  ? 6000
                  : 3000,
            ),
          );
          const content = '```guga\n<text>图</text>\n```';
          req.response.write(
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': content},
                },
              ],
            })}\n\ndata: [DONE]\n\n',
          );
        }
        await req.response.close();
      } on Object {
        // 客户端中途停止时，服务端写入可能失败。
      } finally {
        active--;
      }
    });
    final env = {
      'GUGA_EVAL_SMOKE': '1',
      'GUGA_EVAL_BASE_URL': 'http://127.0.0.1:${server.port}/v1',
      'GUGA_EVAL_API_KEY': 'local',
      'GUGA_EVAL_MODEL': 'mock',
    };
    Future<ProcessResult> run(List<String> args) => Process.run(
      'dart',
      ['tool/eval_run.dart', ...args],
      environment: env,
      runInShell: Platform.isWindows,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    final out = '${root.path}/out';
    final first = await run([
      '--concurrency',
      '3',
      '--model-timeout',
      '10',
      input.path,
      'v2',
      out,
    ]);
    expect(first.exitCode, 0, reason: '${first.stdout}\n${first.stderr}');
    expect(maximum, greaterThanOrEqualTo(2), reason: '多个请求应实际重叠');
    expect(seen.where((q) => q == '先看甲'), hasLength(1));
    expect(seen.where((q) => q == '再看乙'), hasLength(1));
    final text = File('$out/summary.csv').readAsStringSync();
    final positions = [
      'a',
      'b',
      'c',
      'd',
      'e',
      'f',
    ].map((id) => text.indexOf('"$id"')).toList();
    expect(positions.every((p) => p >= 0), isTrue);
    expect(positions, List.of(positions)..sort());
    expect(text, contains('elapsedSeconds'));
    expect(
      File('$out/metrics.md').readAsStringSync(),
      contains('超过 2 分钟的题数：0'),
    );
    for (final id in ['a', 'b', 'c', 'd', 'e', 'f']) {
      expect(File('$out/$id.md').existsSync(), isTrue);
      expect(File('$out/$id-1.png').existsSync(), isTrue);
    }
    expect(
      Directory(out).listSync().where((f) => f.path.contains('.eval-shards-')),
      isEmpty,
    );
    expect('${first.stdout}${first.stderr}', contains('[1/3]'));
    final savedRows = evalCsvRows(text).toList();
    final elapsedIndex = savedRows.first.indexOf('elapsedSeconds');
    expect(elapsedIndex, greaterThan(0));
    expect(double.parse(savedRows[1][elapsedIndex]), greaterThan(0));
    savedRows.last[elapsedIndex] = '121';
    savedRows.removeWhere((row) => row.first == 'b' || row.first == 'e');
    final retained = File('$out/a-1.png').readAsBytesSync();
    File(
      '$out/summary.csv',
    ).writeAsStringSync(savedRows.map(evalCsvRow).join('\r\n'));
    seen.clear();
    final again = await run([
      '--concurrency',
      '3',
      '--resume',
      input.path,
      'v2',
      out,
    ]);
    expect(again.exitCode, 0, reason: '${again.stdout}\n${again.stderr}');
    expect(seen.toSet(), {'先看甲', '再看乙', 'b', 'e'});
    expect(File('$out/a-1.png').readAsBytesSync(), retained);
    expect(
      File('$out/metrics.md').readAsStringSync(),
      contains('超过 2 分钟的题数：1'),
    );
    action = 'fatal';
    seen.clear();
    final bad = await run([
      '--concurrency',
      '3',
      input.path,
      'v2',
      '${root.path}/fatal',
    ]);
    expect(bad.exitCode, isNot(0));
    expect('${bad.stdout}${bad.stderr}', contains('余额不足（402）'));
    expect(seen, contains('b'));
    expect(seen, isNot(contains('e')));
    expect(
      File('${root.path}/fatal/summary.csv').readAsStringSync(),
      contains('completed'),
    );
    expect(File('${root.path}/fatal/metrics.md').existsSync(), isTrue);
    expect(
      Directory(
        '${root.path}/fatal',
      ).listSync().where((f) => f.path.contains('.eval-shards-')),
      isEmpty,
    );
    action = 'timeout';
    seen.clear();
    final slow = File('${root.path}/slow.csv')
      ..writeAsStringSync('id,question\nx,x\n');
    final slowOut = '${root.path}/slow';
    final timed = await run(['--model-timeout', '1', slow.path, 'v2', slowOut]);
    expect(timed.exitCode, 0, reason: '${timed.stdout}\n${timed.stderr}');
    expect(
      File('$slowOut/summary.csv').readAsStringSync(),
      contains('request_failed'),
    );
    final extended = await run([
      '--model-timeout',
      '5',
      '--resume',
      slow.path,
      'v2',
      slowOut,
    ]);
    expect(
      extended.exitCode,
      0,
      reason: '${extended.stdout}\n${extended.stderr}',
    );
    expect(
      File('$slowOut/summary.csv').readAsStringSync(),
      contains('completed'),
    );
    final attempts = evalCsvRows(
      File('$slowOut/turns.csv').readAsStringSync(),
    ).toList();
    expect(attempts.skip(1).map((r) => r[attempts.first.indexOf('status')]), [
      'request_failed',
      'completed',
    ]);
    expect(attempts.skip(1).map((r) => r[attempts.first.indexOf('attempt')]), [
      '1',
      '2',
    ]);
    expect(attempts.last[attempts.first.indexOf('reportedInputTokens')], '');
    expect(
      int.parse(attempts.last[attempts.first.indexOf('inputTokens')]),
      greaterThan(0),
    );
    expect(AgentBudget().deadline, const Duration(minutes: 3));
    final normal = await run([slow.path, 'v2', '${root.path}/default']);
    expect(normal.exitCode, 0, reason: '${normal.stdout}\n${normal.stderr}');
    expect(
      File('${root.path}/default/summary.csv').readAsStringSync(),
      contains('completed'),
    );
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('402 中止、500 继续、续跑仅重试未完成题并生成指标', () async {
    final root = Directory(
      'build/lang-smoke/resume-${DateTime.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    final csv = File('${root.path}/input.csv')
      ..writeAsStringSync(
        'id,question,expect_visual\none,one,yes\ntwo,two,yes\nthree,three,no\nfour,four,maybe\n',
      );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final seen = <String>[];
    var mode = 'fatal';
    server.listen((req) async {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final question = clockBody(body['messages'].last['content']);
      seen.add(question);
      final status = mode == 'fatal' && question == 'two'
          ? 402
          : mode == 'ordinary' && question == 'two'
          ? 500
          : 200;
      req.response.statusCode = status;
      if (status != 200) {
        req.response.write('{"error":{"message":"error"}}');
      } else {
        final reply = question == 'one'
            ? '```guga\n<box extra={1}>图</box>\n```'
            : '纯文字';
        req.response.write(
          'data: ${jsonEncode({
            'choices': [
              {
                'delta': {'content': reply},
              },
            ],
          })}\n\ndata: [DONE]\n\n',
        );
      }
      await req.response.close();
    });
    final env = {
      'GUGA_EVAL_SMOKE': '1',
      'GUGA_EVAL_BASE_URL': 'http://127.0.0.1:${server.port}/v1',
      'GUGA_EVAL_API_KEY': 'local',
      'GUGA_EVAL_MODEL': 'mock',
    };
    final out = '${root.path}/out';
    Future<ProcessResult> run({bool resume = false}) => Process.run(
      'dart',
      ['tool/eval_run.dart', if (resume) '--resume', csv.path, 'v2', out],
      environment: env,
      runInShell: Platform.isWindows,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    final first = await run();
    expect(
      first.exitCode,
      isNot(0),
      reason: '${first.stdout}\n${first.stderr}',
    );
    expect('${first.stdout}${first.stderr}', contains('余额不足（402），已完成 1/4'));
    expect(seen, ['one', 'two']);
    final original = File('$out/one.md').readAsBytesSync();
    final picture = File('$out/one-1.png').readAsBytesSync();
    mode = 'ordinary';
    seen.clear();
    final second = await run(resume: true);
    expect(second.exitCode, 0, reason: '${second.stdout}\n${second.stderr}');
    // 持续 500 在同一次尝试内重发两次，耗尽后才继续后两题。402 仍只发一次。
    expect(seen, ['two', 'two', 'two', 'three', 'four']);
    final rows = evalCsvRows(
      File('$out/turns.csv').readAsStringSync(),
    ).toList();
    final failed = rows.skip(1).where((row) => row.first == 'two').toList();
    for (final field in ['modelRequests', 'usageRequests']) {
      expect(failed.map((row) => row[rows.first.indexOf(field)]), ['1', '3']);
    }
    expect(
      File('$out/summary.csv').readAsStringSync(),
      contains('request_failed'),
    );
    expect(
      File('$out/metrics.md').readAsStringSync(),
      contains('首次应出图率：100.0%（1/1）'),
    );
    mode = 'ok';
    seen.clear();
    final third = await run(resume: true);
    expect(third.exitCode, 0, reason: '${third.stdout}\n${third.stderr}');
    expect(seen, ['two']);
    expect(File('$out/one.md').readAsBytesSync(), original);
    expect(File('$out/one-1.png').readAsBytesSync(), picture);
    final metrics = File('$out/metrics.md').readAsStringSync();
    expect(metrics, contains('已完成 4/4'));
    expect(metrics, contains('首次应出图率：50.0%（1/2）'));
    expect(metrics, contains('误出图率：0.0%（0/1）'));
    expect(metrics, contains('未知属性警告数：1'));
    // P7 及更早的汇总没有 status 和逐图列，依然可以直接续跑。
    final old = Directory('${root.path}/old')..createSync();
    File('${old.path}/summary.csv').writeAsStringSync(
      'id,parsed,runtimeError,warnings,fences,controls,drivesOutput,errors,parsedBefore,parsedAfter,repairAttempted,repairSucceeded,unfenced,staticStateWarnings,samples,inspectionWarnings\r\n'
      '"one","true","false","1","1","0","[]","","true","true","false","false","0","0","0",""\r\n',
    );
    File('$out/one.md').copySync('${old.path}/one.md');
    File('$out/one-1.png').copySync('${old.path}/one-1.png');
    seen.clear();
    final upgraded = await Process.run(
      'dart',
      ['tool/eval_run.dart', '--resume', csv.path, 'v2', old.path],
      environment: env,
      runInShell: Platform.isWindows,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    expect(
      upgraded.exitCode,
      0,
      reason: '${upgraded.stdout}\n${upgraded.stderr}',
    );
    expect(seen, ['two', 'three', 'four']);
    expect(
      File('${old.path}/metrics.md').readAsStringSync(),
      contains('旧记录缺少逐图数据'),
    );
    expect(File('${old.path}/one.md').readAsBytesSync(), original);
    expect(File('${old.path}/one-1.png').readAsBytesSync(), picture);
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('离线重放逐图记录溢出首因，错误卡和正常图都生成截图', () async {
    final root = Directory(
      'build/lang-smoke/render-${DateTime.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    File('${root.path}/pair.md').writeAsStringSync(
      '```guga\n<box height={1}><box height={42}/></box>\n```\n正文\n```guga\n<text>正常图</text>\n```',
    );
    File('${root.path}/metrics.md').writeAsStringSync('已有统计，不是题目');
    final out = '${root.path}/out';
    final result = await Process.run(
      'dart',
      ['tool/eval_run.dart', '--replay', root.path, out],
      runInShell: Platform.isWindows,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    expect(File('$out/metrics.md').readAsStringSync(), contains('渲染成功率（最终）'));
    expect(File('$out/cache-probe.json').existsSync(), isFalse);
    final csv = File('$out/summary.csv').readAsStringSync();
    expect(csv, contains('"pair","true","true","0","2"'));
    expect(csv, isNot(contains('"metrics"')));
    expect(csv, contains('RenderFlex overflowed by 41 pixels'));
    expect(csv, isNot(contains('Multiple exceptions')));
    for (final i in [1, 2]) {
      expect(File('$out/pair-$i.png').lengthSync(), greaterThan(1000));
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('两条本地输入跑通命令行、多轮、错误卡与 PNG，拒绝旧生成入口', () async {
    final root = Directory('build/lang-smoke')..createSync(recursive: true);
    final csv = File('${root.path}/input.csv')
      ..writeAsStringSync(
        'id,question,前置问题\r\none,"图示, ""A""",先看甲|再看乙\r\ntwo,展示异常,\r\n',
      );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requests = <Map>[];
    const ok =
        '前文\n```guga\n{@state x=1}<slider bind:value={x}/><text>{x}</text><button onClick={()=>x=0}>复位</button>\n```\n后文\n<card>{@state t=0}<text>{t}</text></card>';
    const invalid =
        '```guga\n<unknown/>\n```\n```guga\n<text>{null.x}</text>\n```\n```guga\n<box extra={0}>内容</box>\n```';
    server.listen((req) async {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      requests.add(body);
      expect(
        req.headers.value(HttpHeaders.authorizationHeader),
        'Bearer local-only',
      );
      expect(body['model'], 'mock');
      final question = (body['messages'] as List).length == 1
          ? body['messages'].single['content']
          : clockBody(body['messages'].last['content']);
      final reply = question.toString().startsWith('按所列顺序逐一修复 2 张图')
          ? '```guga\n<card>修复完成</card>\n```'
          : question == '展示异常'
          ? invalid
          : question == '图示, "A"'
          ? ok
          : '前置回复';
      req.response.headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
      req.response.write(
        'data: ${jsonEncode({
          'choices': [
            {
              'delta': {'content': reply},
            },
          ],
        })}\n\ndata: [DONE]\n\n',
      );
      await req.response.close();
    });
    final missing = await Process.run(
      'dart',
      ['tool/eval_run.dart', csv.path],
      environment: const {
        'GUGA_EVAL_BASE_URL': '',
        'GUGA_EVAL_API_KEY': '',
        'GUGA_EVAL_MODEL': '',
      },
      runInShell: Platform.isWindows,
      stderrEncoding: utf8,
    );
    expect(missing.exitCode, 64);
    for (final variable in [
      'GUGA_EVAL_BASE_URL',
      'GUGA_EVAL_API_KEY',
      'GUGA_EVAL_MODEL',
    ]) {
      expect(missing.stderr, contains(variable));
    }
    for (final mode in ['legacy', 'v2']) {
      requests.clear();
      final out = Directory(
        '${root.path}/$mode-${DateTime.now().microsecondsSinceEpoch}',
      );
      final result = await Process.run(
        'dart',
        ['tool/eval_run.dart', csv.path, mode, out.path],
        environment: {
          'GUGA_EVAL_SMOKE': '1',
          'GUGA_EVAL_BASE_URL': 'http://127.0.0.1:${server.port}/v1',
          'GUGA_EVAL_API_KEY': 'local-only',
          'GUGA_EVAL_MODEL': 'mock',
        },
        runInShell: Platform.isWindows,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      if (mode == 'legacy') {
        expect(result.exitCode, 64);
        expect(requests, isEmpty);
        expect(out.existsSync(), isFalse);
        continue;
      }
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(requests, hasLength(5));
      expect(
        requests.last['messages'].single['content'],
        contains('<unknown/>'),
      );
      expect(requests.last.containsKey('tools'), isFalse);
      expect(
        File('${out.path}/two.md.final.md').readAsStringSync(),
        invalid.replaceFirst('<unknown/>', '<card>修复完成</card>'),
      );
      final rows = conversationRows(requests[2]['messages']);
      expect(rows, hasLength(6));
      expect(rows[1]['content'], sentText('先看甲'));
      expect(rows[3]['content'], sentText('再看乙'));
      expect(rows.last['content'], sentText('图示, "A"'));
      expect(
        requests[2]['messages'][0]['content'].toString().startsWith('# 咕嘎图解手册'),
        isTrue,
      );
      expect(File('${out.path}/one.md').readAsStringSync(), ok);
      expect(File('${out.path}/two.md').readAsStringSync(), invalid);
      final summary = File('${out.path}/summary.csv').readAsStringSync();
      expect(summary, contains('"one","true","false","1","1","2"'));
      expect(summary, contains('"false","false","1","1","6","静态状态 @state t'));
      expect(File('${out.path}/one-2.png').lengthSync(), greaterThan(1000));
      expect('""drivesOutput"":true'.allMatches(summary), hasLength(2));
      expect(summary, contains('"two","true","true","1","3","0"'));
      expect(summary, contains('"false","true","true","true","0","0"'));
      final metrics = File('${out.path}/metrics.md').readAsStringSync();
      expect(metrics, contains('修复触发次数：1'));
      expect(metrics, contains('修复成功次数：1'));
      expect(metrics, contains('渲染成功率（修复前）：60.0%（3/5）'));
      expect(metrics, contains('渲染成功率（最终）：80.0%（4/5）'));
      expect(metrics, contains('首次应出图率：未提供 expect_visual'));

      for (final i in [1, 2, 3]) {
        final target = '${out.path}/two-$i';
        final before = File('$target-before.png').readAsBytesSync();
        final after = File('$target-after.png').readAsBytesSync();
        expect(after, File('$target.png').readAsBytesSync());
        if (i == 1) {
          expect(after, isNot(before));
        } else {
          expect(after, before);
        }
      }
      for (final name in ['one-1', 'two-1', 'two-2', 'two-3']) {
        final bytes = File('${out.path}/$name.png').readAsBytesSync();
        expect(bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
        expect(bytes.length, greaterThan(1000));
      }
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}
