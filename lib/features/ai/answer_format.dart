import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderFittedBox;
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_math_fork/ast.dart' as ast;
import 'package:flutter_math_fork/flutter_math.dart';
// flutter_math_fork 0.7.4 公开 GreenNode.buildWidget，返回类型未从 ast.dart 导出。
// ignore: implementation_imports
import 'package:flutter_math_fork/src/ast/syntax_tree.dart' show BuildResult;
import 'package:markdown/markdown.dart' as md;
import 'package:highlight/highlight_core.dart' as hl;
import 'package:highlight/languages/python.dart';
import 'package:highlight/languages/cpp.dart';
import 'package:highlight/languages/java.dart';
import 'package:highlight/languages/dart.dart';
import 'package:highlight/languages/javascript.dart';
import 'package:highlight/languages/typescript.dart';
import 'package:highlight/languages/sql.dart';
import 'package:highlight/languages/json.dart';

import '../../ios.dart' show IosColors;
import 'answer_math.dart';
import 'answer_table.dart';

/// 中文标点与下一个汉字之间没有空格时，通用 Markdown 分隔符规则
/// 会把「**这里结束。**接着说」显示为星号。仅补齐这类中文边界。
class CjkStrongSyntax extends md.InlineSyntax {
  CjkStrongSyntax()
    : super(
        r'(?<=[\u3400-\u9fffA-Za-z0-9])\*\*([，。！？：；、“”《》「」【】（）…—][^*\n]{0,767})\*\*(?!\*)|'
        r'\*\*((?!\s)[^*\n]{0,767}[，。！？：；、“”《》「」【】（）…—])\*\*(?=[\u3400-\u9fffA-Za-z0-9])',
        startCharacter: 0x2a,
      );

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final raw = match[1] ?? match[2]!;
    parser.addNode(md.Element('strong', parser.document.parseInline(raw)));
    return true;
  }
}

// 独立显示的多行等式中，「=」等行会被 Markdown 先解释为标题。
// 仅折叠数学块的换行，保留围栏、行内代码和 LaTeX 的双反斜线。
final _displayMath = RegExp(
  r'`[^`\n]*`|\\\[([\s\S]{1,768}?)\\\]|\$\$([\s\S]{1,768}?)\$\$',
);

String prepareAnswerMath(String input, {required bool streaming}) {
  if (!input.contains(r'\') && !input.contains(r'$$')) return input;
  final clean = input.replaceAllMapped(_displayMath, (m) {
    if (m[1] == null && m[2] == null) return m[0]!;
    return m[0]!.replaceAll(RegExp(r'[ \t]*\r?\n[ \t]*'), ' ');
  });
  if (!streaming) return clean;
  // 公式还没闭合时暂存这一小段，前文仍逐字显示。
  for (final pair in const [(r'\[', r'\]'), (r'\(', r'\)')]) {
    final i = clean.lastIndexOf(pair.$1);
    if (i >= 0 &&
        clean.length - i <= 770 &&
        i > clean.lastIndexOf(pair.$2) &&
        !clean.substring(i).contains('`') &&
        !clean.substring(i).contains('\n\n')) {
      return clean.substring(0, i);
    }
  }
  if (r'$$'.allMatches(clean).length.isOdd) {
    final i = clean.lastIndexOf(r'$$');
    if (clean.length - i <= 770 && !clean.substring(i).contains('`')) {
      return clean.substring(0, i);
    }
  }
  return clean;
}

// 保持 GitHub Markdown 的块顺序，只替换表格分列这一层。
final answerMarkdownSet = md.ExtensionSet([
  for (final syntax in md.ExtensionSet.gitHubFlavored.blockSyntaxes)
    syntax is md.TableSyntax ? const _AnswerTableSyntax() : syntax,
], md.ExtensionSet.gitHubFlavored.inlineSyntaxes);

class _AnswerTableSyntax extends md.TableSyntax {
  const _AnswerTableSyntax();

  static final _math = FormulaSyntax().pattern;
  static final _code = md.CodeSyntax().pattern;

  // 表格比行内语法先解析，裸竖线会让后续列被截掉。只在已闭合的
  // 公式与代码片段内补表格转义，分列时由原解析器还原成单个竖线。
  md.Line _protect(md.Line line) {
    final text = line.content;
    if (!text.contains('|')) return line;
    var from = 0;
    final out = StringBuffer();
    for (var i = 0; i < text.length;) {
      final ch = text[i];
      final match = switch (ch) {
        r'\' || r'$' => _math.matchAsPrefix(text, i),
        '`' when i == 0 || text[i - 1] != '`' => _code.matchAsPrefix(text, i),
        _ => null,
      };
      if (match == null || ch == r'$' && FormulaSyntax._literal(match)) {
        i += ch == r'\' ? 2 : 1;
        continue;
      }
      for (var j = i; j < match.end; j++) {
        if (text[j] == r'\') {
          j++;
        } else if (text[j] == '|') {
          out.write(text.substring(from, j));
          out.write(r'\');
          from = j;
        }
      }
      i = match.end;
    }
    if (from == 0) return line;
    out.write(text.substring(from));
    return md.Line(out.toString(), tabRemaining: line.tabRemaining);
  }

  @override
  md.Node? parse(md.BlockParser parser) {
    final rows = [_protect(parser.current), parser.next!];
    parser.advance();
    parser.advance();
    while (!md.BlockSyntax.isAtBlockEnd(parser)) {
      rows.add(_protect(parser.current));
      parser.advance();
    }
    final table = super.parse(md.BlockParser(rows, parser.document));
    // 表头列数与分隔行不符时，后续语法仍从原文解析。
    if (table == null) parser.retreatBy(rows.length);
    return table;
  }
}

class FormulaSyntax extends md.InlineSyntax {
  FormulaSyntax()
    : super(
        r'\\\[([\s\S]{1,768}?)\\\]|\$\$([\s\S]{1,768}?)\$\$|\\\(([^\n]{1,384}?)\\\)|\$(?!\s)([^$\n\x60]{1,384}?)\$(?!\d)',
      );

  static final _amount = RegExp(r'^\d+(?:\.\d+)?\s');
  static bool _literal(Match match) =>
      match[4] != null && _amount.hasMatch(match[4]!.trim());

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final value = (match[1] ?? match[2] ?? match[3] ?? match[4]!).trim();
    if (_literal(match)) {
      parser.addNode(md.Text(match[0]!));
      return true;
    }
    // 单字母直接合并到正文，避免 Markdown 将整段后文换至下一行。
    if ((match[3] != null || match[4] != null) &&
        RegExp(r'^[a-zA-Z]$').hasMatch(value)) {
      parser.addNode(md.Element.text('em', value));
      return true;
    }
    // 短数组下标和简单算式保持在同一段落，避免标点单独换行。
    if ((match[3] != null || match[4] != null) &&
        value.length <= 54 &&
        RegExp(r'^[a-zA-Z0-9 .,+*=()<>/%\[\]\-−≥≤]+$').hasMatch(value) &&
        !value.contains('*') &&
        !value.contains('/')) {
      parser.addNode(md.Text(value));
      return true;
    }
    final element = md.Element.text('formula', value);
    if (match[1] != null || match[2] != null) {
      element.attributes['display'] = '1';
    }
    parser.addNode(element);
    return true;
  }
}

/// KaTeX 字符不继承正文的字体回退。文本模式下的非 ASCII 字符
/// 让系统按正文选字形，字号和颜色仍取分式、上下标所在的数学排版环境。
class _BodyTextTree extends ast.SyntaxTree {
  _BodyTextTree(ast.SyntaxTree tree) : super(greenRoot: tree.greenRoot);

  @override
  Widget buildWidget(MathOptions options) => _render(greenRoot, options).widget;

  BuildResult _render(ast.GreenNode node, MathOptions options) {
    if (node is ast.SymbolNode &&
        node.mode == ast.Mode.text &&
        node.symbol.codeUnitAt(0) > 127) {
      return BuildResult(
        options: options,
        widget: Text(
          node.symbol,
          softWrap: false,
          textScaler: TextScaler.noScaling,
          style: TextStyle(
            color: options.color,
            fontSize: options.fontSize * options.sizeMultiplier,
            fontWeight: options.textFontOptions?.fontWeight,
            fontStyle: options.textFontOptions?.fontShape,
          ),
        ),
      );
    }
    // 保留原树。分式、矩阵等节点按各自的子项样式和布局规则组合。
    final styles = node.computeChildOptions(options);
    return node.buildWidget(options, [
      for (final (i, child) in node.children.indexed)
        child == null ? null : _render(child, styles[i]),
    ]);
  }
}

Math? _answerFormula(
  BuildContext context,
  String source,
  bool display,
  String fallback,
) {
  if ('{'.allMatches(source).length > 48 ||
      RegExp(
        r'\\(?:def|gdef|newcommand|includegraphics|href|rule|kern|hspace|raisebox)',
      ).hasMatch(source)) {
    return null;
  }
  var math = Math.tex(
    source,
    mathStyle: display ? MathStyle.display : MathStyle.text,
    settings: answerMathSettings,
    textStyle: TextStyle(
      fontSize: display ? 19 : 16,
      color: Theme.of(context).colorScheme.onSurface,
    ),
    onErrorFallback: (_) => Text(fallback),
  );
  if (math.ast case final tree? when source.codeUnits.any((c) => c > 127)) {
    math = Math(
      ast: _BodyTextTree(tree),
      mathStyle: math.mathStyle,
      textStyle: math.textStyle,
      onErrorFallback: math.onErrorFallback,
    );
  }

  return math;
}

TextStyle inlineCodeStyle(BuildContext context) => TextStyle(
  fontFamily: 'monospace',
  fontSize: 14,
  backgroundColor: IosColors.of(context).fill,
  color: Theme.of(context).colorScheme.onSurface,
);

// 练习只排版公式和代码，不把选项解析成链接或外部图片。
class FormulaText extends StatelessWidget {
  const FormulaText(this.text, {super.key, required this.style});
  final String text;
  final TextStyle style;
  // 按开头的标记决定归属，代码内的美元符号不触发公式排版。
  static final _pattern = RegExp(
    '${FormulaSyntax().pattern.pattern}|'
    r'(?<!`)`(?<code>[^`\r\n]+)`(?!`)',
  );

  static String spoken(String text) => !text.contains('`')
      ? text
      : text.replaceAllMapped(
          _pattern,
          (m) => (m as RegExpMatch).namedGroup('code') ?? m[0]!,
        );

  @override
  Widget build(BuildContext context) {
    final spans = <InlineSpan>[];
    var start = 0;
    for (final m in _pattern.allMatches(text)) {
      if (m.namedGroup('code') case final code?) {
        if (m.start > start) {
          spans.add(TextSpan(text: text.substring(start, m.start)));
        }
        spans.add(TextSpan(text: code, style: inlineCodeStyle(context)));
        start = m.end;
        continue;
      }
      if (FormulaSyntax._literal(m)) continue;
      final source = (m[1] ?? m[2] ?? m[3] ?? m[4]!).trim();
      final math = _answerFormula(
        context,
        source,
        m[1] != null || m[2] != null,
        m[0]!,
      );
      if (math == null || math.ast == null) continue;
      if (m.start > start) {
        spans.add(TextSpan(text: text.substring(start, m.start)));
      }
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: math,
          ),
        ),
      );
      start = m.end;
    }
    if (start == 0) return Text(text, style: style);
    if (start < text.length) spans.add(TextSpan(text: text.substring(start)));
    return Text.rich(
      TextSpan(children: spans),
      style: style,
      semanticsLabel: spoken(text),
    );
  }
}

class FormulaBuilder extends MarkdownElementBuilder {
  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final source = element.textContent;
    final display = element.attributes.containsKey('display');
    final math = _answerFormula(context, source, display, source);
    if (math == null) return Text(source);
    final plainText = source.replaceAllMapped(
      RegExp(r'\\text\{([^{}]+)\}'),
      (m) => m[1]!,
    );
    final prose =
        display &&
        plainText != source &&
        !RegExp(r'[\\{}^_]').hasMatch(plainText) &&
        RegExp(r'[\u3400-\u9fff]').hasMatch(plainText);
    final scroll = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: math,
    );
    // Markdown 合并相邻的文本 span，普通组件会让整段后文成为独立的换行单元。
    if (!display) {
      return Text.rich(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Builder(
            builder: (context) =>
                context.findAncestorWidgetOfExactType<AnswerTable>() == null
                ? scroll
                : TableFormula(child: math),
          ),
        ),
      );
    }
    return Container(
      width: double.infinity,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primary.withValues(alpha: .055),
        borderRadius: BorderRadius.circular(12),
      ),
      child: prose
          ? Text(
              plainText,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 16,
                height: 1.5,
                fontWeight: FontWeight.w500,
              ),
            )
          : _DisplayFormula(math),
    );
  }
}

class _DisplayFormula extends StatefulWidget {
  const _DisplayFormula(this.formula);
  final Widget formula;

  @override
  State<_DisplayFormula> createState() => _DisplayFormulaState();
}

class _DisplayFormulaState extends State<_DisplayFormula> {
  bool overflow = false;

  @override
  Widget build(BuildContext context) {
    // 单元格需要能预先测量整式，超宽时由外层表格统一横滑。
    if (context.findAncestorWidgetOfExactType<Table>() != null) {
      return widget.formula;
    }
    return LayoutBuilder(
      builder: (context, box) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          NotificationListener<ScrollMetricsNotification>(
            onNotification: (event) {
              final scrollable = event.metrics.maxScrollExtent > 0;
              if (overflow != scrollable) {
                setState(() => overflow = scrollable);
              }
              return false;
            },
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: _FitFormula(box.maxWidth, child: widget.formula),
            ),
          ),
          if (overflow)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '左右滑动查看完整公式',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 按排版后的实际尺寸判断。最多缩小 15%，更长时保留原字号横滑。
class _FitFormula extends SingleChildRenderObjectWidget {
  const _FitFormula(this.width, {required super.child});
  final double width;

  @override
  _RenderFormula createRenderObject(BuildContext context) =>
      _RenderFormula(width);

  @override
  void updateRenderObject(BuildContext context, _RenderFormula renderObject) {
    if (renderObject.width != width) {
      renderObject.width = width;
      renderObject.markNeedsLayout();
    }
  }
}

class _RenderFormula extends RenderFittedBox {
  _RenderFormula(this.width) : super(fit: BoxFit.scaleDown);
  double width;
  Size fitWidth(Size natural) =>
      natural.width > width && natural.width * .85 <= width
      ? Size(width, natural.height * width / natural.width)
      : natural;

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      fitWidth(super.computeDryLayout(constraints));

  @override
  void performLayout() {
    super.performLayout();
    size = fitWidth(size);
  }
}

/// 普通回复和交互图解的代码块共享中性灰底，语法高亮独立配色。
({Color surface, Color edge}) codeBlockColors(bool dark) => dark
    ? const (surface: Color(0xFF242424), edge: Color(0xFF373737))
    : const (surface: Color(0xFFF6F6F6), edge: Color(0xFFE7E7E7));

final _engine = hl.Highlight()
  ..registerLanguages({
    'python': python,
    'cpp': cpp,
    'java': java,
    'dart': dart,
    'javascript': javascript,
    'typescript': typescript,
    'sql': sql,
    'json': json,
  });

TextSpan codeSpan(String source, String language, bool dark) {
  final plain = TextSpan(text: source);
  if (source.length > 12000 ||
      source.split('\n').any((line) => line.length > 600)) {
    return plain;
  }
  final name =
      const {
        'py': 'python',
        'c++': 'cpp',
        'c': 'cpp',
        'js': 'javascript',
        'ts': 'typescript',
      }[language] ??
      language;
  try {
    final nodes = _engine.parse(source, language: name).nodes;
    if (nodes == null) return plain;
    TextSpan convert(hl.Node n) {
      final color = switch (n.className) {
        'keyword' ||
        'literal' ||
        'built_in' ||
        'type' => dark ? 0xffC6ACFF : 0xff7138AD,
        'title' || 'function' || 'name' => dark ? 0xff88C4FF : 0xff1256AF,
        'string' || 'attr' => dark ? 0xff77DDC1 : 0xff086A53,
        'number' => dark ? 0xffFFC490 : 0xffAA470A,
        'comment' || 'meta' => dark ? 0xffA5B2C8 : 0xff556780,
        _ => null,
      };
      return TextSpan(
        text: n.value,
        style: color == null ? null : TextStyle(color: Color(color)),
        children: n.children?.map(convert).toList(),
      );
    }

    final result = TextSpan(children: nodes.map(convert).toList());
    return result.toPlainText() == source ? result : plain;
  } catch (_) {
    return plain;
  }
}
