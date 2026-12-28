import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/handbook.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';

import 'trace_samples_v1.dart';

Future<void> _show(
  WidgetTester t,
  GugaLangView figure, {
  double scale = 1,
  Brightness brightness = Brightness.light,
  bool reduced = true,
}) async {
  await t.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(
            disableAnimations: reduced,
            textScaler: TextScaler.linear(scale),
          ),
          child: SingleChildScrollView(
            child: SizedBox(width: 320, child: figure),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
  expect(find.text('图解暂时无法显示'), findsNothing);
  expect(figure.diagnostics?.renderErrors ?? [], isEmpty);
}

void _expectReading(String series, String value) {
  final row = find
      .ancestor(of: find.text(series), matching: find.byType(Row))
      .first;
  expect(find.descendant(of: row, matching: find.text(value)), findsOneWidget);
}

void main() {
  testWidgets('旧记录增加一列隐藏标记不改变可见图表、读屏或导出像素', (t) async {
    Future<List<int>> render(Map<String, Object> row) async {
      final source = '<chart data={[${jsonEncode(row)}]} $chartFields/>';
      final edge = GlobalKey();
      final area = RepaintBoundary(
        key: edge,
        child: Semantics(
          container: true,
          child: SizedBox(width: 288, child: GugaLangView(source)),
        ),
      );
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(body: SingleChildScrollView(child: area)),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('图解暂时无法显示'), findsNothing);
      final boundary =
          edge.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      expect(boundary.size.height, greaterThan(100));
      final spoken = t.getSemantics(find.byKey(edge)).toStringDeep();
      expect(spoken, isNot(contains(hiddenColumn)));
      expect(spoken, isNot(contains(hiddenValue)));
      return (await t.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          return bytes!.buffer.asUint8List();
        } finally {
          image.dispose();
        }
      }))!;
    }

    final plain = await render(visibleRow);
    expect(await render(syntheticRow), orderedEquals(plain));
  });

  test('工具表保留同名行、空白缺值与小数，按指定顺序取列', () {
    final chart = GugaChartData.read({
      'data': [
        {'月': '五月', '甲': ' -1.5 ', '乙': 4},
        {'月': '五月', '乙': '  '},
        {'甲': '0', '乙': '1e2'},
      ],
      'series': [
        {'key': '乙', 'label': '第二组'},
        '甲',
      ],
      'x': '月',
      'stacked': true,
    });
    expect(chart.labels, ['五月', '五月', '第 3 行']);
    expect(chart.stacked, isTrue);
    expect(chart.series.first.label, '第二组');
    expect(chart.series.first.values, [4, null, 100]);
    expect(chart.series.last.values, [-1.5, null, 0]);
    final numeric = GugaChartData.read({
      'data': [
        {'年': 2026, '人数': '31'},
        {'年': 2027, '人数': ' '},
      ],
    });
    expect(numeric.labels, ['2026', '2027']);
    expect(numeric.axisLabel, '年');
    expect(numeric.series.single.values, [31, null]);
  });

  test('无效输入说明出错字段，缺数不当零，限制图型、点数与系列数', () {
    void bad(Map<String, Object?> props, String field) {
      expect(
        () => GugaChartData.read(props),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            '字段',
            contains(field),
          ),
        ),
        reason: '$props',
      );
    }

    bad({'data': []}, 'data');
    bad({
      'data': [{}],
    }, 'data');
    bad({
      'data': {'甲': null},
    }, '数值');
    bad({
      'data': {'甲': 'NaN'},
    }, 'data.甲');
    bad({
      'data': [
        {'甲': 3},
      ],
      'x': '缺失',
    }, 'x');
    bad({'type': 'scatter'}, 'plot');
    bad({
      'labels': ['甲'],
      'series': [
        {'values': []},
      ],
    }, 'values');
    bad({
      'data': {'a': 3},
      'y': [1, 1],
    }, 'y');
    bad({
      'data': {'a': -1},
      'type': 'pie',
    }, '负数');
    bad({
      'data': {'a': 0},
      'type': 'donut',
    }, '大于零');
    bad({
      'data': {'a': 1e308, 'b': 1e308},
      'type': 'donut',
    }, '合计');
    bad({
      'data': {'a': 1, 'b': null, 'c': 3},
      'type': 'radar',
    }, '缺数');
    bad({
      'series': List.filled(6, {
        'values': [3],
      }),
      'labels': ['甲'],
    }, '5');
    final long = List.generate(61, (i) => {'月': i, '量': i});
    bad({'data': long}, '60');
    expect(
      GugaChartData.read({'data': long, 'type': 'line'}).labels,
      hasLength(61),
    );
    bad({'type': 'line', 'data': List.filled(401, long.first)}, '400');
    expect(inspectGuga('<chart data={{甲:"错"}}/>').summary, contains('data.甲'));
  });

  test('饼图按正值排序，只合并超出六块的小项，同值保留原顺序', () {
    final chart = GugaChartData.read({
      'data': {
        '甲': 2,
        '乙': 9,
        '丙': 6,
        '丁': 2,
        '戊': 0,
        '己': 3,
        '庚': 5,
        '辛': 7,
        '壬': 1,
      },
      'type': 'pie',
    });
    expect(chart.labels, ['乙', '辛', '丙', '庚', '己', '其他 3 项']);
    expect(chart.series.single.values, [9, 7, 6, 5, 3, 5]);
    expect(
      GugaChartData.read({
        'type': 'donut',
        'data': {'甲': 1, '乙': 2, '丙': 3, '丁': 4, '戊': 5, '己': 6},
      }).labels.first,
      '甲',
    );
  });

  testWidgets('手册成品图的数据表保留横轴列名，月份带单位', (t) async {
    final source = RegExp(
      r'```guga\n([\s\S]*?)\n```',
    ).firstMatch(gugaHandbookWithoutExamples)![1]!;
    await _show(t, GugaLangView(source));
    await t.tap(find.bySemanticsLabel('看表格'));
    await t.pumpAndSettle();
    for (final label in ['月份', '9月', '10月', '11月']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(t.getTopLeft(find.text('月份')).dx, t.getTopLeft(find.text('9月')).dx);
  });

  testWidgets('点按和拖动逐行读数，切换图型与数据表时保留缺数和单位', (t) async {
    const source = '''
{@state kind="bar"}
<chart type={kind} title="比较" labels={["甲","乙","丙"]} unit="件" series={[{label:"销量",values:[2,3,-5]},{label:"退货",values:[1,null,0]}]}/>
<segmented bind:value={kind} options={[{label:"柱状",value:"bar"},{label:"折线",value:"line"}]}/>
''';
    await _show(t, const GugaLangView(source), reduced: false);
    final bar = find.bySemanticsLabel(RegExp('柱状图 比较'));
    await t.tap(bar);
    await t.pumpAndSettle();
    _expectReading('销量', '3 件');
    _expectReading('退货', '—');
    await t.tap(find.text('折线'));
    await t.pumpAndSettle();
    await t.drag(find.bySemanticsLabel(RegExp('折线图 比较')), const Offset(126, 0));
    await t.pumpAndSettle();
    _expectReading('销量', '-5 件');
    await t.tap(find.bySemanticsLabel('看表格'));
    await t.pumpAndSettle();
    expect(find.text('—'), findsOneWidget);
    expect(find.text('-5'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('看图表'));
    await t.pumpAndSettle();
    _expectReading('销量', '-5 件');
  });

  testWidgets('深色窄屏与大字号可显示所有图型，包括负数、全零、单点和极端量级', (t) async {
    const cases = {
      '柱状图':
          'stacked labels={["标签很长很长","二"]} series={[{label:"一",values:[1,-2]},{label:"二",values:[3,-4]},{label:"三",values:[5,6]},{label:"四",values:[0,2]},{label:"五",values:[1,-1]}]}',
      '折线图': 'type="line" data={{单点:1e308}}',
      '面积图': 'type="area" y={[-9,-1]} data={{负:-8,负二:-2}}',
      '饼图': 'type="pie" data={{项目甲甲甲甲甲:1e200,项目乙:3e200}}',
      '环形图': 'type="donut" data={{项目甲:0.0001,项目乙:0.0002}}',
      '雷达图':
          'type="radar" labels={["数学","语文","英语"]} series={[{label:"一模",values:[7,8,9]},{label:"二模",values:[8,8,10]}]}',
    };
    for (final c in cases.entries) {
      await _show(
        t,
        GugaLangView(
          '<chart title="明细" ${c.value}/>',
          diagnostics: GugaLangDiagnostics(),
        ),
        scale: 2,
        brightness: Brightness.dark,
      );
      expect(find.bySemanticsLabel(RegExp('${c.key} 明细')), findsOneWidget);
    }
    for (final args in [
      'data={{零:0}}',
      'data={{极小:5e-324}}',
      'data={{大:1e308,小:-1e308}}',
      'type="line" data={{甲:1e16,乙:10000000000000002}}',
      'type="line" data={{甲:1,乙:null,丙:-2}}',
      'type="area" stacked labels={["一","二"]} series={[{values:[1,0]},{values:[2,3]}]}',
    ]) {
      await _show(
        t,
        GugaLangView('<chart $args/>', diagnostics: GugaLangDiagnostics()),
      );
      expect(find.bySemanticsLabel('看表格'), findsOneWidget);
    }
  });

  testWidgets('堆叠面积按正负分开，过零不穿过底层，缺口不填色且保留孤点', (t) async {
    final shot = GlobalKey();
    Future<({List<Offset> blue, List<Offset> orange})> draw(
      String lower,
      String upper,
    ) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: RepaintBoundary(
                key: shot,
                child: ColoredBox(
                  color: Colors.white,
                  child: GugaLangView(
                    '<chart type="area" stacked title="收支" labels={["甲","乙","丙"]} '
                    'series={[{label:"底层",values:[$lower]},{label:"新增",values:[$upper]}]}/>',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final area = t.getRect(find.bySemanticsLabel(RegExp('面积图 收支')));
      final target =
          shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final bounds = area.shift(-target.localToGlobal(Offset.zero));
      final blue = <Offset>[], orange = <Offset>[];
      await t.runAsync(() async {
        final image = await target.toImage();
        final pixels = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        // 只比较两层的相对位置，网格和文字为中性色，不计入色带。
        for (var y = bounds.top.ceil(); y < bounds.bottom.floor(); y++) {
          for (var x = bounds.left.ceil(); x < bounds.right.floor(); x++) {
            final p = 4 * (y * image.width + x);
            final diff = pixels.getUint8(p) - pixels.getUint8(p + 2);
            if (diff.abs() > 40) {
              (diff > 0 ? orange : blue).add(
                Offset(x.toDouble(), y.toDouble()),
              );
            }
          }
        }
        image.dispose();
      });
      return (blue: blue, orange: orange);
    }

    final mixed = await draw('4,4,4', '3,-3,3');
    expect(mixed.blue, isNotEmpty);
    expect(mixed.orange, isNotEmpty);
    final top = mixed.blue.first.dy, bottom = mixed.blue.last.dy;
    expect(mixed.orange.first.dy, lessThan(top));
    expect(mixed.orange.last.dy, greaterThan(bottom));
    expect(
      mixed.orange.where((p) => p.dy > top + 8 && p.dy < bottom - 8),
      isEmpty,
    );

    final negatives = await draw('-4,-4,-4', '-2,-3,-2');
    expect(negatives.orange.first.dy, greaterThan(negatives.blue.first.dy));
    expect(negatives.orange.last.dy, greaterThan(negatives.blue.last.dy));

    final gap = await draw('4,4,4', '3,null,3');
    expect(gap.orange, isNotEmpty);
    expect(gap.orange.where((p) => p.dx > 100 && p.dx < 250), isEmpty);
    expect(gap.blue.where((p) => p.dx > 100 && p.dx < 250), isNotEmpty);
    await t.tap(find.bySemanticsLabel(RegExp('面积图 收支')));
    await t.pump();
    _expectReading('新增', '—');
    _expectReading('底层', '4');
  });

  testWidgets('环图选中扇区显示占比，雷达按方向选轴', (t) async {
    await _show(
      t,
      const GugaLangView('<chart type="donut" data={{甲:3,乙:1}}/>'),
    );
    expect(find.text('合计'), findsOneWidget);
    await t.tap(find.text('乙'));
    await t.pumpAndSettle();
    expect(find.text('25%'), findsNWidgets(2));
    await _show(
      t,
      const GugaLangView('<chart type="radar" data={{高数:70,英语:90,物理:60}}/>'),
    );
    final radar = find.bySemanticsLabel(RegExp('雷达图'));
    await t.tapAt(t.getCenter(radar) - const Offset(0, 48));
    await t.pumpAndSettle();
    expect(find.text('高数'), findsOneWidget);
    _expectReading('数值', '70');
  });

  testWidgets('大表格可翻到末行', (t) async {
    await _show(
      t,
      const GugaLangView(
        '<chart type="line" data={Array.from({length:65},(_,i)=>({日:i+1,数:i+100}))}/>',
      ),
    );
    await t.tap(find.bySemanticsLabel('看表格'));
    await t.pumpAndSettle();
    expect(find.text('100'), findsOneWidget);
    for (var i = 0; i < 6; i++) {
      await t.ensureVisible(find.byTooltip('下一页'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('下一页'));
      await t.pumpAndSettle();
    }
    expect(find.text('164'), findsOneWidget);
    expect(find.text('100'), findsNothing);
    expect(
      t
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.chevron_right_rounded),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('400 行五组表格在两倍字号下按页展示，读屏可切表和返回', (t) async {
    await _show(
      t,
      const GugaLangView(
        '<chart type="line" data={Array.from({length:400},(_,i)=>({日:i+1,甲:i,乙:i,丙:i,丁:i,戊:i+1000}))}/>',
      ),
      scale: 2,
    );
    void activate(String label) {
      final button = find.bySemanticsLabel(label);
      expect(t.getSize(button).shortestSide, greaterThanOrEqualTo(44));
      final node = t.getSemantics(button);
      expect(node.getSemanticsData().hasAction(ui.SemanticsAction.tap), isTrue);
      node.owner!.performAction(node.id, ui.SemanticsAction.tap);
    }

    activate('看表格');
    await t.pumpAndSettle();
    expect(find.text('1–10 / 400'), findsOneWidget);
    expect(find.text('1009'), findsOneWidget);
    expect(find.text('1010'), findsNothing);
    expect(find.text('1399'), findsNothing);
    expect(t.getSize(find.byType(GugaLangView)).height, lessThan(720));
    activate('看图表');
    await t.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('折线图.*共 400 项')), findsOneWidget);
  });

  testWidgets('选中项和翻页随全屏打开，横看、切主题和返回后仍对应原行', (t) async {
    const view = GugaLangView(
      '<chart type="line" title="每日" data={Array.from({length:14},(_,i)=>({日:i+1,件:i+100}))}/>',
      tools: true,
    );
    await _show(t, view);
    final plot = find.bySemanticsLabel(RegExp('折线图 每日'));
    await t.tapAt(t.getCenter(plot) + const Offset(158, 0));
    await t.pumpAndSettle();
    _expectReading('件', '113');
    await _show(t, view, brightness: Brightness.dark, scale: 2);
    _expectReading('件', '113');
    await t.tap(find.bySemanticsLabel('看表格'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.byTooltip('下一页'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('下一页'));
    await t.pumpAndSettle();
    await t.tap(find.bySemanticsLabel('全屏查看图解'));
    await t.pumpAndSettle();
    expect(find.text('11–14 / 14'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('看图表'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('横着看'));
    await t.pumpAndSettle();
    _expectReading('件', '113');
    await t.tap(plot);
    await t.pumpAndSettle();
    expect(find.text('113'), findsNothing);
    await t.tap(find.byTooltip('关闭'));
    await t.pumpAndSettle();
    expect(find.text('11–14 / 14'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('看图表'));
    await t.pumpAndSettle();
    _expectReading('件', '113');
  });

  testWidgets('极小的正扇区不显示为零，点环心不会误选', (t) async {
    await _show(
      t,
      const GugaLangView('<chart type="donut" data={{大:999999,小:1}}/>'),
      scale: 2,
    );
    expect(find.text('<0.1%'), findsOneWidget);
    expect(find.text('>99.9%'), findsOneWidget);
    await t.tap(find.text('合计'));
    await t.pumpAndSettle();
    expect(find.text('合计'), findsOneWidget);
    await t.tap(find.text('小'));
    await t.pumpAndSettle();
    expect(find.text('<0.1%'), findsNWidgets(2));
  });

  testWidgets('长标题、单位与系列名不把读数挤出屏幕，日期标签同值可选', (t) async {
    final name = '日期期间统计' * 18, unit = '人次' * 28;
    await _show(
      t,
      GugaLangView(
        '<chart title="$name" type="line" unit="$unit" labels={["2026-12-25","2026-12-26","2026-12-27"]} series={[{label:"$name",values:[5,5,5]}]}/>',
      ),
      scale: 2,
    );
    final chart = find.bySemanticsLabel(RegExp('折线图'));
    await t.tapAt(t.getCenter(chart) + const Offset(158, 0));
    await t.pumpAndSettle();
    expect(find.text('2026-12-27'), findsOneWidget);
    _expectReading(name, '5 $unit');
    expect(t.getBottomLeft(chart).dy, lessThan(600));
    expect(t.takeException(), isNull);
  });

  testWidgets('流式前缀锁定图表，补完后原位解锁；减少动效时首帧可读', (t) async {
    const source =
        '{@const file_table=[{月:"五月",人数:24}]}<chart data={file_table}/>';
    await _show(
      t,
      const GugaLangView(
        source,
        streaming: true,
        incomplete: true,
        tools: true,
      ),
    );
    final chart = find.bySemanticsLabel(RegExp('柱状图'));
    final bounds = t.getRect(chart);
    await t.tap(chart, warnIfMissed: false);
    await t.tap(find.bySemanticsLabel('看表格'), warnIfMissed: false);
    await t.pump();
    expect(find.text('24'), findsNothing);
    expect(find.bySemanticsLabel('全屏查看图解'), findsNothing);
    await _show(
      t,
      const GugaLangView(
        '$source<text>后',
        streaming: true,
        incomplete: true,
        tools: true,
      ),
    );
    expect(t.getRect(chart), bounds);
    await _show(
      t,
      const GugaLangView(
        '$source<text>后文</text>',
        streaming: true,
        tools: true,
      ),
    );
    await t.tap(find.bySemanticsLabel('看表格'));
    await t.pump();
    expect(find.text('24'), findsOneWidget);
    await _show(t, const GugaLangView('$source<text>后文</text>', tools: true));
    expect(find.text('24'), findsOneWidget);
    expect(find.bySemanticsLabel('全屏查看图解'), findsOneWidget);
  });
}
