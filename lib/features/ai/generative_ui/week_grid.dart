part of 'local_views.dart';

// ───────────────────────── 周课表：数据 ─────────────────────────

enum GugaWeekKind { course, exam, ghost, moved }

class GugaWeekBlock {
  const GugaWeekBlock({
    required this.col,
    required this.row1,
    required this.row2,
    required this.title,
    required this.kind,
    this.sub,
    this.examTime,
    this.color = 'blue',
  });

  final int col, row1, row2;
  final String title;
  final String? sub, examTime;
  final GugaWeekKind kind;
  final String color;
}

class GugaWeekModel {
  const GugaWeekModel({
    required this.monday,
    required this.week,
    required this.rows,
    required this.days,
    required this.todayCol,
    required this.blocks,
    required this.hasChanges,
    this.note,
  });

  final DateTime monday;
  final int week;
  final int rows;
  final List<DateTime> days;
  final int todayCol;
  final List<GugaWeekBlock> blocks;
  final bool hasChanges;
  final String? note;
}

const _courseColors = ['blue', 'purple', 'teal', 'orange', 'green'];
String _colorFor(String name) {
  var h = 0;
  for (final u in name.codeUnits) {
    h = (h * 31 + u) & 0x7fffffff;
  }
  return _courseColors[h % _courseColors.length];
}

int? _minutes(String s) {
  final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(s.trim());
  return m == null ? null : int.parse(m[1]!) * 60 + int.parse(m[2]!);
}

/// [changes] 是与 `{"courses":[...]}` 相同的变更行；先经 [parseAiReply] 对着真实课表校验，
/// 校验失败时不画预览，只在 [GugaWeekModel.note] 里说明原因。
GugaWeekModel buildWeekGrid(
  LocalTerm term, {
  DateTime? date,
  List<Object?> changes = const [],
  bool includeExams = true,
  DateTime? today,
}) {
  final base = _utc(date ?? today ?? schoolToday());
  final monday = base.subtract(Duration(days: base.weekday - 1));
  final days = [for (var i = 0; i < 7; i++) monday.add(Duration(days: i))];
  final keys = [for (final d in days) calendarDate(d)];
  final firstMonday = _utc(timetableWeekStartForPage(term.start, 0));
  final week = monday.difference(firstMonday).inDays ~/ 7 + 1;
  final todayKey = calendarDate(_utc(today ?? schoolToday()));
  String? note;

  List<AiChange> parsed = const [];
  final rows = [
    for (final c in changes)
      if (c is Map) Map<String, dynamic>.from(c),
  ];
  if (rows.isNotEmpty) {
    try {
      parsed = parseAiReply(jsonEncode({'courses': rows}), term);
    } on FormatException catch (e) {
      note = '调课预览无法对应到课表：${e.message}';
    }
  }

  bool sameSlot(CourseBlock a, CourseBlock b) =>
      a.courseKey == b.courseKey &&
      a.meetingKey == b.meetingKey &&
      a.weekday == b.weekday &&
      a.startSection == b.startSection;
  final replaced = <CourseBlock>[
    for (final c in parsed)
      if (c.block != null && c.weeks.contains(week)) c.block!,
  ];

  final blocks = <GugaWeekBlock>[];
  try {
    for (final o in courseOccurrences(term)) {
      final key = calendarDate(o.day);
      final col = keys.indexOf(key);
      if (col < 0) continue;
      if (replaced.any((b) => sameSlot(b, o.course))) continue;
      blocks.add(
        GugaWeekBlock(
          col: col,
          row1: o.course.startSection,
          row2: o.course.endSection,
          title: o.course.name,
          sub: o.course.location,
          kind: GugaWeekKind.course,
          color: _colorFor(o.course.name),
        ),
      );
    }
  } on FormatException catch (e) {
    note ??= e.message;
  }

  final sections = term.starts.length.clamp(1, 14);
  for (final e in includeExams ? term.exams : const <LocalExam>[]) {
    final col = keys.indexOf(e.date);
    if (col < 0) continue;
    final periods = term.periodsOn(days[col]);
    final s = _minutes(e.start), f = _minutes(e.end);
    var r1 = 1, r2 = 1;
    if (s != null && f != null) {
      int? first, last;
      for (var i = 0; i < periods.starts.length && i < sections; i++) {
        final ps = _minutes(periods.starts[i]), pe = _minutes(periods.ends[i]);
        if (ps == null || pe == null) continue;
        if (pe > s && ps < f) {
          first ??= i + 1;
          last = i + 1;
        }
      }
      r1 = first ?? (s >= (_minutes(periods.ends.last) ?? 1440) ? sections : 1);
      r2 = last ?? r1;
    }
    blocks.add(
      GugaWeekBlock(
        col: col,
        row1: r1,
        row2: r2,
        title: '考试',
        sub: e.name,
        examTime: '${e.start}–${e.end}',
        kind: GugaWeekKind.exam,
        color: 'blue',
      ),
    );
  }

  for (final c in parsed) {
    if (c.course case final d?) {
      if (d.weeks.contains(week)) {
        blocks.add(
          GugaWeekBlock(
            col: d.weekday - 1,
            row1: d.startSection,
            row2: d.endSection,
            title: d.name,
            sub: '新增',
            kind: GugaWeekKind.moved,
            color: 'purple',
          ),
        );
      }
      continue;
    }
    final b = c.block;
    if (b == null) continue;
    final here = c.weeks.contains(week);
    if (c.deleting || c.type == ScheduleOverrideType.cancel) {
      if (here) {
        blocks.add(
          GugaWeekBlock(
            col: b.weekday - 1,
            row1: b.startSection,
            row2: b.endSection,
            title: b.name,
            sub: '停课',
            kind: GugaWeekKind.ghost,
            color: 'purple',
          ),
        );
      }
      continue;
    }
    final t = c.target!;
    if (c.type == ScheduleOverrideType.changeRoom) {
      if (here) {
        blocks.add(
          GugaWeekBlock(
            col: b.weekday - 1,
            row1: b.startSection,
            row2: b.endSection,
            title: b.name,
            sub: t.newRoom,
            kind: GugaWeekKind.moved,
            color: 'purple',
          ),
        );
      }
      continue;
    }
    if (here) {
      blocks.add(
        GugaWeekBlock(
          col: b.weekday - 1,
          row1: b.startSection,
          row2: b.endSection,
          title: b.name,
          sub: '原',
          kind: GugaWeekKind.ghost,
          color: 'purple',
        ),
      );
    }
    if (c.weeks.any((w) => w + c.offset == week)) {
      blocks.add(
        GugaWeekBlock(
          col: t.weekday - 1,
          row1: t.startSection,
          row2: t.endSection,
          title: b.name,
          sub: t.newRoom ?? '新',
          kind: GugaWeekKind.moved,
          color: 'purple',
        ),
      );
    }
  }

  final used = blocks.fold<int>(0, (m, b) => math.max(m, b.row2));
  return GugaWeekModel(
    monday: monday,
    week: week,
    rows: math.min(sections, math.max(used, 8)),
    days: days,
    todayCol: keys.indexOf(todayKey),
    blocks: blocks,
    hasChanges: parsed.isNotEmpty,
    note: note,
  );
}

// ───────────────────────── 周课表：界面 ─────────────────────────

Widget buildGugaWeekGrid(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  if (!render.capabilities.allows(AiCapability.readSchedule)) {
    return const _LocalNotice('未授权读取课表');
  }
  final term = render.term;
  if (term == null) return const _LocalNotice('需要本机课表才能显示周课表');
  final p = node.props;
  final model = buildWeekGrid(
    term,
    date: _parseDay(p['date'] as String?),
    changes: (p['changes'] as List?) ?? const [],
    includeExams: render.capabilities.allows(AiCapability.readExams),
  );
  return _WeekGridView(model: model);
}

class _WeekGridView extends StatelessWidget {
  const _WeekGridView({required this.model});
  final GugaWeekModel model;

  static const _left = 22.0, _head = 50.0, _rowH = 24.0;

  bool get _overlapping {
    final taken = <(int, int)>{};
    for (final b in model.blocks) {
      for (var section = b.row1; section <= b.row2; section++) {
        if (!taken.add((b.col, section))) return true;
      }
    }
    return false;
  }

  // 多项共用同一格或字号放大时，按日期列出完整记录，避免叠盖。
  Widget _agenda() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final (col, day) in model.days.indexed)
        for (final b in model.blocks.where((b) => b.col == col))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              [
                '${day.month} 月 ${day.day} 日',
                if (b.kind != GugaWeekKind.exam) '第 ${b.row1}–${b.row2} 节',
                if (b.kind == GugaWeekKind.ghost) '原来的安排',
                if (b.kind == GugaWeekKind.moved) '调整后',
                b.title,
                if (b.sub != null && !['', '原', '新'].contains(b.sub)) b.sub!,
                if (b.examTime != null) b.examTime!,
              ].join(' · '),
            ),
          ),
      if (model.note != null) Text(model.note!),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ios = IosColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    final blue = gugaSeriesColor('blue', dark: dark);
    return LayoutBuilder(
      builder: (context, box) {
        final colW = (box.maxWidth - _left) / 7;
        if (model.blocks.isNotEmpty &&
            (_overlapping ||
                MediaQuery.textScalerOf(context).scale(11) > 13 ||
                colW < 32)) {
          return _agenda();
        }
        final height = _head + model.rows * _rowH;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: height,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _GridPainter(
                        rows: model.rows,
                        left: _left,
                        head: _head,
                        rowH: _rowH,
                        line: gugaCardLine(dark),
                        label: ios.secondary,
                      ),
                    ),
                  ),
                  for (var i = 0; i < 7; i++)
                    Positioned(
                      left: _left + i * colW,
                      width: colW,
                      top: 2,
                      height: _head - 6,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Column(
                          children: [
                            Text(
                              timetableWeekdayNames[i],
                              style: TextStyle(
                                fontSize: 11,
                                color: ios.secondary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Container(
                              width: 22,
                              height: 22,
                              alignment: Alignment.center,
                              decoration: i == model.todayCol
                                  ? BoxDecoration(
                                      color: blue,
                                      shape: BoxShape.circle,
                                    )
                                  : null,
                              child: Text(
                                '${model.days[i].day}',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: i == model.todayCol
                                      ? (dark
                                            ? const Color(0xFF0F141C)
                                            : Colors.white)
                                      : ink,
                                  fontFeatures: _tabular,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  for (final b in model.blocks)
                    if (b.col >= 0 && b.col < 7)
                      Positioned(
                        left: _left + b.col * colW + 1.5,
                        width: colW - 3,
                        top: _head + (b.row1 - 1) * _rowH + 1.5,
                        height: (b.row2 - b.row1 + 1) * _rowH - 3,
                        child: _WeekBlockView(block: b, dark: dark),
                      ),
                ],
              ),
            ),
            if (model.hasChanges || model.note != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  model.note ?? '虚线 = 原来的安排，实心 = 调整后',
                  style: TextStyle(
                    fontSize: 12,
                    color: model.note != null
                        ? gugaSeriesColor('orange', dark: dark)
                        : ios.secondary,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _GridPainter extends CustomPainter {
  const _GridPainter({
    required this.rows,
    required this.left,
    required this.head,
    required this.rowH,
    required this.line,
    required this.label,
  });

  final int rows;
  final double left, head, rowH;
  final Color line, label;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = line
      ..strokeWidth = .8;
    final colW = (size.width - left) / 7;
    for (var r = 0; r <= rows; r++) {
      final y = head + r * rowH;
      canvas.drawLine(Offset(left, y), Offset(size.width, y), paint);
    }
    for (var c = 0; c <= 7; c++) {
      final x = left + c * colW;
      canvas.drawLine(Offset(x, head), Offset(x, head + rows * rowH), paint);
    }
    for (var r = 1; r <= rows; r++) {
      final tp = TextPainter(
        text: TextSpan(
          text: '$r',
          style: TextStyle(fontSize: 10, color: label, fontFeatures: _tabular),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(
        canvas,
        Offset(left - 6 - tp.width, head + (r - .5) * rowH - tp.height / 2),
      );
    }
  }

  @override
  bool shouldRepaint(_GridPainter old) =>
      old.rows != rows || old.line != line || old.label != label;
}

class _WeekBlockView extends StatelessWidget {
  const _WeekBlockView({required this.block, required this.dark});
  final GugaWeekBlock block;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final color = gugaSeriesColor(block.color, dark: dark);
    final tint = gugaTint(block.color, dark: dark);
    final (Color fill, Color fg, BoxBorder? border) = switch (block.kind) {
      GugaWeekKind.exam => (
        tint,
        gugaTextColor(block.color, dark: dark),
        Border.all(color: color, width: 1.5),
      ),
      GugaWeekKind.ghost => (
        Colors.transparent,
        gugaTextColor(block.color, dark: dark),
        null,
      ),
      GugaWeekKind.moved => (
        color,
        dark ? const Color(0xFF0F141C) : Colors.white,
        null,
      ),
      GugaWeekKind.course => (
        tint,
        gugaTextColor(block.color, dark: dark),
        null,
      ),
    };
    final lines =
        ((block.row2 - block.row1 + 1) * 24 - 10) ~/
        MediaQuery.textScalerOf(context).scale(12.5);
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            block.title,
            maxLines: lines >= 4 ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10.5,
              height: 1.15,
              fontWeight: FontWeight.w700,
              color: fg,
            ),
          ),
          if (block.sub != null && block.sub!.isNotEmpty && lines >= 3)
            Text(
              block.sub!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 9.5,
                height: 1.15,
                color: fg.withValues(alpha: .85),
              ),
            ),
        ],
      ),
    );
    final shape = BorderRadius.circular(8);
    if (block.kind == GugaWeekKind.ghost) {
      return CustomPaint(
        painter: GugaDashedRRect(color: color, radius: 8),
        child: content,
      );
    }
    return Container(
      decoration: BoxDecoration(
        color: fill,
        borderRadius: shape,
        border: border,
        boxShadow: block.kind == GugaWeekKind.moved
            ? [
                BoxShadow(
                  color: color.withValues(alpha: .4),
                  blurRadius: 8,
                  offset: const Offset(0, 3),
                ),
              ]
            : null,
      ),
      child: content,
    );
  }
}
