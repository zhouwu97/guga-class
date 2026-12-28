import 'generative_ui/lang/repair.dart' show figureBusinessBlock;
import 'generative_ui/lang/reply_blocks.dart';
import 'memory/chat_evidence.dart';
import 'research.dart';
import 'study/course.dart' show traceSummary;

/// 仅用于主动回查。分别核验输入和回答后，用同一份遮盖结果生成检索文本、预览和原文。
class ContextRedaction {
  ContextRedaction(this.credentials, SearchPrivacy privacy)
    : _values = privacy.valueMatcher();

  final Set<String> credentials;
  final void Function(String, void Function(int, int)) _values;
  static const _hidden = '[已隐藏]';

  /// 普通代码参与回查。图解原件只经 figure 的版本检查读取。
  String prose(String answer) {
    var at = 0;
    final text = StringBuffer();
    for (final b in replyBlocks(answer)) {
      if (b.language != 'guga' && !figureBusinessBlock(b)) continue;
      text.writeln(answer.substring(at, b.start));
      if (b.language == 'trace') text.writeln(traceSummary(b));
      at = b.end;
    }
    text.write(answer.substring(at));
    return text.toString().trim();
  }

  static bool _digit(int c) => c >= 48 && c <= 57;
  static bool _word(int c) =>
      _digit(c) || c >= 65 && c <= 90 || c >= 97 && c <= 122;
  static bool _boundary(String c) =>
      c.trim().isEmpty || '。！？；，、（）【】“”‘’《》<>"`'.contains(c);

  // 先标注原文区间，合并重叠的受保护值、邮箱、网址和数字，避免替换后破坏下一项的边界。
  String _mask(String text) {
    final spans = <(int, int)>[];
    void mark(int start, int end) => spans.add((start, end));
    _values(text, mark);
    for (final value in credentials) {
      if (value.isEmpty) continue;
      for (final m in value.allMatches(text)) {
        mark(m.start, m.end);
      }
    }
    final n = text.length;
    for (var i = 0; i < n; i++) {
      if (_digit(text.codeUnitAt(i))) {
        final start = i;
        while (i + 1 < n && _digit(text.codeUnitAt(i + 1))) {
          i++;
        }
        if (i - start >= 5) mark(start, i + 1);
      }
      if (text.startsWith('://', i)) {
        var start = i, end = i + 3;
        while (start > 0 &&
            (_word(text.codeUnitAt(start - 1)) ||
                '+-.'.contains(text[start - 1]))) {
          start--;
        }
        while (end < n && !_boundary(text[end])) {
          end++;
        }
        final raw = text.substring(start, end);
        final uri = Uri.tryParse(raw);
        if (raw.contains('?') ||
            raw.contains('@') ||
            uri?.hasFragment == true) {
          mark(start, end);
          i = end - 1;
        }
      } else if (text[i] == '@') {
        var start = i, end = i + 1;
        while (start > 0 &&
            (_word(text.codeUnitAt(start - 1)) ||
                r".!#$%&'*+/=?^_`{|}~-".contains(text[start - 1]))) {
          start--;
        }
        while (end < n &&
            (_word(text.codeUnitAt(end)) || '.-'.contains(text[end]))) {
          end++;
        }
        while (end > i + 1 && text[end - 1] == '.') {
          end--;
        }
        if (start < i && text.substring(i + 1, end).contains('.')) {
          mark(start, end);
        }
      }
    }
    if (spans.isEmpty) return text;
    spans.sort((a, b) => a.$1.compareTo(b.$1));
    final out = StringBuffer();
    var at = 0;
    for (final (start, end) in spans) {
      if (start >= at) {
        out
          ..write(text.substring(at, start))
          ..write(_hidden);
      }
      if (end > at) at = end;
    }
    return (out..write(text.substring(at))).toString();
  }

  String clean(String text) {
    final masked = _mask(text);
    if (!ChatEvidence.privateTopic(masked)) return masked;
    final out = StringBuffer();
    var start = 0;
    for (var i = 0; i < masked.length; i++) {
      if (i + 1 == masked.length ||
          '。！？!?\n'.contains(masked[i]) ||
          masked[i] == '.' && masked[i + 1].trim().isEmpty) {
        final sentence = masked.substring(start, i + 1);
        if (!ChatEvidence.privateTopic(sentence)) out.write(sentence);
        start = i + 1;
      }
    }
    return out.toString().trim();
  }

  bool hasContent(String text) => text.replaceAll(_hidden, '').runes.any((r) {
    final c = String.fromCharCode(r);
    return !_boundary(c) && !'.,:;!?：'.contains(c);
  });
}
