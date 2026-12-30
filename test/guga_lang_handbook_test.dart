import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/handbook.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/ai/generative_ui/renderer.dart';
import 'package:guga_schedule/features/ai/generative_ui/teaching.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

const box =
    'gap={3} padding={2} width="90%" height={95} size={100} minHeight={44} background="surface-secondary" radius="lg" border clip';
const flow = '$box align="center" justify="center"';
const type =
    'value="A" size="md" weight="bold" color="success" textAlign="center" tabularNums';
const paint =
    'color="default" fill="currentColor" stroke="#123456" strokeWidth={1} fillOpacity={0.4} strokeOpacity={0.8} opacity={0.9} strokeDasharray="3 2" strokeLinecap="round" strokeLinejoin="round"';
const ends = 'markerStart="url(#tip)" markerEnd="url(#tip)"';
const shape = '$paint $ends transform="translate(1 1)"';
const font =
    'fontSize={11} fontWeight={600} textAnchor="middle" dominantBaseline="central"';
const xy = 'x={10} y={18} dx={1} dy={2}';
const line = 'x1={2} y1={4} x2={22} y2={24}';
const numeric = 'min={0} max={5} step={1} unit="m"';
const series =
    'series={[{label:"A",value:1,color:"#3b82f6"},{label:"B",value:2,color:"rgba(3,80,36,0.5)"},{label:"C",value:3,color:"warning"}]}';
const samples = [
  '<button ask>换个例子？</button>',
  '''
<chart title="两店月销量" type="bar" data={[{月:"九",甲:3,乙:4},{月:"十",甲:5,乙:9}]} x="月" series={["甲","乙"]} stacked y={[0,15]} digits={0} unit="件" height={155}/>
<chart type="line" labels={["周一","周二"]} series={[{label:"步数",values:[3520,7640]}]}/>
<carousel gap={6} itemWidth={148}>
<image src="https://example.org/a.png" alt="春景" ratio={1.5}/>
<image src="https://example.org/b.png" alt="夏景"/>
</carousel>
''',
  '''
{@state n=20,d="2026-01-01"}
<input label="练习时长" type="number" placeholder="请输入" bind:value={n} unit="分钟"/>
<date label="起始日" min="2026-01-01" max="2026-11-30" bind:value={d}/>
<input label="补充" value={n} type="number" onChange={v=>n=v}/>
<date label="截止日" value={d} onChange={v=>d=v}/>
<timer label="专注" minutes={n} seconds={30}/>
''',
  '''
<card tone="green"><title tag="通过" tone="green">结果</title><box tone="purple">摘要</box></card>
<grid><grid-item tone="blue">TCP</grid-item></grid>
<list connector="arrow" marker="number"><list-item group="连接" title="请求" tone="orange">获取资源</list-item></list>
<list connector="divider"><list-item label="1943" icon="brain" tone="gray" title="理论">起步</list-item></list>
<sequence actors={["甲","乙"]} messages={[[0,1,"请求","blue","发出"],[1,0,"应答"]]}/>
<bar_chart ranked series={[{label:"甲",value:5}]}/>
<progress value={70} target={85}/>
<donut_chart percent center={6} $series/>
''',
  '''
<grid><grid-item icon="cpu" title="模型适配">能力与超时</grid-item><grid-item icon="globe">联网</grid-item></grid>
<list connector="divider"><list-item label="v2" current title="检查" tag="本机">说明</list-item></list>
<list connector="arrow"><text>输入</text><list-item>核对</list-item></list>
<progress label="覆盖率" before={70} value={85} showMax={false}/>
<callout inline tone="success" value="已完成"/>
<bar_chart labels={["甲","乙"]} series={[{label:"旧",values:[1,2]},{label:"新",values:[2,3]}]}/>
''',
  '''
<plot x={[-2,2]} y={[-3,3]} curves={[x=>x*x,{points:[[-2,1],[2,1]],fill:true}]} marks={[[1,1,"P"]]} guides={{x:[0],y:[0]}} span={[-1,1,"范围"]}/>
<plane points={{A:[0,0],B:[4,0],C:[4,3]}} segments={[["A","B","blue"]]} polygons={[["A","B","C"]]} circles={[["A",1]]} angles={[["A","B","C"]]} lengths={[["A","C","purple"]]} vectors={[["A","C"]]} tones={{C:"green"}}/>
<tiles values={[[1,2]]} matrix highlight={[1]} pointer={0}/>
<tiles values={[[1,1,2,"?"]]} index arcs from={[0,1]} result={2} focus={2} pending={[3]} tones={{1:"teal"}}/>
<network nodes={["A","B"]} edges={[[0,1]]} tree directed highlight={[0]} pointer={1}/>
<network nodes={["A","B","C"]} edges={[[0,1,"blue"],[1,2]]} from={[0]} result={1} focus={2} pending={[2]} tones={{0:"red"}}/>
''',
  '''
<card title="标题" subtitle="说明" $flow>A</card>
<box $flow>A</box>
<row $flow wrap>A</row>
<col $flow wrap>A</col>
<column $flow wrap>A</column>
<grid gap={3} padding={2} width="90%" height={130} size={135} minHeight={44} background="surface-secondary" radius="lg" border clip columns={2}><grid-item $flow>A</grid-item></grid>
<tabs labels={["A","B"]}><text>A</text><text>B</text></tabs>
<divider color="secondary" height={6}/>
<text $type subtitle="说明" tag="标签" style="heading"/>
<title $type/><caption $type/>
<row><icon name="check" size={18} color="danger"/><spacer size={4} flex={2}/><text flex={1}>A</text></row>
<list marker="number" connector="solid" gap={4}><list-item marker="dot" gap={3}>A</list-item><list-item>B</list-item></list>
<math value="a+b" block/>
''',
  '''
{@state x=1}{@state s="A"}{@state b=false}
<button variant="outline" label="A" color="success" block disabled={false} onClick={()=>x=2}/>
<slider label="A" $numeric bind:value={x} marks={[{value:1,label:"A"}]}/>
<stepper label="B" $numeric bind:value={x}/>
<segmented label="C" options={["A","B"]} bind:value={s}/>
<select label="D" options={["A","B"]} bind:value={s}/>
<checkbox label="E" bind:value={b}/>
<slider value={x} onChange={v=>x=v}/>
<stepper value={x} onChange={v=>x=v}/>
<segmented value={s} options={["A","B"]} onChange={v=>s=v}/>
<select value={s} options={["A","B"]} onChange={v=>s=v}/>
<checkbox value={b} onChange={v=>b=v}/>
''',
  '''
<metric label="A" value={4} digits={2} trimZeros unit="m" accent color="#123456"/>
<progress label="B" value={1} max={4} unit="m" digits={1} color="rgba(31,50,81,0.4)"/>
<callout title="A" value="B" tone="success"/>
<table caption="A" columns={["X","Y"]} rows={[[1,2]]}/>
<donut_chart center={6} centerLabel="A" digits={0} unit="m" $series/>
<bar_chart title="B" digits={2} unit="m" $series scale="fixed" max={6}/>
<line_chart title="C" width={3} dashed={true} digits={1} unit="m" color="#3b82f6" points={[{label:"X",value:1},{label:"Y",value:2}]}/>
<code lang="dart" source="var x=1;" highlight={[1]}/>
<cells items={[1,2]} states={["cur","skip"]} captions={["A","B"]} arcs={[{from:0,to:1,color:"success"}]} marks={[{at:1,label:"B",color:"#123"}]} range={{from:0,to:1,color:"rgba(22,44,66,0.8)"}} size="s" indexFrom={1}/>
<cells items={["A","B","C"]} parents={[-1,0,0]}/>
<matrix values={[[1,2]]} rowLabels={["A"]} columnLabels={["B","C"]} marks={[{row:0,column:1,state:"current"}]}/>
<timeline from="2026-01-01" to="2026-01-07" examIds={["a"]}/>
<week_grid date="2026-01-01" changes={[]}/>
''',
  '''
<svg viewBox="0 0 80 60" width="80%" height={200} $paint $ends $font>
<defs><marker id="tip" viewBox="0 0 8 8" refX={8} refY={4} markerWidth={4} markerHeight={4} orient="auto" $paint><path d="M0 0 L8 4 L0 8 Z"/></marker></defs>
<g $shape $font>
<rect x={1} y={3} width={30} height={20} rx={4} ry={5} $shape/>
<circle cx={14} cy={9} r={4} $shape/>
<ellipse cx={20} cy={10} rx={6} ry={3} $shape/>
<line $line $shape/>
<polyline points="1,2 5,4 8,9" $shape/>
<polygon points="2,1 3,4 5,9" $shape/>
<path d="M0 0 L8 4 L0 8 Z" $shape/>
<arrow $line label="A" $shape $font $xy/>
<arrow from={[3,4]} to={[13,14]}/>
<label value="Y" $xy $shape $font/><label text="X" at={[3,4]}/>
<text $xy $shape $font>文字</text>
</g></svg>
''',
];

Future<void> render(WidgetTester t, String source) async {
  final log = GugaLangDiagnostics();
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: GugaLangView(
            source,
            diagnostics: log,
            term: Workbook.initial().active,
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
  expect(log.warnings, isEmpty);
  expect(find.text('组件数据不完整'), findsNothing);
  expect(find.text('图解暂时无法显示'), findsNothing);
}

void main() {
  testWidgets('每个手册属性都有经过实际渲染的样例', (t) async {
    final seen = <String, Set<String>>{};
    for (final sample in samples) {
      await render(t, sample);
      for (final node in GugaParser().parse(sample).evaluate().allNodes) {
        (seen[node.type] ??= {}).addAll({
          ...node.props.keys,
          ...node.events.keys,
          if (node.boundState != null) 'bind:value',
        });
      }
    }
    expect(seen['text'], contains('flex'));
    for (final e in handbookProperties.entries) {
      expect(seen[e.key], containsAll(e.value), reason: e.key);
    }
  });
  testWidgets('原生读数默认去尾零，最多四位小数，显式 digits 仍保留', (t) async {
    await render(t, '''
<metric value={4}/><metric value={0.5}/><metric value={1/3}/>
<metric value={4} digits={2}/><progress value={1/3} max={4}/>
<bar_chart series={[{label:"A",value:3,color:"#3b82f6"}]}/>
''');
    for (final s in ['4', '0.5', '0.3333', '4.00', '0.3333 / 4', '3']) {
      expect(find.text(s, findRichText: true), findsOneWidget);
    }
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Container &&
            (w.color == const Color(0xff3b82f6) ||
                w.decoration is BoxDecoration &&
                    (w.decoration as BoxDecoration).color ==
                        const Color(0xff3b82f6)),
      ),
      findsWidgets,
    );
  });
  testWidgets('四类提示框有各自底色和标题强调色', (t) async {
    for (final e in const {
      'success': 'green',
      'warning': 'orange',
      'danger': 'red',
      'info': 'blue',
    }.entries) {
      await render(t, '<callout tone="${e.key}" title="A" value="B"/>');
      expect(
        t.widget<Text>(find.text('A')).style!.color,
        gugaTextColor(e.value, dark: false),
      );
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).color ==
                  gugaTint(e.value, dark: false),
        ),
        findsOneWidget,
      );
    }
  });
}
