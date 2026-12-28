import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/components/card_model.dart';
import 'package:guga_schedule/features/ai/generative_ui/actions.dart';
import 'package:guga_schedule/features/ai/plans/plan_confirmation.dart';
import 'package:guga_schedule/features/ai/plans/study_plan_model.dart';
import 'package:guga_schedule/features/ai/plans/study_plan_preview.dart';
import 'package:guga_schedule/features/ai/plans/study_plan_store.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

class _Workspace extends WorkspaceStore {
  _Workspace() : super(File('unused')) {
    book = Workbook.initial();
  }
}

String _clock(int n) =>
    '${(n ~/ 60).toString().padLeft(2, '0')}:${(n % 60).toString().padLeft(2, '0')}';
int _minute(String s) =>
    int.parse(s.split(':').first) * 60 + int.parse(s.split(':').last);

void main() {
  test('确认期间另一处更新同一计划，旧预览不能覆盖新版', () async {
    final dir = await Directory.systemTemp.createTemp('m0-queue-');
    addTearDown(() => dir.delete(recursive: true));
    final workspace = WorkspaceStore(File('${dir.path}/book.json'));
    await workspace.load();
    addTearDown(workspace.dispose);
    final store = StudyPlanStore(root: dir);
    addTearDown(store.dispose);
    final draft = scheduleStudyDraft(
      const StudyPlanDraft('计划', 2, [
        (subject: '专题', title: '练习', minutes: 40),
      ]),
      workspace.book.active,
      origin: 'queue',
    );
    final other = StudyPlanStore(root: dir);
    addTearDown(other.dispose);
    await store.savePlan(draft);
    final newer = draft.copyWith(revisionSummary: '另一处更新');
    await other.savePlan(newer);
    await expectLater(
      store.replaceConfirmed(
        draft,
        draft.copyWith(revisionSummary: '旧预览'),
        canCommit: () => true,
      ),
      throwsStateError,
    );
    await store.load(force: true);
    expect(store.byId(draft.id)!.toJson(), newer.toJson());
  });

  for (final change in ['会话', '课表修订', '工作区']) {
    test('S2 计划在排队保存期间改变$change，不能落盘或重放批准', () async {
      final dir = await Directory.systemTemp.createTemp('m0-queue-');
      addTearDown(() => dir.delete(recursive: true));
      final workspace = WorkspaceStore(File('${dir.path}/book.json'));
      await workspace.load();
      addTearDown(workspace.dispose);
      final store = StudyPlanStore(root: dir);
      addTearDown(store.dispose);
      final draft = scheduleStudyDraft(
        const StudyPlanDraft('计划', 2, [
          (subject: '专题', title: '练习', minutes: 40),
        ]),
        workspace.book.active,
        origin: 'queue',
      );
      var session = 'first';
      final approval = PlanConfirmation(
        workspace: workspace,
        initial: draft,
        allowSave: true,
        current: () => session == 'first',
      );
      final saving = approval.confirm(draft, store);
      switch (change) {
        case '会话':
          session = 'next';
        case '课表修订':
          workspace.revision++;
        case '工作区':
          final other = LocalTerm.create('新课表');
          workspace.book.tables.add(other);
          workspace.book.activeId = other.id;
      }
      await expectLater(saving, throwsStateError);
      expect(store.plansFor(draft.workspaceId), isEmpty);
      expect(await (await store.file()).exists(), isFalse);
      await expectLater(approval.confirm(draft, store), throwsStateError);
    });
  }

  test('任意重叠的占用与任务时长，用逐分钟的独立占用表复核排入的所有时段', () {
    final rng = Random(58420);
    var scheduled = 0, unscheduled = 0;
    for (var round = 0; round < 64; round++) {
      final term = LocalTerm.create('日期');
      final start = DateTime.utc(2036, 2, 26 + round);
      final count = 1 + rng.nextInt(8);
      final occupied = {
        for (var i = 0; i < count; i++)
          calendarDate(start.add(Duration(days: i))): <int>{},
      };
      for (var i = 0; i < 24; i++) {
        final date = occupied.keys.elementAt(rng.nextInt(count));
        final begin = rng.nextInt(21 * 60);
        final end = begin + 1 + rng.nextInt(150);
        term.saveExam(
          LocalExam(
            id: '$i',
            name: '考试 $i',
            date: date,
            start: _clock(begin),
            end: _clock(end),
            location: '',
          ),
        );
        for (var m = begin; m < end; m++) {
          occupied[date]!.add(m);
        }
      }
      final draft = StudyPlanDraft('计划', count, [
        for (var i = 0; i < 20; i++)
          (subject: '课程 $i', title: '任务 $i', minutes: 5 + rng.nextInt(600)),
      ]);
      final preview = scheduleStudyDraft(
        draft,
        term,
        origin: 'origin',
        now: start.add(const Duration(hours: 1, minutes: 8)),
      );
      expect(
        preview.tasks.map((t) => t.plannedMinutes),
        draft.tasks.map((item) => item.minutes),
      );
      for (final task in preview.tasks) {
        final date = task.date;
        if (date == null) {
          expect(task.start, isNull);
          expect(task.end, isNull);
          // 没有排入的任务在当前候选日内确实无法容纳。
          for (final day in occupied.entries) {
            var continuous = 0;
            for (
              var m = day.key == calendarDate(start) ? 555 : 480;
              m < 1320;
              m++
            ) {
              continuous = day.value.contains(m) ? 0 : continuous + 1;
              if (continuous >= task.plannedMinutes) fail('漏排可用时段');
            }
          }
          unscheduled++;
          continue;
        }
        scheduled++;
        expect(occupied, contains(date));
        final begin = _minute(task.start!), end = _minute(task.end!);
        expect(
          begin,
          greaterThanOrEqualTo(date == calendarDate(start) ? 555 : 480),
        );
        expect(end, lessThanOrEqualTo(1320));
        expect(end - begin, task.plannedMinutes);
        for (var m = begin; m < end; m++) {
          if (!occupied[date]!.add(m)) fail('占用重复');
        }
      }
    }
    expect(scheduled, greaterThan(0));
    expect(unscheduled, greaterThan(0));
  });
  test('卡片与预览对非补零时间给出一致的冲突结果，无效起止不能伪装成待安排', () {
    final term = LocalTerm.create('冲突');
    const day = '2031-11-11';
    term.saveExam(
      LocalExam(
        id: 'id',
        name: '考试',
        date: day,
        start: '09:00',
        end: '10:00',
        location: '',
      ),
    );
    GugaCardSpec? parse(String start, String end) => parseGugaCard(
      jsonEncode({
        'type': 'study_plan',
        'data': {
          'items': [
            {'date': day, 'start': start, 'end': end, 'subject': '复习'},
          ],
        },
      }),
      term,
    );
    final card = parse('9:05', '10:40') as StudyPlanCardSpec;
    expect(card.items.single.conflicts, isNotEmpty);
    expect(
      detectStudyPlanConflicts(draftStudyPlan(card, term.id), term),
      isNotEmpty,
    );
    for (final (s, e) in [
      ('09:30', '08:00'),
      ('15:20', '15:22'),
      ('08:10', '21:10'),
      ('2:20', '2:65'),
    ]) {
      expect(parse(s, e), isNull);
    }
  });
  testWidgets('预览超时自动停用，旧授权不可重放及替换来源', (tester) async {
    final workspace = _Workspace();
    addTearDown(workspace.dispose);
    final store = StudyPlanStore.ephemeral();
    addTearDown(store.dispose);
    final draft = scheduleStudyDraft(
      const StudyPlanDraft('计划', 2, [
        (subject: '专题', title: '练习', minutes: 40),
      ]),
      workspace.book.active,
      origin: 'a',
    );
    final confirmation = PlanConfirmation(
      workspace: workspace,
      initial: draft,
      allowSave: true,
      current: () => true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StudyPlanPreview(
            plan: draft,
            workspace: workspace,
            revision: workspace.revision,
            allowSave: true,
            validFor: const Duration(minutes: 5),
          ),
        ),
      ),
    );
    FilledButton button() =>
        tester.widget(find.widgetWithText(FilledButton, '确认保存计划'));
    expect(button().onPressed, isNotNull);
    await tester.pump(const Duration(minutes: 5));
    expect(button().onPressed, isNull);
    expect(store.plansFor(draft.workspaceId), isEmpty);
    final changed = StudyPlan.fromJson({
      ...draft.toJson(),
      'origin': 'b',
      'sourceUrls': ['https://other.example/'],
    });
    await confirmation.confirm(changed, store);
    final saved = store.plansFor(draft.workspaceId).single;
    expect(saved.origin, 'a');
    expect(saved.sourceUrls, isEmpty);
    await expectLater(confirmation.confirm(draft, store), throwsStateError);
  });
}
