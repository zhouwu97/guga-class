import '../host_message.dart';
import '../message_time.dart';
import '../session.dart' show unavailableAnswer;
import '../tool_history.dart' show toolHistoryMarker;
import '../web_history.dart' show webHistoryMarker, webSourcesHeading;

const String gugaUiDecisionMarker = '[[GUGA_UI_CANDIDATE]]';

// 只识别宿主协议边界，不按回答的措辞猜测是否复述。保留标记前后的正文。
String _stripToolHistory(String text) {
  var at = text.indexOf(toolHistoryMarker);
  if (at < 0) return text;
  final out = StringBuffer();
  var start = 0;
  while (at >= 0) {
    out.write(text.substring(start, at));
    final end = text.indexOf(']]', at + toolHistoryMarker.length);
    if (end < 0) return out.toString();
    start = end + 2;
    if (text.startsWith('\r', start)) start++;
    if (text.startsWith('\n', start)) start++;
    at = text.indexOf(toolHistoryMarker, start);
  }
  out.write(text.substring(start));
  return out.toString();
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
  final clean = _stripHistoryPrefix(
    _stripToolHistory(text.replaceAll(gugaUiDecisionMarker, '')),
    streaming: streaming,
  ).trimRight();
  // 流中隐藏逐字到达的前缀。中断保存时只剥离可辨认的协议残片，保留普通方括号。
  final index = clean.lastIndexOf('[');
  if (index < 0) return clean;
  final start = index > 0 && clean[index - 1] == '[' ? index - 1 : index;
  final tail = clean.substring(start);
  if ((streaming || tail.startsWith('[[GUGA_')) &&
      (gugaUiDecisionMarker.startsWith(tail) ||
          toolHistoryMarker.startsWith(tail))) {
    return clean.substring(0, start).trimRight();
  }
  return clean;
}
