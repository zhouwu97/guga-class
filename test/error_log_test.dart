import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/error_log.dart';
import 'package:guga_schedule/error_log_page.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/process_step.dart';
import 'package:guga_schedule/features/ai/run_progress.dart';
import 'package:guga_schedule/platform/projection.dart';
import 'package:guga_schedule/platform/watch_sync.dart';

// Windows 下读取目标文件也会阻止替换。只观察临时文件，写入和改名仍走真实文件系统。
class _LogTempFile extends Fake implements File {
  _LogTempFile(this.file);
  final File file;
  final saved = Completer<File>();

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    try {
      return await file.writeAsString(
        contents,
        mode: mode,
        encoding: encoding,
        flush: flush,
      );
    } catch (error, stack) {
      saved.completeError(error, stack);
      rethrow;
    }
  }

  @override
  Future<File> rename(String newPath) {
    final result = file.rename(newPath);
    saved.complete(result);
    return result;
  }
}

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
      Future<void> save(String text, FutureOr<void> Function() write) async {
        final temp = _LogTempFile(File('${file.path}.tmp'));
        final parent = Zone.current;
        final saved = temp.saved.future.timeout(const Duration(seconds: 2));
        await IOOverrides.runZoned(
          write,
          createFile: (path) =>
              path == temp.file.path ? temp : parent.run(() => File(path)),
        );
        await saved;
        expect(await file.readAsString(), contains(text));
      }

      final first = ErrorLog()..add(ErrorKind.app, '启动时出错');
      await save('启动时出错', () => first.open(file));
      await save(
        '手表不在旁边',
        () => first.add(
          ErrorKind.watch,
          '手表不在旁边',
          title: '手表同步没成功',
          detail: '细节',
        ),
      );

      final second = ErrorLog();
      await second.open(file);
      expect(second.entries.map((e) => (e.title, e.message, e.detail)), [
        ('手表同步没成功', '手表不在旁边', '细节'),
        ('程序出错', '启动时出错', ''),
      ]);
      expect(second.entries.map((e) => e.version).toSet(), {ErrorLog.version});
      // 上一版存下的没有标题和版本，也读得出来。
      final old = ErrorEntry.read({
        'at': 1,
        'kind': 'update',
        'message': '旧的',
      })!;
      expect((old.title, old.version), ('更新没成功', ''));

      await file.writeAsString('{"entries":[');
      final third = ErrorLog();
      await third.open(file);
      expect(third.entries, isEmpty);
      await save('新的', () => third.add(ErrorKind.app, '新的'));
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

    test('常见的异常写成看得懂的原因，原来的说明留在详情里', () {
      final log = ErrorLog();
      for (final (error, reason) in [
        (const SocketException('Failed host lookup'), '网络连不上'),
        (TimeoutException('x'), '等待超时'),
        (const HandshakeException('CERT'), '无法建立安全连接'),
        (const HttpException('HTTP 503'), contains('HTTP 503')),
        (StateError('别的'), contains('别的')),
      ]) {
        log.report(ErrorKind.update, error, null, title: '检查新版本没成功');
        expect(log.entries.first.message, reason);
        expect(log.entries.first.title, '检查新版本没成功');
      }
      expect(
        log.entries.map((e) => e.detail).join(),
        contains('Failed host lookup'),
      );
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
      expect(log.entries.single.title, '改课表没成功');
      expect(log.entries.single.message, '课表里没有「高数」，请核对');
      expect(log.entries.single.detail, contains('可查询后改正再交'));

      failed('web_search', '搜索「我的私事」超时');
      expect(log.entries.first.title, '搜索没成功');
      expect(log.entries.first.message, '网络超时');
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
      expect(log.entries.single.title, '手表同步没成功');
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
      expect(log.entries.single.title, '连接手表没成功');
      expect(log.entries.single.message, '没有找到手表');
    });
  });

  group('页面', () {
    String? copied;
    Future<void> show(
      WidgetTester t, {
      Size size = const Size(390, 844),
      double text = 1,
      Brightness brightness = Brightness.light,
    }) async {
      copied = null;
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      t.platformDispatcher.textScaleFactorTestValue = text;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      t.binding.defaultBinaryMessenger
        ..setMockMethodCallHandler(schedulePlatform, (_) async => null)
        ..setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        });
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: const ErrorLogPage(),
        ),
      );
      await t.pumpAndSettle();
    }

    Future<void> tap(WidgetTester t, String key) async {
      await t.tap(find.byKey(ValueKey('guga-log-$key')));
      await t.pumpAndSettle();
    }

    void sample() => log
      ..add(
        ErrorKind.ai,
        '课表里第 13 周周四没有「信号」，请核对课程名和时间',
        title: '改课表没成功',
        detail: '完整原因在这里',
      )
      ..add(ErrorKind.app, 'A RenderFlex overflowed', title: '界面显示出错')
      ..add(ErrorKind.app, 'A RenderFlex overflowed', title: '界面显示出错')
      ..add(ErrorKind.watch, '手表不在旁边', title: '手表同步没成功');

    testWidgets('最近一次放大，其余按时间线排，次数算得对', (t) async {
      sample();
      await show(t);
      expect(find.text('今天 4 次没成功'), findsOneWidget);
      expect(find.textContaining('最近一次 · '), findsOneWidget);
      expect(find.textContaining('还有 3 次'), findsOneWidget);
      expect(find.text('2 次'), findsOneWidget);
      final y = [
        for (final title in ['手表同步没成功', '界面显示出错', '改课表没成功'])
          t.getTopLeft(find.text(title)).dy,
      ];
      expect(y, [...y]..sort());
    });

    testWidgets('按类别筛选，没有的类别显示空页面，还能切回来', (t) async {
      sample();
      await show(t);
      await tap(t, 'ai');
      expect(find.text('手表同步没成功'), findsNothing);
      expect(find.text('改课表没成功'), findsOneWidget);
      await tap(t, 'update');
      expect(find.text('没有错误记录'), findsOneWidget);
      expect(find.text('「更新」类没有错误。'), findsOneWidget);
      expect(find.byKey(const ValueKey('guga-log-share')), findsNothing);
      await tap(t, 'all');
      expect(find.text('手表同步没成功'), findsOneWidget);
    });

    testWidgets('详情写全原因、版本和给开发者看的，复制只复制这一条', (t) async {
      sample();
      await show(t);
      await t.tap(find.text('改课表没成功'));
      await t.pumpAndSettle();
      expect(find.text('完整原因在这里'), findsOneWidget);
      expect(find.text(ErrorLog.version), findsOneWidget);
      await t.tap(find.text('复制'));
      await t.pump();
      expect(
        copied,
        allOf(
          contains('改课表没成功：课表里第 13 周'),
          contains('完整原因在这里'),
          isNot(contains('手表不在旁边')),
        ),
      );
      expect(find.text('已复制'), findsOneWidget);
      await t.pump(const Duration(seconds: 2));
      expect(find.text('复制'), findsOneWidget);
    });

    testWidgets('菜单复制全部；清空前先问，清空后只剩返回', (t) async {
      sample();
      await show(t);
      await tap(t, '更多');
      await t.tap(find.text('复制全部'));
      await t.pump(const Duration(milliseconds: 400));
      expect(copied, allOf(contains('完整原因在这里'), contains('手表不在旁边')));
      await t.pumpAndSettle(const Duration(seconds: 3));

      await tap(t, '更多');
      await t.tap(find.text('清空日志'));
      await t.pumpAndSettle();
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      expect(log.entries, isNotEmpty);
      await tap(t, '更多');
      await t.tap(find.text('清空日志'));
      await t.pumpAndSettle();
      await t.tap(find.text('清空'));
      await t.pumpAndSettle();
      expect(log.entries, isEmpty);
      expect(find.text('没有错误记录'), findsOneWidget);
      expect(find.byKey(const ValueKey('guga-log-更多')), findsNothing);
      expect(find.byKey(const ValueKey('guga-log-返回')), findsOneWidget);
    });

    for (final (size, text) in const [
      (Size(320, 568), 1.0),
      (Size(320, 568), 2.0),
      (Size(844, 390), 1.3),
    ]) {
      testWidgets('${size.width.round()} 宽、$text 倍字号、300 条都放得下', (t) async {
        for (var i = 0; i < 300; i++) {
          log.add(
            ErrorKind.values[i % 4],
            '第 $i 个原因，写得长一些看会不会换行挤出去',
            title: '第 $i 件事没有做成功而且名字很长',
            detail: '细节 ' * 300,
          );
        }
        await show(t, size: size, text: text, brightness: Brightness.dark);
        expect(t.takeException(), isNull);
        // 只建看得见的几条，不把 300 条一次排完。
        expect(find.textContaining('件事没有做成功').evaluate().length, lessThan(20));
        await t.drag(find.byType(CustomScrollView), const Offset(0, -260));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        await t.tap(find.textContaining('件事没有做成功').hitTestable().first);
        await t.pumpAndSettle();
        expect(find.text('给开发者看的'), findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }
  });
}
