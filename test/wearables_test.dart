import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';
import 'package:guga_schedule/features/workspaces/transfer.dart'
    show backupSchedule;
import 'package:guga_schedule/platform/calendar_sync.dart';
import 'package:guga_schedule/platform/projection.dart';
import 'package:flutter/services.dart';
import 'package:guga_schedule/platform/wear_devices.dart';
import 'package:guga_schedule/platform/wear_image.dart';
import 'package:guga_schedule/platform/wear_packages.dart';
import 'package:guga_schedule/platform/wear_schedule.dart';
import 'package:guga_schedule/wear_share_page.dart';

LocalTerm fixture() {
  final t = LocalTerm.create('秋季学期的很长课表名称' * 4);
  for (var i = 0; i < 7; i++) {
    t.exams.add(
      LocalExam(
        id: 'exam$i',
        name: i == 0 ? '长课名</script>测验,;\\🚲' * 5 : '考试科目$i',
        location: '第一教学楼东区南楼 50$i',
        date: '2026-12-${i == 6 ? 31 : 30}',
        start: '${10 + i}:00',
        end: '${11 + i}:00',
        seat: '座位隐私',
        note: '备注隐私',
      ),
    );
  }
  return t;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('短通知仅在选中课程和考试后启用，闹钟按学校时间去除过期，存档不传递开关', () async {
    final t = fixture()..reminders = true;
    final mock =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    List<dynamic> alarms = [];
    mock.setMockMethodCallHandler(schedulePlatform, (call) async {
      if (call.method == 'project') {
        alarms = jsonDecode(call.arguments)['reminders'];
      }
      return null;
    });
    addTearDown(() => mock.setMockMethodCallHandler(schedulePlatform, null));
    expect(wristExamReminders(t, DateTime.utc(2026, 12, 30, 1, 49)).length, 7);
    final first = wristExamReminders(
      t,
      DateTime.utc(2026, 12, 30, 1, 50),
    ).first;
    expect(first['title'], startsWith('11:00 考试'));
    expect(first['body'], contains('501'));
    expect(
      first['time'],
      DateTime.utc(2026, 12, 30, 2, 50).millisecondsSinceEpoch,
    );
    expect(first.toString(), isNot(contains('隐私')));
    for (final e in t.exams) {
      e.date = calendarDate(schoolToday().add(const Duration(days: 2)));
    }
    await projectSchedule(t);
    expect(alarms, isEmpty);
    t.wristMode = true;
    await projectSchedule(t);
    expect(alarms, hasLength(7));
    expect(alarms.toString(), isNot(contains('隐私')));
    expect(LocalTerm.read(t.toJson()).wristMode, isTrue);
    expect(jsonDecode(backupSchedule(t))['table']['wristMode'], isNull);
    t.reminders = false;
    await projectSchedule(t);
    expect(alarms, isEmpty);
  });

  test('同步考试时保留同名场次，改期更新原项，删除无残留，座位与备注不外传', () {
    final term = fixture();
    final first = term.exams.first;
    term.exams[1].name = first.name;
    final before = calendarEvents(term);
    expect(before.length, 7);
    final event = before.values.first;
    expect(event.title, '考试 · ${first.name}');
    expect(event.start, DateTime.utc(2026, 12, 30, 2).millisecondsSinceEpoch);
    expect(event.end, DateTime.utc(2026, 12, 30, 3).millisecondsSinceEpoch);
    expect(event.location, first.location);
    expect(event.hasAlarm, isFalse);
    expect(before.toString(), isNot(contains('隐私')));
    expect(calendarDelta(before, calendarEvents(term)).upsert, isEmpty);
    first.date = '2027-01-02';
    first.location = '新考场';
    term.exams.removeLast();
    final delta = calendarDelta(before, calendarEvents(term));
    expect(delta.upsert.keys.single, before.keys.first);
    expect(delta.upsert.values.single.location, '新考场');
    expect(delta.delete.single, before.keys.last);
  });

  test('手环日历按学校时区编码，支持提醒、转义、UTF-8 折行、同名事件和零提前', () {
    final events = wearEvents(fixture());
    events.add(events.first);
    final calendar = wearCalendar(events, 10);
    expect(calendar.endsWith('END:VCALENDAR\r\n'), isTrue);
    final lines = calendar.split('\r\n');
    expect(lines.every((s) => utf8.encode(s).length <= 75), isTrue);
    final unfolded = calendar.replaceAll('\r\n ', '');
    expect(unfolded, contains('DTSTART:20261230T020000Z'));
    expect(unfolded, contains('DTEND:20261230T030000Z'));
    expect(unfolded, contains(r'测验\,\;\\🚲'));
    expect(unfolded, isNot(contains('隐私')));
    expect('BEGIN:VALARM'.allMatches(unfolded), hasLength(8));
    expect('TRIGGER:-PT10M'.allMatches(unfolded), hasLength(8));
    final ids = lines.where((s) => s.startsWith('UID:')).toSet();
    expect(ids, hasLength(8));
    final zero = wearCalendar(events, 0);
    expect(zero, contains('TRIGGER:PT0M'));
    expect(ids.every(zero.contains), isTrue);
  });

  test('时长更短的同一时段课程不能排到考试之前', () {
    final exam = wearEvents(fixture()).first;
    final course = WearEvent(
      exam.start,
      exam.start.add(const Duration(minutes: 5)),
      '语文',
      'A101',
      false,
      0x2244ff,
    );
    final packed = jsonDecode(
      packWearEvents([exam, course], LocalTerm.create('手环')),
    );
    final rows = packed[0] as String;
    final first = int.parse(rows.substring(9, 11), radix: 36);
    expect(packed[1][first][2], isTrue);
    expect(wristNext([exam, course], exam.start.subtract(schoolOffset)), exam);
  });

  test('上次选择只保存在本机，旧版数据和已移除的设备均可继续选择', () {
    final b = Workbook.initial();
    expect(Workbook.read(b.toJson()).favoriteBand, isNull);
    b.favoriteBand = '小米手环 7';
    expect(Workbook.read(b.toJson()).favoriteBand, b.favoriteBand);
    expect(backupSchedule(b.active), isNot(contains('favoriteBand')));
    final page = WearSharePage(term: b.active, share: (_, _, _) async {});
    expect(page.start('已移除'), same(page));
    expect(page.start(b.favoriteBand), isNot(same(page)));
  });

  test('今天已下课时仍显示当天，历史课表定位到最近的日期', () {
    const dates = ['2026-12-26', '2026-12-28', '2026-12-30'];
    expect(firstWearDay(dates, DateTime(2026, 12, 28, 23)), 1);
    expect(firstWearDay(dates, DateTime(2026, 12, 27)), 1);
    expect(firstWearDay(dates, DateTime(2027)), 2);
    expect(firstWearDay(dates, DateTime(2025)), 0);
  });

  test('通知使用当前或下一节，冲突优先考试，过期不发送', () {
    final list = wearEvents(fixture());
    final course = WearEvent(
      DateTime.utc(2026, 12, 30, 9),
      DateTime.utc(2026, 12, 30, 12),
      '数学',
      'A202',
      false,
      0,
    );
    final all = [course, ...list];
    expect(wristNext(all, DateTime.utc(2026, 12, 30, 1, 59)), course);
    expect(wristNext(all, DateTime.utc(2026, 12, 30, 2)), list.first);
    expect(wristNext(all, DateTime.utc(2026, 12, 30, 3)), list[1]);
    expect(wristNext(all, DateTime.utc(2026, 12, 31, 9)), isNull);
    final msg = wristMessage(list.first);
    expect(msg['title'], startsWith('10:00 考试'));
    expect(msg['body'], contains('500'));
    expect(msg['end'], DateTime.utc(2026, 12, 30, 3).millisecondsSinceEpoch);
    expect(msg.toString(), isNot(contains('隐私')));
  });

  test('图片按所有声明的像素尺寸输出，留白和翻页不会遗漏课程', () async {
    final lessons = wearEvents(fixture()).take(6).toList();
    final sizes = <String>{};
    for (final model in bandFamilies.expand((f) => f.models)) {
      if (!model.supportsImage || !sizes.add(model.size)) continue;
      for (final clock in ClockSpace.values) {
        final painter = WearImage(model, lessons, clock, 0);
        expect(painter.pages * painter.perPage, greaterThanOrEqualTo(6));
        expect((painter.pages - 1) * painter.perPage, lessThan(6));
        final png = ByteData.sublistView(
          await WearImage(model, lessons, clock, painter.pages - 1).png(),
        );
        expect(png.getUint32(16), model.width);
        expect(png.getUint32(20), model.height);
      }
    }
    expect(sizes.length, greaterThanOrEqualTo(12));
  });

  test('Vela 手机模板与工程用同一数据，课名不能关闭脚本标签，外环按机型绘制', () async {
    final t = fixture();
    final models = bandFamilies.first.models;
    for (final m in [models[1], models[2], models[4]]) {
      final files = await velaFiles(t, m, compiled: true);
      expect(files['common/LICENSE.txt'], isNotEmpty);
      final manifest = jsonDecode(utf8.decode(files['manifest.json']!));
      expect(manifest['config']['designWidth'], m.capsule ? 192 : 288);
      final code = utf8.decode(files['pages/index/index.js']!);
      expect(code, isNot(contains('GUGA_SCHEDULE_V1')));
      expect(code, isNot(contains('隐私')));
      final width = m.capsule ? 192 : 288;
      final height = (m.height * width / m.width).round();
      expect(code, contains('[$width,$height,${m.capsule ? 96 : 42}]'));
      expect(files.keys.where((k) => k.startsWith('common/r')), isEmpty);
      expect(code, contains('touchEnd'));
    }
    final (bytes, suffix) = await velaExport(t, models[1], project: true);
    expect(suffix, endsWith('.zip'));
    final z = ZipDecoder().decodeBytes(bytes, verify: true);
    final ux = utf8.decode(z.findFile('src/pages/index/index.ux')!.content);
    expect('</script>'.allMatches(ux), hasLength(1));
    expect(ux, isNot(contains('GUGA_SCHEDULE_V1')));
    expect(ux, isNot(contains('隐私')));
    expect(ux, isNot(contains('GUGA_AGENDA')));
    expect(ux, contains('function makeAgenda('));
    expect(
      () => velaFiles(t, models.first, compiled: true),
      throwsFormatException,
    );
  });

  test('Amazfit 使用独立的 Zeus 入口、屏幕和 PNG 资源', () async {
    final (data, ext) = await zeppExport(fixture());
    expect(ext, 'amazfit-band7.zip');
    final z = ZipDecoder().decodeBytes(data, verify: true);
    expect(z.findFile('assets/band/raw/LICENSE.txt'), isNotNull);
    final manifest = jsonDecode(utf8.decode(z.findFile('app.json')!.content));
    final band = manifest['targets']['band'];
    expect(band['designWidth'], 194);
    expect((band['platforms'] as List).map((e) => e['deviceSource']), [
      252,
      253,
      254,
    ]);
    final js = utf8.decode(z.findFile('page/index.js')!.content);
    expect(js, contains('const compact = true'));
    expect(js, contains('function makeAgenda('));
    expect(js, isNot(contains('GUGA_AGENDA')));
    expect(z.findFile('assets/band/pet-listen.png'), isNotNull);
    expect(js, contains('Page({'));
    expect(js, isNot(contains('DeviceRuntimeCore')));
    expect(js, isNot(contains('隐私')));
    expect(z.findFile('assets/band/icon.png')!.content.take(4), [
      137,
      80,
      78,
      71,
    ]);
  });

  testWidgets('常用手环直达、取消导出、另存日历和打包图片不触发分享', (tester) async {
    final saves = <String, Uint8List>{};
    final term = fixture();
    for (final e in term.exams) {
      e.date = calendarDate(schoolToday().add(const Duration(days: 1)));
    }
    final saved = <String>[];
    final page = WearSharePage(
      term: term,
      share: (_, _, file) async => fail('意外分享 $file'),
      remember: (name) async => saved.add(name),
      save: (data, file) async {
        saves[file] = data;
        return true;
      },
    );
    await tester.pumpWidget(MaterialApp(home: page.start('小米手环 7')));

    Future<void> tap(String label) async {
      final item = find.text(label).last;
      await tester.ensureVisible(item);
      await tester.pumpAndSettle();
      await tester.tap(item);
      await tester.pumpAndSettle();
    }

    expect(find.text('导出手环应用 BIN'), findsOneWidget);
    expect(find.textContaining('1.3.0'), findsOneWidget);
    expect(find.text('包含考试座位号'), findsOneWidget);
    await tap('安装与手势');
    expect(find.text('下滑看未来七天'), findsOneWidget);
    await tap('安装与手势');
    await tap('换设备');
    await tap('小米 / REDMI');
    await tap('小米手环 9');
    expect(saved, ['小米手环 9']);
    await tap('导出提醒日历 ICS');
    await tap('整张课表');
    await tap('取消');
    expect(saves, isEmpty);
    await tap('导出提醒日历 ICS');
    await tap('未来 7 天');
    await tap('保存到手机');
    expect(saves.keys.single, endsWith('.ics'));
    expect(utf8.decode(saves.values.single), contains('BEGIN:VCALENDAR'));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await tap('生成课表图片');
    await tester.ensureVisible(find.text('打包当天全部图片'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('打包当天全部图片'));
      for (var i = 0; i < 40 && find.text('保存到手机').evaluate().isEmpty; ++i) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    await tap('保存到手机');
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(saves.keys.last, endsWith('.zip'));
    final zip = ZipDecoder().decodeBytes(saves.values.last, verify: true);
    expect(zip.length, greaterThan(1));
    for (final file in zip) {
      expect(file.name, endsWith('.png'));
      expect(ByteData.sublistView(file.content).getUint32(16), 192);
      expect(ByteData.sublistView(file.content).getUint32(20), 490);
    }
    expect(tester.takeException(), isNull);
  });

  test('只有明确选入座位的设备应用包含座位，不影响日历或下一次导出', () async {
    final t = fixture();
    final model = bandFamilies.first.models.firstWhere(
      (m) => m.app == WristApp.vela,
    );
    final events = wearEvents(t, includeSeats: true);
    expect(wearCalendar(events, 10), isNot(contains('座位隐私')));
    for (final enabled in [true, false]) {
      final vela = await velaFiles(
        t,
        model,
        compiled: true,
        includeSeats: enabled,
      );
      final zepp = ZipDecoder().decodeBytes(
        (await zeppExport(t, includeSeats: enabled)).$1,
      );
      for (final bytes in [
        vela['pages/index/index.js']!,
        zepp.findFile('page/index.js')!.content,
      ]) {
        final script = utf8.decode(bytes);
        expect(script.contains('座位隐私'), enabled);
        expect(script, isNot(contains('备注隐私')));
        expect(script, isNot(contains('GUGA_AGENDA')));
      }
    }
  });

  testWidgets('小屏大字号不遮挡提醒按钮，长课名、空课表都可返回', (tester) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var attempts = 0;
    final term = LocalTerm.create('空课表');
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.6)),
          child: child!,
        ),
        home: WearSharePage(
          term: term,
          share: (_, _, _) async {},
          live: (
            mode: () => WearAlerts.off,
            calendarOn: () => false,
            alerts: (_) async {},
            calendar: () async {},
            test: () async {
              attempts++;
            },
            send: (_) async {},
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      final item = find.text(label).last;
      await tester.ensureVisible(item);
      await tester.pumpAndSettle();
      await tester.tap(item);
      await tester.pumpAndSettle();
    }

    await tap('小米 / REDMI');
    await tap('小米手环 7');
    expect(find.text('课表里还没有课程或考试'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('测试手环通知'),
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await tap('测试手环通知');
    expect(attempts, 1);
    await tap('手环没收到提醒？');
    expect(find.text('锁屏测试'), findsOneWidget);
    await tester.tap(find.byTooltip('返回').last);
    await tester.pumpAndSettle();
    expect(find.text('选择品牌'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    testWidgets('手环分享在窄屏${dark ? "深色" : "浅色"}下切换设备、日历、图片和返回', (tester) async {
      tester.view.physicalSize = const Size(320, 630);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final sent = <String>[];
      final term = fixture();
      final today = schoolToday();
      for (var i = 0; i < term.exams.length; ++i) {
        term.exams[i].date = calendarDate(
          today.add(Duration(days: i == 6 ? 2 : 1)),
        );
      }
      await tester.pumpWidget(
        MaterialApp(
          theme: dark ? ThemeData.dark() : ThemeData.light(),
          home: WearSharePage(
            term: term,
            share: (data, mime, file) async {
              sent.add(file);
            },
          ),
        ),
      );
      Future<void> tap(String value) async {
        final item = find.text(value).last;
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        await tester.tap(item);
        await tester.pumpAndSettle();
      }

      Future<void> back() async {
        await tester.tap(find.byTooltip('返回').last);
        await tester.pumpAndSettle();
      }

      await tap('华为');
      await tap('华为手环 9 / 10');
      expect(find.text('发送当前或下一项'), findsNothing);
      expect(find.text('导出手环应用 BIN'), findsNothing);
      await tap('导出提醒日历 ICS');
      await tap('整张课表');
      expect(sent.single, endsWith('.ics'));
      await tap('生成课表图片');
      await tap('下一页');
      await tap('时钟位置');
      await tap('底部留空');
      await tap('下个课日');
      expect(
        find.text(calendarDate(today.add(const Duration(days: 2)))),
        findsOneWidget,
      );
      await back();
      await back();
      await tap('Garmin 佳明');
      expect(find.text('生成课表图片'), findsNothing);
      await back();
      expect(tester.takeException(), isNull);
    });
  }
}
