import 'package:flutter/material.dart';

import '../answer_code_card.dart';
import '../answer_format.dart' show FormulaText;

// 题号和判分文案不能挡住行首围栏，不同字段也不能互相补齐未闭合的标记。
class StudyText extends StatelessWidget {
  const StudyText(
    this.text, {
    super.key,
    required this.style,
    this.prefix = '',
    this.suffix = '',
    this.onCodeTap,
  });

  final String text, prefix, suffix;
  final TextStyle style;
  final VoidCallback? onCodeTap;

  // 题干可能在冒号后直接接语言标记，代码仍从下一行开始。
  static final _open = RegExp(r'(?<!`)```([^\s`]*)[ \t]*\r?\n');
  static final _close = RegExp(r'^ {0,3}```[ \t]*(?:\r?\n|$)', multiLine: true);

  static Iterable<({String? language, String body, bool literal})> _parts(
    String text,
  ) sync* {
    var pos = 0;
    while (pos < text.length) {
      final open = _open.allMatches(text, pos).firstOrNull;
      final close = open == null
          ? null
          : _close.allMatches(text, open.end).firstOrNull;
      if (open == null || close == null) {
        yield (
          language: null,
          body: text.substring(pos),
          literal: open != null,
        );
        return;
      }
      if (open.start > pos) {
        final before = text
            .substring(pos, open.start)
            .replaceFirst(RegExp(r'\r?\n$'), '');
        if (before.isNotEmpty) {
          yield (language: null, body: before, literal: false);
        }
      }
      yield (
        language: open[1]!.trim().toLowerCase(),
        body: text.substring(open.end, close.start),
        literal: false,
      );
      pos = close.end;
    }
  }

  static String spoken(String text) => !text.contains('`')
      ? text
      : _parts(text)
            .map((part) {
              if (part.literal) return part.body;
              if (part.language != null) return part.body.trimRight();
              return FormulaText.spoken(part.body);
            })
            .join('\n');

  @override
  Widget build(BuildContext context) {
    if (!text.contains('```')) {
      return FormulaText('$prefix$text$suffix', style: style);
    }
    final parts = _parts(text).toList();
    final children = <Widget>[];
    for (final (i, part) in parts.indexed) {
      final lead = i == 0 ? prefix : '';
      if (part.language case final language?) {
        if (lead.isNotEmpty) children.add(Text(lead.trimRight(), style: style));
        children.add(CodeCard(language, part.body, onCodeTap: onCodeTap));
      } else {
        final tail = i == parts.length - 1 ? suffix : '';
        final value = '$lead${part.body}$tail';
        children.add(
          part.literal
              ? Text(value, style: style)
              : FormulaText(value, style: style),
        );
      }
    }
    if (children.length == 1) return children.single;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: children,
    );
  }
}
