part of 'ai_lesson_test.dart';

class _NearDeadline extends AgentBudget {
  Duration left = const Duration(minutes: 3);
  @override
  Duration get remaining => left;
}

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
    final request = _DelayedHeaders(
      responses[requests.length]..asResponses = _responses,
    );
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
  bool Function()? sourceCurrent,
  bool Function()? memoryCurrent,
  void Function(Completion)? update,
}) => runAgent(
  client,
  _runEndpoint(run, 'new-unknown'),
  LocalTerm.create('私有工作区'),
  [
    {'role': 'user', 'content': question},
  ],
  budget: 32000,
  memorySection: memory,
  sourceCurrent: sourceCurrent,
  memoryCurrent: memoryCurrent,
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
}

void _emitModel(_Response response, Data delta) {
  response.chunk('data: {"choices":[{"delta":${jsonEncode(delta)}}]}\n\n');
}

void _transportTests() {
  for (final (label, enabled) in [
    ('全部授权', AiCapability.values.toSet()),
    ('全部禁用', const <AiCapability>{}),
    ('只允许课程', const {AiCapability.readSchedule}),
    ('只允许考试', const {AiCapability.readExams}),
    ('只允许课程和考试', const {AiCapability.readSchedule, AiCapability.readExams}),
  ]) {
    test('权限出站 · $label，逐包核对资料并拦截越权调用', () async {
      final term = LocalTerm.create('测试')..start = DateTime(2027, 3, 1);
      parseAiReply(
        '{"courses":[{"name":"COURSE_MARK","date":"2027-03-02","start_section":1,"end_section":2}],'
        '"exams":[{"name":"EXAM_MARK","date":"2027-03-03","start":"09:00","end":"11:00"}]}',
        term,
      ).forEach((c) => c.applyTo(term));
      final before = jsonEncode(term.toJson());
      final schedule = enabled.contains(AiCapability.readSchedule);
      final exams = enabled.contains(AiCapability.readExams);
      final write = enabled.contains(AiCapability.proposeChanges);
      final expected = {
        'get_schedule': schedule,
        'get_statistics': schedule,
        'get_exams': exams,
        'find_free_time':
            schedule && exams && enabled.contains(AiCapability.findFreeTime),
        'check_conflicts': schedule && exams,
        'change_schedule': write,
      };
      // 各组收到完全相同的调用，包含未发布的工具。参数中不放任何私有标记。
      const range = '{"from":"2027-03-01","to":"2027-03-07"}';
      const calls = {
        'get_schedule': range,
        'get_exams': range,
        'change_schedule':
            '{"exams":[{"op":"add","name":"新考试","date":"2027-03-04","start":"09:00","end":"11:00"}]}',
      };
      final response = _Response(200);
      _emitModel(response, {
        'tool_calls': [
          for (final (i, entry) in calls.entries.indexed)
            {
              'index': i,
              'id': entry.key,
              'function': {'name': entry.key, 'arguments': entry.value},
            },
        ],
      });
      unawaited(response.finish());
      final client = _Client([response, _ok()]);
      final run = AgentRun('access')..start();
      addTearDown(run.finish);
      var confirmations = 0;
      await runAgent(
        client,
        _runEndpoint(run, 'access'),
        term,
        [
          {'role': 'user', 'content': '查本周安排，再加一场考试'},
        ],
        budget: 32000,
        run: run,
        capabilities: AiCapabilityPolicy(
          disabled: AiCapability.values.toSet().difference(enabled),
        ),
        memorySection: 'MEMORY_MARK',
        actions: AgentActions(
          read: () => term,
          confirmChanges: (_) async {
            confirmations++;
            return (
              reply: ActionReply.declined,
              applied: <AiChange>[],
              term: term,
            );
          },
        ),
        onTool: (_) {},
        update: (_) {},
      );
      expect(client.requests, hasLength(2));
      for (final (i, request) in client.requests.indexed) {
        final wire = utf8.decode(request.wire);
        final names = [
          for (final tool in jsonDecode(wire)['tools'])
            _responses ? tool['name'] : tool['function']['name'],
        ];
        for (final MapEntry(key: name, value: allowed) in expected.entries) {
          expect(names.contains(name), allowed, reason: '请求 $i · $name');
        }
        final markers = {
          'COURSE_MARK': i == 1 && schedule,
          'EXAM_MARK': i == 1 && exams,
          'MEMORY_MARK': enabled.contains(AiCapability.readMemory),
        };
        for (final MapEntry(key: key, value: visible) in markers.entries) {
          expect(wire.contains(key), visible, reason: '请求 $i · $key');
        }
      }
      final rows = client.requests.last.body['messages'] as List;
      for (final name in calls.keys) {
        final result = rows.singleWhere((row) => row['tool_call_id'] == name);
        final allowed = expected[name]!;
        expect(run.budget.attempts(name), allowed ? 1 : 0, reason: name);
        final payload = jsonDecode(result['content']);
        if (!allowed) {
          expect(payload['error'], isNotEmpty, reason: name);
          expect(payload['status'], isNot('applied'));
        } else if (name == 'change_schedule') {
          expect(payload['status'], 'declined');
        } else {
          expect(payload, isA<List>().having((r) => r.length, name, 1));
        }
      }
      expect(confirmations, write ? 1 : 0);
      expect(jsonEncode(term.toJson()), before);
    });
  }

  Future<void> flushModel(WidgetTester t) async {
    for (var i = 0; i < 5; i++) {
      await t.pump();
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
    }
  }

  testWidgets('补2 等待服务商倒计时，30 秒到点续发，停止立即取消', (t) async {
    for (final stop in [true, false]) {
      final failure = _gatewayFailures(503, 'busy', count: 1).single;
      failure.headers.set(HttpHeaders.retryAfterHeader, '30');
      final success = _Response(200)..delta('完成');
      unawaited(success.finish());
      final client = _Client([failure, success]);
      final run = AgentRun('server-wait')..start();
      addTearDown(run.finish);
      final check = expectLater(
        _sendModel(client, run),
        stop
            ? throwsA(isA<AiEndpointException>())
            : completion(isA<Completion>().having((c) => c.text, '答复', '完成')),
      );
      await flushModel(t);
      expect(run.state.stage, contains('30 秒'));
      await t.pump(const Duration(seconds: 12));
      expect(run.state.stage, contains('18 秒'));
      if (stop) {
        run.budget.cancel();
        await flushModel(t);
        await check;
      }
      await t.pump(const Duration(milliseconds: 17999));
      expect(client.requests, hasLength(1));
      await t.pump(const Duration(milliseconds: 1));
      await flushModel(t);
      if (!stop) await check;
      expect(client.requests, hasLength(stop ? 1 : 2));
    }
  });

  testWidgets('传输重试默认等一秒和三秒，服务端指定五秒和六秒时分别等足', (tester) async {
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
      final result = expectLater(
        _sendModel(client, run, question: '简述潮汐'),
        completion(isA<Completion>().having((v) => v.text, '答复', '恢复正常')),
      );
      await flushModel(tester);
      for (final (i, seconds) in (custom ? [5, 6] : [1, 3]).indexed) {
        await tester.pump(Duration(milliseconds: seconds * 1000 - 1));
        expect(client.requests, hasLength(i + 1));
        await tester.pump(const Duration(milliseconds: 1));
        expect(client.requests, hasLength(i + 2));
      }
      await flushModel(tester);
      await result;
      await tester.pump(const Duration(seconds: 6));
      expect(client.requests, hasLength(3));
    }
  });

  testWidgets('首字前连接挂住仍等满 150 秒，迟到首字不得入稿', (t) async {
    final run = AgentRun('silent')..start();
    addTearDown(run.finish);
    final response = _Response(200);
    final client = _Client([response]);
    Object? error;
    final result = _sendModel(client, run).then<void>(
      (_) => fail('未收到正文'),
      onError: (Object e) {
        error = e;
      },
    );
    await flushModel(t);
    await t.pump(const Duration(seconds: 149));
    expect(error, isNull);
    expect(run.budget.active, isTrue);
    await t.pump(const Duration(seconds: 1));
    await flushModel(t);
    expect(error.toString(), contains('首字超时'));
    expect(run.budget.active, isFalse);
    response.delta('迟到首字');
    unawaited(response.finish());
    await flushModel(t);
    await result;
    expect(client.requests, hasLength(1));
  });

  testWidgets('正文挂住满 60 秒只补一次，回显和迟到字节都不重复显示', (t) async {
    final run = AgentRun('idle')..start();
    addTearDown(run.finish);
    final response = _Response(200);
    final next = _Response(200)..delta('已有正文补完');
    unawaited(next.finish());
    final client = _Client([response, next]);
    final visible = <String>[];
    final result = _sendModel(
      client,
      run,
      update: (value) {
        if (value.text.isNotEmpty) visible.add(value.text);
      },
    );
    await flushModel(t);
    response.delta('已有正文');
    await flushModel(t);
    await t.pump(const Duration(milliseconds: 59999));
    expect(client.requests, hasLength(1));
    expect(visible.last, '已有正文');
    await t.pump(const Duration(milliseconds: 1));
    await flushModel(t);
    expect(client.requests, hasLength(2));
    expect(response.events.hasListener, isFalse);
    final rows = client.requests.last.body['messages'] as List;
    expect(rows[rows.length - 2]['role'], 'assistant');
    expect(rows[rows.length - 2]['content'], '已有正文');
    expect((await result).text, '已有正文补完');
    response.delta('迟到的尾句');
    unawaited(response.finish());
    await flushModel(t);
    expect(visible.last, '已有正文补完');
    expect(visible, everyElement(isIn(['已有正文', '已有正文补完'])));
    expect(client.requests, hasLength(2));
  });

  testWidgets('合流 整轮到期仍交付已有正文，未闭合的图只还原尾文', (t) async {
    final run = AgentRun('deadline-figure')..start();
    addTearDown(run.finish);
    final response = _Response(200);
    final client = _Client([response]);
    const text = '下图。\n```guga\n<metric label="值" value={2}/>\nx < 2，y = {a}。';
    final result = _sendModel(client, run);
    await flushModel(t);
    response.delta(text);
    await flushModel(t);
    run.budget.expire();
    await flushModel(t);
    final answer = await result;
    expect(answer.text, text);
    expect(answer.interrupted, isTrue);
    expect(
      interruptedReply(text).text,
      '下图。\n${failedFigure()}\nx < 2，y = {a}。',
    );
    expect(run.budget.canDeliver, isTrue);
    expect(client.requests, hasLength(1));
    unawaited(response.finish());
  });

  testWidgets('长文末段更新剩余时间，接写用尽最后一个请求后保留两段', (t) async {
    final budget = _NearDeadline();
    final run = AgentRun('late-body', budget: budget)..start();
    addTearDown(run.finish);
    while (budget.remainingModels > 2) {
      budget.model();
    }
    final response = _Response(200);
    final next = _Response(200);
    final client = _Client([response, next]);
    final result = _sendModel(client, run);
    await flushModel(t);
    response.delta('上段');
    await flushModel(t);
    budget.left = const Duration(seconds: 8);
    response.delta('中段');
    await flushModel(t);
    await t.pump(const Duration(seconds: 4));
    await flushModel(t);
    expect(client.requests, hasLength(2));
    budget.left = const Duration(seconds: 4);
    next.delta('下段');
    await flushModel(t);
    await t.pump(const Duration(seconds: 3));
    await flushModel(t);
    expect(next.events.hasListener, isFalse);
    final answer = await result;
    expect(answer.text, '上段中段下段');
    expect(answer.interrupted, isTrue);
    expect(client.requests, hasLength(2));
    expect(run.budget.snapshot['truncatedContinuations'], 1);
  });

  testWidgets('续写在等响应头时到期只能交付首稿，取消仍生效', (t) async {
    final run = AgentRun('late-headers')..start();
    addTearDown(run.finish);
    final response = _Response(200)..delta('首稿');
    unawaited(response.events.close());
    final client = _HeaderClient([response, _Response(200)]);
    final result = _sendModel(client, run);
    await flushModel(t);
    await t.pump(const Duration(seconds: 126));
    await flushModel(t);
    expect(client.requests, hasLength(2));
    await t.pump(const Duration(seconds: 55));
    await flushModel(t);
    expect((await result).text, '首稿');
    expect(run.budget.active, isFalse);
    expect(run.budget.canDeliver, isTrue);
    expect(() => run.budget.model(), throwsA(isA<AiEndpointException>()));
    expect(
      () => run.budget.tool('calculate', 1),
      throwsA(isA<AiEndpointException>()),
    );
    run.budget.cancel();
    expect(run.budget.canDeliver, isFalse);
    await t.pump(const Duration(seconds: 130));
    expect(client.responses.last.events.hasListener, isFalse);
    expect(client.requests, hasLength(2));
  });

  for (final reason in ['取消', '撤权', '来源失效']) {
    testWidgets('正文停滞前$reason，禁止续写或交付', (t) async {
      final run = AgentRun('stale-partial')..start();
      addTearDown(run.finish);
      final response = _Response(200);
      final client = _Client([response, _ok()]);
      var valid = true;
      final result = expectLater(
        _sendModel(
          client,
          run,
          memoryCurrent: () => valid || reason != '撤权',
          sourceCurrent: () => valid || reason != '来源失效',
        ),
        throwsA(isA<AiEndpointException>()),
      );
      await flushModel(t);
      response.delta('仅供本轮');
      await flushModel(t);
      valid = false;
      if (reason == '取消') run.budget.cancel();
      await t.pump(const Duration(seconds: 61));
      await flushModel(t);
      expect(client.requests, hasLength(1));
      unawaited(response.finish());
      await result;
    });
  }

  testWidgets('已收到正文结束标记但连接一直不关闭，不重放正文', (t) async {
    final run = AgentRun('stop-without-done')..start();
    addTearDown(run.finish);
    final response = _Response(200);
    final client = _Client([response, _ok()]);
    final answer = _sendModel(client, run);
    await flushModel(t);
    response.delta('完整段落');
    response.chunk('data: {"choices":[{"finish_reason":"stop"}]}\n\n');
    await flushModel(t);
    await t.pump(const Duration(seconds: 61));
    await flushModel(t);
    expect((await answer).text, '完整段落');
    expect(client.requests, hasLength(1));
    expect(response.events.hasListener, isFalse);
  });

  testWidgets('正文暂停时半行心跳、注释和推理字节都能维持连接', (t) async {
    final run = AgentRun('heartbeat')..start();
    addTearDown(run.finish);
    final response = _Response(200);
    final client = _Client([response]);
    final result = _sendModel(client, run);
    await flushModel(t);
    response.delta('开头');
    await flushModel(t);
    await t.pump(const Duration(seconds: 40));
    response.chunk(': ping');
    await t.pump();
    await t.pump(const Duration(seconds: 40));
    response.chunk('\n\n: 仍在处理\n\n');
    await t.pump();
    await t.pump(const Duration(seconds: 40));
    _emitModel(response, {'reasoning_content': '核对'});
    await t.pump();
    await t.pump(const Duration(seconds: 40));
    expect(response.events.hasListener, isTrue);
    response.delta('结尾');
    unawaited(response.finish());
    await flushModel(t);
    expect((await result).text, '开头结尾');
    expect(client.requests, hasLength(1));
  });

  testWidgets('正文后原生工具参数只收一半就挂住，不执行也不续写', (t) async {
    final run = AgentRun('partial-tool')..start();
    addTearDown(run.finish);
    final response = _Response(200);
    final client = _Client([response, _ok()]);
    Object? error;
    final result = _sendModel(client, run).then<void>(
      (_) => fail('不能交付半截工具调用'),
      onError: (Object e) {
        error = e;
      },
    );
    await flushModel(t);
    response.delta('先算一下');
    _emitModel(response, {
      'tool_calls': [
        {
          'index': 0,
          'id': 'unfinished',
          'function': {'name': 'calculate', 'arguments': '{"expr":'},
        },
      ],
    });
    await flushModel(t);
    await t.pump(const Duration(seconds: 61));
    await flushModel(t);
    expect(error, isNotNull);
    expect(client.requests, hasLength(1));
    expect(run.budget.hasToolAttempts, isFalse);
    expect(response.events.hasListener, isFalse);
    unawaited(response.finish());
    await flushModel(t);
    await result;
    expect(run.budget.hasToolAttempts, isFalse);
  });

  testWidgets('弹过确认后正文挂住，只接写正文', (t) async {
    final run = AgentRun('approved-idle')..start();
    addTearDown(run.finish);
    run.requestApproval('memory');
    run.resolveApproval('memory', false);
    final response = _Response(200);
    final client = _Client([response, _ok()]);
    final result = _sendModel(client, run);
    await flushModel(t);
    response.delta('已有正文');
    await flushModel(t);
    await t.pump(const Duration(seconds: 61));
    await flushModel(t);
    expect(response.events.hasListener, isFalse);
    final answer = await result;
    expect(answer.text, '已有正文好的');
    expect(client.requests, hasLength(2));
    expect(client.requests.last.body['tool_choice'], 'none');
    unawaited(response.finish());
    await flushModel(t);
  });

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
      if (!_responses && field == 'reasoning_content') {
        _emitModel(response, {'reasoning_summary': '摘要'});
      }
      for (var elapsed = 0; elapsed < seconds; elapsed += 20) {
        _emitModel(response, {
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
        _responses || field == 'reasoning_summary'
            ? answer?.summary
            : answer?.reasoning,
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
      _emitModel(response, {});
      _emitModel(response, {'role': 'assistant'});
      _emitModel(response, {
        'content': '',
        'reasoning_content': '',
        'reasoning': '',
        'reasoning_summary': '',
      });
      _emitModel(response, {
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
      _emitModel(response, {'reasoning_content': '思'});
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
    _emitModel(response, {'reasoning': '迟到推理', 'content': '迟到回答'});
    unawaited(response.finish());
    await flushModel(t);
    await done;
    expect(updates, count);
    expect(_responses ? retained?.summary : retained?.reasoning, '思' * 9);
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
    refused.chunk(
      _responses
          ? '{"error":{"type":"invalid_request_error","param":"reasoning.summary"}}'
          : 'unsupported reasoning_effort',
    );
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
          deadline: Duration(
            seconds: stage == '任务'
                ? 17
                : stage == '流式空闲'
                ? 360
                : 180,
          ),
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
      // 仅有推理时没有可续写的正文，仍按原空闲上限停止。
      if (stage == '流式空闲') _emitModel(response, {'reasoning_content': '等待'});
      await t.pump();
      final seconds = switch (stage) {
        '连接' => 15,
        '首字' => 150,
        '任务' => 17,
        _ => 300,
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
}

void _profileTests() {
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
      output: 11000,
    );
    final run = AgentRun('cost', budget: AgentBudget(policy: policy))..start();
    addTearDown(run.finish);
    final client = _Client([
      _rejected('reasoning_effort'),
      _rejected('max_tokens'),
      _ok(),
    ]);
    await expectLater(
      _sendModel(client, run),
      throwsA(isA<AiEndpointException>()),
    );
    expect(client.requests.map((r) => r.body['max_tokens']), [8000, 3000]);
    expect(run.metrics['estimatedMicros'], greaterThan(3000));
    expect(run.metrics['effortFallbacks'], 1);
    expect(run.metrics['outputFallbacks'], isNull);
    expect(run.metrics['compatibilityRetries'], 1);
  });

  group('窗口反馈', () {
    Future<void> confirm(AiProfiles settings, int limit) async {
      final e = settings.endpoint!;
      final adapter = settings.adapterFor(e)
        ..reportedWindow(limit)
        ..confirmWindow(limit);
      await settings.remember(e, adapter);
    }

    test('仅确认后的上限可重载，按协议路径和模型隔离', () async {
      _seed();
      final settings = await AiProfiles.load();
      final e = settings.endpoint!;
      final adapter = settings.adapterFor(e)..reportedWindow(8192);
      expect(adapter.feedbackWindow, 0);
      await settings.remember(e, adapter);
      expect((await AiProfiles.load()).feedbackWindow, 0);
      adapter.confirmWindow(8192);
      expect(adapter.feedbackWindow, 8192);
      await settings.remember(e, adapter);
      expect(settings.feedbackWindow, 8192);
      final loaded = await AiProfiles.load();
      expect(loaded.limit, 258000);
      expect(loaded.taskLimits.window, 0);
      expect(loaded.feedbackWindow, 8192);
      expect(loaded.effectiveWindow, 8192);
      expect(loaded.adapterFor(e).feedbackWindow, 8192);
      final records = jsonEncode(loaded.active['observations']);
      for (final private in [e.url, e.model, e.key]) {
        expect(records, isNot(contains(private)));
      }
      for (final (url, model) in [
        ('https://example.org/v2', e.model),
        ('https://other.example/v1', e.model),
        (e.url, 'other-model'),
      ]) {
        loaded.active.addAll({'url': url, 'model': model});
        expect(loaded.adapterFor(loaded.endpoint!).feedbackWindow, 0);
        expect(loaded.feedbackWindow, 0);
        expect(loaded.effectiveWindow, 32000);
      }
      loaded.active.addAll({
        'url': '${e.url}/chat/completions/',
        'model': e.model,
        'key': 'rotated',
      });
      expect(loaded.feedbackWindow, 8192);
      expect(loaded.effectiveWindow, 8192);
    });

    test('取配置、手动核对与接口反馈中较小的值，未核对时不超过 32K', () async {
      _seed();
      final settings = await AiProfiles.load();
      final e = settings.endpoint!;
      await confirm(settings, 64000);
      expect(settings.feedbackWindow, 64000);
      expect(settings.effectiveWindow, 32000);
      for (final (limit, verified, expected) in [
        (258000, 128000, 64000),
        (258000, 16000, 16000),
        (8192, 16000, 8192),
        (4096, 0, 4096),
      ]) {
        settings.active.addAll({
          'limit': limit,
          'taskLimits': {
            e.model: {'window': verified},
          },
        });
        await settings.persist();
        await confirm(settings, 64000);
        final loaded = await AiProfiles.load();
        expect(loaded.limit, limit);
        expect(loaded.taskLimits.window, verified);
        expect(loaded.feedbackWindow, 64000);
        expect(loaded.effectiveWindow, expected);
      }
    });

    for (final (limit, expected) in [(258000, 200000), (128000, 128000)]) {
      test('配置 $limit 时重核 200K 清除旧反馈，迟到对话无法写回，新反馈仍可生效', () async {
        _seed();
        final settings = await AiProfiles.load();
        final e = settings.endpoint!;
        settings.active['limit'] = limit;
        await settings.persist();
        await confirm(settings, 8000);
        final old = settings.adapterFor(e)..toolResult(true);
        final separate = await AiProfiles.load();
        final other = separate.adapterFor(e)..toolResult(false);
        expect(old.feedbackWindow, 8000);
        expect(other.feedbackWindow, 8000);

        Future<void> check(int feedback, int effective) async {
          for (final profiles in [settings, await AiProfiles.load()]) {
            expect(profiles.limit, limit);
            expect(profiles.taskLimits.window, 200000);
            expect(profiles.feedbackWindow, feedback);
            expect(profiles.adapterFor(e).feedbackWindow, feedback);
            expect(profiles.effectiveWindow, effective);
          }
        }

        settings.active['taskLimits'] = {
          e.model: {'window': 200000},
        };
        await settings.persist();
        await check(0, expected);
        await settings.remember(e, old);
        await check(0, expected);
        await separate.remember(e, other);
        await check(0, expected);

        await confirm(settings, 16000);
        await check(16000, 16000);
        await settings.remember(e, old);
        await separate.remember(e, other);
        await check(16000, 16000);
        settings.active['taskLimits'] = {
          e.model: {'window': 200000, 'output': 12000},
        };
        await settings.persist();
        await check(16000, 16000);
        expect((await AiProfiles.load()).taskLimits.output, 12000);

        final prior = settings.adapterFor(e);
        await settings.persist(recheckedWindow: true);
        await check(0, expected);
        await settings.remember(e, prior);
        await check(0, expected);
      });
    }

    test('旧版 reportedWindow 和无效反馈不改变生效窗口或其他观测', () async {
      _seed();
      final settings = await AiProfiles.load();
      final e = settings.endpoint!;
      final id = settings.adapterFor(e).id;
      for (final bad in [null, -1, 0, 1023, 10000001, '8192', 8192.5, true]) {
        FlutterSecureStorage.setMockInitialValues({
          'ai.profiles': jsonEncode([
            {
              ..._profile,
              'observations': {
                id: {
                  'reportedWindow': 4096,
                  if (bad != null) 'feedbackWindow': bad,
                  'stream_options': false,
                },
              },
            },
          ]),
        });
        final loaded = await AiProfiles.load();
        final adapter = loaded.adapterFor(e);
        expect(adapter.offers('stream_options'), isFalse);
        expect(adapter.feedbackWindow, 0, reason: '反馈为 $bad');
        expect(loaded.feedbackWindow, 0);
        expect(loaded.effectiveWindow, 32000);
      }
    });

    test('迟到的大窗口或无关观测不能放大已收紧的窗口', () async {
      _seed();
      final settings = await AiProfiles.load();
      final stale = await AiProfiles.load();
      final e = settings.endpoint!;
      final larger = settings.adapterFor(e)
        ..reportedWindow(16000)
        ..confirmWindow(16000);
      final other = stale.adapterFor(e)..toolResult(true);
      await confirm(settings, 8192);
      await settings.remember(e, larger);
      expect(settings.feedbackWindow, 8192);
      expect((await AiProfiles.load()).feedbackWindow, 8192);
      await stale.remember(e, other);
      final loaded = await AiProfiles.load();
      expect(loaded.adapterFor(e).snapshot['toolSuccesses'], 1);
      expect(loaded.feedbackWindow, 8192);
      expect(loaded.effectiveWindow, 8192);
      await confirm(loaded, 4096);
      expect((await AiProfiles.load()).effectiveWindow, 4096);
    });

    for (final brightness in Brightness.values) {
      testWidgets('窄屏大字 $brightness 显示生效窗口，保留手动询问和高级设置折叠', (t) async {
        _size(t, const Size(320, 660));
        _seed();
        await confirm(await AiProfiles.load(), 8192);
        final reply = _Response(200)
          ..chunk(
            jsonEncode(ModelLoopback.answer('{"context_window_tokens":64000}')),
          );
        unawaited(reply.events.close());
        final client = _Client([reply]);
        final previous = HttpOverrides.current;
        addTearDown(() => HttpOverrides.global = previous);
        HttpOverrides.global = _Overrides(client);
        await t.pumpWidget(
          _app(const AiSettingsPage(), brightness: brightness, scale: 1.6),
        );
        await t.pumpAndSettle();
        final advanced = find.text('高级设置');
        final summary = find.textContaining('当前实际生效窗口 8192');
        final source = find.textContaining('接口反馈');
        final ask = find.text('询问模型窗口大小');
        expect(summary, findsNothing);
        expect(source, findsNothing);
        expect(ask, findsNothing);
        await t.scrollUntilVisible(
          advanced,
          150,
          scrollable: find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await t.pumpAndSettle();
        await t.tap(advanced);
        await t.pumpAndSettle();
        await t.ensureVisible(summary);
        await t.pumpAndSettle();
        expect(summary.hitTestable(), findsOneWidget);
        expect(source.hitTestable(), findsOneWidget);
        expect(find.textContaining('配置上限 258K'), findsOneWidget);
        expect(find.text('额外请求一次，结果需核对'), findsOneWidget);
        expect(client.requests, isEmpty);
        await t.ensureVisible(ask);
        await t.pumpAndSettle();
        await t.tap(ask);
        await t.pumpAndSettle();
        expect(client.requests, hasLength(1));
        expect(
          client.requests.single.body['messages'].single['content'],
          contains('context_window_tokens'),
        );
        expect(find.textContaining('配置上限 64K'), findsOneWidget);
        expect(summary, findsOneWidget);
        expect(source, findsOneWidget);
        expect((await AiProfiles.load()).effectiveWindow, 8192);
        await t.pump(const Duration(seconds: 5));
        await t.ensureVisible(advanced);
        await t.pumpAndSettle();
        await t.tap(advanced);
        await t.pumpAndSettle();
        expect(summary, findsNothing);
        expect(source, findsNothing);
        expect(ask, findsNothing);
        expect(t.takeException(), isNull);
      });
    }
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
      expect(bytes, utf8.encode('$gugaHandbookWithoutExamples\n'));
      prefixes.add(bytes);
      expect(system, isNot(contains('召回甲')));
      expect(
        system,
        startsWith('$gugaHandbookWithoutExamples\n$gugaAnswerStrategy\n'),
      );
      expect(system, contains('guga-card'));
      final layer = turnInstructions(body['messages']);
      expect(layer, isNot(contains('```guga-card')));
      expect(layer, contains('召回甲'));
      expect(body['tools'], isNotEmpty);
      expect(run.metrics['modelRequests'], 1);
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(prefixes.first, prefixes.last);
  });

  test('M2A S6 回答策略涵盖结构选择和首帧核对', () {
    for (final point in ['首帧', '极值', '单位', '读数', '可见控件', '原件', '不可重叠']) {
      expect(gugaAnswerStrategy, contains(point));
    }
  });
  test('固定预留和步数不随问题变化，普通轮不带上限', () async {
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
    expect(outputs, everyElement(8000));
    expect(steps, everyElement(AgentBudget.maxModels));
    final ordinary = AgentRun('ordinary')..start();
    addTearDown(ordinary.finish);
    final client = _Client([_ok()]);
    await _sendModel(client, ordinary);
    expect(client.requests.single.body, isNot(contains('max_tokens')));
    expect(ordinary.metrics['outputAllocation'], outputs.first);
    expect(ordinary.metrics['modelRequests'], 1);
  });
}

void _timedPageTests() {
  testWidgets('M2A S1 推理进度 仅收到推理后停滞，正式页面在空闲上限前先到整轮截止', (t) async {
    final response = _Response(200);
    final flow = _ChatFlow(t, [response], chat: _Chat());
    await flow.start();
    await flow.send('请说明过程');
    await flow.until(() => flow.client.requests.isNotEmpty);
    _emitModel(response, {
      'reasoning_summary': [
        {'type': 'summary_text', 'text': '正在核对'},
      ],
    });
    await flow.flush();
    await t.pump(const Duration(seconds: 40));
    response.chunk(': ping\n\n');
    _emitModel(response, {'reasoning': '', 'role': 'assistant'});
    await flow.flush();
    expect(find.text('重新发送'), findsNothing);
    await t.pump(const Duration(seconds: 90));
    await flow.flush();
    expect(find.text('重新发送'), findsNothing);
    await t.pump(const Duration(seconds: 51));
    await flow.flush();
    expect(find.textContaining('任务超时'), findsOneWidget);
    expect(find.textContaining('已停止后续请求'), findsOneWidget);
    expect(find.textContaining('首字超时'), findsNothing);
    await flow.reply(0, '迟到正文');
    expect(find.textContaining('迟到正文', findRichText: true), findsNothing);
  });
  for (final idle in [false, true]) {
    testWidgets('M2A S1 ${idle ? "正文断流自动续写" : "首字前卡死保留原因"}，迟到回复不能进入下一轮', (
      t,
    ) async {
      final chat = _Chat();
      final flow = _ChatFlow(t, [
        _Response(200),
        if (idle) _ok(),
        _ok(),
      ], chat: chat);
      await flow.start();
      await flow.send('第一轮问题');
      await flow.until(() => flow.client.requests.isNotEmpty);
      if (idle) {
        flow.client.responses.first.delta('收到前半句');
        await flow.flush();
      }
      await t.pump(Duration(seconds: idle ? 61 : 151));
      await flow.flush();
      if (idle) {
        await flow.until(() => chat.saved?.messages.length == 2);
        expect(find.textContaining('收到前半句', findRichText: true), findsWidgets);
        expect(chat.saved!.messages.last['content'], '收到前半句好的');
        expect(find.text('重新发送'), findsNothing);
        expect(flow.client.requests, hasLength(2));
      } else {
        expect(find.textContaining('首字超时'), findsOneWidget);
        expect(find.textContaining('未收到任何输出'), findsOneWidget);
        expect(find.text('重新发送'), findsOneWidget);
      }
      await flow.reply(0, '迟到回答');
      await flow.send('下一轮问题');
      await flow.until(
        () => chat.saved?.messages.lastOrNull?['content'] == '好的',
      );
      expect(flow.client.requests, hasLength(idle ? 3 : 2));
      final saved = chat.saved!.messages;
      expect(saved, hasLength(4));
      if (!idle) {
        expect(saved.first['content'], '第一轮问题');
        expect(saved[1]['content'], isEmpty);
        expect(saved[1]['interrupted'], isTrue);
        expect(saved[1]['error'], contains('首字超时'));
        final history = conversationRows(
          flow.client.requests.last.body['messages'],
        );
        expect(history.map((m) => m['role']), [
          'system',
          'user',
          'assistant',
          'user',
        ]);
        expect(clockBody(history[1]['content']), '第一轮问题');
        expect(history[2]['content'], '〔应用说明：这一轮中断，内容未写完〕');
        expect(clockBody(history.last['content']), '下一轮问题');
      }
      expect(jsonEncode(chat.saved!.messages), isNot(contains('迟到回答')));
      expect(
        jsonEncode(flow.client.requests.last.body),
        isNot(contains('迟到回答')),
      );
    });
  }
  testWidgets('合流 图中断点补到公式尾文才到期，落盘和下一轮都只保留一份', (t) async {
    const before = '见图 1，拖动滑块。';
    const after = '若 x < 3，y = {a + b}。';
    final chat = _Chat();
    final first = _Response(200);
    final next = _Response(200);
    final flow = _ChatFlow(t, [first, next, _ok()], chat: chat);
    await flow.start();
    await flow.send('解释惯性');
    await flow.until(() => flow.client.requests.isNotEmpty);
    first.delta('$before\n```guga\n<metric label="值" value={');
    await flow.flush();
    await t.pump(const Duration(seconds: 61));
    await flow.flush();
    expect(flow.client.requests, hasLength(2));
    next.delta('2}/>\n$after');
    await flow.flush();
    for (var i = 0; i < 11; i++) {
      await t.pump(const Duration(seconds: 10));
      next.chunk(': ping\n\n');
      await t.pump();
    }
    expect(find.byTooltip('停止'), findsOneWidget);
    await t.pump(const Duration(seconds: 10));
    await flow.waitForFigure();
    expect(flow.client.requests, hasLength(2));
    final saved = chat.saved!.messages.last;
    expect(saved['failed'], isNot(true));
    expect(saved['content'], '$before\n${failedFigure()}\n$after');
    await flow.reply(0, '迟到首稿');
    await flow.reply(1, '迟到补写');
    await flow.send('请接着写');
    await flow.until(() => chat.saved?.messages.length == 4);
    expect(flow.client.requests, hasLength(3));
    final rows = flow.client.requests.last.body['messages'] as List;
    final text =
        rows.where((m) => m['role'] == 'assistant').single['content'] as String;
    expect(before.allMatches(text), hasLength(1));
    expect(after.allMatches(text), hasLength(1));
    expect(text, isNot(contains('<metric')));
    expect(text, isNot(contains('迟到')));
  });

  for (final resume in [false, true]) {
    testWidgets('总时限到时保留正文并可接着写，${resume ? "续写未出首字" : "原连接持续有心跳"}', (t) async {
      final chat = _Chat();
      final response = _Response(200);
      final flow = _ChatFlow(t, [
        response,
        if (resume) _Response(200),
        _ok(),
      ], chat: chat);
      await flow.start();
      await flow.send('解释惯性');
      await flow.until(() => flow.client.requests.isNotEmpty);
      response.delta('已经写好的部分');
      await flow.flush();
      if (resume) {
        await t.pump(const Duration(seconds: 61));
        await flow.flush();
        expect(flow.client.requests, hasLength(2));
        await t.pump(const Duration(seconds: 120));
      } else {
        for (var i = 0; i < 17; i++) {
          await t.pump(const Duration(seconds: 10));
          response.chunk(': ping\n\n');
          await t.pump();
        }
        expect(find.byTooltip('停止'), findsOneWidget);
        await t.pump(const Duration(seconds: 11));
      }
      await flow.until(() => find.byTooltip('停止').evaluate().isEmpty);
      final count = resume ? 2 : 1;
      expect(flow.client.requests, hasLength(count));
      expect(chat.saved!.messages.last['content'], '已经写好的部分');
      expect(chat.saved!.messages.any((m) => m['failed'] == true), isFalse);
      expect(
        chat.saved!.messages.last['activities'].join(),
        contains('已保留收到的正文'),
      );
      expect(find.text('重新发送'), findsNothing);
      for (var i = 0; i < count; i++) {
        await flow.reply(i, '迟到正文');
      }
      await flow.send('请接着写');
      await flow.until(() => chat.saved?.messages.length == 4);
      expect(flow.client.requests, hasLength(count + 1));
      final rows = flow.client.requests.last.body['messages'] as List;
      expect(
        rows.where((m) => m['role'] == 'assistant').single['content'],
        '已经写好的部分\n〔应用说明：这一轮中断，内容未写完〕',
      );
      expect(jsonEncode(rows), isNot(contains('迟到正文')));
      expect(jsonEncode(chat.saved!.messages), isNot(contains('迟到正文')));
    });
  }

  testWidgets('普通回答输出预算耗尽后正文入档，用户可在下一轮接着写', (t) async {
    final chat = _Chat();
    final flow = _ChatFlow(t, [_Response(200), _ok()], chat: chat);
    await flow.start(outputCap: 1024);
    await flow.send('解释什么是向量');
    await flow.until(() => flow.client.requests.isNotEmpty);
    final first = flow.client.responses.first..delta('一个向量既有');
    first.chunk(
      'data: {"choices":[{"finish_reason":"length"}],"usage":{"prompt_tokens":3000,"completion_tokens":1024}}\n\n',
    );
    unawaited(first.events.close());
    await flow.until(() => find.byTooltip('停止').evaluate().isEmpty);
    expect(flow.client.requests.single.body['max_tokens'], 1024);
    expect(chat.saved!.messages.last['content'], '一个向量既有');
    expect(chat.saved!.messages.any((m) => m['failed'] == true), isFalse);
    expect(chat.saved!.messages.last['activities'].join(), contains('输出达到限制'));
    await flow.send('请接着写');
    await flow.until(() => chat.saved?.messages.length == 4);
    expect(flow.client.requests, hasLength(2));
    final rows = flow.client.requests.last.body['messages'] as List;
    expect(
      rows.where((m) => m['role'] == 'assistant').single['content'],
      '一个向量既有\n〔应用说明：这一轮中断，内容未写完〕',
    );
    expect(flow.client.requests.last.body['max_tokens'], 1024);
  });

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
    expect(
      next['messages'].first['content'],
      startsWith(gugaHandbookWithoutExamples),
    );
    expect(jsonEncode(next['tools']), contains('calculate'));
    final saved = await AiProfiles.load();
    final stats = saved.adapterFor(saved.endpoint!).snapshot;
    expect(stats['toolAttempts'], 2);
    expect(stats['toolSuccesses'], 1);
    expect(stats['firstMs'], isA<int>());
    expect(stats['turnMs'], greaterThanOrEqualTo(stats['firstMs'] as int));
    expect(flow.client.requests.map((r) => r.body['max_tokens']), [
      8000,
      8000,
      8000,
      8000,
    ]);
  });
}

void _profilePageTests() {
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
      startsWith(gugaHandbookWithoutExamples),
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
