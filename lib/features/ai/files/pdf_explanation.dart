import 'package:markdown/markdown.dart' as md;

import '../answer_format.dart';
import '../generative_ui/figure_context.dart';
import '../generative_ui/lang/reply_blocks.dart';
import '../study/course.dart';

/// 只从本次实际展示的回答取正文。图块和整套练习只检查边界，不读取控件值或答案。
String? pdfExplanation(String text, List<HistoryFigure> figures) {
  if (figures.isEmpty || text.length > 64000) return null;
  final parts = <String>[];
  var from = 0, n = 0;
  for (final block in replyBlocks(text)) {
    if (block.raw || block.incomplete || block.bareDeclarations) return null;
    if (block.language == 'guga-study' || block.language == 'guga_study') {
      if (StudyCourse.parse(block.source) == null) return null;
    } else {
      if (block.language != 'guga' || n >= figures.length) return null;
      final figure = figures[n++];
      if (figure.initial == null ||
          figure.bound ||
          figure.block.start != block.start ||
          figure.block.end != block.end) {
        return null;
      }
    }
    parts.add(text.substring(from, block.start));
    from = block.end;
  }
  if (n != figures.length) return null;
  parts.add(text.substring(from));
  final prose = parts.join('\n\n').trim();
  if (prose.isEmpty ||
      prose.length > 8000 ||
      prose.contains('<') ||
      prose.contains('`')) {
    return null;
  }
  final out = StringBuffer();
  var hasWords = false;
  bool write(md.Node node) {
    if (node is md.Text) {
      out.write(node.text);
      if (node.text.trim().isNotEmpty) hasWords = true;
      return true;
    }
    if (node is! md.Element) return false;
    // 公式源码可能有隐藏参数，表格可能有未显示的字段，均不写入引用。
    switch (node.tag) {
      case 'formula':
        out.write('〔公式略〕');
        return true;
      case 'table':
        out.writeln('〔表格略〕');
        return true;
      case 'br':
      case 'hr':
        out.writeln();
        return true;
      case 'strong':
      case 'em':
      case 'p':
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
      case 'ol':
      case 'ul':
      case 'li':
      case 'blockquote':
        if (node.children?.every(write) != true) return false;
        if (node.tag != 'strong' && node.tag != 'em') out.writeln();
        return true;
      default:
        return false;
    }
  }

  // 与回答视图保持一致，图块前后分别解析，先折叠多行展示公式。
  for (final part in parts) {
    final source = prepareAnswerMath(part, streaming: false).trim();
    if (source.isEmpty) continue;
    final nodes = md.Document(
      encodeHtml: false,
      extensionSet: answerMarkdownSet,
      inlineSyntaxes: [FormulaSyntax(), CjkStrongSyntax()],
    ).parseLines(source.split('\n'));
    if (!nodes.every(write)) return null;
  }
  if (!hasWords) return null;
  final body = out.toString().trim();
  return body.isEmpty || body.length > 4000 || body.contains('<') ? null : body;
}
