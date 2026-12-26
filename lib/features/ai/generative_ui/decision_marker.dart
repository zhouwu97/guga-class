import '../host_message.dart';
import '../message_time.dart';
import '../session.dart' show ChatSession, unavailableAnswer;
import '../tool_history.dart' show toolHistoryMarker;
import '../web_history.dart' show webHistoryMarker, webSourcesHeading;
import 'lang/reply_blocks.dart';

const String gugaUiDecisionMarker = '[[GUGA_UI_CANDIDATE]]';

// 摘要行的前缀由同一写入端生成，避免根据正文措辞推断位置。
final _summaryPrefix =
    ChatSession.summaryRow('', const {}, const {})['content'] as String;

/// 工具记录只在行首或摘要前缀后出现，旧候选标记在行尾。
String _stripMarkers(String text, bool streaming) {
  if (!text.contains('[[GUGA_') && !(streaming && text.contains('['))) {
    return text;
  }
  final out = StringBuffer();
  var start = 0;
  for (final block in replyBlocks(text)) {
    if (block.raw) continue;
    _writeProse(
      out,
      text.substring(start, block.start),
      last: false,
      streaming: streaming,
    );
    out.write(text.substring(block.start, block.end));
    start = block.end;
  }
  _writeProse(out, text.substring(start), last: true, streaming: streaming);
  return out.toString();
}

// 行内代码可跨行，结尾须是等长的反引号。孤立的反引号不能遮住后面的协议。
Iterable<(int, int)> _ticks(String text) sync* {
  for (var i = text.indexOf('`'); i >= 0;) {
    var j = i + 1;
    while (j < text.length && text[j] == '`') {
      j++;
    }
    yield (i, j - i);
    i = text.indexOf('`', j);
  }
}

void _writeProse(
  StringBuffer out,
  String text, {
  required bool last,
  required bool streaming,
}) {
  final closes = {for (final (pos, size) in _ticks(text)) size: pos};
  var ticks = 0;
  for (var pos = 0; pos < text.length;) {
    final offset = pos;
    final newline = text.indexOf('\n', pos);
    final end = newline < 0 ? text.length : newline + 1;
    final line = text.substring(pos, end);
    pos = end;
    final start = line.startsWith(_summaryPrefix) ? _summaryPrefix.length : 0;
    if (ticks == 0 && line.startsWith(toolHistoryMarker, start)) {
      out.write(line.substring(0, start));
      final close = line.indexOf(']]', start + toolHistoryMarker.length);
      if (close >= 0 && line.substring(close + 2).trim().isNotEmpty) {
        out.write(line.substring(close + 2));
      }
      continue;
    }
    for (final (i, size) in _ticks(line)) {
      if (ticks == 0 && closes[size]! > offset + i) {
        ticks = size;
      } else if (ticks == size) {
        ticks = 0;
      }
    }
    final content = line.trimRight();
    if (ticks == 0 && content.endsWith(gugaUiDecisionMarker)) {
      out.write(
        line.replaceRange(
          content.length - gugaUiDecisionMarker.length,
          content.length,
          '',
        ),
      );
      continue;
    }
    if (last && ticks == 0 && newline < 0) {
      final i = content.lastIndexOf('[');
      if (i >= 0) {
        final at = i > 0 && content[i - 1] == '[' ? i - 1 : i;
        final tail = content.substring(at);
        if ((streaming || tail.startsWith('[[GUGA_')) &&
            (gugaUiDecisionMarker.startsWith(tail) ||
                at == start && toolHistoryMarker.startsWith(tail))) {
          out.write(line.substring(0, at));
          break;
        }
      }
    }
    out.write(line);
  }
}

const _hostPrefixes = [
  hostMarker,
  webHistoryMarker,
  webSourcesHeading,
  unavailableAnswer,
];

String _stripHistoryPrefix(String text, {required bool streaming}) {
  while (text.startsWith('〔')) {
    // 还分不清是不是照抄时先不显示，避免闪出半截标记。
    if (streaming &&
        (_hostPrefixes.any((marker) => marker.startsWith(text)) ||
            TimedUserMessage.mayEchoPrefix(text))) {
      return '';
    }
    var end = TimedUserMessage.echoedPrefixLength(text);
    for (final marker in _hostPrefixes) {
      if (text.startsWith(marker)) {
        end = marker.length;
        break;
      }
    }
    if (end == 0) break;
    if (text.startsWith(' ', end)) end++;
    if (text.startsWith('\r', end)) end++;
    if (text.startsWith('\n', end)) end++;
    text = text.substring(end);
  }
  return text;
}

String stripGugaUiDecisionMarker(String text, {bool streaming = false}) {
  return _stripHistoryPrefix(
    _stripMarkers(text, streaming),
    streaming: streaming,
  ).trimRight();
}
