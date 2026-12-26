import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/ai/generative_ui/svg_view.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

Future<void> _feed(
  WidgetTester t,
  String source, {
  GugaLangDiagnostics? log,
  bool open = true,
  bool live = true,
  bool reduced = false,
}) => t.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: GugaLangView(
            source,
            streaming: live,
            incomplete: open,
            diagnostics: log,
          ),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('同一处错误从流式到结束和重开保持原位，滑块继续联动', (t) async {
    const src =
        '{@state x=1}<card><slider min={0} max={4} bind:value={x}/>'
        '<odd/><text>读数 {x*2}</text>';
    for (final phase in [0, 1, 2]) {
      if (phase == 2) await t.pumpWidget(const SizedBox());
      final open = phase == 0;
      await _feed(t, open ? '$src<cap' : '$src</card>', open: open, live: open);
      await t.pumpAndSettle();
      final hint = find.text('这里有一处内容没能显示');
      expect(hint, findsOneWidget);
      expect(find.textContaining('odd'), findsNothing);
      final slider = find.byType(Slider);
      expect(t.getCenter(hint).dy, greaterThan(t.getCenter(slider).dy));
      expect(t.getCenter(hint).dy, lessThan(t.getCenter(find.text('读数 2')).dy));
      final change = t.widget<Slider>(slider).onChanged;
      if (open) {
        expect(change, isNull);
      } else {
        change!(3);
        await t.pumpAndSettle();
        expect(find.text('读数 6'), findsOneWidget);
        expect(hint, findsOneWidget);
      }
    }
  });

  final parser = GugaParser();
  const start = '<card><title>A</title>';
  for (final tail in [
    '<bo',
    '<box width={2',
    '<box width="24>',
    r'<text color={`a${2 + 3}`}',
    '{@state a=2',
    '{@const v=[{x:"}"}]',
    '{1+2',
    '{#each [1] as v',
    '{#if true',
    '</ca',
    '{#if true}<text>A</text>{:else i',
  ]) {
    test('容错保留完整标题，严格模式拒绝 $tail', () {
      final template = parser.parsePrefix('$start$tail');
      expect(template.stateNames, isEmpty);
      final root = template.evaluate().nodes.single;
      expect(root.children.first.text, 'A');
      expect(root.children.length, tail.startsWith('{#if true}') ? 2 : 1);
      expect(
        () => parser.parse('$start$tail'),
        throwsA(isA<GugaLangException>()),
      );
    });
  }

  test('前缀闭合嵌套标签与循环条件，结构路径不会因前一轮新增子节点而偏移', () {
    const src = '```guga\n<card>{#each [0,1] as n,i}{#if true}<text>{i}</text>';
    final first = parser.parsePrefix(src).evaluate().nodes.single.children;
    final next = parser
        .parsePrefix('$src<box/><caption>Y</caption>{/if}{/each}')
        .evaluate()
        .nodes
        .single
        .children;
    expect(first.map((n) => n.text), ['0', '1']);
    expect(next[3].path, first[1].path);
    expect(next.map((n) => n.path).toSet(), hasLength(6));
    expect(
      parser
          .parsePrefix('<card>{#if false}A{:else if true}B{:else}C')
          .evaluate()
          .nodes
          .single
          .text,
      'B',
    );
  });

  test('初值只计算一次，后加声明与随机表达式和完整求值一致', () {
    final session = GugaPrefixSession();
    const src = '{@state a=[Math.random()]}<text>{a[0]}</text>';
    final first = session.preview(src)!;
    const next = '$src{@state b=Math.random()}<text>{b}</text>';
    final second = session.preview(next)!;
    final last = session.finish(next);
    expect(identical(first.state['a'], second.state['a']), isTrue);
    expect(identical(first.state['a'], last.state['a']), isTrue);
    expect(session.initializedStates, 2);
    expect(last.state, parser.parse(next).evaluate().state);
    expect(session.preview('<text>重置</text>')!.state, isEmpty);
  });

  testWidgets('节流只接收新边界，合并突发输入，闭合时取消挂起任务立即严格解析', (t) async {
    final log = GugaLangDiagnostics();
    await _feed(t, '<card', log: log);
    expect(log.prefixEvaluations, 0);
    await _feed(t, start, log: log);
    expect(log.prefixEvaluations, 1);
    await _feed(t, '$start<box', log: log);
    await t.pump(const Duration(milliseconds: 260));
    expect(log.prefixEvaluations, 1);
    await _feed(t, '$start<box>', log: log);
    expect(log.prefixEvaluations, 2);
    await _feed(t, '$start<box>{1}', log: log);
    await _feed(t, '$start<box>{1}\n', log: log);
    await t.pump(const Duration(milliseconds: 99));
    expect(log.prefixEvaluations, 2);
    await t.pump(log.throttle - const Duration(milliseconds: 99));
    expect(log.prefixEvaluations, 3);
    await _feed(t, '$start<box>{1}\n<text>', log: log);
    await _feed(
      t,
      '$start<box>{1}\n<text>B</text></box></card>',
      log: log,
      open: false,
    );
    expect(find.text('B'), findsOneWidget);
    expect(log.evaluations, 1);
    await t.pumpAndSettle();
    expect(log.prefixEvaluations, 3);
  });

  testWidgets('新内容淡入并上移，之前的标题复用，容器平滑增高', (t) async {
    final log = GugaLangDiagnostics()
      ..throttle = const Duration(milliseconds: 250);
    await _feed(t, start, log: log);
    await t.pumpAndSettle();
    // 慢解析会把限流延长至 250 ms。先过限流，再从新节点的首帧测动画。
    await t.pump(log.throttle);
    final old = t.widget(find.text('A'));
    final height = t.getSize(find.byType(AnimatedSize)).height;
    await _feed(t, '$start<text>B</text>', log: log);
    final entry = find.byKey(const ValueKey('guga-entry-/0/1'));
    double opacity() => t.widget<Opacity>(entry).opacity;
    expect(opacity(), 0);
    final y = t.getTopLeft(find.text('B')).dy;
    await t.pump(const Duration(milliseconds: 90));
    expect(opacity(), inExclusiveRange(0, 1));
    final mid = t.getSize(find.byType(AnimatedSize)).height;
    expect(mid, greaterThan(height));
    await t.pump(const Duration(milliseconds: 100));
    expect(opacity(), 1);
    expect(mid, lessThan(t.getSize(find.byType(AnimatedSize)).height));
    expect(y - t.getTopLeft(find.text('B')).dy, closeTo(4, .05));
    expect(t.widget(find.text('A')), same(old));
    await _feed(t, '$start<text>B</text>', log: log);
    expect(opacity(), 1);
  });

  testWidgets('循环新增兄弟时保持原行内文字元素和渲染对象', (t) async {
    const src = '<row>{#each ["甲","乙"] as item}<text>{item}</text>';
    final log = GugaLangDiagnostics()
      ..throttle = const Duration(milliseconds: 250);
    await _feed(t, src, log: log);
    await t.pumpAndSettle();
    await t.pump(log.throttle);
    final item = t.element(find.text('乙'));
    final box = t.renderObject(find.text('乙'));
    await _feed(t, '$src<icon name="check"/>', log: log);
    expect(log.prefixEvaluations, 2);
    expect(t.element(find.text('乙')), same(item));
    expect(t.renderObject(find.text('乙')), same(box));
    await t.pumpAndSettle();
  });

  testWidgets('截断的 Markdown 结束行不显示反引号', (t) async {
    const source = '```guga\n<text>A</text>\n``';
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Answer(source, streaming: true, uiLanguage: UiLanguage.v2),
        ),
      ),
    );
    expect(
      t.widget<GugaLangView>(find.byType(GugaLangView)).source,
      '<text>A</text>\n',
    );
    expect(find.text('A'), findsOneWidget);
    await t.pumpAndSettle();
  });

  testWidgets('SVG 新图元在单个画布上错开淡入，旧图元不重播', (t) async {
    const svg = '<svg viewBox="0 0 100 100"><circle cx="10" cy="10" r="4"/>';
    await _feed(t, svg);
    await t.pumpAndSettle();
    // 解析实际耗时超过一帧就会限流 250 ms，机器忙时也要先等过这段再喂。
    await t.pump(const Duration(milliseconds: 250));
    await _feed(t, '$svg<rect width="10" height="10"/><line x2="40" y2="40"/>');
    final canvas = t.widget<InlineSvgCanvas>(find.byType(InlineSvgCanvas));
    expect(canvas.reveals.length, 2);
    final anim = canvas.reveals.values.toList();
    expect(anim.map((a) => a.value), [0, 0]);
    await t.pump(const Duration(milliseconds: 90));
    expect(anim.last.value, inExclusiveRange(0, 1));
    expect(anim.first.value, greaterThan(anim.last.value));
    await t.pumpAndSettle();
    expect(anim.map((a) => a.value), [1, 1]);
    expect(t.widget(find.byType(InlineSvgCanvas)), same(canvas));
  });

  testWidgets('历史消息与减少动画直接展示，无入场或尺寸动画', (t) async {
    for (final history in [true, false]) {
      await _feed(
        t,
        '<box><text>直接显示</text><svg><circle r="3"/></svg></box>',
        open: !history,
        live: !history,
        reduced: !history,
      );
      expect(find.text('直接显示'), findsOneWidget);
      expect(find.byType(AnimatedSize), findsNothing);
      expect(
        find.descendant(
          of: find.byType(GugaLangView),
          matching: find.byType(Opacity),
        ),
        findsNothing,
      );
      expect(
        t.widget<InlineSvgCanvas>(find.byType(InlineSvgCanvas)).reveals,
        isEmpty,
      );
      // MaterialApp 首帧也会申请路由布局；检查动画的帧回调，并在同一时刻再布局一次。
      expect(t.binding.transientCallbackCount, 0);
      await t.pump();
      expect(t.binding.hasScheduledFrame, isFalse);
    }
  });

  testWidgets('流式期间禁用控件，严格解析通过后启用，交互产生的新节点直接出现', (t) async {
    const src = '''{@state x=0}{@state v="a"}{@state b=false}
<slider bind:value={x} min={0} max={4}/><segmented bind:value={v} options={["a","b"]}/>
<select bind:value={v} options={["a","b"]}/><checkbox bind:value={b} label="启用"/>
<button onClick={()=>x=2}>改变</button>{#if x>0}<title>已改变</title>{/if}''';
    await _feed(t, src);
    await t.pumpAndSettle();
    Slider slider() => t.widget<Slider>(find.byType(Slider));
    InkWell segment() =>
        t.widget<InkWell>(find.byKey(const ValueKey('guga-seg-v-b')));
    expect(slider().onChanged, isNull);
    expect(segment().onTap, isNull);
    expect(t.widget<TextButton>(find.byType(TextButton)).onPressed, isNull);
    expect(
      t
          .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .onChanged,
      isNull,
    );
    expect(
      t.widget<InkWell>(find.byKey(const ValueKey('guga-checkbox-b'))).onTap,
      isNull,
    );
    await _feed(t, src, open: false);
    expect(slider().onChanged, isNotNull);
    expect(segment().onTap, isNotNull);
    await t.tap(find.text('改变'));
    await t.pump();
    expect(slider().value, 2);
    expect(find.text('已改变'), findsOneWidget);
    expect(
      find.ancestor(of: find.text('已改变'), matching: find.byType(Opacity)),
      findsNothing,
    );
    await _feed(t, src, open: false, live: false);
    expect(slider().value, 2);
  });

  testWidgets('前缀声明异常保留上一帧，闭合后给出严格解析错误', (t) async {
    final log = GugaLangDiagnostics();
    await _feed(t, start, log: log);
    await t.pumpAndSettle();
    final ok = log.current;
    const broken = '$start{@const a=null.x}<text>{a}</text>';
    await _feed(t, broken, log: log);
    await t.pump(const Duration(milliseconds: 300));
    expect(log.current, same(ok));
    expect(find.text('A'), findsOneWidget);
    expect(find.text('图解暂时无法显示'), findsNothing);
    await _feed(t, '$broken</card>', log: log, open: false);
    expect(find.text('A'), findsOneWidget);
    expect(find.text('图解暂时无法显示'), findsNothing);
    await _feed(t, '$broken</card>', log: log, open: false, live: false);
    expect(find.text('图解暂时无法显示'), findsOneWidget);
    expect(log.evaluations, 1);
  });

  testWidgets('legacy 流式围栏始终保留原路径', (t) async {
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Answer(
            '```guga\n<title>A</title>',
            streaming: true,
            uiLanguage: UiLanguage.legacy,
          ),
        ),
      ),
    );
    expect(find.byType(GugaLangView), findsNothing);
  });
}
