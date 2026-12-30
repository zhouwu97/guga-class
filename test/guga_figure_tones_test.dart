import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/handbook.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/ai/generative_ui/lesson_view.dart';
import 'package:guga_schedule/features/ai/generative_ui/renderer.dart';

Future<List<GugaFigurePainter>> _paint(
  WidgetTester t,
  String source, {
  bool dark = false,
}) async {
  final log = GugaLangDiagnostics(checkBounds: true);
  await t.pumpWidget(
    MaterialApp(
      theme: dark ? ThemeData.dark() : ThemeData.light(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: SizedBox(
            width: 340,
            child: GugaLangView(source, key: UniqueKey(), diagnostics: log),
          ),
        ),
      ),
    ),
  );
  // 等主题切换动画结束，深色轮次取到的是深色数据色。
  await t.pump(const Duration(seconds: 1));
  expect(log.current, isNotNull);
  expect(log.renderErrors, isEmpty);
  expect(t.takeException(), isNull);
  return t
      .widgetList<CustomPaint>(find.byType(CustomPaint))
      .map((w) => w.painter)
      .whereType<GugaFigurePainter>()
      .toList();
}

String? _toneOf(GugaFigurePainter d, String text) {
  final i = d.labels.indexWhere((l) => l.text == text);
  expect(i, isNonNegative, reason: text);
  return d.labelTones[i];
}

void main() {
  testWidgets('tiles 按含义上色：来源蓝紫、结果绿、待定淡出，下标同色，弧线从来源指向结果', (t) async {
    for (final dark in [false, true]) {
      final d = (await _paint(
        t,
        '<tiles values={[[1,1,2,3,5,8,13,"?"]]} index arcs from={[5,4]} result={6} '
        'pending={[7]} tones={{0:"red"}}/>',
        dark: dark,
      )).single;
      final tones = [for (final p in d.panels) p.tone];
      expect(tones, ['red', null, null, null, 'purple', 'blue', 'green', null]);
      expect(d.panels[7].muted, isTrue);
      expect(d.panels[1].muted, isFalse);
      // 格内数字与下方下标都跟随格子颜色，普通下标弱化。
      expect(_toneOf(d, '13'), 'green');
      expect(_toneOf(d, '?'), 'muted');
      expect(d.labels.map((l) => l.text).skip(8), [
        for (var i = 0; i < 8; i++) '$i',
      ]);
      expect(d.labelTones[8 + 6], 'green');
      expect(d.labelTones[8 + 5], 'blue');
      expect(d.labelTones[8 + 1], 'muted');
      // 两条弧线分别为蓝、紫，端点落在来源格和结果格的上沿，整体位于格子上方。
      final arcs = d.strokes.where((s) => s.points.length > 2).toList();
      expect(arcs.map((s) => s.color), [
        gugaSeriesColor('blue', dark: dark),
        gugaSeriesColor('purple', dark: dark),
      ]);
      final top = d.panels.first.rect.top;
      for (final (k, arc) in arcs.indexed) {
        final source = d.panels[k == 0 ? 5 : 4].rect.topCenter;
        expect(arc.points.first, source);
        expect(arc.points.last, d.panels[6].rect.topCenter);
        expect(arc.points.every((p) => p.dy <= top + 0.001), isTrue);
        expect(arc.points.every((p) => p.dy >= 0), isTrue);
      }
    }
  });

  testWidgets('选中项比普通格明显：结果优先于焦点，焦点优先于高亮，指针格为橙色', (t) async {
    final d = (await _paint(
      t,
      '<tiles values={[[1,2,3,4]]} highlight={[0,1,3]} focus={1} pointer={2} result={3}/>',
    )).single;
    expect([for (final p in d.panels) p.tone], ['blue', 'orange', 'orange', 'green']);
    expect(d.panels[2].pointer, isTrue);
    // 没写 arcs 时不画弧线，也不为弧线预留高度。
    expect(d.strokes, isEmpty);
    expect(d.panels.first.rect.top, lessThan(10));
    // 二分的左右边界写在 from 里、找到的数写成 result，也不会自动连线。
    final b = (await _paint(
      t,
      '<tiles values={[[1,3,5,7]]} from={[0,3]} result={2}/>',
    )).single;
    expect(b.strokes, isEmpty);
  });

  testWidgets('几何、函数图和关系图按指定颜色绘制点、线和标签', (t) async {
    final [plane, plot, network] = await _paint(t, '''
<plane points={{A:[0,0],B:[4,0],C:[4,3]}} segments={[["A","B","green"],["B","C"]]}
 vectors={[["A","C","purple"]]} tones={{C:"orange"}}/>
<plot x={[-2,2]} y={[-2,2]} curves={[x=>x]} marks={[[1,1,"P","green"],[-1,-1,"Q"]]}
 guides={{x:[0.5,[-0.5,"orange"]]}}/>
<network nodes={["A","B","C"]} edges={[[0,1,"orange"],[0,2]]} tree result={1}/>''');
    final green = gugaSeriesColor('green', dark: false);
    final orange = gugaSeriesColor('orange', dark: false);
    expect(plane.strokes.where((s) => s.color == green), hasLength(1));
    expect(
      plane.strokes.where((s) => s.color == gugaSeriesColor('purple', dark: false)),
      isNotEmpty,
    );
    expect(plane.circles.where((c) => c.color == orange && c.radius == 4.5), hasLength(1));
    expect(_toneOf(plane, 'C'), 'orange');
    expect(_toneOf(plane, 'A'), isNull);
    expect(plot.circles.where((c) => c.color == green), hasLength(1));
    expect(_toneOf(plot, 'P'), 'green');
    expect(_toneOf(plot, 'Q'), isNull);
    // 指定颜色的参考线用数据色，未指定的用中性灰，不再默认占用紫色。
    expect(plot.strokes.where((s) => s.color == orange), isNotEmpty);
    expect(
      plot.strokes.where((s) => s.color == gugaSeriesColor('purple', dark: false)),
      isEmpty,
    );
    expect(network.strokes.where((s) => s.color == orange), hasLength(1));
    expect(network.panels[1].tone, 'green');
  });

  test('通用图解手册区分单个下标和多格高亮，渲染仍严格执行', () {
    expect(gugaHandbookWithoutExamples, contains('各用单个整数下标'));
    expect(gugaHandbookWithoutExamples, contains('多格高亮用 highlight'));
    for (final tag in [
      'tiles values={[[4,8]]}',
      'network nodes={["x","y"]} edges={[[0,1]]}',
    ]) {
      expect(
        inspectGuga('<$tag highlight={[0,1]} result={1}/>').failed,
        isFalse,
      );
      for (final key in ['pointer', 'result', 'focus']) {
        expect(inspectGuga('<$tag $key={[0,1]}/>').failed, isTrue, reason: key);
      }
    }
  });

  testWidgets('焦点可从未选中切换到首尾格，空焦点不能当成数据引用', (t) async {
    const src = '<tiles values={[[8,3]]}';
    for (final pos in [-1, 0, 1, -1]) {
      final figures = await _paint(t, '$src focus={$pos}/>');
      expect(figures.single.panels.map((cell) => cell.tone), [
        if (pos == 0) 'orange' else null,
        if (pos == 1) 'orange' else null,
      ]);
    }
    for (final prop in [
      'focus={-2}',
      'focus={2}',
      'focus={-0.5}',
      'result={-1}',
      'pointer={-1}',
      'highlight={[-1]}',
      'from={[-1]}',
    ]) {
      expect(inspectGuga('$src $prop/>').failed, isTrue, reason: prop);
    }
    expect(
      inspectGuga('<network nodes={["a","b"]} edges={[[-1,0]]}/>').failed,
      isTrue,
    );
  });

  test('非标准颜色不触发修订，下标和数据结构仍须合法', () {
    for (final source in [
      '<tiles values={[[1,2]]} tones={{5:"green"}}/>',
      '<tiles values={[[1,2]]} result={2}/>',
      '<tiles values={[[1,2]]} from={[0,1,1]}/>',
      '<tiles values={[[1,2]]} pending={[-1]}/>',
      '<tiles values={[[1,2]]} index={1}/>',
      '<plane points={{A:[0,0]}} tones={{Z:"green"}}/>',
    ]) {
      expect(inspectGuga(source).failed, isTrue, reason: source);
    }
    for (final source in [
      '<tiles values={[[1,2]]} tones={{0:"pink"}}/>',
      '<tiles values={[[1,2]]} tones={{0:"#ff0000"}}/>',
      '<plot curves={[x=>x]} marks={[[0,0,"P","gold"]]}/>',
      '<plane points={{A:[0,0],B:[1,0]}} segments={[["A","B","pink"]]}/>',
      '<network nodes={["A","B"]} edges={[[0,1,"pink"]]}/>',
      '<plot curves={[x=>x]} guides={{x:[[1,"gold"]]}}/>',
      '<tiles values={[[1,2]]} tones={{1:"teal"}} index/>',
      '<plot curves={[x=>x]} marks={[[0,0,"P","red"]]}/>',
      '<plane points={{A:[0,0],B:[1,0]}} lengths={[["A","B","blue"]]}/>',
    ]) {
      expect(inspectGuga(source).failed, isFalse, reason: source);
    }
  });

  test('手册区分类别浅底和数据实色，示例本身可通过检查', () {
    expect(gugaHandbook, contains('数据色含义固定'));
    expect(gugaHandbook, contains('tone 浅底'));
    expect(gugaHandbook, contains('标题、按钮、滑块不着色'));
    final example = RegExp(r'如 (\{@state i=2\}<tiles[^\n]+)')
        .firstMatch(gugaHandbook)!
        .group(1)!;
    final r = inspectGuga(example);
    expect(r.failed, isFalse, reason: r.summary);
  });

  testWidgets('本机三个示例在全部滑块取值下都能通过检查并正常显示', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showLessonPreview(context),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('打开'));
    await t.pumpAndSettle();
    for (final tab in ['动态规划', '二分查找', '二次函数']) {
      await t.tap(find.text(tab));
      await t.pumpAndSettle();
      final source = t.widget<GugaLangView>(find.byType(GugaLangView)).source;
      final r = inspectGuga(source);
      expect(r.failed, isFalse, reason: '$tab ${r.summary}');
      expect(t.takeException(), isNull);
    }
    await t.tap(find.text('动态规划'));
    await t.pumpAndSettle();
    expect(find.text('种走法。'), findsOneWidget);
  });
}
