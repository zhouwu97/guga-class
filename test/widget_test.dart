import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/about_page.dart';
import 'package:guga_schedule/accent.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/ai_import.dart';
import 'package:guga_schedule/features/ai/assistant.dart';
import 'package:guga_schedule/appearance_page.dart';
import 'package:guga_schedule/features/school_import/import_draft.dart';
import 'package:guga_schedule/features/school_import/import_page.dart';
import 'package:guga_schedule/features/school_import/preview.dart';
import 'package:guga_schedule/features/school_import/school_import.dart';
import 'package:guga_schedule/features/workspaces/transfer.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';
import 'package:guga_schedule/glass_dock.dart';
import 'package:guga_schedule/ios.dart';
import 'package:guga_schedule/main.dart';
import 'package:guga_schedule/oklch.dart';
import 'package:guga_schedule/periods_page.dart';
import 'package:guga_schedule/platform/calendar_sync.dart';
import 'package:guga_schedule/settings_tab.dart';
import 'package:guga_schedule/today_page.dart';
import 'package:guga_schedule/wallpaper_tint.dart';
import 'package:guga_schedule/week_grid.dart';
import 'package:timetable/timetable.dart';

class _RealHttp extends HttpOverrides {}

class _SchoolAssets extends CachingAssetBundle {
  _SchoolAssets(this.files);
  final Map<String, String> files;
  @override
  Future<ByteData> load(String key) async {
    final value = files[key];
    if (value == null) return rootBundle.load(key);
    return ByteData.sublistView(Uint8List.fromList(utf8.encode(value)));
  }
}

void main() {
  late Directory dir;
  late WorkspaceStore store;
  Json row(String name, {int day = 1, String? classId}) => {
    'name': name,
    'day': day,
    'startSection': 1,
    'endSection': 2,
    'weeks': [1, 3],
    'teachingClassId': classId,
    'position': 'A101',
  };
  ImportDraft draft(List<Json> rows) => ImportDraft.capture(
    {'rows': rows},
    store.book.active,
    '学校',
    school: 'test',
  );
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('guga-test-');
    store = WorkspaceStore(File('${dir.path}/workbook.json'));
    await store.load();
    store.guidePending = false;
    store.book.startupAnimation = false;
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  testWidgets('使用教程仅新建本机文件时自动显示，跳过后可从设置重看并加课', (t) async {
    final fresh = WorkspaceStore(File('${dir.path}/fresh.json'));
    await t.runAsync(fresh.load);
    fresh.book.startupAnimation = false;
    await t.pumpWidget(GugaApp(store: fresh));
    await t.pumpAndSettle();
    await t.tap(find.text('跳过'));
    await t.pumpAndSettle();
    await t.pumpWidget(const SizedBox());
    final reopened = WorkspaceStore(fresh.file);
    await t.runAsync(reopened.load);
    reopened.book.startupAnimation = false;
    await t.pumpWidget(GugaApp(store: reopened));
    await t.pumpAndSettle();
    expect(find.text('欢迎使用咕嘎课程表'), findsNothing);
    await t.tap(find.byKey(const ValueKey('guga-dock-settings')));
    await t.pumpAndSettle();
    final list = find
        .descendant(
          of: find.byType(SettingsTab),
          matching: find.byType(Scrollable),
        )
        .first;
    await t.scrollUntilVisible(find.text('使用教程'), 300, scrollable: list);
    await t.drag(list, const Offset(0, -400));
    await t.pumpAndSettle();
    await t.tap(find.text('使用教程'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('手动添加课程'));
    await t.pumpAndSettle();
    await t.tap(find.text('手动添加课程'));
    await t.pumpAndSettle();
    expect(find.text('添加课程'), findsOneWidget);
  });

  testWidgets('使用教程可直接打开导入页', (t) async {
    store.guidePending = true;
    store.book.startupAnimation = true;
    await t.pumpWidget(GugaApp(store: store));
    await t.pump(const Duration(milliseconds: 600));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('去导入课表'));
    await t.pumpAndSettle();
    await t.tap(find.text('去导入课表'));
    // 学校列表异步加载时有持续动画，只等路由切换完成。
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byType(ImportPage), findsOneWidget);
  });
  test('检查更新只把更高的版本号当作新版本', () {
    for (final (tag, current, newer) in [
      ('v1.1.0', '1.0.0', true),
      ('1.0.1', '1.0.0', true),
      ('v2', '1.9.9', true),
      ('1.0.0', '1.0.0', false),
      ('v1.0', '1.0.0', false),
      ('0.9.9', '1.0.0', false),
      ('1.10.0', '1.9.0', true),
      ('1.1.0-beta.1', '1.0.0', true),
      ('1.1.0-beta.1', '1.1.0', false),
      ('1.1.0', '1.1.0-beta.2', true),
      ('1.1.0-beta.10', '1.1.0-beta.9', true),
      ('1.1.0-rc.1', '1.1.0-beta.3', true),
      ('1.0.0+2', '1.0.0', false),
      ('V1.0.1+5', '1.0.0+9', true),
    ]) {
      expect(isNewerVersion(tag, current), newer, reason: '$tag vs $current');
    }
  });

  test('预览不写盘，确认一次；切换后晚到草稿失效，离线重开保留手动课程', () async {
    await store.change(
      (b) => b.active.saveManual((
        name: '本地课',
        weekday: 2,
        startSection: 3,
        endSection: 4,
        weeks: [1],
        teacher: null,
        location: null,
        note: null,
      )),
    );
    final stamp = store.revision, old = await store.file.readAsString();
    final d = draft([row('代数', classId: 'A'), row('代数', day: 3, classId: 'B')]);
    expect(await store.file.readAsString(), old);
    expect(d.courses.length, 2);
    await d.commit(
      store,
      stamp,
      newTable: false,
      startDate: store.book.active.start,
    );
    await expectLater(
      d.commit(
        store,
        stamp,
        newTable: false,
        startDate: store.book.active.start,
      ),
      throwsStateError,
    );
    final reopened = WorkspaceStore(store.file);
    await reopened.load();
    expect(reopened.book.active.courses.map((c) => c.name), [
      '本地课',
      '代数',
      '代数',
    ]);
  });
  test('没有教学班号的课不显示内部键，有教学班号的照常显示', () async {
    await draft([row('高数'), row('线代', day: 2, classId: '2026-01')]).commit(
      store,
      store.revision,
      newTable: false,
      startDate: store.book.active.start,
    );
    final blocks = {for (final b in store.book.active.blocks) b.name: b};
    // 合成身份仍留作对账用，只是不给用户看。
    expect(blocks['高数']!.teachingClassId, isNotNull);
    expect(blocks['高数']!.displayTeachingClassId, isNull);
    expect(blocks['线代']!.displayTeachingClassId, '2026-01');
    // 再次导入同样的数据不产生新课，对账不受影响。
    expect(
      draft([row('高数'), row('线代', day: 2, classId: '2026-01')])
          .reconcileInto(LocalTerm.read(store.book.active.toJson())),
      isEmpty,
    );
  });

  test('刷新保留调课并标出消失的教学班，同名班不继承旧课安排', () async {
    await draft([row('高数', classId: 'A'), row('高数', classId: 'B')]).commit(
      store,
      store.revision,
      newTable: false,
      startDate: store.book.active.start,
    );
    final c = store.book.active.blocks.first;
    await store.change(
      (b) => b.active.adjust(c, ScheduleOverrideType.cancel, {1}),
    );
    final stable = draft([row('高数', classId: 'A'), row('高数', classId: 'B')]);
    expect(
      stable.reconcileInto(LocalTerm.read(store.book.active.toJson())),
      isEmpty,
    );
    final next = draft([row('高数', classId: 'B')]);
    final preview = LocalTerm.read(store.book.active.toJson());
    expect(
      next.reconcileInto(preview).single.status,
      ScheduleOverrideStatus.orphaned,
    );
    expect(preview.blocks.single.weeks, [1, 3]);
  });

  test('重新导入合并课程信息、迁移身份并隔离歧义规则', () {
    for (final scenario in [
      '仅本地变更',
      '仅来源变更',
      '双方变更',
      '来源移除',
      '异常空表',
      '教师变更迁移',
      '一对多',
    ]) {
      final term = LocalTerm.read(store.book.active.toJson());
      final original = {...row('高数', classId: 'A'), 'teacher': '王老师'};
      draft([original]).reconcileInto(term);
      final first = term.blocks.single;
      final key = first.courseKey!;
      if (scenario != '仅来源变更') {
        term.renameCourse(key, '我的高数');
        term.adjust(first, ScheduleOverrideType.changeTeacher, {
          1,
        }, teacher: '张老师');
        term.adjust(
          first,
          ScheduleOverrideType.changeRoom,
          {1},
          target: (
            weekday: 1,
            startSection: 1,
            endSection: 2,
            newRoom: '自定义教室',
          ),
        );
        term.adjust(
          first,
          ScheduleOverrideType.reschedule,
          {1},
          target: (weekday: 2, startSection: 3, endSection: 4, newRoom: null),
        );
      }
      final before = jsonEncode(term.toJson());
      final changed = {...original, 'teacher': '李老师'};
      final next = switch (scenario) {
        '仅本地变更' => draft([original]),
        '双方变更' => draft([
          {...changed, 'name': '数学', 'position': '新教室'},
        ]),
        '来源移除' => draft([row('其他课程', classId: 'B')]),
        '异常空表' => ImportDraft([], source: '学校', issues: ['解析有误']),
        '一对多' => draft([
          changed,
          {...changed, 'teacher': '赵老师'},
        ]),
        _ => draft([changed]),
      };
      final notices = <String>[];
      final changedRules = next.reconcileInto(term, notices: notices);
      switch (scenario) {
        case '仅本地变更':
          expect(notices, isEmpty);
          final adjusted = term.blocks.singleWhere((b) => b.weeks.contains(1));
          expect(
            (
              adjusted.name,
              adjusted.teacher,
              adjusted.location,
              adjusted.weekday,
            ),
            ('我的高数', '张老师', '自定义教室', 2),
          );
          expect(
            term.blocks.singleWhere((b) => b.weeks.contains(3)).teacher,
            '王老师',
          );
        case '仅来源变更':
          expect(term.blocks.single.teacher, '李老师');
        case '双方变更':
          expect(notices, hasLength(3));
          expect(notices.join(), contains('教务的教师已改为 李老师，你设置的是 张老师'));
          final edited = term.blocks.singleWhere((b) => b.weeks.contains(1));
          expect(
            (edited.name, edited.teacher, edited.location),
            ('我的高数', '张老师', '自定义教室'),
          );
          term.restoreCourseInfo(edited);
          final restored = term.blocks.singleWhere((b) => b.weeks.contains(1));
          expect(
            (
              restored.name,
              restored.teacher,
              restored.location,
              restored.weekday,
            ),
            ('数学', '李老师', '新教室', 2),
          );
        case '来源移除':
          expect(term.courses.single.name, '其他课程');
          expect(term.courseNames, isEmpty);
          expect(term.overrides, isEmpty);
          expect(notices.single, contains('来源已移除课程'));
        case '异常空表':
          expect(jsonEncode(term.toJson()), before);
          expect(
            () => ImportDraft.capture({'error': '会话失效'}, term, '学校'),
            throwsFormatException,
          );
          expect(jsonEncode(term.toJson()), before);
        case '教师变更迁移':
          final current = term.courses.single;
          expect(current.courseKey, isNot(key));
          expect(term.courseNames.keys, [current.courseKey]);
          expect(
            term.overrides.every(
              (r) =>
                  r.courseKey == current.courseKey &&
                  r.meetingKey == first.meetingKey &&
                  r.isActive,
            ),
            isTrue,
          );
        case '一对多':
          expect(term.blocks.map((b) => b.name), everyElement('高数'));
          expect(
            changedRules.map((o) => o.status),
            everyElement(ScheduleOverrideStatus.needsReview),
          );
          expect(term.overrides, hasLength(3));
          expect(notices.single, contains('匹配到多门新课'));
      }
    }
  });
  testWidgets('等待本人登录不消耗采集时限，登录后的请求超时可重试', (tester) async {
    const origin = 'https://jw.fjpit.com', script = 'sg-fjpit--fjpit_01.js';
    final messenger = tester.binding.defaultBinaryMessenger;
    var waiting = true;
    var reloads = 0;
    MethodChannel? capture;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') {
        capture = MethodChannel('guga/school/${call.arguments['id']}');
        messenger.setMockMethodCallHandler(capture!, (method) async {
          if (method.method == 'origin') return origin;
          if (method.method == 'reload') {
            reloads++;
            return null;
          }
          if ((method.arguments as String).startsWith('location.origin===')) {
            return jsonEncode({'waitingForLogin': waiting});
          }
          return 'true';
        });
        return 1;
      }
      if (call.method == 'resize') return call.arguments;
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
      if (capture != null) messenger.setMockMethodCallHandler(capture!, null);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: DefaultAssetBundle(
          bundle: _SchoolAssets({
            'assets/adapters/bridge.js': '__ADAPTER__',
            'assets/adapters/$script': 'return true;',
          }),
          child: CapturePage(
            const {
              'school': '福信',
              'url': origin,
              'captureOrigins': [origin],
              'script': script,
            },
            'fixture',
            store,
            store.revision,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(capture, isNotNull);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
    await tester.tap(find.text('采集本人课表'));
    await tester.pump();
    for (var i = 0; i < 205; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(find.text('等待本人登录…'), findsOneWidget);
    waiting = false;
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(find.text('正在采集…'), findsOneWidget);
    for (var i = 0; i < 200; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(find.text('学校请求超时，请检查网络后重试'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
    Future<void> send(String method, [Object? arguments]) async {
      final done = messenger.handlePlatformMessage(
        capture!.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall(method, arguments),
        ),
        (_) {},
      );
      await tester.pump();
      await done;
      // 失败页切换有淡入淡出。
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> pageLoadFailure(String kind, [String? detail]) =>
        send('pageLoadError', {'kind': kind, 'detail': detail});

    await pageLoadFailure('failed');
    expect(find.text('学校页面打不开'), findsOneWidget);
    expect(find.textContaining('学校 VPN'), findsNothing);
    await pageLoadFailure('offline');
    expect(find.textContaining('学校 VPN'), findsOneWidget);
    for (final (detail, text) in [
      ('expired', '证书已过期'),
      ('mismatch', '证书和网址不匹配'),
      ('untrusted', '证书不受系统信任'),
    ]) {
      await pageLoadFailure('certificate', detail);
      expect(find.text('学校网站的安全证书有问题'), findsOneWidget);
      expect(find.textContaining(text), findsOneWidget, reason: detail);
    }
    await pageLoadFailure('http', '502');
    expect(find.text('学校页面出错（502）'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(reloads, 1);
    expect(find.text('学校页面出错（502）'), findsNothing);

    // 开始加载后显示进度；慢了提示已等待秒数，到时限停止加载并给出超时页。
    final stops = <String>[];
    messenger.setMockMethodCallHandler(capture!, (method) async {
      stops.add(method.method);
      return null;
    });
    await send('loading');
    await send('progress', 40);
    await tester.pump(const Duration(milliseconds: 300));
    final bar = find.byKey(const ValueKey('guga-school-progress'));
    expect(tester.widget<LinearProgressIndicator>(bar).value, closeTo(.4, .01));
    expect(find.byKey(const ValueKey('guga-school-slow')), findsNothing);
    for (var i = 0; i < 9; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.textContaining('已等待 9 秒'), findsOneWidget);
    await send('page', 'https://jw.fjpit.com');
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(stops, isNot(contains('stop')), reason: '加载完成后不再计时');
    expect(find.byKey(const ValueKey('guga-school-slow')), findsNothing);
    await send('loading');
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pump(const Duration(milliseconds: 300));
    expect(stops, contains('stop'));
    expect(find.text('学校页面加载超时'), findsOneWidget);
  });
  test('未登录、全坏、部分行、合法空表分别处理', () {
    expect(
      () => ImportDraft.capture({'error': '尚未登录'}, store.book.active, '测试'),
      throwsFormatException,
    );
    expect(() => draft([row('坏', day: 8)]), throwsFormatException);
    expect(draft([row('好'), row('坏', day: 0)]).issues, hasLength(1));
    expect(draft([]).meetingCount, 0);
  });
  test('沈理本科取不到开学日期时在预览显示核对提示', () {
    final result = ImportDraft.capture(
      {
        'rows': [row('合成课程')],
        'config': {'confirmSemesterStart': true},
      },
      store.book.active,
      '沈阳理工大学本科教务',
      school: 'sylu/undergraduate',
    );
    expect(result.start, isNull);
    expect(result.issues.single, contains('请点「开学日期」确认或修改'));
  });
  test('保存失败保留旧快照与草稿；修复目标后可以再次确认', () async {
    final d = draft([row('线性代数')]), stamp = store.revision;
    final original = await store.file.readAsString();
    final blocker = Directory('${store.file.path}.tmp');
    await blocker.create();
    await expectLater(
      d.commit(
        store,
        stamp,
        newTable: false,
        startDate: store.book.active.start,
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(store.revision, stamp);
    expect(await store.file.readAsString(), original);
    await blocker.delete();
    await d.commit(
      store,
      stamp,
      newTable: false,
      startDate: store.book.active.start,
    );
    expect(store.book.active.courses.single.name, '线性代数');
  });
  test('损坏文件重开显示失败，原字节保留', () async {
    await store.file.writeAsString('invalid');
    await expectLater(store.load(), throwsFormatException);
    expect(await store.file.readAsString(), 'invalid');
  });
  test('学校导入到新表沿用预览作息，原表保留', () async {
    await store.change((book) {
      book.active.starts = ['09:10', '10:10'];
      book.active.ends = ['09:55', '10:55'];
    });
    final original = store.book.active;
    await draft([
      row('新学期课'),
    ]).commit(store, store.revision, newTable: true, startDate: original.start);
    final reopened = WorkspaceStore(store.file);
    await reopened.load();
    expect(reopened.book.active.starts, original.starts);
    expect(reopened.book.active.ends, original.ends);
    expect(reopened.book.active.workspace, isNot(original.workspace));
    expect(reopened.book.tables.first.courses, isEmpty);
  });
  test('备份恢复为独立新表；CSV、HTML 和 ICS 导入排课', () async {
    await draft([row('材料,实验')]).commit(
      store,
      store.revision,
      newTable: false,
      startDate: store.book.active.start,
    );
    final t = store.book.active;
    final backup = parseScheduleFile('b.json', backupSchedule(t), t);
    await backup.commit(
      store,
      store.revision,
      newTable: true,
      startDate: t.start,
    );
    expect(store.book.tables.length, 2);
    expect(store.book.active.school, isNull);
    expect(store.book.active.courses.single.semesterId, store.book.activeId);
    final sharedRows = scheduleRowsJson(t);
    final campusRows = (jsonDecode(sharedRows) as List).cast<Json>().map(
      CourseBlock.fromJson,
    );
    expect(campusRows.single.weeks, [1, 3]);
    expect(campusRows.single.location, 'A101');
    for (final f in [
      ('沈理校园课表.json', sharedRows),
      ('课.csv', csvSchedule(t)),
      ('课.ics', icsSchedule(t)),
      (
        '课.html',
        '<table><tr>${['课程名称', '星期', '起始节', '结束节', '周次'].map((v) => '<th>$v</th>').join()}</tr><tr><td>材料,实验</td><td>1</td><td>1</td><td>2</td><td>1,3</td></tr></table>',
      ),
    ]) {
      final d = parseScheduleFile(f.$1, f.$2, t);
      expect(d.courses.first.name, '材料,实验', reason: f.$1);
      expect(
        d.courses.expand((c) => c.meetings).expand((m) => m.weeks).toSet(),
        {1, 3},
      );
    }
    expect(jsonDecode(backupSchedule(t))['table'].containsKey('school'), false);
  });
  test('CSV 按 WakeUp 模板导出：列名顺序、顿号周次、空老师填「无」并能导回', () {
    expect(wakeUpWeeks([1, 2, 3, 4, 5, 7, 9, 11]), '1-5、7-11单');
    expect(wakeUpWeeks([2, 4, 6, 8]), '2-8双');
    expect(wakeUpWeeks([1, 3]), '1、3');
    expect(
      wakeUpWeeks([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]),
      '1-16',
    );
    final t = store.book.active;
    final csv = csvSchedule(t);
    expect(csv.split('\r\n').first, '课程名称,星期,开始节数,结束节数,老师,地点,周数');
    final wake = parseScheduleFile(
      'wakeup.csv',
      '课程名称,星期,开始节数,结束节数,老师,地点,周数\n'
          '高等数学,1,1,2,张三,逸夫楼101,1-5、7-11单\n'
          '大学计算机,5,1,2,李四,无,1-16\n',
      t,
    );
    expect(wake.courses.first.name, '高等数学');
    expect(wake.courses.first.meetings.expand((m) => m.weeks).toSet(), {
      1,
      2,
      3,
      4,
      5,
      7,
      9,
      11,
    });
    expect(wake.courses.last.meetings.first.room, anyOf(isNull, isEmpty));
  });
  test('课程按出现顺序分到不重复的颜色，增删课程不改已有颜色', () async {
    LocalTerm term() => store.book.active;
    CustomCourseDraft course(String name, int day, int start) => (
      name: name,
      weekday: day,
      startSection: start,
      endSection: start,
      weeks: [1],
      teacher: null,
      location: null,
      note: null,
    );
    await store.change((b) {
      b.active.saveManual(course('周二课', 2, 1));
      b.active.saveManual(course('周一下午', 1, 5));
      b.active.saveManual(course('周一上午', 1, 1));
    });
    expect(term().colors, {'周一上午': 0, '周一下午': 1, '周二课': 2});
    await store.change((b) {
      final key = b.active.courses.firstWhere((c) => c.name == '周一下午');
      b.active.courses.remove(key);
      b.active.saveManual(course('周日课', 7, 1));
    });
    // 删掉的课让出槽位 1，新课取第一个空位；其他课颜色不动。
    expect(term().colors['周一上午'], 0);
    expect(term().colors['周二课'], 2);
    expect(term().colors['周日课'], 1);
    final reopened = WorkspaceStore(store.file);
    await reopened.load();
    expect(reopened.book.active.colors, term().colors);
  });
  testWidgets('底栏交互：切到 AI 保留标签，铅笔或再次点标签展开，加号直接展开', (t) async {
    t.view.physicalSize = const Size(440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(GugaApp(store: store));
    await t.pumpAndSettle();
    final field = find.byKey(const ValueKey('guga-ai-input'));
    Future<void> tap(String key) async {
      await t.tap(find.byKey(ValueKey('guga-dock-$key')));
      await t.pumpAndSettle();
    }

    await tap('ai');
    expect(find.byType(AssistantPage), findsOneWidget);
    expect(field, findsNothing);
    expect(find.bySemanticsLabel('输入消息'), findsOneWidget);
    await tap('action');
    expect(field, findsOneWidget);
    await tap('field-exit');
    expect(field, findsNothing);
    await tap('ai');
    expect(field, findsOneWidget);
    await tap('field-exit');
    await tap('today');
    await tap('action');
    await t.tap(find.text('咕嘎 AI'));
    await t.pumpAndSettle();
    expect(field, findsOneWidget);
    expect(t.widget<GugaDock>(find.byType(GugaDock)).tab, 2);
  });

  testWidgets('底栏交互：导入模式加号推入对话并聚焦，返回保留原标签和同一会话', (t) async {
    store.book.dockEntry = 'import';
    t.view.physicalSize = const Size(440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(GugaApp(store: store));
    await t.pumpAndSettle();
    final dock = find.byType(GugaDock, skipOffstage: false);
    final page = find.byType(AssistantPage);
    await t.tap(find.byKey(const ValueKey('guga-dock-action')));
    await t.pumpAndSettle();
    await t.tap(find.text('咕嘎 AI'));
    await t.pumpAndSettle();
    expect(t.widget<GugaDock>(dock).tab, 0);
    expect(find.byType(BackButton), findsOneWidget);
    expect(
      t.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
      isTrue,
    );
    final state = t.state(page);
    await t.enterText(find.byType(TextField), '保留草稿');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(TodayPage), findsOneWidget);
    expect(t.widget<GugaDock>(dock).tab, 0);
    expect(find.byKey(const ValueKey('guga-dock-import')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('guga-dock-schedule')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('guga-dock-action')));
    await t.pumpAndSettle();
    await t.tap(find.text('咕嘎 AI'));
    await t.pumpAndSettle();
    expect(t.state(page), same(state));
    expect(t.widget<GugaDock>(dock).tab, 1);
    expect(
      t.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
      isTrue,
    );
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    expect(t.widget<GugaDock>(dock).tab, 1);
    await t.runAsync(() => store.change((b) => b.dockEntry = 'ai'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('guga-dock-ai')));
    await t.pumpAndSettle();
    expect(t.state(page), same(state));
    await t.tap(find.byKey(const ValueKey('guga-dock-action')));
    await t.pumpAndSettle();
    expect(find.text('保留草稿'), findsOneWidget);
  });

  testWidgets('底栏入口可切换并持久化，AI 页面仍可访问', (tester) async {
    tester.view.physicalSize = const Size(440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('guga-dock-ai')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('guga-dock-settings')));
    await tester.pumpAndSettle();
    await Scrollable.ensureVisible(
      tester.element(find.byKey(const ValueKey('guga-dock-entry-setting'))),
      alignment: .4,
    );
    await tester.pumpAndSettle();
    expect(find.text('底部 AI 入口'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('guga-dock-entry-switch')));
      await tester.pumpAndSettle();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    for (var i = 0; i < 40 && store.book.dockEntry != 'import'; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
    }
    await tester.pumpAndSettle();
    expect(store.book.dockEntry, 'import');
    expect(find.byKey(const ValueKey('guga-dock-import')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('guga-dock-import')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    // 导入顶替 AI 成为第三个标签，不再推出二级页面。
    expect(find.byType(ImportPage), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('guga-tab-pages')),
        matching: find.byType(SchoolDirectory),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('guga-dock-search')), findsNothing);
    // 学校目录在后台读，加载圈一直转，不能 pumpAndSettle。
    await tester.tap(find.byKey(const ValueKey('guga-dock-action')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('guga-dock-search')), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('guga-dock-search')),
      '南京',
    );
    await tester.pump();
    // 系统返回先退出搜索，标签留在导入。
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('guga-dock-search')), findsNothing);
    expect(find.byType(SchoolDirectory), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('guga-dock-settings')));
    await tester.pumpAndSettle();
    await Scrollable.ensureVisible(
      tester.element(find.byKey(const ValueKey('guga-settings-open-ai'))),
      alignment: .4,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-settings-open-ai')));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantPage), findsOneWidget);
    expect(find.byKey(const ValueKey('guga-ai-input')), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.byKey(const ValueKey('guga-ai-input')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
      isTrue,
    );
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsTab), findsOneWidget);
    await tester.runAsync(() => store.change((b) => b.dockEntry = 'ai'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('guga-dock-ai')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('guga-dock-ai')));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantPage), findsOneWidget);
    await tester.runAsync(() => store.change((b) => b.dockEntry = 'import'));
    await tester.pumpAndSettle();
    expect(find.byType(TodayPage), findsOneWidget);
    expect(find.byKey(const ValueKey('guga-dock-import')), findsOneWidget);
    final reopened = WorkspaceStore(store.file);
    await tester.runAsync(reopened.load);
    expect(reopened.book.dockEntry, 'import');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(GugaApp(store: reopened));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('guga-dock-import')), findsOneWidget);
  });

  testWidgets('免注册进入周表与设置，取消空表预览保留来源', (tester) async {
    tester.view.physicalSize = const Size(440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-dock-schedule')));
    await tester.pumpAndSettle();
    expect(find.text('暂无课表'), findsOneWidget);
    expect(find.text('从学校导入'), findsOneWidget);
    expect(find.text('从文件导入'), findsOneWidget);
    expect(find.text('手动添加课程'), findsOneWidget);
    expect(find.byType(PopupMenuButton<CourseMenuAction>), findsNothing);
    await tester.tap(find.byKey(const ValueKey('guga-dock-settings')));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsTab), findsOneWidget);
    expect(find.byType(BackButton), findsNothing);
    expect(find.text('扫码同步'), findsNothing);
    expect(find.byKey(const ValueKey('guga-accent-purple')), findsOneWidget);
    await tester.runAsync(() => store.change((b) => b.accent = 'purple'));
    await tester.pumpAndSettle();
    expect(store.book.accent, 'purple');
    expect(
      Theme.of(tester.element(find.byType(SettingsTab))).colorScheme.primary,
      GugaAccent.purple.colors.light,
    );
    final saved = await tester.runAsync(store.file.readAsString);
    expect(Workbook.read(jsonDecode(saved!)).accent, 'purple');
    await tester.tap(find.byKey(const ValueKey('guga-dock-schedule')));
    await tester.pumpAndSettle();
    final ctx = tester.element(find.byKey(const ValueKey('guga-term-chip')));
    Navigator.push(
      ctx,
      MaterialPageRoute(
        builder: (_) => ImportPreview(draft([]), store, store.revision),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.tap(find.byKey(const ValueKey('guga-import-ack')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(store.book.active.courses, isEmpty);
  });
  test('组合作息与自定义钟点在确认后生效，跨边界日期精确导出', () async {
    final start = DateTime(2026, 8, 31);
    final base = [
      {'number': 1, 'startTime': '08:00', 'endTime': '08:45'},
      {'number': 2, 'startTime': '09:00', 'endTime': '09:45'},
    ];
    final template = {
      'name': '夏季',
      'startDate': '2026-08-31',
      'endDate': '2026-09-06',
      'timeSlots': [
        base.first,
        {'number': 2, 'startTime': '09:15', 'endTime': '10:00'},
      ],
    };
    final previous = await store.file.readAsString();
    final d = ImportDraft.capture(
      {
        'rows': [
          {...row('季节作息'), 'startSection': 2},
          {
            ...row('按钟点'),
            'isCustomTime': true,
            'customStartTime': '08:07',
            'customEndTime': '08:39',
          },
        ],
        'slots': base,
        'combo': {
          'name': '校历',
          'publicSchedules': [template],
        },
        'config': {'semesterStartDate': '2026-08-31'},
      },
      store.book.active,
      '合成教务',
      school: 'test',
    );
    expect(await store.file.readAsString(), previous);
    await d.commit(store, store.revision, newTable: false, startDate: start);
    final reopened = WorkspaceStore(store.file);
    await reopened.load();
    final term = reopened.book.active;
    expect(term.periodsOn(DateTime(2026, 9, 6)).starts, ['08:00', '09:15']);
    expect(term.periodsOn(DateTime(2026, 9, 7)).starts.last, '09:00');
    final calendar = icsSchedule(term);
    for (final stamp in [
      '20260831T091500',
      '20260914T090000',
      '20260831T080700',
      '20260914T083900',
    ]) {
      expect(calendar, contains(stamp));
    }
  });

  test('系统日历按实际课次比较新增、改动、停课与同日重复', () {
    final term = store.book.active..start = DateTime(2026, 9, 7);
    draft([row('合成日历课程', classId: 'A')]).reconcileInto(term);
    final course = term.blocks.single;
    final id = '${course.courseKey}|${course.meetingKey}|';
    final before = calendarEvents(term);
    final first = before['${id}2026-09-07']!;
    expect(first.start, DateTime.utc(2026, 9, 7).millisecondsSinceEpoch);
    expect(first.hasAlarm, isFalse);

    term.renameCourse(course.courseKey!, '修改后课程');
    term.adjust(course, ScheduleOverrideType.cancel, {3});
    final after = calendarEvents(term);
    for (final (old, current, upserts, deletes) in [
      (<String, CalendarEvent>{}, before, before.keys.toList(), <String>[]),
      (before, before, <String>[], <String>[]),
      (before, after, ['${id}2026-09-07'], ['${id}2026-09-21']),
    ]) {
      final delta = calendarDelta(old, current);
      expect(delta.upsert.keys, upserts);
      expect(delta.delete, deletes);
    }
    term.adjust(
      course,
      ScheduleOverrideType.reschedule,
      {1},
      target: (weekday: 2, startSection: 3, endSection: 4, newRoom: null),
    );
    final moved = calendarDelta(after, calendarEvents(term));
    expect(moved.delete, ['${id}2026-09-07']);
    expect(moved.upsert.keys, ['${id}2026-09-08']);

    term.overrides.clear();
    term.adjust(
      course,
      ScheduleOverrideType.reschedule,
      {1},
      offset: 2,
      target: (weekday: 1, startSection: 3, endSection: 4, newRoom: null),
    );
    final sameDay = calendarEvents(term);
    final dayId = '${id}2026-09-21';
    expect(sameDay.keys, [dayId, '$dayId|08:00']);
    expect(sameDay.values.map((event) => event.start), [
      DateTime.utc(2026, 9, 21, 2).millisecondsSinceEpoch,
      DateTime.utc(2026, 9, 21).millisecondsSinceEpoch,
    ]);
    final repeated = calendarDelta(sameDay, calendarEvents(term));
    expect(repeated.upsert, isEmpty);
    expect(repeated.delete, isEmpty);
  });

  test('系统日历保留同一天同一开始时间的多条调课', () {
    final term = store.book.active..start = DateTime(2026, 9, 7);
    draft([
      {
        ...row('合成日历课程', classId: 'A'),
        'weeks': [1, 3, 5],
      },
    ]).reconcileInto(term);
    final course = term.blocks.single;
    final dayId = '${course.courseKey}|${course.meetingKey}|2026-09-07';
    final original = calendarEvents(term)[dayId];

    for (final (week, room) in [(3, 'B203'), (5, 'C305')]) {
      term.adjust(
        course,
        ScheduleOverrideType.reschedule,
        {week},
        offset: 1 - week,
        target: (weekday: 1, startSection: 3, endSection: 4, newRoom: room),
      );
    }
    final events = calendarEvents(term);
    expect(events.keys, [dayId, '$dayId|10:00', '$dayId|10:00|2']);
    expect(events[dayId], original);
    expect(events.values.map((event) => event.location), [
      'A101',
      'B203',
      'C305',
    ]);
  });

  test('WakeUp 文件按内容识别并预览有效排课与跳过原因', () {
    Json arrangement(int id, int type) => {
      'id': id,
      'day': 1,
      'startNode': 1,
      'step': 3,
      'startWeek': 1,
      'endWeek': 4,
      'type': type,
      'room': 'A101',
      'teacher': '合成教师',
    };
    final text =
        '\uFEFF\r\n${[
          {'courseLen': 45, 'name': '合成作息'},
          [
            for (var i = 0; i < 4; i++) {'node': i + 1, 'startTime': scheduleSectionStarts[i], 'endTime': scheduleSectionEnds[i]},
          ],
          {'tableName': '合成 WakeUp 课表', 'startDate': '2026-9-1', 'maxWeek': 18, 'nodes': 3},
          [
            for (var i = 0; i < 3; i++) {'id': i, 'courseName': '合成课程 $i'},
          ],
          [
            for (var i = 0; i < 3; i++) arrangement(i, i),
            {...arrangement(1, 0), 'day': 8},
            {...arrangement(2, 0), 'startNode': 3},
            arrangement(8, 0),
          ],
        ].map(jsonEncode).join('\r\n\r\n')}';
    final result = parseScheduleFile('合成文件.未知', text, store.book.active);
    expect(result.source, '合成 WakeUp 课表');
    expect(result.start, DateTime(2026, 9, 1));
    expect(result.weeks, 18);
    expect(result.starts, scheduleSectionStarts.take(3));
    for (final (index, weeks) in [
      [1, 2, 3, 4],
      [1, 3],
      [2, 4],
    ].indexed) {
      final meeting = result.courses[index].meetings.single;
      expect(meeting.weeks, weeks.toSet());
      expect(meeting.endSection, 3);
      expect(meeting.room, 'A101');
      expect(meeting.teacher, '合成教师');
    }
    expect(result.issues, ['合成课程 1：星期超出范围', '合成课程 2：节次超出范围', '课程 8：找不到对应课程']);
    expect(
      () =>
          parseScheduleFile('合成文件.txt', '{"courseLen":45}', store.book.active),
      throwsFormatException,
    );
  });

  testWidgets('搜索结果显示对应学校的验证状态', (tester) async {
    final ids = [
      'sg/WENHUA_01',
      'sg/BBGU_01',
      'sylu/undergraduate',
      'dgut/undergraduate',
    ];
    final rows =
        (jsonDecode(File('assets/schools.json').readAsStringSync()) as List)
            .cast<Json>()
            .where((r) => ids.contains(r['id']))
            .toList();
    rows.add({
      'id': 'sample',
      'school': '合成院校',
      'title': '合成院校',
      'url': 'https://jw.example.edu.cn/',
      'family': '拾光',
      'status': 'unsupported',
      'reason': '缺少学校页面组件',
    });
    var filePicks = 0;
    final query = TextEditingController();
    addTearDown(query.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: DefaultAssetBundle(
          bundle: _SchoolAssets({'assets/schools.json': jsonEncode(rows)}),
          child: SchoolDirectory(
            store,
            query: query,
            onImportFile: () => filePicks++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final otherWays = find.widgetWithText(IosGroup, '其他方式');
    final urlTiles = find.widgetWithText(IosRow, '用教务网址导入');
    expect(
      find.descendant(of: otherWays, matching: find.text('从文件导入')),
      findsOneWidget,
    );
    expect(find.descendant(of: otherWays, matching: urlTiles), findsOneWidget);
    expect(
      find.descendant(of: find.byType(CustomScrollView), matching: urlTiles),
      findsNWidgets(2),
    );
    final schoolRow = find.byWidgetPredicate(
      (row) => row is IosRow && row.title != '用教务网址导入',
    );
    for (final sample in [
      ('sg/WENHUA_01', '已验证'),
      ('sg/BBGU_01', null),
      ('沈阳理工', '已验证'),
      ('沈理', '已验证'),
      ('SYLU', '已验证'),
      ('东莞理工学院', '已验证'),
      ('莞工', '已验证'),
      ('DGUT', '已验证'),
      ('sample', '暂不支持'),
    ]) {
      query.text = sample.$1;
      await tester.pumpAndSettle();
      expect(schoolRow, findsOneWidget);
      if (sample.$2 case final label?) {
        expect(find.textContaining(label), findsOneWidget);
      } else {
        expect(find.text('已验证'), findsNothing);
      }
      expect(tester.widget<IosRow>(schoolRow).enabled, sample.$1 != 'sample');
    }
    query.text = '未收录的测试学校';
    await tester.pumpAndSettle();
    expect(find.textContaining('未收录此学校'), findsOneWidget);
    expect(find.text('可以先用教务网址导入，或到「课表」点＋手动添加'), findsOneWidget);
    expect(find.text('用教务网址导入'), findsOneWidget);
    expect(find.text('从文件导入'), findsOneWidget);
    await tester.tap(find.text('从文件导入'));
    expect(filePicks, 1);
  });

  testWidgets('自定义学校拒绝非 HTTPS 网址，允许编辑与删除会话', (tester) async {
    tester.view.physicalSize = const Size(440, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final query = TextEditingController();
    addTearDown(query.dispose);
    FlutterSecureStorage.setMockInitialValues({});
    final messenger = tester.binding.defaultBinaryMessenger;
    final cleared = <Object?>[];
    MethodChannel? capture;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') {
        capture = MethodChannel('guga/school/${call.arguments['id']}');
        messenger.setMockMethodCallHandler(capture!, (method) async {
          return method.method == 'allowOrigin' ? true : null;
        });
        return 1;
      }
      if (call.method == 'resize') return call.arguments;
      return null;
    });
    messenger.setMockMethodCallHandler(platform, (call) async {
      if (call.method == 'forgetProfile') cleared.add(call.arguments);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
      messenger.setMockMethodCallHandler(platform, null);
      if (capture != null) messenger.setMockMethodCallHandler(capture!, null);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DefaultAssetBundle(
            bundle: _SchoolAssets({'assets/schools.json': '[]'}),
            child: SchoolDirectory(store, query: query),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('用教务网址导入'));
    await tester.pumpAndSettle();
    final fields = find.byType(CupertinoTextField);
    expect(find.text('https://jwxt.example.edu.cn'), findsOneWidget);
    final urlField = tester.widget<CupertinoTextField>(fields.last);
    expect(urlField.keyboardType, TextInputType.url);
    expect(urlField.autocorrect, isFalse);
    await tester.enterText(fields.first, '合成学校');
    for (final (url, hint) in [
      ('http://jw.example.org/', '这个教务只支持 http'),
      ('javascript:void(0)', '请填写以 https:// 开头'),
      ('file:///tmp/test', '请填写以 https:// 开头'),
      ('https://user@jw.example.org/', '请填写以 https:// 开头'),
    ]) {
      await tester.enterText(fields.last, url);
      await tester.tap(find.text('继续'));
      await tester.pumpAndSettle();
      expect(find.textContaining(hint), findsOneWidget);
      expect(store.book.customSchools, isEmpty);
    }
    await tester.enterText(fields.last, 'https://jw.example.org/campus/jsxsd/');
    expect(find.text('学校名称'), findsOneWidget);
    expect(find.text('教务网址'), findsOneWidget);
    await tester.tap(find.text('教务类型'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('强智'));
    await tester.pumpAndSettle();

    Future<void> tapAndSave(String label, {bool saves = true}) async {
      final stamp = store.revision;
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      for (var i = 0; saves && store.revision == stamp && i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(store.revision, stamp + (saves ? 1 : 0));
    }

    await tapAndSave('继续');
    final first = store.book.customSchools.single;
    expect(first['origins'], ['https://jw.example.org']);
    expect(first['captureOrigins'], ['https://jw.example.org']);
    expect(first['script'], 'hynu_01.js');

    Future<void> answerRedirect(String label) async {
      final result = messenger.handlePlatformMessage(
        capture!.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('askOrigin', {
            'origin': 'https://auth.example.org',
            'url': 'https://auth.example.org/login',
          }),
        ),
        (_) {},
      );
      await tester.pumpAndSettle();
      await tapAndSave(label, saves: label == '允许');
      await result;
    }

    await answerRedirect('拒绝');
    expect(store.book.customSchools.single['origins'], first['origins']);
    await answerRedirect('允许');
    expect(store.book.customSchools.single['origins'], [
      'https://jw.example.org',
      'https://auth.example.org',
    ]);
    expect(
      store.book.customSchools.single['captureOrigins'],
      first['captureOrigins'],
    );
    await tester.tap(find.byTooltip('返回').last);
    await tester.pumpAndSettle();
    query.text = '合成学校';
    await tester.pumpAndSettle();
    expect(find.textContaining('自定义'), findsOneWidget);
    query.text = '';
    await tester.pumpAndSettle();

    Future<void> actions(String name) async {
      await tester.drag(find.text(name), const Offset(-360, 0));
      await tester.pumpAndSettle();
    }

    await actions('合成学校');
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    await tester.enterText(fields.first, '编辑后的学校');
    await tapAndSave('保存');
    expect(store.book.customSchools.single['id'], first['id']);
    expect(store.book.customSchools.single['school'], '编辑后的学校');
    await actions('编辑后的学校');
    await tapAndSave('删除');
    expect(store.book.customSchools, isEmpty);
    expect(find.text('编辑后的学校'), findsNothing);
    expect(cleared, hasLength(1));
  });

  testWidgets('AI 识别：回复有误时提示，识别结果追加为手动课程且保留教务课', (tester) async {
    await tester.runAsync(
      () => draft([row('代数')]).commit(
        store,
        store.revision,
        newTable: false,
        startDate: DateTime(2026, 8, 31),
      ),
    );
    final t = store.book.active;
    expect(
      aiImportPrompt(t, ' 第 5 节从 14:00 开始 '),
      allOf(
        contains('第 1 节 ${t.starts.first}-${t.ends.first}'),
        contains('开学第一周从 2026-08-31 开始'),
        endsWith('\n\n补充说明：第 5 节从 14:00 开始'),
      ),
    );
    expect(aiImportPrompt(t, '  '), isNot(contains('补充说明')));
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: nav, home: const SizedBox()),
    );
    nav.currentState!.push(
      MaterialPageRoute<bool>(builder: (_) => AiImportPage(store)),
    );
    await tester.pumpAndSettle();
    // 国内版不编进内置 AI，页面只有复制提示词和粘贴回复。
    expect(
      find.text('AI 识别'),
      aiBuiltinEnabled ? findsOneWidget : findsNothing,
    );
    expect(find.text(aiBuiltinEnabled ? '或者复制提示词' : '第一步'), findsOneWidget);
    final reply = find.byKey(const ValueKey('guga-ai-reply'));
    final go = find.byKey(const ValueKey('guga-ai-action'));
    expect(tester.widget<FilledButton>(go).onPressed, isNull);
    for (final bad in [
      ('抱歉，图片太模糊了', '没有课程 JSON'),
      ('```json\n{"courses":[{"name":"线代"\n```', 'JSON 不完整'),
      ('{"courses":[]}', '没有识别到课程'),
      (
        '{"courses":[{"name":"实验","weekday":1,"start_section":1,'
            '"end_section":2,"weeks":[99]}]}',
        '「实验」的时间超出本学期',
      ),
    ]) {
      if (aiBuiltinEnabled) {
        await tester.scrollUntilVisible(
          reply,
          200,
          scrollable: find.byType(Scrollable).first,
        );
      }
      await tester.enterText(reply, bad.$1);
      await tester.pump();
      await tester.tap(go);
      await tester.pump();
      expect(find.textContaining(bad.$2), findsOneWidget, reason: bad.$1);
    }
    await tester.enterText(
      reply,
      '好的，以下是整理结果：\n```json\n{"courses":[{"name":"线性代数","weekday":2,'
      '"start_section":3,"end_section":4,"weeks":[1,2,3],"teacher":"",'
      '"location":"一教101"},{"name":"补课","date":"2026-09-09",'
      '"start_section":5,"end_section":6}]}\n```\n如有遗漏请告诉我。',
    );
    await tester.pump();
    await tester.tap(go);
    await tester.pumpAndSettle();
    expect(find.text('识别结果 · 2 门'), findsOneWidget);
    expect(find.textContaining('周三 第 5–6 节 · 第 2 周'), findsOneWidget);
    // 写盘是真实文件 IO，点击和等待都放进真实异步区。
    await tester.runAsync(() async {
      await tester.tap(find.text('添加 2 门课程'));
      await Future.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    expect(find.byType(AiImportPage), findsNothing);
    final courses = {for (final c in store.book.active.courses) c.name: c};
    expect(courses.keys.toSet(), {'代数', '线性代数', '补课'});
    expect(courses['代数']!.source, CourseSource.edu);
    expect(courses['线性代数']!.source, CourseSource.manual);
    expect(courses['线性代数']!.meetings.single.room, '一教101');
    expect(courses['补课']!.meetings.single.weekday, 3);
    expect(courses['补课']!.meetings.single.weeks, {2});

    // 调课、停课通知：对上已有的课生成调整规则，对不上时说清是哪门课、哪天。
    expect(
      aiImportPrompt(store.book.active),
      contains('代数：周一 第 1–2 节，第 1、3 周'),
    );
    nav.currentState!.push(
      MaterialPageRoute<bool>(builder: (_) => AiImportPage(store)),
    );
    await tester.pumpAndSettle();
    for (final bad in [
      (
        '{"courses":[{"op":"cancel","name":"物理","weekday":1,"weeks":[3]}]}',
        '课表里第 3 周周一没有「物理」',
      ),
      (
        '{"courses":[{"op":"move","name":"代数","weekday":1,"weeks":[1]}]}',
        '「代数」没有写调到哪里',
      ),
      (
        '{"courses":[{"op":"swap","name":"代数","weekday":1,"weeks":[1]}]}',
        'op「swap」无法识别',
      ),
    ]) {
      if (aiBuiltinEnabled) {
        await tester.scrollUntilVisible(
          reply,
          200,
          scrollable: find.byType(Scrollable).first,
        );
      }
      await tester.enterText(reply, bad.$1);
      await tester.pump();
      await tester.tap(go);
      await tester.pump();
      expect(find.textContaining(bad.$2), findsOneWidget, reason: bad.$1);
    }
    await tester.enterText(
      reply,
      '{"courses":[{"op":"cancel","name":"代数","date":"2026-09-14"},'
      '{"op":"move","name":"代数","weekday":1,"weeks":[1],"start_section":1,'
      '"to_weekday":5,"to_start_section":3,"location":"B202"}]}',
    );
    await tester.pump();
    await tester.tap(go);
    await tester.pumpAndSettle();
    expect(find.text('识别结果 · 2 项'), findsOneWidget);
    expect(find.text('停课'), findsOneWidget);
    expect(find.text('第 1 周周一 第 1–2 节 → 周五 第 3–4 节 · B202'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.text('修改 2 项'));
      await Future.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    final algebra = [
      for (final b in store.book.active.blocks)
        if (b.name == '代数')
          (b.weekday, b.startSection, b.weeks.join(','), b.location),
    ];
    expect(algebra, [(5, 3, '1', 'B202')]);
  });

  test('内置 AI：补全地址，发图带密钥，读出回复与错误', () async {
    for (final (input, want) in [
      (
        'https://api.example.com/v1',
        'https://api.example.com/v1/chat/completions',
      ),
      (
        'https://api.example.com/v1/',
        'https://api.example.com/v1/chat/completions',
      ),
      (
        ' https://x.example.com/openai/chat/completions ',
        'https://x.example.com/openai/chat/completions',
      ),
    ]) {
      expect(chatCompletionsUri(input).toString(), want);
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final seen = <Map<String, dynamic>>[];
    final replies = [
      (
        200,
        {
          'choices': [
            {
              'message': {'content': '```json\n{"courses":[]}\n```'},
            },
          ],
        },
      ),
      (
        200,
        {
          'choices': [
            {
              'message': {
                'content': [
                  {'type': 'text', 'text': '甲'},
                  {'type': 'text', 'text': '乙'},
                ],
              },
            },
          ],
        },
      ),
      (
        200,
        {
          'choices': [
            {
              'message': {'content': '丙'},
            },
          ],
        },
      ),
      (
        401,
        {
          'error': {'message': 'Incorrect API key'},
        },
      ),
      (200, {'choices': []}),
    ];
    server.listen((req) async {
      seen.add({
        'path': req.uri.path,
        'auth': req.headers.value('authorization'),
        'body': jsonDecode(await utf8.decodeStream(req)),
      });
      final (status, body) = replies[seen.length - 1];
      req.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(body));
      await req.response.close();
    });
    // 测试绑定默认把 HttpClient 换成一律回 400 的假实现，这里要连本机真服务。
    final client = HttpOverrides.runWithHttpOverrides(
      HttpClient.new,
      _RealHttp(),
    );
    final AiEndpoint e = (
      url: 'http://127.0.0.1:${server.port}/v1',
      model: 'vision-model',
      key: 'sk-test',
      effort: null,
    );
    try {
      expect(
        await askAiEndpoint(
          client,
          e,
          '提示词',
          image: [1, 2, 3],
          mime: 'image/png',
        ),
        contains('"courses"'),
      );
      expect(seen.single['path'], '/v1/chat/completions');
      expect(seen.single['auth'], 'Bearer sk-test');
      expect(seen.single['body'], {
        'model': 'vision-model',
        'messages': [
          {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': '提示词'},
              {
                'type': 'image_url',
                'image_url': {'url': 'data:image/png;base64,AQID'},
              },
            ],
          },
        ],
      });
      // 没有图时只发文字，纯文本模型也能用。
      expect(await askAiEndpoint(client, e, '通知原文'), '甲乙');
      expect(seen.last['body']['messages'][0]['content'], '通知原文');
      // 开了低思考才带 reasoning_effort，没开时不发，不支持它的模型也能用。
      expect(seen.last['body'].containsKey('reasoning_effort'), isFalse);
      await askAiEndpoint(client, (
        url: e.url,
        model: e.model,
        key: e.key,
        effort: 'low',
      ), '通知原文');
      expect(seen.last['body']['reasoning_effort'], 'low');
      for (final want in ['AI 服务拒绝了请求（401）：Incorrect API key', 'AI 服务没有返回文字']) {
        await expectLater(
          askAiEndpoint(client, e, 'x'),
          throwsA(
            isA<AiEndpointException>().having(
              (x) => x.message,
              'message',
              contains(want),
            ),
          ),
        );
      }
    } finally {
      client.close(force: true);
      await server.close(force: true);
    }
  });
  test('提前结课后分段调课；编辑调课不复活已停的周；结课后的空档不算冲突；添加时报重叠', () {
    final t = LocalTerm.create('t')..weeks = 16;
    CustomCourseDraft course(String n, int day, int s, Iterable<int> w) => (
      name: n,
      weekday: day,
      startSection: s,
      endSection: s + 1,
      weeks: w.toList(),
      teacher: null,
      location: null,
      note: null,
    );
    final all = List.generate(16, (i) => i + 1);
    t.saveManual(course('A', 1, 1, all));
    t.saveManual(course('B', 3, 3, all));
    CourseBlock block(String n, int day) =>
        t.blocks.firstWhere((b) => b.name == n && b.weekday == day);
    Set<int> weeksOf(String n, int day) => block(n, day).weeks.toSet();
    final late = {13, 14, 15, 16};
    t.adjust(block('A', 1), ScheduleOverrideType.cancel, late);
    expect(weeksOf('A', 1), all.toSet().difference(late));
    t.adjust(
      block('A', 1),
      ScheduleOverrideType.reschedule,
      {5, 6, 7, 8},
      target: (weekday: 2, startSection: 5, endSection: 6, newRoom: null),
    );
    expect(weeksOf('A', 1), {1, 2, 3, 4, 9, 10, 11, 12});
    expect(weeksOf('A', 2), {5, 6, 7, 8});
    // 编辑调课时可选的周来自 adjustable，不含已停的周。
    final meetingKey = block('A', 2).meetingKey!;
    expect(t.adjustable(meetingKey).weeks.intersection(late), isEmpty);
    // A 结课后，周一 1–2 节第 13–16 周空出来，只有第 12 周还和 A 重叠。
    final into = course('C', 1, 1, [12, 13, 14, 15, 16]);
    expect(t.overlaps(into).single.conflictingWeeks, {12});
    expect(
      overlapText(t.overlaps(course('D', 3, 3, [1, 2, 3, 5]))),
      '与「B」第 1–3、5 周时间重叠',
    );
    // 修改课程时排除自己。
    expect(t.overlaps(course('B', 3, 3, all), self: block('B', 3)), isEmpty);
  });

  testWidgets('恢复教务原值从已修改课程的菜单进入确认', (tester) async {
    tester.view.physicalSize = const Size(440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final today = schoolToday();
    final term = store.book.active
      ..start = today.subtract(Duration(days: today.weekday - 1));
    draft([
      {
        ...row('原课程', day: today.weekday, classId: 'A'),
        'weeks': [1],
      },
    ]).reconcileInto(term);
    final course = term.blocks.single;
    term.renameCourse(course.courseKey!, '修改后的课程');
    term.adjust(
      course,
      ScheduleOverrideType.reschedule,
      {1},
      target: (
        weekday: today.weekday,
        startSection: 3,
        endSection: 4,
        newRoom: null,
      ),
    );

    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-dock-schedule')));
    await tester.pumpAndSettle();
    // 底栏上方的「下一节」也写着课名，只点课表格子里的。
    await tester.tap(
      find
          .descendant(
            of: find.byKey(const ValueKey('guga-tab-pages')),
            matching: find.text('修改后的课程'),
          )
          .hitTestable(),
    );
    await tester.pumpAndSettle();
    expect(find.text('恢复原安排'), findsOneWidget);
    expect(find.text('恢复教务原值'), findsNothing);

    await tester.tap(find.text('修改课程信息 · 已修改'));
    await tester.pumpAndSettle();
    for (final action in ['课程名', '教师', '教室', '恢复教务原值']) {
      expect(find.text(action), findsOneWidget);
    }
    await tester.tap(find.text('恢复教务原值'));
    await tester.pumpAndSettle();
    expect(find.text('恢复课程名和这条排课的教师、教室。'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(store.book.active.blocks.first.name, '修改后的课程');
    expect(
      store.book.active.overrides.single.type,
      ScheduleOverrideType.reschedule,
    );
  });

  testWidgets('窄屏导入课表后周数、学期标签和导入按钮不重叠', (tester) async {
    await tester.runAsync(
      () => store.change((b) {
        b.active.start = schoolToday().subtract(const Duration(days: 70));
        b.active.saveManual((
          name: '高等数学',
          weekday: 2,
          startSection: 1,
          endSection: 2,
          weeks: [11],
          teacher: null,
          location: 'A301',
          note: null,
        ));
      }),
    );
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-dock-schedule')));
    await tester.pumpAndSettle();
    final title = tester.getRect(find.text('第 11 周'));
    final chip = tester.getRect(find.byKey(const ValueKey('guga-term-chip')));
    expect(title.right, lessThanOrEqualTo(chip.left));
    expect(tester.takeException(), isNull);
  });

  testWidgets('首次改开学日期立即定位到新的本周；离开本周出现「回到本周」', (tester) async {
    final today = schoolToday();
    await tester.runAsync(
      () => store.change((b) {
        b.active.start = today.subtract(const Duration(days: 35));
        b.active.saveManual((
          name: '代数',
          weekday: 1,
          startSection: 1,
          endSection: 2,
          weeks: [1, 2, 3, 4, 5, 6],
          teacher: null,
          location: null,
          note: null,
        ));
      }),
    );
    tester.view.physicalSize = const Size(440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-dock-schedule')));
    await tester.pumpAndSettle();
    expect(find.text('第 6 周'), findsOneWidget);
    final pill = find.byKey(const ValueKey('guga-back-to-week'));
    expect(pill, findsNothing);
    await tester.runAsync(
      () => store.change(
        (b) => b.active.start = today.subtract(const Duration(days: 14)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('第 3 周'), findsOneWidget);
    await tester.drag(find.byType(PageView).first, const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(find.text('第 2 周'), findsOneWidget);
    expect(find.textContaining('本周是第 3 周'), findsOneWidget);
    await tester.tap(pill);
    await tester.pumpAndSettle();
    expect(find.text('第 3 周'), findsOneWidget);
    expect(pill, findsNothing);
  });

  testWidgets('切到空表改开学日期后再导入课程：标题周次与星期栏日期一致', (tester) async {
    final today = schoolToday();
    ({
      String name,
      int weekday,
      int startSection,
      int endSection,
      List<int> weeks,
      String? teacher,
      String? location,
      String? note,
    }) course(String name) => (
      name: name,
      weekday: 1,
      startSection: 1,
      endSection: 2,
      weeks: List.generate(20, (i) => i + 1),
      teacher: null,
      location: null,
      note: null,
    );
    String md(DateTime d) => '${d.month}/${d.day}';
    DateTime monday(DateTime start, int week) =>
        DateTime(start.year, start.month, start.day + (week - 1) * 7);
    await tester.runAsync(
      () => store.change((b) {
        b.active.start = today.subtract(const Duration(days: 35));
        b.active.saveManual(course('代数'));
      }),
    );
    tester.view.physicalSize = const Size(440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-dock-schedule')));
    await tester.pumpAndSettle();
    expect(find.text('第 6 周'), findsOneWidget);
    // 停在设置页时新建空表并设为当前：空表没有翻页视图，控制器脱离。
    await tester.tap(find.byKey(const ValueKey('guga-dock-settings')));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => store.change((b) {
        final fresh = LocalTerm.create('新表');
        b.tables.add(fresh);
        b.activeId = fresh.id;
      }),
    );
    await tester.pumpAndSettle();
    final start = today.subtract(const Duration(days: 14));
    await tester.runAsync(() => store.change((b) => b.active.start = start));
    await tester.pumpAndSettle();
    // 导入课程后翻页视图重新挂上，不能停在旧课表的第 6 周。
    await tester.runAsync(
      () => store.change((b) => b.active.saveManual(course('物理'))),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-dock-schedule')));
    await tester.pumpAndSettle();
    final startDay = DateTime(start.year, start.month, start.day);
    expect(find.text('第 3 周'), findsOneWidget);
    expect(find.text(md(monday(startDay, 3))), findsOneWidget);
    expect(find.text(md(monday(startDay, 6))), findsNothing);
  });

  testWidgets('打开先到今天页；点星期栏切到那天，滑过周末进入下一周，可回到今天', (tester) async {
    await tester.runAsync(
      () => store.change((book) {
        book.active.saveManual((
          name: '周五课程',
          weekday: 5,
          startSection: 1,
          endSection: 2,
          weeks: [1],
          teacher: null,
          location: 'A101',
          note: null,
        ));
      }),
    );
    tester.view.physicalSize = const Size(440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    expect(find.byType(TodayPage), findsOneWidget);
    expect(find.text('今天'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('guga-dock-schedule')));
    await tester.pumpAndSettle();
    final friday = find.descendant(
      of: find.byType(TimetableWeekdayHeader),
      matching: find.text('五'),
    );
    await tester.tap(friday);
    await tester.pumpAndSettle();
    expect(find.byType(TodayPage), findsOneWidget);
    expect(find.textContaining('第 1 周 · '), findsOneWidget);
    // 与今天相差一天以内，星期移到日期行，标题显示相对日期。
    final fridayDate = store.book.active.start.add(const Duration(days: 4));
    final offset = fridayDate.difference(schoolToday()).inDays;
    final date = '第 1 周 · ${fridayDate.month}月${fridayDate.day}日';
    if (offset.abs() <= 1) {
      expect(find.text('$date 周五'), findsOneWidget);
      expect(find.text(const ['昨天', '今天', '明天'][offset + 1]), findsWidgets);
    } else {
      expect(find.text(date), findsOneWidget);
      expect(find.text('周五'), findsWidgets);
    }
    expect(find.text('周五课程'), findsWidgets);
    final page = find.descendant(
      of: find.byType(TodayPage),
      matching: find.byType(PageView),
    );
    // 从标题下方起拖，避开横向滑动的「接下来」卡片。
    for (final (day, week) in [('六', 1), ('日', 1), ('一', 2)]) {
      await tester.dragFrom(
        tester.getTopLeft(page) + const Offset(200, 40),
        const Offset(-395, 0),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('第 $week 周 · '), findsOneWidget);
      // 今天恰好是周末时卡片写「今天没课」。
      expect(find.textContaining(RegExp('(今天|这天)没课')), findsOneWidget);
      expect(day.isNotEmpty, isTrue);
    }
    await tester.tap(find.byKey(const ValueKey('guga-today-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('guga-today-back')), findsNothing);
    final today = schoolToday();
    expect(find.textContaining('${today.month}月${today.day}日'), findsOneWidget);
  });

  testWidgets('上滑考试日历时顶部日期和周历一起滚动，下拉可以回到原位', (tester) async {
    tester.view.physicalSize = const Size(393, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final today = schoolToday();
    for (var i = 1; i <= 5; i++) {
      store.book.active.saveExam(
        LocalExam(
          id: 'exam-$i',
          name: '考试 $i',
          date: calendarDate(today.add(Duration(days: i))),
          start: '09:00',
          end: '11:00',
        ),
      );
    }
    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    final page = find.byType(TodayPage);
    final title = find.descendant(of: page, matching: find.text('今天')).first;
    final week = find.descendant(of: page, matching: find.text('三')).first;
    final exams = find.text('考试日历');
    double y(Finder f) => tester.getTopLeft(f).dy;
    final start = [y(title), y(week), y(exams)];
    await tester.drag(exams, const Offset(0, -50));
    await tester.pumpAndSettle();
    final moved = start[2] - y(exams);
    expect(moved, greaterThan(20));
    expect(start[0] - y(title), closeTo(moved, 1));
    expect(start[1] - y(week), closeTo(moved, 1));
    await tester.drag(exams, const Offset(0, -190));
    await tester.pumpAndSettle();
    expect(find.descendant(of: page, matching: find.text('今天')), findsNothing);
    expect(y(exams), lessThan(start[2] - 180));
    await tester.dragFrom(const Offset(200, 180), const Offset(0, 350));
    await tester.pumpAndSettle();
    expect(y(week), closeTo(start[1], 1));
  });

  testWidgets('今天页滑出学期后显示非教学周', (tester) async {
    await tester.runAsync(
      () => store.change((book) {
        book.active.saveManual((
          name: '代数',
          weekday: 1,
          startSection: 1,
          endSection: 2,
          weeks: [1],
          teacher: null,
          location: null,
          note: null,
        ));
      }),
    );
    tester.view.physicalSize = const Size(440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final term = store.book.active;
    final first = timetableWeekStartForPage(term.start, 0);
    final last = first.add(Duration(days: term.weeks * 7 - 1));
    for (final (day, swipe, week) in [
      (first, const Offset(395, 0), 1),
      (last, const Offset(-395, 0), term.weeks),
    ]) {
      final selected = ValueNotifier(day);
      addTearDown(selected.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TodayPage(
              key: ValueKey(day),
              store: store,
              day: selected,
              bottomInset: 0,
              onImport: () {},
              onCourseTap: (_, _) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('第 $week 周 · '), findsOneWidget);
      await tester.dragFrom(
        tester.getTopLeft(find.byType(PageView)) + const Offset(200, 40),
        swipe,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('不在教学周内'), findsOneWidget);
      expect(find.text('这天没课'), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('右下圆钮跟着标签变：今天页按选中日期预填，课表页点开是菜单', (tester) async {
    tester.view.physicalSize = const Size(440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    final action = find.byKey(const ValueKey('guga-dock-action'));
    CupertinoSlidingSegmentedControl<int> weeks() =>
        tester.widget(find.byType(CupertinoSlidingSegmentedControl<int>));
    await tester.tap(find.byKey(const ValueKey('guga-dock-schedule')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(TimetableWeekdayHeader),
        matching: find.text('五'),
      ),
    );
    await tester.pumpAndSettle();
    final forToday = find.bySemanticsLabel('添加课程、考试或咕嘎 AI');
    expect(forToday, findsOneWidget);
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(find.text('添加课程'), findsOneWidget);
    expect(find.text('添加考试'), findsOneWidget);
    expect(find.text('咕嘎 AI'), findsOneWidget);
    await tester.tap(find.text('添加课程'));
    await tester.pumpAndSettle();
    expect(find.text('添加课程'), findsOneWidget);
    // 先看清预填的日期，点课程名才弹键盘。
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.text('周五'), findsWidgets);
    // 只勾那天所在的教学周，落在「自定义」。
    expect(weeks().groupValue, 3);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-dock-schedule')));
    await tester.pumpAndSettle();
    expect(forToday, findsNothing);
    await tester.tap(action);
    await tester.pumpAndSettle();
    // 课表页点圆钮先出菜单，不直接打开添加弹层。
    expect(find.text('咕嘎 AI'), findsOneWidget);
    expect(find.text('课表与存档'), findsOneWidget);
    await tester.tap(find.text('添加课程'));
    await tester.pumpAndSettle();
    // 菜单已收起，添加面板也有同名入口。
    expect(find.text('添加考试'), findsNothing);
    expect(find.byKey(const ValueKey('guga-ai-import')), findsOneWidget);
    expect(weeks().groupValue, 0);
  });

  testWidgets('课表右上角推入导入页，圆钮拉成底部搜索：筛选学校，点左边小圆或返回退出', (tester) async {
    tester.view.physicalSize = const Size(440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final school = {
      'id': 'sample',
      'school': '合成院校',
      'title': '合成院校',
      'url': 'https://jw.example.edu.cn/',
      'status': 'unsupported',
    };
    await tester.pumpWidget(
      DefaultAssetBundle(
        bundle: _SchoolAssets({
          'assets/schools.json': jsonEncode([school]),
        }),
        child: GugaApp(store: store),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-dock-schedule')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-import')));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('guga-dock-search'));
    final tabs = find.byKey(const ValueKey('guga-dock-schedule'));
    final back = find.byKey(const ValueKey('guga-import-back'));
    // 推进来的导入页没有标签栏，左边是返回小圆。
    expect(tabs, findsNothing);
    expect(back, findsOneWidget);
    for (final exit in ['小圆', '返回']) {
      await tester.tap(find.byKey(const ValueKey('guga-dock-action')));
      await tester.pumpAndSettle();
      expect(field, findsOneWidget);
      // 展开时不抢焦点，点进搜索框才弹键盘。
      expect(tester.testTextInput.hasAnyClients, isFalse);
      await tester.enterText(field, '未收录的测试学校');
      await tester.pumpAndSettle();
      expect(find.textContaining('未收录此学校'), findsOneWidget);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(text: '合成'),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('合成院校'), findsOneWidget);
      // 拼音还在组字时不筛选，列表保持上屏文字的结果。
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '合成yuan',
          composing: TextRange(start: 2, end: 6),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('合成院校'), findsOneWidget);
      // 键盘弹起时搜索框停在键盘上方。
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(tester.getBottomLeft(field).dy, lessThan(900 - 300));
      // 点上方空白只收起键盘，搜索框和搜索词留着。
      await tester.tapAt(const Offset(200, 200));
      await tester.pumpAndSettle();
      expect(tester.testTextInput.hasAnyClients, isFalse);
      expect(field, findsOneWidget);
      expect(
        tester.widget<TextField>(field).controller!.text,
        startsWith('合成'),
      );
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      if (exit == '小圆') {
        await tester.tap(back);
      } else {
        await tester.binding.handlePopRoute();
      }
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(back, findsOneWidget);
      expect(find.text('其他方式'), findsOneWidget);
    }
    // 不在搜索时，小圆返回课表。
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(tabs, findsOneWidget);
  });

  testWidgets('设置页圆钮：点按从圆钮揭开深浅色，按满一圈解锁开发者模式', (tester) async {
    tester.view.physicalSize = const Size(440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-dock-settings')));
    await tester.pumpAndSettle();
    final action = find.byKey(const ValueKey('guga-dock-action'));
    // 写盘是真实 IO：交替让出真实事件循环和推进假时钟，直到写完。
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 50 && !done(); i++) {
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    expect(find.bySemanticsLabel('切换到深色'), findsOneWidget);
    await tester.tap(action);
    await until(() => store.book.theme == 'dark');
    expect(store.book.theme, 'dark');
    expect(find.bySemanticsLabel('切换到浅色'), findsOneWidget);
    // 没按满就松手：环退回，只算一次点按。
    var press = await tester.startGesture(tester.getCenter(action));
    await tester.pump(const Duration(milliseconds: 600));
    await press.up();
    await until(() => store.book.theme == 'light');
    expect(store.book.theme, 'light');
    expect(store.book.developer, isFalse);
    press = await tester.startGesture(tester.getCenter(action));
    // 先出一帧让蓄力动画起表。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1400));
    await press.up();
    await until(() => store.book.developer);
    expect(store.book.developer, isTrue);
    expect(store.book.theme, 'light');
    final off = find.byKey(const ValueKey('guga-developer-off'));
    final list = find
        .descendant(
          of: find.byType(SettingsTab),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(off, 300, scrollable: list);
    // 再推到底让这一行离开底栏，并等「已打开」的提示收起。
    await tester.drag(list, const Offset(0, -400));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('本机数据'), findsOneWidget);
    await tester.tap(off);
    await until(() => !store.book.developer);
    expect(store.book.developer, isFalse);
    expect(off, findsNothing);
  });

  testWidgets('今天页之外底栏上方显示下一节，点它回到今天', (tester) async {
    final tomorrow = schoolToday().add(const Duration(days: 1));
    await tester.runAsync(
      () => store.change((book) {
        book.active.saveManual((
          name: '下一节测试课',
          weekday: tomorrow.weekday,
          startSection: 1,
          endSection: 2,
          weeks: [1, 2],
          teacher: null,
          location: 'B204',
          note: null,
        ));
      }),
    );
    tester.view.physicalSize = const Size(440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    final bar = find.byType(NextClassBar);
    expect(bar, findsNothing);
    // 今天页与其他页互切时底栏胶囊不伸缩：刚切过去，设置入口已在最终位置。
    final settings = find.byKey(const ValueKey('guga-dock-settings'));
    final settled = tester.getCenter(settings);
    await tester.tap(settings);
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.getCenter(settings), settled);
    await tester.pumpAndSettle();
    for (final key in ['guga-dock-settings', 'guga-dock-schedule']) {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
      expect(bar, findsOneWidget);
    }
    expect(
      find.descendant(of: bar, matching: find.textContaining('下一节测试课')),
      findsOneWidget,
    );
    expect(find.descendant(of: bar, matching: find.text('明天')), findsOneWidget);
    expect(
      find.descendant(of: bar, matching: find.textContaining('B204')),
      findsOneWidget,
    );
    // 往下滚过一段才收起，小条连贯地落进底栏中间；往回拉展开，点小圆也能展开。
    await tester.tap(settings);
    await tester.pumpAndSettle();
    final expand = find.byKey(const ValueKey('guga-dock-expand'));
    final list = find.byType(Scrollable).hitTestable().first;
    final rest = tester.getCenter(bar);
    // 轻轻滚一下不收。
    await tester.drag(list, const Offset(0, -40));
    await tester.pumpAndSettle();
    expect(expand, findsNothing);
    final schedule = find.byKey(const ValueKey('guga-dock-schedule'));
    final tabSize = tester.getSize(schedule);
    await tester.drag(list, const Offset(0, -200));
    // 收到一半：标签按原尺寸留在原位被胶囊裁掉，不挤扁。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(tester.getSize(schedule), tabSize);
    await tester.pumpAndSettle();
    expect(expand, findsOneWidget);
    expect(settings, findsNothing);
    expect(bar, findsOneWidget);
    expect(tester.widget<NextClassBar>(bar).fold, 1);
    // 落进底栏那一行：和小圆同一高度，在它右边。
    expect(
      tester.getCenter(bar).dy,
      moreOrLessEquals(tester.getCenter(expand).dy, epsilon: .5),
    );
    expect(tester.getRect(bar).left, greaterThan(tester.getRect(expand).right));
    // 收展途中始终是同一条，形变到一半，不是一条淡出、另一条淡入。
    await tester.drag(list, const Offset(0, 120));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(bar, findsOneWidget);
    expect(tester.widget<NextClassBar>(bar).fold, inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(expand, findsNothing);
    expect(tester.widget<NextClassBar>(bar).fold, 0);
    expect((tester.getCenter(bar) - rest).distance, lessThan(.5));
    await tester.drag(list, const Offset(0, -200));
    await tester.pumpAndSettle();
    await tester.tap(expand);
    await tester.pumpAndSettle();
    expect(settings, findsOneWidget);
    // 按住底栏往下拖只是弹性手感：不收起、不算点了标签，松手弹回原位。
    await tester.drag(
      find.byKey(const ValueKey('guga-dock-schedule')),
      const Offset(0, 60),
    );
    await tester.pumpAndSettle();
    expect(expand, findsNothing);
    expect(find.byType(SettingsTab).hitTestable(), findsOneWidget);
    expect((tester.getCenter(bar) - rest).distance, lessThan(.5));
    // 按住「下一节」往下拖：形变跟手，松手收进底栏；收起后按住它往上拖拉回来。
    await tester.drag(bar, const Offset(0, 90));
    await tester.pumpAndSettle();
    expect(expand, findsOneWidget);
    expect(tester.widget<NextClassBar>(bar).fold, 1);
    await tester.drag(bar, const Offset(0, -90));
    await tester.pumpAndSettle();
    expect(expand, findsNothing);
    expect((tester.getCenter(bar) - rest).distance, lessThan(.5));
    // 收起后把小圆往上拖，等于把底栏拉回来。先回到顶部，免得列表已到底划不动。
    await tester.drag(list, const Offset(0, 600));
    await tester.pumpAndSettle();
    await tester.drag(list, const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(expand, findsOneWidget);
    await tester.drag(expand, const Offset(0, -60));
    await tester.pumpAndSettle();
    expect(settings, findsOneWidget);
    expect(find.byType(SettingsTab).hitTestable(), findsOneWidget);
    expect((tester.getCenter(bar) - rest).distance, lessThan(.5));

    await tester.tap(bar);
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    expect(find.byKey(const ValueKey('guga-today-back')), findsNothing);
  });

  testWidgets('上课周：点一格转自定义，横向划过一路连删，下方汇总所选周次', (tester) async {
    tester.view.physicalSize = const Size(440, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-dock-schedule')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-dock-action')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加课程'));
    await tester.pumpAndSettle();
    CupertinoSlidingSegmentedControl<int> pattern() =>
        tester.widget(find.byType(CupertinoSlidingSegmentedControl<int>));
    final grid = find.byType(WeekGrid);
    Set<int> weeks() => tester.widget<WeekGrid>(grid).weeks;
    Finder cell(int w) => find.byKey(ValueKey('guga-week-$w'));
    await tester.ensureVisible(grid);
    await tester.pumpAndSettle();
    expect(pattern().groupValue, 0);
    final total = tester.widget<WeekGrid>(grid).maxWeek;
    expect(find.text('第1-$total周'), findsOneWidget);
    // 点一格：取消这周，分段切到「自定义」。
    await tester.tap(cell(3));
    await tester.pumpAndSettle();
    expect(pattern().groupValue, 3);
    expect(weeks(), isNot(contains(3)));
    // 从第 1 周横着划到第 6 周：起手那格原本选中，这一路都取消，中间跨过的格子也算。
    final from = tester.getCenter(cell(1));
    await tester.dragFrom(from, tester.getCenter(cell(6)) - from);
    await tester.pumpAndSettle();
    expect(weeks().intersection({1, 2, 3, 4, 5, 6}), isEmpty);
    expect(weeks(), contains(7));
    expect(
      find.text(WeekFormatter.format(weeks(), prefixWithDi: true)),
      findsOneWidget,
    );
    // 切到单周：整格翻成奇数周。
    await tester.tap(find.text('单周'));
    await tester.pumpAndSettle();
    expect(weeks(), {for (var w = 1; w <= total; w += 2) w});
  });

  testWidgets('点提醒通知回到 App：从设置切回课表并回到本周', (tester) async {
    final today = schoolToday();
    await tester.runAsync(
      () => store.change((b) {
        b.active.start = today.subtract(const Duration(days: 14));
        b.active.saveManual((
          name: '代数',
          weekday: 1,
          startSection: 1,
          endSection: 2,
          weeks: [1, 2, 3, 4, 5, 6],
          teacher: null,
          location: null,
          note: null,
        ));
      }),
    );
    tester.view.physicalSize = const Size(440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-dock-schedule')));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(PageView).first, const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(find.text('第 2 周'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('guga-dock-settings')));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsTab), findsOneWidget);
    // 原生 onNewIntent 收到通知点击后发来的消息。
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'guga/navigation',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('timetable'),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.byType(SettingsTab), findsNothing);
    expect(find.text('第 3 周'), findsOneWidget);
  });

  test('背景图文件不在了（卸载重装后从备份恢复）：回到默认背景', () async {
    final kept = File('${backgroundDir(store).path}/kept.png');
    await kept.create(recursive: true);
    await store.change((b) {
      b.active.appearance
        ..['background'] = '图片'
        ..['image'] = 'gone.png'
        ..['palette'] = [0xFFB09AA0]
        ..['average'] = 0xFFB09AA0
        ..['mask'] = .1
        ..['font'] = 1.2;
    });
    await dropLostWallpapers(store);
    final a = store.book.active.appearance;
    for (final k in ['image', 'background', 'palette', 'average', 'mask']) {
      expect(a.containsKey(k), isFalse, reason: k);
    }
    // 和背景图无关的外观设置保留；文件还在的不动。
    expect(a['font'], 1.2);
    await store.change(
      (b) => b.active.appearance
        ..['background'] = '图片'
        ..['image'] = 'kept.png',
    );
    await dropLostWallpapers(store);
    expect(store.book.active.appearance['image'], 'kept.png');
  });

  testWidgets('选图取色：两色壁纸取出两种主色，深色模式和手动选色不跟随', (tester) async {
    // 左红右蓝的 48×24 图片，在内存里画好写成 PNG。
    final file = File('${dir.path}/wall.png');
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..drawRect(
          const Rect.fromLTWH(0, 0, 24, 24),
          Paint()..color = const Color(0xFFD03030),
        )
        ..drawRect(
          const Rect.fromLTWH(24, 0, 24, 24),
          Paint()..color = const Color(0xFF3040D0),
        );
      final image = await recorder.endRecording().toImage(48, 24);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      await file.writeAsBytes(png!.buffer.asUint8List());
      final tint = await extractWallpaper(file);
      await store.change(
        (b) => b.active.appearance
          ..['background'] = '图片'
          ..['image'] = 'wall.png'
          ..['palette'] = tint.palette
          ..['average'] = tint.average,
      );
    });
    final term = store.book.active;
    final tint = WallpaperTint.of(term, Brightness.light)!;
    final hues = tint.swatches
        .map((c) => HSLColor.fromColor(c).hue.round())
        .toSet();
    expect(hues, {0, 234});
    // 平均色偏暗，默认遮罩要把底色抬到深色表头文字可读。
    expect(tint.backdrop.computeLuminance(), greaterThanOrEqualTo(.45));
    expect(WallpaperTint.of(term, Brightness.dark)?.dark, isTrue);
    expect(scheduleText(term, Brightness.light).readable, isNotNull);
    final palette = wallpaperCoursePalette(term, Brightness.light)!;
    expect(palette, hasLength(gugaCoursePalette.length));
    for (var i = 0; i < palette.length; i++) {
      // 色相在 OKLCH 里量：统一明度时 HSL 色相会跟着漂，看起来却没变。
      final from = toOklch(gugaCoursePalette[i]).h, to = toOklch(palette[i]).h;
      expect(((to - from + 540) % 360 - 180).abs(), lessThanOrEqualTo(15.5));
    }
    await tester.runAsync(
      () => store.change(
        (b) => b.active.appearance
          ..['text'] = 'dark'
          ..['color'] = 'blue',
      ),
    );
    expect(scheduleText(store.book.active, Brightness.light).readable, isNull);
    expect(wallpaperCoursePalette(store.book.active, Brightness.light), isNull);
  });

  test('跟随壁纸的字色在白字和同色深字里取对比度高的', () {
    const dark = Color(0xFF1F2937);
    for (final (card, backdrop, want) in const [
      (Color(0xFFFFE08A), Color(0xFFF4F1EA), dark),
      (Color(0xFF1E3A8A), Color(0xFF2B2B35), Colors.white),
      (Color(0xFF6B7AE0), Color(0xFF20232A), Colors.white),
    ]) {
      expect(readableText(card, .55, backdrop, dark), want);
    }
  });

  testWidgets('跟随手机时深色开关不可点；手动深色后背景锁定，设置可持久', (tester) async {
    tester.view.physicalSize = const Size(440, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-dock-settings')));
    await tester.pumpAndSettle();
    IosSwitch toggle(String key) =>
        tester.widget<IosSwitch>(find.byKey(ValueKey(key)));
    Future<void> flip(String key, bool v) async {
      await tester.runAsync(() async {
        toggle(key).onChanged!(v);
        await Future.delayed(const Duration(milliseconds: 200));
      });
      await tester.pumpAndSettle();
    }

    expect(store.book.theme, 'system');
    expect(toggle('guga-theme-dark').onChanged, isNull);
    await flip('guga-theme-system', false);
    // 测试环境系统为浅色，关掉跟随后保持浅色。
    expect(store.book.theme, 'light');
    expect(toggle('guga-theme-dark').onChanged, isNotNull);
    await flip('guga-theme-dark', true);
    expect(store.book.theme, 'dark');
    expect(
      Theme.of(tester.element(find.byType(SettingsTab))).brightness,
      Brightness.dark,
    );
    final reopened = WorkspaceStore(store.file);
    await tester.runAsync(reopened.load);
    expect(reopened.book.theme, 'dark');
  });

  testWidgets('课表与存档：存档成文件、左滑分享、恢复为新课表、左滑删除与撤销、授权文件夹', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    // 原生的「下载/咕嘎课程表」用内存里的文件代替。
    final files = <String, String>{};
    var granted = false;
    const channel = MethodChannel('guga/platform');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments;
      switch (call.method) {
        case 'archiveList':
          return {
            'legacy': false,
            'granted': granted,
            'files': [
              for (final uri in files.keys)
                {'uri': uri, 'name': uri.split('/').last, 'modified': 0},
            ],
          };
        case 'archiveWrite':
          final uri = 'content://downloads/${(args as Map)['name']}.guga.json';
          files[uri] = args['text'] as String;
          return uri;
        case 'archiveRead':
          return files[args];
        case 'archiveDelete':
          files.remove(args);
        case 'archiveGrant':
          return granted = true;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.runAsync(
      () => store.change(
        (b) => b.active.saveManual((
          name: '代数',
          weekday: 1,
          startSection: 1,
          endSection: 2,
          weeks: [1],
          teacher: null,
          location: null,
          note: null,
        )),
      ),
    );
    final name = store.book.active.name;
    tester.view.physicalSize = const Size(440, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GugaApp(store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-dock-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('课表与存档').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-archive-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    // 存档是一个文件，不再往课表列表里复制一张。
    expect(files.keys.single, 'content://downloads/$name 存档.guga.json');
    expect(store.book.tables, hasLength(1));
    expect(find.text('$name 存档'), findsOneWidget);
    expect(find.textContaining('1 门课'), findsWidgets);
    expect(find.text('蓝牙接收'), findsOneWidget);
    // 课表左滑露出「分享」：WakeUp 能导入的 CSV 排第一，当前课表能分享图片。
    final tableRow = find.byKey(
      ValueKey('guga-library-table-${store.book.activeId}'),
    );
    await tester.drag(tableRow, const Offset(-120, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分享'));
    await tester.pumpAndSettle();
    expect(find.text('分享「$name」'), findsOneWidget);
    expect(find.text('蓝牙发送'), findsOneWidget);
    expect(find.text('WakeUp 课程表 CSV'), findsOneWidget);
    expect(find.text('本周课表图片'), findsOneWidget);
    expect(find.text('分享至手环'), findsOneWidget);
    expect(find.text('课程明细 JSON'), findsNothing);
    await tester.tap(find.text('分享至手环'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('小米 / REDMI'));
    await tester.pumpAndSettle();
    expect(find.text('小米手环 7'), findsOneWidget);
    await tester.tap(find.byTooltip('返回').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回').last);
    await tester.pumpAndSettle();

    // 本机的咕嘎存档沿用左滑菜单，进入发送页再返回不会导入或删除文件。
    final fileRow = find.byKey(
      ValueKey('guga-library-file-content://downloads/$name 存档.guga.json'),
    );
    await tester.drag(fileRow, const Offset(-120, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分享'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('蓝牙发送'));
    await tester.pumpAndSettle();
    expect(find.text('接收码'), findsOneWidget);
    await tester.tap(find.byTooltip('返回').last);
    await tester.pumpAndSettle();
    expect(store.book.tables, hasLength(1));
    expect(files, hasLength(1));

    // 点文件直接进导入预览。
    await tester.tap(find.text('$name 存档'));
    await tester.pumpAndSettle();
    expect(find.byType(ImportPreview), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(
        find.descendant(
          of: find.byType(ImportPreview),
          matching: find.byType(FilledButton),
        ),
      );
      await Future.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    expect(store.book.tables, hasLength(2));
    expect(store.book.active.name, '$name 存档');
    expect(store.book.active.courses.single.name, '代数');

    await tester.tap(find.byKey(const ValueKey('guga-dock-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('课表与存档').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('guga-archive-grant')));
    await tester.pumpAndSettle();
    expect(granted, isTrue);
    expect(find.byKey(const ValueKey('guga-archive-grant')), findsNothing);

    // 文件左滑到底直接删除，不确认；底部撤销条 5 秒内能恢复。
    // 撤销条倒数 5 秒，pumpAndSettle 会一直等到倒数结束，这里只推进删除动画。
    Future<void> animate() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await tester.drag(fileRow, const Offset(-700, 0));
    await animate();
    expect(fileRow, findsNothing);
    expect(files, hasLength(1));
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(fileRow, findsOneWidget);
    await tester.drag(fileRow, const Offset(-700, 0));
    await animate();
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(files, isEmpty);

    // 课表滑开后点「删除」：同样不确认，撤销时间过了才真删，删当前课表就切到剩下那张。
    final first = store.book.tables.first;
    final active = store.book.activeId;
    await tester.drag(
      find.byKey(ValueKey('guga-library-table-$active')),
      const Offset(-120, 0),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await animate();
    expect(store.book.tables, hasLength(2));
    await tester.pump(const Duration(seconds: 6));
    // 删课表要写课表文件，真实 IO 得在 runAsync 里才走得完；机器忙时会慢，等到删完为止。
    for (var i = 0; i < 100 && store.book.tables.length > 1; i++) {
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
    }
    expect(store.book.tables.map((t) => t.id), [first.id]);
    expect(store.book.activeId, first.id);
  });

  testWidgets('开关拖到两端各震一次，松手提交不重复震', (tester) async {
    var haptics = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') haptics++;
        return null;
      },
    );
    var value = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: StatefulBuilder(
            builder: (context, set) =>
                IosSwitch(value: value, onChanged: (v) => set(() => value = v)),
          ),
        ),
      ),
    );
    final g = await tester.startGesture(
      tester.getCenter(find.byType(IosSwitch)) - const Offset(13, 0),
    );
    Future<void> slide(double dx) async {
      for (var i = 0; i < 15; i++) {
        await g.moveBy(Offset(dx / 15, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    await slide(60);
    expect(haptics, 1);
    await slide(-60);
    expect(haptics, 2);
    await slide(60);
    expect(haptics, 3);
    await g.up();
    await tester.pumpAndSettle();
    expect(value, isTrue);
    expect(haptics, 3);
  });

  test('快速排课：从现有作息反推参数，按时长、课间和大课间重排三段', () {
    final plan = PeriodPlan.from(
      scheduleSectionStarts.map(clockMinutes).toList(),
      scheduleSectionEnds.map(clockMinutes).toList(),
    );
    expect((plan.length, plan.gap, plan.bigGap), (45, 10, 20));
    expect(plan.counts, [4, 6, 2]);
    for (final (length, gap, big, firsts, counts, expected) in [
      (
        45,
        10,
        20,
        [480, 840, 1140],
        [4, 4, 2],
        [
          '08:00-08:45',
          '08:55-09:40',
          '10:00-10:45',
          '10:55-11:40',
          '14:00-14:45',
          '14:55-15:40',
          '15:50-16:35',
          '16:45-17:30',
          '19:00-19:45',
          '19:55-20:40',
        ],
      ),
      (
        40,
        5,
        0,
        [490, 870, 0],
        [2, 1, 0],
        ['08:10-08:50', '08:55-09:35', '14:30-15:10'],
      ),
    ]) {
      final built = PeriodPlan(
        length: length,
        gap: gap,
        bigGap: big,
        firsts: firsts,
        counts: counts,
      ).build();
      expect([
        for (final (s, e) in built) '${minutesClock(s)}-${minutesClock(e)}',
      ], expected);
    }
  });

  for (final scenario in [
    '节次同步',
    '编辑基础',
    '编辑分季',
    '切换方案与确认删除',
    '拒绝重叠',
    '复制并改期',
  ]) {
    testWidgets('作息页：$scenario', (tester) async {
      tester.view.physicalSize = const Size(440, 1050);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final summer = DatedPeriods.create(
        '夏令时',
        DateTime(2026, 5, 1),
        DateTime(2026, 10, 7),
        [...scheduleSectionStarts],
        [...scheduleSectionEnds],
      );
      final winter = DatedPeriods.create(
        '冬令时',
        DateTime(2026, 10, 8),
        DateTime(2027, 4, 30),
        [...scheduleSectionStarts],
        [...scheduleSectionEnds],
      );
      await tester.runAsync(
        () => store.change((b) {
          b.active.saveManual((
            name: '晚课',
            weekday: 1,
            startSection: 10,
            endSection: 11,
            weeks: [1],
            teacher: null,
            location: null,
            note: null,
          ));
          if (scenario == '复制并改期') {
            b.tables.add(LocalTerm.create('其他课表')..datedPeriods = [summer]);
          } else {
            b.active.datedPeriods = [summer, winter];
          }
        }),
      );
      await tester.pumpWidget(MaterialApp(home: PeriodsPage(store: store)));
      final save = find.widgetWithText(IosTextButton, '保存');
      final list = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      Future<void> tapItem(Finder item) async {
        if (item.evaluate().isEmpty) {
          await tester.scrollUntilVisible(item, 260, scrollable: list);
        }
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        await tester.tap(item);
        await tester.pumpAndSettle();
      }

      Future<void> finishDates(DateTime first, DateTime last) async {
        for (final date in [first, last]) {
          tester
              .widget<CupertinoDatePicker>(find.byType(CupertinoDatePicker))
              .onDateTimeChanged(date);
          await tester.tap(find.text('完成'));
          await tester.pumpAndSettle();
        }
      }

      switch (scenario) {
        case '节次同步':
          final delete = find.widgetWithText(IosRow, '删除最后一节');
          await tapItem(delete);
          expect(find.text('第 11 节排着课，先调整课程再删除'), findsOneWidget);
          expect(tester.widget<IosRow>(delete).enabled, isFalse);
        case '编辑基础' || '编辑分季':
          if (scenario == '编辑分季') await tapItem(find.text('夏令时'));
          await tapItem(find.byKey(const ValueKey('guga-period-0')));
          tester
              .widgetList<CupertinoDatePicker>(find.byType(CupertinoDatePicker))
              .first
              .onDateTimeChanged(DateTime(2000, 1, 1, 8, 5));
          await tester.tap(find.text('完成'));
          await tester.pumpAndSettle();
        case '切换方案与确认删除':
          expect(find.text('教学周数'), findsOneWidget);
          await tapItem(find.text('冬令时'));
          expect(find.text('教学周数'), findsNothing);
          final delete = find.widgetWithText(IosRow, '删除此方案');
          expect(
            find.descendant(of: delete, matching: find.byType(IosChevron)),
            findsNothing,
          );
          await tapItem(delete);
          expect(find.text('删除冬令时？'), findsOneWidget);
          expect(find.text('该时段将改用基础作息'), findsOneWidget);
          await tapItem(find.text('取消'));
          expect(delete, findsOneWidget);
          expect(tester.widget<IosTextButton>(save).onPressed, isNull);
          await tapItem(delete);
          await tapItem(find.text('删除'));
          expect(find.text('冬令时'), findsNothing);
          expect(find.text('教学周数'), findsOneWidget);
          expect(store.book.active.datedPeriods, hasLength(2));
        case '拒绝重叠':
          await tapItem(find.text('夏令时'));
          await tapItem(find.text('生效日期'));
          await finishDates(DateTime(2026, 5, 1), DateTime(2026, 10, 8));
          expect(find.text('分季作息日期范围重叠，请调整'), findsOneWidget);
          expect(tester.widget<IosTextButton>(save).onPressed, isNull);
          expect(store.book.active.datedPeriods.first.last, '2026-10-07');
          return;
        case '复制并改期':
          await tapItem(find.text('从其他课表套用'));
          await tester.tap(find.text('1. 其他课表'));
          await tester.pumpAndSettle();
          await finishDates(DateTime(2027, 5, 1), DateTime(2027, 10, 7));
          expect(store.book.active.datedPeriods, isEmpty);
      }
      final before = store.revision;
      await tester.tap(save);
      for (var i = 0; i < 40 && store.revision == before; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(store.revision, before + 1);
      final term = store.book.active;
      switch (scenario) {
        case '节次同步':
          expect(term.starts, hasLength(11));
          expect(term.datedPeriods.map((p) => p.periods.starts.length), [
            11,
            11,
          ]);
        case '编辑基础':
          expect(term.starts.first, '08:05');
          expect(term.datedPeriods.map((p) => p.periods.starts.first), [
            '08:00',
            '08:00',
          ]);
        case '编辑分季':
          expect(term.starts.first, '08:00');
          expect(term.datedPeriods.map((p) => p.periods.starts.first), [
            '08:05',
            '08:00',
          ]);
        case '切换方案与确认删除':
          expect(term.datedPeriods.single.name, '夏令时');
          expect(term.starts, scheduleSectionStarts);
        case '复制并改期':
          expect(term.datedPeriods.single.first, '2027-05-01');
          expect(
            store.book.tables.last.datedPeriods.single.first,
            '2026-05-01',
          );
      }
    });
  }
}
