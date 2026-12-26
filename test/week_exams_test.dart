import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_import.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';
import 'package:guga_schedule/main.dart';
import 'package:guga_schedule/platform/projection.dart';
import 'package:guga_schedule/week_exams.dart';
import 'package:timetable/timetable.dart';

class _Store extends WorkspaceStore {
  _Store() : super(File('unused')) {
    book = Workbook.initial()..startupAnimation = false;
  }

  @override
  Future<void> change(
    void Function(Workbook) update, {
    int? expected,
    bool Function()? canCommit,
  }) async {
    if (expected != null) expect(expected, revision);
    final next = Workbook.read(book.toJson());
    update(next);
    if (canCommit?.call() == false) throw StateError('授权已变化');
    book = next;
    revision++;
    notifyListeners();
  }
}

void main() {
  late _Store store;
  late LocalTerm term;
  late DateTime monday;
  String date(int days) => calendarDate(monday.add(Duration(days: days)));

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    store = _Store();
    term = store.book.active;
    monday = DateTime.utc(term.start.year, term.start.month, term.start.day);
  });

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester, String tab) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(393, 860);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(ValueKey('guga-dock-$tab')));
  }

  test('考试按当天作息定位，课间、边界和学期外日期不占错节次', () {
    final sunday = monday.add(const Duration(days: 6));
    term.datedPeriods = [
      DatedPeriods.create(
        '周末',
        sunday,
        sunday,
        ['09:00', '10:00', '11:00'],
        ['09:50', '10:50', '11:50'],
      ),
    ];
    final changes = parseAiReply('''{"exams":[
      {"name":"课间","date":"${date(6)}","start":"09:50","end":"10:00"},
      {"name":"跨两节","date":"${date(6)}","start":"10:00","end":"11:10"},
      {"name":"下一周","date":"${date(7)}","start":"08:00","end":"08:55"},
      {"name":"学期外","date":"${date(term.weeks * 7)}","start":"08:00","end":"09:00"}
    ]}''', term);
    for (final change in changes) {
      change.applyTo(term);
    }
    final events = weekExamEvents(term, term.blocks, onTap: null);
    expect(
      [
        for (final e in events)
          (e.week, e.weekday, e.slot?.first, e.slot?.last),
      ],
      [(1, 7, null, null), (1, 7, 2, 3), (2, 1, 1, 1)],
    );
    expect(term.exams, hasLength(4));
    expect(term.blocks, isEmpty);
  });

  testWidgets('只导入考试也能翻到对应周、点开详情和移除考试', (tester) async {
    final changes = parseAiReply('''{"exams":[
      {"name":"不导入","date":"${date(0)}","start":"08:00","end":"09:00"},
      {"name":"高等数学","date":"${date(13)}","start":"09:00","end":"11:00","location":"A101","seat":"05号"},
      {"name":"英语听力","date":"${date(8)}","start":"12:00","end":"12:45"}
    ]}''', term);
    for (final change in changes.skip(1)) {
      change.applyTo(term);
    }
    expect(term.exams, hasLength(2));
    expect(term.courses, isEmpty);
    await open(tester, 'schedule');
    expect(find.text('不导入'), findsNothing);
    await tester.drag(find.byType(PageView).first, const Offset(-340, 0));
    await tester.pumpAndSettle();
    expect(find.text('第 2 周'), findsOneWidget);
    expect(find.textContaining('2 场考试 · '), findsOneWidget);
    expect(find.text('高等数学'), findsOneWidget);
    expect(find.text('@A101'), findsOneWidget);
    expect(find.textContaining('12:00–12:45'), findsOneWidget);
    expect(find.textContaining('05号'), findsNothing);
    expect(find.text('暂无课表'), findsNothing);
    await tap(tester, find.text('高等数学'));
    expect(find.text('编辑考试'), findsOneWidget);
    expect(find.text('05号'), findsOneWidget);
    await tap(tester, find.text('取消'));
    await store.change((b) => b.active.exams.clear());
    await tester.pumpAndSettle();
    expect(find.text('暂无课表'), findsOneWidget);
  });

  testWidgets('小组件分别打开本学期考试和本周课表', (tester) async {
    scheduleDestination.value = 'exams';
    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    expect(find.text('本学期考试'), findsOneWidget);
    expect(scheduleDestination.value, isNull);
    await tap(tester, find.text('完成'));
    scheduleDestination.value = 'timetable';
    await tester.pumpAndSettle();
    expect(find.text('本学期考试'), findsNothing);
    expect(find.text('暂无课表'), findsOneWidget);
  });

  testWidgets('考试不遮住本周课程、不与灰色预告叠放，改期后只在新周展示', (tester) async {
    final changes = parseAiReply('''{
      "courses":[
        {"name":"物理","weekday":1,"start_section":1,"end_section":2,"weeks":[1]},
        {"name":"下周的课","weekday":2,"start_section":1,"end_section":2,"weeks":[2]}
      ],
      "exams":[
        {"name":"力学","date":"${date(0)}","start":"09:00","end":"10:30"},
        {"name":"代数","date":"${date(1)}","start":"08:00","end":"09:40"},
        {"name":"听力","date":"${date(1)}","start":"09:00","end":"09:30"}
      ]}''', term);
    for (final change in changes) {
      change.applyTo(term);
    }
    await open(tester, 'schedule');
    final header = tester.getTopLeft(find.byType(TimetableWeekdayHeader)).dy;
    expect(tester.getTopLeft(find.text('力学')).dy, lessThan(header));
    expect(tester.getTopLeft(find.text('听力')).dy, lessThan(header));
    expect(tester.getTopLeft(find.text('代数')).dy, greaterThan(header));
    expect(find.text('物理'), findsOneWidget);
    expect(find.text('下周的课'), findsNothing);
    await tap(tester, find.text('力学'));
    expect(find.text('编辑考试'), findsOneWidget);
    await tap(tester, find.text('取消'));
    await store.change((b) {
      parseAiReply(
        '''{"exams":[{"op":"update","name":"力学","date":"${date(9)}"}]}''',
        b.active,
      ).single.applyTo(b.active);
    });
    await tester.pumpAndSettle();
    expect(find.text('力学'), findsNothing);
    await tester.drag(find.byType(PageView).first, const Offset(-340, 0));
    await tester.pumpAndSettle();
    expect(find.text('力学'), findsOneWidget);
    expect(find.text('下周的课'), findsOneWidget);
    expect(find.text('听力'), findsNothing);
    expect(find.text('代数'), findsNothing);
    await store.change((b) => b.active.removeExam(term.exams.first.id));
    await tester.pumpAndSettle();
    expect(find.text('力学'), findsNothing);
  });
}
