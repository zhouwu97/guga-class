import 'dart:convert';

import 'components/card_model.dart' show GugaCardType;
import 'figure_data.dart' show FigureData;
import 'generative_ui/inline_steps.dart' show inlineFigureKinds;
import 'generative_ui/lang/guga_lang.dart' show gugaComponentNames;
import 'generative_ui/lang/reply_blocks.dart';

const _notice = '可视化已关闭，这次回复只有图解或网页。请让助手用文字说明。';
const _languages = {'guga', 'html', 'svg', 'trace'};
const _kinds = {'start', 'node', 'end', 'availability', ...inlineFigureKinds};
final _legacy = RegExp(
  r'\{(?:[^\n]*?|\s*)"kind"\s*:\s*"'
  '(?:${_kinds.join('|')})"',
);
final _document = RegExp(
  r'^\s*(?:<!doctype\s+html|<html|(?:<\?xml[^>]*>\s*)?<svg\b)',
  caseSensitive: false,
);

bool _businessCard(String source) {
  try {
    final data = jsonDecode(source);
    final type = data is Map ? GugaCardType.fromWire(data['type']) : null;
    return type != null && type != GugaCardType.chart;
  } on FormatException {
    return false;
  }
}

bool _hide(ReplyBlock block, bool allowCards, bool pending) {
  if (block.raw || FigureData.startsBinding(block.source)) return true;
  final lang = block.language.replaceAll('_', '-');
  if (lang == 'guga-card') {
    return !allowCards || block.incomplete || !_businessCard(block.source);
  }
  if (pending &&
      block.incomplete &&
      block.source.isEmpty &&
      _languages.any((name) => name.startsWith(lang))) {
    return true;
  }
  final name = lang.split(RegExp(r'\s')).first;
  if (_languages.contains(name) || name.startsWith('guga-')) return true;
  if (!const {'', 'json', 'jsonl', 'xml', 'text', 'plaintext'}.contains(lang)) {
    return false;
  }
  final source = block.source.trimLeft();
  return _document.hasMatch(source) ||
      _legacy.matchAsPrefix(source) != null ||
      lang.isEmpty && replyBlocks(source, streaming: true).any((b) => b.raw) ||
      pending && block.incomplete && _pending(source.toLowerCase());
}

// replyBlocks 处理有围栏的回复和标准裸图。这里仅补充没有围栏的网页、
// 旧协议及残缺到无法识别根节点的声明，不检查用户提问或正文措辞。
final _extra = RegExp(
  r'^[ \t]*(?:(<!doctype\s+html|<html)|(?:<\?xml[^>]*>\s*)?<([\w-]+)(?=[\s/>]|$)|'
  r'(\{@(?:const|state)\b)|guga[-_]ui\s*(?=\{|$)|(?=\{)|guga[-_]patch\s*(?=\[|$))',
  caseSensitive: false,
  multiLine: true,
);
final _htmlEnd = RegExp(r'</html\s*>', caseSensitive: false);
final _selfClosing = RegExp(r'[^<>]*/>');

// 声明和旧协议可跨行，也可能被截断。不能在字符串内的 } 处恢复正文。
int _payloadEnd(String text, int start) {
  var depth = 0;
  String? quote;
  for (var i = start; i < text.length; i++) {
    final c = text[i];
    if (quote != null) {
      if (c == '\\') {
        i++;
      } else if (c == quote) {
        quote = null;
      }
    } else if (c == '"' || c == "'" || c == '`') {
      quote = c;
    } else if (c == '{' || c == '[') {
      depth++;
    } else if ((c == '}' || c == ']') && --depth == 0) {
      return i + 1;
    }
  }
  return text.length;
}

int? _extraEnd(String text, RegExpMatch m) {
  if (m[1] != null) {
    return _htmlEnd.allMatches(text, m.end).firstOrNull?.end ?? text.length;
  }
  if (m[2] case final tag?) {
    if (!gugaComponentNames.contains(tag.toLowerCase())) return null;
    final closed = _selfClosing.matchAsPrefix(text, m.end);
    if (closed != null) return closed.end;
    return RegExp(
          '</$tag\\s*>',
          caseSensitive: false,
        ).allMatches(text, m.end).firstOrNull?.end ??
        text.length;
  }
  if (m[3] != null) return _payloadEnd(text, m.start);
  if (m[0]!.trim().isEmpty && _legacy.matchAsPrefix(text, m.end) == null) {
    return null;
  }
  return _payloadEnd(text, m.end);
}

// 只暂缓还可能拼成协议的行尾。收到后文后按完整 Markdown 重新判断。
bool _pending(String line) {
  if (line.isEmpty) return false;
  if (line.startsWith('<')) {
    return '<!doctype html'.startsWith(line) ||
        '<html'.startsWith(line) ||
        gugaComponentNames.any((s) => '<$s'.startsWith(line));
  }
  if (line.startsWith('{')) {
    final compact = line.replaceAll(RegExp(r'\s+'), '');
    return '{@const'.startsWith(compact) ||
        '{@state'.startsWith(compact) ||
        _kinds.any((kind) => '{"kind":"$kind"'.startsWith(compact));
  }
  return '```'.startsWith(line) ||
      '~~~'.startsWith(line) ||
      'guga-ui'.startsWith(line) ||
      'guga-patch'.startsWith(line);
}

/// 仅用于关闭可视化的新回答。原样保留普通 Markdown 和代码。
/// 业务卡仍须经过 ReplyProtocol 的权限校验，没有卡片处理的入口传 allowCards: false。
String plainReply(
  String text, {
  bool streaming = false,
  bool interrupted = false,
  bool allowCards = true,
}) {
  final pending = streaming || interrupted;
  final out = StringBuffer();
  var from = 0, removed = false;
  final matches = _extra.allMatches(text).iterator;
  var more = matches.moveNext();
  void prose(int end) {
    if (from >= end) return;
    while (more && matches.current.start < end) {
      final match = matches.current;
      more = matches.moveNext();
      if (match.start < from) continue;
      final through = _extraEnd(text, match);
      if (through == null) continue;
      out.write(text.substring(from, match.start));
      removed = true;
      from = through;
      if (from >= end) return;
    }
    if (pending && end == text.length) {
      final at = text.lastIndexOf('\n') + 1;
      if (at >= from &&
          _pending(
            text.substring(at).trim().toLowerCase().replaceAll('_', '-'),
          )) {
        out.write(text.substring(from, at));
        from = end;
        removed = true;
      }
    }
    out.write(text.substring(from, end));
    from = end;
  }

  for (final block in replyBlocks(text, streaming: true)) {
    prose(block.start);
    if (block.end <= from) continue;
    if (block.start < from) {
      from = block.end;
      continue;
    }
    if (_hide(block, allowCards, pending)) {
      removed = true;
    } else {
      out.write(text.substring(block.start, block.end));
    }
    from = block.end;
  }
  prose(text.length);
  if (!removed) return text;
  final body = out.toString().trimRight();
  return !streaming && body.isEmpty ? _notice : body;
}
