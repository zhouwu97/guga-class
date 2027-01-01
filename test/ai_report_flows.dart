part of 'ai_lesson_test.dart';

const _reportQuestion =
    '我这学期 GPA 从 3.1 提到 3.6，各科成绩：高数 72→88、英语 80→85、C++ 65→90、大学物理 70→78。帮我做一个可视化复盘，并给下学期建议。';
const _withChecklist = '$_reportQuestion 再附核验清单。';
const _reportFigure =
    '\x60\x60\x60guga\n<metric label="均分" value={85.25}/>\n\x60\x60\x60';
const _completeReport =
    '## 一、总览\n$_reportFigure\n\n## 二、进步\n$_reportFigure\n\n## 三、目标\n$_reportFigure\n\n## 四、总结\n下一步先检查物理错题。';

_Response _reportResponse(String body) {
  final response = _Response(200)..delta(body);
  unawaited(response.finish());
  return response;
}

Future<Completion> _reportRun(
  _Client client,
  AgentRun run, {
  String question = _reportQuestion,
  void Function(Completion)? update,
  int? maxTokens,
  int budget = 32000,
}) => runAgent(
  client,
  _runEndpoint(run, 'gpt-6.2-sol'),
  LocalTerm.create('学期'),
  [
    {'role': 'user', 'content': question},
  ],
  budget: budget,
  run: run,
  update: update ?? (_) {},
  onTool: (_) {},
  maxTokens: maxTokens,
);

void _reportTests() {
  _Response measured(
    String text,
    int input,
    int output, {
    String reason = 'stop',
  }) {
    final r = _Response(200)..delta(text);
    final event = {
      'choices': [
        {'finish_reason': reason},
      ],
      'usage': {
        'prompt_tokens': input,
        'completion_tokens': output,
        'total_tokens': input + output,
      },
    };
    r.chunk('data: ${jsonEncode(event)}\n\n');
    unawaited(r.finish());
    return r;
  }

  group('练习重出', () {
    // 选项数组中途缺括号，不能用结尾修复替代补发。
    const bad =
        '```guga-study\n{"title":"练习","questions":[["选出偶数",["一","二",1,"二可以被二整除"]]}\n```';
    const good =
        '```guga-study\n{"title":"练习","questions":[["选出偶数",["一","二"],1,"二可以被二整除"]]}\n```';
    test('仅重出不合格的练习，前后正文、图和已通过的题目原样保留', () async {
      final run = AgentRun('quiz')..start();
      addTearDown(run.finish);
      final client = _Client([
        measured('讲解\n$_reportFigure\n$good\n$bad\n结尾', 200, 100),
        measured(good, 300, 90),
        if (aiBuiltinEnabled) measured(_studyResult([1, 1]), 300, 30),
      ]);
      final answer = await _reportRun(client, run);
      expect(client.requests, hasLength(aiBuiltinEnabled ? 3 : 2));
      expect(client.requests[1].body['tool_choice'], 'none');
      if (aiBuiltinEnabled) {
        final wire = utf8.decode(client.requests.last.wire);
        expect('选出偶数'.allMatches(wire), hasLength(2));
        expect(wire, isNot(contains('二可以被二整除')));
      }
      expect(answer.text, '讲解\n$_reportFigure\n$good\n$good\n结尾');
      expect(run.metrics['modelRequests'], client.requests.length);
    });

    test('第二次仍有误或夹带指令只保留原文，不再重试或执行操作', () async {
      for (final text in [bad, '其他正文\n$good', '$good\n{"tool":"calculate"}']) {
        final run = AgentRun('quiz')..start();
        addTearDown(run.finish);
        final client = _Client([
          measured(bad, 200, 100),
          measured(text, 300, 90),
        ]);
        expect((await _reportRun(client, run)).text, bad);
        expect(client.requests, hasLength(2));
      }
    });

    for (final local in [false, true]) {
      test('仅有完成帧的流也能恢复练习，本机修复 $local', () async {
        final run = AgentRun('quiz')..start();
        addTearDown(run.finish);
        final client = _Client([
          _reportResponse(local ? good.replaceFirst(']]}', ']}') : bad),
          if (!local) _reportResponse(good),
          if (aiBuiltinEnabled) _reportResponse(_studyResult([1])),
        ]);
        expect((await _reportRun(client, run)).text, good);
        expect(
          client.requests,
          hasLength((aiBuiltinEnabled ? 2 : 1) + (local ? 0 : 1)),
        );
      });
    }

    test('合格练习和普通代码中的示例都不补发', () async {
      for (final text in [good, '````markdown\n$bad\n````']) {
        final run = AgentRun('quiz')..start();
        addTearDown(run.finish);
        final check = aiBuiltinEnabled && text == good;
        final client = _Client([
          measured(text, 200, 100),
          if (check) measured(_studyResult([1]), 200, 20),
        ]);
        expect((await _reportRun(client, run)).text, text);
        expect(client.requests, hasLength(check ? 2 : 1));
        if (check) {
          expect(
            utf8.decode(client.requests.last.wire),
            isNot(contains('二可以被二整除')),
          );
        }
      }
    });
  });

  for (final (label, draft) in [
    ('三节无图', '## 现状\n甲耗时更短。\n## 取舍\n乙成本更低。\n## 结论\n优先甲，预算紧时用乙。'),
    (
      '七节两图',
      '## 一、现状\n$_reportFigure\n## 二、变化\n$_reportFigure\n'
          '## 三、原因\n需求增长。\n## 四、影响\n交付放缓。\n## 五、风险\n交付延期。\n'
          '## 六、建议\n提前分批。\n## 七、收尾\n周五检查进度。',
    ),
    ('无标题的无序列表', '- 甲交付快\n- 乙单价低\n- 优先保交期，选甲'),
  ]) {
    test('M3a $label 完整收尾只请求一次', () async {
      final run = AgentRun('complete')..start();
      addTearDown(run.finish);
      final client = _Client([_reportResponse(draft), _reportResponse('多余')]);
      expect((await _reportRun(client, run)).text, draft);
      expect(client.requests, hasLength(1));
      expect(run.metrics['truncatedContinuations'], isNull);
    });
  }

  test('M3a length 只从断点接续，按实报结算剩余额度', () async {
    const draft = '先试点。理由是返工成';
    final run = AgentRun(
      'length',
      budget: AgentBudget(policy: const TaskLimits(output: 9000)),
    )..start();
    addTearDown(run.finish);
    final client = _Client([
      measured(draft, 5000, 8192, reason: 'length'),
      measured('本更低。', 5500, 10),
    ]);
    final stream = <String>[];
    final result = await _reportRun(
      client,
      run,
      update: (v) => stream.add(v.text),
    );
    expect(result.text, '先试点。理由是返工成本更低。');
    expect(stream.last, result.text);
    expect(client.requests.map((r) => r.body['max_tokens']), [8000, 808]);
    expect(run.metrics['reportedTokens'], 18702);
    final request = client.requests.last.body;
    expect(request['tools'], client.requests.first.body['tools']);
    final messages = request['messages'] as List;
    expect(messages[messages.length - 2]['content'], draft);
    final prompt = messages.last['content'];
    expect(prompt, contains('断点'));
    expect(prompt, contains('不重复'));
    expect(prompt, isNot(contains('另开')));
    expect(run.metrics['truncatedContinuations'], 1);
  });

  test('截断与成功空答分别计数，交替发生仍能续接，恢复不重领', () async {
    final run = AgentRun('continue')..start();
    addTearDown(run.finish);
    final client = _Client([
      measured('前', 300, 20, reason: 'length'),
      measured('', 400, 10),
      measured('中', 500, 15, reason: 'length'),
      measured(' ', 600, 20),
      measured('后', 700, 10),
    ]);
    final answer = await _reportRun(client, run);
    expect(answer.text, '前中后');
    final saved = run.budget.snapshot;
    expect(saved['emptyContinuations'], 2);
    expect(saved['truncatedContinuations'], 2);
    final restored = AgentBudget.restore(saved, run.budget.policy);
    for (final reason in ContinuationReason.values) {
      expect(restored.canContinue(reason), isFalse);
    }
    for (final request in client.requests.skip(1)) {
      expect(request.body['tools'], client.requests.first.body['tools']);
      expect(request.body['tool_choice'], 'none');
    }
  });
  test('正常结束不按标题、预告或点名内容追写', () async {
    final run = AgentRun('normal')..start();
    addTearDown(run.finish);
    final client = _Client([measured('第一节，下面补充清单', 200, 20)]);
    expect(
      (await _reportRun(client, run, question: _withChecklist)).text,
      '第一节，下面补充清单',
    );
    expect(client.requests, hasLength(1));
  });
  test('R4 次数、输入、费用、输出额度耗尽或服务端停止时不续写', () async {
    for (final (policy, reply, question) in [
      (
        const TaskLimits(input: 32000),
        measured('初稿', 32000, 300),
        _withChecklist,
      ),
      (const TaskLimits(output: 6000), _reportResponse('初稿'), _withChecklist),
      (
        const TaskLimits(cost: 0.03, inputPrice: 1, outputPrice: 1),
        measured('初稿', 29900, 100),
        _withChecklist,
      ),
      (const TaskLimits(), measured('初稿', 5000, 8192), _reportQuestion),
      (
        const TaskLimits(),
        measured('初稿', 5000, 200, reason: 'content_filter'),
        _withChecklist,
      ),
    ]) {
      final run = AgentRun('cap', budget: AgentBudget(policy: policy))..start();
      addTearDown(run.finish);
      final client = _Client([reply]);
      expect((await _reportRun(client, run, question: question)).text, '初稿');
      expect(client.requests, hasLength(1));
      expect(run.metrics['modelRequests'], 1);
      expect(run.metrics['truncatedContinuations'], isNull);
    }
    final budget = AgentBudget();
    for (var i = 1; i < AgentBudget.maxModels; i++) {
      budget.model();
    }
    final run = AgentRun('count', budget: budget)..start();
    addTearDown(run.finish);
    final client = _Client([_ok()]);
    expect(
      (await _reportRun(client, run, question: _withChecklist)).text,
      '好的',
    );
    expect(client.requests, hasLength(1));
  });

  test('R4 截断的工具指令和首轮异常不能发起补充', () async {
    for (final responses in [
      [measured('{"tool":"calculate"}', 6000, 300, reason: 'length')],
      [measured('{"tool":"calcu', 6000, 300, reason: 'length')],
      [measured('{"courses":[]}', 6000, 300, reason: 'length')],
      [measured('{"memory":{}}', 6000, 300, reason: 'length')],
      [measured('<tool_call>abc', 6000, 300, reason: 'length')],
      _gatewayFailures(503, 'busy'),
    ]) {
      final run = AgentRun('failed')..start();
      addTearDown(run.finish);
      final client = _Client(responses);
      await expectLater(
        _reportRun(client, run),
        throwsA(isA<AiEndpointException>()),
      );
      expect(client.requests, hasLength(responses.length));
      expect(run.budget.counts['truncatedContinuations'], isNull);
      for (final request in client.requests) {
        expect(request.body, client.requests.first.body);
      }
    }
  });
}

void _reportChatTests() {
  testWidgets('R4 工具失败后允许答复，不再发起补充', (t) async {
    final chat = _Chat();
    final flow = _ChatFlow(t, [_Response(200), _Response(200)], chat: chat);
    await flow.start();
    await flow.send(_withChecklist);
    flow.requestTool(0, 'calculate', {
      'expr': {'op': 'unknown'},
    });
    await flow.flush(8);
    expect(
      flow.client.requests.last.body['messages'].last['content'],
      contains('"error"'),
    );
    await flow.reply(1, '本轮计算未完成。');
    await t.pumpAndSettle();
    expect(chat.saved!.messages.last['content'], '本轮计算未完成。');
    expect(flow.client.requests, hasLength(2));
    expect(t.takeException(), isNull);
  });
  testWidgets('R4 工具前后的正文已覆盖点名要求，不再请求补充', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final chat = _Chat();
    final flow = _ChatFlow(t, [_Response(200), _Response(200)], chat: chat);
    await flow.start();
    await flow.send('$_reportQuestion 请包含「诊断」。');
    const before = '## 一、总览\n$_reportFigure\n\n## 二、诊断\n$_reportFigure';
    const after = '## 三、目标\n$_reportFigure\n\n## 四、总结\n补强物理。';
    flow.client.responses[0].delta(before);
    await flow.query(0, 'calculate', {
      'expr': {
        'op': 'add',
        'args': [88, 85],
      },
    });
    await flow.reply(1, after);
    await flow.waitForFigure();
    expect(chat.saved!.messages.last['content'], '$before\n\n$after');
    expect(flow.client.requests, hasLength(2));
    expect(t.takeException(), isNull);
  });
  for (final during in [false, true]) {
    testWidgets('R4 停止${during ? "续写" : "首稿"}后保留已读正文，迟到回包不再发起请求', (t) async {
      final flow = _ChatFlow(t, [
        _Response(200),
        _Response(200),
      ], chat: _Chat());
      await flow.start();
      await flow.send(_withChecklist);
      const first = '## 一、总览\n四科都进步。';
      const more = '## 二、行动\n物理每周做两次练习。';
      if (during) {
        flow.client.responses.first
          ..delta(first)
          ..chunk('data: {"choices":[{"finish_reason":"length"}]}\n\n');
        unawaited(flow.client.responses.first.finish());
        await flow.flush(8);
        expect(flow.client.requests, hasLength(2));
      }
      final pending = flow.client.responses[during ? 1 : 0]
        ..delta(during ? more : first);
      await flow.flush();
      await t.tap(find.byTooltip('停止'));
      await flow.flush();
      pending.delta('迟来的内容');
      unawaited(pending.finish());
      await flow.flush();
      expect(find.text('已停止'), findsOneWidget);
      expect(
        t.widget<Answer>(find.byType(Answer)).text,
        during ? '$first$more' : first,
      );
      expect(flow.client.requests, hasLength(during ? 2 : 1));
      expect(t.takeException(), isNull);
    });
  }
}
