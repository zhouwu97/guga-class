import 'dart:convert';

/// 每个定位都以同一份已发送的源码为准，不让前一项修改成为后一项的匹配目标。
String? mergeGugaPatch(String original, String json) {
  const limit = 256 * 1024;
  if (original.length > limit || json.length > limit) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException {
    return null;
  }
  if (decoded is! List || decoded.isEmpty || decoded.length > 32) return null;
  final edits = <({int start, int end, String replacement})>[];
  var length = original.length;
  for (final pair in decoded) {
    if (pair case [final String old, final String replacement]) {
      if (old.isEmpty || old == replacement) return null;
      final at = original.indexOf(old);
      if (at < 0 || original.indexOf(old, at + 1) >= 0) return null;
      length += replacement.length - old.length;
      edits.add((start: at, end: at + old.length, replacement: replacement));
    } else {
      return null;
    }
  }
  if (length > limit) return null;
  edits.sort((a, b) => a.start.compareTo(b.start));
  final result = StringBuffer();
  var cursor = 0;
  for (final edit in edits) {
    if (edit.start < cursor) return null;
    result
      ..write(original.substring(cursor, edit.start))
      ..write(edit.replacement);
    cursor = edit.end;
  }
  return (result..write(original.substring(cursor))).toString();
}
