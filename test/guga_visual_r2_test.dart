import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/handbook.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/ai/generative_ui/renderer.dart';
import 'package:guga_schedule/features/ai/generative_ui/teaching.dart';

const _sequence = '''
<sequence actors={["浏览器","DNS","目标服务器"]} messages={[
 [0,1,"查询域名","blue"],[1,0,"返回地址","green"],[0,2,"请求资源","purple","发送请求"] ]}/>''';

const _route = '''
<list connector="arrow" marker="number">
  <list-item group="连接" tone="blue" title="解析" tag="本机">检查缓存</list-item>
  <list-item group="连接" tone="blue" title="查址">解析域名</list-item>
  <list-item group="传输" tone="orange" title="请求">获取资源</list-item>
</list>''';

Future<void> _show(
  WidgetTester t,
  String source, {
  bool dark = false,
  double scale = 1,
}) async {
  final report = inspectGuga(source);
  expect(report.failed, isFalse, reason: report.summary);
  expect(report.ignoredAttributes, isEmpty);
  final log = GugaLangDiagnostics(checkBounds: true);
  await t.pumpWidget(
    MaterialApp(
      theme: dark ? ThemeData.dark() : ThemeData.light(),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: SizedBox(
            width: 340,
            child: SingleChildScrollView(
              child: GugaLangView(source, diagnostics: log),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
  expect(log.warnings, isEmpty);
  expect(log.renderErrors, isEmpty);
  expect(find.text('图解暂时无法显示'), findsNothing);
  expect(find.text('组件数据不完整'), findsNothing);
}

void main() {
  testWidgets('R2 手册打卡示例勾选三项、取消及重置', (t) async {
    final src = gugaHandbook
        .split('### 打卡与重置')
        .last
        .split('```guga\n')[1]
        .split('```')
        .first;
    await _show(t, src);
    expect(find.text('完成 0/5 · 0%'), findsOneWidget);
    for (final label in ['阅读', '物理', '高数']) {
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }
    expect(find.text('完成 3/5 · 60%'), findsOneWidget);
    await t.tap(find.text('物理'));
    await t.pumpAndSettle();
    expect(find.text('完成 2/5 · 40%'), findsOneWidget);
    await t.tap(find.text('重置'));
    await t.pumpAndSettle();
    expect(find.text('完成 0/5 · 0%'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  test('R2 background 旧色块不得触发修订，含交互抽样', () {
    for (final src in [
      '<box background="blue" size={10}/>',
      '<box background="#2563eb" border={{color:"green"}}>条形</box>',
      '<card background="rgba(30,50,90,0.1)" border="purple">类别</card>',
      '''{@state n=0}<slider max={2} bind:value={n}/>
      <box background={n?"#3b82f6":"surface-secondary"}>{n}</box>''',
    ]) {
      final report = inspectGuga(src);
      expect(report.failed, isFalse, reason: '$src · ${report.summary}');
      if (src.contains('slider')) expect(report.samples, greaterThan(0));
    }
  });

  test('R2 策略覆盖主动配图、装饰边界和交互条件', () {
    for (final word in ['图能帮助理解', '交互', '参数', '操作', '首帧', '读数', 'guga-patch']) {
      expect(gugaAnswerStrategy, contains(word));
    }
    for (final word in [
      'tone',
      '每图至多四色',
      'sequence',
      'ranked',
      'target',
      '占比用 pie/donut',
      '量程',
      'checkbox',
      '重置',
    ]) {
      expect(gugaHandbook, contains(word));
    }
  });

  test('R2 颜色容错不掩盖时序、数据或图标错误', () {
    for (final e in {
      '<sequence actors={["甲"]} messages={[[0,1,"a"]]}/>': 'actors',
      '<sequence actors={["甲","乙"]} messages={[[0,2,"a"]]}/>': 'messages',
      '<sequence actors={["甲","乙"]} messages={[[1,1,"a"]]}/>': 'messages',
      '<sequence actors={["甲","乙"]} messages={[[0,1,""]]}/>': 'messages',
      '<sequence actors={["甲","乙"]} messages={[]}/>': 'messages',
      '<progress value={40} target={101}/>': 'target',
      '<progress value={40} target={60} before={30}/>': 'target',
      '<bar_chart ranked="true" series={[]}/>': 'ranked',
      '<list-item tone="pink" icon="wrong"/>': '图标',
    }.entries) {
      expect(
        inspectGuga(e.key).error?.message,
        contains(e.value),
        reason: e.key,
      );
    }
    final r = inspectGuga(_sequence);
    expect(
      r.anchors.keys,
      containsAll([startsWith('actors '), startsWith('messages ')]),
    );
  });

  for (final dark in [false, true]) {
    testWidgets('R2 类别浅底细边与文字对比度 $dark', (t) async {
      await _show(t, '''
      <card tone="blue" title="网络">流程</card>
      <box tone="orange">传输</box>
      <grid><grid-item tone="purple">加密</grid-item><grid-item tone="green">已完成</grid-item></grid>
      <title tag="正常网络" tone="green">资源传输</title>''', dark: dark);
      for (final e in {
        '网络': 'blue',
        '传输': 'orange',
        '加密': 'purple',
        '已完成': 'green',
        '正常网络': 'green',
      }.entries) {
        final txt = find.text(e.key);
        final boxes = t.widgetList<Container>(
          find.ancestor(of: txt, matching: find.byType(Container)),
        );
        final color = gugaSeriesColor(e.value, dark: dark);
        final d = boxes
            .map((b) => b.decoration)
            .whereType<BoxDecoration>()
            .firstWhere((d) => d.color?.withValues(alpha: 1) == color);
        expect(d.color!.a, inInclusiveRange(.08, .12));
        if (e.key != '正常网络') {
          final line = (d.border! as Border).top;
          expect(line.width, 1);
          expect(line.color.withValues(alpha: 1), color);
        }
        final bg = Color.alphaBlend(
          d.color!,
          gugaCellFill(dark),
        ).computeLuminance();
        final ink = t.renderObject<RenderParagraph>(txt).text.style!.color!;
        final fg = ink.computeLuminance();
        expect(
          (fg > bg ? (fg + .05) / (bg + .05) : (bg + .05) / (fg + .05)),
          greaterThanOrEqualTo(4.5),
        );
      }
    });
    testWidgets('R2 340 宽大字体，长标签、时序、分组、图标和图例不截断 $dark', (t) async {
      const long = '大学物理 70 → 78，完成两轮专题练习并订正错误';
      for (final s in [
        '<bar_chart series={[{label:"C++ 65→90",value:25},{label:"$long",value:8}]}/>',
        '<bar_chart ranked unit="分" series={[{label:"$long",value:25}]}/>',
        '<donut_chart percent center={20} unit="h" centerLabel="每周学习" series={[{label:"$long",value:13,color:"blue"},{label:"英语",value:7,color:"green"}]}/>',
        _sequence.replaceFirst('查询域名', long).replaceFirst('DNS', '递归查询服务器'),
        _route.replaceFirst('解析"', '$long"').replaceFirst('本机', '这是较长的标签'),
        '<list connector="divider"><list-item icon="brain" tone="gray" label="1943—1970年代初" title="$long">说明</list-item></list>',
        '<card><title tag="需要重新建立连接" tone="red">$long</title></card>',
      ]) {
        await _show(t, s, dark: dark, scale: 1.4);
        final labels = find.textContaining(long, skipOffstage: false);
        expect(labels, findsWidgets);
        for (final el in labels.evaluate()) {
          final p = el.findRenderObject()! as RenderParagraph;
          expect(p.didExceedMaxLines, isFalse, reason: s);
        }
      }
    });
  }

  testWidgets('R2 路线连续分组与编号，图标和记忆卡保持同色', (t) async {
    await _show(t, '''$_route
    <list connector="divider">
      <list-item icon="brain" label="1943" tone="gray" title="理论">推理</list-item>
      <list-item label="HTTP/2" tone="blue" title="复用">并发请求</list-item>
    </list>''');
    expect(find.text('连\n接'), findsOneWidget);
    expect(find.text('传\n输'), findsOneWidget);
    expect(find.text('01'), findsOneWidget);
    expect(find.text('03'), findsOneWidget);
    expect(
      t.getCenter(find.text('连\n接')).dy,
      inInclusiveRange(
        t.getCenter(find.text('解析')).dy,
        t.getCenter(find.text('查址')).dy,
      ),
    );
    final label = t.widget<Text>(find.text('HTTP/2'));
    expect(label.style!.color, gugaTextColor('blue', dark: false));
    expect(label.style!.fontSize, greaterThan(15));
    expect(
      t.getBottomLeft(find.text('1943')).dy,
      lessThanOrEqualTo(t.getTopLeft(find.text('理论')).dy),
    );
  });

  testWidgets('R2 sequence 消息箭头两端对齐实际生命线且方向正确', (t) async {
    await _show(t, _sequence);
    final lanes = [
      for (final s in ['浏览器', 'DNS', '目标服务器']) t.getCenter(find.text(s)).dx,
    ];
    final arrows = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is GugaMessagePainter,
    );
    expect(arrows, findsNWidgets(3));
    for (final (i, pair) in [(0, 1), (1, 0), (0, 2)].indexed) {
      final finder = arrows.at(i);
      final painter =
          t.widget<CustomPaint>(finder).painter! as GugaMessagePainter;
      final (start, end) = painter.endpoints(t.getSize(finder));
      final base = t.getTopLeft(finder).dx;
      expect(
        start.dx + base,
        closeTo(lanes[pair.$1], .1),
        reason: 'message $i source',
      );
      expect(
        end.dx + base,
        closeTo(lanes[pair.$2], .1),
        reason: 'message $i destination',
      );
      expect(end.dy, greaterThanOrEqualTo(start.dy));
      final text = ['查询域名', '返回地址', '请求资源'][i];
      expect(
        t.getCenter(find.textContaining(text)).dx,
        closeTo((lanes[pair.$1] + lanes[pair.$2]) / 2, .1),
        reason: 'message $i label',
      );
    }
    await _show(
      t,
      '''
    <sequence actors={["甲","乙"]} messages={[[0,1,"较长的消息需要换行且不穿过两端的生命线"]]}/>''',
      scale: 1.4,
    );
    final long = find.textContaining('较长的消息');
    expect(t.getTopLeft(long).dx, greaterThan(t.getCenter(find.text('甲')).dx));
    expect(t.getTopRight(long).dx, lessThan(t.getCenter(find.text('乙')).dx));
  });

  testWidgets('R2 排名降序、并列第一、变化量和默认量程', (t) async {
    await _show(
      t,
      '''<bar_chart ranked unit="分" series={[{label:"英语",value:5},{label:"高数",value:25},{label:"C++",value:25}]}/>''',
    );
    expect(
      t.getTopLeft(find.text('高数')).dy,
      lessThan(t.getTopLeft(find.text('英语')).dy),
    );
    expect(find.text('1'), findsNWidgets(2));
    expect(find.text('3'), findsOneWidget);
    expect(find.text('+25 分'), findsNWidgets(2));
    final tracks = t
        .widgetList<AnimatedFractionallySizedBox>(
          find.byType(AnimatedFractionallySizedBox),
        )
        .toList();
    expect(tracks.map((v) => v.widthFactor), [1, 1, .2]);
    expect(
      (tracks.first.child! as Container).color!.a,
      greaterThan((tracks.last.child! as Container).color!.a),
    );
    await _show(
      t,
      '<bar_chart series={[{label:"起始动能",value:4},{label:"当前动能",value:4}]}/>',
    );
    expect(
      t
          .widgetList<AnimatedFractionallySizedBox>(
            find.byType(AnimatedFractionallySizedBox),
          )
          .map((v) => v.widthFactor),
      [1, 1],
    );
  });

  testWidgets('R2 目标增量与环形图按各自分母实时联动', (t) async {
    await _show(t, '''{@state v=7}
    <progress value={v} target={9} max={10}/>
    <donut_chart percent center={20} unit="h" series={[{label:"物理",value:v,color:"orange"},{label:"英语",value:20-v,color:"blue"}]}/>
    <button onClick={()=>v=8}>调整</button>''');
    expect(find.text('7 → 9'), findsOneWidget);
    expect(find.text('35%'), findsOneWidget);
    expect(find.text('65%'), findsOneWidget);
    expect(find.text('20h'), findsOneWidget);
    final tracks = t
        .widgetList<LinearProgressIndicator>(
          find.byType(LinearProgressIndicator),
        )
        .toList();
    expect(tracks.map((w) => w.value), [.9, .7]);
    expect(tracks.first.color!.a, lessThan(tracks.last.color!.a));
    await t.tap(find.text('调整'));
    await t.pumpAndSettle();
    expect(find.text('8 → 9'), findsOneWidget);
    expect(find.text('40%'), findsOneWidget);
  });
}
