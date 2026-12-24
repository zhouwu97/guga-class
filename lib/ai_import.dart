import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:timetable/timetable.dart';

import 'ai_endpoint.dart';
import 'ai_settings.dart';
import 'features/ai/ai_theme.dart';
import 'features/workspaces/workspace.dart';
import 'glass_dock.dart';
import 'ios.dart';
import 'photo_picker.dart';

/// 交给任意 AI 的提示词：带上作息、教学周、今天的日期和现有课表，
/// AI 才能把钟点换成节次、把「下周三」换成具体日期，并把调课、停课对上已有的课。
/// [note] 是用户的补充说明，接在最后，格式规则不让用户改，回复才能解析。
String aiImportPrompt(LocalTerm t, [String note = '']) {
  final today = schoolToday();
  final seen = <String>{};
  final mine = [
    for (final b in t.blocks)
      if (seen.add(
        '${b.courseKey}/${b.meetingKey}/${b.weekday}/${b.startSection}',
      ))
        '${b.name}：周${timetableWeekdayNames[b.weekday - 1]} 第 ${b.startSection}–${b.endSection} 节，${weeksLabel(b.weeks)}',
  ];
  return [
    '请识别我发给你的课程安排或考试安排（课表截图、照片、考表截图、考试通知、调课或停课通知），整理成下面格式的 JSON。只输出一个 ```json 代码块，不要任何解释。',
    '',
    '{"courses":[{"name":"高等数学","weekday":1,"start_section":1,"end_section":2,"weeks":[1,2,3,4],"date":"","teacher":"张老师","location":"一教101"}],"exams":[{"name":"高等数学","date":"2026-12-19","start":"09:00","end":"11:00","location":"一教101","seat":"24号","note":""}]}',
    '',
    '课程规则（没有课程时 courses 写 []）：',
    '- weekday：周一=1，周二=2，……，周日=7',
    '- start_section / end_section：第几节到第几节，从 1 开始；只有钟点时按下面的作息换算',
    '- weeks：上课的教学周，逐个列出整数，例如「1-8 周单周」写 [1,3,5,7]',
    '- 只上一次、给的是具体日期（如「12 月 10 日」「下周三」）时，date 写成 YYYY-MM-DD，weekday 和 weeks 可以不写',
    '- 同一门课的每个上课时间单独写一条',
    '- teacher、location 没有就写空字符串',
    '- 看不清的课程直接跳过，不要猜',
    '',
    '考试规则（没有考试时 exams 写 []）：',
    '- name：考试科目名称（优先写成我课表里对应的课程名）',
    '- date：考试日期，写成 YYYY-MM-DD（遇到「12 月 19 日」「下周六」请结合今天日期换算）',
    '- start / end：24 小时制 HH:mm；只给了开始时间时 end 可写空字符串',
    '- location（考场）、seat（座位号）、note（开卷/闭卷等备注）没有就写空字符串',
    '',
    '考试修改用 op=update，删除用 op=delete，带 name、原日期 from_date 和变化字段。',
    for (final e in t.exams) '已有考试：${e.name} ${e.date} ${e.start}–${e.end}',
    '如果是调课、停课或换教室通知，针对我课表里已有的课，加 op 字段（新增课程不写 op）：',
    '- 停课：{"op":"cancel","name":"高等数学","date":"2026-12-10","start_section":1}',
    '- 调课：{"op":"move","name":"高等数学","date":"2026-12-10","start_section":1,"to_date":"2026-12-12","to_start_section":3,"to_end_section":4,"location":"二教305"}',
    '- 只换教室：{"op":"move","name":"高等数学","weekday":1,"weeks":[10,11],"start_section":1,"location":"二教305"}',
    '- 原来的课用 date，或 weekday 加 weeks 指明；同一天有两节同名课时写 start_section',
    '- 调到的时间用 to_date，或只换星期时用 to_weekday；节数不变时可以不写 to_end_section',
    '- name 写成我课表里的课程名',
    '',
    '今天是 ${calendarDate(today)}，周${timetableWeekdayNames[today.weekday - 1]}。',
    '开学第一周从 ${calendarDate(timetableWeekStartForPage(t.start, 0))} 开始，本学期共 ${t.weeks} 个教学周。',
    '我的作息：',
    for (var i = 0; i < t.starts.length; i++)
      '第 ${i + 1} 节 ${t.starts[i]}-${t.ends[i]}',
    if (mine.isNotEmpty) ...['我现在的课表：', ...mine],
    if (note.trim().isNotEmpty) ...['', '补充说明：${note.trim()}'],
  ].join('\n');
}

/// AI 识别出的一项改动：新增手动课程、新增考试，或者对已有课的停课、调课、换教室。
/// 后三种直接交给 [LocalTerm.adjust]，和手动调课生成同样的调整规则。
class AiChange {
  const AiChange.add(CustomCourseDraft this.course)
    : rule = null,
      previous = null,
      deleting = false,
      exam = null,
      block = null,
      type = null,
      weeks = const {},
      target = null,
      offset = 0;
  const AiChange.exam(
    LocalExam this.exam, {
    this.previous,
    this.deleting = false,
  }) : rule = null,
       course = null,
       block = null,
       type = null,
       weeks = const {},
       target = null,
       offset = 0;
  const AiChange.adjust(
    CourseBlock this.block,
    ScheduleOverrideType this.type,
    this.weeks, {
    this.target,
    this.offset = 0,
    this.deleting = false,
  }) : rule = null,
       previous = null,
       course = null,
       exam = null;

  /// 把某次调课、停课或换教室恢复原样，只取消 [weeks] 这几周的调整。
  const AiChange.restore(ScheduleOverride this.rule, this.weeks)
    : previous = null,
      course = null,
      exam = null,
      block = null,
      type = null,
      target = null,
      offset = 0,
      deleting = false;

  final ScheduleOverride? rule;
  final CustomCourseDraft? course;
  final LocalExam? exam, previous;
  final bool deleting;
  final CourseBlock? block;
  final ScheduleOverrideType? type;
  final Set<int> weeks;
  final CourseAdjustmentTarget? target;
  final int offset;

  void applyTo(LocalTerm t) {
    if (rule case final old?) {
      if (!t.overrides.any((o) => o.id == old.id)) {
        throw const FormatException('这次调整已经不在了');
      }
      t.overrides = [
        for (final o in t.overrides)
          if (o.id != old.id)
            o
          else if (o.affectedWeeks.difference(weeks) case final rest
              when rest.isNotEmpty)
            o.copyWith(affectedWeeks: rest),
      ];
    } else if (course != null) {
      t.saveManual(course!);
    } else if (exam != null) {
      if (deleting) {
        t.removeExam(exam!.id);
      } else {
        t.saveExam(exam!);
      }
    } else if (deleting) {
      final key = block!.courseKey;
      if (!t.courses.any(
        (c) => c.courseKey == key && c.source == CourseSource.manual,
      )) {
        throw const FormatException('只能删除手动课程');
      }
      t.courses.removeWhere((c) => c.courseKey == key);
      t.overrides.removeWhere((o) => o.courseKey == key);
      t.courseNames.remove(key);
    } else {
      t.adjust(block!, type!, weeks, target: target, offset: offset);
    }
  }
}

/// 从 AI 回复里取出改动：优先代码块，其次第一个括号到最后一个括号。
/// 新增的是手动课程，教务导入的课只通过调整规则修改，不改原始排课。
List<AiChange> parseAiReply(String reply, LocalTerm t) {
  final body =
      RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(reply)?[1] ?? reply;
  final from = body.indexOf(RegExp(r'[\[{]'));
  if (from < 0) {
    throw const FormatException('回复里没有课程 JSON，请让 AI 按提示词重新输出');
  }
  final to = math.max(body.lastIndexOf('}'), body.lastIndexOf(']'));
  final Object? data;
  try {
    // 回复被截断时没有收尾括号，整段交给解码器以报「不完整」。
    data = jsonDecode(body.substring(from, to < from ? null : to + 1));
  } on FormatException {
    throw const FormatException('AI 回复的 JSON 不完整，请让它重新输出完整代码块');
  }
  final courseRows = data is Map
      ? (data['courses'] is List ? data['courses'] as List : const [])
      : (data is List ? data : const []);
  final examRows = data is Map && data['exams'] is List
      ? data['exams'] as List
      : const [];
  if (courseRows.isEmpty && examRows.isEmpty) {
    throw const FormatException('没有识别到课程或考试，请换一张更清晰的图或补充文字');
  }
  final firstMonday = timetableWeekStartForPage(t.start, 0);
  int? integer(Object? v) => int.tryParse(v?.toString() ?? '');
  String? optional(Object? v) =>
      v is String && v.trim().isNotEmpty ? v.trim() : null;
  // 日期换成（星期，教学周）；开学前的日期记作第 0 周，后面按超出学期报错。
  List<int> listed(Object? v) => [
    for (final w in v is List ? v : const []) ?integer(w),
  ];
  void checkWeeks(String label, Iterable<int> weeks) {
    if (weeks.any((w) => w < 1 || w > t.weeks)) {
      throw FormatException('$label的时间超出本学期 ${t.weeks} 个教学周');
    }
  }

  void checkSections(String label, int? first, int? last) {
    if (first == null ||
        last == null ||
        first < 1 ||
        last < first ||
        last > t.starts.length) {
      throw FormatException('$label的节次不在 1–${t.starts.length} 节内');
    }
  }

  String? normalizeDate(Object? v) {
    final s = optional(v);
    if (s == null) return null;
    final m = RegExp(r'^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})$').firstMatch(s);
    if (m == null) return null;
    final y = int.parse(m[1]!), mo = int.parse(m[2]!), d = int.parse(m[3]!);
    final dt = DateTime.utc(y, mo, d);
    if (dt.year != y || dt.month != mo || dt.day != d) return null;
    return '${y.toString().padLeft(4, '0')}-${mo.toString().padLeft(2, '0')}-${d.toString().padLeft(2, '0')}';
  }

  String? normalizeClock(Object? v) {
    final s = optional(v);
    if (s == null) return null;
    final m = RegExp(r'^(\d{1,2})[:：](\d{2})$').firstMatch(s);
    if (m == null) return null;
    final h = int.parse(m[1]!), min = int.parse(m[2]!);
    if (h < 0 || h > 23 || min < 0 || min > 59) return null;
    return '${h.toString().padLeft(2, '0')}:${min.toString().padLeft(2, '0')}';
  }

  (int, int)? dated(Object? v) {
    if (optional(v) == null) return null;
    final value = normalizeDate(v);
    if (value == null) throw const FormatException('课程日期无效');
    final d = DateTime.parse(value);
    final days = DateTime.utc(d.year, d.month, d.day)
        .difference(
          DateTime.utc(firstMonday.year, firstMonday.month, firstMonday.day),
        )
        .inDays;
    return (d.weekday, days < 0 ? 0 : days ~/ 7 + 1);
  }

  final blocks = t.blocks;
  final changes = <AiChange>[
    for (final (i, row) in courseRows.indexed)
      () {
        if (row is! Map) {
          throw FormatException('第 ${i + 1} 条不是课程，请让 AI 重新输出');
        }
        final name = optional(row['name']);
        final label = name == null ? '第 ${i + 1} 条课程' : '「$name」';
        if (name == null) throw FormatException('$label缺少名称');
        var weekday = integer(row['weekday']);
        var weeks = listed(row['weeks']);
        if (dated(row['date']) case (final day, final week)) {
          weekday = day;
          weeks = [week];
        }
        if (weekday == null || weekday < 1 || weekday > 7 || weeks.isEmpty) {
          throw FormatException('$label缺少星期和上课周，或具体日期');
        }
        checkWeeks(label, weeks);
        final op = optional(row['op']) ?? 'add';
        final first = integer(row['start_section']);
        if (op == 'add') {
          final last = integer(row['end_section']);
          checkSections(label, first, last);
          return AiChange.add((
            name: name,
            weekday: weekday,
            startSection: first!,
            endSection: last!,
            weeks: (weeks.toSet().toList()..sort()),
            teacher: optional(row['teacher']),
            location: optional(row['location']),
            note: null,
          ));
        }
        if (op == 'restore') {
          return _restore(t, name, label, weekday, weeks, first);
        }
        if (op != 'cancel' && op != 'move' && op != 'delete') {
          throw FormatException('$label的 op「$op」无法识别，只支持 cancel、move、delete');
        }
        // 对上课表里的课：名字相同或互相包含，同一天，这几周都上，给了节次时节次也要对上。
        final matches = [
          for (final b in blocks)
            if ((b.name == name ||
                    b.name.contains(name) ||
                    name.contains(b.name)) &&
                b.weekday == weekday &&
                (first == null || b.startSection == first) &&
                weeks.every(b.weeks.contains))
              b,
        ];
        final when =
            '第 ${weeks.join('、')} 周周${timetableWeekdayNames[weekday - 1]}';
        if (matches.isEmpty) {
          throw FormatException('课表里$when没有$label，请核对课程名和时间');
        }
        if (matches.length > 1) {
          throw FormatException('$when有不止一节$label，请让 AI 写明 start_section');
        }
        final block = matches.single;
        if (op == 'delete') {
          if (block.name != name ||
              !t.courses.any(
                (c) =>
                    c.courseKey == block.courseKey &&
                    c.source == CourseSource.manual,
              )) {
            throw const FormatException('只能按全名删除手动课程');
          }
          return AiChange.adjust(
            block,
            ScheduleOverrideType.cancel,
            weeks.toSet(),
            deleting: true,
          );
        }
        if (op == 'cancel') {
          return AiChange.adjust(
            block,
            ScheduleOverrideType.cancel,
            weeks.toSet(),
          );
        }
        var toDay = integer(row['to_weekday']) ?? block.weekday;
        var offset = 0;
        if (dated(row['to_date']) case (final day, final week)) {
          if (weeks.length > 1) {
            throw FormatException('$label调到具体日期时，原来的课只能是一周');
          }
          toDay = day;
          offset = week - weeks.single;
          checkWeeks(label, [week]);
        }
        if (toDay < 1 || toDay > 7) {
          throw FormatException('$label调到的星期无效');
        }
        final toFirst = integer(row['to_start_section']) ?? block.startSection;
        final toLast =
            integer(row['to_end_section']) ??
            toFirst + block.endSection - block.startSection;
        checkSections(label, toFirst, toLast);
        final room = optional(row['location']);
        final moved =
            offset != 0 ||
            toDay != block.weekday ||
            toFirst != block.startSection ||
            toLast != block.endSection;
        if (!moved && room == null) {
          throw FormatException('$label没有写调到哪里，也没有新教室');
        }
        return AiChange.adjust(
          block,
          moved
              ? ScheduleOverrideType.reschedule
              : ScheduleOverrideType.changeRoom,
          weeks.toSet(),
          target: (
            weekday: toDay,
            startSection: toFirst,
            endSection: toLast,
            newRoom: room,
          ),
          offset: offset,
        );
      }(),
    for (final (i, row) in examRows.indexed)
      () {
        if (row is! Map) {
          throw FormatException('第 ${i + 1} 条不是考试，请让 AI 重新输出');
        }
        final name = optional(row['name']);
        final label = name == null ? '第 ${i + 1} 场考试' : '考试「$name」';
        if (name == null) throw FormatException('$label缺少科目名称');
        final op = optional(row['op']) ?? 'add';
        LocalExam? old;
        if (op != 'add') {
          if (!{'update', 'delete', 'cancel'}.contains(op)) {
            throw FormatException('$label操作无效');
          }
          final matches = t.exams
              .where(
                (e) =>
                    e.name == name &&
                    (row['id'] == null || row['id'] == e.id) &&
                    (row['from_date'] == null ||
                        normalizeDate(row['from_date']) == e.date),
              )
              .toList();
          if (matches.length != 1) {
            throw FormatException('$label无法唯一定位，请提供原日期或考试 ID');
          }
          old = matches.single;
          if (op != 'update') {
            return AiChange.exam(old, previous: old, deleting: true);
          }
        }
        final date = normalizeDate(row['date'] ?? old?.date);
        if (date == null) throw FormatException('$label缺少有效日期（YYYY-MM-DD）');
        final start = normalizeClock(row['start'] ?? old?.start);
        if (start == null) throw FormatException('$label缺少有效开始时间（HH:mm）');
        var end = normalizeClock(row['end'] ?? old?.end);
        if (end == null && (old != null || optional(row['end']) != null)) {
          throw FormatException('$label结束时间无效');
        }
        if (end == null) {
          final p = start.split(':');
          final m = (int.parse(p[0]) * 60 + int.parse(p[1]) + 120).clamp(
            0,
            23 * 60 + 59,
          );
          end =
              '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';
        }
        if (end.compareTo(start) <= 0) {
          throw FormatException('$label结束时间需晚于开始时间');
        }
        return AiChange.exam(
          LocalExam(
            id: old?.id ?? localId(),
            name: name,
            date: date,
            start: start,
            end: end,
            location: optional(row['location'] ?? old?.location) ?? '',
            seat: optional(row['seat'] ?? old?.seat) ?? '',
            note: optional(row['note'] ?? old?.note) ?? '',
          ),
          previous: old,
        );
      }(),
  ];
  return changes;
}

/// 用调整前或调整后的时间都能找到这次调整。停掉的课已不在课表里，只能从调整记录里找。
AiChange _restore(
  LocalTerm t,
  String name,
  String label,
  int weekday,
  List<int> weeks,
  int? first,
) {
  final matches = <(ScheduleOverride, Set<int>)>[];
  for (final o in t.overrides.where((o) => o.isActive)) {
    final course = t.courses
        .where((c) => c.courseKey == o.courseKey)
        .firstOrNull;
    if (course == null ||
        !(course.name == name ||
            course.name.contains(name) ||
            name.contains(course.name))) {
      continue;
    }
    bool at(int? day, int? section) =>
        day == weekday && (first == null || section == first);
    final before = at(o.fromWeekday, o.fromStartSection);
    final after = at(
      o.toWeekday ?? o.fromWeekday,
      o.toStartSection ?? o.fromStartSection,
    );
    final hit = {
      for (final w in o.affectedWeeks)
        if (before && weeks.contains(w) ||
            after && weeks.contains(w + o.weekOffset))
          w,
    };
    if (hit.isNotEmpty) matches.add((o, hit));
  }
  final when = '第 ${weeks.join('、')} 周周${timetableWeekdayNames[weekday - 1]}';
  if (matches.isEmpty) throw FormatException('$when$label没有调整过，不需要恢复');
  if (matches.length > 1) {
    throw FormatException('$when$label有不止一次调整，请写明 start_section');
  }
  return AiChange.restore(matches.single.$1, matches.single.$2);
}

String _slot(int weekday, int first, int last) =>
    '周${timetableWeekdayNames[weekday - 1]} 第 $first–$last 节';
// 每项改动在结果列表里的标题、说明和右侧标签。
(String, String, String?) describeChange(AiChange c, LocalTerm term) {
  if (c.course case final d?) {
    return (
      d.name,
      [
        _slot(d.weekday, d.startSection, d.endSection),
        weeksLabel(d.weeks),
        ?d.location,
      ].join(' · '),
      term.overlaps(d).isEmpty ? null : '冲突',
    );
  }
  if (c.exam case final e?) {
    return (
      e.name,
      [
        if (c.previous case final old? when !c.deleting)
          '${old.date} ${old.start}–${old.end} ${old.location} ${old.seat} ${old.note} →',
        '${e.date} ${e.start}–${e.end}',
        if (e.location.isNotEmpty) e.location,
        if (e.note.isNotEmpty) e.note,
        if (e.seat.isNotEmpty) e.seat,
      ].join(' · '),
      c.deleting
          ? '删除考试'
          : c.previous != null
          ? '修改考试'
          : '考试',
    );
  }
  if (c.rule case final o?) {
    final name =
        term.courses
            .where((item) => item.courseKey == o.courseKey)
            .firstOrNull
            ?.name ??
        '课程';
    return (
      name,
      [
        '${weeksLabel(c.weeks)}${_slot(o.fromWeekday ?? 1, o.fromStartSection ?? 1, o.fromEndSection ?? 1)}',
        ?o.fromRoom,
      ].join(' · '),
      '恢复原安排',
    );
  }
  final b = c.block!, weeks = weeksLabel(c.weeks);
  if (c.deleting) return (b.name, '包含所有周次与调整记录', '删除整门课');
  final from = '$weeks${_slot(b.weekday, b.startSection, b.endSection)}';
  return switch (c.type!) {
    ScheduleOverrideType.cancel => (b.name, from, '停课'),
    ScheduleOverrideType.changeRoom => (
      b.name,
      '$from · 教室改为 ${c.target!.newRoom}',
      '换教室',
    ),
    _ => (
      b.name,
      '$from → ${c.offset == 0 ? '' : weeksLabel({for (final w in c.weeks) w + c.offset})}'
          '${_slot(c.target!.weekday, c.target!.startSection, c.target!.endSection)}'
          '${c.target!.newRoom == null ? '' : ' · ${c.target!.newRoom}'}',
      '调课',
    ),
  };
}

/// 添加课程里的 AI 识别：复制提示词交给任意 AI，粘贴回复，核对后追加为手动课程。
/// GitHub 完整版（[aiBuiltinEnabled]）另可用用户自己填的 AI 接口直接识别图片或文字。
/// 回复都在本机解析，教务导入的课不受影响。
class AiImportPage extends StatefulWidget {
  const AiImportPage(this.store, {super.key});
  final WorkspaceStore store;
  @override
  State<AiImportPage> createState() => _AiImportState();
}

class _AiImportState extends State<AiImportPage> {
  late final revision = widget.store.revision;
  final reply = TextEditingController();
  final note = TextEditingController();
  final scroll = ScrollController();
  List<AiChange>? found;
  bool saving = false;
  String? error;

  LocalTerm get term => widget.store.book.active;

  bool asking = false;
  HttpClient? http;

  /// 用户在「AI 接口」里填的服务；没填 API Key 时为 null，直接识别的两行置灰。
  AiEndpoint? endpoint;
  AiProfiles? _settings;

  @override
  void initState() {
    super.initState();
    if (aiBuiltinEnabled) loadEndpoint();
  }

  Future<void> loadEndpoint() async {
    final settings = await AiProfiles.load();
    if (mounted) {
      setState(() {
        _settings = settings;
        endpoint = settings.endpoint;
      });
    }
  }

  Future<void> openSettings() async {
    FocusScope.of(context).unfocus();
    await Navigator.push(
      context,
      aiRoute<void>(context, (_) => const AiSettingsPage()),
    );
    await loadEndpoint();
  }

  @override
  void dispose() {
    http?.close(force: true);
    reply.dispose();
    note.dispose();
    scroll.dispose();
    super.dispose();
  }

  void edited() => setState(() {
    found = null;
    error = null;
  });

  Future<void> copyPrompt() async {
    await Clipboard.setData(
      ClipboardData(text: aiImportPrompt(term, note.text)),
    );
    if (mounted) showDockToast(context, '提示词已复制');
  }

  Future<void> paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (!mounted) return;
    if (text == null || text.trim().isEmpty) {
      showDockToast(context, '剪贴板里没有文字');
      return;
    }
    reply.text = text;
    edited();
  }

  /// 有图时发图加提示词；没图时只发提示词，补充说明里粘贴的通知文字就是内容。
  Future<void> askEndpoint({required bool withImage}) async {
    FocusScope.of(context).unfocus();
    final e = endpoint;
    if (e == null) return;
    List<int>? image;
    var mime = 'image/jpeg';
    if (withImage) {
      final path = await pickPhoto();
      if (path == null || !mounted) return;
      image = await File(path).readAsBytes();
      mime = switch (path.split('.').last.toLowerCase()) {
        'png' => 'image/png',
        'webp' => 'image/webp',
        'gif' => 'image/gif',
        _ => 'image/jpeg',
      };
    }
    setState(() {
      asking = true;
      found = null;
      error = null;
    });
    final settings = _settings!;
    final adapter = settings.adapterFor(e);
    try {
      final text = await askAiEndpoint(
        http ??= HttpClient()..connectionTimeout = const Duration(seconds: 15),
        e,
        aiImportPrompt(term, note.text),
        adapter: adapter,
        image: image,
        mime: mime,
      );
      if (!mounted) return;
      reply.text = text;
      setState(() => asking = false);
      recognize();
    } on AiEndpointException catch (e) {
      if (mounted) {
        setState(() {
          asking = false;
          error = e.message;
        });
      }
    } finally {
      http?.close(force: true);
      http = null;
      await settings.remember(e, adapter);
    }
  }

  void recognize() {
    FocusScope.of(context).unfocus();
    try {
      setState(() {
        found = parseAiReply(reply.text, term);
        error = null;
      });
      // 结果排在列表最后，常在屏幕外；识别后滚过去给用户核对。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (scroll.hasClients) {
          scroll.animateTo(
            scroll.position.maxScrollExtent,
            duration: IosSpring.smooth.settle,
            curve: IosSpring.smooth.curve,
          );
        }
      });
    } on FormatException catch (e) {
      setState(() => error = e.message);
    }
  }

  Future<void> save() async {
    final drafts = found!;
    setState(() => saving = true);
    try {
      await widget.store.change((b) {
        for (final d in drafts) {
          d.applyTo(b.active);
        }
      }, expected: revision);
      if (!mounted) return;
      final host = Navigator.of(context).context;
      Navigator.pop(context, true);
      if (host.mounted) showDockToast(host, '已${actionLabel(drafts)}');
    } catch (_) {
      if (mounted) {
        setState(() {
          saving = false;
          error = widget.store.revision == revision
              ? '保存失败，请重试'
              : '课表已变化，请返回重新打开 AI 识别';
        });
      }
    }
  }

  /// 全是新增课程/考试时分别说「添加 N 门课程 / N 场考试」，混合或含调课时说「添加 / 修改 N 项」。
  String actionLabel(List<AiChange> changes) {
    if (changes.every((c) => c.course != null)) {
      return '添加 ${changes.length} 门课程';
    }
    if (changes.every((c) => c.exam != null && c.previous == null)) {
      return '添加 ${changes.length} 场考试';
    }
    if (changes.every(
      (c) => c.course != null || c.exam != null && c.previous == null,
    )) {
      return '添加 ${changes.length} 项';
    }
    return '修改 ${changes.length} 项';
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context), scheme = Theme.of(context).colorScheme;
    final drafts = found;
    final clashes = [
      for (final c in drafts ?? const <AiChange>[])
        if (c.course case final d?)
          if (term.overlaps(d) case final o when o.isNotEmpty)
            '「${d.name}」${overlapText(o)}',
    ];
    return PopScope(
      canPop: !saving,
      child: Scaffold(
        backgroundColor: ios.page,
        appBar: IosSettingsBar('AI 识别课程与考试', actions: const [], busy: saving),
        body: ListView(
          controller: scroll,
          padding: const EdgeInsets.only(bottom: 16),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          children: [
            IosGroup(
              header: '补充说明（可选）',
              footer: '例如「第 5 节从 14:00 开始」「只要第二页的课」，也可以直接粘贴调课或考试通知的文字。',
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: TextField(
                    key: const ValueKey('guga-ai-note'),
                    controller: note,
                    // 只有 GitHub 完整版的「只识别文字」要跟着输入启用。
                    onChanged: aiBuiltinEnabled ? (_) => setState(() {}) : null,
                    minLines: 2,
                    maxLines: 6,
                    style: const TextStyle(fontSize: 14, height: 1.4),
                    decoration: InputDecoration.collapsed(
                      hintText: '给 AI 的补充说明',
                      hintStyle: TextStyle(color: ios.secondary),
                    ),
                  ),
                ),
              ],
            ),
            if (aiBuiltinEnabled)
              IosGroup(
                header: 'AI 识别',
                footer: switch (endpoint) {
                  final e? =>
                    '图片和补充说明会发送到 ${chatCompletionsUri(e.url).host} 的 AI 服务，只用于这次识别。',
                  null => '先在「AI 接口」里填入你自己的 API Key，才能直接识别。',
                },
                children: [
                  IosRow(
                    key: const ValueKey('guga-ai-endpoint'),
                    icon: Icons.key_rounded,
                    tint: const Color(0xFF8E8E93),
                    title: 'AI 接口',
                    value: endpoint?.model ?? '未设置',
                    chevron: true,
                    enabled: !asking && !saving,
                    onTap: openSettings,
                  ),
                  IosRow(
                    icon: Icons.image_search_rounded,
                    tint: const Color(0xFF007AFF),
                    title: asking ? '识别中…' : '选择图片识别',
                    enabled: endpoint != null && !asking && !saving,
                    onTap: () => askEndpoint(withImage: true),
                  ),
                  IosRow(
                    icon: Icons.notes_rounded,
                    tint: const Color(0xFFFF9500),
                    title: '只识别补充说明里的文字',
                    enabled:
                        endpoint != null &&
                        !asking &&
                        !saving &&
                        note.text.trim().isNotEmpty,
                    onTap: () => askEndpoint(withImage: false),
                  ),
                ],
              ),
            IosGroup(
              header: aiBuiltinEnabled ? '或者复制提示词' : '第一步',
              footer: '把提示词和课表、考表截图、照片或通知一起发给豆包、Kimi、DeepSeek 等任意 AI。',
              children: [
                IosRow(
                  icon: Icons.content_copy_rounded,
                  tint: const Color(0xFFAF52DE),
                  title: '复制提示词',
                  subtitle: '已带上今天的日期、作息和 ${term.weeks} 个教学周',
                  onTap: copyPrompt,
                ),
              ],
            ),
            IosGroup(
              header: aiBuiltinEnabled ? '粘贴回复' : '第二步',
              footer: '识别出的课会追加为手动课程，考试会写入当前课表的考试日历，教务导入的课不受影响。回复只在本机解析，不会上传。',
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: TextField(
                    key: const ValueKey('guga-ai-reply'),
                    controller: reply,
                    minLines: 5,
                    maxLines: 10,
                    onChanged: (_) => edited(),
                    style: const TextStyle(fontSize: 14, height: 1.4),
                    decoration: InputDecoration.collapsed(
                      hintText: '粘贴 AI 的完整回复',
                      hintStyle: TextStyle(color: ios.secondary),
                    ),
                  ),
                ),
                IosRow(
                  icon: Icons.content_paste_rounded,
                  tint: const Color(0xFF34C759),
                  title: '从剪贴板粘贴',
                  onTap: paste,
                ),
              ],
            ),
            if (drafts != null)
              IosGroup(
                header: drafts.every((c) => c.course != null)
                    ? '识别结果 · ${drafts.length} 门'
                    : '识别结果 · ${drafts.length} 项',
                footer: clashes.isEmpty
                    ? null
                    : '${clashes.join('\n')}\n冲突的课仍会添加，课表上显示为橙色冲突块，点开可以调整或删除。',
                children: [
                  for (final (title, subtitle, tag) in drafts.map(
                    (c) => describeChange(c, term),
                  ))
                    IosRow(
                      title: title,
                      subtitle: subtitle,
                      trailing: tag == null
                          ? null
                          : Text(
                              tag,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: tag == '停课'
                                    ? scheme.error
                                    : tag == '考试'
                                    ? scheme.primary
                                    : const Color(0xFFFF9500),
                              ),
                            ),
                    ),
                ],
              ),
          ],
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            // 出错提示贴着按钮：上面多了补充说明后，列表里的提示常在屏幕外。
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                    child: Text(
                      error!,
                      style: TextStyle(color: scheme.error, fontSize: 14),
                    ),
                  ),
                ListenableBuilder(
                  listenable: reply,
                  builder: (context, _) => FilledButton(
                    key: const ValueKey('guga-ai-action'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(50),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      textStyle: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    onPressed: saving || asking || reply.text.trim().isEmpty
                        ? null
                        : drafts == null
                        ? recognize
                        : save,
                    child: Text(
                      saving
                          ? '添加中…'
                          : drafts == null
                          ? '识别'
                          : actionLabel(drafts),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
