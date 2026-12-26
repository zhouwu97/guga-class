import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_reply.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'dart:io';
import 'package:guga_schedule/features/ai/generative_ui/expression.dart';
import 'package:guga_schedule/features/ai/generative_ui/parser.dart';
import 'package:guga_schedule/features/ai/generative_ui/protocol.dart';
import 'package:guga_schedule/features/ai/generative_ui/renderer.dart';
import 'package:guga_schedule/features/ai/generative_ui/replay_decoder.dart';
import 'package:guga_schedule/features/ai/generative_ui/replay_validation.dart';

// 0482b7e 已经生成的 JSONL。只验证真实旧消息的渲染、计算和联动。
final _documents =
    (jsonDecode(File('test/fixtures/replay_documents.json').readAsStringSync())
            as List)
        .cast<String>();
Future<String> deliver(
  String question,
  String body, {
  bool private = false,
  bool basic = false,
}) async {
  final run = AgentRun('run');
  final reply = AgentReply(run: run, active: () => true, publish: (_) {})
    ..start()
    ..configure(question: question);
  try {
    return await reply.finalize(
      Completion()..text = body,
      question: question,
      budget: 32000,
      repair: (_) async => fail(private ? '不得转发私人内容' : '已有本轮数据时不得另发请求'),
    );
  } finally {
    reply.close();
    run.finish();
  }
}

GugaUiDocument document(String answer) {
  final raw = uiBody(answer);
  expect(raw, isNotNull);
  final doc = parseGugaUiJsonl(raw!);
  validateUiRuntime(doc);
  expect(doc.nodes.values.any((n) => n.isDegraded), isFalse);
  return doc;
}

GugaExprEvaluator at(GugaUiDocument doc, Map<String, num> inputs) =>
    GugaExprEvaluator(
      stateValues: {
        for (final v in doc.header.state.entries) v.key: v.value.initial,
        ...inputs,
      },
      computedDefs: doc.header.computed,
    );

void main() {
  test('旧追问只保留草稿，拒绝隐藏命令、重复问题和过量追问', () async {
    const prompt = '再解释这一步。';
    String suggestions(List<String> rows) =>
        wrapReplay(jsonEncode({'kind': 'followups', 'items': rows}));
    String decode(List<String> rows) =>
        ReplayDecoder().present(suggestions(rows), streaming: false);
    expect(decode([prompt]), contains('"type":"draft_prompt"'));
    for (final items in [
      [prompt, prompt],
      [prompt, '隐藏\u202e文本'],
      ['换行\n指令'],
      ['{{参数}}'],
      ['https://example.org'],
      ['一', '二', '三'],
    ]) {
      expect(decode(items), uiFallback);
    }
    expect(await deliver('只用文字', '说明。\n\n${suggestions([prompt])}'), '说明。\n\n');
  });

  test('旧图公式、矩阵及零基下标完整回放', () {
    final doc = document(wrapReplay(_documents[0]));
    final m = doc.nodes.values.singleWhere((n) => n.type == 'metric');
    final key = doc.header.state.keys.single;
    expect(
      at(doc, {key: 0.5}).evaluate(m.props['value']),
      closeTo(-0.875, 1e-8),
    );
    final grid = document(wrapReplay(_documents[1]));
    expect(
      grid.nodes.values.singleWhere((n) => n.type == 'matrix').props['values'],
      [
        [1, -2],
        [3, .25],
      ],
    );
    final local = document(wrapReplay(_documents[2]));
    expect(
      local.nodes.values
          .singleWhere((n) => n.type == 'matrix')
          .props['columnLabels'],
      ['0', '1'],
    );
  });

  testWidgets('正式渲染器能在窄屏大字下切换关系、改变矩阵读数和函数取值', (t) async {
    t.view.physicalSize = const Size(320, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    var index = 3;
    Future<void> render(String body) async {
      final raw = _documents[index++];
      expect(raw, isNotNull);
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 1400),
                textScaler: TextScaler.linear(1.45),
              ),
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: GugaUiRenderer(
                    raw: raw,
                    scopeKey: body,
                    fallback: (_) => const Text('无法加载'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('无法加载'), findsNothing);
      expect(t.takeException(), isNull);
    }

    await render('海洋水汽→湿润气流；湿润气流→积雨云；湿润气流→层状云。');
    expect(find.text('海洋水汽 → 湿润气流', findRichText: true), findsWidgets);
    await t.tap(find.text('下一步'));
    await t.pumpAndSettle();
    expect(find.text('湿润气流 → 积雨云', findRichText: true), findsWidgets);
    expect(t.takeException(), isNull);
    await render('[[1,2],[3,-47]]。');
    expect(find.byType(Slider), findsNWidgets(2));
    for (int i = 0; i < 2; i++) {
      await t.drag(find.byType(Slider).at(i), const Offset(250, 0));
      await t.pumpAndSettle();
    }
    expect(find.text('-47', findRichText: true), findsWidgets);
    expect(t.takeException(), isNull);
    await render('j(x)=3x^2-2x+1，x∈[-2,4]。');
    await t.drag(find.byType(Slider), const Offset(250, 0));
    await t.pumpAndSettle();
    expect(find.text('41', findRichText: true), findsWidgets);
    expect(t.takeException(), isNull);
  });

  test('分支和回路从多条有向关系构建，按边逐项高亮，原文之外不加关系', () async {
    var index = 6;
    for (final rows in [
      ['左支→交汇', '右支→交汇', '交汇→出口'],
      ['激发态→跃迁态', '跃迁态→基态', '基态→激发态'],
      [
        'start -> split',
        'split -> branch1',
        'split -> branch2',
        'branch2 -> end',
      ],
    ]) {
      final prose = '观察同一网络的连接。\n${rows.join('\n')}';
      final answer = '$prose\n${wrapReplay(_documents[index++])}';
      expect(answer, startsWith(prose));
      final doc = document(answer);
      final graph = doc.nodes.values.singleWhere((n) => n.type == 'graph');
      final nodes = graph.props['nodes'] as List;
      final edges = graph.props['edges'] as List;
      final labels = {for (final node in nodes) node['id']: node['label']};
      expect(edges.length, rows.length);
      final step =
          doc.nodes.values.singleWhere((n) => n.type == 'stepper').props['bind']
              as String;
      final first = doc.header.state[step]!.min!;
      for (final (i, edge) in edges.indexed) {
        expect(edge['directed'], true);
        expect(
          '${labels[edge["from"]]}→${labels[edge["to"]]}',
          rows[i].replaceAll(' -> ', '→'),
        );
        final eval = at(doc, {step: first + i});
        for (final node in nodes) {
          final state = eval.evaluate(node['state']);
          if (node['id'] == edge['from']) expect(state, 'srcA');
          if (node['id'] == edge['to']) expect(state, 'cur');
        }
      }
    }
  });

  test('二维数据按实际行列联动，坐标遵循用户约定，任意单元格可独立复核', () async {
    final random = Random(7148);
    for (final base in [0, 1]) {
      final m = List.generate(
        3 + base,
        (_) => List.generate(5, (_) => random.nextInt(99) - 50),
      );
      final doc = document(wrapReplay(_documents[9 + base]));
      final matrix = doc.nodes.values.singleWhere((n) => n.type == 'matrix');
      expect(matrix.props['values'], m);
      expect(matrix.props['rowLabels'], [
        for (int i = 0; i < m.length; i++) '${i + base}',
      ]);
      final metric = doc.nodes.values.singleWhere((n) => n.type == 'metric');
      final marks = (matrix.props['marks'] as List).single;
      final keys = doc.nodes.values
          .where((v) => v.type == 'slider')
          .map((v) => v.props['bind'] as String)
          .toList();
      expect(keys, hasLength(2));
      for (int i = 0; i < m.length; i++) {
        for (int j = 0; j < m.first.length; j++) {
          final eval = at(doc, {keys[0]: i + base, keys[1]: j + base});
          expect(eval.evaluate(marks['row']), i);
          expect(eval.evaluate(marks['column']), j);
          expect(eval.evaluate(metric.props['value']), m[i][j]);
        }
      }
    }
  });

  test('从公式与显式定义区间产生可调图，独立核算取样和读数，同一结构可跨主题使用', () async {
    final rng = Random(829);
    for (int round = 0; round < 12; round++) {
      final a = 1 + rng.nextInt(7), b = 1 + rng.nextInt(8), c = rng.nextInt(9);
      final doc = document(wrapReplay(_documents[11 + round]));
      final graph = doc.nodes.values.singleWhere(
        (n) => n.type == 'function_plot',
      );
      expect(graph.props['x'], [-2, 4]);
      final key =
          doc.nodes.values.singleWhere((n) => n.type == 'slider').props['bind']
              as String;
      final metric = doc.nodes.values.singleWhere((n) => n.type == 'metric');
      final y = (graph.props['fns'] as List).single['y'];
      for (int i = -8; i <= 16; i++) {
        final x = i / 4;
        final eval = at(doc, {key: x, 'x': x});
        final expected = a * x * x - b * x + c;
        expect(eval.evaluate(y), closeTo(expected, 1e-8));
        expect(eval.evaluate(metric.props['value']), closeTo(expected, 1e-8));
      }
    }
  });

  test('缺范围、相互矛盾、单位不清、不同连接、多个矩阵和非讲解语境不补图', () async {
    for (final (task, prose) in [
      ('看看', 'y=2*x+4。'),
      ('看看', 'g(t)=2*t^2+t，t ∈ [-1,2]，g(2)=99。'),
      ('y=2*x+3', 'y=2*x+4，x∈[-2,5]。'),
      ('x∈[0,10]', 'y=2*x+4，x∈[-2,5]。'),
      ('看看', 'y=2*x+4kg，x∈[-2,5]。'),
      ('看看', 'y=1/(x+1)，x∈[-2,2]。'),
      ('看看', 'A→B；C→D。'),
      ('A→B；B→C', 'A→B；A→C。'),
      ('[[1,2],[3,4]]', '[[1,3],[2,4]]。'),
      ('帮我', '[[1,2],[3]]。'),
      ('读一下', '[[1,2],[3,4]] 和 [[4,2],[3,1]]。'),
      ('只要代码', 'A→B；A→C。'),
      ('只用文字', 'y=x^2，x∈[0,4]。'),
      ('翻译成法语', 'A→B；A→C。'),
    ]) {
      expect(await deliver(task, prose), prose, reason: task);
    }
    const body = '甲→乙；甲→丙。';
    expect(await deliver('讲讲', body, private: true), body);
  });
}
