// 对齐在折叠后的文本中进行，偏移量始终指向用户输入的 UTF-16 下标。
String _width(String text) => String.fromCharCodes(
  text.codeUnits.map(
    (c) => c == 0x3000
        ? 32
        : c >= 0xff01 && c <= 0xff5e
        ? c - 0xfee0
        : c,
  ),
);

/// 只折叠全半角和排版空白，返回原文的连续切片，不做分词、补字或同义改写。
String? alignedQuote(String text, String proposal) {
  final input = _width(text);
  final quote = _width(proposal.trim());
  if (quote.isEmpty || quote.length > 240) return null;
  final spaces = RegExp(r'\s+');
  final wanted = quote.replaceAll(spaces, ' ');
  final offset = input.replaceAll(spaces, ' ').indexOf(wanted);
  if (offset < 0) return null;
  var start = offset, end = offset + wanted.length;
  for (final match in spaces.allMatches(input)) {
    if (match.start >= end) break;
    final delta = match.end - match.start - 1;
    if (match.start < start) start += delta;
    end += delta;
  }
  return text.substring(start, end);
}

/// 明确确认的正文只能取连续完整的分句，不能在实体、否定句或数字中间截取。
String? confirmedQuote(String input, String text) {
  final found = alignedQuote(input, text);
  if (found == null) return null;
  final i = input.indexOf(found);
  final left = _width(input.substring(0, i)).trimRight();
  final right = _width(input.substring(i + found.length)).trimLeft();
  const separators = ',。:;!?、\n';
  if (left.isNotEmpty && !separators.contains(left[left.length - 1])) {
    return null;
  }
  if (right.isNotEmpty && !separators.contains(right[0]) && right != '.') {
    return null;
  }
  return found;
}
