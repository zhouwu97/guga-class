import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/token_usage.dart';
import 'package:guga_schedule/features/ai/web_search.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'ai_loopback.dart';
import 'ai_web_search_test.dart' show call, message;

Stream<List<int>> _events(List<Data> events) => Stream.value(
  utf8.encode(
    [
      for (final event in events) 'data: ${jsonEncode(event)}\n\n',
      'data: [DONE]\n\n',
    ].join(),
  ),
);

void main() {
  test('流内型号变化只使交付型号未知，正文和实际用量照常结算', () async {
    for (final last in [null, 'a-1', 'b-2', '不符合标识格式']) {
      final answer = await readCompletion(
        _events([
          {
            'model': 'a-1',
            'choices': [
              {
                'delta': {'content': '收到'},
              },
            ],
          },
          {
            if (last != null) 'model': last,
            'choices': [],
            'usage': {'prompt_tokens': 13, 'completion_tokens': 2},
          },
        ]),
        (_) {},
      );
      expect(
        answer.responseModel,
        last == null || last == 'a-1' ? 'a-1' : null,
      );
      expect(answer.text, '收到');
      expect(answer.usage, 15);
      expect(answer.reportedUsage!.counts, isNot(contains('model')));
    }
  });

  test('重试前的错误响应与截断末帧上报分别记账，不释放预算', () async {
    final model = await ModelLoopback.start();
    model.replies.add((res) {
      res.statusCode = 400;
      res.write(
        jsonEncode({
          'error': {'message': 'stream_options unsupported'},
          'usage': {'prompt_tokens': 3, 'completion_tokens': 0},
        }),
      );
    });
    model.replies.add((res) {
      res.write(
        jsonEncode({
          'choices': [
            {
              'message': {'content': 'part'},
              'finish_reason': 'length',
            },
          ],
          'usage': {
            'prompt_tokens': 20,
            'completion_tokens': 4,
            'prompt_tokens_details': {'cached_tokens': 6},
          },
        }),
      );
    });
    final client = HttpOverrides.runWithHttpOverrides(
      HttpClient.new,
      LoopbackHttp(),
    );
    addTearDown(() => client.close(force: true));
    final budget = AgentBudget();
    await expectLater(
      runAgent(
        client,
        model.endpoint,
        LocalTerm.create('测试'),
        [
          {'role': 'user', 'content': '你好'},
        ],
        budget: 32000,
        budgetOverride: budget,
        update: (_) {},
        onTool: (_) {},
      ),
      throwsA(
        isA<AiEndpointException>().having(
          (e) => e.message,
          '原因',
          contains('输出达到限制'),
        ),
      ),
    );
    expect(model.bytes, hasLength(2));
    expect(budget.usageCounts['reportedRequests'], 2);
    expect(budget.usageCounts['reportedInputTokens'], 23);
    expect(budget.usageCounts['reportedOutputTokens'], 4);
    expect(budget.usageCounts['cacheComparableInputTokens'], 20);
    expect(budget.usageCounts['cacheComparableReadTokens'], 6);
    expect(
      budget.snapshot['input'],
      budget.usageCounts['estimatedInputTokens'],
    );
    expect(budget.counts['inputTokens'], isNull);
  });
  test('Responses 搜索只结算 response.completed.response 的用量', () async {
    const event = {
      'type': 'response.completed',
      'response': {
        'status': 'completed',
        'output': [call, message],
        'usage': {
          'input_tokens': 42,
          'output_tokens': 8,
          'input_tokens_details': {'cached_tokens': 6},
        },
      },
    };
    final budget = AgentBudget()..search(responses: true);
    await readSearchEvents(
      _events([event, event]),
      onStage: (_) {},
      active: () => budget.active,
      onUsage: budget.usage,
      onReport: budget.observe,
    );
    expect(budget.usageCounts['reportedRequests'], 1);
    expect(budget.usageCounts['reportedInputTokens'], 42);
    expect(budget.usageCounts['cacheReadTokens'], 6);
    expect(budget.snapshot['input'], 42);
    expect((Completion()..add(event)).cacheReadTokens, 6);
  });

  for (final scenario in ['简单问答', '计算工具', '兼容重试']) {
    test('开关观测请求逐字节、工具及预算相同：$scenario', () async {
      final model = await ModelLoopback.start();
      final term = LocalTerm.create('空白学期');
      final client = HttpOverrides.runWithHttpOverrides(
        HttpClient.new,
        LoopbackHttp(),
      );
      addTearDown(() => client.close(force: true));
      final multi = scenario == '计算工具', retry = scenario == '兼容重试';
      final n = multi || retry ? 2 : 1;
      Future<AgentBudget> send(bool enabled) async {
        final budget = AgentBudget(
          observeUsage: enabled,
          policy: const TaskLimits(input: 50000, output: 7500),
        );
        if (retry) {
          model.replies.add((res) {
            res.statusCode = 400;
            res.write('stream_options unsupported');
          });
        }
        if (multi) {
          model.tool(
            'calculate',
            {
              'expr': {
                'op': 'add',
                'args': [1, 2],
              },
            },
            usage: {
              'input_tokens': 12,
              'cache_read_input_tokens': 5,
              'cache_creation_input_tokens': 4,
              'output_tokens': 6,
            },
          );
        }
        model.replies.add((res) {
          res.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          const last = {
            'usage': {
              'prompt_tokens': 60,
              'completion_tokens': 7,
              'prompt_tokens_details': {'cached_tokens': 0},
            },
          };
          res.write(
            'data: ${jsonEncode(ModelLoopback.answer("ok"))}\n\n'
            'data: ${jsonEncode(last)}\n\ndata: ${jsonEncode(last)}\n\ndata: [DONE]\n\n',
          );
        });
        final answer = await runAgent(
          client,
          model.endpoint,
          term,
          [
            {'role': 'user', 'content': multi ? '计算 1+2' : '你好'},
          ],
          budget: 32000,
          budgetOverride: budget,
          update: (_) {},
          onTool: (_) {},
        );
        expect(answer.text, 'ok');
        expect(answer.cacheReadTokens, enabled ? 0 : isNull);
        expect(model.replies, isEmpty);
        return budget;
      }

      final off = await send(false);
      expect(off.usageCounts, isEmpty);
      expect(off.requestUsage, isEmpty);
      final on = await send(true);
      expect(model.bytes, hasLength(2 * n));
      expect(model.bytes.skip(n), equals(model.bytes.take(n)));
      final bodies = model.bodies;
      for (var i = 0; i < n; i++) {
        expect(bodies[i]['tools'], bodies[i + n]['tools']);
        expect(bodies[i]['max_tokens'], bodies[i + n]['max_tokens']);
      }
      expect(on.snapshot..remove('spentMs'), off.snapshot..remove('spentMs'));
      expect(on.allocation(1, 7500), off.allocation(1, 7500));
      expect(on.usageCounts['usageRequests'], n);
      expect(on.usageCounts['reportedRequests'], multi ? 2 : 1);
      expect(on.usageCounts['reportedInputTokens'], multi ? 81 : 60);
      expect(on.usageCounts['reportedOutputTokens'], multi ? 13 : 7);
      expect(on.usageCounts['cacheReadTokens'], multi ? 5 : 0);
      expect(on.usageCounts['cacheWriteTokens'], multi ? 4 : isNull);
      if (multi) {
        expect(bodies[1]['messages'].last['role'], 'tool');
        expect(jsonDecode(bodies[1]['messages'].last['content'])['value'], 3);
        expect(on.counts['toolAttempts'], 1);
        expect(bodies[1]['max_tokens'], 3404);
      }
      if (retry) {
        expect(bodies.first, contains('stream_options'));
        expect(bodies[1], isNot(contains('stream_options')));
        expect(on.counts['compatibilityRetries'], 1);
        expect(on.requestUsage.first['reportedInputTokens'], isNull);
      }
    });
  }

  test('辅助请求单独上报输入，保留原预留和显式零', () async {
    final model = await ModelLoopback.start();
    model.reply(
      'ok',
      usage: {
        'prompt_tokens': 0,
        'prompt_tokens_details': {'cached_tokens': 0},
      },
    );
    final client = HttpOverrides.runWithHttpOverrides(
      HttpClient.new,
      LoopbackHttp(),
    );
    addTearDown(() => client.close(force: true));
    final budget = AgentBudget();
    await askAiEndpoint(
      client,
      model.endpoint,
      'test',
      budget: budget,
      inputTokens: 50,
    );
    expect(budget.usageCounts['reportedInputTokens'], 0);
    expect(budget.usageCounts['reportedOutputTokens'], isNull);
    expect(budget.usageCounts['cacheReadTokens'], 0);
    expect(budget.snapshot['input'], 50);
  });

  test('请求分母、部分上报与缓存同批分母彼此独立，异常不截断，恢复不依赖观测', () {
    final budget = AgentBudget()
      ..model(input: 80, output: 20)
      ..observe(const TokenUsage(input: 10, read: 15, output: 3))
      ..usage(10, 3)
      ..usage(10, 3)
      ..model(input: 70, output: 20)
      ..observe(const TokenUsage(input: 21))
      ..model(input: 60, output: 20)
      ..totalUsage(0)
      ..model(input: 50, output: 20)
      ..cancel()
      ..usage(123, 123);
    expect(budget.usageCounts, {
      'usageRequests': 4,
      'reportedRequests': 3,
      'estimatedInputTokens': 260,
      'reportedInputTokens': 31,
      'reportedOutputTokens': 3,
      'cacheReadTokens': 15,
      'cacheComparableRequests': 0,
      'cacheHitRequests': 0,
      'cacheZeroRequests': 0,
      'cacheUnknownRequests': 3,
      'cacheUnknownInputTokens': 131,
      'cacheEstimatedUnknownInputTokens': 110,
      'cacheAnomalies': 1,
    });
    expect(budget.snapshot['input'], 190);
    expect(budget.snapshot['output'], 63);
    expect(
      budget.snapshot.keys.toSet().intersection(
        budget.usageCounts.keys.toSet(),
      ),
      isEmpty,
    );
    expect(
      budget.counts.keys.toSet().intersection(budget.usageCounts.keys.toSet()),
      isEmpty,
    );
    final restored = AgentBudget.restore({
      ...budget.snapshot,
      for (final key in budget.usageCounts.keys) key: 'invalid',
    }, const TaskLimits());
    expect(restored.counts, budget.counts);
    expect(restored.usageCounts['usageRequests'], 0);
    expect(restored.usageCounts['cacheReadTokens'], isNull);
  });

  test('流式和整包都区分命中、零、未知及异常，读取不叠加，写入只计一次', () async {
    for (final stream in [true, false]) {
      final budget = AgentBudget();
      for (final fields in <Data>[
        {'prompt_cache_hit_tokens': 8, 'cache_write_tokens': 2},
        {
          'prompt_cache_hit_tokens': 9,
          'prompt_tokens_details': {
            'cached_tokens': 0,
            'cache_write_tokens': 4,
          },
        },
        {},
        {
          'prompt_tokens_details': {'cached_tokens': 11},
        },
        {'cache_read_input_tokens': 2},
      ]) {
        final packet = ModelLoopback.answer(
          '纸船在浅滩停下。',
          usage: {'prompt_tokens': 10, 'completion_tokens': 1, ...fields},
        );
        budget.model();
        await readCompletion(
          stream
              ? _events([packet])
              : Stream.value(utf8.encode(jsonEncode(packet))),
          (_) {},
          onReport: budget.observe,
        );
      }
      budget.model(input: 30);
      final counts = budget.usageCounts;
      expect(counts['cacheHitRequests'], 1);
      expect(counts['cacheZeroRequests'], 1);
      expect(counts['cacheUnknownRequests'], 2);
      expect(counts['cacheAnomalies'], 2);
      expect(counts['cacheComparableReadTokens'], 8);
      expect(counts['cacheComparableInputTokens'], 20);
      expect(counts['cacheUnknownInputTokens'], 40);
      expect(counts['cacheWriteTokens'], 6);
      expect(budget.requestUsage[1]['cacheReadTokens'], 0);
      expect(budget.requestUsage.last['cacheUnknownRequests'], 1);
    }
  });

  test('读取与写入合计超出输入时保留实报原值，剔除不可比的分子和分母', () {
    final budget = AgentBudget(observeUsage: true);
    for (final write in [20, 40, 101]) {
      budget.model();
      budget.observe(
        TokenUsage.parse({
          'prompt_tokens': 100,
          'completion_tokens': 1,
          if (write < 100) 'prompt_cache_hit_tokens': 80,
          'cache_write_tokens': write,
        }),
      );
    }
    final counts = budget.usageCounts;
    expect(counts['usageRequests'], 3);
    expect(counts['reportedInputTokens'], 300);
    expect(counts['cacheReadTokens'], 160);
    expect(counts['cacheWriteTokens'], 161);
    expect(counts['cacheAnomalies'], 2);
    expect(counts['cacheComparableRequests'], 1);
    expect(counts['cacheComparableReadTokens'], 80);
    expect(counts['cacheComparableInputTokens'], 100);
  });

  test('不同输入口径混报只留原值，错误读取类型不能触发备用字段', () {
    final mixed = TokenUsage.parse({
      'prompt_tokens': 10,
      'input_tokens': 20,
      'prompt_tokens_details': {'cached_tokens': 5},
    })!;
    expect(mixed.abnormal, isTrue);
    expect(mixed.read, 5);
    expect(mixed.counts['cacheComparableRequests'], isNull);
    final invalid = TokenUsage.parse({
      'prompt_tokens': 10,
      'prompt_tokens_details': {'cached_tokens': '0'},
      'prompt_cache_hit_tokens': 8,
    })!;
    expect(invalid.counts['cacheUnknownRequests'], 1);
    expect(invalid.read, isNull);
  });

  test('未收到用量即取消，迟到的拆分、总量和缓存均不计入', () {
    final budget = AgentBudget()
      ..model()
      ..cancel()
      ..observe(const TokenUsage(input: 10, read: 3, write: 0))
      ..usage(10, 1)
      ..totalUsage(11);
    expect(budget.usageCounts['usageRequests'], 1);
    expect(budget.usageCounts['reportedRequests'], 0);
    expect(budget.usageCounts['reportedInputTokens'], isNull);
    expect(budget.usageCounts['cacheReadTokens'], isNull);
    expect(budget.usageCounts['cacheWriteTokens'], isNull);
  });

  test('非流式 Chat、Responses、Anthropic 的总输入和读写按各自包含关系计算', () async {
    for (final (usage, input, read, write) in [
      (
        {
          'prompt_tokens': 30,
          'completion_tokens': 4,
          'prompt_tokens_details': {'cached_tokens': 11},
        },
        30,
        11,
        null,
      ),
      (
        {
          'input_tokens': 30,
          'output_tokens': 4,
          'input_tokens_details': {'cached_tokens': 0},
        },
        30,
        0,
        null,
      ),
      (
        {
          'input_tokens': 30,
          'output_tokens': 4,
          'cache_read_input_tokens': 11,
          'cache_creation_input_tokens': 9,
        },
        50,
        11,
        9,
      ),
    ]) {
      final result = await readCompletion(
        Stream.value(
          utf8.encode(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': 'ok'},
                },
              ],
              'usage': usage,
            }),
          ),
        ),
        (_) {},
      );
      expect(result.inputTokens, input);
      expect(result.outputTokens, 4);
      expect(result.cacheReadTokens, read);
      expect(result.cacheWriteTokens, write);
    }
  });

  test('缺失、负值和错误类型保持未知，单独上报的输入可用', () {
    for (final value in [null, -1, 0.5, '0', true]) {
      final result = Completion()
        ..add({
          'usage': {
            'prompt_tokens': 9,
            'completion_tokens': value,
            'prompt_tokens_details': {'cached_tokens': value},
            'total_tokens': value,
          },
        });
      expect(result.inputTokens, 9);
      expect(result.outputTokens, isNull);
      expect(result.cacheReadTokens, isNull);
      expect(result.cacheWriteTokens, isNull);
      expect(result.usage, isNull);
    }
    final empty = Completion()..add(<String, dynamic>{});
    expect(empty.inputTokens, isNull);
    expect(empty.cacheReadTokens, isNull);
  });
  test('流式中间累计值由最后完整上报替换，重复末块和不完整尾块不改变结果', () async {
    const last = {
      'choices': [],
      'usage': {'prompt_tokens': 40, 'completion_tokens': 7},
    };
    final result = await readCompletion(
      _events([
        {
          'choices': [
            {
              'delta': {'content': 'ok'},
            },
          ],
          'usage': {'prompt_tokens': 40, 'completion_tokens': 1},
        },
        last,
        last,
        {
          'usage': {'prompt_tokens': 99},
        },
      ]),
      (_) {},
    );
    expect(result.usage, 47);
    expect(result.inputTokens, 40);
    expect(result.outputTokens, 7);
  });
}
