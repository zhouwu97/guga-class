import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/ai/generative_ui/line_style.dart';
import 'package:guga_schedule/features/ai/generative_ui/parser.dart';
import 'package:guga_schedule/features/ai/generative_ui/protocol.dart';

const plot =
    '<plot curves={[{fn:x=>x,label:"函数",width:4,dashed:true,fill:true},{points:[[-4,1],[0,2],null,[1,-3],[4,1]],label:"记录",width:1}]}/>';
const compat =
    '<function_plot x={[-2,2]} fns={[{y:{ref:"x"},label:"斜线",width:3.5,dashed:true}]}/>';
const chart =
    '<line_chart width={2} dashed points={[{label:"一",value:2},{label:"二",value:1}]}/>';

void main() {
  test('虚线沿整段切分，不随采样点重启，不跨断点', () {
    final path = Path()..moveTo(0, 0);
    for (var i = 1; i <= 24; i++) {
      path.lineTo(i.toDouble(), 0);
    }
    path
      ..moveTo(40, 0)
      ..lineTo(48, 0);
    final segments = gugaDashedPath(path).computeMetrics().toList();
    expect(segments.map((s) => s.length), [8, 8, 8]);
    expect(segments.map((s) => s.getTangentForOffset(0)!.position.dx), [
      0,
      16,
      40,
    ]);
  });
  test('线型随单条数据走，保留断点，不改默认快照', () {
    final frame = GugaParser().parse(plot).evaluate();
    final c = frame.nodes.single.props['curves'] as List;
    expect(c.first['width'], 4);
    expect(c.first['dashed'], true);
    expect(c.last['width'], 1);
    expect(c.last['paths'], hasLength(2));
    final old =
        GugaParser()
                .parse('<plot curves={[x=>x]}/>')
                .evaluate()
                .nodes
                .single
                .props['curves']
            as List;
    expect((old.single as Map).keys, ['paths']);
    expect(GugaFigureSummary.from(frame).lineStyles, contains('函数，虚线，线宽 4'));
  });
  test('严格检查逐条线的类型和范围，散点不接受线型', () {
    for (final (key, value) in [
      ('width', '0.99'),
      ('width', '4.1'),
      ('width', '"2"'),
      ('width', 'null'),
      ('dashed', '"true"'),
      ('dashed', '1'),
    ]) {
      for (final s in [
        '<plot curves={[{fn:x=>x,$key:$value}]}/>',
        '<plot curves={[{points:[[0,0],[1,1]],$key:$value}]}/>',
        '<function_plot x={[-2,2]} fns={[{y:1,$key:$value}]}/>',
        '<line_chart $key={$value} points={[{label:"一",value:2}]}/>',
      ]) {
        final check = inspectGuga(s);
        expect(check.failed, isTrue, reason: s);
        expect(check.error.toString(), contains(key), reason: s);
      }
    }
    expect(
      inspectGuga('<plot curves={[{scatter:[[0,1]],dashed:true}]}/>').failed,
      isTrue,
    );
  });
  test('旧卡片逐项验证，拒绝无穷和错误类型', () {
    const header = GugaUiStartRecord(
      version: 1,
      root: 'a',
      state: {},
      computed: {},
    );
    for (final type in ['function_plot', 'line_chart']) {
      void check(Map<String, dynamic> spec) =>
          GugaUiStreamParser.validateNodeProps(
            'a',
            type,
            type == 'function_plot'
                ? {
                    'x': [-2, 2],
                    'fns': [
                      {'y': 1, ...spec},
                    ],
                  }
                : {
                    'points': [
                      {'label': 'A', 'value': 1},
                      {'label': 'B', 'value': 2},
                    ],
                    ...spec,
                  },
            header,
          );
      check({'width': 1.5, 'dashed': true});
      for (final bad in [
        {'width': double.infinity},
        {'width': 0},
        {'dashed': 1},
        {'dashed': null},
      ]) {
        expect(() => check(bad), throwsA(isA<GugaUiProtocolException>()));
      }
    }
  });
  test('只改一条线的样式算作修改，保留交互和其他系列', () {
    const source =
        '{@state n=1}<slider bind:value={n} min={1} max={3}/><plot curves={[{fn:x=>x*n,color:"blue"},x=>-x]}/>';
    final changed = inspectGuga(
      source.replaceFirst('color:"blue"', 'color:"blue",width:3,dashed:true'),
      editSource: source,
    );
    expect(changed.failed, isFalse);
    expect(changed.unchanged, isFalse);
    expect(changed.editFailure, isNull);
    expect(changed.editLosses, isEmpty);
    expect(changed.ignoredAttributes, isEmpty);
  });
  for (final b in Brightness.values) {
    testWidgets('窄屏大字减少动画，线和图例、读屏一致 $b', (t) async {
      final log = GugaLangDiagnostics();
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: b),
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(
                textScaler: TextScaler.linear(1.6),
                disableAnimations: true,
              ),
              child: SizedBox(
                width: 320,
                child: SingleChildScrollView(
                  child: GugaLangView('$plot$compat$chart', diagnostics: log),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(log.renderErrors, isEmpty);
      for (final label in [
        '函数，虚线，线宽 4',
        '记录，实线，线宽 1',
        '斜线，虚线，线宽 3.5',
        '折线，虚线，线宽 2',
      ]) {
        expect(
          find.bySemanticsLabel(RegExp(label), skipOffstage: false),
          findsOneWidget,
        );
      }
      final d =
          t
                  .widget<CustomPaint>(
                    find.byWidgetPredicate(
                      (w) => w is CustomPaint && w.painter is GugaFigurePainter,
                    ),
                  )
                  .painter
              as GugaFigurePainter;
      final keys = t
          .widgetList<GugaLineLegend>(find.byType(GugaLineLegend))
          .expand((l) => l.lines);
      expect(keys.map((l) => (l.style.width, l.style.dashed)), [
        (4, true),
        (1, false),
        (3.5, true),
        (2, true),
      ]);
      expect(
        d.strokes.singleWhere((s) => s.width == 4 && !s.fill).dashed,
        isTrue,
      );
      expect(d.strokes.where((s) => s.fill).every((s) => !s.dashed), isTrue);
      expect(d.strokes.where((s) => s.width == 1 && !s.fill), hasLength(2));
      expect(t.takeException(), isNull);
    });
  }
}
