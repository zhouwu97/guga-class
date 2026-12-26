part of 'ai_lesson_test.dart';

const _reportQuestion =
    '我这学期 GPA 从 3.1 提到 3.6，各科成绩：高数 72→88、英语 80→85、C++ 65→90、大学物理 70→78。帮我做一个可视化复盘，并给下学期建议。';
const _withChecklist = '$_reportQuestion 再附核验清单。';
const _reportFigure =
    '\x60\x60\x60guga\n<metric label="均分" value={85.25}/>\n\x60\x60\x60';
const _completeReport =
    '## 一、总览\n$_reportFigure\n\n## 二、进步\n$_reportFigure\n\n## 三、目标\n$_reportFigure\n\n## 四、总结\n下一步先检查物理错题。';

const _studyReportTail = '''## 二、三周复习计划
```guga-card
{"type":"study_plan","data":{"title":"三周复习","items":[{"id":"1","date":"2027-01-05","start":"09:00","end":"10:00","subject":"高数","task":"限时做题"}]}}
```

## 三、四门课怎么练
| 科目 | 练习 |
|---|---|
| 高数 | 限时做题 |

## 四、来不及时怎么调
优先做错题。

## 五、今天先做什么
给两道错题标出出错步骤。''';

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
  test('R4 同一任务从补充请求的断点恢复也不重领续写额度', () async {
    final run = AgentRun('before')..start();
    addTearDown(run.finish);
    late Data snapshot;
    run.checkpoint = ({required bool unsafe}) async {
      snapshot = run.budget.snapshot;
    };
    final client = _Client([_reportResponse('第一节'), _reportResponse('第二节')]);
    await _reportRun(client, run, question: _withChecklist);
    expect(snapshot['modelRequests'], 2);
    expect(snapshot['reportSupplements'], 1);
    final restored = AgentRun(
      'restored',
      budget: AgentBudget.restore(snapshot, run.budget.policy),
    )..start();
    addTearDown(restored.finish);
    final again = _Client([_reportResponse('恢复后'), _reportResponse('重复补充')]);
    final result = await _reportRun(again, restored, question: _withChecklist);
    expect(result.text, '恢复后');
    expect(again.requests, hasLength(1));
    expect(restored.metrics['reportSupplements'], 1);
  });

  test('R4 补充不执行工具，也不能输出课表变更或记忆协议', () async {
    final tool = _Response(200)
      ..chunk(
        'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"extra","function":{"name":"calculate","arguments":"{}"}}]}}]}\n\n',
      );
    unawaited(tool.finish());
    for (final r in [
      tool,
      _reportResponse('{"courses":[]}'),
      _reportResponse('{"tool":"update_memory"}'),
      _reportResponse('{"memory":{"value":"不能写入"}}'),
    ]) {
      final run = AgentRun('extra')..start();
      addTearDown(run.finish);
      final client = _Client([_reportResponse('保留原文'), r]);
      final streamed = <String>[];
      final result = await _reportRun(
        client,
        run,
        question: _withChecklist,
        update: (v) => streamed.add(v.text),
      );
      expect(result.text, '保留原文');
      expect(streamed, everyElement('保留原文'));
      expect(client.requests, hasLength(2));
      expect(run.state.tools, isEmpty);
      expect(run.metrics['toolAttempts'], isNull);
    }
  });

  test('R4 简答、纯文字、寒暄、事实和明确拒绝长答既不续写也不注入', () async {
    for (final q in [
      '一句话复盘期末成绩',
      '粗略评估一下，别写太长',
      '不要用工具，纯文字对比 HTTP 和 HTTPS',
      '你好',
      '对比一下 9 和 10 哪个大',
    ]) {
      final run = AgentRun('short')..start();
      addTearDown(run.finish);
      final client = _Client([_ok()]);
      final result = await _reportRun(client, run, question: q);
      expect(result.text, '好的');
      expect(
        combinedInstructions(client.requests.single.body['messages']),
        isNot(contains(ReportWriting.prompt)),
        reason: q,
      );
    }
  });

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
      expect(run.metrics['reportSupplements'], isNull);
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
    expect(client.requests.map((r) => r.body['max_tokens']), [8192, 808]);
    expect(run.metrics['reportedTokens'], 18702);
    final request = client.requests.last.body;
    expect(request, isNot(contains('tools')));
    final messages = request['messages'] as List;
    expect(messages[messages.length - 2]['content'], draft);
    final prompt = messages.last['content'];
    expect(prompt, contains('断点'));
    expect(prompt, contains('不重复'));
    expect(prompt, isNot(contains('另开')));
    expect(run.metrics['reportSupplements'], 1);
  });

  test('M3a 末尾围栏和残句在原位置接完，流提前结束也能补', () async {
    for (final (draft, more, interrupted) in [
      ('$_completeReport\n~~~guga\n<text>第', '一步</text>\n~~~', false),
      ('$_completeReport\n所以，', '先验证。', false),
      ('$_completeReport\n因为', '时间有限。', true),
      ('$_completeReport\n这次评估所依', '据的数据来自现场。', true),
    ]) {
      final run = AgentRun('partial')..start();
      addTearDown(run.finish);
      final first = _Response(200)..delta(draft);
      unawaited(interrupted ? first.events.close() : first.finish());
      final client = _Client([first, _reportResponse(more)]);
      final answer = await _reportRun(client, run);
      expect(answer.text, '$draft$more');
      expect(client.requests, hasLength(2));
    }
  });

  test('M3a 原围栏只缺结束符时换行闭合，补写回显整段首稿时去重', () async {
    const draft = '先试点。\n~~~guga\n<text>流程</text>';
    for (final more in ['~~~', '$draft\n~~~']) {
      final run = AgentRun('close')..start();
      addTearDown(run.finish);
      final client = _Client([_reportResponse(draft), _reportResponse(more)]);
      final stream = <String>[];
      final result = await _reportRun(
        client,
        run,
        update: (v) => stream.add(v.text),
      );
      expect(result.text, '$draft\n~~~');
      expect(stream.last, result.text);
      expect(client.requests, hasLength(2));
    }
  });

  test('M3a 只补点名且缺失的交付项，已写、可选、否定和背景不补', () async {
    const compare = '三个方案对比';
    const ask = '$compare+时间表';
    const draft = '甲快，乙便宜，丙稳。建议选丙。';
    const more = '时间表：周一测试，周五上线。';
    for (final (question, body, missing) in [
      (ask, draft, '时间表'),
      ('请写对比报告，给出排期和风险清单', '$draft\n$more', '风险清单'),
      ('Write a comparison with a timeline.', draft, 'timeline'),
      ('请写评估报告，附风险清单。', _completeReport, '风险清单'),
      ('请出一份报告，必须包含「验收条件」。', draft, '验收条件'),
      ('写一份评估报告，单独列出退出条件。', draft, '退出条件'),
      ('写一份评估报告，单独列出退出条件。', '$draft\n退出条件为成本超标。', null),
      ('请写对比报告，必须包含：时间表。', draft, '时间表'),
      (compare, draft, null),
      ('$compare，不用时间表', draft, null),
      ('$compare，可选附时间表', draft, null),
      ('参考现有时间表，$compare', draft, null),
      ('附件里有时间表，$compare', draft, null),
      ('对比报告，时间表可省略', draft, null),
      ('请对比这些方案，分别给出时间表', draft, '时间表'),
      (ask, '$draft\n$more', null),
      (ask, '$draft\n| 日期 | 任务 |\n|---|---|\n| 周一 | 测试 |', null),
      (ask, '$draft\n- 第一天试运行\n- 第二天检查', null),
      (ask, '$draft\n$_studyReportTail', null),
      (ask, '$draft\n~~~markdown\n$more\n~~~', '时间表'),
    ]) {
      final run = AgentRun('missing')..start();
      addTearDown(run.finish);
      final client = _Client([_reportResponse(body), _reportResponse(more)]);
      final answer = await _reportRun(client, run, question: question);
      expect(
        client.requests,
        hasLength(missing == null ? 1 : 2),
        reason: question,
      );
      expect(answer.text, missing == null ? body : '$body\n\n$more');
      if (missing != null) {
        expect(
          client.requests.last.body['messages'].last['content'],
          contains(missing),
        );
      }
    }
  });

  test('M3a 已预告的后文缺失才补，代码、列表和已兑现承诺不补', () async {
    for (final (draft, missing) in [
      ('$_completeReport\n## 落地方式', true),
      ('$_completeReport\n接下来给出核对步骤。', true),
      ('$_completeReport\n下节将讨论「未决问题」。\n## 总结\n先试点。', true),
      ('$_completeReport\n下节将讨论「未决问题」。\n## 未决问题\n工期尚未确定。', false),
      ('$_completeReport\n接下来给出结论：建议小范围试用。', false),
      ('$_completeReport\n第二节课先讨论问题。', false),
      ('下文将给出时间表。\n$_completeReport', true),
      ('下文将给出时间表。\n$_completeReport\n周一启动，周五验收。', false),
      ('$_completeReport\n~~~markdown\n## 空标题\n~~~', false),
      ('$_completeReport\n- 下周复核\n- 逐项跟进', false),
    ]) {
      final run = AgentRun('promise')..start();
      addTearDown(run.finish);
      final client = _Client([
        _reportResponse(draft),
        _reportResponse('周一启动。'),
      ]);
      await _reportRun(client, run);
      expect(client.requests, hasLength(missing ? 2 : 1), reason: draft);
    }
  });

  test('M3a 补写再次 length 保留首稿且不再请求', () async {
    final run = AgentRun('once')..start();
    addTearDown(run.finish);
    final client = _Client([
      measured('首稿', 5000, 300, reason: 'length'),
      measured('仍被截', 6000, 500, reason: 'length'),
    ]);
    expect((await _reportRun(client, run)).text, '首稿');
    expect(client.requests, hasLength(2));
    expect(run.metrics['reportSupplements'], 1);
    expect(run.metrics['reportedTokens'], 11800);
    expect(run.state.activities, contains('报告未补充，保留首稿'));
  });

  test('M3a length 仍受整轮硬上限限制，非报告截断也能续写', () async {
    final run = AgentRun(
      'cap',
      budget: AgentBudget(policy: const TaskLimits(output: 300)),
    )..start();
    addTearDown(run.finish);
    final client = _Client([measured('截断', 6000, 300, reason: 'length')]);
    expect((await _reportRun(client, run)).text, '截断');
    expect(client.requests, hasLength(1));
    expect(run.budget.reportSupplemented, isFalse);
    final other = AgentRun('short')..start();
    addTearDown(other.finish);
    final short = _Client([
      measured('截断', 6000, 300, reason: 'length'),
      _reportResponse('后续'),
    ]);
    expect((await _reportRun(short, other, question: '你好')).text, '截断后续');
    expect(short.requests, hasLength(2));
    expect(short.requests.first.body, isNot(contains('max_tokens')));
    expect(short.requests.last.body['max_tokens'], greaterThan(8192));
  });

  test('合流 单独结束符即使与首稿开头相同也闭合，回显不重叠换行', () async {
    const draft = '```guga\n<metric label="均分" value={85}/>';
    for (final (first, extra) in [
      (draft, '```'),
      (draft, '$draft```'),
      ('$draft\n', '$draft\n```'),
    ]) {
      final run = AgentRun('echo')..start();
      addTearDown(run.finish);
      final client = _Client([_reportResponse(first), _reportResponse(extra)]);
      expect((await _reportRun(client, run)).text, '$draft\n```');
      expect(client.requests, hasLength(2));
    }
  });

  for (final close in [true, false]) {
    testWidgets('合流 补写跨首稿图块到期，${close ? "闭合后保留" : "仍缺结束符退回首稿"}', (t) async {
      const draft = '保留首稿。\n```guga\n<metric label="均分" value={';
      final extra = close ? '85}/>\n```\n正文。' : '85}/>\n不能保留的续文。';
      final run = AgentRun('split-report')..start();
      addTearDown(run.finish);
      final pending = _Response(200);
      final flow = _ChatFlow(t, [_reportResponse(draft), pending]);
      addTearDown(flow.store.dispose);
      final stream = <String>[];
      final result = _reportRun(
        flow.client,
        run,
        update: (v) => stream.add(v.text),
      );
      await flow.until(() => flow.client.requests.length == 2);
      pending.delta(extra);
      await flow.until(() => stream.last.endsWith(extra));
      run.budget.expire();
      await flow.until(() => !pending.events.hasListener);
      final answer = await result;
      expect(answer.text, close ? draft + extra : draft);
      expect(run.budget.canDeliver, isTrue);
      expect(run.budget.active, isFalse);
      expect(flow.client.requests, hasLength(2));
      pending.delta('迟到字节');
      unawaited(pending.finish());
    });
  }

  for (final cancel in [true, false]) {
    testWidgets('M3a 补写期间${cancel ? "取消" : "截止"}立即停止并丢弃迟到内容', (t) async {
      final run = AgentRun(
        'stop',
        budget: AgentBudget(deadline: const Duration(seconds: 5)),
      )..start();
      addTearDown(run.finish);
      final pending = _Response(200);
      final flow = _ChatFlow(t, [
        _reportResponse('$_completeReport\n结论：'),
        pending,
      ]);
      addTearDown(flow.store.dispose);
      final client = flow.client;
      final stream = <String>[];
      Object? stopped;
      final done = _reportRun(client, run, update: (v) => stream.add(v.text))
          .then<void>(
            (v) {
              stopped = v;
            },
            onError: (Object e) {
              stopped = e;
            },
          );
      await flow.until(() => client.requests.length == 2 || stopped != null);
      expect(client.requests, hasLength(2));
      pending.delta('已读。');
      await flow.until(() => stream.last.endsWith('已读。'));
      expect(stream.last, endsWith('已读。'));
      if (cancel) run.budget.cancel();
      if (cancel) {
        await t.pump();
      } else {
        // 持续收到心跳，确保这里走整轮截止，而非空闲断线。
        for (var i = 0; i < 4; i++) {
          await t.pump(const Duration(seconds: 1));
          pending.chunk(': keep-alive\n\n');
          await t.pump();
          expect(stopped, isNull);
        }
        await t.pump(const Duration(seconds: 1));
      }
      if (cancel) {
        expect(
          stopped,
          isA<AiEndpointException>().having(
            (e) => e.message,
            '原因',
            contains('已停止'),
          ),
        );
      } else {
        expect(pending.events.hasListener, isFalse);
        await flow.until(() => stopped != null);
        expect(stopped, isA<Completion>());
        expect((stopped as Completion).interrupted, isTrue);
        expect((stopped as Completion).text, '$_completeReport\n结论：\n\n已读。');
        expect((stopped as Completion).text, stream.last);
      }
      pending.delta('迟到。');
      unawaited(pending.finish());
      await t.pump();
      await done;
      expect(stream.last, endsWith('已读。'));
      expect(client.requests, hasLength(2));
      expect(run.metrics['reportSupplements'], 1);
    });
  }

  test('R4 补充与首次生成共用输出和费用余额，界面上下文采用最后请求用量', () async {
    final run = AgentRun(
      'meters',
      budget: AgentBudget(
        policy: const TaskLimits(
          output: 9000,
          inputPrice: 1,
          outputPrice: 2,
          cost: 0.1,
        ),
      ),
    )..start();
    addTearDown(run.finish);
    final client = _Client([
      measured('首稿', 5000, 1200),
      measured('补充', 6500, 800),
    ]);
    final answer = await _reportRun(client, run, question: _withChecklist);
    expect(client.requests.map((r) => r.body['max_tokens']), [8192, 7800]);
    expect(run.metrics['reportedTokens'], 13500);
    expect(run.metrics['estimatedMicros'], 15500);
    expect(answer.usage, 7300);
    expect(answer.text, '首稿\n\n补充');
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
      expect(run.metrics['reportSupplements'], isNull);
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
      expect(run.budget.reportSupplemented, isFalse);
      for (final request in client.requests) {
        expect(request.body, client.requests.first.body);
      }
    }
  });

  // 空正文也会阻止恢复。保留有正文的用例，单独验证原生调用不能随首稿恢复。
  for (final text in ['', _completeReport]) {
    final draft = text.isEmpty ? '仅有工具增量' : '已有完整正文';
    for (final limited in [true, false]) {
      final end = limited ? '被 length 截断' : '中途断流';
      test('M3a R2 报告首稿$draft，原生工具参数$end时不执行、不补写、不交付', () async {
        final server = await ModelLoopback.start()
          ..responses = _responses;
        final client = HttpOverrides.runWithHttpOverrides(
          HttpClient.new,
          LoopbackHttp(),
        );
        addTearDown(() => client.close(force: true));
        final run = AgentRun('partial-call')..start();
        if (_responses) run.modelFor(server.endpoint).confirmResponses();
        addTearDown(run.finish);

        void interrupt(HttpResponse response) {
          void chunk(String data) {
            final bytes = utf8.encode(data);
            response.add(_responses ? responseChunk(bytes) : bytes);
          }

          response.headers.set('Retry-After', '0');
          void delta(Data value) {
            final event = {
              'choices': [
                {'delta': value},
              ],
            };
            chunk('data: ${jsonEncode(event)}\n\n');
          }

          if (text.isNotEmpty) delta({'content': text});
          delta({
            'tool_calls': [
              {
                'index': 0,
                'id': 'partial',
                'type': 'function',
                'function': {'name': 'calculate', 'arguments': '{"expr":'},
              },
            ],
          });
          delta({
            'tool_calls': [
              {
                'index': 0,
                'function': {'arguments': '{"op":"add","args":[5,'},
              },
            ],
          });
          if (limited) {
            chunk('data: {"choices":[{"finish_reason":"length"}]}\n\n');
          }
          // 断流时直接关闭响应，不发送结束标记。
        }

        // 仅在还没收到正文就断流时，传输层可原样重试两次。
        final requests = !limited && text.isEmpty ? 3 : 1;
        server.replies.addAll(List.filled(requests, interrupt));
        server.reply('不应进入下一轮');
        final tools = <String>[];
        late Completion partial;
        await expectLater(
          runAgent(
            client,
            server.endpoint,
            LocalTerm.create('学期'),
            [
              {'role': 'user', 'content': _reportQuestion},
            ],
            budget: 32000,
            run: run,
            update: (value) => partial = value,
            onTool: tools.add,
            onToolRound: (_) => fail('残缺的原生调用进入了工具循环'),
          ),
          throwsA(
            limited
                ? isA<AiEndpointException>().having(
                    (e) => e.message,
                    '原错误',
                    '输出达到限制，请缩短请求',
                  )
                : isA<IncompleteCompletion>(),
          ),
        );
        expect(partial.text, text);
        expect(partial.finishReason, limited ? 'length' : null);
        expect(
          partial.calls.values.single['function']['arguments'],
          '{"expr":{"op":"add","args":[5,',
        );
        expect(tools, isEmpty);
        expect(run.budget.hasToolAttempts, isFalse);
        expect(run.budget.reportSupplemented, isFalse);
        expect(server.bytes, hasLength(requests));
        expect(
          turnInstructions(server.bodies.first['messages']),
          contains(ReportWriting.prompt),
        );
        for (final retry in server.bytes.skip(1)) {
          expect(retry, server.bytes.first);
        }
      });
    }
  }

  test('R4 补充接口拒绝参数时保留首稿，不重试', () async {
    final run = AgentRun('rejection')..start();
    addTearDown(run.finish);
    final client = _Client([_reportResponse('首稿'), _rejected('max_tokens')]);
    final result = await _reportRun(client, run, question: _withChecklist);
    expect(result.text, '首稿');
    expect(client.requests, hasLength(2));
    expect(run.metrics['modelRequests'], 2);
    expect(run.metrics['compatibilityRetries'], isNull);
    expect(run.state.activities, contains('报告未补充，保留首稿'));
  });
  test('R4b 学习计划 guga-card 与一张图同在时不再补写', () async {
    const draft = '''## 一、时间安排
```guga
<metric label="每周复习" value={10} unit="小时"/>
```

$_studyReportTail''';
    final run = AgentRun('cards')..start();
    addTearDown(run.finish);
    final client = _Client([_reportResponse(draft), _reportResponse('多余的补写')]);
    final result = await _reportRun(client, run, question: '帮我做一份期末三周学习规划');
    expect(
      turnInstructions(client.requests.first.body['messages']),
      contains(ReportWriting.prompt),
    );
    expect(client.requests, hasLength(1), reason: '计划已收尾，不应再发起补写');
    expect(result.text, draft);
    expect(run.metrics['reportSupplements'], isNull);
  });

  test('R4b 课表卡兼容旧拼写，仅未闭合的围栏需要接续', () {
    const base = '## 一、课时\n$_reportFigure\n## 二、课程\n## 三、任务\n## 四、安排\n';
    const data = '{"type":"schedule","data":{"date":"2027-01-05"}}';
    const card = '~~~guga-card\n$data\n~~~';
    for (final language in ['guga-card', 'guga_card']) {
      expect(ReportWriting.supplement('$base~~~$language\n$data\n~~~'), isNull);
      expect(
        ReportWriting.supplement(
          '$base~~~$language\n$data\n~~~',
          question: '请附时间表',
        ),
        isNull,
      );
    }
    expect(ReportWriting.supplement('$base~~~guga-card\n$data'), isNotNull);
    for (final ignored in [
      '~~~guga-card\n \t\n~~~',
      '~~~~markdown\n$card\n~~~~',
      '~~~json\n$data\n~~~',
      '| 科目 | 练习 |\n|---|---|\n| 英语 | 精读 |',
    ]) {
      expect(
        ReportWriting.supplement('$base$ignored'),
        isNull,
        reason: ignored,
      );
      expect(
        ReportWriting.supplement('$base$ignored', question: '请附时间表'),
        isNotNull,
        reason: ignored,
      );
    }
  });

  test('R4b 尾部只有标题才缺正文，列表、围栏和收尾措辞不触发', () {
    for (final draft in [
      '## 一、诊断\n## 二、总结\n1. 先做题\n2. 再检查',
      '## 一、总览\n## 今天先做什么？\n整理错题。',
      '## 一、总览\n## 本周先做一件事\n$_reportFigure',
      '## 一、总结\n## 二、时间分配\n下一步要看负荷。',
      '## 一、总览\n~~~markdown\n## 二、下一步\n~~~',
      '## 一、总览\n## 二、安排\n1. 总结错因',
    ]) {
      expect(ReportWriting.supplement(draft), isNull, reason: draft);
    }
    for (final draft in [
      '一、总览\n二、下一步',
      '## 1. 总览\n## 2. **行动起点**',
      '## 一、总结\n## 科目对比',
      '## 一、总览\n## 总结',
    ]) {
      expect(ReportWriting.supplement(draft), isNotNull, reason: draft);
    }
  });

  test('R4b 节数、图数、代码示例和节内列表不决定补写', () async {
    const charts = '$_reportFigure\n\n$_reportFigure\n\n$_reportFigure';
    const headings = '## 一、总览\n## 2. 诊断\n## （三）目标\n## 第四节 行动';
    const code =
        '\x60\x60\x60\x60markdown\n## 一、示例\n## 二、示例\n## 三、示例\n$_reportFigure\n\x60\x60\x60\x60';
    for (final (draft, expected) in [
      ('$headings\n$charts', 1),
      ('## 1 总览\n## 2 诊断\n## 3 目标\n## 4 行动\n$charts', 1),
      ('一、总览\n二、诊断\n三、目标\n四、行动\n$charts', 1),
      ('## 一、总览\n## 二、变化\n## 三、行动\n$charts', 1),
      ('$headings\n$_reportFigure\n\n$_reportFigure', 1),
      ('$headings\n$_reportFigure\n\n$_reportFigure\n$code', 1),
      ('$headings\n$_reportFigure\n$code', 1),
      ('$headings\n$_reportFigure', 1),
      (headings, 2),
      ('$headings\n## 五、总结\n$_reportFigure', 1),
      ('## 一、总览\n$code\n$charts', 1),
      ('## 一、总览\n1. 周一\n2. 周二\n3. 周三\n$charts', 1),
      ('只给了结论。', 1),
    ]) {
      final run = AgentRun('report')..start();
      addTearDown(run.finish);
      final client = _Client([
        _reportResponse(draft),
        _reportResponse('仍只写了一句。'),
      ]);
      final result = await _reportRun(client, run);
      expect(client.requests, hasLength(expected), reason: draft);
      expect(result.text, expected == 1 ? draft : '$draft\n\n仍只写了一句。');
    }
  });

  test('R4 判定按写作请求识别，不把简单事实或拒绝展开变成长报告', () {
    const yes = [
      _reportQuestion,
      '请做一份期末成绩复盘',
      '梳理一下人工智能发展的几个关键阶段，每个阶段的代表成果和局限，用可视化方式呈现。',
      '对比 HTTP/1.1、HTTP/2 和 HTTP/3，做一份可视化总结：关键差异、演进过程和各自适用场景。',
      '分析一下我的学习情况并提出建议',
      '分析下我这学期的各科成绩',
      '帮我做个总结',
      '把这次实习经历做一个总结',
      '做一份下学期学习规划',
      '请评估我的备考计划',
      '评估一下两个方案的优缺点',
      '比较两种方案的优缺点',
      '我喜欢数据，帮我梳理人工智能的发展阶段。',
      '人工智能的发展历程',
      '各发展阶段有什么特点',
      '做一份研究报告',
      'Write a comparison of two methods.',
    ];
    const no = [
      '我喜欢用表格对比',
      '请记住我习惯做个总结。',
      '皮亚杰的认知发展阶段有哪些？',
      '人工智能的发展阶段有几个',
      '早上好',
      '你好，感谢你的报告',
      '谢谢，复盘很有用',
      '明天见',
      '一句话对比两个版本',
      '简要评估这个项目',
      '不要图，分析一下我的成绩',
      '只用文字做个总结',
      '纯文字总结报告',
      '复盘一下，不用长篇大论',
      '别写太长，给我学习规划',
      '请复盘，不要长答',
      '报告控制在100字内',
      '简单对比一下甲乙两组',
      'No charts, write a report.',
      '对比一下 a 和 b 哪个大',
      '对比 9.9 和 9.11 谁更大？',
      '比较 12 和 14 的大小',
      '请对比 3 和 5',
      '评估是什么意思？',
      '什么是风险评估',
      '学习规划怎么拼音',
      '请问实验报告什么时候交？',
      '我的报告在哪里',
      '报告有多少页',
      '报告天气',
      '今天星期几',
      '分析一下我的名字有几个字',
      '评估一下这题对不对',
      '不要做报告，告诉我结果',
      '不画图，给我复盘',
      '只需要文字对比这三门课程',
      '我不想看图，给出评估',
      '做个总结，不要展开太多',
      '报告别写那么多',
      '分析一下我的总分是多少？',
      '针对比赛查报名时间',
      '请核对比赛通知',
      '请不要长篇回答，梳理这件事',
      '我比较喜欢第二种方案',
      'Write a report without images',
      '成绩单报告是哪天出的',
      '对比度是什么意思',
      'What is a report?',
      '请翻译这份报告',
      '给我写一个生成报告的程序',
    ];
    final missed = [
      for (final q in yes)
        if (!ReportWriting.requested(q)) q,
    ];
    final extra = [
      for (final q in no)
        if (ReportWriting.requested(q)) q,
    ];
    expect([missed, extra], [isEmpty, isEmpty], reason: '漏判 $missed，误判 $extra');
  });
  test('R4 报告写法单独计长', () {
    expect(ReportWriting.prompt, isNot(contains('5–7')));
    expect(ReportWriting.prompt, isNot(contains('连续编号')));
    final quota = RegExp(
      r'[\d一二三四五六七八九十百千]+\s*(?:个)?(?:编号)?(?:小节|章节|节|张图|幅图|字|句)|'
      r'每节(?:默认|至少)?(?:配图|一张|一幅)',
    );
    expect(ReportWriting.prompt, isNot(matches(quota)));
    debugPrint('报告写法 ${ReportWriting.prompt.runes.length} 字符');
    expect(ReportWriting.prompt.runes.length, lessThanOrEqualTo(600));
    for (final step in [
      '核心判断',
      '先给结论',
      '依据',
      '一致的标准逐项判断',
      '覆盖全部对象',
      '区分事实和推断',
      '频次',
      '假设',
      '总结',
      '数据',
      '图后解读',
      '不用图重复正文',
    ]) {
      expect(ReportWriting.prompt, contains(step));
    }
  });
  test('M3a R1 明确要求可视化时逐个呈现有支撑的主要结论，纯文字不画图', () {
    const prompt = ReportWriting.prompt;
    expect(prompt, contains('优先于通用的按节配图规则'));
    expect(prompt, matches(RegExp(r'明确要求可视化、图解或图表时[^。]*交付要求')));
    expect(prompt, matches(RegExp(r'数据、结构、时间线、对比或流程[^。]*主要结论[^。]*都[^。]*用图呈现')));
    expect(prompt, contains('独立的 guga 围栏'));
    expect(prompt, contains('只要文字或明确不要图时不画图'));
    expect(prompt, contains('未指定形式时按内容需要配图'));
    expect(prompt, isNot(contains('全文可以不配图')));
    expect(prompt, isNot(contains('图比文字更清楚时才用')));
  });
  test('M3a R1 大范围任务首稿完整覆盖组成部分，简单问题不拉长', () {
    const prompt = ReportWriting.prompt;
    expect(prompt, matches(RegExp(r'范围大的任务[^。]*首稿[^。]*完整覆盖[^。]*组成部分')));
    for (final point in [
      '不能只写摘要或列标题',
      '总体表现',
      '分项',
      '成因',
      '对策',
      '按阶段',
      '关键节点',
      '转折原因',
      '影响',
      '阶段目标',
      '具体安排',
      '检查方式',
      '调整',
      '简单问题直接回答',
    ]) {
      expect(prompt, contains(point));
    }
    expect(prompt, isNot(contains('讲清即止')));
  });
  test('R4 报告写法仅注入本次 L3，普通请求保持相同前缀', () async {
    for (final q in ['不要用工具，$_reportQuestion', '你好', '一句话复盘成绩', '只用文字写评估报告']) {
      final client = _Client([_reportResponse(_completeReport)]);
      final run = AgentRun('report')..start();
      addTearDown(run.finish);
      await _reportRun(client, run, question: q);
      final messages = client.requests.single.body['messages'] as List;
      final system = messages.first['content'] as String;
      expect(system, startsWith('$gugaHandbook\n$gugaAnswerStrategy\n'));
      expect(messages.last['content'], q);
      expect(system, isNot(contains(ReportWriting.prompt)));
      final layer = turnInstructions(messages);
      if (q.contains(_reportQuestion)) {
        expect(layer, contains('报告写法'), reason: '正式请求的 L3 应附带报告写法');
        expect(layer, contains(ReportWriting.prompt));
        expect(client.requests.single.body, isNot(contains('max_tokens')));
        expect(run.metrics['outputAllocation'], 8192);
      } else {
        expect(layer, isNot(contains('报告写法')), reason: q);
      }
    }
  });
}

void _reportChatTests() {
  testWidgets('R4b 五节一张计划卡已收尾，仅补用户点名的缺项并保持工具位置', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final chat = _Chat();
    final flow = _ChatFlow(t, [
      _Response(200),
      _Response(200),
      _Response(200),
    ], chat: chat);
    await flow.start(model: 'gpt-6.2-sol');
    await flow.send('帮我做一份期末三周学习规划，每天能复习两小时。请附核验清单。');
    const intro = '## 一、时间安排\n先算每周能用的复习时间。';
    const draft = '每天两小时，每周共 14 小时。\n\n$_studyReportTail';
    const before = '$intro\n\n$draft';
    flow.client.responses.first.delta(intro);
    await flow.query(0, 'calculate', {
      'expr': {
        'op': 'mul',
        'args': [2, 7],
      },
    });
    await flow.reply(1, draft);
    expect(flow.client.requests, hasLength(3));
    final request = flow.client.requests.last.body['messages'] as List;
    final prompt = request.last['content'] as String;
    expect(prompt, contains('核验清单'));
    expect(prompt, contains('不重复'));
    for (final old in ['编号小节', '个图解', '已收尾', '新分析小节', '新的简短收尾']) {
      expect(prompt, isNot(contains(old)));
    }
    void checkStream(String body) {
      final answer = t
          .widgetList<Answer>(find.byType(Answer))
          .singleWhere((a) => a.streaming);
      expect(answer.text, body);
      expect(answer.toolSteps.single['at'], intro.length);
    }

    checkStream(before);
    const analysis = '## 六、核验清单\n标完这两道题的错因，明天先闭卷重做。';
    const ending = '\n\n两题都能独立做对再换题，否则回看出错的那一步。';
    final response = flow.client.responses.last..delta(analysis);
    await flow.flush();
    checkStream('$before\n\n$analysis');
    response.delta(ending);
    await flow.flush();
    checkStream('$before\n\n$analysis$ending');
    unawaited(response.finish());
    await flow.flush(8);
    await t.pumpAndSettle();
    final saved = chat.saved!.messages.last;
    expect(saved['content'], '$before\n\n$analysis$ending');
    expect(saved['toolSteps'].single['at'], intro.length);
    expect(saved['runMetrics']['reportSupplements'], 1);
    expect(flow.client.requests, hasLength(3));
    expect(t.takeException(), isNull);
  });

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
        await flow.reply(0, first);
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
        during ? '$first\n\n$more' : first,
      );
      expect(flow.client.requests, hasLength(during ? 2 : 1));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('R4 续写图解和首稿共同交付，修复只发错误图块', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final chat = _Chat();
    final flow = _ChatFlow(t, [
      _Response(200),
      _Response(200),
      _Response(200),
    ], chat: chat);
    await flow.start();
    await flow.send(_withChecklist);
    const first = '## 一、均分\n$_reportFigure';
    const head = '## 二、每周练习';
    const state = '{@state n=3}{@const rate=7}';
    const fence = '\x60\x60\x60';
    const bad = '${fence}guga\n$state\n$fence';
    const fixed =
        '${fence}guga\n$state<slider label="次数" min={1} max={8} bind:value={n}/><text>总计 {n*rate}</text>\n$fence';
    await flow.reply(0, first);
    expect(flow.client.requests, hasLength(2));
    await flow.reply(1, '$head\n$bad');
    await flow.until(
      () =>
          flow.client.requests.length == 3 ||
          chat.saved?.messages.lastOrNull?['role'] == 'assistant',
    );
    expect(
      flow.client.requests,
      hasLength(3),
      reason: chat.saved?.messages.lastOrNull?.toString(),
    );
    final prompt = flow.client.requests.last.body['messages'].single['content'];
    expect(prompt, contains(state));
    expect(prompt, isNot(contains('85.25')));
    await flow.reply(2, fixed);
    await flow.waitForFigure();
    final saved = chat.saved!.messages.last;
    expect(saved['content'], '$first\n\n$head\n$fixed');
    expect(saved['runMetrics']['repairSucceeded'], 1);
    expect(saved['runMetrics']['modelRequests'], 3);
    expect(saved['runMetrics']['reportSupplements'], 1);
    expect(t.takeException(), isNull);
  });

  testWidgets('R4 正式入口续写只能追加，流式、交付、位置和预算共用一轮', (t) async {
    final chat = _Chat();
    final flow = _ChatFlow(t, [
      _Response(200),
      _Response(200),
      _Response(200),
    ], chat: chat);
    await flow.start(model: 'gpt-6.2-sol');
    await flow.send(_withChecklist);
    const preface = '先核对四科的总分。';
    const first = '## 一、核心变化\n四科均分达到 85.25。';
    const more = '## 二、逐项诊断\n大学物理需要优先练习。';
    flow.client.responses.first.delta(preface);
    await flow.query(0, 'calculate', {
      'expr': {
        'op': 'add',
        'args': [88, 85],
      },
    });
    await flow.reply(1, first);
    expect(flow.client.requests, hasLength(3), reason: '用户明确要求的核验清单尚未交付');
    final request = flow.client.requests.last.body;
    final messages = request['messages'] as List;
    if (stateProtocol(messages)) {
      expect(request['tool_choice'], 'none');
      expect(request['tools'], isNotEmpty);
      expect(request['tools'], flow.client.requests.first.body['tools']);
    } else {
      expect(request, isNot(contains('tools')));
    }
    expect(messages[messages.length - 2], {
      'role': 'assistant',
      'content': first,
    });
    expect(messages.last['role'], 'user');
    expect(messages.last['content'], contains('接着'));
    expect(messages.last['content'], contains('不重复'));
    expect(turnInstructions(messages), contains(ReportWriting.prompt));
    final response = flow.client.responses.last;
    response.delta(more);
    await flow.flush();
    final progress = t
        .widgetList<Answer>(find.byType(Answer))
        .singleWhere((a) => a.streaming);
    expect(
      progress.text,
      '$preface\n\n$first\n\n$more',
      reason: '流式补充必须追加在首轮正文后',
    );
    expect(progress.toolSteps.single['at'], preface.length);
    unawaited(response.finish());
    await flow.flush(8);
    await t.pumpAndSettle();
    expect(flow.client.requests, hasLength(3));
    final saved = chat.saved!.messages;
    expect(saved, hasLength(2));
    expect(saved.last['content'], '$preface\n\n$first\n\n$more');
    expect(saved.last['toolSteps'].single['at'], preface.length);
    expect(saved.last['runMetrics']['modelRequests'], 3);
    expect(saved.last['runMetrics']['reportSupplements'], 1);
    expect(jsonEncode(saved), isNot(contains(messages.last['content'])));
    expect(t.takeException(), isNull);
  });
}

/// 画廊也走正式聊天和交付路径，截图仅取实际保存的那条助手消息。
Future<String> simulateGradeReport(
  WidgetTester t,
  String first,
  String more,
) async {
  t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final chat = _Chat();
  final flow = _ChatFlow(t, [_Response(200), _Response(200)], chat: chat);
  await flow.start(model: 'gpt-6.2-sol');
  await flow.send(_reportQuestion);
  final response = flow.client.responses.first..delta(first);
  response.chunk('data: {"choices":[{"finish_reason":"length"}]}\n\n');
  unawaited(response.finish());
  await flow.flush(6);
  expect(flow.client.requests, hasLength(2));
  await flow.reply(1, more);
  await flow.waitForFigure();
  final saved = chat.saved!.messages.last;
  expect(saved['runMetrics']['reportSupplements'], 1);
  expect(saved['runMetrics']['repairRequests'], 0);
  expect(saved['content'], '$first\n\n$more');
  expect(t.takeException(), isNull);
  return saved['content'] as String;
}
