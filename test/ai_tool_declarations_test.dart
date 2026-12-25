import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_actions.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/agent_runtime.dart';
import 'package:guga_schedule/features/ai/session.dart';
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
    budget: 32000,
    budgetOverride: budget,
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

  test('切换权限立即收窄，拒绝日程或需要单次授权时不提供派生计划工具', () async {
    for (final text in ['不要查课表，解释这个概念', '根据我的背景给建议', '不要用工具', '不要用远程工具']) {
      model.reply('好');
      await ask(text, tools: [remote(1)]);
    }
    for (final i in [0, 1, 2]) {
      expect(names(i), isNot(contains('find_free_time')));
      expect(names(i), isNot(contains(AgentActions.plan)));
      expect(names(i), isNot(contains(AgentActions.listing)));
    }
    expect(names(2), isEmpty);
    expect(names(3), isNot(contains('mcp_local_1')));
    expect(names(3), contains('calculate'));
  });

  test('恢复时只撤下已经用完额度的声明', () async {
    final budget = AgentBudget();
    for (var i = 0; i < 12; i++) {
      budget.tool('calculate', 12);
    }
    model.reply('好');
    await ask(
      '解释平均数',
      budget: AgentBudget.restore(budget.snapshot, const TaskLimits()),
    );
    expect(names(0), isNot(contains('calculate')));
    expect(names(0), contains('describe_numbers'));
  });

  test('编辑技能正文不改枚举，发生远程调用后撤下导入项，保留自写项', () async {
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
    expect(jsonEncode(schemas(2)), isNot(contains(imported.id)));
    expect(jsonEncode(schemas(2)), contains(local.id));
  }, skip: !aiBuiltinEnabled);
}
