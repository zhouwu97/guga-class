import 'dart:collection';

import 'package:timetable/timetable.dart' show timetableWeekdayNames;

import '../workspaces/workspace.dart';
import 'session.dart';
import 'tools.dart' show slotClock;

/// 时间随请求行一起选窗，不是消息字段。只有出站副本和长度估算使用前缀。
class TimedUserMessage extends MapView<String, dynamic> {
  TimedUserMessage._(super.map, this.sentAt);

  final int sentAt;

  static Data attach(Data row, Object? stamp) {
    // 与历史回查的有效时间范围一致。
    if (row['role'] != 'user' ||
        stamp is! int ||
        stamp <= 0 ||
        stamp >= 253402214400000) {
      return row;
    }
    return TimedUserMessage._(row, stamp);
  }

  late final String prefix = _prefix(
    schoolTime(DateTime.fromMillisecondsSinceEpoch(sentAt, isUtc: true)),
  );

  static String _prefix(DateTime time) {
    final weekday = timetableWeekdayNames[time.weekday - 1];
    return '〔${calendarDate(time)} 周$weekday ${slotClock(time.hour * 60 + time.minute)}〕 ';
  }

  /// 流式文字到目前为止仍可能是时间前缀。
  static bool mayEchoPrefix(String text) {
    const shape = '〔0000-00-00 周? 00:00〕';
    if (text.length > shape.length) return false;
    for (var i = 0; i < text.length; i++) {
      final c = text.codeUnitAt(i);
      if (switch (shape[i]) {
        '0' => c < 0x30 || c > 0x39,
        '?' => false,
        final expected => text[i] != expected,
      }) {
        return false;
      }
    }
    return true;
  }

  static int echoedPrefixLength(String text) {
    if (text.length < 21 || text[0] != '〔' || text[20] != '〕') return 0;
    final time = DateTime.tryParse(
      '${text.substring(1, 11)}T${text.substring(15, 20)}Z',
    );
    if (time == null || !text.startsWith(_prefix(time).trimRight())) return 0;
    return 21;
  }

  String get text {
    final body = this['content'];
    return body is List ? body.first['text'] : body;
  }

  Data get outgoing => withText('$prefix$text');

  Data withText(String value) {
    final body = this['content'];
    if (body is List) {
      final first = body.first as Map;
      return {
        ...this,
        'content': [
          {...first, 'text': value},
          ...body.skip(1),
        ],
      };
    }
    return {...this, 'content': value};
  }
}
