import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';
import 'package:html/parser.dart' as html;

void main() {
  test('测高仍使用隔离的 srcdoc，源码不能结束 iframe，完整预览不测高', () {
    const raw = '</iframe><script>top.location="https://example.org"</script>';
    for (final inline in [true, false]) {
      final document = previewDocument(raw, measure: inline);
      expect(document, contains('sandbox="allow-scripts"'));
      expect(document, isNot(contains('allow-same-origin')));
      expect(document, contains('connect-src'));
      expect(document, isNot(contains(raw)));
      expect('</iframe>'.allMatches(document), hasLength(1));
      expect(document.contains('guga-height:'), inline);
    }
  });

  test('测高端口先于页面脚本建立，伪造标题和普通高度消息只留在沙箱内', () {
    const forged =
        'document.title="guga-height:512";parent.postMessage({gugaHeight:511},"*")';
    final outer = html.parse(
      previewDocument('<script>$forged</script>', measure: true),
    );
    final frame = outer.querySelectorAll('iframe').single;
    expect(frame.attributes['sandbox'], 'allow-scripts');
    final inner = html.parse(frame.attributes['srcdoc']!);
    final scripts = inner.querySelectorAll('script');
    expect(scripts.first.text, contains('new MessageChannel()'));
    expect(scripts.last.text, forged);
    expect(
      inner.querySelector('meta[http-equiv]')!.attributes['content'],
      contains("connect-src 'none'"),
    );
    final relay = outer.querySelectorAll('script').single.text;
    expect(relay, isNot(contains('gugaHeight')));
    expect(relay, isNot(contains(forged)));
  });

  testWidgets('生成中不开网页，联网回复只展示源码，普通完成消息可打开全屏并返回', (t) async {
    const page = '```html\n<title>示例纸牌</title><p>测试</p>\n```';
    Future<void> show({bool streaming = false, bool network = false}) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Answer(
                page,
                uiLanguage: UiLanguage.v2,
                streaming: streaming,
                verifiedLinks: network ? const {} : null,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
    }

    await show(streaming: true);
    expect(find.byType(HtmlInline), findsNothing);
    expect(find.text('正在生成页面…'), findsOneWidget);
    await show(network: true);
    expect(find.byType(PageCard), findsNothing);
    expect(find.byType(CodeCard), findsOneWidget);
    await show();
    await t.tap(find.text('打开预览'));
    await t.pumpAndSettle();
    expect(find.byTooltip('导出 HTML 源文件'), findsOneWidget);
    await t.tap(find.byTooltip('关闭'));
    await t.pumpAndSettle();
    expect(find.byType(PageCard), findsOneWidget);
  });

  testWidgets('深色窄屏大字完整预览可横看、切源码和返回，长标题不挤出屏幕', (t) async {
    await t.binding.setSurfaceSize(const Size(320, 560));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final html = '<title>${'长标题' * 50}</title><p>内容</p>';
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.8)),
          child: child!,
        ),
        home: Scaffold(body: SingleChildScrollView(child: PageCard(html))),
      ),
    );
    await t.tap(find.text('打开预览'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    await t.binding.setSurfaceSize(const Size(560, 320));
    await t.pumpAndSettle();
    await t.tap(find.text('源码'));
    await t.pumpAndSettle();
    expect(find.byType(SelectableText), findsOneWidget);
    await t.tap(find.byTooltip('关闭'));
    await t.pumpAndSettle();
    expect(find.byType(PageCard), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('同条消息八个网页只创建视口内的实例，滚远释放并保留测得的高度', (t) async {
    final messenger = t.binding.defaultBinaryMessenger;
    final live = <int>{};
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') live.add(call.arguments['id'] as int);
      if (call.method == 'dispose') live.remove(call.arguments as int);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        null,
      ),
    );
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 540,
            child: ListView(
              controller: scroll,
              children: [
                Column(
                  children: [
                    for (var i = 0; i < 8; i++) HtmlInline('<p>第$i页</p>'),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(live, hasLength(2));
    final first = live.first;
    Future<void> send(int height) async {
      await messenger.handlePlatformMessage(
        'guga/html_preview/$first',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('height', height),
        ),
        (_) {},
      );
      await t.pumpAndSettle();
    }

    await send(180);
    expect(live, hasLength(3));
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await t.pumpAndSettle();
    expect(live, isNot(contains(first)));
    expect(live.length, inInclusiveRange(2, 3));
    await send(450);
    scroll.jumpTo(0);
    await t.pumpAndSettle();
    expect(t.getSize(find.byType(HtmlInline).first).height, 180);
    expect(live, hasLength(3));
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
    expect(live, isEmpty);
  });

  testWidgets('平台视图按实例收取高度，限制范围、抑制振荡，滚出后销毁并解除监听', (t) async {
    final messenger = t.binding.defaultBinaryMessenger;
    final created = <int>[], disposed = <int>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') {
        expect(call.arguments['viewType'], 'guga/html_preview');
        created.add(call.arguments['id'] as int);
      } else if (call.method == 'dispose') {
        disposed.add(call.arguments as int);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        null,
      ),
    );
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView.builder(
            controller: scroll,
            itemCount: 25,
            itemBuilder: (context, index) => index == 0
                ? const HtmlInline('<p>内容</p>')
                : const SizedBox(height: 200),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    Future<void> send(int id, Object value) async {
      final ByteData msg = const StandardMethodCodec().encodeMethodCall(
        MethodCall('height', value),
      );
      await messenger.handlePlatformMessage(
        'guga/html_preview/$id',
        msg,
        (_) {},
      );
      await t.pump();
    }

    double height() => t.getSize(find.byType(HtmlInline)).height;
    final id = created.single;
    expect(height(), 320);
    await send(id, '999');
    await send(id, -1);
    await send(id + 1, 250);
    expect(height(), 320);
    await send(id, 1);
    expect(height(), 160);
    await send(id, 800);
    expect(height(), 520);
    for (final n in [200, 520, 200, 520, 200]) {
      await send(id, n);
    }
    expect(height(), 520);
    await t.pump(const Duration(seconds: 1));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await send(id, 250);
    expect(height(), 250);
    expect(created, [id]);
    await t.drag(find.byType(HtmlInline), const Offset(120, -8));
    await t.pumpAndSettle();
    expect(scroll.offset, 0);
    await t.drag(find.byType(HtmlInline), const Offset(0, -80));
    await t.pumpAndSettle();
    expect(scroll.offset, greaterThan(0));
    scroll.jumpTo(2500);
    await t.pumpAndSettle();
    expect(disposed, contains(id));
    await send(id, 470);
    scroll.jumpTo(0);
    await t.pumpAndSettle();
    expect(created, hasLength(2));
    await send(id, 470);
    expect(height(), 320);
    await send(created.last, 370);
    expect(height(), 370);
    await t.pumpWidget(const SizedBox());
    expect(t.takeException(), isNull);
  });
}
