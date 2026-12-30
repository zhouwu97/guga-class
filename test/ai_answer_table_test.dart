import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_math_fork/flutter_math.dart' show Math;
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/answer_table.dart';
import 'package:guga_schedule/features/ai/answer_format.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart'
    show UiLanguage;
import 'package:markdown/markdown.dart' as md;

Future<RenderTable> _show(
  WidgetTester t,
  String text, {
  double width = 393,
  bool streaming = false,
  bool dark = false,
  double scale = 1,
}) async {
  await t.pumpWidget(
    MaterialApp(
      theme: dark ? ThemeData.dark() : null,
      home: Scaffold(
        body: SizedBox(
          width: width,
          child: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Answer(
              text,
              uiLanguage: UiLanguage.v2,
              streaming: streaming,
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
  return t.renderObject<RenderTable>(find.byType(Table));
}

const _grades = '''
| 科目 | 成绩变化 | 复盘判断 |
| --- | ---: | --- |
| 高数 | 72 → 88（+16） | 提升第二大。下学期重点检验能否把已有能力迁移到综合题和新题。 |
| 大学物理 | 70 → 78（+8） | 确实有进步，但当前分数仍最低。优先检查是概念、建模还是计算失分，再决定怎么补。 |
''';

void main() {
  testWidgets('同格两道行内式随正文折行，替换长式后可恢复窄列', (t) async {
    const source = r'''
| 项 | 说明 |
| --- | --- |
| 乙 | 给定 $s_1$ 以后检查全部数据的取值范围，最后求出 $r_1$。 |
''';
    for (final long in [false, true, false]) {
      final table = await _show(
        t,
        long
            ? source.replaceFirst(
                r'$r_1$',
                r'$\left(\frac{a+b}{c+d}\right)^2+\sqrt{x^2+y^2}+\frac{a^2+b^2+c^2+d^2}{x^2+y^2}=r_1$',
              )
            : source,
        width: 296,
        scale: 1.45,
      );
      expect(table.size.width, long ? greaterThan(296) : closeTo(296, .1));
      final math = find.byType(Math);
      expect(math, findsNWidgets(2));
      expect(
        t.getTopLeft(math.last).dy,
        greaterThan(t.getTopLeft(math.first).dy),
      );
      for (var i = 0; i < 2; i++) {
        expect(
          t.getSize(find.byType(TableFormula).at(i)),
          t.getSize(math.at(i)),
        );
      }
    }
  });

  testWidgets('窄屏混排根式、伸缩括号和分数时，整表横滑可查看各列的完整算式', (t) async {
    const source = r'''
| 项 | 化简 | 比较 | 结论 | 检查 |
| --- | --- | --- | --- | --- |
| 甲 | 先算 $\left(\dfrac{\sqrt{a^{2}+b^{2}}+\sqrt{u^{2}+v^{2}}}{\sqrt{a^{2}+u^{2}}+\sqrt{b^{2}+v^{2}}}\right)^{2}=\dfrac{\alpha^{2}}{\beta^{2}}$ 再确认 | $P_{\text{均值}}=\frac{1}{m}\sum_{k=1}^{m}\left(x_{k}-\overline{x}\right)^{2}$ | 比较大小 | 完成甲 |
| 乙 | 估算 \(T=\sqrt{\frac{\left(12.345+27.98\right)^2}{2}+\frac{\left(45.678+5.9\right)^2}{3}}\) | $m=\frac{12.4\times32.847+6.526\times128.62}{19.25\times22.653+28.68\times15.975}=\frac{x}{y}$ | 见正文 | 完成乙 |
''';
    for (final streaming in [true, false]) {
      for (final scale in [.86, 1.55]) {
        await t.pumpWidget(const SizedBox.shrink());
        final table = await _show(
          t,
          source,
          width: 304,
          streaming: streaming,
          scale: scale,
          dark: scale > 1,
        );
        final math = find.byType(Math);
        expect(math, findsNWidgets(4));
        final horizontal = t
            .stateList<ScrollableState>(find.byType(Scrollable))
            .map((s) => s.position)
            .where((p) => p.axis == Axis.horizontal && p.maxScrollExtent > .1)
            .toList();
        expect(horizontal, hasLength(1));
        expect(
          horizontal.single.maxScrollExtent,
          closeTo(table.size.width - 304, .1),
        );
        for (var i = 0; i < 4; i++) {
          final formula = math.at(i);
          expect(t.widget<Math>(formula).parseError, isNull);
          final cell = table.row(1 + i ~/ 2).elementAt(1 + i % 2);
          final box = cell.localToGlobal(Offset.zero) & cell.size;
          final frame = find.ancestor(
            of: formula,
            matching: find.byType(TableFormula),
          );
          expect(t.getSize(frame), t.getSize(formula));
          expect(box.contains(t.getTopLeft(formula)), isTrue);
          expect(box.contains(t.getBottomRight(formula)), isTrue);
        }
        await t.timedDragFrom(
          Offset(172, t.getCenter(math.first).dy),
          Offset(-table.size.width, 0),
          const Duration(milliseconds: 300),
        );
        await t.pumpAndSettle();
        final end = table.row(2).last;
        expect(
          end.localToGlobal(end.size.topRight(Offset.zero)).dx,
          closeTo(304, .1),
        );
        expect(t.takeException(), isNull);
      }
    }
  });

  testWidgets('聊天正文在生成中和完成后均保留原来的单换行', (t) async {
    const text = '田野调查\n天文摄影\nAlpha 37';
    for (final streaming in [true, false]) {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Answer(text, uiLanguage: UiLanguage.v2, streaming: streaming),
          ),
        ),
      );
      await t.pump();
      expect(find.text(text, findRichText: true), findsOneWidget);
      expect(find.text('田野调查 天文摄影 Alpha 37', findRichText: true), findsNothing);
    }
  });

  testWidgets('Markdown 表格的行内公式保留绝对值和后续列，流式与回放一致', (t) async {
    const text = r'''
| 条件 | 运算 | 结果 |
| --- | --- | --- |
| 甲 | $|x-y| < 3$ | 保留甲 |
| 乙 | \(a+|b|\) | 保留乙 |
| 丙 | $\|z\|$ | 保留丙 |
''';
    for (final streaming in [true, false]) {
      final table = await _show(t, text, streaming: streaming);
      expect(table.columns, 3);
      expect(table.rows, 4);
      for (final (i, value) in ['保留甲', '保留乙', '保留丙'].indexed) {
        final last = table.row(i + 1).last;
        final label = find.text(value, findRichText: true);
        expect(label, findsWidgets);
        expect(
          t.getTopLeft(label.first).dx,
          closeTo(last.localToGlobal(Offset.zero).dx + 6, .1),
        );
      }
      expect(find.byType(Math), findsNWidgets(3));
      for (final widget in t.widgetList<Math>(find.byType(Math))) {
        expect(widget.parseError, isNull);
      }
      expect(copyableReply(text), text);
    }
  });

  testWidgets('窄屏长公式随整张表横滑到末尾，行内无需单独滑动', (t) async {
    const source = r'''
| 编号 | 折后合计 | 说明 |
| --- | --- | --- |
| A | $P=36\times 8+72\times 5-64=288+360-64=584$ | 核对折扣的有效时间和使用范围 |
| B | \(Q=13\times 7+18\times 5-12=91+90-12=169\) | 重新计算 |
''';
    for (final streaming in [true, false]) {
      await t.pumpWidget(const SizedBox.shrink());
      final table = await _show(t, source, width: 320, streaming: streaming);
      final formulas = find.byType(Math);
      expect(formulas, findsNWidgets(2));
      final scrolls = t
          .stateList<ScrollableState>(find.byType(Scrollable))
          .map((s) => s.position)
          .where((p) => p.axis == Axis.horizontal && p.maxScrollExtent > .1)
          .toList();
      expect(scrolls, hasLength(1));
      expect(table.size.width, greaterThan(320));
      expect(
        scrolls.single.maxScrollExtent,
        closeTo(table.size.width - 320, .1),
      );
      expect(
        table.row(1).last.size.height,
        greaterThan(table.row(1).first.size.height),
      );
      for (var i = 0; i < 2; i++) {
        final cell = table.row(i + 1).elementAt(1);
        expect(
          t.getSize(formulas.at(i)).width,
          lessThanOrEqualTo(cell.size.width - 12 + .1),
        );
      }
      final last = table.row(2).last;
      double right() => last.localToGlobal(last.size.topRight(Offset.zero)).dx;
      expect(right(), greaterThan(320));
      await t.timedDragFrom(
        Offset(180, t.getCenter(formulas.first).dy),
        Offset(-table.size.width, 0),
        const Duration(milliseconds: 300),
      );
      await t.pumpAndSettle();
      expect(right(), closeTo(320, .1));
      expect(t.getRect(formulas.first).right, lessThanOrEqualTo(320));
      expect(t.getRect(formulas.last).right, lessThanOrEqualTo(320));
    }
  });

  testWidgets('放大后五列表格公式完整，超宽表仍能长按选中文字', (t) async {
    final table = await _show(
      t,
      r'''| 项 | 运算 | 值 | 说明 | 备注 |
| --- | --- | --- | --- | --- |
| A | 计算 $z_{1}=12+16+25+15+14+17=99$ | 99 | 完成 | 已核实 |
''',
      width: 320,
      scale: 1.4,
    );
    final formula = find.byType(Math);
    expect(formula, findsOneWidget);
    final inner = find.descendant(
      of: find.byType(Table),
      matching: find.byType(Scrollable),
    );
    for (final state in t.stateList<ScrollableState>(inner)) {
      if (state.position.axis == Axis.horizontal) {
        expect(state.position.maxScrollExtent, closeTo(0, .1));
      }
    }
    final header = table.row(0).elementAt(1);
    await t.longPressAt(header.localToGlobal(const Offset(14, 15)));
    await t.pumpAndSettle();
    final controller = t
        .widgetList<EditableText>(find.byType(EditableText))
        .map((item) => item.controller)
        .firstWhere((controller) => controller.text == '运算');
    expect(controller.selection.isCollapsed, isFalse);
  });

  testWidgets('Markdown 表头及代码中的竖线不拆列，转义和普通文字不改写', (t) async {
    final table = await _show(t, r'''正文 `x|y` 原样。

$|a|$ | 例子 | 判断
:--- | ---: | ---
一 | `x|y` | 正常
二 | ``a`|b`` | 完整
三 | `c\|d` | 保留
四 | 甲\|乙 | 结束
''');
    expect(table.columns, 3);
    expect(table.rows, 5);
    expect(find.byType(Math), findsOneWidget);
    for (final value in [
      '正文 x|y 原样。',
      'x|y',
      'a`|b',
      'c|d',
      '甲|乙',
      '正常',
      '完整',
      '保留',
      '结束',
    ]) {
      expect(find.text(value, findRichText: true), findsWidgets, reason: value);
    }
  });

  test('表格只保护完整行内范围，分隔符、已有转义和表外内容遵循原语法', () {
    String render(String input, md.ExtensionSet syntax) => md.markdownToHtml(
      input,
      extensionSet: syntax,
      inlineSyntaxes: [FormulaSyntax(), CjkStrongSyntax()],
    );
    const plain = r'''价格 $5 | $8，正文 `a|b` 与 $|s|$。

左 | 中 | 右
--- | --- | ---
$12.50 | $x$ | 原价
甲\|乙 | `m\|n` | \(\|q\|\)
未闭合 ` | 正文 | 结束
未闭合 $ | 正文 | 结束
\$ | 普通文字 | 完整

```txt
$|x|$ | 别拆分 | 仅作代码
```

`a|b` | 表头与分隔行不同宽
---|---|---|---
普通文本 | 保持不变''';
    expect(
      render(plain, answerMarkdownSet),
      render(plain, md.ExtensionSet.gitHubFlavored),
    );
    const raw = r'''左 | 中 | 右
---|---|---
$|x|$ | ``p`|q`` | \(\left|z\right|\)
普通 | `a\\|b` | 结束''';
    const escaped = r'''左 | 中 | 右
---|---|---
$\|x\|$ | ``p`\|q`` | \(\left\|z\right\|\)
普通 | `a\\\|b` | 结束''';
    expect(
      render(raw, answerMarkdownSet),
      render(escaped, md.ExtensionSet.gitHubFlavored),
    );
  });

  testWidgets('Markdown 成绩变化不折行，科目按最长单元格收窄，判断占剩余宽度', (t) async {
    // 测试字体 Ahem 的数字与空格都占一个汉字宽。
    final table = await _show(t, _grades, scale: .8);
    final row = table.row(1).toList();
    expect(
      row[1].size.height,
      row[0].size.height,
      reason: '72 → 88（+16）应与高数一样只占一行',
    );
    final longest = table.column(0).last;
    expect(
      row[0].size.width,
      closeTo(longest.getMaxIntrinsicWidth(double.infinity), 1),
    );
    expect(row[2].size.width, greaterThan(393 / 3));
    expect(table.size.width, closeTo(393, .01));
  });

  testWidgets('Markdown 的右对齐和居中标记也按左上对齐，流式与回放相同', (t) async {
    for (final streaming in [false, true]) {
      final grades = _grades.replaceFirst('--- |', ':---: |');
      final table = await _show(
        t,
        streaming ? '分科对比\n\n$grades' : grades,
        streaming: streaming,
      );
      final row = table.row(1).toList();
      for (final cell in row) {
        expect(
          cell.localToGlobal(Offset.zero).dy,
          row[0].localToGlobal(Offset.zero).dy,
        );
      }
      for (final label in ['科目', '成绩变化', '70 → 78（+8）']) {
        final text = find.text(label, findRichText: true).first;
        final col = label == '科目' ? 0 : 1;
        expect(
          t.getTopLeft(text).dx,
          closeTo(row[col].localToGlobal(Offset.zero).dx + 6, .1),
        );
      }
    }
  });

  testWidgets('图解四列混排的科目和数值不折行，说明占一半以上', (t) async {
    final table = await _show(t, '''
```guga
<table columns={["科目","之前","现在","说明"]} rows={[
  ["高数",72,88,"提升第二大。下学期重点检验能否把已有能力迁移到综合题和新题。"],
  ["大学物理",70,78,"确实有进步，但当前分数仍最低。优先检查是概念、建模还是计算失分，再决定怎么补。"]
]}/>
```
''', width: 357);
    final row = table.row(2).toList();
    expect(row[0].size.height, row[1].size.height, reason: '大学物理与分数应同为单行');
    expect(row[3].size.width, greaterThan(357 / 2));
    for (final cell in row) {
      expect(
        cell.localToGlobal(Offset.zero).dy,
        row[0].localToGlobal(Offset.zero).dy,
      );
    }
  });

  testWidgets('多个长文字列按内容比例使用余宽，差异大时仍能在屏内读完', (t) async {
    for (final ratio in [2, 4]) {
      final table = await _show(t, '''
| 科目 | 分析 | 建议 |
| --- | --- | --- |
| 物理 | ${'检验概念和建模步骤' * 3} | ${'先订正再独立回做题' * 3 * ratio} |
''');
      final row = table.row(1).toList();
      expect(table.size.width, closeTo(393, .01));
      expect(
        row[2].size.width / row[1].size.width,
        closeTo(ratio.toDouble(), .2),
      );
    }
  });

  testWidgets('五列宽表和短列总宽超出视口时，可以横滑到最右列', (t) async {
    for (final source in [
      '''
| 科目 | 前 | 后 | 变化 | 说明 |
| --- | --- | --- | --- | --- |
| 物理 | 70 | 78 | +8 | 优先检查是概念、建模还是计算失分，再决定怎么补。 |
''',
      '''
| 课程 | 进展 | 诊断 | 下一步 |
| --- | --- | --- | --- |
| 高数 | ${'综合题迁移' * 16} | ${'分步检查' * 18} | ${'独立回做' * 16} |
''',
      '''
```guga
<table columns={["科目","成绩变化","提升目标","说明"]} rows={[["大学物理","70 → 78（+8）","78 → 92（+14）","先检查概念和建模，再决定怎么补。"]]}/>
```
''',
      '''
```guga
<table columns={["科目","之前","现在","变化","说明"]} rows={[["物理",70,78,"+8","优先检查是概念、建模还是计算失分，再决定怎么补。"]]}/>
```
''',
    ]) {
      // 各表从自己的起点开始，避免复用上一张表已滑到底的 ScrollPosition。
      await t.pumpWidget(const SizedBox.shrink());
      final table = await _show(t, source);
      expect(table.size.width, greaterThan(393), reason: source);
      final end = table.row(1).last;
      double right() => end.localToGlobal(end.size.topRight(Offset.zero)).dx;
      expect(right(), greaterThan(393));
      await t.dragFrom(const Offset(280, 40), const Offset(-600, 0));
      await t.pumpAndSettle();
      expect(right(), closeTo(393, .1));
    }
  });

  testWidgets('试行频次能完整显示，放大后只允许超过半宽的内容折行', (t) async {
    for (final scale in [.75, 1.4]) {
      final table = await _show(
        t,
        '''
| 方向 | 试行频次 | 怎么检查 |
| --- | --- | --- |
| 物理 | 每周 2 次 × 45 分钟 | 一次订正归因，一次独立做同类新题。 |
''',
        width: 340,
        scale: scale,
      );
      final row = table.row(1).toList();
      expect(table.size.width, closeTo(340, .01));
      if (scale < 1) {
        expect(row[1].size.height, row[0].size.height);
        expect(
          row[1].size.width,
          closeTo(row[1].getMaxIntrinsicWidth(double.infinity), 1),
        );
      } else {
        expect(row[1].size.height, greaterThan(row[0].size.height));
      }
    }
  });
}
