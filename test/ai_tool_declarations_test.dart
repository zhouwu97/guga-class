import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_actions.dart';
import 'package:guga_schedule/features/ai/agent_context.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/agent_runtime.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/state_projection.dart';
import 'package:guga_schedule/features/ai/user_skills.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'ai_loopback.dart';

void main() {
  late ModelLoopback model;
  late HttpClient client;
  late LocalTerm term;
  setUp(() async {
    model = await ModelLoopback.start();
    client = LoopbackHttp().createHttpClient(null);
    addTearDown(() => client.close(force: true));
    term = LocalTerm.create('测试');
  });

  Future<Completion> ask(
    String text, {
    List<AgentTool> tools = const [],
    AgentBudget? budget,
    int window = 32000,
    StateProjection? updates,
    List<int>? reserves,
    List<UserSkill> automatic = const [],
  }) => runAgent(
    client,
    model.endpoint,
    term,
    [
      {'role': 'user', 'content': text},
    ],
    update: (_) {},
    onTool: (_) {},
    budget: window,
    budgetOverride: budget,
    updates: updates,
    beforeHistoryFit: (prefix) async {
      reserves?.add(prefix.output);
      return false;
    },
    extraTools: tools,
    automatic: automatic,
    hybridSkills: false,
    actions: AgentActions(
      read: () => term,
      confirmChanges: (_) async => fail('没有授权修改'),
      confirmPlan: (_) async => fail('没有授权排计划'),
      plans: () => fail('没有授权查看计划'),
    ),
  );

  AgentTool remote(int index, {bool reversed = false}) => AgentTool(
    toolSchema('mcp_local_$index', '资料查询', {
      'word': reversed
          ? {'maxLength': 16, 'type': 'string'}
          : {'type': 'string', 'maxLength': 16},
    }),
    '查询',
    (_) => '{"ok":true}',
    remoteReadOnly: true,
  );
  List<Data> schemas(int i) =>
      (model.bodies[i]['tools'] as List? ?? []).cast<Data>();
  List<String> names(int i) => [
    for (final row in schemas(i)) row['function']['name'] as String,
  ];

  test('相同授权的不同任务共用逐字节声明，远程目录顺序和对象字段顺序无影响', () async {
    model
      ..reply('一')
      ..reply('二')
      ..reply('三');
    await ask('你好');
    await ask('讲一下函数图像', tools: [remote(10), remote(2)]);
    await ask('检查本周课表', tools: [remote(2, reversed: true), remote(10)]);
    expect(model.bytes, hasLength(3));
    expect(names(1), [...names(0), 'mcp_local_2', 'mcp_local_10']);
    expect(jsonEncode(schemas(1)), jsonEncode(schemas(2)));
    expect(
      jsonEncode(schemas(1).take(names(0).length).toList()),
      jsonEncode(schemas(0)),
    );
  });

  test('外部改写原始声明不影响工具往返', () async {
    final tool = remote(1);
    model.tool('calculate', {
      'expr': {
        'op': 'add',
        'args': [1, 2],
      },
    });
    final send = model.replies.removeLast();
    model.replies.add((response) {
      tool.inputSchema['properties']['word']['maxLength'] = 99;
      return send(response);
    });
    model.reply('三');
    await ask('计算一加二', tools: [tool]);
    expect(names(0), contains('mcp_local_1'));
    expect(jsonEncode(schemas(0)), jsonEncode(schemas(1)));
  });

  test('同一会话改变措辞，每步系统说明、工具、参数和预留逐字节不变，兼容两种状态模式', () async {
    final session = ChatSession(term.id);
    for (final append in [false, true]) {
      List<String>? baseline;
      for (final text in ['考试', '你好', '不要联网', '只用文字', '换个话题', '扮演老师']) {
        session.messages.clear();
        session.record('user', text);
        final start = model.bodies.length;
        model
          ..tool('calculate', {
            'expr': {
              'op': 'add',
              'args': [1, 2],
            },
          })
          ..reply('三');
        final reserves = <int>[];
        await ask(
          text,
          reserves: reserves,
          tools: [remote(1)],
          updates: append
              ? StateProjection(
                  session: session,
                  route: 'test',
                  scope: 'test',
                  positions: {},
                  available: const [],
                  recall: null,
                  allows: (_, _) => true,
                  evidence: '',
                  persistent: true,
                  authorized: (_) => true,
                )
              : null,
        );
        final sent = model.bodies.skip(start).toList();
        expect(sent, hasLength(2));
        expect(reserves, [8000]);
        final fingerprint = [
          for (final b in sent)
            jsonEncode([
              b['messages'].first,
              {
                for (final e in b.entries)
                  if (e.key != 'messages') e.key: e.value,
              },
              reserves.single,
            ]),
        ];
        baseline ??= fingerprint;
        expect(fingerprint, baseline, reason: '$append $text');
        expect(fingerprint.last, fingerprint.first);
        expect(
          names(start),
          containsAll(['calculate', 'mcp_local_1', AgentActions.change]),
        );
      }
    }
  });

  test('小窗口工具结果挤满收尾请求时只撤清单，保留完整结果交付', () async {
    const window = 22000;
    late String value;
    final tool = AgentTool(
      toolSchema('mcp_local_1', '本机模拟${'d' * 21000}', {}),
      '资料',
      (_) {
        final base = estimateTokens(jsonEncode(model.bodies.first['messages']));
        value = 'x' * ((AgentContext.limit(window) - base - 1200) * 4);
        return jsonEncode({'result': value});
      },
      remoteReadOnly: true,
    );
    model
      ..tool('mcp_local_1', {})
      ..reply('已交付');
    final result = await ask(
      '整理资料',
      tools: [tool],
      window: window,
      budget: AgentBudget(requestLimit: 2),
    );
    expect(names(0), contains('mcp_local_1'));
    expect(names(1), isEmpty);
    expect(jsonEncode(model.bodies.last['messages']), contains(value));
    expect(result.text, '已交付');
  });

  test('收尾余额只够正文时省略工具，正文也付不起时停止', () async {
    for (final enough in [true, false]) {
      final tool = AgentTool(
        toolSchema('mcp_local_1', '目录${'d' * 21000}', {}),
        '资料',
        (_) => fail('不能执行'),
        remoteReadOnly: true,
      );
      final budget = AgentBudget(
        requestLimit: 1,
        policy: TaskLimits(
          cost: enough ? 0.011 : 0.001,
          inputPrice: 1,
          outputPrice: 1,
        ),
      );
      if (enough) {
        model.reply('交付结果');
        final done = await ask('收尾', tools: [tool], budget: budget);
        expect(done.text, '交付结果');
        expect(names(0), isEmpty);
      } else {
        await expectLater(
          ask('收尾', tools: [tool], budget: budget),
          throwsA(
            isA<AiEndpointException>().having(
              (e) => e.message,
              '提示',
              contains('费用预算不足'),
            ),
          ),
        );
      }
      expect(model.bytes, hasLength(1));
    }
  });

  test('恢复时保留已经用完额度的声明', () async {
    final budget = AgentBudget();
    for (var i = 0; i < 12; i++) {
      budget.tool('calculate', 12);
    }
    model.reply('好');
    await ask(
      '解释平均数',
      budget: AgentBudget.restore(budget.snapshot, const TaskLimits()),
    );
    expect(names(0), contains('calculate'));
    expect(names(0), contains('describe_numbers'));
  });

  test('编辑技能正文不改枚举，远程调用后保持目录并在执行时拒绝导入项', () async {
    final root = await Directory.systemTemp.createTemp('tool-declarations-');
    addTearDown(() => root.delete(recursive: true));
    final store = UserSkillStore(root: root);
    final local = await store.create(
      name: '摘录',
      description: '提取关键语句',
      body: '按原文摘录',
      auto: true,
      source: UserSkillSource.user,
    );
    final imported = await store.create(
      name: '要点',
      description: '简要归纳',
      body: '分条总结',
      auto: true,
      source: UserSkillSource.external,
    );
    model.reply('好');
    await ask('概括材料', tools: [remote(1)], automatic: [local, imported]);
    final edited = await store.update(local.id, body: '简要摘录');
    model
      ..tool('mcp_local_1', {})
      ..reply('好');
    await ask('概括材料', tools: [remote(1)], automatic: [imported, edited]);
    expect(jsonEncode(schemas(1)), jsonEncode(schemas(0)));
    expect(jsonEncode(schemas(1)), contains(imported.id));
    expect(jsonEncode(schemas(2)), jsonEncode(schemas(1)));
    expect(jsonEncode(schemas(2)), contains(local.id));
  }, skip: !aiBuiltinEnabled);
}
