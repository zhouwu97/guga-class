import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/completion.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'ai_loopback.dart';

const conflict = {
  'error': {
    'message':
        "On this model, function tools conflict with the requested 'reasoning_effort' in Chat Completions. ... check whether /v1/responses supports your model and settings.",
    'param': 'reasoning_effort',
    'type': 'invalid_request_error',
    'code': null,
  },
};

Data done(List<Data> output) => {
  'status': 'completed',
  'output': output,
  'model': 'test',
  'usage': {
    'input_tokens': 110,
    'output_tokens': 20,
    'input_tokens_details': {'cached_tokens': 90, 'cache_write_tokens': 12},
    'output_tokens_details': {'reasoning_tokens': 15},
  },
};
Data message(String text, {String phase = 'final_answer'}) => {
  'type': 'message',
  'phase': phase,
  'role': 'assistant',
  'content': [
    {'type': 'output_text', 'text': text},
  ],
};
Data call(int i) => {
  'type': 'function_call',
  'id': 'fc_$i',
  'call_id': 'call_$i',
  'name': 'calculate',
  'arguments': jsonEncode({
    'expr': {
      'op': 'add',
      'args': [i, 2],
    },
  }),
};
const thought = {
  'type': 'reasoning',
  'id': 'rs_1',
  'encrypted_content': 'SECRET-BLOB',
  'summary': [
    {'type': 'summary_text', 'text': '核对数字'},
  ],
  'content': [
    {'type': 'reasoning_text', 'text': 'PRIVATE'},
  ],
};
String sse(Data event) => 'data: ${jsonEncode(event)}\n\n';
void main() {
  late ModelLoopback server;
  late HttpClient client;
  late AgentRun run;
  late AiEndpoint e;
  var allowed = true;
  setUp(() async {
    server = await ModelLoopback.start();
    client = HttpOverrides.runWithHttpOverrides(HttpClient.new, LoopbackHttp());
    addTearDown(() => client.close(force: true));
    e = (url: server.endpoint.url, model: 'test', key: 'local', effort: 'low');
    run = AgentRun('responses')..start();
    run.adapter = ModelAdapter(e);
    addTearDown(run.finish);
    allowed = true;
  });
  Future<Completion> send() => runAgent(
    client,
    e,
    LocalTerm.create('测试'),
    [
      {'role': 'user', 'content': '帮我核算五加九'},
    ],
    budget: 32000,
    run: run,
    onTool: (_) {},
    update: (_) {},
    stillActive: () => true,
    memorySection: '授权内容',
    memoryCurrent: () => allowed,
  );
  void reply(Data body, {int status = 200}) {
    server.replies.add((res) {
      res.statusCode = status;
      res.write(jsonEncode(body));
    });
  }

  void switchRoute() => reply(conflict, status: 400);

  test('中转明确拒绝，直接切一次，同根地址成功才记住', () async {
    switchRoute();
    reply(done([message('十四')]));
    final result = await send();
    expect(result.text, '十四');
    expect(server.paths, ['/v1/chat/completions', '/v1/responses']);
    final second = server.bodies.last;
    expect(second['reasoning'], {'effort': 'low', 'summary': 'auto'});
    expect(second['store'], false);
    expect(second['include'], ['reasoning.encrypted_content']);
    for (final key in [
      'previous_response_id',
      'prompt_cache_key',
      'messages',
      'stream_options',
      'reasoning_effort',
    ]) {
      expect(second.containsKey(key), false);
    }
    expect(second['tools'].first['name'], isNotNull);
    expect(second['parallel_tool_calls'], true);
    expect(run.adapter!.snapshot['responses'], true);
    expect(result.contextUsage, 130);
    expect(result.cacheReadTokens, 90);
    expect(result.cacheWriteTokens, 12);
    expect(result.reportedUsage!.counts['reasoningTokens'], 15);
  });
  test('中转没有 Responses，如实报错而且不记住', () async {
    switchRoute();
    reply({
      'error': {'message': 'wrong route'},
    }, status: 404);
    await expectLater(
      send(),
      throwsA(
        isA<AiEndpointException>().having((x) => x.statusCode, 'status', 404),
      ),
    );
    expect(server.paths, ['/v1/chat/completions', '/v1/responses']);
    expect(run.adapter!.snapshot['responses'], isNull);
  });

  test('工具并行按原顺序回传密文、进度与 call_id，摘要可见，私有内容不进入历史', () async {
    switchRoute();
    reply(
      done([thought, message('稍等', phase: 'commentary'), call(1), call(2)]),
    );
    reply(done([message('完成')]));
    final result = await send();
    expect(result.text, '完成');
    final input = server.bodies.last['input'] as List;
    final offset = input.indexWhere((m) => m['type'] == 'reasoning');
    expect(offset, greaterThan(0));
    expect(input[offset]['encrypted_content'], 'SECRET-BLOB');
    expect(input[offset + 1]['phase'], 'commentary');
    expect(input.skip(offset + 2).take(4).map((m) => m['call_id']), [
      'call_1',
      'call_2',
      'call_1',
      'call_2',
    ]);
    expect(jsonEncode(input), isNot(contains('PRIVATE')));
    expect(
      jsonEncode([run.metrics, run.adapter!.snapshot, result.toolHistory]),
      isNot(contains('SECRET-BLOB')),
    );
  });

  Future<Completion> parse(
    List<Data> events, {
    void Function(Completion)? update,
  }) => readCompletion(
    Stream.value(utf8.encode(events.map(sse).join())),
    update ?? (_) {},
    responses: true,
  );
  test('增量与完成项去重，公开摘要可见，进度不混入最终答案', () async {
    final seen = <String>[];
    final result = await parse([
      {
        'type': 'response.output_item.added',
        'output_index': 0,
        'item': {'type': 'reasoning', 'id': 'rs_1'},
      },
      {
        'type': 'response.reasoning_text.delta',
        'output_index': 0,
        'delta': 'PRIVATE',
      },
      {
        'type': 'response.reasoning_summary_text.delta',
        'output_index': 0,
        'delta': '核对',
      },
      {'type': 'response.output_item.done', 'output_index': 0, 'item': thought},
      {
        'type': 'response.output_item.added',
        'output_index': 1,
        'item': message('', phase: 'commentary'),
      },
      {'type': 'response.output_text.delta', 'output_index': 1, 'delta': '稍等'},
      {'type': 'response.output_text.delta', 'output_index': 2, 'delta': '答'},
      {
        'type': 'response.completed',
        'response': done([
          thought,
          message('稍等', phase: 'commentary'),
          message('答案'),
        ]),
      },
    ], update: (c) => seen.add(c.publicReasoning + c.text));
    expect(result.text, '答案');
    expect(result.publicReasoning, '核对数字');
    expect(result.reasoning, isEmpty);
    expect(seen, contains('核对'));
    expect(seen.join(), isNot(matches('.*(PRIVATE|SECRET|稍等).*')));
  });
  test('并行调用参数交错、完成事件没有 output 仍按索引归并', () async {
    final result = await parse([
      for (final i in [1, 2])
        {
          'type': 'response.output_item.added',
          'output_index': i,
          'item': {...call(i), 'arguments': ''},
        },
      for (final i in [2, 1])
        {
          'type': 'response.function_call_arguments.delta',
          'item_id': 'fc_$i',
          'output_index': i,
          'delta': '{"i":',
        },
      for (final i in [1, 2])
        {
          'type': 'response.function_call_arguments.delta',
          'item_id': 'fc_$i',
          'output_index': i,
          'delta': '$i}',
        },
      {'type': 'response.completed', 'response': done([])},
    ]);
    expect(result.calls.values.map((c) => c['function']['arguments']), [
      '{"i":1}',
      '{"i":2}',
    ]);
  });
  test('未完成、失败和断流均不执行残缺工具，保留长度截断正文和用量', () async {
    Completion? partial;
    await expectLater(
      parse([
        {
          'type': 'response.incomplete',
          'response': {
            ...done([message('前半'), call(1)]),
            'status': 'incomplete',
            'incomplete_details': {'reason': 'max_output_tokens'},
          },
        },
      ], update: (c) => partial = c),
      throwsA(isA<AiEndpointException>()),
    );
    expect(partial!.text, '前半');
    expect(partial!.finishReason, 'length');
    expect(partial!.contextUsage, 130);
    await expectLater(
      parse([
        {
          'type': 'response.failed',
          'response': {
            'error': {'message': 'SECRET'},
          },
        },
      ]),
      throwsA(
        isA<AiEndpointException>().having(
          (e) => e.message,
          'redacted',
          isNot(contains('SECRET')),
        ),
      ),
    );
    await expectLater(
      parse([
        {'type': 'error', 'code': 'server_error'},
      ]),
      throwsA(isA<AiEndpointException>().having((e) => e.busy, 'retry', true)),
    );
    await expectLater(
      parse([
        {'type': 'response.output_text.delta', 'delta': '开头'},
      ]),
      throwsA(isA<IncompleteCompletion>()),
    );
  });

  void remembered() =>
      run.adapter = ModelAdapter(e, saved: {'responses': true});
  test('拒绝摘要只撤掉 summary，保留工具和 effort', () async {
    remembered();
    reply({
      'error': {
        'param': 'reasoning.summary',
        'message':
            'organization must be verified to generate reasoning summaries',
      },
    }, status: 400);
    reply(done([message('答')]));
    expect((await send()).text, '答');
    expect(server.paths, ['/v1/responses', '/v1/responses']);
    expect(server.bodies.last['reasoning'], {'effort': 'low'});
    expect(server.bodies.last['tools'], server.bodies.first['tools']);
  });
  test('解密拒绝撤下密文重发一次，不重做工具', () async {
    remembered();
    reply(done([thought, call(1)]));
    reply({
      'error': {'code': 'invalid_encrypted_content'},
    }, status: 400);
    reply(done([message('答')]));
    expect((await send()).text, '答');
    expect(server.bytes, hasLength(3));
    final before = server.bodies[1]['input'] as List;
    expect(jsonEncode(before), contains('SECRET-BLOB'));
    expect(
      server.bodies.last['input'],
      before.where((v) => v['type'] != 'reasoning').toList(),
    );
  });
  test('拒绝摘要等待期间撤回授权，停止发送', () async {
    remembered();
    reply(done([thought, call(1)]));
    server.replies.add((res) {
      allowed = false;
      res.statusCode = 400;
      res.write('{"error":{"param":"reasoning.summary"}}');
    });
    await expectLater(send(), throwsA(isA<AiEndpointException>()));
    expect(server.paths, ['/v1/responses', '/v1/responses']);
  });
  test('流内临时错误遵守 Retry-After，同一协议重试', () async {
    remembered();
    server.replies.add((res) {
      res.headers.set('Retry-After', '0');
      res.write(sse({'type': 'error', 'code': 'server_error'}));
    });
    reply(done([message('完成')]));
    expect((await send()).text, '完成');
    expect(server.paths, ['/v1/responses', '/v1/responses']);
    expect(server.bytes.first, server.bytes.last);
  });
  test('不完整的调用断流后原请求重发，收到完整调用才能执行', () async {
    remembered();
    server.replies.add((res) {
      res.headers.set('Retry-After', '0');
      res.write(
        sse({
          'type': 'response.output_item.added',
          'output_index': 0,
          'item': call(1),
        }),
      );
      res.write('data: [DONE]\n\n');
    });
    reply(done([message('完成')]));
    expect((await send()).text, '完成');
    expect(server.bytes, hasLength(2));
    expect(server.bytes.first, server.bytes.last);
  });
  for (final status in [401, 403, 429, 408]) {
    test('状态 $status 不触发协议切换', () async {
      reply(conflict, status: status);
      await expectLater(send(), throwsA(isA<AiEndpointException>()));
      expect(server.paths, ['/v1/chat/completions']);
    });
  }
}
