import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';

void main() {
  const ok =
      '<card title="A"><text>第一段</text></card>\n<metric label="分数" value={90}/>\n';
  for (final bad in [
    '<timeline2 items={[1]}/>',
    '<text>{missing}</text>',
    '<text>{[1].foo()}</text>',
    '{@const a=[1]}<text>{a.foo()}</text>',
  ]) {
    test('独立错误留下诊断 $bad', () {
      final source = '$ok$bad<caption>尾部</caption>';
      final report = inspectGuga(source);
      expect(report.failed, isFalse, reason: report.summary);
      expect(report.warnings.single, contains('第 3 行'));
      final nodes = GugaParser().parse(source).evaluate().nodes;
      expect(nodes.map((n) => n.type), [
        'card',
        'metric',
        '#omitted',
        'caption',
      ]);
      expect(nodes[1].props['value'], 90);
    });
  }
  test('嵌套错误不丢同级及交互，前缀未闭合不报错', () {
    const start = '{@state x=1}<card><stepper bind:value={x}/><text>{x}</text>';
    final session = GugaPrefixSession();
    expect(
      session.preview('$start<other a="')!.allNodes.map((n) => n.type),
      isNot(contains('#omitted')),
    );
    final r = session.finish('$start<other/><caption>末尾</caption></card>');
    final next = r.nodes.single.children.first.events['onChange']!(3);
    expect(next.nodes.single.children[1].text, '3');
    expect(next.nodes.single.children.last.text, '末尾');
    expect(next.nodes.single.children[2].type, '#omitted');
  });
  test('父节点不能冒充兄弟', () {
    expect(
      () => GugaParser().parse('<table><part>说明</part></table>'),
      throwsA(isA<GugaLangException>()),
    );
  });
  test('非布局父节点不能吞掉子节点提示', () {
    for (final bad in ['<part/>', '<text>{a.unknown()}</text>']) {
      final r = inspectGuga(
        '{@const a=[1]}<text>正常</text><metric value={7}>$bad</metric>',
      );
      expect(r.failed, isTrue, reason: bad);
    }
  });
  test('纯文本容器可独立保留，动态成员错误等待标签闭合', () {
    for (final s in ['<card>说明</card><untitled/>', '<card>说明<other/></card>']) {
      expect(inspectGuga(s).failed, isFalse);
    }
    const s = '{@const a=[1]}<text>正常</text><text>{a.foo()}';
    final prefix = GugaParser().parsePrefix(s).evaluate();
    expect(prefix.nodes.single.text, '正常');
  });
  test('缺失控件检查子图依赖，编辑时不能用损坏的控件充数', () {
    const base =
        '{@state x=1,y=2}<slider bind:value={x}/><stepper bind:value={y}/>';
    final bad = base.replaceFirst('<slider', '<slider label={missing}');
    expect(
      inspectGuga('$bad<svg><circle cx={x} cy={20} r={2}/></svg>').failed,
      isTrue,
    );
    const output = '<metric value={y}/>';
    expect(inspectGuga('$bad$output').failed, isFalse);
    final r = inspectGuga('$bad$output', editSource: '$base$output');
    expect(r.editLosses, isNotEmpty);
  });
  test('唯一控件、主体、共享数据或不可靠边界、数值及越界错误保留整图失败', () {
    for (final source in [
      '<text>说明</text><slider bind:value={x}/>',
      '{@state x=1}<text>{x}</text><slider label={bad} bind:value={x}/>',
      '<text>说明</text><plot curves={missing}/>',
      '<card><text>说明</text><svg><other/></svg></card>',
      '<text>说明</text><other>{@const x=2}</other><text>{x}</text>',
      '<text>说明</text>{@const x=missing}<text>{x}</text>',
      '<text>说明</text><other>',
      '$ok<text>{(1).toFixed(999)}</text>',
      '$ok<progress value={-1}/>',
      '$ok<tiles values={[[1]]} focus={1}/>',
      '$ok<metric value={1/0}/>',
      '<card><other/></card>',
    ]) {
      expect(inspectGuga(source).failed, isTrue, reason: source);
    }
  });
  testWidgets('补全只在点击提示后回填一次', (t) async {
    final questions = <String>[];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GugaLangView(
            '$ok<other/>',
            onDraftPrompt: (s) {
              questions.add(s);
              return true;
            },
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(questions, isEmpty);
    await t.tap(find.text('这里有一处内容没能显示 · 点此补全'));
    expect(questions.single, '请修改这张图，把没显示出来的那处补上，其他不变。');
  });
  for (final mode in Brightness.values) {
    testWidgets('窄屏大字提示和重开 $mode', (t) async {
      for (final key in [1, 2]) {
        await t.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: mode),
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
                child: SizedBox(
                  width: 320,
                  child: SingleChildScrollView(
                    child: GugaLangView('$ok<other/>', key: ValueKey(key)),
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(find.text('这里有一处内容没能显示'), findsOneWidget);
        expect(find.text('图解暂时无法显示'), findsNothing);
        expect(t.takeException(), isNull);
      }
    });
  }
}
