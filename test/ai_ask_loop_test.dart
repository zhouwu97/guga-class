import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/ask_user.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'package:guga_schedule/features/ai/research.dart';
import 'package:guga_schedule/features/ai/web_search.dart';
import 'ai_loopback.dart';

class _NoNetwork extends Fake implements SearchProvider {
  @override
  String get host => 'search.example.org';
}

void main() {
  const args = {
    'questions': [
      {'id': 'day', 'question': '周几？'},
    ],
  };
  late ModelLoopback server;
  late HttpClient client;
  late AgentRun run;
  setUp(() async {
    server = await ModelLoopback.start();
    client = HttpOverrides.runWithHttpOverrides(HttpClient.new, LoopbackHttp());
    addTearDown(() => client.close(force: true));
    run = AgentRun('chat')..start();
    addTearDown(run.finish);
  });
  Future<void> send(AskUser? ask, {AgentResearch? web}) async {
    final reply = await runAgent(
      client,
      server.endpoint,
      LocalTerm.create('学期'),
      [
        {'role': 'user', 'content': '做个安排'},
      ],
      run: run,
      askUser: ask,
      research: web,
      budget: 32000,
      update: (_) {},
      onTool: (_) {},
    );
    expect(reply.text, '好');
    expect(reply.toolHistory, isEmpty);
  }

  List<Data> results() => (server.bodies.last['messages'] as List)
      .whereType<Data>()
      .where((e) => e['role'] == 'tool')
      .toList();
  test('归属：选项与补充允许用户原话检索，不能借给远程参数', () async {
    const school = '沈阳理工大学图书馆';
    const place = '大学城自习室';
    final web = AgentResearch(
      mode: WebSearchMode.auto,
      provider: _NoNetwork(),
      active: () => true,
      onStage: run.stage,
      run: run,
    );
    addTearDown(web.close);
    web.privacy.protectValues([school, place, '未选地点'], quotable: true);
    web.privacy.protectValues(['不可外发教室']);
    server
      ..tool('ask_user', {
        'questions': [
          {
            'id': 's',
            'question': '查哪里？',
            'multiple': true,
            'options': [place, '未选地点'],
          },
        ],
      })
      ..reply('好');
    await send(
      (id, q) async => q.submit(const [
        AskAnswer('s', selected: [place], custom: school),
      ]),
      web: web,
    );
    for (final term in [school, place]) {
      expect(web.canSend('$term开放时间'), isTrue);
      expect(web.privacy.permitsRemote({'query': term}), isFalse);
    }
    expect(web.canSend('未选地点'), isFalse);
    expect(web.canSend('不可外发教室'), isFalse);
  });
  for (final status in AskStatus.values) {
    test('$status 是一次有效观察，工具编号不变、固定声明、不重放', () async {
      if (status == AskStatus.answered) {
        server.responses = true;
        run.adapter = ModelAdapter(server.endpoint, saved: {'responses': true});
      }
      server
        ..tool('ask_user', args)
        ..reply('好');
      await send((id, q) async {
        expect(id, 'call-1');
        return switch (status) {
          AskStatus.answered => q.submit(const [
            AskAnswer('day', custom: '周三'),
          ]),
          AskStatus.skipped => q.submit(const [AskAnswer.skip('day')]),
          _ => q.end(status),
        };
      });
      expect(server.bytes, hasLength(2));
      expect(server.bodies.first['tools'], server.bodies.last['tools']);
      expect(results().single['tool_call_id'], 'call-1');
      expect(jsonDecode(results().single['content'])['status'], status.name);
      expect(jsonEncode(run.metrics), isNot(contains('周三')));
      if (server.responses) {
        expect(
          utf8.decode(server.bytes.last),
          contains('function_call_output'),
        );
      }
    });
  }
  test('提问混入计算逐个拒绝，下一包才可单独提问，本轮不重复开卡', () async {
    server.replies.add(
      (res) => res.write(
        server.encode({
          'choices': [
            {
              'message': {
                'tool_calls': [
                  for (final name in ['calculate', 'ask_user'])
                    {
                      'id': name,
                      'type': 'function',
                      'function': {
                        'name': name,
                        'arguments': jsonEncode(
                          name == 'calculate' ? {'expression': '1+1'} : args,
                        ),
                      },
                    },
                ],
              },
            },
          ],
        }),
      ),
    );
    server
      ..tool('ask_user', args)
      ..batch('ask_user', 1, (_) => args)
      ..reply('好');
    var count = 0;
    await send((id, q) async {
      count++;
      return q.end(AskStatus.dismissed);
    });
    expect(count, 1);
    final rows = results();
    expect(rows.map((r) => r['tool_call_id']), [
      'calculate',
      'ask_user',
      'call-1',
      'ask_user-0',
    ]);
    for (final i in [0, 1, 3]) {
      expect(jsonDecode(rows[i]['content'])['error'], isNotEmpty);
    }
    expect(run.budget.attempted('calculate'), isFalse);
  });
  test('没有交互宿主不开放提问', () async {
    server.reply('好');
    await send(null);
    expect(
      jsonEncode(server.bodies.single['tools']),
      isNot(contains('ask_user')),
    );
  });
}
