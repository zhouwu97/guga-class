import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/about_page.dart';
import 'package:guga_schedule/accent.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/mcp/mcp.dart';
import 'package:guga_schedule/features/ai/model_picker.dart';
import 'package:guga_schedule/features/ai/task_settings.dart';
import 'package:guga_schedule/ui.dart';

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  void screen(WidgetTester t, Size size) {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
  }

  Future<List<TaskLimits?>> openLimits(
    WidgetTester t, [
    TaskLimits initial = const TaskLimits(),
    VoidCallback? onWindowRechecked,
  ]) async {
    final results = <TaskLimits?>[];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => results.add(
                await Navigator.push<TaskLimits>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => TaskSettingsPage(
                      initial: initial,
                      model: 'example-model',
                      window: 128000,
                      onWindowRechecked: onWindowRechecked,
                    ),
                  ),
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('打开'));
    await t.pumpAndSettle();
    return results;
  }

  Finder field(String key) => find.descendant(
    of: find.byKey(ValueKey('budget-$key')),
    matching: find.byType(TextField),
  );

  testWidgets('任务预算校验每一行，改对后保存，留空表示不设限', (t) async {
    screen(t, const Size(393, 1200));
    final results = await openLimits(
      t,
      const TaskLimits(input: 500, recovery: true),
    );
    expect(t.widget<TextField>(field('input')).controller!.text, '500');
    expect(t.widget<TextField>(field('output')).controller!.text, isEmpty);
    await t.enterText(field('window'), '12');
    await t.enterText(field('output'), '1.5');
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(find.text('请输入 1024 至 10000000'), findsWidgets);
    expect(find.text('请填写有效非负数'), findsOneWidget);
    expect(results, isEmpty);
    await t.enterText(field('window'), '64000');
    await t.enterText(field('output'), '');
    await t.enterText(field('cost'), '2');
    await t.pumpAndSettle();
    expect(find.text('请填写有效非负数'), findsNothing);
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(find.text('请同时填写输入和输出单价'), findsOneWidget);
    expect(results, isEmpty);
    await t.enterText(field('inputPrice'), '0.5');
    await t.enterText(field('outputPrice'), '1.5');
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(results.single!.toJson(), {
      'input': 500,
      'output': 0,
      'window': 64000,
      'cost': 2.0,
      'inputPrice': .5,
      'outputPrice': 1.5,
      'recovery': true,
    });
  });

  testWidgets('只改预算不撤销窗口反馈，主动重填同一容量且保存成功才重新核对', (t) async {
    screen(t, const Size(393, 1200));
    const initial = TaskLimits(window: 200000);
    var checks = 0;
    final first = await openLimits(t, initial, () => checks++);
    await t.enterText(field('input'), '16000');
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(first.single!.input, 16000);
    expect(checks, 0);
    final second = await openLimits(t, initial, () => checks++);
    await t.enterText(field('window'), '20');
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(second, isEmpty);
    expect(checks, 0);
    await t.enterText(field('window'), '200000');
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(second.single!.window, 200000);
    expect(checks, 1);
  });

  testWidgets('两个页面在窄屏、深色和大字号下不溢出，返回键可用', (t) async {
    screen(t, const Size(320, 640));
    for (final brightness in Brightness.values) {
      for (final page in [
        const McpSettingsPage(modelHost: 'https://chat.example.org'),
        const TaskSettingsPage(
          initial: TaskLimits(),
          model: 'provider/a-very-long-model-name-for-narrow-screens',
          window: 128000,
          feedbackWindow: 8192,
        ),
      ]) {
        final nav = GlobalKey<NavigatorState>();
        await t.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            navigatorKey: nav,
            theme: GugaAccent.parse(null).theme(brightness),
            builder: (context, child) => MediaQuery.withClampedTextScaling(
              minScaleFactor: 1.6,
              maxScaleFactor: 1.6,
              child: child!,
            ),
            home: const SizedBox(),
          ),
        );
        nav.currentState!.push(MaterialPageRoute(builder: (_) => page));
        await t.pumpAndSettle();
        expect(find.byType(IosGroupedPage), findsOneWidget);
        if (page is TaskSettingsPage) {
          expect(find.textContaining('当前实际生效窗口 8192'), findsOneWidget);
          expect(find.textContaining('接口反馈 8192'), findsOneWidget);
        }
        await t.drag(find.byType(Scrollable).first, const Offset(0, -900));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        await t.tap(find.byTooltip('返回'));
        await t.pumpAndSettle();
        expect(find.byType(IosGroupedPage), findsNothing);
      }
    }
  });

  testWidgets('关于页在 320 宽的窄屏放得下两个按钮', (t) async {
    screen(t, const Size(320, 640));
    await t.pumpWidget(
      MaterialApp(
        theme: GugaAccent.parse(null).theme(Brightness.light),
        home: AboutPage(licenses: () async {}),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('GitHub'), findsOneWidget);
    expect(t.getBottomRight(find.text('GitHub')).dx, lessThan(304));
    expect(t.takeException(), isNull);
  });

  testWidgets('去掉前缀后重名的模型显示全名，选中返回原始编号', (t) async {
    screen(t, const Size(393, 900));
    String? picked;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => IosTextButton(
            '选择',
            onPressed: () async => picked = await showModelPicker(
              context,
              'alpha/nova-2',
              ['alpha/nova-2', 'beta/nova-2', 'beta/quartz-1'],
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('选择'));
    await t.pumpAndSettle();
    expect(find.textContaining('alpha/nova-2'), findsOneWidget);
    if (find.text('beta/nova-2').evaluate().isEmpty) {
      await t.tap(find.textContaining('更多模型（'));
      await t.pumpAndSettle();
    }
    await t.tap(find.text('beta/nova-2'));
    await t.pumpAndSettle();
    expect(picked, 'beta/nova-2');
  }, skip: !aiBuiltinEnabled);
}
