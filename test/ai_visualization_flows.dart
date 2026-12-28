part of 'ai_lesson_test.dart';

final _visualSwitch = find.byKey(const ValueKey('config-visualization-switch'));

Future<void> _openVisualSettings(_ChatFlow flow) async {
  final t = flow.tester;
  await t.tap(find.byTooltip('对话列表'));
  await flow.until(() => find.byTooltip('配置').evaluate().isNotEmpty);
  await t.pumpAndSettle();
  await t.tap(find.byTooltip('配置'));
  await t.pumpAndSettle();
  expect(find.text('AI 设置'), findsOneWidget);
  await t.scrollUntilVisible(_visualSwitch, 180, maxScrolls: 12);
  await t.pumpAndSettle();
  expect(find.text('可视化'), findsOneWidget);
}

Future<void> _toggleVisuals(_ChatFlow flow, bool enabled) async {
  final t = flow.tester;
  await _openVisualSettings(flow);
  bool value() => t.widget<IosSwitch>(_visualSwitch).value;
  expect(value(), !enabled);
  await t.tap(_visualSwitch);
  await flow.until(() => value() == enabled);
  await t.pumpAndSettle();
  await t.tap(find.byTooltip('返回'));
  await t.pumpAndSettle();
  expect(find.text('AI 设置'), findsNothing);
}

void _visualizationSettingsTests() {
  if (!aiBuiltinEnabled) {
    testWidgets('可视化开关在商店版不可用，手动粘贴预览仍可使用', (t) async {
      final f = _ChatFlow(t, [], chat: _MemoryChat({'visualization': false}));
      await f.start(configured: false);
      await t.tap(find.byTooltip('对话列表'));
      await t.pumpAndSettle();
      expect(find.byTooltip('陪伴形象'), findsOneWidget);
      expect(find.byTooltip('配置'), findsNothing);
      expect(_visualSwitch, findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '```html\n<p>手动预览</p>\n```');
      await t.pump();
      await t.tap(find.byTooltip('预览回复'));
      await t.pumpAndSettle();
      expect(find.text('打开预览'), findsOneWidget);
      expect(f.client.requests, isEmpty);
    });
    return;
  }

  testWidgets('可视化开关默认开启，未配接口也能保存，重启不改变陪伴和权限', (t) async {
    final dir = (await t.runAsync(() async {
      final root = await Directory('build').create(recursive: true);
      return root.createTemp('visualization-prefs-');
    }))!;
    addTearDown(() => dir.delete(recursive: true));
    ChatStorage storage() => ChatStorage(root: dir);
    const prefs = {
      'pet': 'off',
      'memory_enabled': false,
      'disabled_capabilities': ['readSchedule'],
    };
    await t.runAsync(() => storage().savePrefs(prefs));
    for (final enabled in [false, true]) {
      final f = _ChatFlow(t, [], disk: storage());
      await f.start(configured: false);
      if (enabled) {
        t.view.physicalSize = const Size(320, 600);
        await t.pumpWidget(
          _app(
            t.widget<AssistantPage>(find.byType(AssistantPage)),
            brightness: Brightness.dark,
            scale: 1.5,
          ),
        );
        await t.pumpAndSettle();
      }
      await _toggleVisuals(f, enabled);
      // 开关先刷新，磁盘写入在其后。等同一存储的写队列完成，再由新实例读回。
      var persisted = false;
      unawaited(f.disk!.prefs().then((_) => persisted = true));
      await f.until(() => persisted);
      final saved = (await t.runAsync(() => storage().prefs()))!;
      expect(saved['visualization'] ?? true, enabled);
      for (final entry in prefs.entries) {
        expect(saved[entry.key], entry.value);
      }
      expect(f.client.requests, isEmpty);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    }
  });
}

void _visualizationFlows() {
  void checkRequest(_Request request) {
    // 检查线上协议的原始字节，覆盖系统前缀、本轮说明、工具定义与历史。
    final raw = utf8.decode(request.wire);
    for (final marker in [
      '咕嘎图解手册',
      'guga-patch',
      '```guga',
      '网页作品只能用',
      '直接嵌在回答里',
      '图解原件',
      '"figure"',
      '{@const file_table=',
    ]) {
      expect(raw.contains(marker), isFalse, reason: marker);
    }
    expect(request.body['messages'].first['role'], 'system');
    expect(request.body['messages'].first['content'], contains('Markdown'));
  }

  void checkSafe(String text) {
    for (final marker in ['```guga', '<text>', '{@const', '未展示的单元格', '补丁内部值']) {
      expect(text, isNot(contains(marker)));
    }
  }

  _Chat disabled() => _MemoryChat({
    'memory_enabled': false,
    'auto_memory': false,
    'visualization': false,
  });

  const data = '{@const file_table=[{"备注":"未展示的单元格"}]}\n';
  const figure = '```guga\n$data<text>{file_table[0].备注}</text>\n```';
  testWidgets('可视化关闭只影响新回答，流式、存档与重新开启都保留原图和普通代码', (t) async {
    final chat = _MemoryChat({'memory_enabled': false, 'auto_memory': false});
    final f = _ChatFlow(t, [_Response(200), _Response(200)], chat: chat);
    const history = '旧结论。\n\n```guga\n<text>往期图解</text>\n```';
    chat.initial = ChatSession(f.store.book.active.id)
      ..title = '之前的例子'
      ..provider = 'https://example.org'
      ..messages = [
        {'role': 'user', 'content': '以前的提问'},
        {'role': 'assistant', 'content': history, 'uiLanguage': 'v2'},
      ];
    Future<void> openHistory() async {
      await t.tap(find.byTooltip('对话列表'));
      await t.pumpAndSettle();
      await f.tap(chat.initial!.title);
      expect(find.text('往期图解'), findsOneWidget);
    }

    void checkView() {
      expect(find.byType(GugaLangView), findsOneWidget);
      expect(find.byType(GugaUiRenderer), findsNothing);
      expect(find.byType(HtmlInline), findsNothing);
      expect(find.byType(PageCard), findsNothing);
      expect(find.text('正在生成页面…'), findsNothing);
      checkSafe(_reading(t));
      checkSafe(t.widget<Answer>(find.byType(Answer).last).text);
      expect(find.textContaining('普通开头', findRichText: true), findsWidgets);
    }

    await f.start();
    await openHistory();
    await _toggleVisuals(f, false);
    await f.ask(0, '修改刚才的图');
    final request = f.client.requests.single;
    checkRequest(request);
    final raw = utf8.decode(request.wire);
    expect(raw, contains('旧结论'));
    expect(raw, isNot(contains('<text>往期图解')));
    final stream = f.client.responses.first;
    stream.delta('**普通开头**\n\n```gu');
    await f.flush();
    final partial = t.widget<Answer>(find.byType(Answer).last);
    expect(partial.streaming, isTrue);
    expect(partial.text, isNot(contains('```gu')));
    stream.delta('ga\n$data<text>{file_table[0].备注}');
    await f.flush();
    checkView();
    stream.delta(
      '</text>\n```\n\n```guga-patch\n[["甲","补丁内部值"]]\n```\n\n'
      '```html\n<title>意外网页</title><p>示例</p>\n```\n',
    );
    await f.flush();
    checkView();
    await f.reply(0, '\n```dart\nprint(42);\n```\n\n保留结尾。');
    await f.waitForFigure();
    checkView();
    expect(f.client.requests, hasLength(1));
    final saved = chat.saved!.messages;
    expect(saved[1]['content'], history);
    checkSafe(jsonEncode(saved.last));
    expect(saved.last['visualization'], isFalse);
    expect(saved.last['content'], contains('print(42);'));
    expect(saved.last['content'], contains('保留结尾'));
    expect(saved.last['figureImages'], isNull);
    await t.pumpWidget(const SizedBox());
    chat.initial = chat.saved;
    await f.mount();
    await t.pumpAndSettle();
    await openHistory();
    checkView();
    await _toggleVisuals(f, true);
    checkView();
    await f.ask(1, '再来一个示例');
    final restored = utf8.decode(f.client.requests.last.wire);
    expect(restored, contains('咕嘎图解手册'));
    expect(restored, contains('guga-patch'));
    expect(restored, isNot(contains('未展示的单元格')));
    await f.reply(1, _block('<text>重新开启的图解</text>\n'));
    await f.waitForFigure();
    expect(find.text('重新开启的图解'), findsOneWidget);
    expect(chat.saved!.messages[1]['content'], history);
    expect(t.takeException(), isNull);
  });

  testWidgets('可视化关闭仍可确认并发送图片，只有异常图解时可读且不额外请求', (t) async {
    final chat = disabled();
    final f = _ChatFlow(
      t,
      [_Response(200)],
      chat: chat,
      photos: FakePhotoLibrary(),
    );
    await f.start();
    await t.tap(find.byTooltip('添加附件').first);
    await t.pumpAndSettle();
    await f.tap('照片');
    await t.pumpAndSettle();
    await t.tap(find.byType(PhotoTile).first);
    await t.pumpAndSettle();
    await f.send('帮我看看照片');
    expect(f.client.requests, isEmpty);
    expect(find.text('发送本轮附件？'), findsOneWidget);
    await f.tap('继续');
    final request = f.client.requests.single;
    checkRequest(request);
    final content = request.body['messages'].last['content'] as List;
    expect(content.where((c) => c['type'] == 'image_url'), hasLength(1));
    await f.reply(0, figure);
    await f.waitForFigure();
    final reply = chat.saved!.messages.last;
    checkSafe(jsonEncode(reply));
    expect(reply['content'], contains('可视化已关闭'));
    expect(find.textContaining('可视化已关闭', findRichText: true), findsWidgets);
    expect(find.byType(GugaLangView), findsNothing);
    expect(find.byType(SentImages), findsOneWidget);
    expect(chat.saved!.messages.first['images'], hasLength(1));
    expect(chat.images, hasLength(1));
    expect(f.client.requests, hasLength(1));
  });

  testWidgets('可视化关闭后可查询空档，中断快照和手动停止不存入半截图解', (t) async {
    final chat = disabled();
    final f = _ChatFlow(t, [_Response(200), _Response(200)], chat: chat);
    f.store.book.active.start = DateTime(2027, 5, 3);
    await f.start();
    await f.ask(0, '周一有空吗');
    // 工具前的正文和思考也会进入过程记录及下一包，不能只清理最终回答。
    final thought = jsonEncode('先查课表。\n\n$figure');
    f.client.responses.first
      ..chunk(
        'data: {"choices":[{"delta":{"reasoning_content":$thought}}]}\n\n',
      )
      ..delta('查询中。\n\n$figure');
    await f.query(0, 'find_free_time', {
      'from': '2027-05-03',
      'to': '2027-05-03',
    });
    for (final request in f.client.requests) {
      checkRequest(request);
    }
    final second = utf8.decode(f.client.requests.last.wire);
    expect(second, contains('查询中'));
    checkSafe(second);
    f.client.responses.last.delta(
      '已核对时间。\n\n```guga\n$data<text>{find_free_time["2027-05-03"]}',
    );
    await f.flush();
    expect(find.byType(GugaLangView), findsNothing);
    checkSafe(t.widget<Answer>(find.byType(Answer).last).text);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      t.binding.handleAppLifecycleStateChanged(state);
    }
    await t.pump();
    void checkSnapshot() {
      final reply = chat.saved!.messages.last;
      expect(reply['interrupted'], isTrue);
      expect(reply['visualization'], isFalse);
      expect(reply['content'], contains('查询中'));
      expect(reply['content'], contains('已核对时间'));
      checkSafe(jsonEncode(reply));
    }

    checkSnapshot();
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(state);
    }
    await t.pump();
    await t.tap(find.byTooltip('停止'));
    await f.flush();
    await f.reply(1, '</text>\n```\n\n迟到的结尾');
    checkSnapshot();
    expect(chat.saved!.messages.last['stopped'], isTrue);
    expect(chat.saved!.messages.last['content'], isNot(contains('迟到的结尾')));
  });
}
