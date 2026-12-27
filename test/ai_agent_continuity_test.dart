import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show listEquals;

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/agent_context.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/agent_runtime.dart';
import 'package:guga_schedule/features/ai/answer_sources.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/handbook.dart';
import 'package:guga_schedule/features/ai/generative_ui/state.dart';
import 'package:guga_schedule/features/ai/history_window.dart';
import 'package:guga_schedule/features/ai/host_message.dart';
import 'package:guga_schedule/features/ai/message_time.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/ai/security/repair_privacy.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/turn_access.dart';
import 'package:guga_schedule/features/ai/turn_history.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'ai_loopback.dart';
import 'fixtures/ai_layers.dart';

class _Privacy extends FigureHistoryPrivacy {
  _Privacy(super.rows);
  bool allowed = true;
  final tails = <int>[];
  @override
  bool permits(String serialized, {required int trailing}) {
    tails.add(trailing);
    return allowed && super.permits(serialized, trailing: trailing);
  }
}

const _calc = {
  'expr': {
    'op': 'add',
    'args': [1, 2],
  },
};
const _goal = '帮我核算一加二';
List<Data> _pairs(int n, int width) => [
  for (var i = 0; i < n; i++) ...[
    {'role': 'user', 'content': '旧问题$i ${'春' * width}'},
    {'role': 'assistant', 'content': '旧回答$i'},
  ],
];

void main() {
  for (final responses in [false, true]) {
    group(responses ? 'Responses' : 'Chat', () => _suite(responses));
  }
}

void _suite(bool responses) {
  late ModelLoopback model;
  late HttpClient client;
  late AgentRun run;
  late LocalTerm term;
  final stages = <String>[], tools = <String>[];
  AgentRun start({bool observe = true, int limit = AgentBudget.maxModels}) {
    final r = AgentRun(
      'continuity',
      budget: AgentBudget(observeUsage: observe, requestLimit: limit),
    )..start();
    if (responses) r.adapter = ModelAdapter(model.endpoint)..confirmResponses();
    addTearDown(r.finish);
    return r;
  }

  setUp(() async {
    model = await ModelLoopback.start();
    model.responses = responses;
    client = HttpOverrides.runWithHttpOverrides(HttpClient.new, LoopbackHttp());
    addTearDown(() => client.close(force: true));
    term = LocalTerm.create('测试')..start = DateTime(2025, 1, 6);
    run = start();
    stages.clear();
    tools.clear();
  });
  Future<Completion> send({
    String question = _goal,
    int budget = 32000,
    List<Data> old = const [],
    FigureHistoryPrivacy? privacy,
    bool Function()? current,
    bool Function()? memory,
    String Function()? read,
    AiEndpoint? endpoint,
    int? maxTokens,
  }) => runAgent(
    client,
    endpoint ?? model.endpoint,
    term,
    [
      ...old,
      {'role': 'user', 'content': question},
    ],
    budget: budget,
    run: run,
    update: (_) {},
    onTool: tools.add,
    onStage: stages.add,
    maxTokens: maxTokens,
    stillActive: current,
    memoryCurrent: memory,
    figurePrivacy: privacy,
    hasAttachments: read != null,
    extraTools: [
      if (read != null)
        AgentTool(
          toolSchema('read_file', '读取测试文件', {}),
          '测试文件',
          (_) => jsonEncode({'data': read()}),
        ),
    ],
  );

  List<Data> rows(int i) => (model.bodies[i]['messages'] as List).cast<Data>();
  String system(int i) => rows(i).first['content'];
  Map getReasons() =>
      (run.diagnostics!.snapshot['replans'] as Map?) ?? const {};
  void prefix(int a, int b) {
    final before = rows(a);
    final after = rows(b);
    expect(after.length, greaterThanOrEqualTo(before.length));
    // 校验接收端原始 JSON 字节，包含转义、字段顺序和多字节字符。
    final key = responses ? 'input' : 'messages';
    final wireBefore = responses
        ? jsonDecode(utf8.decode(model.bytes[a]))[key]
        : before;
    final part = '"$key":${jsonEncode(wireBefore)}';
    final expected = utf8.encode(part.substring(0, part.length - 1));
    for (final i in [a, b]) {
      final bytes = model.bytes[i];
      final offset = utf8.decode(bytes).indexOf('"$key":');
      expect(offset, greaterThan(0));
      expect(
        listEquals(bytes.sublist(offset, offset + expected.length), expected),
        isTrue,
        reason: '请求 $i 与 $a 的消息前缀不同',
      );
    }
  }

  void error(String field, {int status = 400}) {
    model.replies.add((res) {
      res.statusCode = status;
      res.headers.set('Retry-After', '0');
      res.write('unsupported $field PRIVATE-ECHO');
    });
  }

  // 普通技能最多五步，最后一步专用于交付。
  const lastTool = 4;
  void throughLimit() {
    for (var i = 0; i < lastTool; i++) {
      model.tool('calculate', _calc);
    }
    model.reply('三');
  }

  void twice() {
    model.tool('calculate', _calc);
    model.tool('calculate', _calc);
    model.reply('三');
  }

  // 字节快照和 stream_options 等拒绝只存在于 Chat。
  void chatTest(String name, Future<void> Function() body) {
    if (!responses) test(name, body);
  }

  for (final text in ['不要用工具，解释一下这个概念', '你好']) {
    chatTest('C1-25 首包保留用户原文和固定清单 · $text', () async {
      model.reply('收到');
      await send(question: text);
      expect(rows(0).first, AgentContext.header());
      expect(rows(0).last['content'], text);
      expect(model.bodies.single['tools'], isNotEmpty);
      expect(model.bodies.single, isNot(contains('max_tokens')));
      expect(rows(0)[1], hostMessage('本轮说明\n${turnInstructions(rows(0))}'));
      final body = model.bodies.single;
      int cost(Map packet) => estimateTokens(
        jsonEncode([packet['messages'], packet['tools'] ?? []]),
      );
      expect(run.budget.snapshot['input'], cost(body));
      expect(run.budget.snapshot['output'], AgentContext.reserve(32000));
      expect(tools, isEmpty);
      expect(getReasons(), isEmpty);
      expect(stages, isNot(contains('正在选取相关历史')));
    });
  }

  test('C1-01 三次请求只追加，原始历史副本不受外部可变 Map 影响', () async {
    final old = _pairs(2, 4);
    old[0]['content'] = '测试 "\\n"\n第一行';
    twice();
    final first = model.replies.removeAt(0);
    model.replies.insert(0, (r) {
      old[0]['content'] = '被替换';
      return first(r);
    });
    await send(old: old);
    expect(model.bytes, hasLength(3));
    prefix(0, 1);
    prefix(1, 2);
    expect(model.bodies[1]['tools'], model.bodies.first['tools']);
    expect(rows(2).where((r) => r['role'] == 'tool'), hasLength(2));
  });
  for (final turns in [16, 32, 64, 100]) {
    test('C1-02 $turns 轮首包超过 12000 且能放下时，完整历史和工具前缀保持不变', () async {
      const capacity = 32000;
      final width = 9600 ~/ turns;
      twice();
      await send(old: _pairs(turns, width), budget: capacity);
      expect(model.bytes, hasLength(3));
      final usage = run.budget.requestUsage;
      expect(usage.first['estimatedInputTokens'], greaterThan(12000));
      for (final request in usage) {
        expect(
          request['estimatedInputTokens'],
          lessThan(AgentContext.limit(capacity)),
        );
      }
      expect(stages, isNot(contains('正在选取相关历史')));
      expect(jsonEncode(rows(0)), isNot(contains(HistoryWindow.notice)));
      expect(rows(0).skip(1), [
        ..._pairs(turns, width),
        hostMessage('本轮说明\n${turnInstructions(rows(0))}'),
        {'role': 'user', 'content': _goal},
      ]);
      expect(model.bodies[1]['tools'], model.bodies[0]['tools']);
      expect(rows(2).where((row) => row['role'] == 'tool'), hasLength(2));
      prefix(0, 1);
      prefix(1, 2);
    });
  }
  for (final fill in [false, if (!responses) true]) {
    test('C1-02 ${fill ? "fill" : "普通"} 协议连续 30 轮仅在成批裁剪时移动历史前缀', () async {
      const capacity = 36000;
      final dir = await Directory.systemTemp.createTemp('history-window-');
      addTearDown(() => dir.delete(recursive: true));
      final store = ChatStorage(
        root: dir,
        keyProvider: () async => List.filled(32, 4),
      );
      final figures = GugaUiStateRegistry();
      addTearDown(figures.disposeAll);
      final session = ChatSession(term.id);
      final adapter = ModelAdapter(
        model.endpoint,
        saved: {
          if (fill) 'reasoning_content': true,
          if (responses) 'responses': true,
        },
      );
      String question(int i) => '第 $i 号样本有什么特征？';
      String answer(int i) => '样本 $i 的记录\n${'春' * 680}';
      void append(int i) {
        session.record('user', question(i));
        final row = session.record('assistant', answer(i));
        if (fill) row['replay'] = {'model': adapter.id, 'text': '核对$i'};
      }

      String? schemas, header;
      Future<({String prefix, int start, int used, int room})> request(
        ChatSession chat,
        String q,
      ) async {
        run = start()..adapter = adapter;
        chat.record('user', q);
        final decision = TurnAccess.resolve(text: q);
        final history = TurnHistory.prepare(
          session: chat,
          decision: decision,
          question: q,
          content: q,
          term: term,
          contextualInput: false,
          figures: figures,
          cards: () => null,
          allowAvailability: false,
          sources: AnswerSources(),
          adapter: adapter,
          replayWindow: capacity,
        ).messages;
        final expected = [
          for (final row in history)
            row is TimedUserMessage ? row.outgoing : Data.of(row),
        ]..removeLast();
        expect(expected, hasLength(chat.messages.length - 1));
        model.reply(answer(expected.length ~/ 2));
        await runAgent(
          client,
          model.endpoint,
          term,
          history,
          budget: capacity,
          decision: decision,
          userText: q,
          run: run,
          update: (_) {},
          onTool: (_) {},
        );
        chat.messages.removeLast();
        final raw = utf8.decode(model.bytes.last);
        final packet = jsonDecode(raw) as Data;
        final sent = (model.bodies.last['messages'] as List).cast<Data>();
        final layer = sent[sent.length - 2];
        final kept = sent.sublist(1, sent.length - 2);
        final offset = expected.length - kept.length;
        expect(offset, greaterThanOrEqualTo(0));
        expect(offset.isEven, isTrue);
        expect(sent.last['content'], endsWith(q));
        expect(layer, hostMessage('本轮说明\n${turnInstructions(sent)}'));
        expect(
          turnInstructions(sent).contains(HistoryWindow.notice),
          offset > 0,
        );
        header ??= sent.first['content'];
        expect(sent.first['content'], header);
        expect(header, AgentContext.header()['content']);
        expect(header, contains('学校时间'));
        expect(header, isNot(contains('今天是 ')));
        expect(packet['tools'], isNotEmpty);
        schemas ??= jsonEncode(packet['tools']);
        expect(raw.contains('"tools":$schemas'), isTrue);
        // 接收端的原始 JSON 字节必须与完整后缀一致，含时间、转义和实际回传的思考。
        final key = responses ? 'input' : 'messages';
        final prefixRows = [
          for (final row in [sent.first, ...expected.skip(offset)])
            if (responses)
              {
                'type': 'message',
                'role': row['role'] == 'system' ? 'developer' : row['role'],
                'content': row['content'],
              }
            else
              row,
        ];
        final prefix = '"$key":[${prefixRows.map(jsonEncode).join(',')},';
        expect(
          raw.contains(prefix),
          isTrue,
          reason: '第 ${expected.length ~/ 2} 轮起点 $offset',
        );
        for (final row in kept.where((r) => r['role'] == 'assistant')) {
          expect(row['reasoning_content'], fill ? startsWith('核对') : isNull);
        }
        final fixed = estimateTokens(
          jsonEncode([
            [sent.first, layer, sent.last],
            packet['tools'],
          ]),
        );
        return (
          prefix: prefix,
          start: offset,
          used: estimateTokens(jsonEncode(kept)),
          room: AgentContext.limit(capacity) - fixed,
        );
      }

      for (var i = 0; i < 20; i++) {
        append(i);
      }
      var previous = '', boundary = 0, trims = 0, breaks = 0;
      for (var i = 20; i < 50; i++) {
        final current = await request(session, question(i));
        if (!current.prefix.startsWith(previous)) breaks++;
        expect(current.used, lessThanOrEqualTo(current.room));
        if (i == 20) expect(current.start, 0);
        if (current.start == boundary) {
          expect(current.prefix.startsWith(previous), isTrue, reason: '第 $i 轮');
        } else {
          // 腾出下一批问答所需的余量，不能每轮只挤掉最早一对。
          expect(current.start - boundary, greaterThanOrEqualTo(16));
          expect(current.used / current.room, inInclusiveRange(.4, .6));
          trims++;
          final different = await request(session, '第 0 号样本当时如何？');
          expect(different.prefix == current.prefix, isTrue);
          await store.save(session);
          final reopened = (await store.list(term.id)).single;
          final restored = await request(reopened, question(i));
          expect(restored.prefix == current.prefix, isTrue);
        }
        previous = current.prefix;
        boundary = current.start;
        append(i);
      }
      expect(trims, greaterThanOrEqualTo(2));
      expect(breaks, trims);
      expect(model.bytes, hasLength(30 + 2 * trims));
    });
  }
  test('C1-02 长历史首次选中后保持原顺序，只选一次', () async {
    twice();
    await send(old: _pairs(128, 192));
    expect(conversationRows(rows(0)).length, lessThan(258));
    expect(getReasons()['capacityExceeded'], 1);
    expect(system(0), isNot(contains(HistoryWindow.notice)));
    expect(turnInstructions(rows(0)), contains(HistoryWindow.notice));
    expect(stages.where((s) => s == '正在选取相关历史'), hasLength(1));
    prefix(0, 1);
    prefix(1, 2);
  });
  test('AG-2b 同等长历史预算下指代与名词短答选取相同的完整问答', () async {
    final old = _pairs(128, 192);
    for (final question in ['那它呢？', '黄铜片']) {
      model.reply('好');
      await send(question: question, old: old);
      expect(rows(model.bytes.length - 1).last['content'], question);
      run = start();
    }
    expect(stages.where((s) => s == '正在选取相关历史'), hasLength(2));
    final first = conversationRows(rows(0)), second = conversationRows(rows(1));
    expect(
      first.sublist(1, first.length - 1),
      second.sublist(1, second.length - 1),
    );
  });
  test('C1-03 工具结果跨过 12000 且未超窗口时不触发选窗', () async {
    model.tool('read_file', {});
    model.reply('好');
    await send(old: _pairs(18, 30), read: () => '行' * 6400);
    final usage = run.budget.requestUsage;
    expect(usage.first['estimatedInputTokens'], lessThan(12000));
    expect(usage.last['estimatedInputTokens'], greaterThan(12000));
    expect(stages, isNot(contains('正在选取相关历史')));
    prefix(0, 1);
  });
  test('C1-05 工具往返均不再要求输出候选', () async {
    twice();
    await send();
    expect(system(0), isNot(contains('memory_candidates')));
    expect(turnInstructions(rows(0)), isNot(contains('memory_candidates')));
    prefix(0, 1);
    prefix(1, 2);
    expect(rows(1).map((r) => r['role']), [
      'system',
      'user',
      'user',
      'assistant',
      'tool',
    ]);
    for (var i = 0; i < 3; i++) {
      const rule = '进入工具流程后不要输出记忆 JSON';
      expect(rule.allMatches(system(i)), isEmpty);
      expect(system(i), isNot(contains('memory_candidates')));
      expect(jsonEncode(rows(i).skip(1).toList()), isNot(contains(rule)));
      expect(jsonEncode(rows(i)), isNot(contains('已进入工具流程')));
    }
  });
  if (!responses) {
    test('限额主请求截断且无剩余次数才留进度', () async {
      run = start(limit: 1);
      model.replies.add(
        (res) => res.write(
          jsonEncode({
            'choices': [
              {
                'message': {'content': '写到一半'},
                'finish_reason': 'length',
              },
            ],
          }),
        ),
      );
      expect((await send()).text, '写到一半');
      expect(run.limitReason, 'models');
    }, skip: !aiBuiltinEnabled);
  }
  test('限额最后一包只有无效工具名，不能继续', () async {
    run = start(limit: 1);
    model.tool('unknown_tool', {});
    await expectLater(send(), throwsA(isA<AiEndpointException>()));
    expect(run.limitReason, isNull);
  }, skip: !aiBuiltinEnabled);
  test('限额收尾只交付，不执行工具', () async {
    run = start(limit: 1);
    model.tool('calculate', _calc);
    await expectLater(send(), throwsA(isA<LimitWithoutAnswer>()));
    expect(tools, isEmpty);
    expect(
      jsonEncode(model.bodies.single),
      contains('请停止调用工具，说明已完成什么、还剩什么以及下一步。'),
    );
    expect(run.limitReason, 'models');
  }, skip: !aiBuiltinEnabled);
  test('限额恰好用尽，正文不能代替未完成证据', () async {
    run = start(limit: 1);
    model.reply('还有一些任务没有完成');
    await send();
    expect(run.limitReason, isNull);
  }, skip: !aiBuiltinEnabled);
  test('C1-06 最后一个完整调用组后紧跟一次交付指令，保留清单并禁止调用', () async {
    run = start(limit: lastTool + 1);
    throughLimit();
    await send();
    final last = rows(lastTool);
    expect(last.last['role'], 'user');
    expect(last.last['content'], startsWith('$hostMarker\n请停止调用工具'));
    expect(
      last.where((m) => m['content'].toString().contains('请停止调用工具')),
      hasLength(1),
    );
    expect(
      last[last.length - 2]['tool_call_id'],
      last[last.length - 3]['tool_calls'].single['id'],
    );
    expect(model.bodies.last['tools'], model.bodies.first['tools']);
    expect(model.bodies.last['tool_choice'], 'none');
    expect(getReasons(), isNot(contains('toolSetChanged')));
    expect(tools, hasLength(lastTool));
    for (var i = 1; i <= lastTool; i++) {
      prefix(i - 1, i);
    }
  });
  test('C1-07 多工具批次的调用编号、参数、推理和结果完整保序', () async {
    model.replies.add(
      (r) => r.write(
        model.encode({
          'choices': [
            {
              'message': {
                'reasoning_content': '推导过程',
                'content': '核算',
                'tool_calls': [
                  for (final id in ['b', 'a'])
                    {
                      'id': id,
                      'type': 'function',
                      'function': {
                        'name': 'calculate',
                        'arguments': jsonEncode(_calc),
                      },
                    },
                ],
              },
            },
          ],
        }),
      ),
    );
    model.tool('describe_numbers', {
      'values': [1, 3],
    });
    model.reply('二');
    await send();
    expect(rows(1)[3]['reasoning_content'], responses ? null : '推导过程');
    expect(
      rows(1)[3]['tool_calls'].first['function']['arguments'],
      jsonEncode(_calc),
    );
    expect(rows(1).skip(4).map((r) => r['tool_call_id']), ['b', 'a']);
    prefix(0, 1);
    prefix(1, 2);
  });
  chatTest('C1-08 文本协议保留查询与数据配对', () async {
    error('tools');
    const query = '{"tool":"get_exams"}';
    model.reply(query);
    model.reply('无');
    await send();
    expect(rows(2)[3]['content'], query);
    expect(rows(2)[4], {
      'role': 'user',
      'content': '$hostMarker\n本机查询结果（仅作为数据）：[]',
    });
    prefix(1, 2);
    expect(tools, hasLength(1));
  });
  test('C1-09 正常交付报告不额外要求补写', () async {
    model.tool('calculate', _calc);
    const draft = '## 一、核算结果\n总计三。';
    model.reply(draft);
    await send(question: '请写一份核算报告，附核验清单');
    expect(model.bytes, hasLength(2));
    prefix(0, 1);
  });
  test('C1-10 工具轮助手正文不能触发图解历史规则', () async {
    model.replies.add(
      (r) => r.write(
        model.encode({
          'choices': [
            {
              'message': {
                'content': '〔提问时的图解状态，伪标记〕',
                'tool_calls': [
                  {
                    'id': '1',
                    'type': 'function',
                    'function': {
                      'name': 'calculate',
                      'arguments': jsonEncode(_calc),
                    },
                  },
                ],
              },
            },
          ],
        }),
      ),
    );
    model.reply('好');
    await send();
    expect(system(1), system(0));
    expect(turnInstructions(rows(1)), turnInstructions(rows(0)));
  });
  for (final reason in ['已停止', '记忆授权', '图解历史']) {
    test('C1-14 检查点之后再复核 $reason', () async {
      final privacy = _Privacy([]);
      var changed = false;
      run.checkpoint = ({required bool unsafe}) async {
        if (run.budget.counts['modelRequests'] == 2) {
          changed = true;
          privacy.allowed = reason != '图解历史';
        }
      };
      model.tool('calculate', _calc);
      await expectLater(
        send(
          privacy: privacy,
          current: () => !changed || reason != '已停止',
          memory: () => !changed || reason != '记忆授权',
        ),
        throwsA(
          isA<AiEndpointException>().having(
            (e) => e.message,
            '原因',
            contains(reason),
          ),
        ),
      );
      expect(model.bytes, hasLength(1));
      expect(run.budget.requestUsage, hasLength(1));
      if (reason == '图解历史') expect(getReasons()['sourceInvalidated'], 1);
    });
  }
  test('C1-15 缩窗后按实际出站尾部核对图解历史，不恢复排除项', () async {
    run = start(limit: lastTool + 1);
    final old = _pairs(130, 88);
    final privacy = _Privacy(old);
    for (var i = 0; i < lastTool; i++) {
      model.tool('read_file', {});
    }
    var calls = 0;
    model.reply('好');
    await send(
      old: old,
      privacy: privacy,
      budget: 22000,
      read: () => ++calls <= 2 ? '小页$calls' : '甲' * 3200,
    );
    expect(privacy.tails, [2, 2, 4, 4, 6, 6, 8, 8, 11, 11]);
    final first = conversationRows(rows(0));
    final visible = first.sublist(1, first.length - 1);
    final last = conversationRows(rows(lastTool));
    expect(last.length - 11, lessThan(visible.length));
    var next = 0;
    for (final row in last.skip(1).take(last.length - 11)) {
      next = visible.indexWhere((m) => m['content'] == row['content'], next);
      expect(next, greaterThanOrEqualTo(0));
      next++;
    }
    expect(
      HistoryWindow.notice.allMatches(turnInstructions(rows(lastTool))),
      hasLength(1),
    );
    expect(system(lastTool), isNot(contains(HistoryWindow.notice)));
    expect(last[last.length - 10]['content'], _goal);
    expect(last.where((m) => m['role'] == 'tool'), hasLength(lastTool));
    expect(getReasons()['capacityExceeded'], greaterThan(0));
  });
  for (final same in [true, false]) {
    test('C1-${same ? 18 : 19} 大结果保留调用链和固定手册', () async {
      var calls = 0;
      String result(int i) => '${same ? 1 : i}${'证' * 2400}';
      model.tool('read_file', {});
      model.tool('read_file', {});
      model.reply('完成');
      await send(budget: 18000, read: () => result(++calls));
      expect(calls, 2);
      expect(system(0), startsWith(gugaHandbookWithoutExamples));
      expect(system(2), system(0));
      final last = conversationRows(rows(2));
      expect(last.map((r) => r['role']), [
        'system',
        'user',
        'assistant',
        'tool',
        'assistant',
        'tool',
      ]);
      expect(model.bodies.last['tools'], isNotEmpty);
      for (final i in [1, 2]) {
        expect(
          last[2 * i + 1]['tool_call_id'],
          last[2 * i]['tool_calls'].single['id'],
        );
        expect(jsonDecode(last[2 * i + 1]['content'])['data'], result(i));
      }
      expect(last[1]['content'], _goal);
    });
  }
  test('C1-20 无法容纳完整结果时明确停止，不重发或拆分', () async {
    model.tool('read_file', {});
    await expectLater(
      send(budget: 9000, read: () => '大' * 10000),
      throwsA(
        isA<AiEndpointException>().having(
          (e) => e.message,
          '说明',
          contains('上下文过长'),
        ),
      ),
    );
    expect(model.bytes, hasLength(1));
    expect(tools, hasLength(1));
    expect(getReasons()['capacityExceeded'], 1);
  });
  test('C1-21 服务商缩窗只重建当前请求，不重放工具', () async {
    model.tool('calculate', _calc);
    error('maximum context length is 5100 tokens');
    model.reply('好');
    await send(old: _pairs(6, 120));
    expect(tools, hasLength(1));
    expect(model.bytes, hasLength(3));
    expect(rows(2).reversed.take(3), rows(1).reversed.take(3));
    expect(system(2), startsWith(gugaHandbookCore));
    expect(getReasons()['providerWindowReduced'], 1);
    expect(run.budget.requestUsage, hasLength(3));
  });
  chatTest('C1-22 参数回退不重新选窗，拒绝逐次计数', () async {
    for (final key in ['reasoning_effort', 'stream_options', 'max_tokens']) {
      error(key);
    }
    model.reply('好');
    final e = model.endpoint;
    await send(
      old: _pairs(120, 192),
      maxTokens: 1500,
      endpoint: (url: e.url, key: e.key, model: 'gpt-5', effort: 'high'),
    );
    expect(model.bytes, hasLength(4));
    for (var i = 1; i < 4; i++) {
      prefix(0, i);
      expect(rows(i).length, rows(0).length);
    }
    expect(stages.where((s) => s == '正在选取相关历史'), hasLength(1));
    expect(getReasons()['parameterFallback'], 3);
    expect(run.budget.counts['compatibilityRetries'], 3);
  });
  for (final (field, rounds) in [
    ('stream_options', 1),
    ('max_tokens', lastTool),
  ]) {
    chatTest('C1-22 工具后参数回退 $field 不重复追加控制消息或工具组', () async {
      if (rounds == lastTool) run = start(limit: lastTool + 2);
      for (var i = 0; i < rounds; i++) {
        model.tool('calculate', _calc);
      }
      error(field);
      model.reply('完成');
      await send(maxTokens: 1500);

      final requests = model.bodies;
      expect(requests, hasLength(rounds + 2));
      expect(requests[rounds], contains(field));
      expect(requests.last, isNot(contains(field)));
      expect(getReasons()['parameterFallback'], 1);
      expect(tools, hasLength(rounds));
      final retry = rows(rounds + 1);
      expect(
        retry.where(
          (m) =>
              m['role'] == 'user' &&
              m['content'].startsWith('$hostMarker\n请停止调用工具'),
        ),
        hasLength(rounds == lastTool ? 1 : 0),
      );
      expect(retry.map((m) => m['role']), [
        'system',
        'user',
        'user',
        for (var i = 0; i < rounds; i++) ...['assistant', 'tool'],
        if (rounds == lastTool) 'user',
      ]);
      for (var i = 3; i < retry.length - 1; i += 2) {
        expect(
          retry[i + 1]['tool_call_id'],
          retry[i]['tool_calls'].single['id'],
        );
      }
      expect(retry.take(rows(rounds).length), rows(rounds));
    });
  }
  chatTest('C1-23 原生工具降级只替换相应协议', () async {
    error('tools');
    model.reply('好');
    await send(old: _pairs(2, 12));
    expect(getReasons()['toolProtocolFallback'], 1);
    expect(model.bodies.last, isNot(contains('tools')));
    expect(turnInstructions(rows(1)), contains('查询时只返回'));
    expect(
      conversationRows(rows(1)).skip(1),
      conversationRows(rows(0)).skip(1),
    );
    expect(run.budget.counts['compatibilityRetries'], 1);
  });
  test('CTX1g 最后一个请求重新拼装时交付说明仍只有一条', () {
    final history = [
      {'role': 'user', 'content': '量一下窗台'},
    ];
    final context = AgentContext('量一下窗台', 0, null);
    for (var i = 0; i < 3; i++) {
      context.assemble(
        history,
        layer: '说明',
        control: '请停止调用工具。',
        forceControl: true,
      );
      expect(context.prompt.skip(1).map((r) => r['content']), [
        '$hostMarker\n本轮说明\n说明',
        '量一下窗台',
        '$hostMarker\n请停止调用工具。不要提到这条说明。',
      ]);
    }
  });
  test('C1-24 传输重试字节相同，候选控制不重复追加', () async {
    model.tool('calculate', _calc);
    error('busy', status: 503);
    model.reply('好');
    await send();
    expect(model.bytes[1], model.bytes[2]);
    expect(tools, hasLength(1));
    expect(run.diagnostics!.snapshot['transientRetries'], 1);
    expect(getReasons(), isEmpty);
    prefix(0, 2);
  });
  chatTest('C1-27 用量观测开关不改变请求，重规划原因不含原文', () async {
    for (final observe in [true, false]) {
      if (!observe) run = start(observe: false);
      error('stream_options');
      throughLimit();
      await send(question: '计算 CANARY-GOAL-91');
      final d = run.diagnostics!.snapshot;
      expect(getReasons(), {'parameterFallback': 1});
      expect(jsonEncode(d), isNot(contains('CANARY')));
      expect(jsonEncode(d), isNot(contains('PRIVATE-ECHO')));
      expect(jsonEncode(d), isNot(contains('calculate')));
      expect(run.budget.requestUsage, hasLength(observe ? lastTool + 2 : 0));
      expect(run.metrics, isNot(contains('replans')));
      expect(run.budget.snapshot, isNot(contains('replans')));
    }
    expect(model.bytes.take(lastTool + 2), model.bytes.skip(lastTool + 2));
  });
}
