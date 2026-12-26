import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_math_fork/ast.dart'
    show FracNode, LeftRightNode, MatrixNode, MultiscriptsNode;
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/generative_ui/formula.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/ai/generative_ui/parser.dart';
import 'package:guga_schedule/features/ai/generative_ui/protocol.dart';
import 'package:guga_schedule/features/ai/generative_ui/renderer.dart';
import 'package:guga_schedule/features/ai/generative_ui/state.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart'
    show UiLanguage;

Future<void> show(WidgetTester t, String source) async {
  await t.pumpWidget(MaterialApp(home: Scaffold(body: GugaLangView(source))));
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

Math formula(WidgetTester t) {
  final result = t.widget<Math>(find.byType(Math));
  expect(result.parseError, isNull);
  expect(result.ast, isNotNull);
  return result;
}

void main() {
  testWidgets('图解分式按真实解析结果排版，属性保留反斜杠，表达式先解一层', (t) async {
    const single = r'n=\frac{c}{v}';
    const doubleEscaped = r'n=\\frac{c}{v}';
    for (final (source, expected) in [
      (r'<math value="n=\\frac{c}{v}" block/>', doubleEscaped),
      (r'<math tex="n=\\frac{c}{v}"/>', doubleEscaped),
      (r'<math value={"n=\\frac{c}{v}"}/>', single),
      (r'<math tex={"n=\\\\frac{c}{v}"}/>', doubleEscaped),
      (r'<math value={`n=\\\\frac{c}{v}`}/>', doubleEscaped),
      (r'<math value="n=\frac{c}{v}"/>', single),
    ]) {
      final node = GugaParser().parse(source).evaluate().allNodes.single;
      expect(
        node.props['value'] ?? node.props['tex'],
        expected,
        reason: source,
      );
      await show(t, source);
      expect(
        formula(t).ast!.greenRoot.children.whereType<FracNode>(),
        hasLength(1),
      );
      expect(find.text(doubleEscaped), findsNothing);
    }
  });

  testWidgets('图解行内公式双写的上下标、左右括号正常排版', (t) async {
    await show(t, r'<text value="示例 \(\\alpha_i^2+\\left(x\\right)\)"/>');
    final nodes = formula(t).ast!.greenRoot.children;
    final scripts = nodes.whereType<MultiscriptsNode>().single;
    expect(scripts.sub, isNotNull);
    expect(scripts.sup, isNotNull);
    expect(nodes.whereType<LeftRightNode>(), hasLength(1));
  });

  testWidgets('行内公式的分隔符也多转义一层时仍能显示分式', (t) async {
    await show(t, r'<text value="折射率 \\(n=\\frac{c}{v}\\)"/>');
    expect(
      formula(t).ast!.greenRoot.children.whereType<FracNode>(),
      hasLength(1),
    );
  });

  testWidgets('图解矩阵正常与整段多转义都排成两行，行首字母不误判为命令', (t) async {
    for (final source in [
      r'<math value="\begin{matrix}a\\b\end{matrix}"/>',
      r'<math value="\\begin{matrix}a\\\\b\\end{matrix}"/>',
      r'<math tex={"\\begin{matrix}a\\\\b\\end{matrix}"}/>',
    ]) {
      await show(t, source);
      final matrix = formula(
        t,
      ).ast!.greenRoot.children.whereType<MatrixNode>().single;
      expect(matrix.rows, 2, reason: source);
      expect(matrix.cols, 1);
    }
  });

  test('正常矩阵、单双混用和无命令时逐字保留', () {
    for (final source in [
      r'\begin{matrix}a\\b\end{matrix}',
      r'\\frac{a}{b}+\alpha',
      r'\alpha+\\beta',
      r'\begin{matrix}a\\\beta\end{matrix}',
      r'x_1^2 + y_2^2',
      r'a\\ b\\[2pt]c',
      r'\\%+\\{1\\}',
      r'a\\\\b',
    ]) {
      expect(prepareGugaTex(source), source);
    }
  });

  testWidgets('vars 先归一再代入有色变量，交互更新后仍是分式', (t) async {
    await show(
      t,
      r'{@state x=2}<stepper bind:value={x} min={1} max={4}/>'
      r'<math value="\\frac{<<x:blue>>}{2}" vars={{x:x}}/>',
    );
    for (final x in [2, 3]) {
      if (x == 3) {
        await t.tap(find.byKey(const ValueKey('guga-step-next-x')));
        await t.pumpAndSettle();
      }
      expect(formula(t).ast!.greenRoot.children.single, isA<FracNode>());
      expect(find.bySemanticsLabel('公式 \\frac${x}2'), findsOneWidget);
    }
  });

  testWidgets('危险命令双写后仍拒绝排版，保留原文与现有公式上限', (t) async {
    for (final raw in [
      r'\\def\\x{1}',
      r'\\href{a}{b}',
      r'\\includegraphics{a}',
    ]) {
      await show(t, '<math value="$raw"/>');
      expect(find.byType(Math), findsNothing);
      expect(find.text(raw), findsOneWidget);
      await show(t, '<text value="\\($raw\\)"/>');
      expect(find.byType(Math), findsNothing);
      expect(find.text(raw), findsOneWidget);
    }
    expect(prepareGugaTex(r'\\alpha' * 286), isNull);
    expect(prepareGugaTex("\\\\alpha${'{}' * 49}"), isNull);
  });

  testWidgets('旧版 JSONL 检查和排版共用归一规则，保留原文与额外禁用命令', (t) async {
    GugaUiDocument parse(String tex) => parseGugaUiJsonl('''
{"kind":"start","version":1,"root":"r","state":{},"computed":{}}
{"kind":"node","id":"r","type":"card","props":{},"children":["n"]}
{"kind":"node","id":"n","type":"math","props":{"tex":${jsonEncode(tex)}}}
{"kind":"end"}
''');
    expect(() => parse(r'\\input{a}'), throwsA(isA<GugaUiProtocolException>()));
    const raw = r'\\frac{1}{2}';
    final doc = parse(raw);
    final controller = GugaUiController(doc);
    addTearDown(controller.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: GugaUiDocumentView(controller: controller)),
      ),
    );
    expect(formula(t).ast!.greenRoot.children.single, isA<FracNode>());
    expect(doc.nodes['n']!.props['tex'], raw);
  });

  testWidgets('排版不改消息、图解属性和复制结果，失败卡仍复制原始源码', (t) async {
    const source = r'<math value="n=\\frac{c}{v}"/>';
    const message = '前文\n```guga\n$source\n```\n尾段';
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Answer(message, uiLanguage: UiLanguage.v2)),
      ),
    );
    await t.pumpAndSettle();
    expect(
      formula(t).ast!.greenRoot.children.whereType<FracNode>(),
      hasLength(1),
    );
    expect(t.widget<Answer>(find.byType(Answer)).text, message);
    expect(
      t.widget<GugaLangView>(find.byType(GugaLangView)).source.trim(),
      source,
    );
    expect(copyableReply(message), '前文\n[互动图解]\n尾段');
    expect(copyableReply(message, uiLanguage: UiLanguage.legacy), message);

    const broken = '$source\n<unknown>';
    await show(t, broken);
    await t.tap(find.text('图解暂时无法显示'));
    await t.pumpAndSettle();
    String? copied;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await t.tap(find.text('复制源码'));
    await t.pump();
    expect(copied, broken);
  });
}
