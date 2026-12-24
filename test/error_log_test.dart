import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/developer_page.dart';
import 'package:guga_schedule/error_log.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/process_step.dart';
import 'package:guga_schedule/features/ai/run_progress.dart';
import 'package:guga_schedule/platform/projection.dart';
import 'package:guga_schedule/platform/watch_sync.dart';

void main() {
  final log = ErrorLog.instance;
  setUp(log.clear);

  group('记录', () {
    test('同一个错误合成一条，最多留 300 条，最新的在前', () {
      final log = ErrorLog();
      for (var i = 0; i < 3; i++) {
        log
          ..add(ErrorKind.app, '甲')
          ..add(ErrorKind.app, '乙');
      }
      expect(log.entries.map((e) => (e.message, e.count)), [
        ('乙', 3),
        ('甲', 3),
      ]);
      log.add(ErrorKind.ai, '甲');
      expect(log.entries, hasLength(3), reason: '类别不同不合并');
      for (var i = 0; i < 400; i++) {
        log.add(ErrorKind.app, '第 $i 个');
      }
      expect(log.entries, hasLength(ErrorLog.limit));
      expect(log.entries.first.message, '第 399 个');
    });

    test('密钥、网址参数和正在解析的原文都不留', () {
      final log = ErrorLog()..hide(['my-secret-value']);
      log
        ..add(
          ErrorKind.ai,
          'my-secret-value 无效',
          detail:
              'Authorization: Bearer abc.def-123\nsk-proj_1234567890\n'
              'https://user:pw@api.test/v1/chat?key=zzz111&x=1 失败',
        )
        ..report(
          ErrorKind.app,
          const FormatException('不是 JSON', '我的聊天内容', 2),
          StackTrace.current,
        );
      final text = jsonEncode([for (final e in log.entries) e.toJson()]);
      for (final leak in [
        'my-secret-value',
        'abc.def-123',
        '1234567890',
        'user:pw',
        'zzz111',
        '我的聊天内容',
      ]) {
        expect(text, isNot(contains(leak)));
      }
      expect(text, contains('api.test/v1/chat'));
      expect(text, contains('不是 JSON'));
    });

    test('重开后还在，打开前发生的也存下来，文件坏了从头记', () async {
      final dir = await Directory.systemTemp.createTemp('guga-log');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/error-log.json');
      Future<void> saved(String text) async {
        for (var i = 0; i < 100; i++) {
          if (await file.exists() &&
              (await file.readAsString()).contains(text)) {
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        fail('没有写入：$text');
      }

      final first = ErrorLog()..add(ErrorKind.app, '启动时出错');
      await first.open(file);
      await saved('启动时出错');
      first.add(ErrorKind.watch, '手表不在旁边', detail: '细节');
      await saved('手表不在旁边');

      final second = ErrorLog();
      await second.open(file);
      expect(second.entries.map((e) => (e.kind, e.message, e.detail)), [
        (ErrorKind.watch, '手表不在旁边', '细节'),
        (ErrorKind.app, '启动时出错', ''),
      ]);

      await file.writeAsString('{"entries":[');
      final third = ErrorLog();
      await third.open(file);
      expect(third.entries, isEmpty);
      third.add(ErrorKind.app, '新的');
      await saved('新的');
    });

    test('没有处理的程序错误会记下来，原有处理照常进行', () {
      final before = FlutterError.onError;
      final passed = <Object>[];
      FlutterError.onError = (d) => passed.add(d.exception);
      final log = ErrorLog()..capture();
      final installed = FlutterError.onError!;
      final errors = [
        FlutterErrorDetails(exception: StateError('坏了')),
        FlutterErrorDetails(exception: StateError('图片'), silent: true),
      ];
      errors.forEach(installed);
      FlutterError.onError = before;
      expect(passed, hasLength(2));
      expect(log.entries.single.message, contains('坏了'));
    });
  });

  group('AI', () {
    AgentRun failed(String tool, String error) => AgentRun('s')
      ..start()
      ..beginTool(tool)
      ..toolResult({'error': error})
      ..toolError('rejected')
      ..finishTool(null);

    test('改课表记完整原因，其他工具不记原文', () {
      final run = failed('change_schedule', '课表里没有「高数」，请核对。没有修改，可查询后改正再交。');
      expect(run.state.processSteps.single.reason, '课表里没有「高数」，请核对');
      expect(log.entries.single.message, '改课表：课表里没有「高数」，请核对');
      expect(log.entries.single.detail, contains('可查询后改正再交'));

      failed('web_search', '搜索「我的私事」超时');
      expect(log.entries.first.message, '搜索：网络超时');
      expect(jsonEncode(log.entries.first.toJson()), isNot(contains('私事')));
    });

    test('用户没有授权或自己取消不算错误', () {
      failed('read_context', '用户拒绝');
      AgentRun('s')
        ..start()
        ..beginTool('get_schedule')
        ..toolError('cancelled');
      expect(log.entries, isEmpty);
    });

    testWidgets('过程里直接写出没改成的原因', (t) async {
      const reason = '课表里第 13 周周四没有「信号」，请核对课程名和时间';
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RunProgress(
              AgentRunView(
                processSteps: [
                  ProcessStep.tool(
                    'change_schedule',
                    const {},
                  ).withResult(status: StepStatus.failed, reason: reason),
                ],
              ),
              open: true,
            ),
          ),
        ),
      );
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text(reason), findsOneWidget);
    });
  });

  group('手表', () {
    Object? Function(MethodCall)? answer;
    setUp(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            schedulePlatform,
            (call) async => answer!(call),
          ),
    );
    TestWidgetsFlutterBinding.ensureInitialized();

    test('后台同步的失败读状态时补记一次，清空后不再收回来', () async {
      final at = DateTime.now().add(const Duration(seconds: 1));
      answer = (_) => {'error': '手表不在旁边', 'errorAt': at.millisecondsSinceEpoch};
      await watchCall<Object>('watchState');
      await watchCall<Object>('watchState');
      expect(log.entries.single.message, '手表不在旁边');
      expect(log.entries.single.count, 1);
      expect(
        log.entries.single.at.millisecondsSinceEpoch,
        at.millisecondsSinceEpoch,
      );
      answer = (_) => {'error': '手表不在旁边', 'errorAt': 1000};
      log.clear();
      await watchCall<Object>('watchState');
      expect(log.entries, isEmpty);
    });

    test('连接失败会记，数字输错不记', () async {
      answer = (_) => throw PlatformException(code: 'watch', message: '没有找到手表');
      await expectLater(watchCall<String>('watchFind'), throwsException);
      answer = (_) =>
          throw PlatformException(code: 'watch_code', message: '数字不对');
      await expectLater(watchCall<void>('watchPair', '1234'), throwsException);
      expect(log.entries.single.message, '没有找到手表');
    });
  });

  testWidgets('页面：筛选、看详情、复制、清空，窄屏放得下', (t) async {
    t.view.physicalSize = const Size(320, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    String? copied;
    t.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(schedulePlatform, (_) async => null)
      ..setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
    log
      ..add(ErrorKind.ai, '改课表：课表里第 13 周周四没有「信号」', detail: '完整原因在这里')
      ..add(ErrorKind.watch, '手表不在旁边');
    await t.pumpWidget(const MaterialApp(home: ErrorLogPage()));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.text('手表不在旁边'), findsOneWidget);

    await t.tap(find.text('AI'));
    await t.pumpAndSettle();
    expect(find.text('手表不在旁边'), findsNothing);
    await t.tap(find.byTooltip('复制'));
    await t.pump();
    expect(copied, allOf(contains('完整原因在这里'), isNot(contains('手表不在旁边'))));
    await t.pump(const Duration(seconds: 5));

    await t.tap(find.textContaining('改课表'));
    await t.pumpAndSettle();
    expect(find.textContaining('完整原因在这里'), findsOneWidget);
    Navigator.pop(t.element(find.textContaining('完整原因在这里')));
    await t.pumpAndSettle();

    await t.tap(find.byTooltip('清空'));
    await t.pumpAndSettle();
    await t.tap(find.text('清空'));
    await t.pumpAndSettle();
    expect(find.text('没有错误记录'), findsOneWidget);
    expect(log.entries, isEmpty);
  });
}
