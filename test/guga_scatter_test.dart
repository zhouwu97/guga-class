import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';

const sample =
    '<plot curves={[{scatter:[[-1,-1],[0,1],[1,3]],color:"green",label:"甲",trend:true},{scatter:[[2,1],[2,3]],color:"purple",label:"乙",trend:true},x=>x]}/>';
void main() {
  List curves(String source) =>
      GugaParser().parse(source).evaluate().nodes.single.props['curves']
          as List;
  test('散点与轨迹共轴，按各组数据拟合，横坐标相同不生成趋势线', () {
    final c = curves(sample);
    expect(c, hasLength(3));
    expect(c[0]['scatter'], hasLength(3));
    expect(c[0]['paths'], [
      [
        [-1, -1],
        [1, 3],
      ],
    ]);
    expect(c[1]['paths'], isEmpty);
    expect(c[2]['paths'], isNotEmpty);
    expect(
      curves('<plot curves={[{scatter:[[0,1],[1,2]]}]}/>').single['paths'],
      isEmpty,
    );
  });
  test('散点先拟合再裁剪，全量点决定直线，单点可见，可随状态重算', () {
    const source =
        '{@state x=2}<plot x={[0,1]} curves={[{scatter:[[0,0],[1,0],[2,x]],trend:true}]}/>';
    final r = GugaParser().parse(source).evaluate();
    for (final v in [2, 4]) {
      final s = r.update({'x': v}).nodes.single.props['curves'] as List;
      expect(s.single['scatter'], hasLength(2));
      final line = s.single['paths'].single as List;
      expect(line.first[1], closeTo(-v / 6, 1e-9));
      expect(line.last[1], closeTo(v / 3, 1e-9));
    }
    expect(inspectGuga('<plot curves={[{scatter:[[0,0]]}]}/>').failed, isFalse);
  });
  test('散点不接受伪造结果、非有限数、混合属性和空视区', () {
    for (final entry in [
      'scatter:[]',
      'scatter:[[0,0],[1]]',
      'scatter:[[1,1],[9,1/0]]',
      'scatter:[[0,0]],fn:x=>x',
      'scatter:[[1,1]],trend:[1,2]',
      'scatter:[[1,1]],fill:true',
      'scatter:[[9,9]]',
    ]) {
      expect(
        inspectGuga('<text>说明</text><plot curves={[{$entry}]}/>').failed,
        isTrue,
        reason: entry,
      );
    }
  });
  testWidgets('点按保留六位有效数字，图例和诊断说明全组拟合及范围外点数', (t) async {
    const summary = '另有 3 个点在坐标范围外';
    for (final trend in [true, false]) {
      final source =
          '<plot curves={[{scatter:[[0.1+0.2,1.23456789],[1,2],[8,3]],trend:$trend},{scatter:[[9,3],[8,2]]}]}/>';
      final note = trend ? '$summary，趋势线按全部数据计算' : summary;
      expect(inspectGuga(source).warnings, contains(note));
      final log = GugaLangDiagnostics();
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(body: GugaLangView(source, diagnostics: log)),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text(note), findsOneWidget);
      expect(log.warnings, contains(note));
      final plot = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is GugaFigurePainter,
      );
      final painter = t.widget<CustomPaint>(plot).painter! as GugaFigurePainter;
      await t.tapAt(
        t.getTopLeft(plot) +
            painter.scatter.first.centers.first *
                (t.getSize(plot).width / painter.viewBox.width),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('x = 0.3，y = 1.23457'), findsOneWidget);
    }
    expect(inspectGuga(sample).warnings, isEmpty);
    const clipped =
        '<plot curves={[x=>x,{scatter:[[7,1],[9,2]],trend:true}]}/>';
    await t.pumpWidget(
      const MaterialApp(home: Scaffold(body: GugaLangView(clipped))),
    );
    await t.pumpAndSettle();
    expect(find.text('另有 2 个点在坐标范围外'), findsOneWidget);
    expect(find.text('点按散点查看坐标'), findsNothing);
  });

  for (final mode in Brightness.values) {
    testWidgets('散点窄屏大字点按查值、切换和滚动 $mode', (t) async {
      Future<void> pump(String source) async {
        await t.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: mode),
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
                child: SizedBox(
                  width: 320,
                  child: SingleChildScrollView(
                    child: Column(
                      children: [
                        GugaLangView(source),
                        const SizedBox(height: 700),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }

      await pump(sample);
      final plot = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is GugaFigurePainter,
      );
      final painter = t.widget<CustomPaint>(plot).painter! as GugaFigurePainter;
      expect(painter.scatter, hasLength(2));
      expect(painter.scatter.first.color, isNot(painter.scatter.last.color));
      final area = painter.plotArea!;
      final scale = t.getSize(plot).width / painter.viewBox.width;
      Future<void> tap(double x, double y) async {
        await t.tapAt(
          t.getTopLeft(plot) +
              Offset(
                    area.center.dx + area.width * x / 10,
                    area.center.dy - area.height * y / 10,
                  ) *
                  scale,
        );
        await t.pumpAndSettle();
      }

      await tap(0, 1);
      expect(find.textContaining('甲 · x = 0，y = 1'), findsOneWidget);
      await tap(2, 3);
      expect(find.textContaining('乙 · x = 2，y = 3'), findsOneWidget);
      await pump(
        '<plot curves={[{scatter:Array.from({length:2000},(_,i)=>[i/500,i%5])}]}/>',
      );
      expect(find.textContaining('乙 ·'), findsNothing);
      expect(plot, findsOneWidget);
      expect(find.byType(GestureDetector).evaluate().length, lessThan(15));
      final start = t.getTopLeft(plot);
      await t.drag(plot, const Offset(0, -150));
      await t.pumpAndSettle();
      expect(t.getTopLeft(plot).dy, lessThan(start.dy));
      expect(t.takeException(), isNull);
    });
  }
}
