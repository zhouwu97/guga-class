import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/chat_timeline.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';

const _url = 'https://example.org/1.png';

Future<Uint8List> _png(WidgetTester t, int width, int height) async =>
    (await t.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(Colors.red, BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(width, height);
      picture.dispose();
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return png!.buffer.asUint8List();
    }))!;

Future<void> _decoded(WidgetTester t, {Finder? within}) async {
  final raw = find.byWidgetPredicate(
    (widget) => widget is RawImage && widget.image != null,
  );
  final target = within == null
      ? raw
      : find.descendant(of: within, matching: raw);
  for (var i = 0; i < 50; i++) {
    await t.pump();
    if (target.evaluate().isNotEmpty) return;
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
  }
  fail('图片未完成解码');
}

void main() {
  testWidgets('聊天图片滚出后再滚回首帧直接显示，离开聊天立即释放缩略图', (t) async {
    final bytes = await _png(t, 960, 540);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    var loads = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FigureThumbnailScope(
            session: 'chat',
            active: true,
            approved: (url) => url == _url,
            child: ChatTimeline(
              controller: scroll,
              padding: EdgeInsets.zero,
              count: 2,
              buildEntry: (_, i) => i == 0
                  ? GugaLangView(
                      '<image src="$_url" alt="校园"/>',
                      images: const {_url},
                      loadImage: (_) async {
                        loads++;
                        return bytes;
                      },
                    )
                  : const SizedBox(height: 3000),
            ),
          ),
        ),
      ),
    );
    await _decoded(t);
    final first = t.widget<RawImage>(find.byType(RawImage)).image!.clone();
    addTearDown(first.dispose);
    for (var i = 0; i < 3; i++) {
      scroll.jumpTo(1600);
      await t.pump();
      expect(find.byType(Image, skipOffstage: false), findsNothing);
      scroll.jumpTo(0);
      await t.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
        t.widget<RawImage>(find.byType(RawImage)).image!.isCloneOf(first),
        isTrue,
      );
      expect(find.bySemanticsLabel('校园'), findsOneWidget);
      expect(loads, 1);
    }
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump();
    expect(imageCache.currentSizeBytes, 0);
  });

  testWidgets('缩略图逐条查授权，临时对话、撤权、切会话和隐藏页面均不留图', (t) async {
    final bytes = await _png(t, 320, 180);
    var loads = 0;
    var active = true, approved = true;
    String? session = 'a';
    Future<void> draw({bool hidden = false, bool allowed = true}) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FigureThumbnailScope(
              session: session,
              active: active,
              approved: (_) => approved,
              child: hidden
                  ? const SizedBox()
                  : GugaLangView(
                      '<image src="$_url" alt="校园"/>',
                      images: allowed ? const {_url} : const {},
                      loadImage: (_) async {
                        loads++;
                        return bytes;
                      },
                    ),
            ),
          ),
        ),
      );
    }

    await draw();
    await _decoded(t);
    await draw(hidden: true);
    expect(imageCache.currentSizeBytes, greaterThan(0));
    await draw(allowed: false);
    expect(find.byType(Image), findsNothing);
    expect(find.text('校园'), findsOneWidget);
    expect(loads, 1);
    await draw(hidden: true);
    approved = false;
    await draw(hidden: true);
    expect(imageCache.currentSizeBytes, 0);
    approved = true;
    await draw();
    await _decoded(t);
    expect(loads, 2);
    approved = false;
    await draw(allowed: false);
    expect(find.byType(Image), findsNothing);
    expect(imageCache.currentSizeBytes, 0);
    approved = true;
    await draw();
    await _decoded(t);
    await draw(hidden: true);
    session = 'b';
    await draw();
    await _decoded(t);
    expect(loads, 4);
    active = false;
    await draw();
    expect(find.byType(Image), findsNothing);
    expect(imageCache.currentSizeBytes, 0);
    active = true;
    session = null;
    for (var i = 0; i < 2; i++) {
      await draw();
      await _decoded(t);
      await draw(hidden: true);
      expect(imageCache.currentSizeBytes, 0);
    }
    expect(loads, 6);
  });

  testWidgets('关闭放大图和全屏图解释放弹层，不逐出原消息的预览', (t) async {
    final bytes = await _png(t, 1600, 900);
    Future<void> draw(bool shown) => t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FigureThumbnailScope(
            session: 'chat',
            active: true,
            approved: (_) => true,
            child: shown
                ? GugaLangView(
                    '<image src="$_url" alt="校园"/>',
                    tools: true,
                    images: const {_url},
                    loadImage: (_) async => bytes,
                  )
                : const SizedBox(),
          ),
        ),
      ),
    );
    await draw(true);
    await _decoded(t);
    final before = imageCache.currentSizeBytes;
    await t.tap(find.byType(Image));
    await t.pump();
    await _decoded(t, within: find.byType(InteractiveViewer));
    await t.pumpAndSettle();
    expect(imageCache.currentSizeBytes, greaterThan(before));
    await t.tap(find.byType(InteractiveViewer));
    await t.pumpAndSettle();
    expect(imageCache.currentSizeBytes, before);
    await t.tap(find.byTooltip('全屏查看图解'));
    await t.pump();
    await _decoded(t, within: find.byType(InteractiveViewer));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('关闭'));
    await t.pumpAndSettle();
    await draw(false);
    await draw(true);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(RawImage), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    expect(imageCache.currentSizeBytes, 0);
  });

  testWidgets('同一张配图在轮播里重复出现时共享解码，滚出后不相互逐出', (t) async {
    final bytes = await _png(t, 320, 180);
    Future<void> draw(bool shown) => t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FigureThumbnailScope(
            session: 'chat',
            active: true,
            approved: (_) => true,
            child: shown
                ? GugaLangView(
                    '<carousel><image src="$_url" alt="正面"/><image src="$_url" alt="对比"/></carousel>',
                    images: const {_url},
                    loadImage: (_) async => bytes,
                  )
                : const SizedBox(),
          ),
        ),
      ),
    );
    await draw(true);
    await _decoded(t);
    final images = t.widgetList<RawImage>(find.byType(RawImage)).toList();
    expect(images, hasLength(2));
    expect(images.first.image!.isCloneOf(images.last.image!), isTrue);
    await draw(false);
    expect(imageCache.currentSizeBytes, 320 * 180 * 4);
    await draw(true);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(RawImage), findsNWidgets(2));
    await t.pumpWidget(const SizedBox());
    expect(imageCache.currentSizeBytes, 0);
  });

  testWidgets('多张缩略图按最近显示淘汰，数量和总像素都有限制', (t) async {
    final small = await _png(t, 200, 200);
    final large = await _png(t, 1000, 1200);
    final requests = <int>[];
    Future<void> visit(int id) async {
      final url = 'https://example.org/$id.png';
      Future<void> draw(Widget child) => t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FigureThumbnailScope(
              active: true,
              session: 'chat',
              approved: (_) => true,
              child: child,
            ),
          ),
        ),
      );
      await draw(
        GugaLangView(
          '<image src="$url" alt="图$id"/>',
          images: {url},
          loadImage: (_) async {
            requests.add(id);
            return Uint8List.fromList(id >= 10 ? large : small);
          },
        ),
      );
      await _decoded(t);
      await draw(const SizedBox());
      expect(imageCache.currentSize, lessThanOrEqualTo(4));
      expect(imageCache.currentSizeBytes, lessThanOrEqualTo(2000000 * 4));
    }

    for (final n in [1, 2, 3, 4, 1, 5, 1, 2]) {
      await visit(n);
    }
    expect(requests, [1, 2, 3, 4, 5, 2]);
    await visit(10);
    await visit(11);
    await visit(11);
    await visit(10);
    expect(requests.skip(6), [10, 11, 10]);
    await t.pumpWidget(const SizedBox());
    expect(imageCache.currentSizeBytes, 0);
  });
}
