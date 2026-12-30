part of 'ai_lesson_test.dart';

void _pdfConsentFlows() {
  const draft = '核对附件的页码';
  const first = '第一页示例';
  const last = '第二页说明';
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);

  Finder bubbleScope(String label) =>
      find.descendant(of: find.byType(UserMessage), matching: find.text(label));

  Future<_ChatFlow> open(WidgetTester t, {bool dark = false}) async {
    final f = _ChatFlow(t, [_Response(200), _Response(200)], chat: _Chat());
    await f.start();
    if (dark) {
      _size(t, const Size(320, 600));
      final page = t.widget<AssistantPage>(find.byType(AssistantPage));
      await t.pumpWidget(
        _app(IosTheme(data: ThemeData.dark(), child: page), scale: 1.3),
      );
      await t.pumpAndSettle();
    }
    final source = File('test/fixtures/pdf_access/copy.pdf');
    FilePicker.platform = _TablePicker(
      PlatformFile(
        name: '资料.pdf',
        path: source.path,
        size: source.lengthSync(),
      ),
    );
    await t.tap(find.byTooltip('添加附件').first);
    await t.pumpAndSettle();
    await f.tap('文件');
    await f.until(() => find.byType(ComposerAttachments).evaluate().isNotEmpty);
    await f.send(draft);
    expect(f.client.requests, isEmpty);
    expect(find.text('发送本轮附件？'), findsOneWidget);
    expect(find.text('发送全部正文'), findsOneWidget);
    expect(find.text('按需读取'), findsOneWidget);
    expect(find.text('继续'), findsNothing);
    final dialog = find.byType(CupertinoAlertDialog);
    expect(
      Theme.of(t.element(dialog)).brightness,
      dark ? Brightness.dark : Brightness.light,
    );
    for (final s in ['example.org', '文字层', '原件', '分批', '额外请求']) {
      expect(find.textContaining(s), findsOneWidget);
    }
    expect(t.takeException(), isNull);
    return f;
  }

  for (final full in [true, false]) {
    final action = full ? '发送全部正文' : '按需读取';
    testWidgets('PDF 发送确认 · $action，仅本次使用授权', (t) async {
      final f = await open(t, dark: full);
      await f.tap(action);
      await f.until(() => f.client.requests.isNotEmpty);
      final request = f.client.requests.single;
      final wire = utf8.decode(request.wire);
      final label = full ? '全部正文 · 全 2 页' : '按需读取 · 共 2 页';
      expect(bubbleScope(label), findsOneWidget);
      expect(wire, isNot(contains(label)));
      expect(wire, contains('资料.pdf'));
      expect(wire, contains(draft));
      expect(wire, isNot(contains('data:image/')));
      expect(wire, isNot(contains('%PDF-')));
      if (full) {
        final body =
            (request.body['messages'] as List).last['content'] as String;
        final rows = jsonDecode(body.split('\n').last) as List;
        expect(rows.map((p) => p['file']), [1, 1]);
        expect(rows.map((p) => p['page']), [1, 2]);
        expect(rows.map((p) => p['text'].trim()), [first, last]);
      } else {
        expect(wire, contains('read_file'));
        expect(wire, isNot(contains(first)));
        expect(wire, isNot(contains(last)));
      }
      await f.reply(0, '已收到材料。');
      await f.waitForFigure();
      final saved = jsonEncode(f.chat!.saved!.toJson());
      expect(saved, isNot(contains(label)));
      expect(bubbleScope(label), findsOneWidget);
      expect(
        t.widget<UserMessage>(find.byType(UserMessage)).text,
        '$draft\n[资料.pdf]',
      );
      if (full) {
        String? copied;
        final messenger = t.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied = call.arguments['text'];
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        await t.tap(find.byTooltip('复制消息'));
        await t.pump();
        expect(copied, '$draft\n[资料.pdf]');
      }
      expect(saved, isNot(contains(first)));
      expect(saved, isNot(contains(last)));
      await f.send('另外，怎么安排休息时间？');
      await f.until(() => f.client.requests.length == 2);
      final next = utf8.decode(f.client.requests.last.wire);
      expect(next, isNot(contains(label)));
      expect(next, isNot(contains(first)));
      expect(next, isNot(contains(last)));
      expect(next, isNot(contains('"name":"read_file"')));
      await f.reply(1, '可以先短暂休息。');
      await f.waitForFigure();
    }, variant: ios);
  }

  testWidgets('PDF 发送确认 · 取消、系统返回以及原草稿失效均不外发', (t) async {
    final f = await open(t);
    await f.tap('取消');
    expect(find.byType(ComposerAttachments), findsOneWidget);
    final editor = t
        .widget<TextField>(find.byType(TextField).first)
        .controller!;
    expect(editor.text, draft);
    await f.send(draft);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('发送本轮附件？'), findsNothing);
    expect(editor.text, draft);
    await f.send(draft);
    editor.text = '新的原话';
    await f.tap('发送全部正文');
    await t.pumpAndSettle();
    expect(editor.text, '新的原话');
    expect(find.byType(ComposerAttachments), findsOneWidget);
    expect(f.client.requests, isEmpty);
  }, variant: ios);

  testWidgets(
    'PDF 发送确认 · 整份图文逐页预读，其他 PDF 预读文字并在正式请求附手选页图',
    (t) async {
      const preview = MethodChannel('guga/pdf_preview');
      final jpeg = File('assets/branding/app-icon.jpg').readAsBytesSync();
      final messenger = t.binding.defaultBinaryMessenger;
      final generated = <int>[];
      messenger.setMockMethodCallHandler(preview, (call) async {
        final pages = (call.arguments['pages'] as List).cast<int>();
        if (call.arguments['maxEdge'] == 260) {
          return [for (final _ in pages) jpeg];
        }
        final page = pages.single;
        final edge = call.arguments['maxEdge'] as int;
        if (edge == 1440) generated.add(page);
        return [
          Uint8List.fromList([
            255,
            216,
            255,
            edge == 1440 ? 1 : 2,
            page,
            255,
            217,
          ]),
        ];
      });
      addTearDown(() => messenger.setMockMethodCallHandler(preview, null));
      final f = _ChatFlow(t, [_Response(200), _Response(200)], chat: _Chat());
      await f.start();
      final example = File('test/fixtures/pdf_access/copy.pdf');
      for (final whole in [true, false]) {
        FilePicker.platform = _TablePicker(
          PlatformFile(
            name: whole ? '全选.pdf' : '局部.pdf',
            path: example.path,
            size: example.lengthSync(),
          ),
        );
        await t.tap(find.byTooltip('添加附件').first);
        await t.pumpAndSettle();
        await f.tap('文件');
        await f.until(
          () => find.text('第 2 页').hitTestable().evaluate().isNotEmpty,
        );
        if (whole) {
          await f.tap('整份图文 · 全 2 页');
        } else {
          await f.tap('第 2 页');
          await f.tap('加入 1 张页图');
        }
        await f.until(() => find.text('选择 PDF 页图').evaluate().isEmpty);
      }
      await f.send(draft);
      expect(generated, isEmpty);
      expect(f.client.requests, isEmpty);
      expect(find.textContaining('"全选.pdf" · 全 2 页'), findsOneWidget);
      expect(find.textContaining('"局部.pdf" · 全'), findsNothing);
      expect(find.textContaining('"局部.pdf" · 第 2 页'), findsOneWidget);
      expect(find.textContaining('选中的 1 张 PDF 页图'), findsOneWidget);
      expect(find.text('按需读取'), findsNothing);
      await f.tap('发送整份图文');
      await f.until(() => f.client.requests.isNotEmpty);
      const label = '文档 1 · 整份图文 · 全 2 页\n文档 2 · 全部正文 · 全 2 页 · 页图第 2 页';
      expect(bubbleScope(label), findsOneWidget);
      expect(generated, [1, 2]);
      final pre = f.client.requests.single.body;
      expect(pre.containsKey('tools'), isFalse);
      final parts = pre['messages'].last['content'] as List;
      expect(parts.first['text'], contains(draft));
      expect(parts.first['text'], contains('[[1,1],[1,2]]'));
      final submitted =
          jsonDecode((parts.first['text'] as String).split('\n').last) as List;
      expect(submitted.map((p) => (p['file'], p['page'])), [
        (1, 1),
        (1, 2),
        (2, 1),
        (2, 2),
      ]);
      expect(parts.skip(1).map((p) => p['image_url']['url']), [
        for (final page in [1, 2])
          'data:image/jpeg;base64,${base64Encode([255, 216, 255, 1, page, 255, 217])}',
      ]);
      const note = '图文页码已核对';
      // 预读必须收到明确的正常结束状态，不能把残缺笔记交给下一次请求。
      final reading = f.client.responses.first;
      reading.delta(
        jsonEncode({
          'pages': [
            for (final page in submitted)
              {
                'file': page['file'],
                'page': page['page'],
                'note': page['file'] == 1
                    ? '$note，第${page['page']}页'
                    : '第${page['page']}页文字笔记',
                'imageRead': page['file'] == 1,
              },
          ],
        }),
      );
      reading.chunk('data: {"choices":[{"finish_reason":"stop"}]}\n\n');
      unawaited(reading.finish());
      await f.until(() => f.client.requests.length == 2);
      final answer =
          f.client.requests.last.body['messages'].last['content'] as List;
      final text = answer.first['text'] as String;
      expect(text, contains(note));
      expect(
        (jsonDecode(text.split('\n').last) as List).map((p) => p['file']),
        [1, 1, 2, 2],
      );
      expect(
        answer.skip(1).single['image_url']['url'],
        'data:image/jpeg;base64,${base64Encode([255, 216, 255, 2, 2, 255, 217])}',
      );
      await f.reply(1, '可以对照原页。');
      await f.waitForFigure();
      final saved = jsonEncode(f.chat!.saved!.toJson());
      for (final s in [label, note, 'data:image/', first, last]) {
        expect(saved, isNot(contains(s)));
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  for (final (scan, whole) in [(false, false), (true, false), (true, true)]) {
    testWidgets(
      'PDF 发送确认 · ${whole
          ? "整份图文取消和撤权"
          : scan
          ? "只有扫描页"
          : "文字、页图和表格混传"}',
      (t) async {
        const preview = MethodChannel('guga/pdf_preview');
        final jpeg = File('assets/branding/app-icon.jpg').readAsBytesSync();
        final messenger = t.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(preview, (call) async {
          final pages = call.arguments['pages'] as List;
          if (whole) expect(call.arguments['maxEdge'], 260);
          return [for (final _ in pages) jpeg];
        });
        addTearDown(() => messenger.setMockMethodCallHandler(preview, null));
        final f = _ChatFlow(t, [_Response(200)], chat: _Chat());
        await f.start();
        if (!scan) await _selectStudyFile(f, '列名,页数\n表格正文未授权整份,4');
        final bytes = pdf(
          scan ? ['', ''] : ['first-page-note', 'last-page-note'],
        );
        final temp = Directory.systemTemp.createTempSync('guga-consent-');
        final file = File('${temp.path}/book.pdf')..writeAsBytesSync(bytes);
        addTearDown(() {
          file.deleteSync();
          temp.deleteSync();
        });
        FilePicker.platform = _TablePicker(
          PlatformFile(name: '图册.pdf', path: file.path, size: bytes.length),
        );
        await t.tap(find.byTooltip('添加附件').first);
        await t.pumpAndSettle();
        await f.tap('文件');
        await f.until(
          () => find.text('第 2 页').hitTestable().evaluate().isNotEmpty,
        );
        if (!scan) expect(find.textContaining('文字范围'), findsOneWidget);
        if (whole) {
          await f.tap('整份图文 · 全 2 页');
        } else {
          await f.tap('第 2 页');
          await f.tap('加入 1 张页图');
        }
        await f.until(() => find.text('选择 PDF 页图').evaluate().isEmpty);
        await f.send(draft);
        expect(f.client.requests, isEmpty);
        expect(find.text('发送本轮附件？'), findsOneWidget);
        if (whole) {
          expect(find.text('按需读取'), findsNothing);
          expect(find.text('发送全部正文'), findsNothing);
          expect(find.text('发送整份图文'), findsOneWidget);
          expect(find.textContaining('"图册.pdf" · 全 2 页'), findsOneWidget);
          expect(find.textContaining('完整文字层'), findsOneWidget);
          expect(find.textContaining('最多等待 5 分钟'), findsOneWidget);
          expect(find.textContaining('额外请求'), findsOneWidget);
          await f.tap('取消');
          expect(find.text('整份图文 · 全 2 页'), findsOneWidget);
          final editor = t
              .widget<TextField>(find.byType(TextField).first)
              .controller!;
          await f.send(draft);
          editor.text = '取消原请求';
          await f.tap('发送整份图文');
          await t.pumpAndSettle();
          expect(f.client.requests, isEmpty);
          return;
        } else if (scan) {
          expect(find.text('发送全部正文'), findsNothing);
          expect(find.text('按需读取'), findsNothing);
          await f.tap('继续');
        } else {
          expect(find.textContaining('其他文档'), findsOneWidget);
          expect(find.textContaining('选中的 1 张 PDF 页图'), findsOneWidget);
          await f.tap('发送全部正文');
        }
        await f.until(() => f.client.requests.isNotEmpty);
        expect(
          bubbleScope(scan ? '仅页图 · 第 2 页' : '文档 2 · 全部正文 · 全 2 页 · 页图第 2 页'),
          findsOneWidget,
        );
        final content =
            f.client.requests.single.body['messages'].last['content'] as List;
        expect(content.where((v) => v['type'] == 'image_url'), hasLength(1));
        final text = content.first['text'] as String;
        expect(text, contains('"page":2'));
        expect(text, isNot(contains('表格正文未授权整份')));
        if (!scan) {
          final pages = jsonDecode(text.split('\n').last) as List;
          expect(pages.map((p) => p['file']), [2, 2]);
          expect(pages.map((p) => p['page']), [1, 2]);
          expect(pages.map((p) => p['text'].trim()), [
            'first-page-note',
            'last-page-note',
          ]);
        }
        await f.reply(0, '材料已收到。');
        await f.waitForFigure();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }
}
