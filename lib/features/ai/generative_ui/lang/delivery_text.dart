import 'dart:convert';

import '../decision_marker.dart';
import 'reply_blocks.dart';

const failedFigureHint = '与这张图相关的操作暂时不可用，请参考文字说明或请助手分步讲解。';

/// 回执独立于模型正文。普通代码围栏若仍开着，把回执放在正文前，保留代码原样。
String withDisclosure(String body, String? note) {
  if (note == null) return body;
  if (body.trim().isEmpty) return note;
  if (replyBlocks(body, streaming: true).lastOrNull?.incomplete == true) {
    return '$note\n\n$body';
  }
  return '${body.trimRight()}\n\n$note';
}

/// 不含可执行源码的最终占位。复制、存档和重开都能保留原因。
String failedFigure({String? alternative}) =>
    '```guga-failure\n图解暂时无法显示\n${alternative ?? failedFigureHint}\n```';

/// 仅检查独立协议块。普通代码、图内文本和公式不作为操作。
bool figureBusinessBlock(ReplyBlock block) {
  final language = block.language.replaceAll('_', '-');
  if (language == 'guga-card' || language == 'guga-ui') return true;
  if (language != 'json' && language.isNotEmpty) return false;
  try {
    final data = jsonDecode(block.source);
    return data is Map &&
        const [
          'courses',
          'exams',
          'memory',
          'memory_candidates',
          'tool',
          'tool_calls',
        ].any(data.containsKey);
  } on FormatException {
    return false;
  }
}

String? trailingFigureProse(ReplyBlock block) {
  final tail = incompleteFigureTail(block, figureBusinessBlock);
  return tail == null ? null : stripGugaUiDecisionMarker(tail);
}

/// 只隔离中断的图解。普通围栏和未写完的语言名不能证明这里有图。
({String text, bool figure}) interruptedReply(String body) {
  final last = replyBlocks(body, streaming: true).lastOrNull;
  if (last == null || !last.incomplete || last.language != 'guga') {
    return (text: body, figure: false);
  }
  final tail = trailingFigureProse(last) ?? '';
  final replacement = tail.isEmpty
      ? failedFigure()
      : '${failedFigure()}\n$tail';
  return (
    text: body.replaceRange(last.start, last.end, replacement),
    figure: true,
  );
}
