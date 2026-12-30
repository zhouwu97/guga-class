import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/generative_ui/figure_context.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/handbook.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/render_probe.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/repair.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/reply_blocks.dart';
import 'package:guga_schedule/features/ai/generative_ui/svg_diagram.dart';
import 'package:guga_schedule/features/ai/generative_ui/svg_view.dart';
import 'package:guga_schedule/features/ai/process_step.dart';
import 'package:guga_schedule/features/ai/session.dart' show estimateTokens;

const _curves = '''
{@state a=0}
{@const reciprocal=x=>1/(x-a)}
<plot x={[-4,4]} y={[-3,3]} curves={[reciprocal,x=>Math.tan(x),{fn:x=>Math.sqrt(x),fill:true}]} marks={[[a,0,"P"]]} guides={{x:[a],y:[1]}}/>
<slider min={-1} max={1} step={0.25} bind:value={a}/>
''';

const _shape = '''
{@state h=3}
{@const pts={A:[0,0],B:[4,0],C:[4,h],D:[3.98,h]}}
<plane points={pts} segments={[["B","C"]]} polygons={[["A","B","C"]]}
 vectors={[["A","C"]]} circles={[["A",1]]} angles={[["A","B","C"]]} lengths={[["A","C"]]}/>
<slider min={2} max={6} step={1} bind:value={h}/>
''';

const _structures = '''
{@state k=0}
{@const data=[[1,2],[3,4]]}
<tiles values={data} highlight={[k]} pointer={k}/>
<tiles values={data} matrix highlight={[k]} pointer={k}/>
{@const names=["A","B","C","D"]}
<network tree nodes={names} edges={[[0,1],[0,2],[1,3]]} highlight={[k]} pointer={k}/>
<network directed nodes={names} edges={[[0,1],[1,2],[2,0],[1,3]]} highlight={[k]} pointer={k}/>
<stepper min={0} max={3} bind:value={k}/>
''';

GugaRenderProbe _probe(
  WidgetTester t, [
  double width = 320,
  ValueChanged<String>? onPlotWarning,
]) => GugaRenderProbe(
  view: t.view,
  width: width,
  onPlotWarning: onPlotWarning,
  theme: ThemeData.light(),
  media: MediaQueryData(size: Size(width, 800)),
);

Future<List<GugaFigurePainter>> _paint(
  WidgetTester t,
  String source,
  Map<String, Object?> state, {
  bool dark = false,
  GugaLangDiagnostics? log,
}) async {
  log ??= GugaLangDiagnostics(checkBounds: true);
  await t.pumpWidget(
    MaterialApp(
      theme: dark ? ThemeData.dark() : ThemeData.light(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: SizedBox(
            width: 310,
            child: GugaLangView(
              source,
              key: UniqueKey(),
              initialControls: state,
              diagnostics: log,
            ),
          ),
        ),
      ),
    ),
  );
  expect(log.current, isNotNull);
  expect(log.renderErrors, isEmpty);
  expect(t.takeException(), isNull);
  final drawings = t
      .widgetList<CustomPaint>(find.byType(CustomPaint))
      .map((w) => w.painter)
      .whereType<GugaFigurePainter>()
      .toList();
  expect(drawings, isNotEmpty);
  for (final d in drawings) {
    final view = Offset.zero & d.viewBox;
    for (final (i, label) in d.labels.indexed) {
      expect(view.contains(label.bounds.topLeft), isTrue);
      expect(view.contains(label.bounds.bottomRight), isTrue);
      for (final previous in d.labels.take(i)) {
        expect(
          previous.bounds.overlaps(label.bounds),
          isFalse,
          reason: '${previous.text} / ${label.text}',
        );
      }
    }
  }
  return drawings;
}

const _corner = '''
{@state p=0}
{@const yMin=Math.min(0,-p)}
<slider label="p" min={-3} max={3} step={0.5} bind:value={p}/>
<plot x={[-5,5]} y={[-4,6]} curves={[x=>Math.abs(x-p)-p]} marks={[[p,-p,"拐点"]]}/>
''';
const _peak = '''
{@state q=0}
<slider label="q" min={-2} max={2} step={0.5} bind:value={q}/>
<plot x={[-3,3]} y={[-3,5]} curves={[x=>Math.cos(x)+q]} marks={[[0,1+q,"最高点 / 纵轴交点"]]}/>
''';

Future<void> _delivery(
  WidgetTester t,
  String source, {
  int samples = 0,
  String? warning,
}) async {
  final run = AgentRun('public')..start();
  addTearDown(run.finish);
  final audit = GugaReplyAudit();
  var requests = 0;
  final body = '```guga\n$source\n```';
  final probe = _probe(t, 240, run.activity);
  final result = await t.runAsync(
    () => checkGugaReply(
      body,
      run: run,
      audit: audit,
      renderCheck: probe.check,
      active: () => true,
      plain: false,
      contextLimit: 32000,
      request: (_) async {
        requests++;
        return '';
      },
    ),
  );
  final report = audit.before.single;
  stdout.writeln(
    'R2 L1 ${report.summary}，离屏 ${run.layoutFrames} 帧，修订 $requests 次',
  );
  expect(report.failed, isFalse, reason: report.summary);
  expect(report.limited, isFalse);
  expect(report.samples, samples);
  expect(run.layoutFrames, samples + 1);
  expect(requests, 0);
  expect(result, body);
  if (warning != null) {
    expect(
      run.state.activities.where((s) => s.contains(warning)),
      hasLength(1),
    );
  }
}

// _paint 已逐对检查字框和 viewBox。再独立抽查标注是否压线、压点。
void _clearMarks(GugaFigurePainter d) {
  for (final l in d.labels) {
    if (l.text == 'x' || l.text == 'y' || num.tryParse(l.text) != null) {
      continue;
    }
    for (final dot in d.circles) {
      expect(
        l.bounds.inflate(dot.radius).contains(dot.center),
        isFalse,
        reason: l.text,
      );
    }
    for (final s in d.strokes.where((s) => !s.fill)) {
      final box = l.bounds.inflate(s.width / 2);
      for (var i = 1; i < s.points.length; i++) {
        final a = s.points[i - 1], b = s.points[i];
        final steps = math.max(1, (b - a).distance.ceil());
        for (var j = 0; j <= steps; j++) {
          if (box.contains(Offset.lerp(a, b, j / steps)!)) fail('${l.text} 压线');
        }
      }
    }
  }
}

void main() {
  for (final (start, end, step, lower, upper, count) in [
    ('0', '1e-7', '1e-8', '0', '1e-7', 10),
    ('-1e-12', '2.1e-12', '1e-12', '-1e-12', '2e-12', 3),
    ('1', '1.0000000001', '1e-11', '1', '1.0000000001', 10),
    ('0', '0.99999999995', '0.1', '0', '0.9', 9),
    ('-0.3', '0', '0.1', '-0.3', '0', 3),
    ('2e8', '2.14e8', '1e6', '200000000', '214000000', 14),
  ]) {
    testWidgets('滑杆量级 $step 保留首末档、非整除上限及联动读数', (t) async {
      final source =
          '{@state v=$start}'
          '<slider label="跨度" min={$start} max={$end} step={$step} unit="m" bind:value={v}/>'
          '<text>档位{Math.round((v-($start))/$step)}</text>';
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(width: 320, child: GugaLangView(source)),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final track = find.byType(Slider);
      expect(find.text('$lower m'), findsNWidgets(2));
      expect(find.text('$upper m'), findsOneWidget);
      expect(find.text('档位0'), findsOneWidget);
      await t.drag(track, const Offset(260, 0));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('$upper m'), findsNWidgets(2));
      expect(find.text('档位$count'), findsOneWidget);
      await t.drag(track, const Offset(-260, 0));
      await t.pumpAndSettle();
      expect(find.text('$lower m'), findsNWidgets(2));
      expect(find.text('档位0'), findsOneWidget);
    });
  }

  test('滑杆摘要与交互抽样的末档均精确落在零点', () {
    const source =
        '{@state v=-0.3}'
        '<slider label="位置" min={-0.3} max={0} step={0.1} bind:value={v}/>';
    final report = inspectGuga(source, frameLimit: 4);
    expect(report.frames.map((s) => s['v']), contains(0.0));
    expect(report.figure!.controls.values.single.spec, endsWith('-0.3–0'));
  });

  testWidgets('滑杆跨度超出有限数值范围时保留相邻内容，不提供虚构的档位', (t) async {
    const source =
        '{@state v=-1e308}'
        '<slider label="跨度" min={-1e308} max={1e308} step={1} bind:value={v}/>'
        '<text>其他内容</text>';
    await t.pumpWidget(
      const MaterialApp(home: Scaffold(body: GugaLangView(source))),
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.text('其他内容'), findsOneWidget);
    final slider = t.widget<Slider>(find.byType(Slider));
    expect(slider.min, slider.max);
  });

  testWidgets('滑杆两端标明可到达的上下限和单位，大字下保留当前值', (t) async {
    const source =
        '{@state amount=3.75}'
        '<slider label="观测时间" unit="min" min={-1.25} max={10.1} step={1.25} bind:value={amount}/>';
    for (final dark in [false, true]) {
      await t.pumpWidget(
        MaterialApp(
          theme: dark ? ThemeData.dark() : ThemeData.light(),
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
            child: Scaffold(
              body: SingleChildScrollView(
                child: SizedBox(
                  width: 244,
                  child: GugaLangView(source, key: UniqueKey()),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.byType(Slider), findsOneWidget);
      for (final bound in ['-1.25 min', '10 min']) {
        final caption = find.text(bound);
        expect(caption, findsOneWidget);
        expect(
          t.getCenter(caption).dy,
          greaterThan(t.getCenter(find.byType(Slider)).dy),
        );
      }
      expect(find.text('10.1 min'), findsNothing);
      expect(find.text('3.75 min'), findsOneWidget);
      final slider = t.widget<Slider>(find.byType(Slider));
      slider.onChanged!(slider.max);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('10 min'), findsNWidgets(2));
    }
  });

  testWidgets('横向区间随端点变化，标签和箭头留在刻度外', (t) async {
    for (final end in [-1.99, 0, 3, 6]) {
      final source =
          '<plot x={[-2,6]} y={[-8,8]} curves={[x=>x]} '
          'span={[-2,$end,"观测时段","green"]} marks={[[0,0,"交点"]]}/>';
      final d = (await _paint(t, source, {}, dark: end < 0)).single;
      final area = d.plotArea!;
      final title = d.labels.singleWhere((l) => l.text == '观测时段');
      expect(title.bounds.top, greaterThan(area.bottom));
      expect(title.bounds.left, greaterThanOrEqualTo(0));
      expect(title.bounds.right, lessThanOrEqualTo(d.viewBox.width));
      expect(title.bounds.bottom, lessThanOrEqualTo(d.viewBox.height));
      final line = d.strokes.singleWhere(
        (s) =>
            s.points.length == 2 &&
            s.points.first.dy > area.bottom &&
            s.points.last.dy == s.points.first.dy,
      );
      expect(line.points.first.dx, closeTo(area.left, .001));
      expect(
        line.points.last.dx,
        closeTo(area.left + area.width * (end + 2) / 8, .001),
      );
      expect(line.points.first.dy, lessThan(title.bounds.top));
      expect(t.takeException(), isNull);
    }
  });

  test('横向区间无效时拒绝，超出视窗或重合时不虚构距离', () {
    final parser = GugaParser();
    Object? span(String args) => parser
        .parse('<plot x={[0,5]} curves={[x=>x]} span={[$args]}/>')
        .evaluate()
        .nodes
        .single
        .props['span'];
    for (final args in [
      '0',
      '"甲",2',
      '1,3,""',
      '1,3,"两\\n行"',
      '0,3,"标签",false',
      '1,2,"x","blue",4',
    ]) {
      expect(() => span(args), throwsA(isA<GugaLangException>()), reason: args);
    }
    for (final args in ['-2,1', '3,3', '4,6']) {
      expect(span(args), isNull);
    }
    expect(span('3,1'), [1, 3]);
  });

  testWidgets('图解追问只引用屏幕上的指标精度，非整除数也能保留原件', (t) async {
    const source = '''<card title="混合比例">
<plot curves={[x=>5*x/7]}/>
<metric label="用量" value={5/7} digits={3} unit="克"/>
<metric label="剩余" value={-1/6} unit="升"/>
<metric label="单价" value={5/4} digits={3} unit="元"/>
<metric label="长度" value={3/2} digits={3} trimZeros={true} unit="米"/>
</card>''';
    final row = {
      'role': 'assistant',
      'content': '```guga\n$source\n```',
      'uiLanguage': 'v2',
    };
    final figure = HistoryFigure.inMessage(row).single;
    await _paint(t, source, {});
    final shown = t
        .widgetList<Text>(find.byType(Text))
        .map((text) => text.data ?? text.textSpan?.toPlainText() ?? '')
        .join(' ');
    final safe = figure.checkedSummary();
    expect(safe, isNotNull);
    for (final reading in ['0.714', '-0.1667', '1.250', '1.5']) {
      expect(shown, contains(reading));
      expect(safe, contains(reading));
    }
    expect(safe, contains('用量 0.714克'));
    expect(safe, contains('长度 1.5米'));
    expect(safe, isNot(contains('714285714')));
    expect(figure.checkedSummary(permits: (_) => false), isNull);
  });

  group('ag-keep 单图交付', () {
    const source =
        '{@state a=1}\n  <slider label="振幅" min={1} max={4} bind:value={a}/>\n'
        '<metric value={a}/>  \n';
    const original = '```guga\n$source```';
    const bad = '```guga\n<unknown/>\n```';
    const changed = '```guga\n<text>新图</text>\n```';
    const overflow =
        '<box height={6}><plane points={{A:[0,0],B:[1,0]}} lengths={[["A","B"]]}/></box>\n';
    const sample =
        '```guga\n{@state x=1}<slider min={0} max={4} bind:value={x}/>'
        '<metric value={2/x}/>\n```';

    Future<(String, GugaReplyAudit, AgentRun)> check(
      WidgetTester t,
      String body, {
      String? edit = source,
      String repair = '',
      GugaFrameCheck? render,
    }) async {
      final run = AgentRun('local')..start();
      addTearDown(run.finish);
      final audit = GugaReplyAudit();
      final probe = _probe(t);
      final result = await t.runAsync(
        () => checkGugaReply(
          body,
          editSource: edit,
          run: run,
          audit: audit,
          renderCheck: render ?? probe.check,
          active: () => true,
          plain: false,
          contextLimit: 32000,
          request: (_) async {
            run.budget.model(repair: true);
            return repair;
          },
        ),
      );
      return (result!, audit, run);
    }

    testWidgets('等价图通过绘制检查后提示图没有变化，不按正文猜测修改结果', (t) async {
      for (final lead in ['', '已经改好。\n', '原图已经符合要求。\n']) {
        final (body, audit, run) = await check(t, '$lead$original');
        expect(body.trimRight(), '$lead$original');
        expect(body, isNot(contains('没有画成功')));
        expect(audit.accepted, isEmpty);
        expect(run.budget.repairRequests, 0);
        expect(run.state.activities, contains('图解 1 · 图没有变化，已保留原图'));
        expect(run.state.processSteps.last.status, StepStatus.done);
      }
    });

    testWidgets('结构等价的新稿绘制失败时仍提示失败', (t) async {
      final draft = original.replaceFirst('min={1}', 'min={1.0}');
      final (body, audit, run) = await check(
        t,
        draft,
        render: (code, _) => code == source ? null : '无法绘制',
      );
      expect(audit.before.single.unchanged, isTrue);
      expect(body.trimRight(), original);
      expect(run.state.processSteps.last.status, StepStatus.failed);
      expect(run.budget.repairRequests, 0);
    });

    for (final (name, draft, stage, requests) in [
      ('语法错误', bad, '解析', 1),
      ('重复属性', '```guga\n<text value="甲" value="乙"/>\n```', '解析', 1),
      ('首次求值失败', '```guga\n<text>{null.x}</text>\n```', '首次求值', 1),
      ('首帧渲染失败', '```guga\n$overflow```', '布局或绘制', 1),
      ('交互抽样失败', sample, '运行抽样', 1),
      ('内容无变化', original, '原件对照', 0),
      ('夹带业务协议', '$changed\n```json\n{"courses":[]}\n```', '原件对照', 0),
      ('引入本机数据', '```guga\n<timeline/>\n```', '原件对照', 0),
      ('围栏未闭合', '```guga\n<text>新图</text>', '围栏', 1),
    ]) {
      testWidgets('$name 时逐字交付原件，只记一次降级', (t) async {
        final (body, audit, run) = await check(t, draft);
        expect(audit.before.single.stage, stage);
        expect(audit.before.single.failed, isTrue);
        expect(audit.before.single.editFailure != null, stage == '原件对照');
        expect(run.budget.repairRequests, requests);
        final same = draft == original;
        expect(audit.before.single.unchanged, same);
        expect(body.trimRight(), original);
        expect(replyBlocks(body).single.source, source);
        expect(audit.delivered.keys.single, original);
        final summary = audit.delivered[original]!;
        expect(summary.controls, inspectGuga(source).figure!.controls);
        expect(summary.values, {'a': 1});
        expect(audit.accepted, isEmpty);
        expect((audit.degraded, audit.failed), (1, 0));
        expect((run.repaired, run.degraded, run.failedDelivery), (0, 1, 0));
        final status = same ? '图没有变化，已保留原图' : '修改未成功，已保留原图';
        expect(run.state.activities, contains('图解 1 · $status'));
        final step = run.state.processSteps.singleWhere(
          (s) => s.summary == status,
        );
        expect(step.status, same ? StepStatus.done : StepStatus.failed);
      });
    }

    testWidgets('改图成功保留移除控件的说明，不凭说明发起修复或添加失败卡', (t) async {
      const draft = '已修改原图：移除调节滑块\n$changed';
      final (body, audit, run) = await check(t, draft);
      expect(body, draft);
      expect(audit.delivered.keys.single, changed);
      expect(
        (run.budget.repairRequests, run.degraded, run.failedDelivery),
        (0, 0, 0),
      );
    });

    testWidgets('改图失败保留原件与前后正文，不再追加失败卡', (t) async {
      const intro = '已修改原图。拖动“振幅”滑块。';
      final (body, audit, _) = await check(t, '$intro\n$bad\n点击按钮。');
      expect(body, '$intro\n$original\n点击按钮。');
      expect(audit.degraded, 1);
    });

    testWidgets('正文所指操作不撤销已通过原图结构核对的候选', (t) async {
      const intro = '拖动“振幅”滑块。';
      final (body, audit, run) = await check(
        t,
        '$intro\n$bad',
        repair: changed,
      );
      expect(body, '$intro\n$changed');
      expect(audit.accepted.keys.single, 0);
      expect(audit.delivered.keys.single, changed);
      expect(run.budget.repairRequests, 1);
      expect((run.repaired, run.degraded, run.failedDelivery), (1, 0, 0));
    });

    testWidgets('行内图与围栏图互换时保留原件源码和同行后文', (t) async {
      const inline = '<card><text>原图</text></card>';
      final (body, audit, _) = await check(t, bad, edit: inline);
      expect(body, inline);
      expect(audit.delivered.keys.single, inline);
      expect(replyBlocks(body).single.source, inline);

      const raw = '  <box><unknown/></box>后文';
      final (restored, checked, _) = await check(t, raw);
      final block = replyBlocks(restored).single;
      expect(block.incomplete, isFalse);
      expect(block.source, source);
      expect(
        checked.delivered.keys.single,
        restored.substring(block.start, block.end),
      );
      expect(restored, endsWith('\n后文'));

      const after = ' <card><text>同行示例</text></card>';
      final (example, _, _) = await check(t, '<box><unknown/></box>$after');
      expect(replyBlocks(example).single.source, source);
      expect(example, endsWith(after));
    });

    testWidgets('行内原件的状态不能把图外文字并入已检查的图', (t) async {
      const inline = '{@state a=1}<card><text>{a}</text></card>';
      const tail = '<metric value={a}/>';
      expect(replyBlocks('$bad\n$tail'), hasLength(1));
      final (body, audit, _) = await check(t, '$bad\n$tail', edit: inline);
      final block = replyBlocks(body).single;
      expect(block.source, inline);
      expect(
        audit.delivered.keys.single,
        body.substring(block.start, block.end),
      );
      expect(body, endsWith(tail));
    });

    testWidgets('围栏未闭合时恢复被吞入的后文并按原件核对', (t) async {
      const tail = '拖动滑块观察。';
      final (body, _, run) = await check(t, '```guga\n<text>新图</text>\n$tail');
      expect(body, '$original\n$tail');
      expect(run.budget.repairRequests, 0);
    });

    testWidgets('原件首帧或交互抽样也不过时保留原有失败卡，不送修原件', (t) async {
      for (final draft in ['```guga\n$overflow```', sample]) {
        final (body, audit, run) = await check(
          t,
          draft,
          edit: replyBlocks(draft).single.source,
        );
        expect(
          body,
          '```guga-failure\n图解暂时无法显示\n本次修改未通过检查，图解内容未发生变化。原图保留在之前的消息中。\n```',
        );
        expect(audit.delivered, isEmpty);
        expect(run.budget.repairRequests, 0);
      }
    });

    testWidgets('未发原件、无图、多图、修改成功和修复成功沿用原交付字节', (t) async {
      for (final draft in [bad, sample]) {
        expect((await check(t, draft, edit: null)).$1, draft);
      }
      for (final draft in ['只有文字。', '$bad\n$original', '正文\n$changed\n后文']) {
        expect((await check(t, draft)).$1, draft);
      }
      final (body, audit, run) = await check(
        t,
        '正文\n$bad\n后文',
        repair: changed,
      );
      expect(body, '正文\n$changed\n后文');
      expect(audit.delivered.keys.single, changed);
      expect((run.repaired, run.degraded, run.failedDelivery), (1, 0, 0));
    });
  });

  group('M2B R2', () {
    for (final (source, key, count, label) in [
      (_corner, 'p', 6, '拐点'),
      (_peak, 'q', 4, '最高点 / 纵轴交点'),
    ]) {
      testWidgets('「$label」在全部滑块步长保留完整标注且无需修订', (t) async {
        await _delivery(t, source, samples: 3);
        for (var i = -count; i <= count; i++) {
          final state = {key: i / 2};
          expect(_probe(t).check(source, state), isNull, reason: '$state');
          final d = (await _paint(t, source, state, dark: i.isOdd)).single;
          final r = d.plotArea!;
          final x = key == 'p' ? i / 2 : 0;
          final y = key == 'p' ? -i / 2 : 1 + i / 2;
          final dot = d.circles.single.center;
          expect(
            dot.dx,
            closeTo(r.center.dx + x * r.width / (key == 'p' ? 10 : 6), .001),
          );
          expect(
            dot.dy,
            closeTo(
              r.center.dy - (y - 1) * r.height / (key == 'p' ? 10 : 8),
              .001,
            ),
          );
          expect(
            d.labels.map((l) => l.text),
            contains(label),
            reason: '$state',
          );
          if (key == 'p' && i == count) {
            final box = d.labels.singleWhere((l) => l.text == label).bounds;
            expect(
              r.contains(box.topLeft) && r.contains(box.bottomRight),
              isTrue,
            );
          }
          _clearMarks(d);
        }
      });
    }

    testWidgets('四角短标签翻侧内移，留在点旁且不启用引线', (t) async {
      const source =
          '<plot curves={[x=>x/4]} marks={[[5,5,"甲"],[-5,5,"乙"],[-5,-5,"丙"],[5,-5,"丁"]]}/>';
      await _delivery(t, source);
      final d = (await _paint(t, source, {})).single;
      final area = d.plotArea!;
      expect(d.circles, hasLength(4));
      for (final (i, name) in ['甲', '乙', '丙', '丁'].indexed) {
        final box = d.labels.singleWhere((l) => l.text == name).bounds;
        expect(
          area.contains(box.topLeft) && area.contains(box.bottomRight),
          isTrue,
          reason: '$name $box',
        );
        expect((box.center - d.circles[i].center).distance, lessThan(35));
      }
      expect(d.strokes.every((s) => s.clipped), isTrue);
      _clearMarks(d);
    });

    testWidgets('紧贴四边的标签不占刻度或外侧空白', (t) async {
      const source =
          '<plot curves={[x=>x/8]} marks={[[4.95,2,"右边"],[-4.95,-2,"左边"],[1,4.95,"上边"],[-1,-4.95,"下边"]]}/>';
      await _delivery(t, source);
      final d = (await _paint(t, source, {})).single;
      for (final name in ['右边', '左边', '上边', '下边']) {
        final box = d.labels.singleWhere((l) => l.text == name).bounds;
        expect(
          d.plotArea!.contains(box.topLeft) &&
              d.plotArea!.contains(box.bottomRight),
          isTrue,
          reason: name,
        );
      }
      _clearMarks(d);
    });

    testWidgets('边缘与纵轴间仅够排下文字时，居中候选沿边内移', (t) async {
      const source =
          '<plot x={[-2.6,7.4]} curves={[x=>0]} marks={[[-2.6,0,"边界处交点"]]}/>';
      await _delivery(t, source);
      final d = (await _paint(t, source, {})).single;
      final area = d.plotArea!;
      final box = d.labels.singleWhere((l) => l.text == '边界处交点').bounds;
      expect(area.contains(box.topLeft), isTrue);
      expect(box.right, lessThan(area.left + .26 * area.width));
      expect(d.strokes.every((s) => s.clipped), isTrue);
      _clearMarks(d);
    });

    testWidgets('双轴交点遇长标签，完整外置并用引线指回该点', (t) async {
      const text = '经过横轴与纵轴交点的函数曲线';
      const source = '<plot curves={[x=>x]} marks={[[0,0,"$text"]]}/>';
      await _delivery(t, source, warning: '引线外置');
      final d = (await _paint(t, source, {})).single;
      final box = d.labels.singleWhere((l) => l.text == text).bounds;
      expect(d.plotArea!.overlaps(box), isFalse);
      final leader = d.strokes.singleWhere((s) => !s.clipped);
      expect(
        (leader.points.first - d.circles.single.center).distance,
        lessThanOrEqualTo(4),
      );
      expect(box.inflate(5).contains(leader.points.last), isTrue);
      _clearMarks(d);
    });

    for (final (rule, label) in [
      ('x={[-5,5]} y={[-0.5,6]} curves={[x=>Math.abs(x)]}', '原点'),
      (
        'x={[0,10]} y={[0,10]} curves={[x=>x]} guides={{x:[3,7],y:[4]}}',
        '线段起点',
      ),
      (
        'x={[-2,5]} y={[-1,5]} curves={[x=>x>0?0:-x]} guides={{x:[0,2],y:[0]}}',
        '变化点',
      ),
    ]) {
      testWidgets('图示细节 · 靠近轴和斜线的标注使用局部空白 $label', (t) async {
        final source = '<plot $rule marks={[[0,0,"$label"]]}/>';
        final d = (await _paint(t, source, {})).single;
        final box = d.labels.singleWhere((e) => e.text == label).bounds;
        final dot = d.circles.single.center;
        final tip = Offset(
          dot.dx.clamp(box.left, box.right),
          dot.dy.clamp(box.top, box.bottom),
        );
        expect((tip - dot).distance, lessThan(75));
        expect(d.plotArea!.contains(box.topLeft), isTrue);
        expect(d.plotArea!.contains(box.bottomRight), isTrue);
        _clearMarks(d);
      });
    }

    for (final sign in [1, -1]) {
      testWidgets('联动图 · 贴边短标签留在参考线附近 $sign', (t) async {
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        for (final width in [320.0, 430.0]) {
          t.view.physicalSize = Size(width, 740);
          for (final x in [0, 4]) {
            final domain = sign > 0 ? '[0,18]' : '[-18,0]';
            const label = '观测位置';
            final source =
                '<plot x={$domain} y={[0,36]} '
                'curves={[{points:[[0,0],[${sign * 5},15],[${sign * 9},15],[${sign * 18},24]]}]} '
                'guides={{x:[${sign * 5},${sign * 9}],y:[15]}} '
                'marks={[[${sign * x},${x * 3},"$label"]]}/>';
            final d = (await _paint(t, source, {})).single;

            final box = d.labels.singleWhere((e) => e.text == label).bounds;
            final dot = d.circles.single.center;
            final tip = Offset(
              dot.dx.clamp(box.left, box.right),
              dot.dy.clamp(box.top, box.bottom),
            );
            final area = d.plotArea!;

            expect(
              (tip - dot).distance,
              lessThan(area.height / 2),
              reason: 'x=$x width=$width',
            );
            expect(
              area.contains(box.topLeft) && area.contains(box.bottomRight),
              isTrue,
            );
            if (x == 0) {
              for (final line in d.strokes.where(
                (s) => !s.clipped && s.points.first == dot,
              )) {
                final direction = line.points.last - dot;
                expect(direction.dx.abs(), greaterThan(2));
                expect(direction.dy.abs(), greaterThan(2));
              }
            }
            _clearMarks(d);
          }
        }
      });
    }

    testWidgets('底角短标注优先使用附近空位，避免跨过整个画布', (t) async {
      for (final line in [
        'x=>x-10',
        '{scatter:Array.from({length:39},(_,i)=>[i,i-10])}',
      ]) {
        final source =
            '<plot x={[-1,40]} y={[-11,31]} curves={[$line]} '
            'guides={{x:[1],y:[0]}} marks={[[1,-9,"入口"]]}/>';
        final d = (await _paint(t, source, {})).single;
        final box = d.labels.singleWhere((e) => e.text == '入口').bounds;
        final dot = d.circles.single.center;
        final tip = Offset(
          dot.dx.clamp(box.left, box.right),
          dot.dy.clamp(box.top, box.bottom),
        );
        expect((tip - dot).distance, lessThan(65), reason: line);
        expect(d.plotArea!.contains(box.topLeft), isTrue);
        expect(d.plotArea!.contains(box.bottomRight), isTrue);
        _clearMarks(d);
      }
    });

    testWidgets('同侧相邻标注外置时不把引线拉到另一端', (t) async {
      const source =
          '<plot x={[0,1]} y={[-1.2,1.2]} '
          'curves={[x=>Math.cos(20*Math.PI*x)]} '
          'marks={[[0,1,"波峰"],[0.1,1,"下一波峰"]]}/>';
      final d = (await _paint(t, source, {})).single;
      expect(d.circles, hasLength(2));
      final first = d.labels.singleWhere((e) => e.text == '波峰').bounds;
      final next = d.labels.singleWhere((e) => e.text == '下一波峰').bounds;
      expect(first.overlaps(next), isFalse);
      expect(next.center.dx, lessThan(d.plotArea!.center.dx));
    });

    testWidgets('近邻多标注、参考线和填充轨迹同图，保留各点及短标签', (t) async {
      const source =
          '<plot curves={[{points:[[-8,-4],[0,0],[8,4]],fill:true}]} guides={{x:[-5,0,5],y:[-5,0,5]}} marks={[[0,0,"A"],[0.12,0.06,"B"],[-0.12,-0.06,"C"]]}/>';
      await _delivery(t, source);
      final d = (await _paint(t, source, {})).single;
      expect(d.circles, hasLength(3));
      expect(d.labels.map((l) => l.text), containsAll(['A', 'B', 'C']));
      expect(d.strokes.where((s) => s.fill), hasLength(1));
      _clearMarks(d);
    });

    testWidgets('范围外标注和参考线裁掉，不影响断开的轨迹及填充', (t) async {
      const source =
          '<plot curves={[{points:[[-7,-2],[0,0],null,[0,3],[7,1]],fill:true},{points:[[9,9],[8,8]]}]} guides={{x:[-6,2,9],y:[-9,2,6]}} marks={[[-6,0,"左"],[0,6,"上"],[8,7,"远"],[1,1,"保留"]]}/>';
      await _delivery(t, source);
      final d = (await _paint(t, source, {})).single;
      expect(d.circles, hasLength(1));
      expect(d.labels.map((l) => l.text), contains('保留'));
      expect(d.labels.any((l) => ['左', '上', '远'].contains(l.text)), isFalse);
      expect(d.strokes.where((s) => s.fill), hasLength(2));
      expect(d.strokes.where((s) => !s.fill && s.width > 2), hasLength(2));
      for (final s in d.strokes.where((s) => s.clipped)) {
        expect(s.points.every(d.plotArea!.inflate(.001).contains), isTrue);
      }
      _clearMarks(d);
    });

    testWidgets('真实滑块带动标注、参考线和填充进出窗口，重入后坐标与颜色恢复', (t) async {
      const source = '''{@state d=0}
<slider min={-6} max={6} step={1} bind:value={d}/>
<plot curves={[{fn:x=>d,fill:true},x=>x/2]} guides={{x:[d],y:[d]}} marks={[[d,d,"交点"]]}/>''';
      await _delivery(t, source, samples: 3);
      final log = GugaLangDiagnostics(checkBounds: true);
      final first = (await _paint(t, source, {}, log: log)).single;
      final color = first.strokes.lastWhere((s) => s.width > 2).color;
      for (final value in [6.0, 5.0, -6.0, -5.0, 0.0]) {
        t.widget<Slider>(find.byType(Slider)).onChanged!(value);
        await t.pumpAndSettle();
        final d = t
            .widgetList<CustomPaint>(find.byType(CustomPaint))
            .map((w) => w.painter)
            .whereType<GugaFigurePainter>()
            .single;
        final visible = value.abs() <= 5;
        expect(log.current!.state['d'], value);
        expect(d.circles.length, visible ? 1 : 0);
        expect(d.strokes.any((s) => s.width == 1.4), visible);
        expect(d.strokes.any((s) => s.fill), visible);
        expect(d.strokes.lastWhere((s) => s.width > 2).color, color);
        expect(d.labels.any((l) => l.text == '交点'), visible);
        if (visible) {
          final area = d.plotArea!;
          final point = d.circles.single.center;
          expect(
            point.dx,
            closeTo(area.center.dx + value / 10 * area.width, .001),
          );
          expect(
            point.dy,
            closeTo(area.center.dy - value / 10 * area.height, .001),
          );
        }
        _clearMarks(d);
        expect(log.renderErrors, isEmpty);
        expect(t.takeException(), isNull);
      }
    });
    testWidgets('超长文字缩短后保留点和省略号，跨抽样态只记录一次诊断', (t) async {
      final source =
          '{@state v=1}<slider min={0} max={2} bind:value={v}/><plot curves={[x=>x]} marks={[[v,v,"${"长函数说明" * 15}"]]}/>';
      await _delivery(t, source, samples: 3, warning: '缩短');
      final log = GugaLangDiagnostics(checkBounds: true);
      final d = (await _paint(t, source, {}, log: log)).single;
      expect(d.circles, hasLength(1));
      expect(
        d.labels.any((l) => l.text.startsWith('长') && l.text.endsWith('…')),
        isTrue,
      );
      expect(log.warnings.any((w) => w.contains('缩短')), isTrue);
      expect(log.warnings.join(), isNot(contains('长函数说明')));
      _clearMarks(d);
    });

    testWidgets('密集轨迹无空位时最后才省略文字，保留全部标注点及诊断', (t) async {
      final points = [
        for (var i = 0; i <= 40; i++) ...[
          [-5 + i / 4, -5],
          [-5 + i / 4, 5],
          null,
        ],
      ];
      final marks = [
        for (var i = 0; i < 16; i++) [i / 2 - 4, 0, '标注点$i'],
      ];
      final source =
          '<plot curves={[{points:${jsonEncode(points)}}]} marks={${jsonEncode(marks)}}/>';
      await _delivery(t, source, warning: '省略');
      final log = GugaLangDiagnostics(checkBounds: true);
      final d = (await _paint(t, source, {}, log: log)).single;
      expect(d.circles, hasLength(16));
      final names = d.labels.where((l) => l.text.startsWith('标'));
      expect(names.length, inInclusiveRange(1, 15));
      expect(log.warnings.any((w) => w.contains('省略')), isTrue);
      _clearMarks(d);
    });

    test('非有限标注点仍是求值错误', () {
      for (final point in [
        '[Math.sqrt(-1),0]',
        '[0,Math.sqrt(-1)]',
        '[9,Math.sqrt(-1)]',
      ]) {
        expect(
          inspectGuga('<plot curves={[x=>x]} marks={[$point]}/>').failed,
          isTrue,
        );
      }
    });
  });
  testWidgets('M2B S1 小数、非对称和大偏移范围的刻度不重叠且读数可区分', (t) async {
    for (final (a, b) in [
      (-3.7, 4.9),
      (0.000001, 0.000003),
      (-0.02, 0.01),
      (10000000.1, 10000000.8),
      (-1000000.0, -10.25),
    ]) {
      final source = '<plot x={[$a,$b]} y={[$a,$b]} curves={[t=>t]}/>';
      final d = (await _paint(t, source, {})).single;
      final labels = d.labels.where((l) => double.tryParse(l.text) != null);
      for (final horizontal in [true, false]) {
        final values = labels
            .where(
              (l) => (l.bounds.center.dy > d.plotArea!.bottom) == horizontal,
            )
            .map((l) => double.parse(l.text))
            .toList();
        expect(values.toSet(), hasLength(values.length));
        expect(values.length, greaterThanOrEqualTo(2));
        for (final value in values) {
          expect(value, inInclusiveRange(a - 1e-9, b + 1e-9));
        }
      }
    }
  });
  testWidgets('M2B S3 S8 同一围栏的真实滑块同时重绘 SVG、曲线、几何和数据结构', (t) async {
    const source = '''{@state n=1}
<slider min={0} max={2} bind:value={n}/>
<plot curves={[t=>n*t]}/>
<plane points={{A:[0,0],B:[n+1,1]}} lengths={[["A","B"]]}/>
<tiles values={[[0,1,2]]} pointer={n}/>
<network nodes={["A","B","C"]} edges={[[0,1],[0,2]]} tree highlight={[n]}/>
<svg viewBox="0 0 100 50"><circle cx={10+30*n} cy={25} r={3}/></svg>''';
    final before = await _paint(t, source, {});
    expect(before, hasLength(4));
    double cx() =>
        ((t
                            .widget<InlineSvgCanvas>(
                              find.byType(InlineSvgCanvas),
                            )
                            .doc
                            .nodes
                            .single
                        as SafeSvgGroup)
                    .children
                    .single
                as SafeSvgCircle)
            .cx;
    expect(cx(), 40);
    t.widget<Slider>(find.byType(Slider)).onChanged!(2);
    await t.pumpAndSettle();
    final after = t
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((w) => w.painter)
        .whereType<GugaFigurePainter>()
        .toList();
    expect(
      after[0].strokes.last.points.last,
      isNot(before[0].strokes.last.points.last),
    );
    expect(after[1].labels.first.text, '3.16');
    expect(after[2].panels[2].pointer, isTrue);
    expect(after[3].panels[2].tone, 'blue');
    expect(after[3].panels[1].tone, isNull);
    expect(cx(), 70);
    expect(t.takeException(), isNull);
  });
  testWidgets('M2B S4 高层图误放在 SVG 内不能静默计为可见', (t) async {
    const source = '<svg viewBox="0 0 200 200"><tiles values={[[1]]}/></svg>';
    expect(
      inspectGuga(source).failed || _probe(t).check(source) != null,
      isTrue,
    );
  });
  testWidgets('M2B 公开冻结回放，同预算、无重试，记录每对输出修复前 L1', (t) async {
    final source = File(
      'test/fixtures/m2b_public.md',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final cases = source.split('\n## ').skip(1);
    expect(cases, hasLength(8));
    final errors = [0, 0];
    final probe = _probe(t);
    for (final (index, pair) in cases.indexed) {
      final blocks = RegExp(r'```guga\n[\s\S]*?\n```').allMatches(pair);
      expect(blocks, hasLength(2));
      for (final (i, m) in blocks.indexed) {
        final run = AgentRun('public')..start();
        final audit = GugaReplyAudit();
        final block = m[0]!;
        expect(estimateTokens(block), lessThanOrEqualTo(512));
        expect(block.contains('<svg'), i == 0);
        await t.runAsync(
          () => checkGugaReply(
            block,
            run: run,
            audit: audit,
            renderCheck: probe.check,
            active: () => true,
            plain: false,
            contextLimit: 32000,
            request: (_) async => '',
          ),
        );
        final r = audit.before.single;
        expect(run.budget.repairRequests, 0);
        expect(r.limited, isFalse);
        if (r.failed) errors[i]++;
        stdout.writeln(
          '公开 ${index + 1} ${i == 0 ? "svg" : "native"} ${r.summary}',
        );
        run.finish();
      }
    }
    stdout.writeln(
      'M2B L1 SVG ${errors[0]}/${cases.length}, native ${errors[1]}/${cases.length}',
    );
    expect(errors[1], 0);
    expect(errors[0], inInclusiveRange(1, 7));
  });
  testWidgets('M2B 单帧离屏耗时包含解析、求值、布局、绘制', (t) async {
    final probe = _probe(t);
    for (final (label, source) in [
      (
        'svg',
        '<svg viewBox="0 0 320 200"><line x1={10} x2={310} y1={100} y2={100}/><line x1={160} x2={160} y1={10} y2={190}/><line x1={10} x2={310} y1={190} y2={10} stroke="#2563eb"/></svg>',
      ),
      ('plot', '<plot x={[-2,2]} y={[-2,2]} curves={[x=>x]}/>'),
      ('functions+slider', _curves),
      ('plane+slider', _shape),
      ('structures+stepper', _structures),
      (
        'six curves',
        '<plot x={[-4,4]} y={[-2,2]} curves={Array.from({length:6},(_,i)=>x=>Math.sin(5*x+i))}/>',
      ),
      (
        '128 cells',
        '<tiles matrix values={Array.from({length:16},(_,i)=>Array.from({length:8},(_,j)=>i*8+j))} pointer={127}/>',
      ),
    ]) {
      final samples = <int>[];
      for (var i = 0; i < 35; i++) {
        final sw = Stopwatch()..start();
        final error = probe.check(source);
        sw.stop();
        expect(error, isNull, reason: label);
        if (i >= 5) samples.add(sw.elapsedMicroseconds);
      }
      samples.sort();
      stdout.writeln(
        'M2B $label n=30 us p50=${samples[14]} p95=${samples[28]} max=${samples.last}',
      );
    }
  });
  testWidgets('M2B S1 刻度与坐标一致，跨界轨迹裁剪、不折返连接，填充限于绘图区', (t) async {
    const source =
        '''<plot x={[-2,2]} y={[-4,4]} curves={[{points:[[-3,-6],[3,6],[3,-6],[1,-2],null,[-1,2],[-2,3]],fill:true}]} marks={[[0,0,"O"]]}/>''';
    final d = (await _paint(t, source, {})).single;
    final r = d.plotArea!;
    final lines = d.strokes.where((s) => s.clipped && s.width > 2 && !s.fill);
    expect(lines, hasLength(3));
    expect(lines.first.points.first, r.bottomLeft);
    expect(lines.first.points.last, r.topRight);
    expect(lines.elementAt(1).points.first, r.bottomRight);
    expect(d.strokes.where((s) => s.clipped && s.fill), hasLength(3));
    for (final s in d.strokes.where((s) => s.clipped)) {
      expect(s.points.every(r.inflate(1e-6).contains), isTrue);
    }
    final ticks = d.labels.where((l) => double.tryParse(l.text) != null);
    expect(ticks.length, greaterThanOrEqualTo(6));
    for (final tick in ticks) {
      final center = tick.bounds.center;
      final v = double.parse(tick.text);
      if (center.dy > r.bottom) {
        expect(center.dx, closeTo(r.left + (v + 2) / 4 * r.width, .001));
      } else {
        expect(center.dy, closeTo(r.bottom - (v + 4) / 8 * r.height, .001));
      }
    }
  });
  test('M2B S1 非对齐极点、阶跃、非有限值均断开，陡直连续函数保留，常量闭包跟踪参数', () {
    const source = '''{@state k=0.137}{@const f=t=>1/(t-k)}
<plot curves={[f,t=>Math.tan(t),t=>t<k?-1:1,t=>Math.sqrt(t),t=>9000*t]} x={[-4,4]} y={[-5,5]}/>
<slider min={-1} max={1} step={0.01} bind:value={k}/>''';
    final first = GugaParser().parse(source).evaluate();
    expect(first.drivesOutput(first.nodes.last), isTrue);
    for (final k in [0.137, -1.0, 0.0, 0.21, 1.0]) {
      final result = first.nodes.last.events['onChange']!(k);
      final curves = result.nodes.first.props['curves'] as List;
      expect(() => jsonEncode(curves), returnsNormally);
      for (final (i, poles) in [
        [k],
        [-math.pi / 2, math.pi / 2],
        [k],
      ].indexed) {
        final paths = curves[i]['paths'] as List;
        expect(paths.length, greaterThanOrEqualTo(poles.length + 1));
        for (final path in paths) {
          for (final pole in poles) {
            expect(path.first[0] < pole && path.last[0] > pole, isFalse);
          }
        }
      }
      expect(curves[3]['paths'].first.first.first, greaterThanOrEqualTo(0));
      expect(curves[4]['paths'], hasLength(1));
      expect(curves[4]['paths'].first.first.last, -5);
      expect(curves[4]['paths'].first.last.last, 5);
    }
    expect(inspectGuga('<text value={x=>x}/>').failed, isTrue);
    expect(
      inspectGuga(
        '<plot curves={[x=>Array.from({length:3000},i=>x).length]}/>',
      ).summary,
      contains('步数'),
    );
  });
  testWidgets('M2B S2 实测字框互斥且不压线，长度随参数重算、角弧在指定顶点', (t) async {
    for (final h in [2.0, 3.0, 4.0, 6.0]) {
      final d = (await _paint(t, _shape, {'h': h}, dark: h > 3)).single;
      final texts = d.labels.map((l) => l.text);
      final length = double.parse(math.sqrt(16 + h * h).toStringAsFixed(2));
      expect(
        texts,
        containsAll(['A', 'B', 'C', 'D', '90°', length == 5 ? '5' : '$length']),
      );
      final center = d.circles.where((c) => c.fill).elementAt(1).center;
      final arc = d.strokes.singleWhere((s) => s.points.length > 10);
      for (final v in arc.points) {
        expect(
          (v - center).distance,
          closeTo((arc.points.first - center).distance, .001),
        );
        expect(v.dx, lessThanOrEqualTo(center.dx + .001));
        expect(v.dy, lessThanOrEqualTo(center.dy + .001));
      }
      for (final l in d.labels) {
        for (final s in d.strokes) {
          for (var i = 1; i < s.points.length; i++) {
            final a = s.points[i - 1], b = s.points[i];
            final box = l.bounds.inflate(s.width / 2);
            final count = (a - b).distance.ceil();
            for (var j = 0; j <= count; j++) {
              if (box.contains(Offset.lerp(a, b, j / count)!)) {
                fail('${l.text} 压线');
              }
            }
          }
        }
        for (final c in d.circles) {
          for (var i = 0; i < 360; i++) {
            if (l.bounds
                .inflate(1)
                .contains(
                  c.center + Offset.fromDirection(i * math.pi / 180, c.radius),
                )) {
              fail('${l.text} 压圆');
            }
          }
        }
      }
    }
  });
  testWidgets('M2B S3 实际节点互斥，矩阵括号、树层次、指针和高亮对应每步', (t) async {
    for (var k = 0; k <= 3; k++) {
      final plots = await _paint(t, _structures, {'k': k});
      expect(plots, hasLength(4));
      expect(plots[0].strokes, isEmpty);
      expect(plots[1].strokes, hasLength(2));
      final tree = plots[2].panels;
      expect(tree[0].rect.bottom, lessThan(tree[1].rect.top));
      expect(tree[1].rect.bottom, lessThan(tree[3].rect.top));
      expect(plots[3].strokes.where((s) => s.fill), hasLength(4));
      for (final d in plots) {
        expect(d.panels, hasLength(4));
        for (final (i, p) in d.panels.indexed) {
          expect(p.tone == 'blue', i == k);
          expect(p.pointer, i == k);
          expect(p.rect.contains(d.labels[i].bounds.topLeft), isTrue);
          expect(p.rect.contains(d.labels[i].bounds.bottomRight), isTrue);
          expect(d.panels.take(i).any((a) => a.rect.overlaps(p.rect)), isFalse);
        }
      }
    }
  });
  for (final (name, source) in [
    ('S1 多函数、非有限值和滑块', _curves),
    ('S2 近邻点、圆、角和向量', _shape),
    ('S3 网格、矩阵、树、图同步步进', _structures),
  ]) {
    testWidgets('M2B $name 每个抽样态通过离屏检查', (t) async {
      final report = inspectGuga(source, frameLimit: 4);
      expect(report.failed, isFalse, reason: report.summary);
      expect(report.ignoredAttributes, isEmpty);
      expect(report.warnings, isEmpty);
      expect(report.frames, hasLength(3));
      for (final w in [240.0, 340.0]) {
        final probe = _probe(t, w);
        for (final state in [const <String, Object?>{}, ...report.frames]) {
          expect(probe.check(source, state), isNull, reason: '$state @ $w');
        }
      }
    });
  }

  test('M2B S4 空图、无效范围、非法拓扑和抽样态越界均进入 L1', () {
    for (final source in [
      '<plot curves={[]}/>',
      '<plot curves={[x=>0/0]}/>',
      '<plot curves={[x=>100]} y={[-1,1]}/>',
      '<plot x={[3,2]} curves={[x=>x]}/>',
      '<plane points={{}}/>',
      '<tiles values={[[1],[2,3]]}/>',
      '<network nodes={["A","B"]} edges={[[0,1],[1,0]]} tree/>',
    ]) {
      final r = inspectGuga(source);
      expect(r.failed, isTrue, reason: source);
      expect(r.stage, isNot('解析'), reason: r.summary);
    }
    final r = inspectGuga(
      '{@state k=0}<tiles values={[[1,2]]} pointer={k}/><slider max={2} bind:value={k}/>',
    );
    expect(
      r.sampleFailure || r.stage == '运行抽样' && r.failed,
      isTrue,
      reason: r.summary,
    );
    expect(r.initialFailure, isFalse);
  });

  testWidgets('M2B S4 离屏溢出经正式交付检查归入修订或安全降级', (t) async {
    final run = AgentRun('local')..start();
    addTearDown(run.finish);
    final audit = GugaReplyAudit();
    final probe = _probe(t);
    const source = '<plane points={{A:[0,0],B:[1,0]}} lengths={[["A","B"]]}/>';
    expect(probe.check(source), isNull);
    final output = await t.runAsync(
      () => checkGugaReply(
        '文字\n```guga\n<box height={6}>$source</box>\n```',
        run: run,
        audit: audit,
        renderCheck: probe.check,
        active: () => true,
        plain: false,
        contextLimit: 32000,
        request: (_) async => '',
      ),
    );
    expect(audit.before.single.renderError, isNotNull);
    expect(output, contains('guga-failure'));
    expect(output, contains('文字'));
  });

  test('M2B S6 S8 通用积木与 svg 同表，同档 L1 字节稳定', () {
    for (final key in ['plot', 'plane', 'tiles', 'network', 'svg']) {
      expect(handbookProperties, contains(key));
    }
    for (final level in HandbookLevel.values) {
      final prefix = level.compose('');
      for (final tail in ['随机状态', '另一轮授权']) {
        expect(
          utf8.encode(level.compose(tail)).take(utf8.encode(prefix).length),
          utf8.encode(prefix),
        );
      }
    }
    stdout.writeln(
      'L1 ${gugaHandbook.runes.length} chars ${estimateTokens(gugaHandbook)} tokens',
    );
    // 数据色规则与 tiles/network 状态属性加入后放宽到 9100。
    expect(gugaHandbook.runes.length, lessThanOrEqualTo(9100));
  });
}
