import 'dart:convert';

/// 每个定位都以同一份已发送的源码为准，不让前一项修改成为后一项的匹配目标。
({String? source, String? reason}) mergeGugaPatch(
  String original,
  String json,
) {
  const invalid = (source: null, reason: '格式不符');
  const limit = 256 * 1024;
  if (original.length > limit || json.length > limit) return invalid;
  final Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException {
    return invalid;
  }
  if (decoded is! List || decoded.isEmpty || decoded.length > 32) {
    return invalid;
  }
  final edits = <({int start, int end, String replacement})>[];
  var length = original.length;
  for (final pair in decoded) {
    if (pair case [final String old, final String replacement]) {
      if (old.isEmpty) return invalid;
      if (old == replacement) continue;
      final at = original.indexOf(old);
      if (at < 0) return (source: null, reason: '找不到原文');
      if (original.indexOf(old, at + 1) >= 0) {
        return (source: null, reason: '原文重复');
      }
      length += replacement.length - old.length;
      edits.add((start: at, end: at + old.length, replacement: replacement));
    } else {
      return invalid;
    }
  }
  if (length > limit) return invalid;
  edits.sort((a, b) => a.start.compareTo(b.start));
  final result = StringBuffer();
  var cursor = 0;
  for (final edit in edits) {
    if (edit.start < cursor) return (source: null, reason: '片段交叠');
    result
      ..write(original.substring(cursor, edit.start))
      ..write(edit.replacement);
    cursor = edit.end;
  }
  return (
    source: (result..write(original.substring(cursor))).toString(),
    reason: null,
  );
}
