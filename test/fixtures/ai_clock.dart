import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/host_message.dart';
import 'package:timetable/timetable.dart' show timetableWeekdayNames;

import 'figure_guide.dart';

const clockHint = '用户消息开头的首个〔日期 星期 时间〕由应用添加，末条的时间为当前学校时间，不要复述。';

String clockPrefix(DateTime at) {
  final iso = at.toIso8601String();
  final day = timetableWeekdayNames[at.weekday - 1];
  return '〔${iso.substring(0, 10)} 周$day ${iso.substring(11, 16)}〕 ';
}

/// 只用于已知有发送时间的合成问句。严格核对一份前缀，保留其后的全部原文。
String clockBody(String text) {
  final date = text.substring(1, 11);
  final time = text.substring(15, 20);
  final at = DateTime.parse('${date}T${time}Z');
  expect(text.substring(0, 22), clockPrefix(at));
  return text.substring(22);
}

Matcher sentText(String original) =>
    isA<String>().having(clockBody, '原话', original);

/// 冻结样本只还原新增的系统说明和用户行时间，其他原始 JSON 字节仍逐个核对。
String beforeClock(String raw) {
  raw = beforeFigureGuide(raw);
  final messages = jsonDecode(raw)['messages'] as List;
  if (messages.first['role'] != 'system') return raw;
  const hint = '\\n$clockHint';
  expect(hint.allMatches(raw), hasLength(1));
  var result = raw.replaceFirst(hint, '');
  var timed = 0;
  for (final row in messages) {
    if (row['role'] != 'user') continue;
    final text = row['content'];
    if (text is! String || !text.startsWith('〔')) continue;
    if (text.startsWith('$hostMarker\n')) continue;
    final original = clockBody(text);
    const start = '{"role":"user","content":';
    result = result.replaceFirst(
      '$start${jsonEncode(text)}',
      '$start${jsonEncode(original)}',
    );
    timed++;
  }
  expect(timed, greaterThan(0));
  return result;
}
