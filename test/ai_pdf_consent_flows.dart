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

  for (final sameName in [false, true]) {
    testWidgets(
      'PDF 发送确认 · 整份图文逐页预读，其他 PDF 预读文字并在正式请求附手选页图（同名 $sameName）',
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
              name: sameName
                  ? '同名.pdf'
                  : whole
                  ? '全选.pdf'
                  : '局部.pdf',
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
        final a = sameName ? '同名.pdf' : '全选.pdf';
        final b = sameName ? '同名.pdf' : '局部.pdf';
        expect(find.textContaining('文档 1 · "$a" · 全 2 页'), findsOneWidget);
        expect(find.textContaining('文档 2 · "$b" · 全'), findsNothing);
        expect(find.textContaining('文档 2 · "$b" · 第 2 页'), findsOneWidget);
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
            jsonDecode((parts.first['text'] as String).split('\n').last)
                as List;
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
  }

  testWidgets(
    'PDF 发送确认 · 合并计算多份文件的页图，撤销授权同步关闭确认框',
    (t) async {
      const channel = MethodChannel('guga/pdf_preview');
      final jpeg = File('assets/branding/app-icon.jpg').readAsBytesSync();
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.arguments['maxEdge'], 260);
        return [for (final _ in call.arguments['pages'] as List) jpeg];
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final f = _ChatFlow(t, [_Response(200)], chat: _Chat());
      await f.start();
      final temp = Directory.systemTemp.createTempSync('guga-draft-');
      addTearDown(() => temp.deleteSync());
      Future<void> add(String name, int pages) async {
        final bytes = pdf(List.filled(pages, 'example'));
        final file = File('${temp.path}/$name')..writeAsBytesSync(bytes);
        addTearDown(() => file.deleteSync());
        FilePicker.platform = _TablePicker(
          PlatformFile(name: name, path: file.path, size: bytes.length),
        );
        await t.tap(find.byTooltip('添加附件').first);
        await t.pumpAndSettle();
        await f.tap('文件');
        await f.until(
          () => find.text('第 2 页').hitTestable().evaluate().isNotEmpty,
        );
      }

      await add('a.pdf', 33);
      await f.tap('整份图文 · 全 33 页');
      await f.until(() => find.text('选择 PDF 页图').evaluate().isEmpty);
      await add('b.pdf', 32);
      expect(find.textContaining('合计 65 页'), findsOneWidget);
      expect(find.text('整份图文 · 全 32 页'), findsNothing);
      await f.tap('取消');
      await f.until(() => find.text('选择 PDF 页图').evaluate().isEmpty);
      await f.send(draft);
      expect(find.textContaining('至少 6 次请求'), findsOneWidget);
      expect(find.textContaining('共 33 张整页图'), findsOneWidget);
      expect(f.client.requests, isEmpty);
      await f.mount(active: false);
      await t.pumpAndSettle();
      expect(find.text('发送整份图文', skipOffstage: false), findsNothing);
      await f.mount();
      await t.pumpAndSettle();
      expect(find.text('整份图文 · 全 33 页'), findsOneWidget);
      expect(f.client.requests, isEmpty);
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  const explanation = '两边都缺同样长的一段，不影响长度差。';
  const hidden = '图解内部的标记';
  const note = '预读中的独有标记';
  const ask = '换个条件考我，只给一条线索。';
  Future<_ChatFlow> lesson(WidgetTester t, {String extra = ''}) async {
    const channel = MethodChannel('guga/pdf_preview');
    final jpeg = File('assets/branding/app-icon.jpg').readAsBytesSync();
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => [for (final _ in call.arguments['pages'] as List) jpeg],
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final f = _ChatFlow(
      t,
      List.generate(4, (_) => _Response(200)),
      chat: _Chat(),
    );
    await f.start();
    final pdf = File('test/fixtures/pdf_access/copy.pdf');
    FilePicker.platform = _TablePicker(
      PlatformFile(name: '卷页.pdf', path: pdf.path, size: pdf.lengthSync()),
    );
    await t.tap(find.byTooltip('添加附件').first);
    await t.pumpAndSettle();
    await f.tap('文件');
    await f.until(() => find.text('第 2 页').hitTestable().evaluate().isNotEmpty);
    await f.tap('整份图文 · 全 2 页');
    await f.until(() => find.text('选择 PDF 页图').evaluate().isEmpty);
    await f.send(draft);
    await f.tap('发送整份图文');
    await f.until(() => f.client.requests.isNotEmpty);
    final reading = f.client.responses.first;
    reading.delta(
      jsonEncode({
        'pages': [
          for (final page in [1, 2])
            {'file': 1, 'page': page, 'note': note, 'imageRead': true},
        ],
      }),
    );
    reading.chunk('data: {"choices":[{"finish_reason":"stop"}]}\n\n');
    unawaited(reading.finish());
    await f.until(() => f.client.requests.length == 2);
    final figure = _block('<text>$hidden</text>\n');
    await f.reply(
      1,
      '## 换个角度\n\n$figure\n\n1. **$explanation**\n2. 记得核对单位。\n\n'
      '计算时用 '
      r'\(d\)'
      ' 表示两地距离。\n\n$extra\n$_otherQuiz',
    );
    await f.waitForFigure();
    return f;
  }

  for (final include in [true, false]) {
    testWidgets(
      'PDF 讲解追问 · 取消保留原草稿，${include ? '确认后只带正文一次' : '单发新问题不附讲解'}',
      (t) async {
        final f = await lesson(
          t,
          extra: [...List.filled(28, '只比较两段的长度，斜边需要另算。'), '末段核对'].join('\n\n'),
        );
        if (!include) {
          _size(t, const Size(320, 640));
          final page = t.widget<AssistantPage>(find.byType(AssistantPage));
          await t.pumpWidget(
            _app(page, brightness: Brightness.dark, scale: 1.4),
          );
          await t.pumpAndSettle();
        }
        await f.send(ask);
        await t.pumpAndSettle();
        expect(find.text('带上讲解发送').hitTestable(), findsOneWidget);
        expect(find.text('只发新问题').hitTestable(), findsOneWidget);
        final sheet = find.byType(CupertinoActionSheet);
        final body = find.descendant(
          of: sheet,
          matching: find.textContaining('末段核对'),
        );
        final top = t.getTopLeft(body).dy;
        await t.dragFrom(
          t.getTopLeft(body) + const Offset(30, 35),
          const Offset(0, -80),
        );
        await t.pumpAndSettle();
        expect(t.getTopLeft(body).dy, lessThan(top));
        expect(find.text('只发新问题').hitTestable(), findsOneWidget);
        expect(
          find.descendant(
            of: sheet,
            matching: find.textContaining(explanation),
          ),
          findsOneWidget,
        );
        for (final s in [hidden, note, '卷页.pdf', '雾屿邮路', '水路', 'guga-study']) {
          expect(
            find.descendant(of: sheet, matching: find.textContaining(s)),
            findsNothing,
          );
        }
        expect(f.client.requests, hasLength(2));
        await f.tap('取消');
        expect(
          t.widget<TextField>(find.byType(TextField).first).controller!.text,
          ask,
        );
        expect(f.client.requests, hasLength(2));
        await f.send(ask);
        await f.tap(include ? '带上讲解发送' : '只发新问题');
        await f.until(() => f.client.requests.length == 3);
        final req = f.client.requests.last.body;
        final wire = jsonEncode(req['messages']);
        expect(wire, contains(ask));
        expect(
          wire,
          include ? contains(explanation) : isNot(contains(explanation)),
        );
        for (final s in [
          first,
          last,
          hidden,
          note,
          '卷页.pdf',
          '雾屿邮路',
          '水路',
          'data:image/',
        ]) {
          expect(wire, isNot(contains(s)));
        }
        if (include) {
          for (final tool in [
            'read_file',
            'search_context',
            'get_schedule',
            'web_search',
            'update_memory',
          ]) {
            expect(jsonEncode(req['tools']), isNot(contains(tool)));
          }
        }
        await f.complete(2, '留给你想一想。');
        final row = f.chat!.saved!.messages[2];
        expect(row['content'], ask);
        expect(
          bubbleScope('已附上轮讲解 · 仅这次追问'),
          include ? findsOneWidget : findsNothing,
        );
        expect(jsonEncode(row), isNot(contains(explanation)));
        expect(row['studyIntent'], include ? 'quote' : isNull);
        if (include) {
          expect(row['excludeFromReview'], isTrue);
          expect(row['fromCard'], isTrue);
          expect(row['typedReviewOrigin'], isNull);
        }
        await f.ask(3, '另开话题。');
        final later = jsonEncode(f.client.requests.last.body['messages']);
        for (final s in [
          explanation,
          note,
          hidden,
          if (include) ask,
          if (include) '留给你想一想。',
        ]) {
          expect(later, isNot(contains(s)));
        }
        await f.complete(3, '好的。');
        expect(t.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  testWidgets(
    'PDF 讲解追问 · 展示公式跨空行时引用也只显示占位',
    (t) async {
      final f = await lesson(
        t,
        extra: r'''
先看第一步。
\[
8127+

2=8129
\]

再看第二步。
$$
6471+

2=6473
$$

| 小结 | 数值 |
| --- | --- |
| 估算 | 3847 |
''',
      );
      await f.send(ask);
      await t.pumpAndSettle();
      final body = find.descendant(
        of: find.byType(CupertinoActionSheet),
        matching: find.textContaining('先看第一步'),
      );
      final shown = t.widget<Text>(body).data!;
      expect('〔公式略〕'.allMatches(shown), hasLength(2));
      expect(shown, contains('计算时用 d 表示两地距离'));
      expect(shown, contains('〔表格略〕'));
      await f.tap('带上讲解发送');
      await f.until(() => f.client.requests.length == 3);
      final request = jsonEncode(f.client.requests.last.body['messages']);
      for (final value in [shown, request]) {
        expect(value, contains('再看第二步'));
        for (final n in ['8127', '8129', '6471', '6473', '3847']) {
          expect(value, isNot(contains(n)));
        }
      }
      await f.complete(2, '先想想数量的单位。');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  for (final action in ['暂停', '切换页面', '切换工作区']) {
    testWidgets(
      'PDF 讲解追问 · $action 会撤下已打开的预览，保留问题且不发送',
      (t) async {
        final f = await lesson(t);
        await f.send(ask);
        await t.pumpAndSettle();
        expect(find.text('带上讲解发送'), findsOneWidget);
        if (action == '暂停') {
          for (final state in [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
            AppLifecycleState.hidden,
            AppLifecycleState.inactive,
            AppLifecycleState.resumed,
          ]) {
            t.binding.handleAppLifecycleStateChanged(state);
          }
        } else if (action == '切换页面') {
          await f.mount(active: false);
          await f.mount();
        } else {
          final next = _Store();
          addTearDown(next.dispose);
          await t.pumpWidget(
            _app(AssistantPage(next, storage: f.chat, studyPlanStore: f.plans)),
          );
        }
        await t.pumpAndSettle();
        expect(find.text('带上讲解发送'), findsNothing);
        expect(find.text('只发新问题'), findsNothing);
        expect(f.client.requests, hasLength(2));
        expect(
          t.widget<TextField>(find.byType(TextField).first).controller!.text,
          ask,
        );
        expect(t.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  testWidgets(
    'PDF 讲解追问 · 撤回预览时保留后来打开的弹层',
    (t) async {
      final f = await lesson(t);
      await f.send(ask);
      await t.pumpAndSettle();
      final ctx = t.element(find.text('带上讲解发送'));
      final other = showCupertinoDialog<bool>(
        context: ctx,
        builder: (context) => CupertinoAlertDialog(
          title: const Text('独立提示'),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('关闭提示'),
            ),
          ],
        ),
      );
      await t.pumpAndSettle();
      await f.mount(active: false);
      await t.pumpAndSettle();
      expect(find.text('独立提示'), findsOneWidget);
      expect(find.text('带上讲解发送', skipOffstage: false), findsNothing);
      await f.tap('关闭提示');
      expect(await other, isTrue);
      await f.mount();
      await t.pumpAndSettle();
      expect(find.text('带上讲解发送'), findsNothing);
      expect(f.client.requests, hasLength(2));
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PDF 讲解追问 · 离开页面再回来不会重新授予讲解引用',
    (t) async {
      final f = await lesson(t);
      final chat = f.chat!;
      chat.initial = chat.saved!..title = '练习存档';
      await t.pumpWidget(const SizedBox.shrink());
      await f.mount();
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('对话列表'));
      await t.pumpAndSettle();
      await f.tap('练习存档');
      await f.ask(2, ask);
      expect(find.text('带上讲解发送'), findsNothing);
      final wire = jsonEncode(f.client.requests.last.body['messages']);
      for (final name in [explanation, hidden, '卷页.pdf', note]) {
        expect(wire, isNot(contains(name)));
      }
      await f.complete(2, '请告诉我条件。');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PDF 讲解追问 · 链接和非展示数据不能成为引用',
    (t) async {
      final f = await lesson(t, extra: '[更多](https://example.org/private)');
      await f.ask(2, ask);
      expect(find.text('带上讲解发送'), findsNothing);
      final wire = jsonEncode(f.client.requests.last.body['messages']);
      for (final name in [
        explanation,
        hidden,
        '卷页.pdf',
        'example.org/private',
      ]) {
        expect(wire, isNot(contains(name)));
      }
      await f.complete(2, '请告诉我条件。');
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
