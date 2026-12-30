import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/components/card_state.dart';
import 'package:guga_schedule/features/ai/components/renderer.dart';
import 'package:guga_schedule/features/ai/security/capabilities.dart';
import 'package:guga_schedule/features/ai/generative_ui/renderer.dart';
import 'package:guga_schedule/features/ai/generative_ui/state.dart';
import 'package:guga_schedule/features/ai/generative_ui/examples.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/handbook.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/preview_examples.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/preview_page.dart';
import 'package:guga_schedule/features/ai/generative_ui/svg_diagram.dart';
import 'package:guga_schedule/features/ai/generative_ui/svg_view.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

Future<void> show(
  WidgetTester t,
  Widget child, {
  Brightness mode = Brightness.light,
}) async {
  await t.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: mode),
      home: Scaffold(
        body: SingleChildScrollView(child: SizedBox(width: 360, child: child)),
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

List<SafeSvgNode> shapes(InlineSvgCanvas canvas) =>
    (canvas.doc.nodes.single as SafeSvgGroup).children;
InlineSvgCanvas svg(WidgetTester t, int i) =>
    t.widget(find.byType(InlineSvgCanvas).at(i));

class _GuardedTerm extends LocalTerm {
  _GuardedTerm() : super('w', 'id', 'name', 'term', DateTime.utc(2026, 1, 1));
  bool touched = false;
  @override
  List<LocalExam> get exams {
    touched = true;
    throw StateError('不得加载考试');
  }
}

void main() {
  testWidgets('提示卡正文和状态联动，显式读数优先，不能把说明替换成零', (t) async {
    const source = '''
{@state x=2}
<stepper bind:value={x} min={1} max={6}/>
<callout title="进度">还差 {6-x} 份</callout>
<callout value="显式说明">未采用文字</callout>
<callout inline>另有 {x} 份已提交</callout>
<callout title="没有读数"/>
''';
    await show(
      t,
      const Answer('```guga\n$source\n```', uiLanguage: UiLanguage.v2),
    );
    expect(find.text('还差 4 份'), findsOneWidget);
    expect(find.text('另有 2 份已提交'), findsOneWidget);
    expect(find.text('显式说明'), findsOneWidget);
    expect(find.text('未采用文字'), findsNothing);
    expect(find.text('0'), findsNothing);
    await t.tap(find.byKey(const ValueKey('guga-step-next-x')));
    await t.pumpAndSettle();
    expect(find.text('还差 3 份'), findsOneWidget);
    expect(find.text('另有 3 份已提交'), findsOneWidget);
    expect(find.text('还差 4 份'), findsNothing);
    final visible = <Object>[];
    GugaFigureSummary.from(
      GugaParser().parse(source).evaluate({'x': 3}),
      onVisible: visible.add,
    );
    expect(visible, contains('还差 3 份'));
    expect(visible, contains('显式说明'));
    expect(visible, isNot(contains('未采用文字')));
    expect(find.text('0'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('图解读数按会话、消息和源码隔离，重新挂载恢复，清除会话后还原', (t) async {
    final registry = GugaUiStateRegistry();
    addTearDown(registry.disposeAll);
    Future<void> open(String session, String message, int initial) async {
      await show(t, const SizedBox.shrink());
      final scope = GugaUiStateRegistry.scopeKey(
        workspaceId: 'w',
        sessionId: session,
        messageId: message,
        cardId: 'guga',
      );
      await show(
        t,
        Answer(
          '```guga\n{@state x=$initial}<stepper bind:value={x} min={0} max={9}/><text>值{x}</text>\n```',
          uiLanguage: UiLanguage.v2,
          figureControls: (registry: registry, scope: scope),
        ),
      );
    }

    await open('a', 'm0', 1);
    await t.tap(find.byKey(const ValueKey('guga-step-next-x')));
    await t.pumpAndSettle();
    expect(find.text('值2'), findsOneWidget);
    await open('b', 'm0', 1);
    expect(find.text('值1'), findsOneWidget);
    await open('a', 'm1', 1);
    expect(find.text('值1'), findsOneWidget);
    await open('a', 'm0', 3);
    expect(find.text('值3'), findsOneWidget);
    await open('a', 'm0', 1);
    expect(find.text('值2'), findsOneWidget);
    registry.clearSession('a');
    await open('a', 'm0', 1);
    expect(find.text('值1'), findsOneWidget);
  });

  testWidgets('只有声明的图解结束后无占位，流式时保持等待', (t) async {
    const empty = '{@state x=1}{@const y=x+1}';
    await show(t, const GugaLangView(empty));
    expect(find.text('正在绘制图解'), findsNothing);
    expect(t.getSize(find.byType(GugaLangView)).height, 0);
    await show(t, const GugaLangView(empty, incomplete: true, streaming: true));
    expect(find.text('正在绘制图解'), findsOneWidget);
    await show(t, const GugaLangView(empty, streaming: true));
    expect(find.text('正在绘制图解'), findsOneWidget);
    const source = '前文\n\n```guga\n$empty\n```\n\n后文';
    await show(t, const Answer(source, uiLanguage: UiLanguage.v2));
    expect(find.byType(GugaLangView), findsNothing);
    expect(find.text('前文', findRichText: true), findsOneWidget);
    expect(find.text('后文', findRichText: true), findsOneWidget);
    final children = t
        .widget<Column>(
          find
              .descendant(
                of: find.byType(Answer),
                matching: find.byType(Column),
              )
              .first,
        )
        .children;
    expect(
      children.whereType<SizedBox>().where((w) => w.height == 16),
      hasLength(1),
    );
    await show(
      t,
      const Answer(source, uiLanguage: UiLanguage.v2, streaming: true),
    );
    expect(find.byType(GugaLangView), findsOneWidget);
    expect(find.text('正在绘制图解'), findsOneWidget);
    expect(gugaIsEmpty(empty), isTrue);
    expect(gugaIsEmpty('{#if false}<box/>{/if}'), isTrue);
    expect(gugaIsEmpty('{#each [] as x}<text>{x}</text>{/each}'), isTrue);
    expect(gugaIsEmpty('<box/>'), isFalse);
    expect(gugaIsEmpty('<unknown/>'), isFalse);
  });

  testWidgets('直接文字、插值和行内样式在混排前后保留顺序，清理缩进', (t) async {
    await show(
      t,
      const GugaLangView('''{@state x=2}
      <box>
        **前{x}**
        <title>中</title>
        后{x}
      </box>
      <row>{x}行</row><col>列</col><grid><grid-item>格</grid-item></grid>
      <list><list-item>**项** {x}</list-item></list>'''),
    );
    double y(String s) =>
        t.getTopLeft(find.text(s, findRichText: true).first).dy;
    expect(y('前2'), lessThan(y('中')));
    expect(y('中'), lessThan(y('后2')));
    for (final s in ['2行', '列', '格', '项 2']) {
      expect(find.text(s, findRichText: true), findsWidgets);
    }
  });
  testWidgets('百分比按父级解析，像素高度、圆角、格宽和图标宽度生效', (t) async {
    await show(
      t,
      const GugaLangView('''
    <box height="100px" clip><box background="#123456" width="74%" height="24%"/></box>
    <box size="10px" radius="full" background="#112233"/>
    <grid columns={2}><grid-item><col align="center"><box radius="lg" height="42px" background="#123123"/></col></grid-item></grid>
    <row><svg width="76px" viewBox="0 0 76 30"/><box flex={1}>文字</box></row>
    <svg width="100%" viewBox="0 0 320 40"/>'''),
    );
    Finder color(int value) => find.byWidgetPredicate(
      (w) =>
          w is DecoratedBox &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).color == Color(value),
    );
    expect(t.getSize(color(0xff123456)), const Size(266.4, 24));
    expect(t.getSize(color(0xff112233)), const Size.square(10));
    expect(t.getSize(color(0xff123123)), const Size(180, 42));
    expect(
      (t.widget<DecoratedBox>(color(0xff123123)).decoration as BoxDecoration)
          .borderRadius,
      BorderRadius.circular(14),
    );
    expect(t.getSize(find.byType(InlineSvgCanvas).first).width, 76);
    expect(t.getSize(find.byType(InlineSvgCanvas).last).width, 360);
  });
  testWidgets('标题和页码之间的留白不会提前挤断单行标题', (t) async {
    await show(
      t,
      const GugaLangView(
        '<row><title>ABCDEFGH</title><spacer/><caption>2/3</caption></row>',
      ),
    );
    final title = find.text('ABCDEFGH');
    final size = t.widget<Text>(title).style!.fontSize!;
    expect(t.getSize(title).height, lessThan(2 * size));
    expect(
      t.getTopRight(title).dx,
      lessThan(t.getTopLeft(find.text('2/3')).dx),
    );
  });
  testWidgets('纯滑轨、显式读数、按钮等宽和图标正方形、弹性空白', (t) async {
    await show(
      t,
      const GugaLangView('''{@state x=3}
      <slider bind:value={x}/><slider label="参数" unit="m" bind:value={x} marks={[0,100]}/>
      <row><button onClick={()=>x=0}><icon name="refresh"/></button>
      <button block onClick={()=>x=1}>甲</button><button block onClick={()=>x=2}>乙</button></row>
      <row><button>左</button><spacer/><button>右</button></row>'''),
    );
    expect(find.text('3'), findsNothing);
    expect(find.text('3 m'), findsOneWidget);
    expect(find.text('100'), findsOneWidget);
    expect(find.byType(IconButton), findsNothing);
    final b = find.byType(TextButton);
    expect(t.getSize(b.first), const Size.square(40));
    expect(t.getSize(b.at(1)).width, 152);
    expect(t.getSize(b.at(2)).width, 152);
    expect(
      t.widget<TextButton>(b.at(1)).style!.backgroundColor!.resolve({}),
      Theme.of(t.element(b.at(1))).colorScheme.onSurface,
    );
    expect(t.getTopRight(b.last).dx, 360);
  });
  testWidgets('两种协议按能力拦截本机数据，调课预览和考试叠加也不能绕过', (t) async {
    const denied = AiCapabilityPolicy(
      disabled: {AiCapability.readExams, AiCapability.readSchedule},
    );
    final term = _GuardedTerm();
    for (final view in [
      Answer(
        '```guga\n<timeline/><week_grid changes={[{op:"move"}]}/>\n```',
        uiLanguage: UiLanguage.v2,
        capabilities: denied,
        term: term,
      ),
      GugaUiRenderer(
        raw: gugaUiExampleSchedule,
        scopeKey: 'denied',
        term: term,
        capabilities: denied,
        fallback: (_) => const Text('failed'),
      ),
    ]) {
      await show(t, view);
      expect(find.text('未授权读取考试'), findsOneWidget);
      if (view is GugaUiRenderer) {
        await t.tap(find.text('本周课表'));
        await t.pumpAndSettle();
      }
      expect(find.text('未授权读取课表'), findsOneWidget);
    }
    await show(
      t,
      GugaLangView(
        '<week_grid/><timeline/>',
        term: term,
        capabilities: const AiCapabilityPolicy(
          disabled: {AiCapability.readExams},
        ),
      ),
    );
    expect(find.text('未授权读取课表'), findsNothing);
    expect(find.text('未授权读取考试'), findsOneWidget);
    for (final type in ['exam_countdown', 'schedule', 'study_plan', 'chart']) {
      await show(
        t,
        GugaCardRenderer(
          raw: '{"type":"$type","data":{}}',
          term: term,
          capabilities: denied,
          state: CardStateStore.ephemeral(),
          fallback: (_) => const Text('fallback'),
        ),
      );
      expect(
        find.text(type == 'exam_countdown' ? '未授权读取考试' : '未授权读取课表'),
        findsOneWidget,
      );
    }
    expect(term.touched, isFalse);
  });

  test('新建和缺省设置使用 v2，显式 legacy 持久化', () {
    final book = Workbook.initial();
    expect(book.uiLanguage, UiLanguage.v2);
    expect(
      Workbook.read({...book.toJson()}..remove('uiLanguage')).uiLanguage,
      UiLanguage.v2,
    );
    book.uiLanguage = UiLanguage.legacy;
    expect(Workbook.read(book.toJson()).uiLanguage, UiLanguage.legacy);
    expect(
      Workbook.read({...book.toJson(), 'uiLanguage': 'bad'}).uiLanguage,
      UiLanguage.v2,
    );
  });

  test('预览前六段保持方案和审查用例原文', () {
    final sources = [
      for (final m in RegExp(
        r'^```guga\r?\n([\s\S]*?)^```\r?$',
        multiLine: true,
      ).allMatches(File('test/fixtures/guga_examples.md').readAsStringSync()))
        m[1]!,
      for (final m
          in RegExp("const src = r'''([\\s\\S]*?)''';")
              .allMatches(
                File('test/guga_lang_compat_test.dart').readAsStringSync(),
              )
              .take(4))
        m[1]!,
    ];
    expect(sources, hasLength(6));
    expect(gugaPreviewExamples, hasLength(16));
    for (final (i, source) in sources.indexed) {
      expect(
        gugaPreviewExamples[i].source.trim(),
        source.replaceAll('\r', '').trim(),
      );
    }
  });

  testWidgets('手册五个示例在手机宽度下渲染，无警告或异常', (t) async {
    final examples = RegExp(
      r'```guga\n([\s\S]*?)\n```',
    ).allMatches(gugaHandbook);
    expect(examples, hasLength(5));
    for (final match in examples) {
      final log = GugaLangDiagnostics();
      await show(t, GugaLangView(match[1]!, diagnostics: log));
      expect(log.warnings, isEmpty);
      expect(find.text('图解暂时无法显示'), findsNothing);
    }
  });

  testWidgets('开发预览页能展开源码', (t) async {
    t.view.physicalSize = const Size(420, 1100);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(const MaterialApp(home: GugaPreviewPage()));
    await t.pumpAndSettle();
    await t.tap(find.text('查看源码').first);
    await t.pumpAndSettle();
    expect(find.text(gugaPreviewExamples.first.source), findsOneWidget);
    await t.tap(find.text('收起源码').first);
    await t.pumpAndSettle();
    expect(find.text(gugaPreviewExamples.first.source), findsNothing);
  });

  for (final sample in gugaPreviewExamples) {
    testWidgets('预览样例 ${sample.name} 浅色和深色', (t) async {
      final log = GugaLangDiagnostics();
      for (final mode in Brightness.values) {
        await show(
          t,
          GugaLangView(sample.source, diagnostics: log),
          mode: mode,
        );
        expect(log.warnings, isEmpty);
        expect(find.text('图解暂时无法显示'), findsNothing);
      }
    });
  }

  testWidgets('布局、文字、图标、列表、行内样式及 block 宽度', (t) async {
    final log = GugaLangDiagnostics();
    await show(
      t,
      GugaLangView(r'''
      {@state x=0}
      <box padding={10} gap={11} radius={12} background="surface-secondary" clip>
        <title size="xl" color="#3355aa" textAlign="center" tabularNums>主标题</title>
        <caption textAlign="right">副标题</caption>
        <row align="center" justify="between" gap={6}>
          <icon name="check" size={18}/><spacer/><text weight="bold">尾</text>
        </row>
        <col gap={4}><text>**重点** `代码` \(x^2\)</text><divider/></col>
        <row wrap><column><text>换行</text></column></row>
        <grid columns={2}><grid-item>甲</grid-item><grid-item>乙</grid-item></grid>
        <list marker="number" connector="solid"><list-item>一</list-item><list-item>二</list-item></list>
        <button block variant="solid" onClick={()=>x=x+1}>确认</button>
        <button variant="ghost" disabled onClick={()=>x=0}>禁用</button>
        <math block value="x^2"/>
      </box>''', diagnostics: log),
    );
    expect(log.warnings, isEmpty);
    final title = t.widget<Text>(find.text('主标题'));
    expect(title.style!.color, const Color(0xff3355aa));
    expect(title.style!.fontSize, 23);
    expect(title.textAlign, TextAlign.center);
    expect(t.widget<Text>(find.text('副标题')).textAlign, TextAlign.end);
    expect(
      t.getTopLeft(find.text('副标题')).dy - t.getBottomLeft(find.text('主标题')).dy,
      11,
    );
    expect(t.getSize(find.widgetWithText(TextButton, '确认')).width, 340);
    expect(
      t.widget<TextButton>(find.widgetWithText(TextButton, '禁用')).onPressed,
      isNull,
    );
    // 同一位置仍需一个勾号，改为验证实际绘制的线性图标和尺寸。
    final check = find.byWidgetPredicate(
      (w) =>
          w is CustomPaint &&
          w.painter is GugaIconPainter &&
          (w.painter as GugaIconPainter).name == 'check',
    );
    expect(check, findsOneWidget);
    expect(t.getSize(check), const Size.square(18));
    expect(find.text('1'), findsOneWidget);
    expect(find.textContaining('重点', findRichText: true), findsWidgets);
  });

  testWidgets('错误类型回落，未知属性只记入诊断', (t) async {
    final log = GugaLangDiagnostics();
    await show(
      t,
      GugaLangView(
        '''<card extra="x" gap={{a:1}}>
      <text size={false} color={[]} bogus={1}>有效内容</text>
      <metric label={5} value={true} digits="x"/>
      <slider min="bad" max={[]} label={false}/><button block={[]}>继续</button>
      <svg viewBox="invalid"><circle r={null} foo={1}/></svg></card>''',
        diagnostics: log,
      ),
    );
    expect(find.text('有效内容'), findsOneWidget);
    expect(find.text('继续'), findsOneWidget);
    for (final name in ['extra', 'bogus', 'foo']) {
      expect(log.warnings.any((s) => s.contains(name)), isTrue);
    }
  });

  testWidgets('SVG 继承样式、颜色、透明度、标记及简写', (t) async {
    await show(
      t,
      const GugaLangView('''<svg viewBox="0 0 200 90">
      <defs><marker id="head" viewBox="0 0 8 8"><path d="M0 0 L8 4 L0 8 Z" fill="context-stroke"/></marker></defs>
      <g color="#264466" stroke="currentColor" strokeWidth={2} strokeDasharray="3 4" strokeLinecap="round"
         fill="rgba(100,120,140,0.5)" fillOpacity={0.6} opacity={0.7}
         fontSize="16" fontWeight="bold" textAnchor="middle" dominantBaseline="central">
        <line x2={35} y2={30} markerEnd="url(#head)"/>
        <ellipse cx={4} cy={3} rx={5} ry={6}/><text x={20} y={40}>甲</text>
      </g>
      <arrow from={[20,40]} to={[30,55]} label="注"/><label at={[90,30]} text="乙"/>
      <polyline points={[[1,2],[3,4]]}/></svg>'''),
    );
    final canvas = svg(t, 0);
    final nodes = shapes(canvas);
    final group = nodes.first as SafeSvgGroup;
    expect(group.style.opacity, .7);
    final style = group.children.first.style;
    expect(style.stroke, const Color(0xff264466));
    expect(style.strokeWidth, 2);
    expect(style.strokeLinecap, 'round');
    expect(style.strokeDasharray, [3, 4]);
    expect(style.fillOpacity, .6);
    expect(style.fill!.a, closeTo(.5, .01));
    expect(style.markerEnd, 'head');
    expect(canvas.doc.markers.keys, containsAll(['head', 'arrow']));
    final text = group.children.last.style;
    expect(text.fontSize, 16);
    expect(text.fontWeight, 700);
    expect(text.textAnchor, 'middle');
    expect(text.dominantBaseline, 'central');
    expect(nodes[1].style.markerEnd, 'arrow');
    expect(canvas.doc.labels, ['甲', '注', '乙']);
  });

  testWidgets('滑块每帧一次求值，更新相关 SVG 和读数，静态图保持原实例', (t) async {
    final log = GugaLangDiagnostics();
    await show(
      t,
      GugaLangView(
        '''{@state x=1}<slider bind:value={x} min={0} max={10}/>
      <svg viewBox="0 0 340 50"><circle cx={x*10} cy={20} r={4}/></svg>
      <svg viewBox="0 0 340 50"><rect width={5} height={5}/></svg>
      <text>读数{x}</text><metric label="数量" value={x} digits={0}/>''',
        diagnostics: log,
      ),
    );
    final still = svg(t, 1);
    final slider = find.byType(Slider);
    final onChanged = t.widget<Slider>(slider).onChanged!;
    onChanged(2);
    onChanged(3);
    onChanged(4);
    expect(log.evaluations, 1);
    await t.pump();
    expect(log.evaluations, 2);
    expect((shapes(svg(t, 0)).single as SafeSvgCircle).cx, 40);
    expect(find.text('读数4'), findsOneWidget);
    expect(svg(t, 1), same(still));
    await t.dragFrom(t.getCenter(slider), const Offset(95, 0));
    await t.pumpAndSettle();
    final v = t.widget<Slider>(slider).value;
    expect(v, greaterThan(4));
    expect((shapes(svg(t, 0)).single as SafeSvgCircle).cx, 10 * v);
    expect(find.text('读数${v.toInt()}'), findsOneWidget);
    expect(svg(t, 1), same(still));
  });

  testWidgets('stepper、分段、复选框和按钮事件更新同一份状态', (t) async {
    await show(
      t,
      const GugaLangView('''{@state n=0}{@state s="a"}{@state checked=false}
      <stepper bind:value={n} min={0} max={3}/><segmented options={["a","b"]} bind:value={s}/>
      <checkbox bind:value={checked} label="启用"/><text>{n}-{s}-{checked}</text>
      <button onClick={()=>(n=2,s="a")}>组合</button>'''),
    );
    for (final key in [
      'guga-step-next-n',
      'guga-seg-s-b',
      'guga-checkbox-checked',
    ]) {
      await t.tap(find.byKey(ValueKey(key)));
      await t.pumpAndSettle();
    }
    expect(find.text('1-b-true'), findsOneWidget);
    await t.tap(find.text('组合'));
    await t.pumpAndSettle();
    expect(find.text('2-a-true'), findsOneWidget);
  });

  testWidgets('流式先占位，标签完成后就地展示，前后正文和旧围栏保持原位置', (t) async {
    const start = '前文\n```guga\n<text>图中</text>\n';
    await show(
      t,
      const Answer(
        '前文\n```guga\n<te',
        streaming: true,
        uiLanguage: UiLanguage.v2,
      ),
    );
    expect(find.text('正在绘制图解'), findsOneWidget);
    expect(find.text('图中'), findsNothing);
    await show(
      t,
      const Answer(start, streaming: true, uiLanguage: UiLanguage.v2),
    );
    expect(find.text('正在绘制图解'), findsNothing);
    expect(find.text('图中'), findsOneWidget);
    await show(
      t,
      Answer(
        '$start```\n后文\n```guga-ui\nold\n```\n```svg\n<svg viewBox="0 0 100 60"><circle cx="50" cy="25" r="10"/></svg>\n```',
        uiLanguage: UiLanguage.v2,
        streaming: true,
        uiBuilder: (body, i, streaming, _) => Text('旧$i:${body.trim()}'),
      ),
    );
    expect(find.text('正在绘制图解'), findsNothing);
    expect(
      t.getTopLeft(find.text('图中')).dy,
      greaterThan(t.getTopLeft(find.text('前文', findRichText: true).first).dy),
    );
    expect(
      t.getTopLeft(find.text('图中')).dy,
      lessThan(t.getTopLeft(find.text('后文', findRichText: true).first).dy),
    );
    expect(find.text('旧0:old'), findsOneWidget);
    expect(find.byType(SvgDiagramCard), findsOneWidget);
  });

  testWidgets('legacy 模式将新围栏保留为代码', (t) async {
    await show(t, const Answer('```guga\n<text>源码</text>\n```'));
    expect(find.byType(CodeCard), findsOneWidget);
    expect(find.byType(GugaLangView), findsNothing);
  });
  for (final src in ['<unknown/>', '<text>{null.x}</text>']) {
    testWidgets('失败时正文保留，展开查看位置与原文 $src', (t) async {
      await show(
        t,
        Answer('前文\n```guga\n$src\n```\n后文', uiLanguage: UiLanguage.v2),
      );
      expect(find.text('图解暂时无法显示'), findsOneWidget);
      expect(find.textContaining('第 1 行第'), findsNothing);
      expect(find.text('后文', findRichText: true), findsWidgets);
      expect(find.text('$src\n'), findsNothing);
      await t.tap(find.text('图解暂时无法显示'));
      await t.pumpAndSettle();
      expect(find.textContaining('第 1 行第'), findsOneWidget);
      expect(find.text('复制源码'), findsOneWidget);
      expect(find.text('$src\n'), findsOneWidget);
    });
  }

  testWidgets('原生注册表渲染数据、图表、代码和本机组件', (t) async {
    final log = GugaLangDiagnostics();
    await show(
      t,
      GugaLangView(
        '''
      {@const series=[{label:"A",value:2,color:"blue"},{label:"B",value:3,color:"green"}]}
      <table columns={["甲","乙"]} rows={[[1,2]]}/>
      <bar_chart series={series}/><donut_chart center={5} series={series}/>
      <line_chart points={series}/>
      <code lang="dart" source="final v = 3;"/>
      <cells items={[1,2,3]}/>
      <matrix values={[[1,2],[3,4]]}/>
      <graph nodes={[{id:"a",label:"A",x:0.25,y:0.5},{id:"b",label:"B",x:0.75,y:0.5}]} edges={[{from:"a",to:"b"}]}/>
      <function_plot x={[-2,2]} fns={[{y:{ref:"x"},color:"blue"}]}/>
      <timeline/><week_grid/>
      <lookup method="linear" items={[1,2,3]} target={2}/>
      <select options={["A","B"]} value="B"/>
    ''',
        term: Workbook.initial().active,
        diagnostics: log,
      ),
    );
    expect(log.warnings, isEmpty);
    expect(find.byType(Table), findsWidgets);
    expect(find.text('图解暂时无法显示'), findsNothing);
  });

  testWidgets('运行中事件出错只替换当前围栏', (t) async {
    await show(
      t,
      const GugaLangView(
        '{@state n=0}<button onClick={()=>n=null.x}>触发</button>',
      ),
    );
    await t.tap(find.text('触发'));
    await t.pumpAndSettle();
    expect(find.text('图解暂时无法显示'), findsOneWidget);
    expect(find.textContaining('第 1 行第'), findsNothing);
    await t.tap(find.text('图解暂时无法显示'));
    await t.pumpAndSettle();
    expect(find.textContaining('第 1 行第'), findsOneWidget);
  });

  testWidgets('异常数据属性不能破坏相邻组件', (t) async {
    await show(
      t,
      const GugaLangView('''
      <slider step={0} min={1} max={1}/>
      <segmented options={{}}/><select options={null}/>
      <table columns={1} rows={true}/>
      <matrix values={{}}/><line_chart points={false}/>
      <cells items="invalid"/><graph nodes={{}}/>
      <code lang={false} source={3}/><progress value={[]}/>
      <text>下一个区块</text>'''),
    );
    expect(find.text('下一个区块'), findsOneWidget);
  });

  test('登记的组件名与属性表一致', () {
    expect(gugaComponentNames, gugaComponentProperties.keys.toSet());
    expect(
      gugaComponentProperties['slider'],
      containsAll(['marks', 'bind:value', 'onChange']),
    );
  });
}
