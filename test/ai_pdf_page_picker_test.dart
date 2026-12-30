import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/edition.dart';
import 'package:guga_schedule/features/ai/files/document.dart';
import 'package:guga_schedule/features/ai/files/pdf_page_picker.dart';
import 'package:guga_schedule/features/ai/files/pdf_preview.dart';

import 'ai_file_tools_test.dart' show pdf;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('guga/pdf_preview');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final jpeg = File('assets/branding/app-icon.jpg').readAsBytesSync();
  final batches = <List<int>>[];
  final singles = <int>[];
  final answers = <PdfPageSelection?>[];
  bool active = true;
  bool fail = false;
  bool oversized = false;
  bool detail = false;
  Completer<void>? hold;
  int pending = 0;

  setUp(() {
    batches.clear();
    singles.clear();
    answers.clear();
    active = true;
    fail = oversized = detail = false;
    hold = null;
    pending = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final pages = (call.arguments['pages'] as List).cast<int>();
      final edge = call.arguments['maxEdge'];
      expect(pending++, 0);
      if (edge == 260) {
        batches.add(pages);
      } else {
        expect(edge, 1600);
        singles.add(pages.single);
      }
      if (hold != null) await hold!.future;
      pending--;
      if (fail) return null;
      if (edge == 260 || detail) return [for (final _ in pages) jpeg];
      final frame = Uint8List(oversized ? 2100000 : 5);
      frame.setRange(0, 3, [255, 216, pages.single]);
      frame.setRange(frame.length - 2, frame.length, [255, 217]);
      return [frame];
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  Future<void> waitFor(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 150 && !done(); i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 12)),
      );
      await t.pump(const Duration(milliseconds: 30));
    }
    expect(done(), isTrue);
  }

  Future<void> settled(WidgetTester t) async {
    await t.pump();
    await waitFor(
      t,
      () => find.byType(CupertinoActivityIndicator).evaluate().isEmpty,
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  Future<void> open(
    WidgetTester t, {
    int count = 2,
    int limit = 2,
    bool empty = false,
    bool dark = false,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 640);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetViewInsets);
    final original = pdf(List.filled(count, 'ok'));
    final doc = SelectedDocument.restore({
      'unit': '页',
      'parts': [
        for (var page = 1; page <= count; page++)
          [
            page,
            empty || page == 2
                ? '  '
                : page == 47
                ? '图'
                : '正文' * 100,
          ],
      ],
    });
    await t.pumpWidget(
      MaterialApp(
        theme: dark ? ThemeData.dark() : ThemeData.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(dark ? 1.4 : 1)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => CupertinoButton(
            onPressed: () async => answers.add(
              await pickPdfPages(
                context,
                original: original,
                document: doc,
                active: () => active,
                limit: limit,
              ),
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    );
    await t.tap(find.text('打开'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    if (hold == null) await settled(t);
  }

  testWidgets('授权失效不弹窗，不把 PDF 交给阅读器', (t) async {
    active = false;
    await open(t);
    expect(answers, [null]);
    expect(batches, isEmpty);
  });

  if (!fullEdition) return;

  testWidgets('整份图文 · 64 页仍可选，65 页保留文字入口并提示合计上限', (t) async {
    await open(t, count: 64);
    await t.tap(find.text('整份图文 · 全 64 页'));
    await settled(t);
    expect(answers.single!.whole, isTrue);
    await open(t, count: 65);
    expect(find.textContaining('合计 65 页'), findsOneWidget);
    expect(find.text('整份图文 · 全 65 页'), findsNothing);
    await t.tap(find.text('只用文字'));
    await settled(t);
    expect(answers.last!.whole, isFalse);
    expect(answers.last!.images, isEmpty);
    expect(singles, isEmpty);
  });

  testWidgets('整份图文 · 长扫描件不选择文字，仍能手选并确认页图', (t) async {
    await open(t, count: 65, empty: true, dark: true);
    expect(find.textContaining('合计 65 页'), findsOneWidget);
    expect(find.text('整份图文 · 全 65 页'), findsNothing);
    expect(find.text('只用文字'), findsNothing);
    await t.tap(find.text('第 2 页'));
    await t.pump();
    await t.tap(find.text('加入 1 张页图'));
    await settled(t);
    expect(answers.single!.whole, isFalse);
    expect(answers.single!.images.keys, [2]);
    expect(singles, [2]);
  });

  testWidgets('整份图文 · 超长扫描件没有手选名额时可返回，不加入空附件', (t) async {
    await open(t, count: 65, empty: true, limit: 0);
    expect(find.text('只用文字'), findsNothing);
    expect(find.text('整份图文 · 全 65 页'), findsNothing);
    await t.tap(find.text('返回调整附件'));
    await settled(t);
    expect(answers, [null]);
    expect(singles, isEmpty);
  });

  testWidgets('整份图文 · 纯扫描件一次选择全部物理页，不预生成大图', (t) async {
    await open(t, count: 47, dark: true, empty: true);
    expect(find.text('只用文字'), findsNothing);
    final all = find.text('整份图文 · 全 47 页');
    expect(all.hitTestable(), findsOneWidget);
    await t.tap(all);
    await settled(t);
    expect(answers.single!.whole, isTrue);
    expect(answers.single!.images, isEmpty);
    expect(singles, isEmpty);
  });

  testWidgets('手机深色大字，47 页跳转、筛选、跨组改选，按原页码升序确认', (t) async {
    await open(t, count: 47, dark: true);
    expect(find.text('选择 PDF 页图'), findsOneWidget);
    expect(find.text('只用文字'), findsOneWidget);
    final whole = find.text('整份图文 · 全 47 页');
    expect(
      t.getCenter(whole).dy,
      greaterThan(t.getCenter(find.text('只用文字')).dy),
    );
    expect(batches.single.length, inInclusiveRange(6, 12));
    expect(singles, isEmpty);
    await t.enterText(find.byType(CupertinoTextField), '47');
    t.view.viewInsets = const FakeViewPadding(bottom: 300);
    await t.pumpAndSettle();
    await t.tap(find.text('跳转'));
    t.view.resetViewInsets();
    await settled(t);
    expect(find.text('第 47 页').hitTestable(), findsOneWidget);
    await t.tap(find.text('第 47 页'));
    await t.pump();
    expect(
      t.getCenter(find.text('加入 1 张页图')).dy,
      greaterThan(t.getCenter(whole).dy),
    );
    await t.tap(find.text('少字页'));
    await settled(t);
    expect(batches.last, [2, 47]);
    await t.tap(find.text('第 2 页'));
    await t.pump();
    expect(find.text('加入 2 张页图'), findsOneWidget);
    await t.tap(find.text('第 2 页'));
    await t.pump();
    expect(find.text('加入 1 张页图'), findsOneWidget);
    await t.tap(find.text('第 2 页'));
    await t.pump();
    await t.tap(find.text('加入 2 张页图'));
    await settled(t);
    expect(singles, [2, 47]);
    expect(answers.single!.whole, isFalse);
    expect(answers.single!.images.keys, [2, 47]);
    expect(answers.single!.images[47]![2], 47);
  });

  testWidgets('整份图文 · 不沿用手选列表、少字筛选或手选附件限额', (t) async {
    await open(t, count: 47, limit: 1, dark: true);
    await t.tap(find.text('少字页'));
    await settled(t);
    await t.tap(find.text('第 2 页'));
    await t.pump();
    expect(find.text('加入 1 张页图'), findsOneWidget);
    await t.tap(find.text('整份图文 · 全 47 页'));
    await settled(t);
    expect(answers.single!.whole, isTrue);
    expect(singles, isEmpty);
    await open(t, count: 2, limit: 0);
    await t.tap(find.text('第 1 页'));
    await t.pump();
    expect(find.textContaining('需要附件名额'), findsOneWidget);
    await t.tap(find.text('整份图文 · 全 2 页'));
    await settled(t);
    expect(answers.last!.whole, isTrue);
  });

  testWidgets('只用文字、取消与空文字行为不同，限制页图张数', (t) async {
    await open(t);
    await t.tap(find.text('只用文字'));
    await settled(t);
    expect(answers.single!.whole, isFalse);
    expect(answers.single!.images, isEmpty);
    await open(t, empty: true, limit: 1);
    expect(find.text('只用文字'), findsNothing);
    await t.tap(find.text('第 2 页'));
    await t.pump();
    await t.tap(find.text('第 1 页'));
    await t.pump();
    expect(find.text('加入 1 张页图'), findsOneWidget);
    await t.tap(find.text('取消'));
    await settled(t);
    expect(answers.last, isNull);
    expect(singles, isEmpty);
  });

  testWidgets('原页码校验、翻组和放大不自动勾选，系统返回只关闭放大层', (t) async {
    detail = true;
    await open(t, count: 47, dark: true);
    await t.enterText(find.byType(CupertinoTextField), '99');
    t.view.viewInsets = const FakeViewPadding(bottom: 480);
    await t.pumpAndSettle();
    await t.tap(find.text('跳转'));
    await t.pumpAndSettle();
    expect(find.textContaining('1 到 47'), findsOneWidget);
    expect(batches, hasLength(1));
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('下一组'));
    await settled(t);
    final page = batches.last.first;
    await t.tap(find.byTooltip('放大第 $page 页'));
    await settled(t);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(singles, [page]);
    await t.tap(find.text('选择第 $page 页'));
    await t.pump();
    await t.binding.handlePopRoute();
    await t.pump();
    await settled(t);
    expect(find.text('加入 1 张页图'), findsOneWidget);
    expect(find.text('第 $page 页').hitTestable(), findsOneWidget);
    expect(batches, hasLength(2), reason: '退出放大不重复请求原批次');
    await t.tap(find.byTooltip('上一组'));
    await settled(t);
    expect(batches.last.first, 1);
    await t.binding.handlePopRoute();
    await settled(t);
    expect(answers, [null]);
  });

  testWidgets('大图生成失败不静默漏页，重复确认只交付一次', (t) async {
    await open(t);
    await t.tap(find.text('第 2 页'));
    await t.pump();
    fail = true;
    await t.tap(find.text('加入 1 张页图'));
    await settled(t);
    expect(answers, isEmpty);
    expect(find.textContaining('第 2 页生成失败'), findsOneWidget);
    fail = false;
    await t.tap(find.text('加入 1 张页图'));
    await t.tap(find.text('加入 1 张页图'));
    await settled(t);
    expect(singles, [2, 2]);
    expect(answers.single!.images.keys, [2]);
  });

  testWidgets('批量失败可重试，合计超过 4 MiB 不交付，减少页数后可确认', (t) async {
    fail = true;
    await open(t);
    fail = false;
    await t.tap(find.text('重试'));
    await settled(t);
    oversized = true;
    for (final page in [1, 2]) {
      await t.tap(find.text('第 $page 页'));
      await t.pump();
    }
    await t.tap(find.text('加入 2 张页图'));
    await settled(t);
    expect(answers, isEmpty);
    expect(find.textContaining('4 MB'), findsOneWidget);
    await t.tap(find.text('第 2 页'));
    await t.pump();
    await t.tap(find.text('加入 1 张页图'));
    await settled(t);
    expect(answers.single!.images.keys, [1]);
  });

  testWidgets('确认途中切到其他页面，不关闭新页面或自动加入文件', (t) async {
    await open(t);
    await t.tap(find.text('第 1 页'));
    await t.pump();
    hold = Completer<void>();
    await t.tap(find.text('加入 1 张页图'));
    await waitFor(t, () => singles.isNotEmpty);
    final nav = t.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      nav.push<void>(
        CupertinoPageRoute(builder: (_) => const Center(child: Text('其他页面'))),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    hold!.complete();
    await waitFor(t, () => answers.isNotEmpty);
    await settled(t);
    expect(find.text('其他页面'), findsOneWidget);
    expect(answers, [null]);
  });

  testWidgets('快速跳转只渲染最新目标，失效时取消并丢弃迟到的结果', (t) async {
    hold = Completer<void>();
    await open(t, count: 47);
    await waitFor(t, () => batches.isNotEmpty);
    for (final page in [12, 47]) {
      await t.enterText(find.byType(CupertinoTextField), '$page');
      await t.tap(find.text('跳转'));
      await t.pump();
    }
    hold!.complete();
    hold = null;
    await settled(t);
    expect(batches, hasLength(2));
    expect(batches.last, contains(47));
    await t.tap(find.text('第 47 页'));
    await t.pump();
    hold = Completer<void>();
    await t.tap(find.text('加入 1 张页图'));
    await t.pump();
    await waitFor(t, () => singles.isNotEmpty);
    active = false;
    await t.pump(const Duration(milliseconds: 400));
    hold!.complete();
    await settled(t);
    expect(answers, [null]);
  });
}
