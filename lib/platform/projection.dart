import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart';
import 'package:timetable/timetable.dart';
import '../accent.dart';
import '../features/workspaces/workspace.dart';
import 'watch_sync.dart';
import 'wear_text.dart';

const schedulePlatform = MethodChannel('guga/platform');

/// 保留冷启动期间收到的小组件、通知跳转，等课表载入后消费一次。
final scheduleDestination = ValueNotifier<String?>(null);

/// 把当前课表交给系统：桌面小组件按天读课程，系统闹钟按 reminders 提醒；
/// keepAlive 为真时 Android 起前台服务，在通知栏常驻正在上 / 下一节课；
/// iOS 在前台开始或更新锁屏实时活动，系统只允许 App 在前台时这样做。
Future<int> projectSchedule(LocalTerm term, {bool keepAlive = false}) async {
  final days = <String, List<Map<String, String>>>{};
  final blocks = term.blocks
    ..sort((a, b) => a.startSection.compareTo(b.startSection));
  final monday = DateTime.utc(
    term.start.year,
    term.start.month,
    term.start.day,
  ).subtract(Duration(days: term.start.weekday - 1));
  for (final b in blocks) {
    for (final week in b.weeks) {
      final d = monday.add(Duration(days: (week - 1) * 7 + b.weekday - 1));
      final (:starts, :ends) = term.periodsOn(d);
      final custom = term.customClock(b);
      (days[calendarDate(d)] ??= []).add({
        'name': b.name,
        'start':
            custom?.$1 ??
            (b.startSection <= starts.length
                ? starts[b.startSection - 1]
                : '第${b.startSection}节'),
        // 没有下课时间时，小组件按上课时间判断这节课是否已结束。
        'end':
            custom?.$2 ??
            (b.endSection <= ends.length ? ends[b.endSection - 1] : ''),
        'location': b.location ?? '',
        'teacher': b.teacher ?? '',
        'color': _hex(
          gugaCoursePalette[(term.colors[b.name] ?? 0) %
              gugaCoursePalette.length],
        ),
      });
    }
  }
  final instant = DateTime.now().toUtc();
  final now = instant.add(const Duration(hours: 8));
  // 共享计算器接受学校墙上时钟。生成绝对时间戳后才能交给系统闹钟。
  final wall = DateTime(
    now.year,
    now.month,
    now.day,
    now.hour,
    now.minute,
    now.second,
  );
  final planned = <CourseReminderEntry>[];
  if (term.reminders) {
    for (final block in blocks) {
      final custom = term.customClock(block);
      final variants = [
        term.starts,
        if (custom == null) ...term.datedPeriods.map((t) => t.periods.starts),
      ];
      for (final starts in variants) {
        final clocks = custom == null
            ? starts
            : List.generate(block.startSection, (_) => custom.$1);
        final entries = courseReminderEntries(
          [block],
          term.start,
          wall,
          term.advance,
          sectionStarts: clocks,
          maxWeek: term.weeks,
        );
        planned.addAll(
          entries.where(
            (e) =>
                custom != null ||
                identical(term.periodsOn(e.classStart).starts, starts),
          ),
        );
      }
    }
    planned.sort((a, b) => a.time.compareTo(b.time));
  }
  final limit = Platform.isIOS ? 64 : 400;
  final reminders = <Map<String, Object>>[
    for (final entry in planned.take(limit))
      {
        'time': DateTime.utc(
          entry.time.year,
          entry.time.month,
          entry.time.day,
          entry.time.hour,
          entry.time.minute,
        ).subtract(const Duration(hours: 8)).millisecondsSinceEpoch,
        // 上课时刻：Android 通知头据此倒计时，上课后提醒自动消失。
        'start': DateTime.utc(
          entry.classStart.year,
          entry.classStart.month,
          entry.classStart.day,
          entry.classStart.hour,
          entry.classStart.minute,
        ).subtract(const Duration(hours: 8)).millisecondsSinceEpoch,
        'title': entry.title,
        'body': entry.body,
        'color': _hex(
          gugaCoursePalette[(term.colors[entry.course.name] ?? 0) %
              gugaCoursePalette.length],
        ),
      },
  ];
  if (term.reminders && term.wristMode) {
    for (var i = 0; i < reminders.length; i++) {
      final entry = planned[i];
      final text = wristAlertText(
        entry.classStart,
        entry.course.name,
        entry.course.location,
      );
      reminders[i]['title'] = text.title;
      reminders[i]['body'] = text.body;
    }
    reminders.addAll(wristExamReminders(term, instant));
    reminders.sort((a, b) => (a['time'] as int).compareTo(b['time'] as int));
    if (reminders.length > limit) reminders.length = limit;
  }
  final exams = [
    for (final e in term.exams)
      {
        'name': e.name,
        'date': e.date,
        'start': e.start,
        'end': e.end,
        'location': e.location,
        'seat': e.seat,
        'color': _hex(
          gugaCoursePalette[(term.colors[e.name] ?? 0) %
              gugaCoursePalette.length],
        ),
      },
  ];
  final snapshot = {
    // 第一周的周一和总周数，小组件据此显示「第 N 周」。
    'monday': calendarDate(monday),
    'weeks': term.weeks,
    'days': days,
    'exams': exams,
    'reminders': reminders,
    'keepAlive': keepAlive,
  };
  // 先于系统投影：自签的 iPhone 包没配好 App Group 时投影会失败，不该连累手表。
  WatchSync.instance.project(snapshot);
  await schedulePlatform.invokeMethod('project', jsonEncode(snapshot));
  return reminders.length;
}

/// 复用已有系统闹钟队列，考前提醒与课程共用提前量，调课或删考后随快照替换。
Iterable<Map<String, Object>> wristExamReminders(
  LocalTerm term,
  DateTime instant,
) sync* {
  for (final exam in term.exams) {
    final day = exam.parsedDate;
    if (day == null || exam.endMinute <= exam.startMinute) continue;
    final local = day.add(Duration(minutes: exam.startMinute));
    final start = local.subtract(const Duration(hours: 8));
    final fire = start.subtract(Duration(minutes: term.advance));
    if (!fire.isAfter(instant)) continue;
    final text = wristAlertText(local, exam.name, exam.location, exam: true);
    yield {
      'time': fire.millisecondsSinceEpoch,
      'start': start.millisecondsSinceEpoch,
      'title': text.title,
      'body': text.body,
      'color': _hex(
        gugaCoursePalette[(term.colors[exam.name] ?? 0) %
            gugaCoursePalette.length],
      ),
    };
  }
}

String _hex(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
