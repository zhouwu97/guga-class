import 'dart:isolate';

import 'answer.dart';
import 'generative_ui/expression.dart' show formatGugaNumber;
import 'generative_ui/lang/guga_lang.dart';
import 'generative_ui/lang/lang_view.dart' show chartReading;
import 'generative_ui/lang/reply_blocks.dart';
import 'generative_ui/svg_diagram.dart' show parseSafeSvg;
import 'generative_ui/teaching.dart' show gugaDisplay;
import 'session.dart';
import 'study/course.dart' show traceSummary;
import 'turn_input.dart' show visibleReply;

typedef _Entry = ({String text, bool assistant, String? version});

/// 只在侧栏打开期间持有。后台只拿文字和回放版本，不能取得会话、工具或交互快照。
class ConversationSearch {
  ConversationSearch._(this._entries);

  final Map<Data, (_Entry, String)> _entries;

  static Future<ConversationSearch> build(List<ChatSession> sessions) async {
    final keys = [
      for (final session in sessions)
        for (final row in session.messages)
          if (!row.containsKey('continues') && row['content'] is String) row,
    ];
    final source = [
      for (final row in keys)
        (
          text: row['content'] as String,
          assistant: row['role'] == 'assistant',
          version: row['uiLanguage']?.toString(),
        ),
    ];
    final values = await _prepare(source);
    final entries = Map<Data, (_Entry, String)>.identity();
    for (var i = 0; i < keys.length; i++) {
      entries[keys[i]] = (source[i], values[i]);
    }
    return ConversationSearch._(entries);
  }

  bool matches(ChatSession session, String query) {
    if (query.isEmpty || session.title.toLowerCase().contains(query)) {
      return true;
    }
    for (final row in session.messages) {
      final entry = _entries[row];
      if (entry == null || row.containsKey('continues')) continue;
      final (source, text) = entry;
      if (source.text == row['content'] &&
          source.version == row['uiLanguage'] &&
          source.assistant == (row['role'] == 'assistant') &&
          text.contains(query)) {
        return true;
      }
    }
    return false;
  }
}

Future<List<String>> _prepare(List<_Entry> source) async {
  // 短小的纯文字会话无需启动 isolate。只要可能有图就把整批解析移到后台。
  var length = 0;
  for (final row in source) {
    final s = row.text;
    length += s.length;
    if (length > 8192 ||
        row.assistant &&
            (s.contains('<') || s.contains('```') || s.contains('~~~'))) {
      return Isolate.run(() => _texts(source));
    }
  }
  return _texts(source);
}

List<String> _texts(List<_Entry> source) => [
  for (final row in source)
    (row.assistant ? _answer(row) : row.text).toLowerCase(),
];

String _answer(_Entry entry) {
  final text = visibleReply(withoutPayload(entry.text));
  final language = savedUiLanguage(entry.version);
  final out = StringBuffer();
  var from = 0;
  void prose(int end) {
    // 损坏的裸图可能连根标签也没留下。只在普通文字里兜底，代码围栏仍是屏障。
    out.write(withoutDataFigures(text.substring(from, end)));
  }

  for (final block in replyBlocks(text, streaming: true)) {
    if (block.language != 'guga' &&
        !const {
          'guga-ui',
          'guga_ui',
          'guga-card',
          'guga_card',
          'guga-study',
          'guga_study',
          'trace',
          'svg',
        }.contains(block.language) &&
        !block.isPatch) {
      continue;
    }
    prose(block.start);
    from = block.end;
    out.writeln();
    if (block.language == 'trace') {
      out.writeln(traceSummary(block));
      continue;
    }
    if (block.incomplete || block.bareDeclarations) continue;
    if (block.language == 'svg') {
      parseSafeSvg(block.source)?.labels.forEach(out.writeln);
      continue;
    }
    if (!isGugaFigure(block, language)) continue;
    try {
      final frame = GugaParser().parse(block.source).evaluate();
      final shown = StringBuffer();
      GugaFigureSummary.from(
        frame,
        onVisible: (v) {
          if (v is GugaChartData) {
            shown.writeln(v.axisLabel);
            v.labels.forEach(shown.writeln);
            for (final s in v.series) {
              shown.writeln(s.label);
              for (final n in s.values) {
                final value = chartReading(v, n);
                shown.writeln(value);
                if (value.contains(',')) {
                  shown.writeln(value.replaceAll(',', ''));
                }
              }
            }
          } else if (v case (final num n, final int digits, final bool trim)) {
            shown.writeln(
              trim
                  ? gugaDisplay(n, digits: digits)
                  : formatGugaNumber(n.toDouble(), digits: digits),
            );
          } else {
            shown.writeln(v is num ? gugaDisplay(v, digits: 4) : v);
          }
        },
      );
      out.write(shown);
    } on GugaLangException {
      // 不能回放的图无可搜索内容。不要回退到匹配源码。
    } on FormatException {
      // 旧图中不再支持的数据格式。
    }
  }
  prose(text.length);
  return out.toString();
}
