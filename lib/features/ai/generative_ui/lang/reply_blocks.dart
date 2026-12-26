import 'guga_lang.dart';

/// 正文、校验与离线重放共用原文范围。替换只触及 sourceStart 起的源码。
class ReplyBlock {
  const ReplyBlock(
    this.start,
    this.end,
    this.sourceStart,
    this.source, {
    this.language = 'guga',
    this.raw = false,
    this.incomplete = false,
    this.roots = 1,
  });
  final int start, end, sourceStart, roots;
  final String source, language;
  final bool raw, incomplete;
  bool get isPatch => language == 'guga-patch' || language == 'guga_patch';
}

final _fence = RegExp(
  r'^ {0,3}(```+|~~~+)([^\r\n]*)\r?(?:\n|$)',
  multiLine: true,
);
final _line = RegExp(
  r'^ {0,3}(?=<[a-zA-Z_]|\{@(?:state|const)\b)',
  multiLine: true,
);
final _tag = RegExp(r'<(/?)([a-zA-Z_][\w:-]*)(?=[\s/>]|$)');
final _declaration = RegExp(r'\{@(?:state|const)\b');
final _space = RegExp(r'\s+');
final _name = RegExp(r'[\p{L}_$][\p{L}\p{N}_$]*', unicode: true);
final _declaredName = RegExp(
  r'(?:\{@(?:state|const)\s+|,\s*)([\p{L}_$][\p{L}\p{N}_$]*)\s*=(?![=>])',
  unicode: true,
);

// 这里只判断相邻根节点是否需要共用模板。名字是否合法、是否在作用域中
// 由严格解析器决定，普通文本和标签名不构成跨卡引用。
Set<String> _names(String source) => {
  for (final match in _declaredName.allMatches(source)) match[1]!,
};

bool _references(String source, Set<String> earlier, Set<String> local) {
  for (var at = source.indexOf('{'); at >= 0;) {
    final end = _skip(source, at);
    if (end < 0) return false;
    for (final m in _name.allMatches(source.substring(at, end))) {
      if (earlier.contains(m[0]) && !local.contains(m[0])) return true;
    }
    at = source.indexOf('{', end);
  }
  return false;
}

/// 任意语言的代码围栏都形成屏障，未闭合的围栏也一直保护到消息末尾。
Iterable<ReplyBlock> replyBlocks(String text, {bool streaming = false}) sync* {
  var pos = 0;
  while (pos < text.length) {
    final open = _fence.allMatches(text, pos).firstOrNull;
    final stop = open?.start ?? text.length;
    if (stop > pos) {
      yield* _inline(text.substring(pos, stop), pos, streaming && open == null);
    }
    if (open == null) break;
    final mark = open[1]!;
    final close = RegExp(
      '^ {0,3}${mark[0]}{${mark.length},}[ \\t]*\\r?\$',
      multiLine: true,
    ).allMatches(text, open.end).firstOrNull;
    final end = close?.end ?? text.length;
    var source = text.substring(open.end, close?.start ?? end);
    if (close == null && streaming) {
      final at = source.lastIndexOf('\n') + 1;
      final tail = source.substring(at);
      if (tail.isNotEmpty && mark.startsWith(tail)) {
        source = source.substring(0, at);
      }
    }
    yield ReplyBlock(
      open.start,
      end,
      open.end,
      source,
      incomplete: close == null,
      language: open[2]!.trim().toLowerCase(),
    );
    pos = end;
  }
}

// 跳过一整个 JS 表达式或引号属性。模板字符串中的插值可再次含模板字符串。
// 用显式栈处理不可信输入，避免深层花括号耗尽宿主调用栈。
int _skip(String s, int at) {
  if (s[at] != '{') {
    final close = s.indexOf(s[at], at + 1);
    return close < 0 ? -1 : close + 1;
  }
  final stack = <String>['{'];
  for (var i = at + 1; i < s.length; i++) {
    final c = s[i], top = stack.last;
    if (top == '{') {
      if (c == '}') {
        stack.removeLast();
      } else if (c == '{' || c == '"' || c == "'" || c == '`') {
        stack.add(c);
      }
    } else if (c == '\\') {
      i++;
    } else if (c == top) {
      stack.removeLast();
    } else if (top == '`' && s.startsWith(r'${', i)) {
      stack.add('{');
      i++;
    }
    if (stack.isEmpty) return i + 1;
  }
  return -1;
}

// >、< 和闭合标签可能出现在属性、箭头函数或比较表达式中。
// 正数为配对结束，负数为已确定的错误位置，零为输入尚未完成。
int _elementEnd(String s, int at) {
  final tags = <String>[];
  var i = at;
  while (i < s.length) {
    if (s[i] == '{') {
      i = _skip(s, i);
      if (i < 0) return 0;
      continue;
    }
    if (s[i] != '<' || gugaTextLessThan.matchAsPrefix(s, i) != null) {
      i++;
      continue;
    }
    final m = _tag.matchAsPrefix(s, i);
    if (m == null) {
      if (s.length - i <= 2) return 0;
      return -i - 1;
    }
    final closing = m[1]!.isNotEmpty;
    i = m.end;
    while (i < s.length && s[i] != '>') {
      final c = s[i];
      if (c == '{' || c == '"' || c == "'") {
        i = _skip(s, i);
        if (i < 0) return 0;
      } else if (c == '<') {
        return -i;
      } else {
        i++;
      }
    }
    if (i == s.length) return 0;
    if (closing) {
      if (tags.isEmpty || tags.removeLast() != m[2]) return -i - 1;
    } else if (s[i - 1] != '/') {
      tags.add(m[2]!);
    }
    i++;
    if (tags.isEmpty) return i;
  }
  return 0;
}

Iterable<ReplyBlock> _inline(String s, int offset, bool live) sync* {
  var pos = 0;
  while (pos < s.length) {
    final line = _line.allMatches(s, pos).firstOrNull;
    if (line == null) break;
    final start = line.end;
    var i = start;
    final declared = s[i] == '{';
    while (_declaration.matchAsPrefix(s, i) != null) {
      i = _skip(s, i);
      if (i < 0) break;
      i = _space.matchAsPrefix(s, i)?.end ?? i;
    }
    final name = i < 0 ? null : _tag.matchAsPrefix(s, i)?[2];
    if (name == null ||
        !(declared ? gugaComponentNames : gugaInlineRoots).contains(name)) {
      if (live &&
          declared &&
          (i < 0 ||
              i == s.length ||
              s.startsWith('<', i) && s.indexOf('>', i) < 0)) {
        yield ReplyBlock(
          offset + start,
          offset + s.length,
          offset + start,
          s.substring(start),
          raw: true,
          incomplete: true,
        );
        break;
      }
      if (i < 0) break;
      pos = i > start ? i : start + 1;
      continue;
    }
    var end = _elementEnd(s, i);
    if (end < 0) {
      pos = -end;
      continue;
    }
    var roots = 1;
    // 相邻卡片可能在前一卡内声明状态，后一卡绑定同一个变量。共用一次
    // 求值和同一份快照，正文、围栏或新的声明段均会断开作用域。
    if (end > 0 && _declaration.hasMatch(s.substring(start, end))) {
      final names = _names(s.substring(start, end));
      while (end < s.length) {
        final next = _space.matchAsPrefix(s, end)?.end ?? end;
        final tag = _tag.matchAsPrefix(s, next);
        if (tag == null ||
            tag[1]!.isNotEmpty ||
            !gugaComponentNames.contains(tag[2])) {
          break;
        }
        final through = _elementEnd(s, next);
        if (through < 0 || through == 0 && !live) break;
        final source = s.substring(next, through == 0 ? s.length : through);
        final local = _names(source);
        if (!_references(source, names, local)) break;
        names.addAll(local);
        roots++;
        end = through;
        if (end == 0) break;
      }
    }
    final incomplete = end == 0;
    if (incomplete && !live) break;
    pos = incomplete ? s.length : end;
    yield ReplyBlock(
      offset + start,
      offset + pos,
      offset + start,
      s.substring(start, pos),
      raw: true,
      incomplete: incomplete,
      roots: roots,
    );
  }
}
