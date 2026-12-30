import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:timetable/timetable.dart';

import '../../../ai_import.dart';
import '../../../ios.dart';
import '../../workspaces/transfer.dart';
import '../../workspaces/workspace.dart';
import '../security/capabilities.dart';
import 'protocol.dart';
import 'registry.dart';
import 'renderer.dart' show gugaSeriesColor, gugaTextColor;
import 'teaching.dart';

part 'week_grid.dart';

/// 本机数据组件：timeline（考试时间线）、week_grid（周课表 + 调课预览）。
/// 日期、时间、节次全部由本机课表计算，模型只给范围，不给任何日期时间事实。
/// 视觉参数对应 output/design/guga-ui-components.html v1 设计稿。

const _tabular = [FontFeature.tabularFigures()];

DateTime _utc(DateTime d) => DateTime.utc(d.year, d.month, d.day);

DateTime? _parseDay(String? s) {
  if (s == null) return null;
  final d = DateTime.tryParse(s);
  if (d == null || calendarDate(d) != s) return null;
  return DateTime.utc(d.year, d.month, d.day);
}

// ───────────────────────── 考试时间线：数据 ─────────────────────────

class GugaExamEntry {
  const GugaExamEntry({
    required this.exam,
    required this.daysLeft,
    required this.ongoing,
    required this.clashes,
    required this.overlaps,
    this.gapDays,
  });

  final LocalExam exam;
  String get locationLabel =>
      exam.location.trim().isEmpty ? '地点未录入' : exam.location.trim();
  final int daysLeft;
  final bool ongoing;

  /// 与之时间重叠的其他考试名称。
  final List<String> clashes;
  final List<GugaExamOverlap> overlaps;

  /// 距下一场考试之间完整空出的天数；没有下一场或相邻日期时为 null。
  final int? gapDays;
}

class GugaExamOverlap {
  const GugaExamOverlap({
    required this.start,
    required this.end,
    required this.withName,
  });
  final String start, end, withName;
}

class GugaDensityDay {
  const GugaDensityDay(this.date, this.count);
  final DateTime date;
  final int count;
}

class GugaTimelineModel {
  const GugaTimelineModel({
    required this.today,
    required this.from,
    required this.to,
    required this.entries,
    required this.days,
  });

  final DateTime today, from, to;
  final List<GugaExamEntry> entries;
  final List<GugaDensityDay> days;
}

GugaTimelineModel buildExamTimeline(
  LocalTerm term, {
  DateTime? today,
  String? from,
  String? to,
  Set<String>? ids,
  DateTime? now,
}) {
  final base = _utc(today ?? schoolToday());
  var start = _parseDay(from) ?? base;
  var end = _parseDay(to) ?? start.add(const Duration(days: 30));
  if (end.isBefore(start)) end = start;
  if (end.difference(start).inDays > 62) {
    end = start.add(const Duration(days: 62));
  }
  final startKey = calendarDate(start), endKey = calendarDate(end);
  final list = [
    for (final e in term.exams)
      if (e.date.compareTo(startKey) >= 0 &&
          e.date.compareTo(endKey) <= 0 &&
          (ids == null || ids.isEmpty || ids.contains(e.id)))
        e,
  ]..sort((a, b) => '${a.date}${a.start}'.compareTo('${b.date}${b.start}'));

  bool overlap(LocalExam a, LocalExam b) =>
      a.date == b.date &&
      a.startMinute < b.endMinute &&
      b.startMinute < a.endMinute;

  final clock = now ?? DateTime.now();
  final entries = <GugaExamEntry>[];
  for (final (i, e) in list.indexed) {
    final clashes = <String>[];
    final grouped = <(String, String), Set<String>>{};
    for (final other in list) {
      if (identical(other, e) || !overlap(e, other)) continue;
      clashes.add(other.name);
      final start = e.startMinute >= other.startMinute ? e.start : other.start;
      final end = e.endMinute <= other.endMinute ? e.end : other.end;
      (grouped[(start, end)] ??= <String>{}).add(other.name);
    }
    final overlaps = [
      for (final pair in grouped.entries)
        GugaExamOverlap(
          start: pair.key.$1,
          end: pair.key.$2,
          withName: pair.value.join('、'),
        ),
    ];
    int? gap;
    if (i + 1 < list.length) {
      final a = e.parsedDate, b = list[i + 1].parsedDate;
      if (a != null && b != null) {
        final d = b.difference(a).inDays - 1;
        if (d >= 1) gap = d;
      }
    }
    entries.add(
      GugaExamEntry(
        exam: e,
        daysLeft: e.daysUntil(base),
        ongoing: e.isOngoing(clock),
        clashes: clashes,
        overlaps: overlaps,
        gapDays: gap,
      ),
    );
  }

  final days = <GugaDensityDay>[];
  for (var d = start; !d.isAfter(end); d = d.add(const Duration(days: 1))) {
    final key = calendarDate(d);
    final same = [
      for (final x in entries)
        if (x.exam.date == key) x,
    ];
    days.add(GugaDensityDay(d, same.length));
  }
  return GugaTimelineModel(
    today: base,
    from: start,
    to: end,
    entries: entries,
    days: days,
  );
}

// ───────────────────────── 考试时间线：界面 ─────────────────────────

Widget buildGugaTimeline(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  if (!render.capabilities.allows(AiCapability.readExams)) {
    return const _LocalNotice('未授权读取考试');
  }
  final term = render.term;
  if (term == null) return const _LocalNotice('需要本机课表才能显示考试时间线');
  final p = node.props;
  final model = buildExamTimeline(
    term,
    from: p['from'] as String?,
    to: p['to'] as String?,
    ids: {for (final id in (p['examIds'] as List?) ?? const []) '$id'},
  );
  return _TimelineView(model: model, render: render);
}

class _LocalNotice extends StatelessWidget {
  const _LocalNotice(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ios.fill,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Text(text, style: TextStyle(fontSize: 13.5, color: ios.secondary)),
    );
  }
}

class _TimelineView extends StatelessWidget {
  const _TimelineView({required this.model, required this.render});
  final GugaTimelineModel model;
  final GugaRenderContext render;

  String _chip(GugaExamEntry e) {
    if (e.ongoing) return '进行中';
    if (e.daysLeft < 0) return '已结束';
    if (e.daysLeft == 0) return '今天';
    if (e.daysLeft == 1) return '明天';
    return '${e.daysLeft} 天后';
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ios = IosColors.of(context);
    if (model.entries.isEmpty) {
      return const _LocalNotice('这段时间没有考试安排');
    }
    final green = gugaTextColor('green', dark: dark);
    final examColor = {
      for (final (i, entry) in model.entries.indexed)
        entry.exam.date: i.isEven ? 'blue' : 'purple',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _DensityStrip(model: model, colorOf: (d) => examColor[calendarDate(d)]),
        const SizedBox(height: 14),
        for (final (i, e) in model.entries.indexed) ...[
          if (i > 0)
            Padding(
              padding: EdgeInsets.only(
                left: 64,
                top: model.entries[i - 1].gapDays == null ? 8 : 6,
                bottom: model.entries[i - 1].gapDays == null ? 0 : 6,
              ),
              child: model.entries[i - 1].gapDays == null
                  ? const SizedBox.shrink()
                  : Text.rich(
                      TextSpan(
                        style: TextStyle(fontSize: 12, color: ios.secondary),
                        children: [
                          const TextSpan(text: '间隔 '),
                          TextSpan(
                            text: '${model.entries[i - 1].gapDays}',
                            style: TextStyle(
                              color: green,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          TextSpan(
                            text: model.entries[i - 1].gapDays! >= 2
                                ? ' 天 · 可安排整块复习'
                                : ' 天',
                          ),
                        ],
                      ),
                    ),
            ),
          _ExamRow(
            entry: e,
            chip: _chip(e),
            role: i.isEven ? 'blue' : 'purple',
            dark: dark,
            onTap: () => render.dispatcher.dispatch(
              context: context,
              controller: render.controller,
              action: {'type': 'open_exam', 'examId': e.exam.id},
            ),
          ),
        ],
      ],
    );
  }
}

class _DensityStrip extends StatelessWidget {
  const _DensityStrip({required this.model, required this.colorOf});
  final GugaTimelineModel model;
  final String? Function(DateTime) colorOf;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ios = IosColors.of(context);
    final blue = gugaSeriesColor('blue', dark: dark);
    final many = model.days.length > 31;
    return SizedBox(
      height: 48,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final d in model.days)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 1.2),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Container(
                      height: d.count == 0 ? 6 : 16 + 4.0 * d.count.clamp(1, 4),
                      decoration: BoxDecoration(
                        color: d.count == 0
                            ? ios.fill
                            : gugaSeriesColor(
                                colorOf(d.date) ?? 'blue',
                                dark: dark,
                              ),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    const SizedBox(height: 3),
                    SizedBox(
                      height: 12,
                      child:
                          (many && d.date.day % 5 != 0 && d.date != model.from)
                          ? null
                          : FittedBox(
                              child: Text(
                                '${d.date.day}',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: d.date == model.today
                                      ? FontWeight.w700
                                      : FontWeight.w400,
                                  color: d.date == model.today
                                      ? blue
                                      : ios.secondary,
                                  fontFeatures: _tabular,
                                ),
                              ),
                            ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ExamRow extends StatelessWidget {
  const _ExamRow({
    required this.entry,
    required this.chip,
    required this.role,
    required this.dark,
    required this.onTap,
  });

  final GugaExamEntry entry;
  final String chip;
  final String role;
  final bool dark;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final accent = gugaSeriesColor(role, dark: dark);
    final red = gugaTextColor('red', dark: dark);
    final e = entry.exam;
    final day = e.parsedDate;
    final meta = [
      '考试 ${e.start}–${e.end}',
      entry.locationLabel,
      if (e.seat.isNotEmpty) '座位 ${e.seat}',
    ].join(' · ');
    final conflicts = entry.overlaps
        .map((o) => '${o.start} 到 ${o.end} 与 ${o.withName}')
        .join('，');
    return Semantics(
      container: true,
      excludeSemantics: true,
      button: true,
      onTap: onTap,
      label:
          '${e.name} ${e.date} $meta${conflicts.isEmpty ? '' : '，冲突时段：$conflicts'}，点按查看详情',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 52,
              child: Column(
                children: [
                  Text(
                    day == null ? '--' : '${day.day}',
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      height: 1.1,
                      letterSpacing: -.5,
                      fontFeatures: _tabular,
                    ),
                  ),
                  Text(
                    day == null
                        ? ''
                        : '周${timetableWeekdayNames[day.weekday - 1]}',
                    style: TextStyle(fontSize: 11.5, color: ios.secondary),
                  ),
                  const SizedBox(height: 4),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: gugaTint(role, dark: dark),
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        chip,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: gugaTextColor(role, dark: dark),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
                decoration: BoxDecoration(
                  color: gugaCellFill(dark),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: gugaCardLine(dark)),
                ),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: -16,
                      top: 0,
                      bottom: 0,
                      child: Container(
                        width: 4,
                        decoration: BoxDecoration(
                          color: accent,
                          borderRadius: const BorderRadius.horizontal(
                            right: Radius.circular(3),
                          ),
                        ),
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          e.name,
                          style: const TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          meta,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.5,
                            color: ios.secondary,
                          ),
                        ),
                        if (entry.clashes.isNotEmpty)
                          Container(
                            margin: const EdgeInsets.only(top: 6),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: gugaTint('red', dark: dark),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              entry.overlaps
                                  .map(
                                    (o) =>
                                        '${o.start}–${o.end} 冲突 · 与「${o.withName}」重叠',
                                  )
                                  .join('；'),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: red,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
