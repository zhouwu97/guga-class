import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/answer.dart';

void main() {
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
}
