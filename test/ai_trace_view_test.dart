import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/study/quiz.dart' show StudyButton;
import 'package:guga_schedule/features/ai/study/trace_graph.dart';
import 'package:guga_schedule/features/ai/study/trace_lesson.dart';
import 'package:guga_schedule/features/ai/study/trace_view.dart';
import 'package:guga_schedule/ui.dart' show IosDisclosure;

import 'trace_samples_v1.dart';

Future<void> _open(
  WidgetTester t,
  Map<String, Object> spec, {
  bool narrow = false,
}) async {
  final lesson = TraceLesson.parse(jsonEncode(spec))!;
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = narrow ? const Size(320, 680) : const Size(405, 870);
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      theme: narrow ? ThemeData.dark() : ThemeData.light(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(narrow ? 1.3 : 1)),
        child: child!,
      ),
      home: const SizedBox.shrink(),
      initialRoute: '/lesson',
      routes: {
        '/lesson': (_) => Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(18),
            child: TraceView(lesson: lesson),
          ),
        ),
      },
    ),
  );
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

Finder _key(String name) => find.byKey(ValueKey('trace-$name'));
Finder _text(Pattern text) => find.textContaining(text, findRichText: true);

Future<void> _tap(WidgetTester t, Finder target) async {
  expect(target, findsOneWidget);
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

void main() {
  for (final graph in [traceSolo, traceNetwork]) {
    testWidgets('${graph['title']} 的曲线、端点和高亮保持原始边序', (t) async {
      await _open(t, graph, narrow: true);
      final edges = graph['edges'] as List;
      Semantics edge(int i) =>
          t.widget<Semantics>(find.byKey(ValueKey('trace-edge-$i')));
      for (var i = 0; i < edges.length; i++) {
        expect(edge(i).properties.selected, isFalse);
      }
      final paints = find.descendant(
        of: find.byType(TraceGraph),
        matching: find.byType(CustomPaint),
      );
      final canvas = TestRecordingCanvas();
      for (final element in paints.evaluate()) {
        final widget = element.widget as CustomPaint;
        widget.painter?.paint(canvas, t.getSize(find.byWidget(widget)));
      }
      final heights = <double>{};
      final lines = <(Offset, Offset)>{};
      for (final call in canvas.invocations) {
        final args = call.invocation.positionalArguments;
        if (call.invocation.memberName == #drawPath) {
          final box = (args.first as Path).getBounds();
          expect(box.isFinite, isTrue);
          if (box.height > 20) heights.add(box.height.roundToDouble());
        }
        if (call.invocation.memberName == #drawLine) {
          final a = args[0] as Offset, b = args[1] as Offset;
          expect(a.isFinite && b.isFinite, isTrue);
          lines.add((a, b));
        }
      }
      expect(heights, hasLength(graph == traceSolo ? 1 : 2));
      expect(lines, hasLength(graph == traceSolo ? 0 : 3));
      await _tap(t, _key('next'));
      final selected = graph == traceSolo ? [0] : [2, 3, 4];
      for (var i = 0; i < edges.length; i++) {
        expect(edge(i).properties.selected, selected.contains(i));
      }
      if (graph == traceNetwork) {
        expect(edge(0).properties.label, contains('甲 → 甲'));
        expect(edge(2).properties.label, contains('休息'));
        expect(edge(3).properties.label, contains('乙 → 甲'));
        expect(edge(4).properties.label, contains('骑行'));
      }
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('预测须先选，取消、推进、回退和重来均重新锁定揭晓', (t) async {
    await _open(t, traceConsecutive);
    Future<void> press(String name) => _tap(t, _key(name));
    VoidCallback? action() => t.widget<StudyButton>(_key('next')).action;
    void expectPending() {
      expect(action(), isNull);
      expect(find.text('请先选择'), findsOneWidget);
      expect(find.text('三翻倍得到六。'), findsNothing);
    }

    expectPending();
    await press('guess-0');
    expect(action(), isNotNull);
    expect(find.text('加一得到三。'), findsNothing);
    await press('guess-0');
    expectPending();
    await press('guess-0');
    await press('next');
    expectPending();
    expect(find.text('加一得到三。'), findsOneWidget);
    expect(find.text('再翻倍呢？'), findsOneWidget);
    await press('guess-1');
    await press('back');
    expectPending();
    expect(find.text('加一得到三。'), findsNothing);
    await press('guess-1');
    await press('next');
    await press('guess-0');
    await press('next');
    expect(find.text('三翻倍得到六。'), findsOneWidget);
    await press('restart');
    expectPending();
  });

  testWidgets('窄屏序列从空开始，预测、回退、清空和重新加入按帧显示', (t) async {
    await _open(t, traceResized, narrow: true);
    Future<void> press(String name) => _tap(t, _key(name));
    expect(find.text('空序列'), findsOneWidget);
    expect(find.text('乙'), findsNothing);
    await press('next');
    expect(find.text('乙'), findsOneWidget);
    await press('guess-1');
    expect(find.text('乙'), findsOneWidget);
    expect(find.text('移走末项后保留首项。'), findsNothing);
    await press('next');
    expect(find.text('乙'), findsNothing);
    expect(find.text('甲'), findsOneWidget);
    expect(find.textContaining('猜对了'), findsOneWidget);
    await press('next');
    expect(find.text('空序列'), findsOneWidget);
    await press('back');
    expect(find.text('甲'), findsOneWidget);
    expect(find.textContaining('猜对了'), findsOneWidget);
    await press('next');
    await press('next');
    expect(find.text('丙'), findsOneWidget);
    await press('restart');
    expect(find.text('空序列'), findsOneWidget);
    expect(find.textContaining('猜对了'), findsNothing);
  });

  testWidgets('宽序列随步骤滚到高亮项，回退可见初始位置', (t) async {
    final row = List.generate(20, (i) => '格$i');
    await _open(t, {
      'title': '长序列',
      'kind': 'array',
      'cases': [
        {
          'initial': row,
          'steps': [
            {
              'values': row,
              'active': [19],
              'why': '观察末格。',
            },
          ],
        },
      ],
    }, narrow: true);
    expect(find.text('格19').hitTestable(), findsNothing);
    await _tap(t, _key('next'));
    expect(find.text('格19').hitTestable(), findsOneWidget);
    await _tap(t, _key('back'));
    expect(find.text('格0').hitTestable(), findsOneWidget);
  });

  testWidgets('序列逐步揭晓，回退保留上一步，换参数和重来均清空预测', (t) async {
    await _open(t, {
      'title': '叙述视角的改写',
      'kind': 'array',
      'parameter': '讲述者',
      'cases': [
        {
          'name': '亲历者',
          'initial': ['小满', '推开窗'],
          'steps': [
            {
              'ask': '小满用第一人称回忆这件事，主语用哪个词？',
              'choices': ['我', '她'],
              'answer': 0,
              'values': ['我', '推开窗'],
              'why': '叙述者亲历此事。',
            },
            {
              'values': ['我', '看见远处的雾'],
              'why': '补充亲眼看到的景物。',
            },
          ],
        },
        {
          'name': '旁观者',
          'initial': ['林岚', '打开信封'],
          'steps': [
            {
              'ask': '哪种称呼属于第三人称？',
              'choices': ['我', '她'],
              'answer': 1,
              'values': ['她', '打开信封'],
              'why': '用第三人称讲述他人。',
            },
          ],
        },
      ],
    });

    Future<void> press(String name) => _tap(t, _key(name));
    final correct = _text('猜对了');
    expect(_text('推开窗'), findsWidgets);
    expect(_text('打开信封'), findsNothing);
    await press('guess-0');
    expect(_text('叙述者亲历此事'), findsNothing);
    expect(correct, findsNothing);
    await press('next');
    expect(correct, findsWidgets);
    expect(_text('叙述者亲历此事'), findsWidgets);
    expect(_text('看见远处的雾'), findsNothing);
    await press('next');
    expect(_text('看见远处的雾'), findsWidgets);
    expect(_text('补充亲眼看到的景物'), findsWidgets);
    await press('back');
    expect(_text('看见远处的雾'), findsNothing);
    expect(_text('叙述者亲历此事'), findsWidgets);

    await press('case-1');
    expect(_text('打开信封'), findsWidgets);
    expect(_text('叙述者亲历此事'), findsNothing);
    expect(find.text('揭晓答案'), findsNothing);
    expect(correct, findsNothing);
    await press('guess-0');
    await press('next');
    expect(_text('正确答案是 她'), findsWidgets);
    expect(correct, findsNothing);
    await press('back');
    expect(_text('正确答案是'), findsNothing);
    await press('guess-1');
    await press('next');
    expect(correct, findsWidgets);
    expect(_text('用第三人称讲述他人'), findsWidgets);
    await press('restart');
    expect(_text('林岚'), findsWidgets);
    expect(_text('用第三人称讲述他人'), findsNothing);
    expect(correct, findsNothing);
    await press('case-0');
    expect(_text('推开窗'), findsWidgets);
    expect(_text('打开信封'), findsNothing);
    expect(_key('guess-0'), findsOneWidget);
    expect(correct, findsNothing);
  });

  testWidgets('暗色窄屏表格长题干、并列答案和末格更新，退出可返回', (t) async {
    const before = ['北岸', '南岸', '旧港', '灯塔', '2', '2', '5', '待分派'];
    await _open(t, {
      'title': '根据雾屿沿海各站的待发邮件数分派下一批信件',
      'kind': 'table',
      'cases': [
        {
          'cols': 4,
          'initial': before,
          'steps': [
            {
              'ask':
                  '灯塔收到一袋新信件，要交给待发邮件数最少的站点。'
                  '若多个站点并列，可以任选其中一站。应该选哪座站？',
              'choices': ['北岸，交给值早班的投递员', '南岸，交给即将出发的船员', '旧港'],
              'answer': [0, 1],
              'values': [...before.take(7), '北岸或南岸'],
              'why': '北岸和南岸各有两袋待发邮件，并列最少。' * 5,
            },
          ],
        },
      ],
    }, narrow: true);
    expect(_text('待分派'), findsWidgets);
    await t.ensureVisible(find.text('待分派'));
    await t.pumpAndSettle();
    expect(find.text('待分派').hitTestable(), findsOneWidget);
    await _tap(t, _key('guess-1'));
    expect(_text('并列最少'), findsNothing);
    await _tap(t, _key('next'));
    expect(_text('猜对了'), findsWidgets);
    expect(_text('北岸或南岸'), findsWidgets);
    expect(_text('并列最少'), findsWidgets);
    await _tap(t, _key('restart'));
    expect(_text('待分派'), findsWidgets);
    expect(_text('北岸或南岸'), findsNothing);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(TraceView), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('窄屏图支持横移、重边、反向边与长标签，只高亮当前帧', (t) async {
    const tower = '靠近海岸的最后一座信号塔';
    const initial = [
      '发出',
      '等待',
      '等待',
      '等待',
      '等待',
      '等待',
      '等待',
      '等待',
      '等待',
      '等待',
    ];
    await _open(t, {
      'title': '海岛信号传递',
      'kind': 'graph',
      'cases': [
        {
          'directed': true,
          'labels': ['甲', '乙', '丙', '丁', '戊', '己', '庚', '辛', '壬', tower],
          'initial': initial,
          'edges': [
            [0, 1, '3'],
            [1, 0, '乙→甲'],
            [0, 1, '风浪较大时启用的备用线路'],
            [1, 1, '停留'],
            for (var i = 1; i < 9; i++) [i, i + 1],
          ],
          'steps': [
            {
              'values': ['发出', '接收', ...initial.skip(2)],
              'active': [1],
              'links': [0],
              'why': '第一站收到来自甲的信号。',
            },
          ],
        },
      ],
    }, narrow: true);
    final graph = find.byType(TraceGraph);
    TraceGraph frame() => t.widget<TraceGraph>(graph);
    expect(frame().values, initial);
    expect(frame().links, isEmpty);
    expect(_text('第一站收到'), findsNothing);
    expect(_text(tower), findsWidgets);
    final horizontal = find.descendant(
      of: graph,
      matching: find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.right,
      ),
    );
    await t.ensureVisible(horizontal);
    await t.pumpAndSettle();
    await t.drag(horizontal, const Offset(-170, 0));
    await t.pumpAndSettle();
    expect(
      t.state<ScrollableState>(horizontal).position.pixels,
      greaterThan(0),
    );
    await _tap(t, _key('next'));
    expect(frame().values[1], '接收');
    expect(frame().active, [1]);
    expect(frame().links, [0]);
    expect(t.widget<Semantics>(_key('node-1')).properties.selected, isTrue);
    await _tap(
      t,
      find.descendant(of: graph, matching: find.byType(IosDisclosure)),
    );
    expect(_text('甲 → 乙'), findsWidgets);
    expect(find.text('乙 → 甲'), findsWidgets);
    expect(_text('甲 → 乙   3'), findsWidgets);
    expect(_text('乙 → 乙   停留'), findsWidgets);
    expect(_text('风浪较大时启用的备用线路'), findsWidgets);
    await _tap(t, _key('restart'));
    expect(frame().values, initial);
    expect(frame().links, isEmpty);
    expect(t.widget<Semantics>(_key('node-1')).properties.selected, isFalse);
  });
}
