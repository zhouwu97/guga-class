import 'dart:convert';
import 'dart:io';

import 'package:ag_ui/ag_ui.dart' as ag;
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/agent_runtime.dart';
import 'package:guga_schedule/features/ai/completion.dart';
import 'package:guga_schedule/features/ai/generative_ui/expression.dart';
import 'package:guga_schedule/features/ai/generative_ui/protocol.dart';
import 'package:guga_schedule/features/ai/session.dart';

import 'package:guga_schedule/features/ai/generative_ui/figure_context.dart';
import 'package:guga_schedule/features/ai/generative_ui/parser.dart';
import 'package:guga_schedule/features/ai/generative_ui/state.dart';
import 'package:guga_schedule/features/ai/memory/memory_model.dart';
import 'package:guga_schedule/features/ai/memory/memory_recall.dart';
import 'package:guga_schedule/features/ai/skills.dart';

void main() {
  test('多语种偏好换题保持，其他工作区仍隔离', () {
    final review = MemoryItem.create(
      category: MemoryCategory.preference,
      source: MemorySource.explicit,
      text: '读书课的例子我喜欢用 teoría de grafos 对照',
    );
    final other = MemoryItem.create(
      category: MemoryCategory.preference,
      source: MemorySource.explicit,
      text: 'grafos 板书',
      scope: MemoryScope.workspace,
      workspaceId: 'other',
    );
    List<MemoryItem> lookup(String text) => recallMemoriesHierarchical(
      [review, other],
      skill: AiSkill.free,
      query: text,
      workspaceId: 'a',
      requireRelevanceForUnpinnedUser: true,
    ).all;
    expect(lookup('GRAFOS'), [review]);
    expect(lookup('optics'), [review]);
  });
  test('布尔选项只改变同文档的公开读数，不泄露选项，并发出独立的图解和创建事件', () {
    const raw =
        r'''{"kind":"start","version":1,"root":"root","state":{"hiddenFlag":{"type":"boolean","initial":false}},"computed":{}}
{"kind":"node","id":"root","type":"card","props":{},"children":["c","m"]}
{"kind":"node","id":"c","type":"checkbox","props":{"label":"可选开关","bind":"hiddenFlag"}}
{"kind":"node","id":"m","type":"metric","props":{"label":"张力","value":{"op":"if","args":[{"ref":"hiddenFlag"},19,7]}}}
{"kind":"end"}''';
    const block = '```guga-ui\n$raw\n```';
    final doc = parseGugaUiJsonl(raw);
    final reg = GugaUiStateRegistry();
    addTearDown(reg.disposeAll);
    reg.obtain(scopeKey: 'here', document: doc).set('hiddenFlag', true);
    String describe(String key) => figureContext(
      block,
      displayedMetric: (_, doc, id) => reg.displayedMetric(key, doc, id),
    );
    expect(describe('here'), contains('张力":19'));
    expect(describe('other'), contains('张力":7'));
    expect(describe('here'), isNot(contains('hiddenFlag')));
    final run = AgentRun('current');
    final events = <ag.BaseEvent>[];
    run.events.listen(events.add);
    run.start();
    const figure = '```guga\n<text>张力 19</text>\n```';
    run.present(figure);
    run.present(figure);
    run.finish();
    expect(
      events.whereType<ag.CustomEvent>().map((e) => e.name),
      containsAllInOrder([
        'guga.figure_start',
        'guga.figure',
        'guga.figure_end',
        'guga.artifact_created',
      ]),
    );
    expect(run.metrics['figures'], 1);
  });
  test('工具名称不允许静默覆盖，错误结果和批准不会被记录为成功', () async {
    final t = AgentTool(toolSchema('calculate', '运算', {}), '计算', (_) => '{}');
    expect(() => ToolRegistry([t, t]), throwsArgumentError);
    final run = AgentRun('session');
    final events = <ag.BaseEvent>[];
    run.events.listen(events.add);
    run.start();
    run.requestApproval('context');
    run.resolveApproval('context', false);
    await AgentRuntime(
      tools: [t],
      maxSteps: 2,
      active: () => true,
      onTool: (_) => fail('无结果不能成功'),
      onStage: (_) {},
      run: run,
      model: (history, schemas, i) async {
        if (i == 0) {
          return Completion()
            ..calls[0] = {
              'id': 'a',
              'function': {'name': 'calculate', 'arguments': '{}'},
            };
        }
        expect(jsonDecode(history.last['content']), contains('error'));
        return Completion()..text = '无法核算';
      },
      validate: (_, __) {},
    ).execute([]);
    run.finish();
    expect(run.state.tools, isEmpty);
    expect(
      events.whereType<ag.CustomEvent>().map((e) => e.name),
      containsAll(['guga.approval_resolved', 'guga.tool_error']),
    );
    expect(run.metrics['toolAttempts'], 1);
  });
  test('额度在发包之前累计，兼容重试不重置，供应商计量与估算分开', () async {
    final budget = AgentBudget(
      policy: const TaskLimits(
        input: 5000,
        output: 2000,
        inputPrice: 1,
        outputPrice: 3,
        cost: 0.007,
      ),
    );
    budget.model(input: 1000, output: 1000);
    budget.usage(1100, 800);
    expect(budget.counts['inputTokens'], 1100);
    expect(budget.counts['outputTokens'], 800);
    expect(
      () => budget.model(input: 1010, output: 1000),
      throwsA(isA<AiEndpointException>()),
    );
    expect(budget.counts['modelRequests'], 1);
    budget.mcp();
    budget.cancel();
    await budget.whenCancelled;
    expect(budget.mcp, throwsA(isA<AiEndpointException>()));
  });
  test('加密会话重开只保留安全断点，不能恢复批准或重置已用额度', () async {
    final root = await Directory.systemTemp.createTemp('guga-task-');
    addTearDown(() => root.delete(recursive: true));
    final store = ChatStorage(
      root: root,
      keyProvider: () async => List.filled(32, 1),
    );
    final session = ChatSession('term');
    final budget = AgentBudget()
      ..model(input: 45, output: 300)
      ..tool('calculate', 3);
    session.pendingTask = {'text': '测试任务原文', 'budget': budget.snapshot};
    await store.save(session);
    final recovered = (await store.list('term')).single;
    expect(recovered.pendingTask!['text'], '测试任务原文');
    final next = AgentBudget.restore(
      recovered.pendingTask!['budget'],
      const TaskLimits(),
    );
    expect(next.counts['modelRequests'], 1);
    expect(next.counts['toolAttempts'], 1);
    expect(recovered.forkBefore(0).pendingTask, isNull);
    expect(
      await File('${root.path}/${session.id}.json').readAsString(),
      isNot(contains('测试任务原文')),
    );
  });
  test('连续变换与矩阵随机访问使用相同快照，非法索引和缩放拒绝', () {
    const x = {'ref': 'i'};
    const mat = {
      'op': 'matrixAt',
      'args': [x, 1, 2, 6, 9, 4, 8],
    };
    final e = GugaExprEvaluator(stateValues: {'i': 1}, computedDefs: {});
    validateGugaExpr(mat, knownIdentifiers: {'i'});
    expect(e.evaluate(mat), 8);
    expect(
      e.evaluate({
        'op': 'dot',
        'args': [2, 3, 4, 5],
      }),
      23,
    );
    expect(
      () => e.evaluate({
        'op': 'matrixAt',
        'args': [0, 2, 2, 6, 9, 4, 8],
      }),
      throwsA(isA<GugaUiProtocolException>()),
    );
    final props = <String, dynamic>{
      'description': '观测位置',
      'shapes': [
        {
          'kind': 'point',
          'points': [
            [10, 30],
          ],
          'scale': x,
          'pivot': [0, 0],
          'translate': [mat, 0],
        },
      ],
    };
    validateGugaVector(props, {'i'});
    expect(resolveGugaVector(props, {'i': 1}).shapes.single.points.single, (
      18.0,
      30.0,
    ));
    expect(
      () => resolveGugaVector(props, {'i': 0}),
      throwsA(isA<GugaUiProtocolException>()),
    );
  });
}
