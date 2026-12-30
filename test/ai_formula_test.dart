import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/answer.dart';

void main() {
  testWidgets('多行对齐等式中的点乘单位和结果框保留排版', (t) async {
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Answer(r'''\[
\begin{aligned}
\left[\frac{w}{t_0}\right]
&=3+4-2\\
&=\boxed{5\ \text{N·m}}\\
&=5\ \text{kg\cdot m}^2/\text{s}^2
\end{aligned}
\]'''),
        ),
      ),
    );
    await t.pumpAndSettle();
    final math = t.widget<Math>(find.byType(Math));
    expect(math.parseError?.message, isNull);
    expect(
      find.textContaining(r'\begin{aligned}', findRichText: true),
      findsNothing,
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('行内及嵌套分式的文本字符沿用中文正文字体，保留数学排版', (t) async {
    for (final dark in [false, true]) {
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            fontFamily: 'BodyCjk',
            brightness: dark ? Brightness.dark : Brightness.light,
          ),
          home: const Scaffold(
            body: SizedBox(
              width: 280,
              child: Answer(
                r'行内 \(z\text{（度）}\)。'
                '\n\n'
                r'\[\boxed{\frac{a\text{（厘米）}}{t\text{（秒）}}=v_1}\]',
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byType(Math), findsNWidgets(2));
      final spans = t
          .widgetList<RichText>(
            find.descendant(
              of: find.byType(Math),
              matching: find.byType(RichText),
            ),
          )
          .map((r) => r.text);
      for (final char in ['（', '度', '）', '厘', '米', '秒']) {
        final style = spans.firstWhere((s) => s.toPlainText() == char).style!;
        expect([
          style.fontFamily,
          ...?style.fontFamilyFallback,
        ], contains('BodyCjk'));
      }
      expect(
        spans.firstWhere((s) => s.toPlainText() == 'z').style!.fontFamily,
        contains('KaTeX'),
      );
    }
  });

  testWidgets('矩阵和上下标里的非拉丁文本保留原结构', (t) async {
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Answer(
            r'\[\begin{matrix}\text{晨}&u_{\text{东}}\\\text{晚}&u_{\text{西}}\end{matrix}\]',
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.byType(Math), findsOneWidget);
    for (final text in ['晨', '东', '晚', '西']) {
      expect(find.text(text, findRichText: true), findsOneWidget);
    }
  });
  testWidgets('独立公式按实际宽度轻微缩小，超宽时保留字号并提示可横滑', (t) async {
    Future<void> render(double width, {double scale = 1}) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: SizedBox(
                width: width,
                child: const Answer(r'$$a=b+c^2=\boxed{75\,\text{km}}$$'),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
    }

    final formula = find.byType(Math);
    final hint = find.text('左右滑动查看完整公式');
    ScrollPosition position() =>
        t.state<ScrollableState>(find.byType(Scrollable)).position;
    double paintedWidth() =>
        t.getTopRight(formula).dx - t.getTopLeft(formula).dx;
    await render(700);
    final natural = t.getSize(formula).width;
    expect(t.getCenter(formula).dx, closeTo(350, .1));
    expect(paintedWidth(), closeTo(natural, .1));
    expect(hint, findsNothing);
    await render(natural * .92 + 20);
    expect(position().maxScrollExtent, 0);
    expect(paintedWidth(), closeTo(natural * .92, .1));
    expect(hint, findsNothing);
    await render(natural * .52, scale: 1.4);
    expect(paintedWidth(), greaterThan(natural * 1.2));
    expect(hint, findsOneWidget);
    await t.drag(find.byType(SingleChildScrollView), const Offset(-800, 0));
    await t.pumpAndSettle();
    expect(position().pixels, closeTo(position().maxScrollExtent, .1));
    await render(700);
    expect(hint, findsNothing);
    expect(position().maxScrollExtent, 0);
  });
}
