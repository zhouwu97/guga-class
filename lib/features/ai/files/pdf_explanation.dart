import 'package:markdown/markdown.dart' as md;

import '../answer_format.dart';
import '../generative_ui/figure_context.dart';
import '../generative_ui/lang/reply_blocks.dart';
import '../study/course.dart';

// 识别 Markdown 中的原始 HTML，不把小于号当作未显示的标签。
final _inlineHtml = md.InlineHtmlSyntax().pattern;

/// 只从本次实际展示的回答取正文。图块和整套练习只检查边界，不读取控件值或答案。
String? pdfExplanation(
  String text,
  List<HistoryFigure> figures, {
  String? focused,
  bool followUp = false,
  bool Function(String)? canQuoteQuestion,
}) {
  if (text.length > 64000) return null;
  final parts = <String>[];
  var from = 0, n = 0;
  for (final block in replyBlocks(text)) {
    if (block.raw || block.incomplete || block.bareDeclarations) return null;
    if (block.language == 'guga-study' || block.language == 'guga_study') {
      final course = StudyCourse.parse(block.source);
      // 续练时模型可能只返回一道新题。只附可见的单题，解析和正确选项留在本机。
      if (followUp && course != null && course.lessons.length == 1) {
        final questions = course.lessons.single.questions;
        if (questions.length == 1) focused ??= questions.single.prompt;
      }
      // 某个选项不能引用时，仍可按原始题卡单独摘录已显示的题干。
      // 不拼接剩余选项，不转发正确下标、答案或解析。
      if (course != null &&
          focused != null &&
          canQuoteQuestion != null &&
          !canQuoteQuestion(focused)) {
        for (final lesson in course.lessons) {
          for (final q in lesson.questions) {
            if (q.prompt == focused) {
              focused = canQuoteQuestion(q.question)
                  ? '题干（选项未摘录）\n${q.question}'
                  : null;
            }
          }
        }
      }
    } else if (block.language == 'guga') {
      if (n >= figures.length) return null;
      final figure = figures[n++];
      // 边界完整且不绑定数据的失败图同样整块略过，不丢弃相邻的可见讲解。
      if (figure.bound ||
          figure.block.start != block.start ||
          figure.block.end != block.end) {
        return null;
      }
    } else if (block.language == 'guga-failure') {
      // 图解交付失败时本机生成的占位块，说明和其中的读数都不引用。
    } else if (block.language.startsWith('guga-') ||
        block.language.startsWith('guga_') ||
        const {'trace', 'svg', 'html', 'json'}.contains(block.language)) {
      // 特殊卡片的源数据可能包含界面未展示的字段。
      return null;
    } else {
      // CodeCard 直接显示完整代码。保留围栏交给同一 Markdown 解析器，
      // 不把程序中的符号当成图解或用户指令。
      continue;
    }
    parts.add(text.substring(from, block.start));
    from = block.end;
  }
  if (n != figures.length) return null;
  parts.add(text.substring(from));
  final prose = parts.join('\n\n').trim();
  if (prose.length > 64000 || _inlineHtml.hasMatch(prose)) {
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
      case 'code':
      case 'pre':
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
  // 这个片段下一轮可能变为较早背景，不把临时的“当前”身份写进片段。
  if (focused != null) out.write('\n练习题面（不含作答）\n$focused');
  if (!hasWords && focused == null) return null;
  final body = out.toString().trim();
  if (body.isEmpty || _inlineHtml.hasMatch(body)) return null;
  if (body.length <= 4000) return body;
  // 长课保留开篇和最近讲解，题面始终在末尾，省略处不拼接成原文。
  final start = body.runes.take(700).toList();
  final end = body.runes.toList().reversed.take(3000).toList().reversed;
  return '${String.fromCharCodes(start)}\n〔中段省略〕\n${String.fromCharCodes(end)}';
}
