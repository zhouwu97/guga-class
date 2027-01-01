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
      'PDF 发送确认 · 容量足够时整份图文与另一份手选页图随问题一次直发（同名 $sameName）',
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
          final scope = find.text('整份图文 · 全 2 页');
          await f.until(() => scope.evaluate().length == (whole ? 1 : 2));
          expect(find.text('选择 PDF 页图'), findsNothing);
          if (!whole) {
            await t.ensureVisible(scope.last);
            await t.pumpAndSettle();
            await t.tap(scope.last);
            await f.until(
              () => find.text('第 2 页').hitTestable().evaluate().isNotEmpty,
            );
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
        final request = f.client.requests.single.body;
        expect(request['tools'], isNotEmpty);
        final parts = request['messages'].last['content'] as List;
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
          'data:image/jpeg;base64,${base64Encode([255, 216, 255, 2, 2, 255, 217])}',
          for (final page in [1, 2])
            'data:image/jpeg;base64,${base64Encode([255, 216, 255, 1, page, 255, 217])}',
        ]);
        await f.reply(0, '可以对照原页。');
        await f.waitForFigure();
        final saved = jsonEncode(f.chat!.saved!.toJson());
        for (final s in [label, 'data:image/', first, last]) {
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
          () => find.text('整份图文 · 全 $pages 页').evaluate().isNotEmpty,
        );
        expect(find.text('选择 PDF 页图'), findsNothing);
      }

      await add('a.pdf', 33);
      await add('b.pdf', 32);
      await f.send(draft);
      expect(find.textContaining('至少'), findsNothing);
      expect(find.textContaining('共 65 张整页图'), findsOneWidget);
      expect(find.textContaining('文档 1 · "a.pdf" · 全 33 页'), findsOneWidget);
      expect(find.textContaining('文档 2 · "b.pdf" · 全 32 页'), findsOneWidget);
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
  const note = '文件内部的独有标记';
  const ask = '换个条件考我，只给一条线索。';
  Future<_ChatFlow> lesson(
    WidgetTester t, {
    String extra = '',
    String quiz = _otherQuiz,
    List<int> answers = const [0],
    bool calculated = false,
    bool repeatInvalidQuiz = false,
  }) async {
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
      List.generate(5, (_) => _Response(200)),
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
    await f.until(() => find.text('整份图文 · 全 2 页').evaluate().isNotEmpty);
    expect(find.text('选择 PDF 页图'), findsNothing);
    await f.send(draft);
    expect(find.textContaining('按需回看原页'), findsOneWidget);
    await f.tap('发送整份图文');
    await f.until(() => f.client.requests.isNotEmpty);
    final content =
        f.client.requests.single.body['messages'].last['content'] as List;
    expect(content.where((p) => p['type'] == 'image_url'), hasLength(2));
    expect(content.first['text'], contains(draft));
    final figure = _block('<text>$hidden</text>\n');
    if (calculated) {
      await f.query(0, 'calculate', {
        'expr': {
          'op': 'mul',
          'args': [17, 31],
        },
      });
    }
    final body =
        '## 换个角度\n\n$figure\n\n1. **$explanation**\n2. 记得核对单位。\n\n'
        '计算时用 '
        r'\(d\)'
        ' 表示两地距离。\n\n$extra\n$quiz';
    if (repeatInvalidQuiz) {
      // 练习补发仍格式错误。原件授权不依赖补发能否生成合格的题卡。
      await f.reply(1, body);
      await f.until(() => f.client.responses[2].events.hasListener);
      await f.reply(2, quiz);
    } else {
      await f.checked(calculated ? 1 : 0, body, answers);
    }
    await f.waitForFigure();
    return f;
  }

  String citing(int file, int page) =>
      _otherQuiz.replaceFirst('。"]]}', '。",{"file":$file,"page":$page}]]}');

  for (final mapped in [true, false]) {
    testWidgets('PDF 练习出处 · 多文件重开按文档序号显示，存在映射 $mapped', (t) async {
      final chat = _SeedChat((term) {
        final session = ChatSession(term)
          ..title = '多文件练习'
          ..messages = [
            {
              'role': 'user',
              'content': '出题',
              'hasAttachments': true,
              'fileNames': ['同名.pdf', '同名.pdf'],
            },
            {
              'role': 'assistant',
              'content': citing(1, 2),
              'uiLanguage': 'v2',
              'studyPages': [
                [1, 2],
              ],
              if (mapped)
                'studyDocuments': [
                  [1, 2],
                ],
            },
          ];
        return ChatSession.read(jsonDecode(jsonEncode(session.toJson())));
      });
      final f = _ChatFlow(t, [], chat: chat);
      await f.start();
      await t.tap(find.byTooltip('对话列表'));
      await t.pumpAndSettle();
      await f.tap('多文件练习');
      const full = '文档 2 · 第 2 页';
      const short = '第 2 页';
      expect(find.textContaining(short), findsNothing);
      await f.tap('水路');
      expect(find.text(mapped ? full : short), findsOneWidget);
      expect(find.text(mapped ? short : full), findsNothing);
      expect(find.textContaining('看原页'), findsNothing);
      expect(f.client.requests, isEmpty);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'PDF 练习出处 · 整份授权仅在本机回看，读档后只显示页码',
    (t) async {
      final f = await lesson(t, quiz: citing(1, 2));
      final chat = f.chat!;
      final archive = ChatSession.read(
        jsonDecode(jsonEncode(chat.saved!.toJson())),
      );
      expect(archive.messages.last['studyPages'], [
        [1, 2],
      ]);
      expect(find.text('看原页 · 第 2 页'), findsNothing);
      await f.tap('水路');
      expect(find.text('看原页 · 第 2 页'), findsOneWidget);
      final rendered = <int>[];
      final jpeg = File('assets/branding/app-icon.jpg').readAsBytesSync();
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('guga/pdf_preview'),
        (call) async {
          rendered.addAll((call.arguments['pages'] as List).cast<int>());
          return [jpeg];
        },
      );
      await f.tap('看原页 · 第 2 页');
      await f.until(() => find.byType(InteractiveViewer).evaluate().isNotEmpty);
      expect(rendered, [2]);
      expect(find.text('第 2 页'), findsOneWidget);
      expect(f.client.requests, hasLength(1));
      expect(f.client.studyChecks, hasLength(1));
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('看原页 · 第 2 页'), findsOneWidget);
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
      await t.pumpAndSettle();
      expect(find.text('看原页 · 第 2 页'), findsNothing);
      expect(find.text('第 2 页'), findsOneWidget);
      chat.initial = archive..title = '出处回放';
      await t.pumpWidget(const SizedBox.shrink());
      await f.mount();
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('对话列表'));
      await t.pumpAndSettle();
      await f.tap('出处回放');
      await f.tap('水路');
      expect(find.text('第 2 页'), findsOneWidget);
      expect(find.text('看原页 · 第 2 页'), findsNothing);
      expect(rendered, [2]);
      expect(f.client.requests, hasLength(1));
      expect(jsonEncode(archive.toJson()), isNot(contains('data:image/')));
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PDF 练习出处 · 切走释放原件后再作答只显示页码',
    (t) async {
      final f = await lesson(t, quiz: citing(1, 2));
      await f.mount(active: false);
      await f.mount();
      await t.pumpAndSettle();
      await f.tap('水路');
      expect(find.text('看原页 · 第 2 页'), findsNothing);
      expect(find.text('第 2 页'), findsOneWidget);
      expect(f.client.requests, hasLength(1));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  for (final (file, page) in [(1, 3), (2, 1)]) {
    testWidgets(
      'PDF 练习出处 · 伪造文件 $file 或页码 $page 不显示，即使模型在题块中自报授权',
      (t) async {
        final quiz = citing(
          file,
          page,
        ).replaceFirst('{', '{"studyPages":[[$file,$page]],');
        final f = await lesson(t, quiz: quiz);
        expect(f.chat!.saved!.messages.last['studyPages'], isNull);
        await f.tap('水路');
        expect(find.text('看原页 · 第 $page 页'), findsNothing);
        expect(find.text('第 $page 页'), findsNothing);
        expect(f.client.requests, hasLength(1));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  for (final page in [1, 2]) {
    testWidgets('PDF 练习出处 · 按需仅读取第二页，引用第 $page 页按实际读取范围显示', (t) async {
      final f = await open(t);
      await f.tap('按需读取');
      await f.until(() => f.client.requests.isNotEmpty);
      await f.query(0, 'read_file', {'file': 1, 'part': 2});
      await f.checked(1, citing(1, page));
      await f.tap('水路');
      expect(find.text('第 $page 页'), page == 2 ? findsOneWidget : findsNothing);
      expect(find.textContaining('看原页'), findsNothing);
      expect(f.client.requests, hasLength(2));
    }, variant: ios);
  }

  testWidgets(
    'PDF 练习出处 · 追问重新按本轮读页核实，不继承原回答发送过的整份材料',
    (t) async {
      final f = await lesson(t);
      await f.ask(1, '再考我一道。');
      await f.query(1, 'read_file', {'file': 1, 'part': 2});
      await f.checked(2, citing(1, 1).replaceAll('蓝封', '绿封'));
      expect(f.chat!.saved!.messages.last['studyPages'], isNull);
      await f.tap('水路');
      expect(find.text('看原页 · 第 1 页'), findsNothing);
      expect(find.text('第 1 页'), findsNothing);
      await f.ask(3, '用刚才的例子再出一道题。');
      await f.query(3, 'read_file', {'file': 1, 'part': 2});
      await f.checked(4, citing(1, 2).replaceAll('蓝封', '黄封'));
      await f.tap('水路');
      expect(find.text('看原页 · 第 2 页'), findsOneWidget);
      expect(f.client.requests, hasLength(5));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PDF 讲解追问 · 不再弹窗，立即接续可见正文且不夹带原件和未操作的题目',
    (t) async {
      final f = await lesson(
        t,
        extra: [...List.filled(265, '只比较两段的长度，斜边需要另算。'), '末段核对'].join('\n\n'),
      );
      await f.ask(1, ask);
      expect(find.byType(CupertinoActionSheet), findsNothing);
      expect(find.byType(CupertinoAlertDialog), findsNothing);
      final req = f.client.requests.last.body;
      final wire = jsonEncode(req['messages']);
      expect(wire, contains(ask));
      expect(wire, contains(explanation));
      expect(wire, contains('中段省略'));
      expect(wire, contains('末段核对'));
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
      expect(jsonEncode(req['tools']), contains('read_file'));
      expect(jsonEncode(req['tools']), contains('search_file'));
      for (final tool in [
        'search_context',
        'get_schedule',
        'web_search',
        'update_memory',
      ]) {
        expect(jsonEncode(req['tools']), isNot(contains(tool)));
      }
      const response = '先看看两条路径在什么地方分开。';
      await f.complete(1, response);
      final row = f.chat!.saved!.messages[2];
      expect(row['content'], ask);
      expect(jsonEncode(row), isNot(contains(explanation)));
      expect(row['studyIntent'], 'quote');
      expect(row['excludeFromReview'], isTrue);
      expect(row['fromCard'], isTrue);
      expect(row['typedReviewOrigin'], isNull);
      await f.ask(2, '换种说法解释刚才的提示。');
      final later = jsonEncode(f.client.requests.last.body['messages']);
      expect(later, contains(response));
      for (final s in [hidden, '卷页.pdf', '雾屿邮路', '水路', 'data:image/']) {
        expect(later, isNot(contains(s)));
      }
      await f.complete(2, '观察分岔位置。');
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PDF 讲解追问 · 代码和小数可接续到手输短提示，仍不带原图、全文或本地答案',
    (t) async {
      final f = await lesson(
        t,
        extra:
            '下一段通过 token = reader.advance() 了解扫描。再看 sk-learn-pipeline。\n\n```text\nfor7==x\n```\n',
      );
      const question = 'password = input() 这行是什么意思';
      await f.ask(1, question);
      final firstWire = jsonEncode(f.client.requests.last.body['messages']);
      expect(firstWire, contains('reader.advance()'));
      expect(firstWire, contains('sk-learn-pipeline'));
      expect(firstWire, contains('for7==x'));
      await f.complete(
        1,
        '这一行会读入文字。\n\n```python\npassword = input()\nprint(type(password))\n```\n\n'
        '变量名并不决定类型。例子中的数值是 0.333333333333333。',
      );
      await f.ask(2, '只给提示');
      final req = f.client.requests.last.body;
      final wire = jsonEncode(req['messages']);
      expect(wire, contains(question));
      expect(wire, contains('变量名并不决定类型'));
      expect(wire, contains('print(type(password))'));
      expect(wire, contains('0.333333333333333'));
      expect(wire, contains('只给提示'));
      expect(jsonEncode(req['tools']), contains('read_file'));
      for (final part in [first, last, hidden, note, '卷页.pdf', 'data:image/']) {
        expect(wire, isNot(contains(part)));
      }
      await f.complete(2, '只看右侧，想想读取操作什么时候结束。');
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PDF 讲解追问 · 最近问答优先，前一轮可见的练习只作为背景',
    (t) async {
      final f = await lesson(t);
      await t.ensureVisible(find.text('问提示'));
      await f.flush();
      List messages() => f.client.requests.last.body['messages'] as List;
      String payload() =>
          jsonEncode(messages().where((m) => m['role'] != 'system').toList());
      const follow = '两幅地图的比例尺不同，能直接比较图上距离吗？';
      const response = '先把图上量得的长度还原到相同的实际单位。';
      await f.ask(1, follow);
      expect(payload(), contains('蓝封选哪条'));
      await f.complete(1, response);
      await f.ask(2, '给个提示。');
      final wire = payload();
      final rows = messages();
      // 本轮权限由宿主独立说明，不能把它算作用户对话。
      final host = rows[rows.length - 2];
      expect(host['role'], 'user');
      expect(host['content'], startsWith(hostMarker));
      final turns = [rows[rows.length - 4], rows[rows.length - 3], rows.last];
      expect(turns.map((m) => m['role']), ['user', 'assistant', 'user']);
      expect(turns[0]['content'], contains(follow));
      expect(turns[1]['content'], contains(response));
      expect(turns[2]['content'], endsWith('给个提示。'));
      expect(turns[2]['content'], isNot(contains('蓝封选哪条')));
      expect(turns[2]['content'], isNot(contains(response)));
      final ordering = [
        '较早背景',
        '蓝封选哪条',
        '最近一轮用户提问',
        follow,
        '最近一轮助手回答',
        response,
        '给个提示。',
      ];
      var cursor = -1;
      for (final field in ordering) {
        final at = wire.indexOf(field);
        expect(at, greaterThan(cursor), reason: field);
        cursor = at;
      }
      for (final part in [
        '当前题面',
        '刚查看的题面',
        '按本题中的约定判断',
        hidden,
        '卷页.pdf',
        'data:image/',
      ]) {
        expect(wire, isNot(contains(part)));
      }
      await f.complete(2, '分别找出两张图对应的换算关系。');
      await f.ask(3, '这一步怎么做？');
      final later = payload();
      expect('最近一轮用户提问'.allMatches(later), hasLength(1));
      expect('最近一轮助手回答'.allMatches(later), hasLength(1));
      expect(later, contains(follow));
      await f.complete(3, '先看两张图各自的标注。');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PDF 讲解追问 · 最近回应无法摘录时保留已展示题面与手输要求',
    (t) async {
      final f = await lesson(t);
      await t.ensureVisible(find.text('问提示'));
      await f.flush();
      const question = '这条线路还有别的走法吗？';
      await f.ask(1, question);
      await f.complete(1, '[不安全的链接说明](https://example.org/private)');
      await f.ask(2, '换一种方式讲吧。');
      final wire = jsonEncode(f.client.requests.last.body['messages'].last);
      expect(wire, contains('蓝封选哪条'));
      expect(wire, contains(question));
      expect(wire, isNot(contains('不安全的链接说明')));
      expect(wire, isNot(contains('example.org/private')));
      expect(wire, isNot(contains('按本题中的约定判断')));
      await f.complete(2, '先找出限制条件。');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PDF 讲解追问 · 明确的凭据不可随可见讲解引用',
    (t) async {
      const sensitive = 'Bearer fixture-0123456789';
      final f = await lesson(t, extra: sensitive);
      await f.ask(1, '再讲简单点。');
      final req = f.client.requests.last.body;
      expect(jsonEncode(req['messages']), isNot(contains(sensitive)));
      expect(jsonEncode(req['tools']), contains('read_file'));
      await f.complete(1, '请回看原件。');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  const hint = '先别公布答案，给点思路让我自己想。';
  Future<void> beginHint(_ChatFlow f) async {
    final t = f.tester;
    final stem = find.textContaining('蓝封选哪条').hitTestable();
    expect(stem, findsOneWidget);
    final field = find.byType(TextField).first;
    await t.tap(field);
    await f.flush();
    addTearDown(t.view.resetViewInsets);
    t.view.viewInsets = const FakeViewPadding(bottom: 540);
    await f.flush();
    await t.enterText(field, hint);
    await f.flush();
    expect(stem, findsNothing);
  }

  for (final (button, keyboard) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    testWidgets(
      'PDF 讲解追问 · 未作答的首题${button
          ? "点击引用"
          : keyboard
          ? "键盘挤出题干后手输"
          : "手输提示"}只给当前题并保留原页查询',
      (t) async {
        final quiz = _otherQuiz.replaceFirst(
          '。"]]}',
          '。"],["未展示的后题",["隐藏项甲","隐藏项乙"],1,"后题解析"]]}',
        );
        final f = await lesson(t, quiz: quiz, answers: [0, 1]);
        await t.ensureVisible(find.textContaining('蓝封选哪条').last);
        await f.flush();
        await t.ensureVisible(find.text('问提示'));
        await f.flush();
        if (button) {
          await f.tap('问提示');
          expect(f.client.requests, hasLength(1));
          await t.tap(find.byTooltip('发送'));
          await f.until(() => f.client.requests.length == 2);
        } else if (keyboard) {
          await beginHint(f);
          await t.tap(find.byTooltip('发送'));
          await f.until(() => f.client.requests.length == 2);
          expect(
            jsonEncode(f.client.requests.last.body['messages']),
            contains(hint),
          );
          t.view.resetViewInsets();
        } else {
          await f.ask(1, '只提示下一步。');
        }
        final wire = jsonEncode(f.client.requests.last.body['messages']);
        for (final s in ['蓝封选哪条', '水路', '旱路']) {
          expect(wire, contains(s));
        }
        for (final s in [
          '按本题中的约定判断',
          '未展示的后题',
          '隐藏项甲',
          '后题解析',
          '卷页.pdf',
          'data:image/',
        ]) {
          expect(wire, isNot(contains(s)));
        }
        await f.complete(1, '先辨认信封的颜色。');
        await f.ask(2, '帮我看看后面一页。');
        final later = jsonEncode(f.client.requests.last.body['messages']);
        expect(later, contains('蓝封选哪条'));
        expect(later, contains('先辨认信封的颜色'));
        for (final s in ['按本题中的约定判断', '未展示的后题', '隐藏项甲', '后题解析']) {
          expect(later, isNot(contains(s)));
        }
        expect(
          jsonEncode(f.client.requests.last.body['tools']),
          contains('read_file'),
        );
        await f.complete(2, '看图时先找出发点。');
        expect(t.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  testWidgets(
    'PDF 讲解追问 · 键盘挤出并列题卡后也不能自动选定留在屏幕上的一道',
    (t) async {
      final other = _otherQuiz.replaceAll('蓝封', '紫封').replaceAll('水路', '山道');
      final f = await lesson(t, quiz: '$_otherQuiz\n\n$other', answers: [0, 0]);
      t.view.physicalSize = const Size(393, 1800);
      await f.flush();
      await t.ensureVisible(find.text('问提示').last);
      await f.flush();
      final a = find.textContaining('蓝封选哪条').hitTestable();
      final b = find.textContaining('紫封选哪条').hitTestable();
      expect(a, findsOneWidget);
      expect(b, findsOneWidget);
      await t.tap(find.byType(TextField).first);
      await f.flush();
      addTearDown(t.view.resetViewInsets);
      t.view.viewInsets = const FakeViewPadding(bottom: 1130);
      await f.flush();
      await t.ensureVisible(find.textContaining('紫封选哪条').last);
      await f.flush();
      expect(a, findsNothing);
      expect(b, findsOneWidget);
      await f.ask(1, hint);
      final wire = jsonEncode(f.client.requests.last.body['messages']);
      expect(wire, contains(explanation));
      for (final s in ['蓝封选哪条', '紫封选哪条', '水路', '山道']) {
        expect(wire, isNot(contains(s)));
      }
      await f.complete(1, '你想先看哪一题？');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  for (final change in ['清空草稿', '输入框失焦', '离开页面']) {
    testWidgets(
      'PDF 讲解追问 · 键盘挤出题干后$change 不复用先前题面',
      (t) async {
        final f = await lesson(t);
        await t.ensureVisible(find.text('问提示'));
        await f.flush();
        await beginHint(f);
        if (change == '离开页面') {
          await f.mount(active: false);
          await f.mount();
        } else if (change == '输入框失焦') {
          FocusManager.instance.primaryFocus?.unfocus();
        } else {
          await t.enterText(find.byType(TextField).first, '');
        }
        await f.flush();
        await f.ask(1, '先说说开头的解释。');
        final req = f.client.requests.last.body;
        final wire = jsonEncode(req['messages']);
        for (final s in ['蓝封选哪条', '旱路', '按本题中的约定判断', '卷页.pdf', 'data:image/']) {
          expect(wire, isNot(contains(s)));
        }
        if (change == '离开页面') {
          expect(wire, isNot(contains(explanation)));
          expect(jsonEncode(req['tools']), isNot(contains('read_file')));
        } else {
          expect(wire, contains(explanation));
        }
        await f.complete(1, '接着看第一步。');
        expect(t.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  testWidgets(
    'PDF 讲解追问 · 显式换题两次格式失败后能继续提问，不引用失败源码和作答',
    (t) async {
      final f = await lesson(t);
      await t.ensureVisible(find.text('旱路').last);
      await f.flush();
      await f.tap('旱路');
      await t.ensureVisible(find.text('换一道类似题'));
      await f.flush();
      await f.tap('换一道类似题');
      await t.tap(find.byTooltip('发送'));
      await f.until(() => f.client.requests.length == 2);
      final malformed = _otherQuiz
          .replaceFirst('],0,', '],99,')
          .replaceAll('蓝封', '未展示的错误卡');
      await f.reply(1, '下次留意适用条件。\n\n$malformed');
      await f.until(() => f.client.requests.length == 3);
      await f.complete(2, malformed);
      await f.ask(3, '请再试一次。');
      final wire = jsonEncode(f.client.requests.last.body['messages']);
      for (final item in ['蓝封选哪条', '水路', '旱路', '下次留意适用条件', '请再试一次']) {
        expect(wire, contains(item));
      }
      for (final item in ['未展示的错误卡', '按本题中的约定判断', '首次答对', '卷页.pdf', hidden]) {
        expect(wire, isNot(contains(item)));
      }
      await f.complete(3, '先重新读一遍条件。');
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PDF 讲解追问 · 答错换题后手输要提示，只附当前题面，不带答案或上次作答',
    (t) async {
      final f = await lesson(t);
      await t.ensureVisible(find.text('旱路').last);
      await f.flush();
      await f.tap('旱路');
      await t.ensureVisible(find.text('换一道类似题'));
      await f.flush();
      await f.tap('换一道类似题');
      expect(f.client.requests, hasLength(1));
      await t.tap(find.byTooltip('发送'));
      await f.until(() => f.client.requests.length == 2);
      final earlier = jsonEncode(f.client.requests.last.body['messages']);
      expect(earlier, contains('蓝封选哪条'));
      expect(earlier, isNot(contains('按本题中的约定判断')));
      await f.checked(
        1,
        _otherQuiz
            .replaceAll('蓝封', '银封')
            .replaceAll('水路', '木桥')
            .replaceAll('旱路', '公路')
            .replaceFirst('按本题中的约定判断。', '新题解析标记。'),
      );
      await f.ask(2, '给个提示就好。');
      expect(find.byType(CupertinoActionSheet), findsNothing);
      final prompt = jsonEncode(f.client.requests.last.body['messages']);
      for (final entry in ['银封选哪条', '木桥', '公路', '给个提示就好。']) {
        expect(prompt, contains(entry));
      }
      for (final entry in [
        '新题解析标记',
        '蓝封选哪条',
        '首次答对',
        '卷页.pdf',
        hidden,
        'data:image/',
      ]) {
        expect(prompt, isNot(contains(entry)));
      }
      await f.complete(2, '先找信封的颜色。');
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PDF 讲解追问 · 先问提示再回到原卡答错换题，能继续问新题并回看原页',
    (t) async {
      final f = await lesson(t);
      await t.ensureVisible(find.text('问提示'));
      await f.flush();
      await f.ask(1, '一点提示。');
      await f.complete(1, '先看图中的颜色。');
      await t.ensureVisible(find.text('旱路').last);
      await f.flush();
      await f.tap('旱路');
      await t.ensureVisible(find.text('换一道类似题'));
      await f.flush();
      await f.tap('换一道类似题');
      await t.tap(find.byTooltip('发送'));
      await f.until(() => f.client.requests.length == 3);
      await f.checked(
        2,
        _otherQuiz.replaceAll('蓝封', '银封').replaceAll('水路', '木桥'),
      );
      await f.ask(3, '只要提示。');
      final wire = jsonEncode(f.client.requests.last.body['messages']);
      expect(wire, contains('银封选哪条'));
      expect(wire, contains('木桥'));
      for (final text in [
        '蓝封选哪条',
        '按本题中的约定判断',
        hidden,
        '首次答对',
        'data:image/',
      ]) {
        expect(wire, isNot(contains(text)));
      }
      await f.complete(3, '留意新信封。');
      await f.ask(4, '最后一页有什么不同？');
      expect(
        jsonEncode(f.client.requests.last.body['tools']),
        contains('read_file'),
      );
      await f.complete(4, '看末页第二行。');
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PDF 讲解追问 · 同一会话按需取得原页，图不落入工具结果、历史或下一个问题',
    (t) async {
      final f = await lesson(t);
      await f.ask(1, '我想换到资料后面的例子。');
      final before = jsonEncode(f.client.requests.last.body['messages']);
      expect(before, contains('共 2 个物理页'));
      for (final value in [first, last, 'data:image/', '卷页.pdf']) {
        expect(before, isNot(contains(value)));
      }
      await f.query(1, 'read_file', {'file': 1, 'part': 2});
      final request = f.client.requests.last.body['messages'] as List;
      final wire = jsonEncode(request);
      expect('data:image/jpeg;base64,'.allMatches(wire), hasLength(1));
      expect(wire, contains('物理页码排列：[2]'));
      expect(wire, isNot(contains(first)));
      expect(wire, contains(last));
      for (final row in request.where((row) => row['role'] != 'user')) {
        expect(jsonEncode(row), isNot(contains('data:image/')));
      }
      await f.complete(2, '先看末尾两段之间的联系。');
      final archive = jsonEncode(f.chat!.saved!.toJson());
      for (final value in [first, last, 'data:image/']) {
        expect(archive, isNot(contains(value)));
      }
      await f.ask(3, '再用自己的话说说看。');
      final next = jsonEncode(f.client.requests.last.body['messages']);
      expect(next, contains('先看末尾两段之间的联系'));
      expect(next, isNot(contains('data:image/')));
      expect(next, isNot(contains(last)));
      await f.complete(3, '可以从共同条件入手。');
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  void checkPdfAccess(_ChatFlow f) {
    final request = f.client.requests.last.body;
    final tools = jsonEncode(request['tools']);
    expect(tools, contains('read_file'));
    expect(tools, contains('search_file'));
    for (final tool in [
      'search_context',
      'get_schedule',
      'web_search',
      'update_memory',
    ]) {
      expect(tools, isNot(contains(tool)));
    }
    final text = jsonEncode(request['messages']);
    expect(text, contains('PDF 为 file=1，共 2 个物理页'));
    for (final item in [first, last, hidden, '卷页.pdf', 'data:image/']) {
      expect(text, isNot(contains(item)));
    }
  }

  for (final validQuiz in [false, true]) {
    testWidgets(
      'PDF 讲解追问 · 原页授权首答计算后图解失败，保留可见正文，练习有效 $validQuiz',
      (t) async {
        const privateText = '无效图中的未显示标签';
        final f = await lesson(
          t,
          calculated: true,
          repeatInvalidQuiz: !validQuiz,
          extra: _block('<unknown>$privateText</unknown>\n'),
          quiz: validQuiz
              ? _otherQuiz
              : _otherQuiz.replaceFirst('],0,', '],99,'),
        );
        final next = validQuiz ? 2 : 3;
        expect(f.client.requests, hasLength(next));
        final lastAnswer = f.chat!.saved!.messages.last;
        expect(lastAnswer['applicationNote'], '有 1 处图解无法显示。');
        await f.ask(next, '我还没弄懂，可以从书上举个不同的例子吗？');
        checkPdfAccess(f);
        final rows = f.client.requests.last.body['messages'] as List;
        final text = jsonEncode(rows);
        final quote = rows.singleWhere(
          (row) =>
              row['role'] == 'user' &&
              row['content'].toString().contains('PDF 为 file=1，共 2 个物理页'),
        );
        expect(quote['content'], contains(explanation));
        // 应用说明会独立报告图解错误，不能进入引用的用户资料。
        expect(quote['content'], isNot(contains('图解无法显示。')));
        for (final item in [privateText, '按本题中的约定判断']) {
          expect(text, isNot(contains(item)));
        }
        await f.query(next, 'read_file', {'file': 1, 'part': 2});
        final page = jsonEncode(f.client.requests.last.body['messages']);
        expect(page, contains('物理页码排列：[2]'));
        expect(page, contains(last));
        await f.complete(next + 1, '原件中的例子可从结尾看起。');
        expect(t.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  testWidgets(
    'PDF 讲解追问 · 区域描述不丢换题数据，具体住址仍不能引用',
    (t) async {
      final f = await lesson(t);
      await f.ask(1, '换一题');
      const stem = '两个区域之间有水陆两条路线，耗时分别为三天和五天。哪条更快？';
      const address = '和平区新城路12号';
      final quiz = _otherQuiz
          .replaceFirst('题设规定蓝封走水路。蓝封选哪条？', stem)
          .replaceFirst('旱路', address);
      await f.checked(1, quiz);
      await f.ask(2, '只给提示');
      final wire = jsonEncode(f.client.requests.last.body['messages'].last);
      expect(wire, contains(stem));
      expect(wire, contains('选项未摘录'));
      expect(wire, isNot(contains(address)));
      expect(wire, isNot(contains('按本题中的约定判断')));
      await f.complete(2, '比较两段航程的用时。');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PDF 讲解追问 · 一个选项不能引用时仍保留安全题干并隐去整组选项',
    (t) async {
      final f = await lesson(t);
      await f.ask(1, '换一题');
      const hiddenChoice = '详细地址：甲栋三单元';
      final quiz = _otherQuiz
          .replaceAll('蓝封', '红签')
          .replaceFirst('旱路', hiddenChoice);
      await f.checked(1, quiz);
      await f.ask(2, '帮我想想');
      checkPdfAccess(f);
      final wire = jsonEncode(f.client.requests.last.body['messages'].last);
      expect(wire, contains('红签选哪条'));
      expect(wire, contains('选项未摘录'));
      expect(wire, isNot(contains(hiddenChoice)));
      expect(wire, isNot(contains('按本题中的约定判断')));
      await f.complete(2, '再想想题干中说的方向。');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PDF 讲解追问 · 原页授权连续换题当轮和手输再问都能查页',
    (t) async {
      final f = await lesson(t);
      for (final i in [1, 2]) {
        await f.tap('旱路');
        await f.tap('换一道类似题');
        await t.tap(find.byTooltip('发送'));
        await f.until(() => f.client.responses[i].events.hasListener);
        checkPdfAccess(f);
        final wire = jsonEncode(f.client.requests.last.body['messages']);
        expect(wire, contains(i == 1 ? '蓝封选哪条' : '票据1选哪条'));
        expect(wire, isNot(contains('按本题中的约定判断')));
        await f.checked(i, _otherQuiz.replaceAll('蓝封', '票据$i'));
      }
      await f.ask(3, '请按原件再确认一下。');
      checkPdfAccess(f);
      await f.query(3, 'read_file', {'file': 1, 'part': 2});
      final text = jsonEncode(f.client.requests.last.body['messages']);
      expect(text, contains('物理页码排列：[2]'));
      expect(text, contains(last));
      expect(text, isNot(contains(first)));
      await f.complete(4, '已查阅原页。');
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PDF 讲解追问 · 原页授权在一次追问失败后保留，不重放失败答复或工具',
    (t) async {
      final f = await lesson(t);
      final failed = _Response(400)
        ..chunk('{"error":{"message":"invalid response style"}}');
      f.client.responses[1] = failed;
      unawaited(failed.events.close());
      await f.ask(1, '这一句未能回答的问题只发一次。');
      await f.until(() => find.byTooltip('停止').evaluate().isEmpty);
      expect(f.chat!.saved!.messages.last['failed'], isTrue);
      await f.ask(2, '看最后一页。');
      checkPdfAccess(f);
      final text = jsonEncode(f.client.requests.last.body['messages']);
      expect(text, isNot(contains('未能回答的问题')));
      expect(text, isNot(contains('invalid response style')));
      await f.complete(2, '先看段落之间的关系。');
      await f.ask(3, '再换个角度。');
      checkPdfAccess(f);
      await f.complete(3, '可以换个角度看。');
      expect(t.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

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
      await f.ask(1, ask);
      final shown =
          f.client.requests.last.body['messages'].last['content'] as String;
      expect(shown, contains('先看第一步'));
      expect('〔公式略〕'.allMatches(shown), hasLength(2));
      expect(shown, contains('计算时用 d 表示两地距离'));
      expect(shown, contains('〔表格略〕'));
      final request = jsonEncode(f.client.requests.last.body['messages']);
      for (final value in [shown, request]) {
        expect(value, contains('再看第二步'));
        for (final n in ['8127', '8129', '6471', '6473', '3847']) {
          expect(value, isNot(contains(n)));
        }
      }
      await f.complete(1, '先想想数量的单位。');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  for (final action in ['暂停', '切换页面', '切换工作区']) {
    testWidgets(
      'PDF 讲解追问 · $action 后不能重用讲解，保留未发送的草稿',
      (t) async {
        final f = await lesson(t);
        await t.enterText(find.byType(TextField).first, ask);
        await t.pumpAndSettle();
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
        expect(f.client.requests, hasLength(1));
        expect(
          t.widget<TextField>(find.byType(TextField).first).controller!.text,
          ask,
        );
        expect(t.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  testWidgets('PDF 首轮确认 · 撤销时保留后来打开的弹层', (t) async {
    final f = await open(t);
    final ctx = t.element(find.text('发送全部正文'));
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
    expect(find.text('发送全部正文', skipOffstage: false), findsNothing);
    await f.tap('关闭提示');
    expect(await other, isTrue);
    await f.mount();
    await t.pumpAndSettle();
    expect(find.text('发送全部正文'), findsNothing);
    expect(f.client.requests, isEmpty);
    expect(t.takeException(), isNull);
  }, variant: ios);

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
      await f.ask(1, ask);
      expect(find.text('带上讲解发送'), findsNothing);
      expect(
        jsonEncode(f.client.requests.last.body['tools']),
        isNot(contains('read_file')),
      );
      final wire = jsonEncode(f.client.requests.last.body['messages']);
      for (final name in [explanation, hidden, '卷页.pdf', note]) {
        expect(wire, isNot(contains(name)));
      }
      await f.complete(1, '请告诉我条件。');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PDF 讲解追问 · 不等式和附件名不打断讲解，遇到无法摘录的内容仍能同源查页',
    (t) async {
      final f = await lesson(t, extra: '见卷页.pdf 的示意图，i < n 时先画表。');
      await f.ask(1, '为什么到最后就停了？');
      final req = f.client.requests.last.body;
      final wire = jsonEncode(req['messages']);
      expect(wire, contains('共 2 个物理页'));
      expect(wire, contains('i < n'));
      expect(wire, contains(explanation));
      expect(wire, isNot(contains('卷页.pdf')));
      expect(wire, isNot(contains(hidden)));
      await f.complete(1, '[一条链接](https://example.org/private)');
      await f.ask(2, '再看最后一页的例子。');
      final next = f.client.requests.last.body;
      expect(jsonEncode(next['tools']), contains('read_file'));
      final nextWire = jsonEncode(next['messages']);
      expect(nextWire, contains('共 2 个物理页'));
      for (final piece in [
        first,
        last,
        hidden,
        'example.org/private',
        'data:image/',
      ]) {
        expect(nextWire, isNot(contains(piece)));
      }
      await f.complete(2, '请先看最后一段的数字。');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'PDF 讲解追问 · 链接和非展示数据不能成为引用',
    (t) async {
      final f = await lesson(t, extra: '[更多](https://example.org/private)');
      await f.ask(1, ask);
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
      await f.complete(1, '请告诉我条件。');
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
        await f.until(() => find.text('整份图文 · 全 2 页').evaluate().isNotEmpty);
        expect(find.text('选择 PDF 页图'), findsNothing);
        if (!whole) {
          await t.pumpAndSettle();
          await t.ensureVisible(find.text('整份图文 · 全 2 页'));
          expect(find.text('整份图文 · 全 2 页').hitTestable(), findsOneWidget);
          await f.tap('整份图文 · 全 2 页');
          await f.until(
            () => find.text('第 2 页').hitTestable().evaluate().isNotEmpty,
          );
          expect(find.textContaining(scan ? '没有文字层' : '默认附全文'), findsOneWidget);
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
          expect(find.textContaining('正文和页图'), findsOneWidget);
          expect(find.textContaining('接续'), findsOneWidget);
          expect(find.textContaining('额外费用'), findsOneWidget);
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
