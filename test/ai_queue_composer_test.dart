import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/chat_queue.dart';
import 'package:guga_schedule/features/ai/queue_composer.dart';

import '../tool/lang_capture.dart' show loadFonts, savePreview;

const _shots = bool.fromEnvironment('GUGA_CARD_SHOTS');
const _labels = ['周三晚上留空', '加两道例题', '把公式单独列出来'];

Future<void> _tap(WidgetTester t, String text) async {
  await t.pumpAndSettle();
  final target = find.text(text);
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  expect(target.hitTestable(), findsOneWidget);
  await t.tap(target);
  await t.pumpAndSettle();
}

void main() {
  if (_shots) {
    setUpAll(() async {
      await loadFonts();
      await Directory('build/ask-queue').create(recursive: true);
    });
  }
  late ChatQueue queue;
  late List<String> events;
  setUp(() {
    queue = ChatQueue(sessionId: '原会话', term: '学期', incognito: false);
    events = [];
  });
  void fill() {
    for (final text in _labels) {
      queue.enqueue(text);
    }
  }

  Future<void> show(
    WidgetTester t, {
    Brightness mode = Brightness.light,
    double scale = 1,
    bool waiting = false,
    GlobalKey? shot,
  }) async {
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          brightness: mode,
          fontFamily: _shots ? 'PreviewCJK' : null,
        ),
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(
              textScaler: TextScaler.linear(scale),
              disableAnimations: scale > 1,
            ),
            child: Align(
              alignment: Alignment.topCenter,
              child: RepaintBoundary(
                key: shot,
                child: Material(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: QueueComposer(
                      items: queue.items,
                      paused: queue.paused,
                      waitingForCard: waiting,
                      onEdit: (item, text) {
                        if (text == '不合法') return '请修改后再保存';
                        events.add('改 ${item.id} $text');
                        return queue.edit(item, text) == null ? '已开始发送' : null;
                      },
                      onEditingChanged: (item, editing) =>
                          events.add('编辑 ${item.id} $editing'),
                      onWithdraw: (item) => events.add('撤 ${item.id}'),
                      onSendNow: (item) => events.add('发 ${item.id}'),
                      onResume: () => events.add('继续'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('空队列不占位，单条直达，等待卡片有提示，立即发送不弹确认', (t) async {
    await show(t);
    expect(t.getSize(find.byType(QueueComposer)).height, 0);
    final item = queue.enqueue(_labels.first)!;
    await show(t, waiting: true);
    expect(find.text('等你先处理上面的卡片'), findsOneWidget);
    await _tap(t, '立即发送');
    expect(events, ['发 ${item.id}']);
    expect(queue.items.single, item);
    await _tap(t, '撤回');
    expect(events.last, '撤 ${item.id}');
    await show(t);
    expect(find.text('等你先处理上面的卡片'), findsNothing);
    expect(find.text('回复后发送'), findsOneWidget);
  });

  testWidgets('点行原位展开，操作绑定条目，切到另一行不会误发旧条目', (t) async {
    fill();
    await show(t);
    expect(find.text('已排满'), findsOneWidget);
    expect(find.text('暂停排队'), findsNothing);
    expect(find.text('修改'), findsNothing);
    await _tap(t, _labels[1]);
    expect(
      t.getTopLeft(find.text('撤回')).dy,
      greaterThan(t.getBottomLeft(find.text(_labels[1])).dy),
    );
    expect(
      t.getBottomLeft(find.text('立即发送')).dy,
      lessThan(t.getTopLeft(find.text(_labels[2])).dy),
    );
    await _tap(t, '立即发送');
    expect(events.single, '发 ${queue.items[1].id}');
    await _tap(t, _labels.first);
    await _tap(t, '撤回');
    expect(events.last, '撤 ${queue.items.first.id}');
    await _tap(t, _labels.first);
    expect(find.text('撤回'), findsNothing);
  });

  testWidgets('行内改字可取消，保存错误保留输入，其他行变化不影响正在改的条目', (t) async {
    fill();
    final second = queue.items[1];
    await show(t);
    await _tap(t, second.text);
    await _tap(t, '修改');
    expect(events.single, '编辑 ${second.id} true');
    final field = find.byType(TextField);
    await t.enterText(field, '不合法');
    await _tap(t, '保存修改');
    expect(find.text('请修改后再保存'), findsOneWidget);
    await _tap(t, '取消');
    expect(events.last, '编辑 ${second.id} false');
    expect(queue.items[1].text, second.text);
    await _tap(t, '修改');
    await t.enterText(field, '加两道关于导数的例题');
    queue.withdraw(queue.items.first);
    await show(t);
    expect(find.text('加两道关于导数的例题'), findsOneWidget);
    await _tap(t, '保存修改');
    expect(events.last, '编辑 ${second.id} false');
    expect(queue.items.first.id, second.id);
    expect(queue.items.first.text, '加两道关于导数的例题');
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('会话换掉就收起旧编辑，重复编号也不能带出原草稿', (t) async {
    final old = queue.enqueue('原文')!;
    await show(t);
    await _tap(t, '修改');
    await t.enterText(find.byType(TextField), '没有保存的草稿');
    queue = ChatQueue(sessionId: '新会话', term: '学期', incognito: false)
      ..enqueue('新文字', id: old.id);
    await show(t);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('新文字'), findsOneWidget);
    expect(find.text('没有保存的草稿'), findsNothing);
    expect(events.where((s) => s.startsWith('改 ')), isEmpty);
  });

  for (final height in [148.0, 248.0]) {
    testWidgets('排满暂停 · 320 大字，高 $height 时滚动条目不移动标题和继续按钮', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(320, height);
      addTearDown(t.view.reset);
      for (final s in _labels) {
        queue.enqueue(s * 6);
      }
      queue.pause();
      await show(t, scale: 1.6);
      final title = find.text('已暂停'), button = find.text('继续排队');
      final before = t.getRect(button), top = t.getRect(title);
      expect(button.hitTestable(), findsOneWidget);
      final list = find.byType(SingleChildScrollView);
      final first = find.text(_labels.first * 6);
      final start = t.getTopLeft(first);
      await t.drag(list, const Offset(0, -180));
      await t.pumpAndSettle();
      expect(t.getTopLeft(first).dy, lessThan(start.dy));
      expect(t.getRect(button), before);
      expect(t.getRect(title), top);
      await t.tap(button);
      expect(events, ['继续']);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('暂停后单条与多条都只手动继续，发送中和结果不明不提供重发', (t) async {
    fill();
    queue.pause();
    await show(t);
    await _tap(t, '继续排队');
    expect(queue.paused, isTrue);
    queue.withdraw(queue.items.last);
    queue.withdraw(queue.items.last);
    await show(t);
    await _tap(t, '继续排队');
    expect(events, ['继续', '继续']);
    expect(find.text('立即发送'), findsNothing);
    queue.resume();
    final claim = queue.claim()!;
    await show(t);
    expect(find.text('正在发送'), findsOneWidget);
    expect(find.text('撤回'), findsNothing);
    queue.markUncertain(claim);
    await show(t);
    expect(find.textContaining('可能已发送'), findsOneWidget);
    expect(find.text('继续排队'), findsNothing);
    expect(find.text('立即发送'), findsNothing);
    await _tap(t, '取回草稿');
    expect(events.last, '撤 ${claim.id}');
  });

  for (final mode in Brightness.values) {
    testWidgets('${mode.name} · 320 大字长文字、原位展开、滚动和编辑', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 550);
      addTearDown(t.view.reset);
      final key = GlobalKey();
      fill();
      Future<void> narrow() => show(t, mode: mode, scale: 1.6, shot: key);
      await narrow();
      await _tap(t, _labels[1]);
      if (_shots) {
        await savePreview(
          t,
          key,
          File('build/ask-queue/queue-${mode.name}.png'),
        );
      }
      await _tap(t, '修改');
      await t.enterText(find.byType(TextField), '很长的修改内容' * 30);
      await _tap(t, '保存修改');
      await narrow();
      await _tap(t, _labels[2]);
      await _tap(t, '立即发送');
      expect(events.last, '发 ${queue.items.last.id}');
      expect(t.takeException(), isNull);
    });
    testWidgets('${mode.name} · 390 等待确认和处理后的暂停状态', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 650);
      addTearDown(t.view.reset);
      final key = GlobalKey();
      queue.enqueue('再看下周五的安排');
      await show(t, waiting: true, mode: mode, shot: key);
      if (_shots) {
        await savePreview(
          t,
          key,
          File('build/ask-queue/wait-${mode.name}.png'),
        );
      }
      queue.pause();
      await show(t, mode: mode, shot: key);
      expect(find.text('已暂停'), findsOneWidget);
      await _tap(t, '继续排队');
      expect(events.single, '继续');
    });
  }
}
