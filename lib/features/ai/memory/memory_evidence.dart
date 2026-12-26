import 'memory_statement.dart';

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

final _layout = RegExp(r'''[\s,、。:;!?“”‘’「」『』"'()\[\]【】…—]''');
final _word = RegExp(r'[A-Za-z0-9_+#]');
final _particle = RegExp(r'[呀啊啦哦呢嘛吧了]+$');

String _key(String text, [List<int>? offsets]) {
  final result = StringBuffer();
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    // 保留小数点、正负号和技术名中的 +、#，不能把 C++ 对齐成 C。
    if (_layout.hasMatch(c) ||
        c == '.' && (i + 1 == text.length || !_word.hasMatch(text[i + 1]))) {
      continue;
    }
    result.write(c);
    offsets?.add(i);
  }
  return result.toString();
}

final _sentenceEnd = RegExp(r'[。!?\n;]|\.(?=\s|$)');
final _comma = RegExp(r'[,，]');
final _selfClause = RegExp(r'^(?:我|I\b|my\b)', caseSensitive: false);
final _request = RegExp(r'请|\bplease\b', caseSensitive: false);
final _lead = RegExp(
  r'^(?:假如|如果|假设|倘若|要是|据说)|(?:说|转告|表示|写道|转述)$|'
  r'\b(?:if|pretend|suppose|said|says|quote|according to)\b',
  caseSensitive: false,
);

typedef EvidenceSpan = ({String quote, String context, String prefix});

/// 只取连续原文。检查实际所在的分句及其引导语，不能用裁短的候选决定极性或归属。
EvidenceSpan? alignEvidence(String fact, String input) {
  if (input.isEmpty ||
      input.length > 8192 ||
      fact.isEmpty ||
      fact.length > 240) {
    return null;
  }
  final source = _width(input);
  final offsets = <int>[];
  final haystack = _key(source, offsets);
  var key = _key(_width(fact));
  var match = haystack.indexOf(key);
  if (match < 0) {
    key = key.replaceFirst(_particle, '');
    match = haystack.indexOf(key);
  }
  if (match < 0 || key.isEmpty) return null;
  final first = offsets[match], end = offsets[match + key.length - 1] + 1;
  bool splitsWord(int index) =>
      index > 0 &&
      index < source.length &&
      _word.hasMatch(source[index - 1]) &&
      _word.hasMatch(source[index]);
  if (splitsWord(first) || splitsWord(end)) return null;
  if (_numberEnd.hasMatch(source.substring(0, end)) &&
      _decimalPart.hasMatch(source.substring(end))) {
    return null;
  }

  final before = source.substring(0, first);
  final start = before.lastIndexOf(_sentenceEnd) + 1;
  final last = source.indexOf(_clauseEnd, end);
  final stop = last < 0
      ? source.length
      : source[last] == '?'
      ? last + 1
      : last;
  final lead = before.substring(start);
  final clause = start + lead.lastIndexOf(_comma) + 1;
  final earlier = clause == start
      ? ''
      : source.substring(start, clause - 1).trim();
  final piece = source.substring(clause, stop).trim();

  // 分句各自核验。作用于后文的前提、引语和时间限制不能通过摘取后半句消失。
  final carry =
      _lead.hasMatch(earlier) ||
      _scenario.hasMatch(earlier) ||
      // 临时时间状语约束下文。前一项已经是完整请求、后一项换主语时分开核验。
      _oneOff.hasMatch(earlier) &&
          !(_request.hasMatch(earlier) && _selfClause.hasMatch(piece)) ||
      _other.hasMatch(earlier) && !_selfClause.hasMatch(piece);
  var context = carry ? source.substring(start, stop).trim() : piece;
  if (_quoted.allMatches(source).any((m) => m.start < first && first < m.end) ||
      last >= 0 && _contrast.hasMatch(source.substring(last))) {
    context = source;
  }

  // 若模型省略了约束，仅向前补回本分句或紧邻的条件前缀，不跨过另一条独立偏好。
  var from = first;
  if (clause < first &&
      (replyTopic(piece) != null || _limited.hasMatch(lead))) {
    from = clause;
  }
  if (clause > start && _conditionEnd.hasMatch(earlier)) {
    final prefix = before.substring(start, clause - 1);
    from = start + prefix.lastIndexOf(_comma) + 1;
  }
  return (
    quote: input.substring(from, end).trim(),
    context: context,
    prefix: source.substring(clause, first).trim(),
  );
}

final _numberEnd = RegExp(r'\d$');
final _decimalPart = RegExp(r'^\.\d');
final _clauseEnd = RegExp(r'[,;。!?\n]|\.(?=\s|$)');
final _limited = RegExp(
  r'只有|只在|仅在|\bonly (?:when|for)\b',
  caseSensitive: false,
);
final _conditionEnd = RegExp(
  r'(?:时候|时)$|^when(?:ever)?\b',
  caseSensitive: false,
);
final _contrast = RegExp(r'^,\s*(?:但[是]?|而)?我(?:不是|没有|并不)');
final _quoted = RegExp(r'“[^”]*”|「[^」]*」|『[^』]*』|"[^"]*"|[\x60][^\x60]*[\x60]');

final _citation = RegExp(
  r'''[\x60“”「」『』"]|(?:^|\s)['‘]|^>|引用|转述|摘录|台词|原文说|据说|'''
  r'\b(?:quote[ds]?|example sentence|said|says)\b',
  caseSensitive: false,
);
final _scenario = RegExp(
  r'假如|假设(?!检验)|如果我|倘若|要是|扮演|扮作|虚构|戏里的|小说里|剧本里|'
  r"\b(?:pretend|imagine|suppose|assuming|if I|were I|role[- ]?play|fictional|in (?:a|the) (?:story|script))\b",
  caseSensitive: false,
);
final _rolePlay = RegExp(
  r"扮演|角色扮演|\blet['’]s (?:play|act)\b",
  caseSensitive: false,
);
final _other = RegExp(
  r'(?:^|[,:\s])(?:但[是]?|而|以后|今后)?(?:他(?!人)|她|别人|(?:我的?)?(?:室友|同学|同事|同桌|朋友|搭档|老师|邻居|家人|父母|哥哥|姐姐|弟弟|妹妹|爸|妈))|'
  r'(?:听|据|转告).{0,12}(?:说|道)|(?:他|她|老师|同学|朋友)说|'
  r'\b(?:he|she|they|my (?:friend|roommate|classmate|colleague|teacher|tutor|(?:lab )?partner|mother|father|brother|sister))\b',
  caseSensitive: false,
);
final _deniedFact = RegExp(
  r'不(?:会)?对[^,。;!?]{1,24}过敏|不(?:会)?过敏|没有.{0,12}过敏|'
  r'我(?:其实|一直|并|从来|现在|根本|向来)*(?:不是|并非|不曾|没有|没在|从未|从不|不再|不喜欢|不偏好|不用)|'
  r'(?:^|[,:\s])(?:并非|并不|不是|没有|从未|绝非)|'
  r"\bi(?:['’]m| am| have| do| did| was| can| always| usually| really| just)* (?:not|never|no longer|\w+n['’]t)\b",
  caseSensitive: false,
);

bool otherOrDeniedFact(String text) =>
    _other.hasMatch(text) || _deniedFact.hasMatch(text);

final _oneOff = RegExp(
  r'本次|本轮|这(?:一?[回题次轮]|一?道题|个问题|个回答|段话)|刚才|今天|今晚|临时|暂时|此刻|眼下|'
  r'(?:^|[, ])我(?:正在|在).{1,15}(?:里|旁|外|门口|楼下)(?:等|聊)|'
  r'请问|我想知道|[?]|'
  r'\b(?:today|tonight|this (?:time|answer|turn|question|problem|session)|just (?:this|for)|for now|temporarily)\b',
  caseSensitive: false,
);
final _first = RegExp(r'(?:^|[,:\s]|请|帮我|让你|希望你)先');
final _regular = RegExp(r'每次|以后|今后|习惯|通常|总是|喜欢|默认|(?:的?时候|时)[, ]*(?:请)?先');
final _past = RegExp(
  r'我(?:之前|以前|过去|原来|曾经)|\b(?:used to|previously|formerly)\b',
  caseSensitive: false,
);
final _lostPolarity = RegExp(
  r"(?:不|别|不要|没|从未|从不|不再|别再|不要再|\bnot|\bnever|n['’]t)$",
  caseSensitive: false,
);

bool blockedEvidence(EvidenceSpan span, String input, {required bool change}) {
  final text = span.context;
  return _citation.hasMatch(text) ||
      _rolePlay.hasMatch(input) ||
      _scenario.hasMatch(text) ||
      otherOrDeniedFact(text) ||
      _lostPolarity.hasMatch(span.prefix) ||
      _oneOff.hasMatch(text) ||
      _first.hasMatch(text) && !_regular.hasMatch(text) ||
      !change && _past.hasMatch(text);
}
