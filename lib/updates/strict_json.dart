import 'dart:convert';

/// jsonDecode 允许重复键，签名元数据需拒绝这种歧义。
dynamic strictJson(List<int> bytes) {
  final text = utf8.decode(bytes);
  var at = 0;
  var depth = 0;
  void whitespace() {
    while (at < text.length && ' \r\n\t'.contains(text[at])) {
      at++;
    }
  }

  String string() {
    final start = at++;
    while (at < text.length) {
      final c = text[at++];
      if (c == '\\') {
        at++;
      } else if (c == '"') {
        return jsonDecode(text.substring(start, at)) as String;
      }
    }
    throw const FormatException('JSON 字符串不完整');
  }

  late dynamic Function() value;
  value = () {
    whitespace();
    if (++depth > 64 || at >= text.length) {
      throw const FormatException('JSON 结构无效');
    }
    final c = text[at];
    dynamic result;
    if (c == '{' || c == '[') {
      at++;
      final object = <String, dynamic>{};
      final list = <dynamic>[];
      final end = c == '{' ? '}' : ']';
      whitespace();
      if (at < text.length && text[at] != end) {
        while (true) {
          if (c == '{') {
            whitespace();
            if (at >= text.length || text[at] != '"') {
              throw const FormatException('JSON 键无效');
            }
            final key = string();
            if (object.containsKey(key)) {
              throw const FormatException('JSON 含重复键');
            }
            whitespace();
            if (at >= text.length || text[at++] != ':') {
              throw const FormatException('JSON 无效');
            }
            object[key] = value();
          } else {
            list.add(value());
          }
          whitespace();
          if (at >= text.length || text[at] != ',') break;
          at++;
        }
      }
      if (at >= text.length || text[at++] != end) {
        throw const FormatException('JSON 无效');
      }
      result = c == '{' ? object : list;
    } else if (c == '"') {
      result = string();
    } else {
      final start = at;
      while (at < text.length && !',]} \r\n\t'.contains(text[at])) {
        at++;
      }
      result = jsonDecode(text.substring(start, at));
    }
    depth--;
    return result;
  };
  final result = value();
  whitespace();
  if (at != text.length) throw const FormatException('JSON 尾部无效');
  return result;
}
