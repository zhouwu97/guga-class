import 'dart:convert';

import 'generative_ui/lang/guga_lang.dart';
import 'generative_ui/lang/reply_blocks.dart';
import 'session.dart' show Data;

export 'table_rows.dart';

/// 已获准改图的本地快照。只有不含注入声明的 [source] 可以给模型。
class FigureBindings {
  FigureBindings._(this.original, this.source, this._values);

  final String original, source;
  final Map<String, String> _values;
  Iterable<String> get names => _values.keys;

  /// 只认图首连续的 JSON 声明。混有课表、重名、散落或损坏的声明时整图隔离。
  static FigureBindings? read(String original) {
    final values = <String, String>{};
    var offset = 0;
    for (final m in FigureData._binding.allMatches(original)) {
      final key = m[1]!, json = m[3]!;
      if (m.start != offset ||
          FigureData._workspace.contains(m[2]) ||
          values.containsKey(key) ||
          json.length > FigureData.maxChars) {
        return null;
      }
      try {
        jsonDecode(json);
      } on FormatException {
        return null;
      }
      values[key] = json;
      offset = m.end;
    }
    if (values.isEmpty) return null;
    return FigureBindings._(original, original.substring(offset), values);
  }

  String restore(String changed) =>
      original.substring(0, original.length - source.length) + changed;
}

/// 本轮工具的真实返回值。模型在图里只写名字，数值由应用填入，
/// 不经模型抄写。只存在于这一轮，随消息保存的是填好的图解源码。
class FigureData {
  static const _workspace = {
    'get_schedule',
    'get_exams',
    'get_statistics',
    'find_free_time',
  };

  /// 单份数据的源码上限。图里最多几百个点，更大的表应先汇总。
  static const maxChars = 24000;

  static final _identifier = RegExp(r'^[a-zA-Z_][a-zA-Z_0-9]*$');
  // 新旧消息都以工具名为保留前缀。只识别应用注入的独立声明行。
  static final _tool = {
    ..._workspace,
    'file_table',
    'fetch_url',
    'web_search',
  }.join('|');
  // 旧存档可能截在声明行内。复制和侧栏展示时不能依赖 JSON 或右花括号完整。
  static final _bindingStart = RegExp(
    '^ {0,3}\\{@const (?:$_tool)'
    r'(?:_\d+)?=',
    multiLine: true,
  );
  static bool startsBinding(String source) => _bindingStart.hasMatch(source);
  static final _binding = RegExp(
    '^ {0,3}\\{@const (($_tool)'
    r'(?:_\d+)?)=([^\r\n]*)\}\r?\n',
    multiLine: true,
  );
  static final _reserved = RegExp(
    '^(?:$_tool)'
    r'(?:_\d+)?$',
  );

  static bool declaresTool(String source) {
    final names = <String>{};
    GugaParser().unresolvedNames(source, declarations: names);
    return names.any(_reserved.hasMatch);
  }

  static bool hasBindings(String source) => _binding.hasMatch(source);
  static String withoutBindings(String source) =>
      source.replaceAll(_binding, '');

  final _values = <String, String>{};
  // 只复用上一次展示中已闭合图块的名字，工具结果和历史授权仍逐次核对。
  var _references = <String, Set<String>>{};

  /// 本轮应用自己取得的图片地址。模型写的其他地址一律不加载。
  final images = <String>{};

  /// 课表类工具按原样登记，与模型看到的返回值一致。
  void observe(String tool, Object? value) {
    if (_workspace.contains(tool)) add(tool, value);
  }

  /// 返回图里可用的名字。同名工具第二次起依次为 name_2、name_3。
  /// 内容过大时返回 null，调用方要告诉模型缩小范围。
  String? add(String tool, Object? value) {
    if (!_identifier.hasMatch(tool)) return null;
    // JSON 仍然是独立数据。围栏、HTML 结束标签、Unicode 换行都不能改变消息边界。
    final String source;
    try {
      source = jsonEncode(value)
          .replaceAll('`', r'\u0060')
          .replaceAll('<', r'\u003c')
          .replaceAll('>', r'\u003e')
          .replaceAll('\u2028', r'\u2028')
          .replaceAll('\u2029', r'\u2029');
      if (source.length > maxChars) return null;
      // 和绘图共用字面量长度、对象键和深度限制，避免登记无法读取的数据。
      GugaParser().parse('{@const $tool=$source}');
    } on JsonUnsupportedObjectError {
      return null;
    } on GugaLangException {
      return null;
    }
    for (var n = 1; n <= 12; n++) {
      final name = n == 1 ? tool : '${tool}_$n';
      if (_values.containsKey(name)) continue;
      _values[name] = source;
      return name;
    }
    return null;
  }

  /// 登记网页图片，返回模型可选的条目。
  List<Data> addImages(Iterable<({String url, String alt})> found) {
    final kept = <Data>[];
    for (final item in found) {
      if (images.length >= 40 && !images.contains(item.url)) break;
      images.add(item.url);
      kept.add({'url': item.url, 'alt': item.alt});
    }
    return kept;
  }

  List<String> imagesIn(String text) => [
    for (final url in images)
      if (text.contains(url)) url,
  ];

  /// 只在引用了数据的图解开头补上声明，其余正文一字不动。
  String bind(
    String text, {
    bool streaming = false,
    Iterable<FigureBindings> originals = const [],
  }) {
    final available = {
      ..._values.keys,
      for (final data in originals) ...data.names,
    };
    if (available.isEmpty ||
        !available.any(text.contains) ||
        RegExp(
          r'^\s*<(?:!doctype html|html)\b',
          caseSensitive: false,
        ).hasMatch(text)) {
      return text;
    }
    var remaining = 256 * 1024 - text.length;
    final references = <String, Set<String>>{};
    final out = StringBuffer();
    var from = 0;
    for (final block in replyBlocks(text, streaming: streaming)) {
      if (block.language != 'guga' || !available.any(block.source.contains)) {
        continue;
      }
      // 由图解自身的作用域解析器排除属性文字、字符串、成员名与局部变量。
      final names =
          _references[block.source] ??
          GugaParser().unresolvedNames(block.source);
      if (streaming && !block.incomplete && text.length <= 256 * 1024) {
        references[block.source] = names;
      }
      // 整图重写只借用一张已发出的原件。不同图的同名表不能相互代替。
      final missing = names
          .intersection(available)
          .difference(_values.keys.toSet());
      final matches = originals.where(
        (o) => missing.every(o._values.containsKey),
      );
      final prior = missing.isEmpty ? null : matches.firstOrNull;
      final unambiguous =
          prior != null &&
          matches.every(
            (o) =>
                missing.every((name) => o._values[name] == prior._values[name]),
          );
      final head = [
        for (final entry in {
          if (unambiguous) ...prior._values,
          ..._values,
        }.entries)
          if (names.contains(entry.key))
            '{@const ${entry.key}=${entry.value}}\n',
      ].join();
      if (head.isEmpty || head.length > remaining) continue;
      remaining -= head.length;
      out
        ..write(text.substring(from, block.sourceStart))
        ..write(head);
      from = block.sourceStart;
    }
    _references = references;
    // 回答可以从裸图起笔，此时已写入声明但原文游标仍在零位。
    if (out.isEmpty) return text;
    out.write(text.substring(from));
    return out.toString();
  }
}
