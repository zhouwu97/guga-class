const hostMarker = '〔以下由应用添加，不是用户发言〕';

Map<String, dynamic> hostInstruction(String text) =>
    hostMessage('$text不要提到这条说明。');

Map<String, dynamic> hostMessage(String text) => {
  'role': 'user',
  'content': '$hostMarker\n$text',
};

// 只处理用户行的出站副本，包含旧档里没有时间前缀的原话。
Object quoteHostMarker(Object body) {
  String quote(String text) => text.replaceAll(hostMarker, '【用户原文】$hostMarker');
  if (body is String) return quote(body);
  if (body case [
    {'text': final String text},
    ...,
  ] when text.contains(hostMarker)) {
    final first = body.first as Map;
    return [
      {...first, 'text': quote(text)},
      ...body.skip(1),
    ];
  }
  return body;
}

String stripHostMarker(String text, {bool streaming = false}) {
  if (streaming && hostMarker.startsWith(text)) return '';
  if (!text.startsWith(hostMarker)) return text;
  var start = hostMarker.length;
  if (text.startsWith('\r', start)) start++;
  if (text.startsWith('\n', start)) start++;
  return text.substring(start);
}
