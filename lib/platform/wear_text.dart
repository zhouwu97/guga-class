/// 手环只显示一行，地点优先保留末尾的教室号。在手机端限制长度。
String wearLine(String raw, int length, {bool tail = false}) {
  final text = raw.replaceAll(RegExp(r'[\s\x00-\x1f\x7f]+'), ' ').trim();
  final chars = text.runes;
  if (chars.length <= length) return text;
  if (tail) {
    return '…${String.fromCharCodes(chars.skip(chars.length - length + 1))}';
  }
  return '${String.fromCharCodes(chars.take(length - 1))}…';
}

({String title, String body}) wristAlertText(
  DateTime start,
  String name,
  String? location, {
  bool exam = false,
}) {
  final hour = start.hour.toString().padLeft(2, '0');
  final minute = start.minute.toString().padLeft(2, '0');
  final room = wearLine(location ?? '', 12, tail: true);
  return (
    title: '$hour:$minute ${exam ? "考试 · " : ""}${wearLine(name, 12)}',
    body:
        '${room.isEmpty ? "地点待定" : room} · ${start.month}/${start.day} 周${'一二三四五六日'[start.weekday - 1]}',
  );
}
