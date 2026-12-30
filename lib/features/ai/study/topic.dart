import '../generative_ui/lang/reply_blocks.dart' show replyBlocks;

/// start 兼容旧课程记录，quote 标记主动引用，material 只限定附件轮次的历史范围。
/// title 只在用户确认按标题起草的请求中使用，存档仍按引用保护。
enum StudyIntent { start, quote, material, title }

bool retainsStudyQuote(String source, String draft) =>
    source.split('\n').any((line) => line.isNotEmpty && draft.contains(line));

/// 只跟踪用户从卡片引用过的原文和原数据。判断的是资料是否还在，
/// 不识别用户写的句式。旧记录没有偏移，仍按原行保护。
class StudyQuote {
  // 附件说明即使改了某一句，也不能悄悄变回普通对话。清空输入即撤销。
  StudyQuote.explanation(this.source, {
    this.preview,
    this.previous,
    this.lastTurn,
  })
    : explanationOnly = true,
      _fields = const {},
      _lines = const {};

  // 普通题卡引用只有 studyIntent，受限说明同时走 fromCard 的工具隔离。
  static bool sentExplanation(Map<String, dynamic> row) =>
      row['fromCard'] == true && row['studyIntent'] == StudyIntent.quote.name;

  StudyQuote(
    this.source, [
    Iterable<String> fields = const [],
    Iterable<String> lines = const [],
    this.previous,
  ]) : preview = null,
       lastTurn = null,
       explanationOnly = false,
       _fields = {
         for (final field in fields)
           if (field.isNotEmpty && source.contains(field)) field,
       },
       _lines = {
         for (final line in lines)
           if (line.isNotEmpty && _lineStart(source, line) >= 0) line,
       };

  final String source;
  final bool explanationOnly;
  // 同一接收方接续的可见讲解，仅在内存中使用，不从存档重建。
  final String? preview;
  // 仅在接续原资料的请求内保留相邻的手输问题和已过滤的可见回答。
  final ({String question, String answer})? lastTurn;
  // 交给下一轮的背景不含“最近”“当前”等仅对本轮有效的标记，不写入记录。
  final String? previous;
  final Set<String> _fields, _lines;

  // 标题可能只是一个字。只在保留引号或独立一行时认作标题引用。
  static int _lineStart(String text, String line) {
    final quoted = text.indexOf('"$line"');
    if (quoted >= 0) return quoted + 1;
    if (text == line || text.startsWith('$line\n')) return 0;
    final middle = text.indexOf('\n$line\n');
    if (middle >= 0) return middle + 1;
    return text.endsWith('\n$line') ? text.length - line.length : -1;
  }

  bool retained(String draft) => explanationOnly
      ? draft.isNotEmpty
      : _fields.any(draft.contains) ||
            _lines.any((line) => _lineStart(draft, line) >= 0) ||
            (_fields.isEmpty &&
                _lines.isEmpty &&
                retainsStudyQuote(source, draft));

  // [起点, 终点) 是本地文字中的 UTF-16 偏移。仅标题、单字加 1 标志，
  // 重开时继续要求原引号或独立行。编辑后重算，不保存已删除的部分。
  List<List<int>> spans(String text) => [
    for (final field in _fields)
      if (text.indexOf(field) case final start when start >= 0)
        [start, start + field.length],
    for (final line in _lines)
      if (_lineStart(text, line) case final start when start >= 0)
        [start, start + line.length, 1],
  ];

  static StudyQuote? restore(Map<String, dynamic> row, String text) {
    if (row['studyIntent'] != StudyIntent.quote.name) return null;
    if (sentExplanation(row)) return StudyQuote.explanation(text);
    final saved = row['studySpans'];
    final fields = <String>[], lines = <String>[];
    if (saved is List) {
      // 与课程上限一致：整课标题、8 个小节标题及成绩、60 道题干及选项。
      // 原课最多 64000 个码元，另给本地生成的成绩留空间，先限额再截取。
      const maxSpans = 1 + 8 * 2 + 60 * 2;
      var remaining = 65536;
      final seen = <(int, int)>{};
      for (final span in saved.take(maxSpans)) {
        if (span case [int start, int end] || [int start, int end, 1]
            when start >= 0 &&
                end > start &&
                end <= text.length &&
                end - start <= remaining &&
                seen.add((start, end))) {
          remaining -= end - start;
          final field = text.substring(start, end);
          if (span.length == 3 || field.runes.length == 1) {
            lines.add(field);
          } else {
            fields.add(field);
          }
        }
      }
    }
    return StudyQuote(text, fields, lines);
  }
}

const _studyBlocks = {'guga-study', 'guga_study', 'trace'};

/// 新资料只隔离先前的练习及引用，保留其后连续的对话，例如刚提出的阅读要求。
/// 只看已记录的消息来源与助手协议，用户文字和粘贴的协议都不参与判断。
int? studyContextStart(
  List<Map<String, dynamic>> messages,
  int end, {
  int from = 0,
}) {
  var start = end;
  for (var i = end - 1; i >= from; i--) {
    final row = messages[i];
    if (row['failed'] == true) continue;
    if (row['studyIntent'] != null || row['studyProgress'] != null) {
      return start;
    }
    final content = row['content'];
    if (row['role'] == 'assistant' &&
        content is String &&
        (content.contains('```') || content.contains('~~~')) &&
        replyBlocks(content).any(
          (block) => !block.incomplete && _studyBlocks.contains(block.language),
        )) {
      return start;
    }
    if (row['switchesTopic'] == true) break;
    if (row['role'] == 'user') {
      if (row['hasAttachments'] == true ||
          row['hasImages'] == true ||
          row['fromCard'] == true ||
          row['continues'] != null) {
        break;
      }
      start = i;
    }
  }
  return null;
}
