part of 'answer.dart';

final fences = RegExp(
  r'^```([^\n]*)\n([\s\S]*?)^```[ \t]*\r?$',
  multiLine: true,
);

String? changePayload(String text) {
  final blocks = fences
      .allMatches(text)
      .where((m) => ['json', ''].contains(m[1]!.trim().toLowerCase()))
      .map((m) => m[2]!.trim());
  for (final block in [...blocks, text.trim()]) {
    if (block.startsWith('{') &&
        RegExp(r'"(?:courses|exams)"\s*:').hasMatch(block)) {
      return block;
    }
  }
  return null;
}

/// 已转成变动卡的回复不再露出那段 JSON。
String withoutPayload(String text) {
  final raw = changePayload(text);
  if (raw == null) return text;
  if (text.trim() == raw) return '';
  for (final m in fences.allMatches(text)) {
    if (m[2]!.trim() == raw) {
      return (text.substring(0, m.start) + text.substring(m.end)).trim();
    }
  }
  return text;
}

final _rawUi = RegExp(
  r'^\s*(?:guga[-_]ui\s*)?(\{[^\n]*"kind"\s*:\s*"start"[\s\S]*)$',
);
final _openComponent = RegExp(
  r'^```guga[-_](ui|card)[ \t]*\r?\n([\s\S]*)$',
  multiLine: true,
  caseSensitive: false,
);

/// 复制或降级展示前隔离数据图和交互推演。普通代码围栏仍是屏障。
String withoutDataFigures(
  String text, {
  UiLanguage? uiLanguage = UiLanguage.v2,
}) {
  if (!FigureData.startsBinding(text) &&
      !text.contains('```') &&
      !text.contains('~~~')) {
    return text;
  }
  const label = '[互动图解]';
  final out = StringBuffer();
  var start = 0;
  void prose(int end) {
    final part = text.substring(start, end);
    // 裸图若损坏到无法辨认根节点，至少遮住整行（含被截断的声明）。
    if (FigureData.startsBinding(part)) {
      out.write(
        part
            .split('\n')
            .map((line) => FigureData.startsBinding(line) ? label : line)
            .join('\n'),
      );
    } else {
      out.write(part);
    }
  }

  for (final block in replyBlocks(text, streaming: true)) {
    prose(block.start);
    out.write(switch (block.language) {
      'trace' => traceSummary(block),
      'guga' when isGugaFigure(block, uiLanguage) && block.bareDeclarations =>
        '',
      'guga' when FigureData.startsBinding(block.source) => label,
      _ => text.substring(block.start, block.end),
    });
    start = block.end;
  }
  prose(text.length);
  return out.toString();
}

/// 复制人能阅读的回答。常规代码、公式和 HTML 原样保留。
String copyableReply(
  String text, {
  UiLanguage? uiLanguage = UiLanguage.v2,
  List sources = const [],
  String? applicationNote,
}) {
  final body = _copyBody(text, uiLanguage: uiLanguage, sources: sources);
  return [
    if (body.isNotEmpty) body,
    if (applicationNote != null) '应用说明：$applicationNote',
  ].join('\n\n');
}

String _copyBody(
  String text, {
  UiLanguage? uiLanguage = UiLanguage.v2,
  List sources = const [],
}) {
  final cleaned = withoutDataFigures(text, uiLanguage: uiLanguage);
  text = cleaned.trim().isEmpty && text.trim().isNotEmpty
      ? missingFigureContent
      : cleaned;
  if (RegExp(
        r'^\s*<(?:!doctype html|html)\b',
        caseSensitive: false,
      ).hasMatch(text) &&
      !hasStudyBlock(text)) {
    return text.trim();
  }
  if (_rawUi.hasMatch(text)) return '[互动图解]';
  final prose = withoutPayload(text);
  if (prose.isEmpty && text.isNotEmpty) return '[课表变更]';
  final out = StringBuffer();
  var start = 0;
  for (final block in replyBlocks(prose)) {
    final label = switch (block.language) {
      'guga' when isGugaFigure(block, uiLanguage) => '[互动图解]',
      'guga-failure' => block.source.trim(),
      'guga-ui' || 'guga_ui' => '[互动图解]',
      'guga-card' || 'guga_card' => '[互动卡片]',
      'guga-study' || 'guga_study' => '[互动复习]',
      'svg' when !block.incomplete && parseSafeSvg(block.source) != null =>
        '[示意图]',
      _ => null,
    };
    if (label == null) continue;
    // 裸标签可能只是普通 HTML。与正文渲染保持一致，复制前仅解析，不执行。
    if (block.raw) {
      try {
        GugaParser().parse(block.source);
      } on GugaLangException {
        continue;
      }
    }
    out
      ..write(prose.substring(start, block.start))
      ..write(label);
    start = block.end;
  }
  out.write(prose.substring(start));
  final refs = [
    for (final (i, row) in sources.take(16).indexed)
      if (SearchSource.read(row) case final source?)
        '[${i + 1}] ${source.title}\n${source.uri}',
  ];
  return [
    out.toString(),
    if (refs.isNotEmpty) '来源\n${refs.join('\n')}',
  ].join('\n\n');
}
