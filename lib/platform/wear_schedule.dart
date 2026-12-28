import 'dart:convert';

import 'package:timetable/timetable.dart' show getCourseColor;
import 'package:uuid/uuid.dart';

import '../accent.dart';
import '../appearance_page.dart' show courseColorSetting;
import '../features/workspaces/transfer.dart';
import '../features/workspaces/workspace.dart';
import '../periods_page.dart' show clockMinutes;
import 'wear_text.dart';

export 'wear_text.dart' show wearLine;

// 用 UTC 容器保存学校的墙上时间，生成日历或通知时再转回绝对时刻。
const schoolOffset = Duration(hours: 8);

String wearClock(DateTime wall) =>
    '${wall.hour.toString().padLeft(2, '0')}:${wall.minute.toString().padLeft(2, '0')}';

class WearEvent {
  const WearEvent(
    this.start,
    this.end,
    this.name,
    this.room,
    this.exam,
    this.rgb, {
    this.seat = '',
  });
  final DateTime start, end;
  final String name, room, seat;
  final bool exam;
  final int rgb;
  String get title => exam ? '考试 · $name' : name;
  String get span =>
      '${wearClock(start)}–${end.day != start.day ? "24:00" : wearClock(end)}';
  String get date => calendarDate(start);
  String get shortRoom => wearLine(room, 8, tail: true);
}

/// 座位只允许在本次离线应用导出时选入。日历、通知和图片均不包含。
List<WearEvent> wearEvents(LocalTerm term, {bool includeSeats = false}) {
  final uniform = courseColorSetting(term.appearance);
  final events = <WearEvent>[];
  void add(
    DateTime day,
    int start,
    int end,
    String name,
    String room,
    bool exam,
    String? courseCode, {
    String seat = '',
  }) {
    if (start < 0 || end > 1440 || start >= end) {
      throw FormatException('请检查「$name」的起止时间');
    }

    // 和 TodayPage 使用同一套深色调色板，先用完整课名取色再缩短显示。
    final color =
        uniform ??
        getCourseColor(
          name,
          palette: gugaCoursePalette,
          slots: term.colors,
          courseCode: courseCode,
          location: exam ? null : room,
        );

    final midnight = DateTime.utc(day.year, day.month, day.day);
    final title = wearLine(name, 96);
    events.add(
      WearEvent(
        midnight.add(Duration(minutes: start)),
        midnight.add(Duration(minutes: end)),
        title.isEmpty ? (exam ? '考试' : '课程') : title,
        wearLine(room, 96, tail: true),
        exam,
        color.toARGB32() & 0xffffff,
        seat: includeSeats ? wearLine(seat, 6, tail: true) : '',
      ),
    );
  }

  for (final e in courseOccurrences(term)) {
    if (e.week > term.weeks) continue;
    add(
      e.day,
      clockMinutes(e.start),
      clockMinutes(e.end),
      e.course.name,
      e.course.location ?? '',
      false,
      e.course.courseCode,
    );
  }
  for (final e in term.exams) {
    final date = e.parsedDate;
    if (date == null) throw FormatException('请检查「${e.name}」的考试日期');
    add(
      date,
      e.startMinute,
      e.endMinute,
      e.name,
      e.location,
      true,
      null,
      seat: e.seat,
    );
  }
  if (events.isEmpty) throw const FormatException('课表里还没有课程或考试');

  return events..sort((a, b) {
    final order = a.start.compareTo(b.start);
    if (order != 0) return order;
    if (a.exam != b.exam) return a.exam ? -1 : 1;
    return a.name.compareTo(b.name);
  });
}

/// 每个课次用 11 个 ASCII 字符保存，手环可按位置读数，避免展开整学期的对象。
String packWearEvents(List<WearEvent> lessons, LocalTerm term) {
  final labels = <(String, String, bool, int, String), int>{};
  final events = <String>[];
  String digits(int number, int width) {
    final s = number.toRadixString(36);
    if (number < 0 || s.length > width) {
      throw const FormatException('课表超出手环支持的日期或容量范围');
    }
    return s.padLeft(width, '0');
  }

  for (final lesson in lessons) {
    final key = (
      wearLine(lesson.name, 7),
      lesson.room.isEmpty ? '地点待定' : lesson.shortRoom,
      lesson.exam,
      lesson.rgb,
      lesson.seat,
    );
    final id = labels.putIfAbsent(key, () => labels.length);
    final start =
        lesson.start.millisecondsSinceEpoch ~/ Duration.millisecondsPerMinute;
    final duration = lesson.end.difference(lesson.start).inMinutes;
    events.add('${digits(start, 6)}${digits(duration, 3)}${digits(id, 2)}');
  }
  // wearEvents 已按时间、考试优先、名称排序。同一时刻不能再按编码后的
  // 时长和标签编号重排，否则手环会先显示较短的课，手机却先显示考试。
  final data = jsonEncode([
    events.join(),
    [
      for (final (name, room, exam, color, seat) in labels.keys)
        [name, room, exam, color, if (seat.isNotEmpty) seat],
    ],
    // 离线设备按下标查找后续考试，避免每次翻页都扫描整学期。
    [
      for (var i = 0; i < lessons.length; i++)
        if (lessons[i].exam) i,
    ],
    // 与手表同步使用相同的第一周周一。UTC 容器避免夏令时切换导致周次偏移。
    [
      DateTime.utc(
                term.start.year,
                term.start.month,
                term.start.day,
              ).millisecondsSinceEpoch ~/
              Duration.millisecondsPerDay -
          term.start.weekday +
          1,
      term.weeks,
    ],
  ]);
  // 应用自身的导出预算。明确拒绝过大的课表，避免静默漏课。
  if (utf8.encode(data).length > 12 * 1024 || labels.length > 128) {
    throw const FormatException('手环课表过大，请拆分课表后再导出');
  }
  return data;
}

/// RFC 5545 按 UTF-8 字节折行，续行空格也占一个字节。
String wearCalendar(List<WearEvent> events, int advance, {DateTime? now}) {
  final out = StringBuffer();
  void line(String value) {
    var bytes = 0;
    for (final rune in value.runes) {
      final size = rune < 128
          ? 1
          : rune < 2048
          ? 2
          : rune < 65536
          ? 3
          : 4;
      if (bytes + size > 75) {
        out.write('\r\n ');
        bytes = 1;
      }
      out.writeCharCode(rune);
      bytes += size;
    }
    out.write('\r\n');
  }

  String escape(String text) => text
      .replaceAll('\\', r'\\')
      .replaceAll(',', r'\,')
      .replaceAll(';', r'\;')
      .replaceAll(RegExp(r'\r\n?|\n'), r'\n');
  String stamp(DateTime date) {
    final utc = date
        .toUtc()
        .toIso8601String()
        .split('.')
        .first
        .replaceAll(RegExp('[-:]'), '');
    return '${utc}Z';
  }

  final created = stamp(now ?? DateTime.now());
  final seen = <String, int>{};
  line('BEGIN:VCALENDAR');
  line('VERSION:2.0');
  line('PRODID:-//Guga//Wrist reminders//ZH');
  for (final e in events) {
    final start = stamp(e.start.subtract(schoolOffset));
    final label = e.room.isEmpty ? e.title : '${e.title} · ${e.shortRoom}';
    final key = jsonEncode([start, e.name, e.exam]);
    final index = seen.update(key, (i) => i + 1, ifAbsent: () => 0);
    final uid = const Uuid().v5(Namespace.url.value, 'guga-wear/$key/$index');
    line('BEGIN:VEVENT');
    line('UID:$uid@guga.schedule');
    line('DTSTAMP:$created');
    line('DTSTART:$start');
    line('DTEND:${stamp(e.end.subtract(schoolOffset))}');
    line('SUMMARY:${escape(label)}');
    if (e.room.isNotEmpty) line('LOCATION:${escape(e.room)}');
    line('BEGIN:VALARM');
    line('TRIGGER:${advance == 0 ? 'PT0M' : '-PT${advance}M'}');
    line('ACTION:DISPLAY');
    line('DESCRIPTION:${wearClock(e.start)} ${escape(label)}');
    line('END:VALARM');
    line('END:VEVENT');
  }
  line('END:VCALENDAR');
  return out.toString();
}

/// 进行中的考试优先，否则显示正在上的第一节或下一项。
WearEvent? wristNext(List<WearEvent> events, DateTime instant) {
  final wall = instant.toUtc().add(schoolOffset);
  WearEvent? active;
  for (final event in events) {
    if (!event.end.isAfter(wall)) continue;
    if (event.start.isAfter(wall)) return active ?? event;
    if (event.exam) return event;
    active ??= event;
  }
  return active;
}

Map<String, Object> wristMessage(WearEvent event) => {
  'title': '${wearClock(event.start)} ${wearLine(event.title, 14)}',
  'body':
      '${event.room.isEmpty ? "地点待定" : wearLine(event.room, 14, tail: true)} · ${event.start.month}/${event.start.day} ${event.span}',
  'end': event.end.subtract(schoolOffset).millisecondsSinceEpoch,
};
