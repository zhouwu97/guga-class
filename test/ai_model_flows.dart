part of 'ai_lesson_test.dart';

class _DelayedConnection extends _Client {
  _DelayedConnection() : super([_Response(200)]);
  @override
  Future<HttpClientRequest> postUrl(Uri url) =>
      Completer<HttpClientRequest>().future;
}

class _DelayedHeaders extends _Request {
  _DelayedHeaders(super.response);
  @override
  Future<HttpClientResponse> close() async {
    await Future<void>.delayed(const Duration(seconds: 125));
    return response;
  }
}

class _HeaderClient extends _Client {
  _HeaderClient(super.responses);
  @override
  Future<HttpClientRequest> postUrl(Uri url) async {
    final request = _DelayedHeaders(responses.single);
    requests.add(request);
    return request;
  }
}

_Response _rejected(String field) {
  final response = _Response(400)..chunk('unsupported $field echo_PRIVATE');
  unawaited(response.events.close());
  return response;
}

_Response _ok() {
  final response = _Response(200)..delta('好的');
  unawaited(response.finish());
  return response;
}

Future<Completion> _sendModel(
  _Client client,
  AgentRun run, {
  String question = '你好',
  int? maxTokens,
  String memory = '',
  void Function(Completion)? update,
}) => runAgent(
  client,
  AiProfiles([
    {..._profile, 'model': 'new-unknown'},
  ]).endpoint!,
  LocalTerm.create('私有工作区'),
  [
    {'role': 'user', 'content': question},
  ],
  budget: 32000,
  memorySection: memory,
  run: run,
  maxTokens: maxTokens,
  update: update ?? (_) {},
  onTool: (_) {},
);

void _modelTests() {
  test('CTX2a 通用请求错误提到思考也不撤销参数，具体字段拒绝仍有效', () async {
    _seed(model: 'deepseek-v4-pro');
    final profiles = await AiProfiles.load();
    final e = profiles.endpoint!;
    for (final code in ['invalid_request_error', 'invalid_request']) {
      final body = jsonEncode({
        'error': {'code': code, 'type': code, 'message': 'thinking is enabled'},
        'request': {'reasoning_effort': 'unsupported'},
      });
      final adapter = profiles.adapterFor(e);
      for (final probe in [true, false]) {
        final client = _Client(_gatewayFailures(400, body, count: 1));
        await expectLater(
          probe
              ? testAiConnection(client, e, adapter: adapter)
              : askAiEndpoint(client, e, '整理书签', adapter: adapter),
          throwsA(isA<AiEndpointException>()),
        );
        expect(client.requests, hasLength(1));
        expect(adapter.snapshot, isEmpty);
      }
      expect(rejectsEffort(400, '$code thinking is enabled'), isFalse);
      final repair = _Client(_gatewayFailures(422, body, count: 1));
      expect(
        await repairUiCompletion(
          repair,
          e,
          '修正纸船',
          () => true,
          privacy: RepairPrivacy(
            endpoint: e,
            adapter: adapter,
            prompt: '修正纸船',
            workspace: 'w',
            session: 's',
            current: () => MemoryPolicy(
              providerUrl: e.url,
              activeWorkspaceId: 'w',
              activeSessionId: 's',
            ),
          ),
        ),
        isEmpty,
      );
      expect(repair.requests, hasLength(1));
      expect(adapter.snapshot, isEmpty);
    }
    for (final code in [
      'invalid_parameter',
      'unsupported_parameter',
      'unknown_parameter',
    ]) {
      final adapter = profiles.adapterFor(e);
      expect(
        adapter.rejectEffort(
          422,
          jsonEncode({
            'error': {'code': code, 'message': 'reasoning_effort'},
          }),
        ),
        isTrue,
      );
      expect(adapter.snapshot['reasoning_effort'], isFalse);
      expect(adapter.effort, contains('thinking'));
    }
  });

  test('CTX2a 首包照旧，改为补齐时恢复不可变行的原文并忽略空白', () async {
    const history = [
      {'role': 'user', 'content': '记录航向'},
      {'role': 'assistant', 'content': '向北', 'reasoning_content': ' 方向核对 '},
      {'role': 'user', 'content': '记录水深'},
      {'role': 'assistant', 'content': '两米', 'reasoning_content': '\t '},
      {'role': 'user', 'content': '再读一遍记录'},
    ];
    final client = _Client([
      ..._gatewayFailures(
        400,
        '{"error":{"param":"reasoning_content","code":"invalid_request_error","message":"missing"}}',
        count: 1,
      ),
      _ok(),
    ]);
    final e = AiProfiles([
      {..._profile, 'model': 'ordinary'},
    ]).endpoint!;
    await runAgent(
      client,
      e,
      LocalTerm.create('航行'),
      history,
      budget: 32000,
      update: (_) {},
      onTool: (_) {},
      figurePrivacy: FigureHistoryPrivacy(history.take(4)),
    );
    expect(client.requests, hasLength(2));
    final rows = client.requests.first.body['messages'] as List;
    expect(rows[2], {'role': 'assistant', 'content': '向北'});
    expect(rows[4], {'role': 'assistant', 'content': '两米'});
    final retry = client.requests.last.body['messages'] as List;
    expect(retry[2], history[1]);
    expect(retry[4]['reasoning_content'], ' ');
  });

  test('CTX2a 旧思考拒绝仅重判一次，具体参数拒绝可持久保存', () async {
    _seed(model: 'deepseek-v4-pro');
    final p = await AiProfiles.load();
    final e = p.endpoint!;
    p.items.first['observations'] = {
      p.adapterFor(e).id: {
        'thinking': false,
        'stream_options': false,
        'toolAttempts': 7,
      },
    };
    final adapter = p.adapterFor(e);
    expect(adapter.effort, contains('thinking'));
    expect(adapter.snapshot['stream_options'], isFalse);
    expect(adapter.snapshot['toolAttempts'], 7);
    final rejected = _gatewayFailures(
      400,
      '{"error":{"param":"thinking","code":"invalid_request_error"}}',
      count: 1,
    );
    await expectLater(
      testAiConnection(_Client(rejected), e, adapter: adapter),
      throwsA(isA<AiEndpointException>()),
    );
    await p.remember(e, adapter);
    final saved = (await AiProfiles.load()).adapterFor(e);
    expect(saved.snapshot['thinking'], isFalse);
    expect(saved.effort, isNot(contains('thinking')));
    expect(saved.snapshot['stream_options'], isFalse);
    expect(saved.snapshot['toolAttempts'], 7);
  });

  test('CTX2a 无思考参数的连接复核也能清掉唯一的拒绝记录', () async {
    _seed(model: 'ordinary-chat');
    final profiles = await AiProfiles.load();
    final e = profiles.endpoint!;
    profiles.active['observations'] = {
      profiles.adapterFor(e).id: {'reasoning_content': false},
    };
    await profiles.persist();
    final adapter = profiles.adapterFor(e);
    expect(adapter.effort, isEmpty);
    expect(adapter.snapshot['reasoning_content'], isFalse);
    await testAiConnection(_Client([_ok()]), e, adapter: adapter);
    await profiles.remember(e, adapter);
    expect((await AiProfiles.load()).adapterFor(e).snapshot, isEmpty);
  });

  test('CTX2a 图解历史只可加入本行原值或单空格', () {
    const row = {
      'role': 'assistant',
      'content': '纸船示意',
      'reasoning_content': '原值',
    };
    final privacy = FigureHistoryPrivacy([row]);
    bool permits(Data fields) => privacy.permits(
      jsonEncode({
        'messages': [
          {'role': 'system', 'content': '说明'},
          {...row, ...fields},
        ],
      }),
      trailing: 0,
    );
    expect(permits({}), isTrue);
    expect(permits({'reasoning_content': ' '}), isTrue);
    expect(permits({'reasoning_content': '伪造'}), isFalse);
    expect(permits({'content': '篡改'}), isFalse);
    expect(permits({'extra': true}), isFalse);
    privacy.withholdAnswer(0);
    expect(permits({'content': unavailableAnswer}), isFalse);
    expect(
      permits({'content': unavailableAnswer, 'reasoning_content': ' '}),
      isTrue,
    );
  });

  Future<void> flushModel(WidgetTester t) async {
    for (var i = 0; i < 5; i++) {
      await t.pump();
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
    }
  }

  testWidgets('传输重试默认等一秒和三秒，短 Retry-After 优先，超过五秒忽略', (tester) async {
    const delay = HttpHeaders.retryAfterHeader;
    for (final custom in [false, true]) {
      final failures = _gatewayFailures(502, 'Bad Gateway', count: 2);
      for (final r in failures) {
        r.headers.values.remove(delay);
      }
      if (custom) {
        failures.first.headers.set(delay, '5');
        failures.last.headers.set(delay, '6');
      }
      final success = _Response(200)..delta('恢复正常');
      unawaited(success.finish());
      final client = _Client([...failures, success]);
      final run = AgentRun('backoff')..start();
      addTearDown(run.finish);
      Completion? answer;
      final result = _sendModel(
        client,
        run,
        question: '简述潮汐',
      ).then((v) => answer = v);
      await flushModel(tester);
      for (final (i, seconds) in [custom ? 5 : 1, 3].indexed) {
        await tester.pump(Duration(milliseconds: seconds * 1000 - 1));
        expect(client.requests, hasLength(i + 1));
        await tester.pump(const Duration(milliseconds: 1));
        expect(client.requests, hasLength(i + 2));
      }
      await flushModel(tester);
      expect(answer?.text, '恢复正常');
      await result;
    }
  });

  void emit(_Response response, Data delta) {
    response.chunk('data: {"choices":[{"delta":${jsonEncode(delta)}}]}\n\n');
  }

  for (final (name, field, start, seconds) in [
    ('连续推理 160 秒后交付正文', 'reasoning_content', '', 160),
    ('两段正文之间仅有 60 秒推理', 'reasoning', '上半段', 60),
    ('两段正文之间仅有 60 秒摘要', 'reasoning_summary', '上半段', 60),
  ]) {
    testWidgets('M2A S1 推理进度 $name', (t) async {
      final run = AgentRun('reasoning')..start();
      addTearDown(run.finish);
      final response = _Response(200);
      final client = _Client([response]);
      Object? error;
      Completion? answer;
      final done = _sendModel(client, run).then<void>(
        (v) {
          answer = v;
        },
        onError: (Object e) {
          error = e;
        },
      );
      await flushModel(t);
      if (start.isNotEmpty) response.delta(start);
      // 摘要一旦存在，publicReasoning 会优先展示摘要。后续推理仍是有效进度。
      if (field == 'reasoning_content') {
        emit(response, {'reasoning_summary': '摘要'});
      }
      for (var elapsed = 0; elapsed < seconds; elapsed += 20) {
        emit(response, {
          if (field == 'reasoning' && elapsed > 0) 'reasoning_content': '',
          field: '思',
        });
        await t.pump();
        await t.pump(const Duration(seconds: 20));
      }
      response.delta('结尾');
      unawaited(response.finish());
      await flushModel(t);
      await done;
      expect(error, isNull);
      expect(answer?.text, '$start结尾');
      expect(
        field == 'reasoning_summary' ? answer?.summary : answer?.reasoning,
        '思' * (seconds ~/ 20),
      );
      expect(run.budget.active, isTrue);
      expect(client.requests, hasLength(1));
    });
  }

  testWidgets('M2A S1 推理进度 只有心跳、空增量和角色帧仍在 150 秒首字超时', (t) async {
    final run = AgentRun('empty')..start();
    addTearDown(run.finish);
    final response = _Response(200);
    Object? error;
    final done = _sendModel(_Client([response]), run).then<void>(
      (_) => fail('无有效输出'),
      onError: (Object e) {
        error = e;
      },
    );
    await flushModel(t);
    for (var i = 0; i < 7; i++) {
      await t.pump(const Duration(seconds: 20));
      response.chunk(': ping\n\ndata:\n\n');
      emit(response, {});
      emit(response, {'role': 'assistant'});
      emit(response, {
        'content': '',
        'reasoning_content': '',
        'reasoning': '',
        'reasoning_summary': '',
      });
      emit(response, {
        'reasoning_summary': [
          {'type': 'summary_text', 'text': ''},
          {'type': 'summary_text', 'text': ''},
        ],
      });
      await t.pump();
    }
    await t.pump(const Duration(seconds: 9));
    expect(error, isNull);
    await t.pump(const Duration(seconds: 2));
    await flushModel(t);
    expect(error.toString(), contains('首字超时'));
    expect(run.budget.active, isFalse);
    unawaited(response.finish());
    await t.pump();
    await done;
  });

  testWidgets('M2A S1 推理进度 连续推理受 180 秒任务和费用上限约束，迟到回包不写入', (t) async {
    final run = AgentRun(
      'deadline',
      budget: AgentBudget(
        policy: const TaskLimits(
          inputPrice: 1,
          outputPrice: 1,
          cost: 0.02,
          output: 2048,
        ),
      ),
    )..start();
    addTearDown(run.finish);
    final response = _Response(200);
    final client = _Client([response]);
    Object? error;
    Completion? retained;
    var updates = 0;
    final done =
        _sendModel(
          client,
          run,
          update: (v) {
            retained = v;
            updates++;
          },
        ).then<void>(
          (_) => fail('任务超时后不应成功'),
          onError: (Object e) {
            error = e;
          },
        );
    await flushModel(t);
    expect(client.requests.single.body['max_tokens'], 2048);
    final cost = run.metrics['estimatedMicros'];
    expect(cost, inInclusiveRange(1, 20000));
    for (var i = 0; i < 9; i++) {
      emit(response, {'reasoning_content': '思'});
      await t.pump();
      await t.pump(Duration(seconds: i == 8 ? 19 : 20));
    }
    final runningAt179 = run.budget.active;
    final count = updates;
    await t.pump(const Duration(seconds: 2));
    await flushModel(t);
    expect(error.toString(), contains('任务超时（180 秒）'));
    expect(runningAt179, isTrue);
    expect(run.budget.active, isFalse);
    emit(response, {'reasoning': '迟到推理', 'content': '迟到回答'});
    unawaited(response.finish());
    await flushModel(t);
    await done;
    expect(updates, count);
    expect(retained?.reasoning, '思' * 9);
    expect(retained?.text, isEmpty);
    expect(run.metrics['estimatedMicros'], cost);
    expect(client.requests, hasLength(1));
  });

  testWidgets('M2A S1 首字 125 秒，持续输出跨过 150 秒仍完整交付', (t) async {
    final run = AgentRun('slow')..start();
    addTearDown(run.finish);
    final response = _Response(200);
    final client = _Client([response]);
    Object? error;
    Completion? answer;
    final done = _sendModel(client, run).then<void>(
      (value) {
        answer = value;
      },
      onError: (Object e) {
        error = e;
      },
    );
    await flushModel(t);
    expect(client.requests, hasLength(1));
    for (final (seconds, part) in [(125, '甲'), (10, '乙'), (22, '丙')]) {
      await t.pump(Duration(seconds: seconds));
      response.delta(part);
      await t.pump();
    }
    unawaited(response.finish());
    await flushModel(t);
    expect(error, isNull);
    expect(answer?.text, '甲乙丙');
    await done;
    expect(client.requests, hasLength(1));
    expect(run.budget.active, isTrue);
  });
  testWidgets('M2A S1 等响应头 125 秒后仅剩 25 秒首字预算', (t) async {
    final run = AgentRun('header')..start();
    addTearDown(run.finish);
    final response = _Response(200);
    final client = _HeaderClient([response]);
    Object? error;
    final done = _sendModel(client, run).then<void>(
      (_) => fail('未停止'),
      onError: (Object e) {
        error = e;
      },
    );
    await flushModel(t);
    await t.pump(const Duration(seconds: 125));
    expect(error, isNull);
    response.chunk(': ping\n\n');
    await t.pump(const Duration(seconds: 26));
    await flushModel(t);
    expect(error.toString(), contains('首字超时'));
    await done;
  });
  testWidgets('M2A S1 S3 重试不重启整轮截止时间', (t) async {
    final run = AgentRun(
      'retry-time',
      budget: AgentBudget(deadline: const Duration(seconds: 30)),
    )..start();
    addTearDown(run.finish);
    final refused = _Response(400);
    final client = _Client([refused, _Response(200)]);
    Object? error;
    final done = _sendModel(client, run).then<void>(
      (_) => fail('未停止'),
      onError: (Object e) {
        error = e;
      },
    );
    await flushModel(t);
    await t.pump(const Duration(seconds: 25));
    refused.chunk('unsupported reasoning_effort');
    await refused.events.close();
    for (
      var i = 0;
      i < 30 && error == null && client.requests.length < 2;
      i++
    ) {
      await Future<void>.value();
    }
    expect(error, isNull);
    expect(client.requests, hasLength(2), reason: run.state.activities.join());
    await t.pump(const Duration(seconds: 6));
    await flushModel(t);
    expect(error.toString(), contains('任务超时'));
    expect(run.metrics['compatibilityRetries'], 1);
    await done;
  });
  for (final stage in ['连接', '首字', '流式空闲', '任务']) {
    testWidgets('M2A S1 $stage 超时取消，心跳与迟到片不续命、不写入', (t) async {
      final run = AgentRun(
        'halt',
        budget: AgentBudget(
          deadline: Duration(seconds: stage == '任务' ? 17 : 180),
        ),
      )..start();
      addTearDown(run.finish);
      final response = _Response(200);
      final client = stage == '连接' ? _DelayedConnection() : _Client([response]);
      final seen = <String>[];
      Completion? retained;
      Object? error;
      final work =
          _sendModel(
            client,
            run,
            update: (v) {
              retained = v;
              seen.add(v.text);
            },
          ).then<void>(
            (_) => fail('未停止'),
            onError: (Object e) {
              error = e;
            },
          );
      await flushModel(t);
      if (stage != '连接') expect(client.requests, hasLength(1));
      if (stage == '流式空闲') response.delta('开头');
      await t.pump();
      final seconds = switch (stage) {
        '连接' => 15,
        '首字' => 150,
        '任务' => 17,
        _ => 45,
      };
      await t.pump(Duration(seconds: seconds - 1));
      expect(error, isNull);
      response.chunk(': keepalive\n\ndata: {"choices":[{"delta":{}}]}\n\n');
      await t.pump();
      await t.pump(const Duration(seconds: 2));
      await flushModel(t);
      expect(error.toString(), contains(stage));
      expect(error.toString(), contains('超时'));
      expect(run.budget.active, isFalse);
      final count = seen.length;
      response.delta('迟到');
      unawaited(response.finish());
      await t.pump();
      await work;
      expect(seen, hasLength(count));
      expect(seen.join(), isNot(contains('迟到')));
      expect(retained?.text ?? '', isNot(contains('迟到')));
      expect(client.requests, hasLength(stage == '连接' ? 0 : 1));
    });
  }

  test('M2A S3 拒绝 effort、stream_options、max_tokens 和工具逐次记账', () async {
    final run = AgentRun('retry')..start();
    addTearDown(run.finish);
    final client = _Client([
      for (final key in [
        'reasoning_effort',
        'stream_options',
        'max_tokens',
        'tools',
      ])
        _rejected(key),
      _ok(),
    ]);
    await _sendModel(client, run, maxTokens: 2048);
    expect(client.requests, hasLength(5));
    final log = run.view.activities.join('\n');
    expect(log, isNot(contains('echo_PRIVATE')));
    for (final (i, name, metric) in [
      (0, 'reasoning_effort', 'effortFallbacks'),
      (1, 'stream_options', 'streamFallbacks'),
      (2, 'max_tokens', 'outputFallbacks'),
      (3, 'tools', 'toolFallbacks'),
    ]) {
      expect(client.requests[i].body, contains(name));
      expect(client.requests[i + 1].body, isNot(contains(name)));
      expect(log, contains('接口拒绝 $name'));
      expect(run.metrics[metric], 1);
    }
    expect(run.metrics['modelRequests'], 5);
    expect(run.metrics['compatibilityRetries'], 4);
    expect(run.budget.snapshot['output'], 5 * 2048);
  });

  test('M2A S2 S4 重载隔离网关路径与模型，连接复核可推翻旧拒绝，清空不复活', () async {
    _seed(model: 'new-unknown');
    final settings = await AiProfiles.load();
    final e = settings.endpoint!;
    final run = AgentRun('one')..start();
    addTearDown(run.finish);
    final client = _Client([
      _rejected('reasoning_effort'),
      _rejected('stream_options'),
      _ok(),
    ]);
    await _sendModel(client, run);
    await settings.remember(e, run.modelFor(e));
    settings.active['taskLimits'] = {
      e.model: {'window': 64000},
    };
    await settings.persist();
    final loaded = await AiProfiles.load();
    final restored = loaded.adapterFor(e);
    expect(restored.snapshot['verifiedWindow'], 64000);
    expect(loaded.effectiveWindow, 64000);
    expect(restored.offers('stream_options'), isFalse);
    expect(restored.effort, isEmpty);
    final other = AgentRun('two')..start();
    addTearDown(other.finish);
    other.adapter = loaded.adapterFor(e, activity: other.activity);
    final second = _Client([_ok()]);
    await _sendModel(second, other);
    expect(
      second.requests.single.body.keys,
      isNot(contains('reasoning_effort')),
    );
    expect(second.requests.single.body.keys, isNot(contains('stream_options')));
    for (final (url, model) in [
      (e.url, 'new-unknown-v2'),
      ('https://example.org/v2', e.model),
      ('https://other.example/v1', e.model),
    ]) {
      final fresh = loaded.adapterFor((
        url: url,
        model: model,
        key: e.key,
        effort: 'low',
      ));
      expect(fresh.effort['reasoning_effort'], 'low');
      expect(fresh.offers('stream_options'), isTrue);
      expect(fresh.snapshot, isEmpty);
    }
    final probe = _Client([_ok()]);
    await testAiConnection(probe, e, adapter: restored);
    expect(probe.requests.single.body['reasoning_effort'], 'low');
    await loaded.remember(e, restored);
    expect(
      (await AiProfiles.load()).adapterFor(e).effort['reasoning_effort'],
      'low',
    );
    await AiProfiles([]).persist();
    await loaded.remember(e, restored);
    expect((await AiProfiles.load()).items, isEmpty);
  });

  test('M2A S2 S3 thinking 独立降级，鉴权与限流不重试、不写能力', () async {
    _seed(model: 'deepseek-v4-pro');
    final p = await AiProfiles.load();
    final e = p.endpoint!;
    final run = AgentRun('aux')..start();
    addTearDown(run.finish);
    final adapter = run.modelFor(e);
    final plain = _Response(200)
      ..chunk('{"choices":[{"message":{"content":"完成"}}]}');
    unawaited(plain.events.close());
    final client = _Client([_rejected('thinking'), plain]);
    expect(
      await askAiEndpoint(
        client,
        e,
        '压缩',
        adapter: adapter,
        budget: run.budget,
      ),
      '完成',
    );
    expect(client.requests.first.body['thinking'], {'type': 'enabled'});
    expect(client.requests.last.body.containsKey('thinking'), isFalse);
    expect(client.requests.last.body['reasoning_effort'], 'low');
    expect(adapter.snapshot['thinking'], isFalse);
    expect(adapter.snapshot['reasoning_effort'], isTrue);
    expect(run.state.activities.join(), contains('thinking.type=enabled'));
    expect(run.metrics['compatibilityRetries'], 1);
    for (final code in [401, 429, 502]) {
      final failures = _gatewayFailures(
        code,
        'unsupported reasoning_effort',
        count: code == 502 ? 3 : 1,
      );
      final failed = _Client(failures);
      final fresh = p.adapterFor(e);
      await expectLater(
        askAiEndpoint(failed, e, '请求', adapter: fresh),
        throwsA(isA<AiEndpointException>()),
      );
      expect(failed.requests, hasLength(code == 502 ? 3 : 1));
      expect(fresh.snapshot, isEmpty);
    }
  });

  test('M2A S3 费用硬上限不因兼容重试释放，不能撤掉硬输出限制', () async {
    const policy = TaskLimits(
      inputPrice: 1,
      outputPrice: 1,
      cost: 1,
      output: 3000,
    );
    final run = AgentRun('cost', budget: AgentBudget(policy: policy))..start();
    addTearDown(run.finish);
    final client = _Client([
      _rejected('reasoning_effort'),
      _rejected('max_tokens'),
      _ok(),
    ]);
    await expectLater(
      _sendModel(client, run, maxTokens: 2000),
      throwsA(isA<AiEndpointException>()),
    );
    expect(client.requests.map((r) => r.body['max_tokens']), [2000, 1000]);
    expect(run.metrics['estimatedMicros'], greaterThan(3000));
    expect(run.metrics['effortFallbacks'], 1);
    expect(run.metrics['outputFallbacks'], isNull);
    expect(run.metrics['compatibilityRetries'], 1);
  });
  testWidgets('M2A S4 设置同时显示配置上限、生效窗口与核实来源', (t) async {
    _size(t, const Size(420, 1080));
    for (final verified in [0, 64000, 512000]) {
      FlutterSecureStorage.setMockInitialValues({
        'ai.profiles': jsonEncode([
          {
            ..._profile,
            'limit': 258000,
            'taskLimits': {
              _profile['model']: {'window': verified},
            },
          },
        ]),
      });
      await t.pumpWidget(_app(AiSettingsPage(key: ValueKey(verified))));
      await t.pumpAndSettle();
      await t.tap(find.text('高级设置'));
      await t.pumpAndSettle();
      final expected = verified == 0 ? 32000 : verified.clamp(1024, 258000);
      expect((await AiProfiles.load()).effectiveWindow, expected);
      expect(find.textContaining('配置上限 258K'), findsOneWidget);
      expect(
        find.textContaining('当前实际生效窗口 ${expected ~/ 1000}K'),
        findsOneWidget,
      );
      expect(find.textContaining(verified == 0 ? '未核实' : '已核对'), findsWidgets);
    }
  });

  test('M2A S5 S7 未知模型两轮实际 L1 字节稳定，L3 随记忆授权变化', () async {
    final client = _Client([_ok(), _ok()]);
    final prefixes = <List<int>>[];
    for (final (i, q) in ['帮我说明', '只要文字，不要用工具'].indexed) {
      final run = AgentRun('session_$i')..start();
      addTearDown(run.finish);
      await _sendModel(client, run, question: q, memory: '召回甲');
      final body = client.requests[i].body;
      final String system = body['messages'].first['content'];
      final end = system.indexOf(gugaAnswerStrategy);
      expect(end, greaterThan(0));
      final bytes = utf8.encode(system.substring(0, end));
      expect(bytes, utf8.encode('$gugaHandbook\n'));
      prefixes.add(bytes);
      expect(system, isNot(contains('召回甲')));
      expect(system, startsWith('$gugaHandbook\n$gugaAnswerStrategy\n'));
      expect(system.contains('```guga-card'), i == 0);
      final layer = turnInstructions(body['messages']);
      expect(layer, isNot(contains('```guga-card')));
      expect(layer.contains('召回甲'), i == 0);
      expect(body.containsKey('tools'), i == 0);
      expect(run.metrics['modelRequests'], 1);
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(prefixes.first, prefixes.last);
  });

  test('M2A S6 回答策略涵盖结构选择和首帧核对', () {
    for (final point in [
      '难点',
      '纯文字',
      '静态图',
      '内容多可长答',
      '总览、分项、建议和行动清单',
      '默认每节一张',
      '至少两个分析维度',
      '结论',
      '依据',
      '目录',
      '摘要',
      '简短框架',
      '明确修正',
      '不重复',
      '无新增价值',
      '来源',
      '交互',
      '单个知识点',
      '双轴',
      '箭头',
      '读数',
      '曲线',
      '可见元素',
      'JavaScript',
      '装饰卡片',
    ]) {
      expect(gugaAnswerStrategy, contains(point));
    }
  });
  test('M2A 动态输出和步数仅依赖明确形式与工具，普通轮一次完成', () async {
    final outputs = <int>[];
    final steps = <int>[];
    for (final question in [
      '你好',
      '请写完整代码',
      '给我一个交互演示',
      '请分多步研究并比较来源',
      '请做一份期末成绩复盘',
      '请用一句话对比两个版本',
      '不要用工具，只要文字',
    ]) {
      // 本项只比较首轮预留，报告用已满足篇幅要求的回答，避免触发补充。
      final client = _Client([
        question.contains('复盘') ? _reportResponse(_completeReport) : _ok(),
      ]);
      // 统一上限下比较实际发包，另验无硬上限的普通轮不会新增参数探测。
      final run = AgentRun(
        'shape',
        budget: AgentBudget(policy: const TaskLimits(output: 20000)),
      )..start();
      addTearDown(run.finish);
      await _sendModel(client, run, question: question);
      final body = client.requests.single.body;
      expect(body['max_tokens'], isA<int>());
      expect(body['max_tokens'], run.metrics['outputAllocation']);
      outputs.add(body['max_tokens']);
      steps.add(run.metrics['stepLimit']!);
    }
    for (final n in outputs.skip(1).take(3)) {
      expect(n, greaterThan(outputs.first));
    }
    expect(outputs[4], 8192);
    expect(outputs[5], outputs.first);
    expect(steps[3], greaterThan(steps.first));
    expect(steps.last, 1);
    expect(steps.every((n) => n <= 5), isTrue);
    final ordinary = AgentRun('ordinary')..start();
    addTearDown(ordinary.finish);
    final client = _Client([_ok()]);
    await _sendModel(client, ordinary);
    expect(client.requests.single.body, isNot(contains('max_tokens')));
    expect(ordinary.metrics['outputAllocation'], outputs.first);
    expect(ordinary.metrics['modelRequests'], 1);
  });

  if (!aiBuiltinEnabled) return;
  testWidgets('M2A S1 推理进度 仅收到推理后停滞，正式页面显示流式空闲超时', (t) async {
    final response = _Response(200);
    final flow = _ChatFlow(t, [response], chat: _Chat());
    await flow.start();
    await flow.send('请说明过程');
    await flow.until(() => flow.client.requests.isNotEmpty);
    emit(response, {
      'reasoning_summary': [
        {'type': 'summary_text', 'text': '正在核对'},
      ],
    });
    await flow.flush();
    await t.pump(const Duration(seconds: 40));
    response.chunk(': ping\n\n');
    emit(response, {'reasoning': '', 'role': 'assistant'});
    await flow.flush();
    expect(find.text('重新发送'), findsNothing);
    await t.pump(const Duration(seconds: 6));
    await flow.flush();
    expect(find.textContaining('流式空闲超时'), findsOneWidget);
    expect(find.textContaining('输出中途停滞'), findsOneWidget);
    expect(find.textContaining('首字超时'), findsNothing);
    await flow.reply(0, '迟到正文');
    expect(find.textContaining('迟到正文', findRichText: true), findsNothing);
  });
  for (final idle in [false, true]) {
    testWidgets('M2A S1 正式停止快照保留${idle ? "中途断流" : "首字前卡死"}原因，迟到回复不能进入下一轮', (
      t,
    ) async {
      final chat = _Chat();
      final flow = _ChatFlow(t, [_Response(200), _ok()], chat: chat);
      await flow.start();
      await flow.send('第一轮问题');
      await flow.until(() => flow.client.requests.isNotEmpty);
      if (idle) {
        flow.client.responses.first.delta('收到前半句');
        await flow.flush();
      }
      await t.pump(Duration(seconds: idle ? 46 : 151));
      await flow.flush();
      expect(find.textContaining(idle ? '流式空闲超时' : '首字超时'), findsOneWidget);
      expect(find.textContaining(idle ? '输出中途停滞' : '未收到任何输出'), findsOneWidget);
      expect(find.text('重新发送'), findsOneWidget);
      if (idle) {
        expect(find.textContaining('收到前半句', findRichText: true), findsWidgets);
      }
      await flow.reply(0, '迟到回答');
      await flow.send('下一轮问题');
      await flow.until(
        () => chat.saved?.messages.lastOrNull?['content'] == '好的',
      );
      expect(flow.client.requests, hasLength(2));
      expect(chat.saved!.messages, hasLength(2));
      expect(jsonEncode(chat.saved!.messages), isNot(contains('迟到回答')));
      expect(
        jsonEncode(flow.client.requests.last.body),
        isNot(contains('迟到回答')),
      );
    });
  }
  testWidgets('M2A S2 S7 工具失败与成功分别观测，下一轮仍获全量能力', (t) async {
    final chat = _Chat();
    final flow = _ChatFlow(t, [
      _Response(200),
      _Response(200),
      _ok(),
      _ok(),
    ], chat: chat);
    await flow.start(model: 'opaque-limited', outputCap: 24000);
    await flow.send('计算两个值');
    await flow.until(() => flow.client.requests.isNotEmpty);
    flow.requestTool(0, 'calculate', {'expr': false});
    await flow.until(() => flow.client.requests.length == 2);
    await flow.query(1, 'calculate', {
      'expr': {
        'op': 'add',
        'args': [7, 9],
      },
    });
    await flow.until(() => chat.saved?.messages.length == 2);
    await flow.send('再说明一次');
    await flow.until(() => chat.saved?.messages.length == 4);
    final next = flow.client.requests.last.body;
    expect(next['messages'].first['content'], startsWith(gugaHandbook));
    expect(jsonEncode(next['tools']), contains('calculate'));
    final saved = await AiProfiles.load();
    final stats = saved.adapterFor(saved.endpoint!).snapshot;
    expect(stats['toolAttempts'], 2);
    expect(stats['toolSuccesses'], 1);
    expect(stats['firstMs'], isA<int>());
    expect(stats['turnMs'], greaterThanOrEqualTo(stats['firstMs'] as int));
    expect(flow.client.requests[0].body['max_tokens'], 4096);
    expect(
      flow.client.requests[2].body['max_tokens'],
      greaterThan(flow.client.requests[0].body['max_tokens']),
    );
  });
  testWidgets('M2A S2 S8 已拒绝的思考字段不进入一次性修图信封', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final chat = _Chat();
    final flow = _ChatFlow(t, [
      _rejected('reasoning_effort'),
      _Response(200),
      _Response(200),
    ], chat: chat);
    await flow.start();
    await flow.send('显示结果');
    await flow.until(() => flow.client.requests.length == 2);
    await flow.reply(1, '结果。\n```guga\n<unknown/>\n```');
    await flow.until(() => flow.client.requests.length == 3);
    final repair = flow.client.requests.last.body;
    expect(
      repair.keys,
      unorderedEquals(['model', 'stream', 'max_tokens', 'messages']),
    );
    expect(repair['messages'], hasLength(1));
    await flow.reply(2, '```guga\n<text>结果</text>\n```');
    await flow.waitForFigure();
    final m = chat.saved!.messages.last;
    expect(m['runMetrics']['repairRequests'], 1);
    expect(m['runMetrics']['parameterRecords'], 3);
    expect(m['runMetrics']['repairSucceeded'], 1);
    expect(flow.client.requests, hasLength(3));
  });
  testWidgets('M2A S2 S7 未知模型拒绝后跨轮、重载不重探，保留手册和工具', (t) async {
    final chat = _Chat();
    final flow = _ChatFlow(t, [
      _rejected('reasoning_effort'),
      _ok(),
      _ok(),
    ], chat: chat);
    await flow.start(model: 'opaque-v9');
    await flow.send('问题甲');
    await flow.until(() => chat.saved?.messages.length == 2);
    await flow.send('问题乙');
    await flow.until(() => chat.saved?.messages.length == 4);
    final requests = flow.client.requests;
    expect(requests, hasLength(3));
    expect(requests.map((r) => r.body['reasoning_effort']), [
      'low',
      null,
      null,
    ]);
    expect(
      requests.last.body['messages'].first['content'],
      startsWith(gugaHandbook),
    );
    expect(requests.last.body['tools'], isNotEmpty);
    expect(chat.saved!.messages.last['activities'].join(), contains('已观测'));
    final data = (await AiProfiles.load()).active['observations'];
    expect(jsonEncode(data), contains('"reasoning_effort":false'));
    expect(jsonEncode(data), contains('"stream_options":true'));
    for (final token in [
      '问题甲',
      '问题乙',
      'echo_PRIVATE',
      'local',
      'example.org',
      'opaque-v9',
      '好的',
    ]) {
      expect(jsonEncode(data), isNot(contains(token)));
    }
  });
  testWidgets('M2A S3 正式过程面板可展开查看实际参数和降级原因', (t) async {
    final chat = _Chat();
    final flow = _ChatFlow(t, [
      _rejected('reasoning_effort'),
      _ok(),
    ], chat: chat);
    await flow.start();
    await flow.send('简单回答');
    await flow.until(() => chat.saved?.messages.length == 2);
    await t.pumpAndSettle();
    if (find.textContaining('接口拒绝 reasoning_effort').evaluate().isEmpty) {
      await t.tap(find.textContaining('已完成 ·').last);
      await t.pumpAndSettle();
    }
    for (final visible in [
      'reasoning_effort=low',
      '接口拒绝 reasoning_effort',
      '未发送思考参数',
      '其中兼容重试 1 次',
    ]) {
      expect(find.textContaining(visible), findsOneWidget);
    }
    expect(find.textContaining('echo_PRIVATE'), findsNothing);
  });
}
