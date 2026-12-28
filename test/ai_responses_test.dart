import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_reply.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/answer_sources.dart';
import 'package:guga_schedule/features/ai/completion.dart';
import 'package:guga_schedule/features/ai/generative_ui/figure_context.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/ai/reasoning_replay.dart';
import 'package:guga_schedule/features/ai/research.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/responses.dart';
import 'package:guga_schedule/features/ai/responses_replay.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/security/repair_privacy.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'package:guga_schedule/features/ai/web_search.dart';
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
  Future<Completion> send([String prompt = '帮我核算五加九']) => runAgent(
    client,
    e,
    LocalTerm.create('测试'),
    [
      {'role': 'user', 'content': prompt},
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

  for (final mode in ['原文', '图解补丁', '写入回执']) {
    test('交付后按正文核对密文来源 · $mode', () async {
      remembered();
      const prompt = '调整图解';
      const original = '<card><text>甲</text><metric value={2}/></card>\n';
      const patch = '```guga-patch\n[["甲","乙"]]\n```';
      const note = '课表没有改动。';
      final raw = mode == '图解补丁' ? patch : '说明文字';
      reply(done([thought, message(raw)]));
      final answer = await send(prompt);
      final native = ResponsesReplay.take(answer)!;
      final delivery = AgentReply(run: run, active: () => true, publish: (_) {})
        ..configure(question: prompt);
      addTearDown(delivery.close);
      if (mode == '图解补丁') {
        delivery.edit = FigureEditTarget(original, () => true)..sent = true;
      }
      if (mode == '写入回执') delivery.disclosure = note;
      final finalText = answer.text;
      delivery.assemble(answer);
      final body = await delivery.finalize(
        answer,
        question: prompt,
        budget: 32000,
        repair: (_) async => fail('不应另行送修'),
      );
      expect(finalText, raw);
      expect(server.paths, ['/v1/responses']);
      if (mode == '图解补丁') {
        expect(body, contains('<text>乙</text>'));
        expect(body, isNot(contains('guga-patch')));
      } else {
        expect(body, raw);
        if (mode == '写入回执') expect(delivery.disclosure, note);
      }
      final row = <String, dynamic>{'role': 'assistant', 'content': body};
      ReasoningReplay.save(
        run.adapter,
        {'role': 'user', 'content': prompt},
        row,
        native.text,
        AnswerSources(),
        credentials: const {},
        protected: SearchPrivacy(),
        term: LocalTerm.create('测试'),
        sessionId: 'test',
        finalText: finalText,
      );
      expect(row.containsKey('replay'), mode != '图解补丁');
      expect(row['content'], body);
      if (mode == '图解补丁') {
        expect(jsonEncode(row), isNot(contains('SECRET-BLOB')));
      }
    });
  }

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

  void official() {
    // 本地代理直接应答，不解析外部域名。
    client.findProxy = (_) => 'PROXY 127.0.0.1:${server.server.port}';
    e = (
      url: 'http://api.openai.com/v1/chat/completions/',
      model: 'test',
      key: 'local',
      effort: 'low',
    );
    run.adapter = ModelAdapter(e);
  }

  test('官方直连，首包直接用 Responses，连接测试走相同地址', () async {
    official();
    reply(done([message('十四')]));
    reply(done([message('收到')]));
    expect((await send()).text, '十四');
    expect((await testAiConnection(client, e)).streamed, false);
    expect(server.paths, ['/v1/responses', '/v1/responses']);
    expect(server.bodies.first['store'], false);
  });
  test('官方识图、窗口探测、周期提炼、压缩、修图都只发本次授权消息', () async {
    official();
    for (final text in [
      '识别',
      '{"context_window_tokens":8192}',
      '提炼',
      '摘要',
      '修好',
    ]) {
      reply(done([message(text)]));
    }
    expect(await askAiEndpoint(client, e, '课表', image: [1, 2, 3]), '识别');
    expect(await askAiContextWindow(client, e), 8192);
    expect(await askAiEndpoint(client, e, '提炼', maxOutput: 200), '提炼');
    expect(
      await askAiEndpoint(
        client,
        e,
        '压缩',
        summaryHistory: () => (
          rows: <Data>[
            {'role': 'system', 'content': '要求'},
          ],
          tokens: 88,
        ),
      ),
      '摘要',
    );
    expect(
      await repairUiCompletion(
        client,
        e,
        '修图',
        () => true,
        budget: run.budget,
        singleRequest: true,
        privacy: RepairPrivacy(
          endpoint: e,
          adapter: run.adapter,
          prompt: '修图',
          workspace: 'w',
          session: 's',
          current: () => MemoryPolicy(
            providerUrl: e.url,
            activeWorkspaceId: 'w',
            activeSessionId: 's',
          ),
        ),
      ),
      '修好',
    );
    expect(run.budget.counts['modelRequests'], 1);
    expect(run.budget.counts['repairRequests'], 1);
    expect(run.budget.counts['inputTokens'], 110);
    expect(run.budget.counts['outputTokens'], 20);
    expect(server.paths, List.filled(5, '/v1/responses'));
    expect(server.bodies.first['input'].single['content'].last, {
      'type': 'input_image',
      'image_url': 'data:image/jpeg;base64,AQID',
    });
    expect(server.bodies[2]['max_output_tokens'], 200);
    expect(server.bodies[3]['input'].first['role'], 'developer');
    expect(server.bodies.last['input'].single['content'], '修图');
    for (final (i, b) in server.bodies.indexed) {
      expect(b['store'], false);
      expect(b['stream'], i == 4);
      expect(b.containsKey('previous_response_id'), false);
    }
  });
  test('域名不能靠后缀猜测，未命中画像时 Chat 字节不变', () async {
    const relay = (
      url: 'https://api.openai.com.example.org/v1',
      model: 'test',
      key: 'local',
      effort: 'low',
    );
    expect(ResponseWire(relay, ModelAdapter(relay)).responses, false);
    server.reply('原样');
    expect(await askAiEndpoint(client, e, '原文', maxOutput: 200), '原样');
    expect(
      utf8.decode(server.bytes.single),
      '{"model":"test","max_tokens":200,"reasoning_effort":"low","messages":[{"role":"user","content":"原文"}]}',
    );
  });
  test('工具步密文只按整包思考用量计一次，缺报按两段长度估算', () {
    remembered();
    int cost(int? tokens) {
      final wire = ResponseWire(e, run.adapter!, conversation: true);
      final answer = Completion(observeUsage: false)
        ..add({
          'usage': {
            'input_tokens': 100,
            'output_tokens': 670,
            if (tokens != null)
              'output_tokens_details': {'reasoning_tokens': tokens},
          },
        });
      wire.remember('{"messages":[]}', [
        for (final length in [8268, 3852])
          {...thought, 'encrypted_content': 'a' * length},
        call(1),
      ], answer);
      return wire.extraTokens;
    }

    expect(cost(637), 637);
    expect(cost(0), 0);
    expect(cost(null), inInclusiveRange(550, 750));
  });
  test('模型和地址隔离，来源修改后密文不会恢复', () {
    remembered();
    final wire = ResponseWire(e, run.adapter!, conversation: true);
    final first = {'role': 'user', 'content': '原内容'};
    String body(List<Data> rows) =>
        jsonEncode({'model': e.model, 'messages': rows});
    wire.remember(body([first]), [thought, call(1)]);
    final rows = [
      first,
      {
        'role': 'assistant',
        'content': '',
        'tool_calls': [
          {
            'id': 'call_1',
            'type': 'function',
            'function': {
              'name': 'calculate',
              'arguments': call(1)['arguments'],
            },
          },
        ],
      },
    ];
    expect(wire.encode(body(rows)), contains('SECRET-BLOB'));
    for (final recipient in [
      (url: e.url, model: 'another', key: e.key, effort: e.effort),
      (url: '${e.url}/other', model: e.model, key: e.key, effort: e.effort),
    ]) {
      expect(ResponseWire(recipient, run.adapter!).responses, false);
    }
    first['content'] = '已编辑';
    expect(wire.encode(body(rows)), isNot(contains('SECRET-BLOB')));
    first['content'] = '原内容';
    expect(wire.encode(body(rows)), isNot(contains('SECRET-BLOB')));
  });
  test('多段系统指令、文件和工具选择保持次序与前缀', () {
    remembered();
    final wire = ResponseWire(e, run.adapter!, conversation: true);
    final rows = <Data>[
      {'role': 'system', 'content': '固定'},
      {
        'role': 'user',
        'content': [
          {
            'type': 'file',
            'file': {
              'filename': 'a.pdf',
              'file_data': 'data:application/pdf;base64,AA==',
            },
          },
        ],
      },
      {'role': 'system', 'content': '更新'},
    ];
    final tool = {
      'type': 'function',
      'function': {'name': 'web_search'},
    };
    for (final choice in ['auto', 'none', 'required', tool]) {
      final b = jsonDecode(
        wire.encode(
          serializeStreamingRequest(e, {
            'messages': rows,
            'tools': [tool],
            'tool_choice': choice,
          }),
        ),
      );
      expect(
        b['tool_choice'],
        choice is Map ? {'type': 'function', 'name': 'web_search'} : choice,
      );
      expect(b['input'].map((m) => m['role']), [
        'developer',
        'user',
        'developer',
      ]);
      expect(b['input'][1]['content'].single['type'], 'input_file');
    }
  });

  test('省略强度时明确的默认强度冲突也切换，画像只在成功后复用', () async {
    e = server.endpoint;
    run.adapter = ModelAdapter(e);
    final error = conflict['error']!;
    reply({
      'error': {
        ...error,
        'message': (error['message'] as String).replaceFirst(
          'requested',
          'default',
        ),
      },
    }, status: 400);
    reply(done([message('好')]));
    await send();
    expect(server.bodies.first.containsKey('reasoning_effort'), false);
    final restored = ModelAdapter(
      e,
      saved: jsonDecode(jsonEncode(run.adapter!.snapshot)),
    );
    reply(done([message('继续')]));
    expect(await askAiEndpoint(client, e, '摘要', adapter: restored), '继续');
    expect(server.paths, [
      '/v1/chat/completions',
      '/v1/responses',
      '/v1/responses',
    ]);
  });
  test('中转试探遇到 503 不再探测，也不反跳', () async {
    switchRoute();
    reply({
      'error': {'message': 'busy'},
    }, status: 503);
    await expectLater(
      send(),
      throwsA(
        isA<AiEndpointException>().having((v) => v.statusCode, 'status', 503),
      ),
    );
    expect(server.paths, ['/v1/chat/completions', '/v1/responses']);
    expect(run.adapter!.usesResponses, false);
  });
  test('不能通过格式损坏的密文或非公开内容伪造摘要', () async {
    remembered();
    reply(
      done([
        {
          ...thought,
          'encrypted_content': {'payload': 'SECRET'},
          'summary': [],
        },
        call(1),
      ]),
    );
    reply(done([message('已完成')]));
    expect((await send()).text, '已完成');
    expect(jsonEncode(server.bodies.last), isNot(contains('SECRET')));
    expect(run.state.reasoning, isEmpty);
  });
  test('仅收到摘要完成段也可显示，重复完成事件不重复显示', () async {
    final result = await parse([
      for (var i = 0; i < 2; i++)
        {
          'type': 'response.reasoning_summary_part.done',
          'output_index': 0,
          'summary_index': 0,
          'part': {'type': 'summary_text', 'text': '检查结果'},
        },
      {'type': 'response.output_text.delta', 'output_index': 1, 'delta': '好'},
      {'type': 'response.completed', 'response': done([])},
    ]);
    expect(result.publicReasoning, '检查结果');
  });
  test('显式失败不能因错误回显了繁忙或密文而变成重试', () async {
    remembered();
    server.replies.add((res) {
      res.headers.set('Retry-After', '0');
      res.write(
        sse({
          'type': 'response.failed',
          'response': {
            'status': 'failed',
            'error': {
              'code': 'invalid_request_error',
              'message': 'busy SECRET-BLOB',
            },
          },
        }),
      );
    });
    await expectLater(
      send(),
      throwsA(
        isA<AiEndpointException>().having(
          (v) => v.message,
          'redacted',
          isNot(contains('SECRET')),
        ),
      ),
    );
    expect(server.paths, ['/v1/responses']);
  });
  test('流内拒绝密文只重发一次，第二次拒绝如实失败', () async {
    remembered();
    reply(done([thought, call(1)]));
    for (var i = 0; i < 2; i++) {
      server.replies.add(
        (res) => res.write(
          sse({
            'type': 'response.failed',
            'response': {
              'error': {
                'code': 'invalid_encrypted_content',
                'message': 'bad SECRET-BLOB',
              },
            },
          }),
        ),
      );
    }
    await expectLater(send(), throwsA(isA<AiEndpointException>()));
    expect(server.paths, hasLength(3));
    expect(jsonEncode(server.bodies[1]), contains('SECRET-BLOB'));
    expect(jsonEncode(server.bodies.last), isNot(contains('SECRET-BLOB')));
  });
  test('非流式拒答不能被当作完成的摘要', () async {
    remembered();
    final output = message('部分文字');
    (output['content'] as List).add({'type': 'refusal', 'refusal': '拒答'});
    reply(done([output]));
    await expectLater(
      askAiEndpoint(
        client,
        e,
        '压缩',
        adapter: run.adapter,
        summaryHistory: () => (rows: <Data>[], tokens: 88),
      ),
      throwsA(isA<AiEndpointException>()),
    );
  });

  test('后台整理截断时不采用结果，已报用量仍结算一次', () async {
    remembered();
    reply({
      ...done([message('[')]),
      'status': 'incomplete',
      'incomplete_details': {'reason': 'max_output_tokens'},
    });
    await expectLater(
      askAiEndpoint(
        client,
        e,
        '整理',
        adapter: run.adapter,
        budget: run.budget,
        requireComplete: true,
      ),
      throwsA(isA<AiEndpointException>()),
    );
    expect(server.paths, ['/v1/responses']);
    expect(run.budget.counts['modelRequests'], 1);
    expect(run.budget.counts['inputTokens'], 110);
    expect(run.budget.counts['outputTokens'], 20);
  });

  test('仅有进度时完成后交付末段，工具轮不把进度当正文', () async {
    final first = message('正在算', phase: 'commentary');
    final last = message('结果是十四', phase: 'commentary');
    final updates = <String>[];
    final result = await parse([
      {'type': 'response.output_item.done', 'output_index': 0, 'item': first},
      {'type': 'response.output_item.done', 'output_index': 1, 'item': last},
      {
        'type': 'response.completed',
        'response': done([first, last]),
      },
    ], update: (c) => updates.add(c.text));
    expect(updates, ['', '', '结果是十四']);
    expect(result.text, '结果是十四');
    final tool = await parse([
      {
        'type': 'response.completed',
        'response': done([first, call(1)]),
      },
    ]);
    expect(tool.text, isEmpty);
  });
  test('进度和摘要走公开过程，最终回答只含正文', () async {
    remembered();
    reply(
      done([thought, message('核对第二步', phase: 'commentary'), message('十四')]),
    );
    final result = await send();
    expect(run.state.reasoning, contains('核对数字'));
    expect(run.state.reasoning, contains('核对第二步'));
    expect(result.text, '十四');
    expect(result.publicReasoning, '核对数字');
    expect(run.state.reasoning, isNot(contains('PRIVATE')));
  });

  test('拒答增量和完成事件逐字显示，完成快照不重复', () async {
    final updates = <String>[];
    final answer = await parse([
      {'type': 'response.refusal.delta', 'delta': '无法'},
      {'type': 'response.refusal.delta', 'delta': '处理'},
      {'type': 'response.refusal.done', 'refusal': '无法处理。'},
      {'type': 'response.completed', 'response': done([])},
    ], update: (c) => updates.add(c.text));
    expect(updates, ['无法', '无法处理', '无法处理。', '无法处理。']);
    expect(answer.text, '无法处理。');
  });
  test('整包拒答原话交付一次，禁止再次发问', () async {
    remembered();
    reply(
      done([
        {
          'type': 'message',
          'role': 'assistant',
          'content': [
            {'type': 'refusal', 'refusal': '这件事我无法帮忙。'},
          ],
        },
      ]),
    );
    expect((await send()).text, '这件事我无法帮忙。');
    expect(server.paths, ['/v1/responses']);
  });

  for (final type in ['error', 'response.failed']) {
    Data failure(Data error) => type == 'error'
        ? {'type': type, ...error}
        : {
            'type': type,
            'response': {'status': 'failed', 'error': error},
          };
    for (final code in [
      'insufficient_quota',
      'credit_balance_exhausted',
      'invalid_request_error',
      'invalid_api_key',
      'authentication_error',
      'content_policy_violation',
      'project_spend_limit_exceeded',
      'permission_denied',
      'invalid_prompt',
      'model_not_found',
    ]) {
      test('$type 明确的 $code 不重试，不归因于思考参数', () async {
        remembered();
        server.replies.add((res) {
          res.headers.set('Retry-After', '0');
          res.write(
            sse(failure({'code': code, 'message': 'busy SECRET-BLOB'})),
          );
        });
        await expectLater(
          send(),
          throwsA(
            isA<AiEndpointException>().having(
              (e) => e.message,
              'message',
              isNot(matches('.*(SECRET|思考参数).*')),
            ),
          ),
        );
        expect(server.paths, ['/v1/responses']);
      });
    }
    test('$type 嵌套的确定错误类型也不重试', () async {
      await expectLater(
        parse([
          {
            'type': type,
            if (type == 'response.failed')
              'response': {
                'error': {'type': 'invalid_request_error'},
              }
            else
              'error': {'type': 'invalid_request_error'},
          },
        ]),
        throwsA(
          isA<AiEndpointException>().having((e) => e.busy, 'retry', false),
        ),
      );
    });
    for (final code in [
      'server_error',
      'rate_limit_exceeded',
      'server_is_overloaded',
      'unknown_error',
    ]) {
      test('$type 暂时性 $code 复用当前传输重试', () async {
        remembered();
        server.replies.add((res) {
          res.headers.set('Retry-After', '0');
          res.write(sse(failure({'code': code})));
        });
        reply(done([message('重试成功')]));
        expect((await send()).text, '重试成功');
        expect(server.paths, ['/v1/responses', '/v1/responses']);
      });
    }
  }
  test('中转切换后服务端明确拒绝，保留真实错误类别', () async {
    switchRoute();
    reply({
      'error': {
        'param': 'reasoning_effort',
        'message': 'unsupported reasoning_effort',
      },
    }, status: 400);
    await expectLater(
      send(),
      throwsA(
        isA<AiEndpointException>().having(
          (e) => e.message,
          'message',
          isNot(contains('模型拒绝了思考参数')),
        ),
      ),
    );
    expect(server.paths, ['/v1/chat/completions', '/v1/responses']);
  });
  test('地区域名直接发往同一主机的 Responses，缺省根路径补上版本', () async {
    official();
    e = (
      url: 'http://eu.api.openai.com',
      model: 'test',
      key: 'local',
      effort: 'low',
    );
    run.adapter = ModelAdapter(e);
    reply(done([message('好')]));
    expect((await send()).text, '好');
    expect(server.paths, ['/v1/responses']);
    expect(ResponseWire(e, run.adapter!).uri.host, 'eu.api.openai.com');
  });
  for (final host in [
    'fakeapi.openai.com',
    'api.openai.com.example.com',
    'eu.api.openai.com.example.com',
    'openai.com',
  ]) {
    test('相似域名 $host 保持原协议', () {
      final relay = (
        url: 'https://$host/v1',
        model: 'test',
        key: 'local',
        effort: 'low',
      );
      expect(
        ResponseWire(relay, ModelAdapter(relay)).uri.path,
        '/v1/chat/completions',
      );
    });
  }
  test('地区域名独立搜索使用相同的版本和根地址', () {
    for (final path in ['', '/v1', '/v1/responses', '/v1/chat/completions']) {
      expect(
        searchResponsesUri('https://EU.api.openai.com$path').toString(),
        'https://eu.api.openai.com/v1/responses',
      );
    }
  });
  test('内容过滤后只交付服务端已给的正文，截断工具不执行', () async {
    final answer = await parse([
      {
        'type': 'response.incomplete',
        'response': {
          ...done([message('保留这部分。'), call(1)]),
          'status': 'incomplete',
          'incomplete_details': {'reason': 'content_filter'},
        },
      },
    ]);
    expect(answer.text, '保留这部分。');
    expect(answer.calls, isEmpty);
    expect(answer.finishReason, 'refusal');
    expect(answer.usage, 130);
  });
}
