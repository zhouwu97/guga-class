part of 'ai_lesson_test.dart';

const _narrativeCourse = '''
先从叙述者能知道什么入手。
```guga-study
{"title":"叙述视角","lessons":[{"title":"叙述者","summary":"分清谁在讲故事。","example":"他走进花园。","questions":[["哪个是第一人称？",["他","我"],1,"我以亲历者的身份讲述。"]]},{"title":"视野","questions":[["谁能知道所有人的内心？",["全知叙述者","有限视角叙述者"],0,"全知视角可跨人物。"]]}]}
```''';

const _otherQuiz = '''
```guga-study
{"title":"雾屿邮路的颜色约定","questions":[["题设规定蓝封走水路。蓝封选哪条？",["水路","旱路"],0,"按本题中的约定判断。"]]}
```''';

String _studyResult(List<int> answers) => jsonEncode([
  for (final (i, answer) in answers.indexed)
    {
      'id': i,
      'answers': [answer],
    },
]);

extension on _ChatFlow {
  Future<void> scoreAction(String label) async {
    final menu = find.byTooltip('成绩操作').last;
    await tester.ensureVisible(menu);
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tap(label);
    await tester.pumpAndSettle();
  }

  Future<void> checked(
    int index,
    String body, [
    List<int> answers = const [0],
  ]) async {
    final before = client.studyChecks.length;
    client.studyResult = _studyResult(answers);
    await complete(index, body);
    expect(client.studyChecks, hasLength(before + 1));
    final rows = client.studyChecks.last.body['messages'] as List;
    expect(rows.last['content'], contains('练习核对资料'));
  }
}

Future<void> _selectStudyFile(_ChatFlow f, String contents) async {
  final t = f.tester;
  final bytes = utf8.encode(contents);
  final file = (await t.runAsync(() async {
    final dir = await Directory.systemTemp.createTemp('guga-study-files');
    return File('${dir.path}/邮路.csv').writeAsBytes(bytes);
  }))!;
  addTearDown(() async {
    await file.delete();
    await file.parent.delete();
  });
  FilePicker.platform = _TablePicker(
    PlatformFile(name: '邮路.csv', path: file.path, size: bytes.length),
  );
  await t.tap(find.byTooltip('添加附件').first);
  await t.pumpAndSettle();
  await f.tap('文件');
  await f.until(() => find.byType(ComposerAttachments).evaluate().isNotEmpty);
}

void _studyFlows() {
  _studyCheckFlows();
  const outside = '每三盒扎一束。余下的单独包。';
  const hidden = '图中的白鹭';
  final chart = _block('<text>$hidden</text>\n');
  final explanation = find.byTooltip('引用说明');
  Future<_ChatFlow> explained(
    WidgetTester t,
    String answer, {
    bool calculate = false,
  }) async {
    final f = _ChatFlow(
      t,
      List.generate(4, (_) => _Response(200)),
      chat: _Chat(),
    );
    await f.start();
    await _selectStudyFile(f, '名称,编号\n附件内另有备注,3508');
    await t.tap(find.byTooltip('发送'));
    await f.flush();
    await f.tap('继续');
    await f.until(() => f.client.requests.length == 1);
    await f.query(0, 'read_file', {'file': 1, 'part': 1});
    if (calculate) {
      await f.query(1, 'calculate', {
        'expr': {
          'op': 'mod',
          'args': [10, 3],
        },
      });
    }
    if (answer.contains(_otherQuiz)) {
      await f.checked(calculate ? 2 : 1, answer);
    } else {
      await f.complete(calculate ? 2 : 1, answer);
    }
    await f.waitForFigure();
    return f;
  }

  Future<void> preview(_ChatFlow f) async {
    final t = f.tester;
    expect(explanation, findsOneWidget);
    await t.ensureVisible(explanation);
    await t.pumpAndSettle();
    await t.tap(explanation);
    await t.pumpAndSettle();
  }

  testWidgets('引用说明 · 最新文档图可预览取消，只发送确认的解释与追加问题', (t) async {
    final f = await explained(t, '$chart\n$outside');
    final editor = find.byType(TextField).first;
    String draft() => t.widget<TextField>(editor).controller!.text;
    await preview(f);
    expect(find.textContaining('只引用下方说明'), findsOneWidget);
    await f.tap('取消');
    expect(draft(), isEmpty);
    expect(f.client.requests, hasLength(2));
    await preview(f);
    await f.tap('加入草稿');
    expect(draft(), contains(outside));
    for (final term in [hidden, '邮路.csv', '附件内另有备注', '<text>']) {
      expect(draft(), isNot(contains(term)));
    }
    expect(f.client.requests, hasLength(2));
    const follow = '改成每四盒一束，十盒需要几束？';
    await f.ask(2, '${draft()}$follow');
    final req = f.client.requests.last.body;
    final sent = jsonEncode(req['messages']);
    expect(sent, contains(outside));
    expect(sent, contains(follow));
    for (final term in [hidden, '邮路.csv', '附件内另有备注']) {
      expect(sent, isNot(contains(term)));
    }
    final tools = jsonEncode(req['tools']);
    for (final tool in [
      'read_file',
      'search_context',
      'web_search',
      'get_schedule',
      'update_memory',
    ]) {
      expect(tools, isNot(contains(tool)));
    }
    await f.complete(2, '需要三束。');
    final row = f.chat!.saved!.messages[2];
    expect(row['studyIntent'], 'quote');
    expect(row['excludeFromReview'], isTrue);
    expect(row['typedReviewOrigin'], isNull);
    expect(find.byTooltip('引用说明'), findsNothing);
    await f.ask(3, '说说剧本结构。');
    final subsequent = jsonEncode(f.client.requests.last.body['messages']);
    for (final term in [outside, hidden, '邮路.csv', follow, '需要三束。']) {
      expect(subsequent, isNot(contains(term)));
    }
    await f.complete(3, '好的。');
  });

  testWidgets('引用说明 · 同轮计算可用，重开旧记录只保留原回答', (t) async {
    final f = await explained(t, '$chart\n$outside', calculate: true);
    expect(explanation, findsOneWidget);
    final chat = f.chat!;
    chat.initial = chat.saved!..title = '归档说明';
    await t.pumpWidget(const SizedBox.shrink());
    await f.mount();
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('对话列表'));
    await t.pumpAndSettle();
    await f.tap('归档说明');
    expect(find.textContaining(outside, findRichText: true), findsWidgets);
    expect(explanation, findsNothing);
    expect(f.client.requests, hasLength(3));
  });

  testWidgets('引用说明 · 窄屏大字时仍紧邻复制，不遮挡预览与确认', (t) async {
    final f = await explained(t, '$chart\n**$outside**');
    _size(t, const Size(320, 660));
    await t.pumpWidget(
      _app(
        AssistantPage(f.store, storage: f.chat, studyPlanStore: f.plans),
        brightness: _responses ? Brightness.dark : Brightness.light,
        scale: 1.55,
      ),
    );
    await t.pumpAndSettle();
    final copy = find.byTooltip('复制回答');
    await t.ensureVisible(explanation);
    await t.pumpAndSettle();
    expect(explanation.hitTestable(), findsOneWidget);
    expect(t.getCenter(copy).dy, t.getCenter(explanation).dy);
    await preview(f);
    expect(find.textContaining('**'), findsNothing);
    await f.tap('加入草稿');
    expect(
      t.widget<TextField>(find.byType(TextField).first).controller!.text,
      contains(outside),
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('引用说明 · 已选文件不覆盖，未点击后续提问不允许取回说明或原图', (t) async {
    final f = await explained(t, '$chart\n$outside');
    await _selectStudyFile(f, '新增,内容\n另一份,187');
    await preview(f);
    expect(find.byType(ComposerAttachments), findsOneWidget);
    expect(find.text('加入草稿'), findsNothing);
    expect(f.client.requests, hasLength(2));
    await t.tap(find.bySemanticsLabel('移除').first);
    await t.pumpAndSettle();
    await f.ask(2, '把每束改成四盒。');
    final body = jsonEncode(f.client.requests.last.body['messages']);
    for (final term in [outside, hidden, '邮路.csv', '附件内另有备注']) {
      expect(body, isNot(contains(term)));
    }
    await f.complete(2, '请说明其余条件。');
    expect(explanation, findsNothing);
  });

  testWidgets('引用说明 · 保留输入，改写后切走仍不能误发，清空恢复普通提问', (t) async {
    final f = await explained(t, '$chart\n$outside');
    final editor = find.byType(TextField).first;
    String draft() => t.widget<TextField>(editor).controller!.text;
    await t.enterText(editor, '尚未完成的草稿');
    await preview(f);
    expect(draft(), '尚未完成的草稿');
    expect(find.text('加入草稿'), findsNothing);
    await t.enterText(editor, '');
    await preview(f);
    await f.tap('加入草稿');
    await t.enterText(editor, '每三盒可扎一束，其余单独包。怎么标价？');
    await f.mount(active: false);
    await f.flush();
    await f.mount();
    await f.flush();
    await t.tap(find.byTooltip('发送'));
    await f.flush();
    expect(f.client.requests, hasLength(2));
    expect(find.textContaining('引用已失效'), findsOneWidget);
    expect(draft(), contains('标价'));
    await t.enterText(editor, '');
    await f.ask(2, '讲讲编织。');
    await f.complete(2, '可以。');
    expect(f.chat!.saved!.messages[2]['studyIntent'], isNull);
  });

  for (final (kind, extra) in [
    ('纯图', ''),
    ('网页', '<html>保密标签</html>'),
    ('代码', '~~~dart\nprint(47);\n~~~'),
    ('测验', _otherQuiz),
    ('文件名', '来自邮**路**.csv 原文'),
    ('半截图', '~~~guga\n<text>未完成'),
    ('表格', '|种类|备注|\n|---|---|\n|甲|隐列|'),
  ]) {
    testWidgets('引用说明 · $kind 不提供入口', (t) async {
      await explained(t, '$chart\n$extra');
      expect(explanation, findsNothing);
    });
  }

  testWidgets('引用边界 · 从中断消息恢复输入保留来源，不能把资料与手写混输变成普通提问', (t) async {
    const result = '首次答对 1 / 2 题';
    final chat = _SeedChat(
      (term) => ChatSession(term)
        ..title = '未答完的练习'
        ..provider = 'https://example.org'
        ..messages = [
          {'role': 'user', 'content': '旧要求'},
          {'role': 'assistant', 'content': '旧回答'},
          {
            'role': 'user',
            'content': '请解释$result。',
            'studyIntent': 'quote',
            'studySpans': [
              [3, 3 + result.length],
            ],
            'failed': true,
          },
          {
            'role': 'assistant',
            'content': '上次回复已中断',
            'failed': true,
            'stopped': true,
          },
        ],
    );
    final f = _ChatFlow(t, [_Response(200)], chat: chat);
    await f.start();
    await t.tap(find.byTooltip('对话列表'));
    await t.pumpAndSettle();
    await f.tap('未答完的练习');
    await f.tap('恢复输入');
    expect(f.client.requests, isEmpty);
    await f.ask(0, '先给我建议。\n$result，应该怎么复盘？');
    final wire = utf8.decode(f.client.requests.single.wire);
    expect(wire, contains(result));
    expect(wire, isNot(contains('旧要求')));
    await f.complete(0, '好。');
    expect(
      chat.saved!.messages.lastWhere((m) => m['role'] == 'user')['studyIntent'],
      'quote',
    );
  });

  testWidgets('引用边界 · 去掉标题引号后清空上下文仍挡住原题，整段改写可发送', (t) async {
    final f = _ChatFlow(t, [_Response(200), _Response(200)], chat: _Chat());
    await f.start();
    await f.ask(0, '给我出题。');
    await f.checked(0, _otherQuiz);
    await f.tap('引用本课');
    final editor = find.byType(TextField).first;
    await t.enterText(editor, '雾屿邮路的颜色约定\n换个角度讲。');
    await t.tap(find.byTooltip('更多'));
    await f.flush();
    await f.tap('上下文');
    await f.tap('清空上下文，保留历史');
    await t.tap(find.byTooltip('发送'));
    await f.flush();
    expect(f.client.requests, hasLength(1));
    expect(find.textContaining('引用已失效'), findsOneWidget);
    await f.ask(1, '先来讲讲木刻。');
    await f.complete(1, '好。');
    expect(f.chat!.saved!.messages[2]['studyIntent'], isNull);
  });

  testWidgets('引用边界 · 单字标题仍可单行引用，手输整段含同字不被误锁', (t) async {
    final f = _ChatFlow(t, [_Response(200), _Response(200)], chat: _Chat());
    await f.start();
    await f.ask(0, '出一道辨析题。');
    await f.checked(0, _otherQuiz.replaceFirst('雾屿邮路的颜色约定', '水'));
    await f.tap('引用本课');
    final editor = find.byType(TextField).first;
    await t.enterText(editor, '水');
    await f.mount(active: false);
    await f.flush();
    await f.mount();
    await f.flush();
    await t.tap(find.byTooltip('发送'));
    await f.flush();
    expect(f.client.requests, hasLength(1));
    expect(find.textContaining('引用已失效'), findsOneWidget);
    await f.ask(1, '今天想练水彩。\n选什么纸？');
    await f.complete(1, '好。');
    expect(f.chat!.saved!.messages[2]['studyIntent'], isNull);
  });

  testWidgets('引用边界 · 从练习记录跨课起草仅引用点选题干', (t) async {
    final f = _ChatFlow(
      t,
      List.generate(3, (_) => _Response(200)),
      chat: _Chat(),
    );
    await f.start();
    await f.ask(0, '给我出题。');
    await f.checked(0, _narrativeCourse, [1, 0]);
    await f.ask(1, '再来一组。');
    await f.checked(1, _otherQuiz);
    await t.tap(find.byTooltip('对话列表'));
    await t.pumpAndSettle();
    for (final label in ['练习记录', '叙述视角', '1. 叙述者', '问提示']) {
      await f.tap(label);
      await t.pumpAndSettle();
    }
    final editor = find.byType(TextField).first;
    expect(t.widget<TextField>(editor).controller!.text, contains('哪个是第一人称？'));
    expect(f.client.requests, hasLength(2));
    await f.ask(2, '哪个是第一人称？我先看哪些词？');
    final wire = utf8.decode(f.client.requests.last.wire);
    expect(wire, contains('哪个是第一人称？'));
    expect(wire, isNot(contains('雾屿邮路的颜色约定')));
    expect(wire, isNot(contains('我以亲历者的身份讲述。')));
    expect(wire, isNot(contains('studySpans')));
    await f.complete(2, '看看称谓。');
    expect(f.chat!.saved!.messages[4]['studyIntent'], 'quote');
  });

  testWidgets('引用边界 · 清空上下文后旧题不能重发，改为普通提问仍可编辑发送', (t) async {
    final f = _ChatFlow(
      t,
      List.generate(3, (_) => _Response(200)),
      chat: _Chat(),
    );
    await f.start();
    await f.ask(0, '给我出题。');
    await f.checked(0, _otherQuiz);
    await f.tap('问提示');
    await t.tap(find.byTooltip('发送'));
    await f.until(() => f.client.requests.length == 2);
    await f.complete(1, '上次的答复。');
    await t.tap(find.byTooltip('更多'));
    await f.flush();
    await f.tap('上下文');
    await f.tap('清空上下文，保留历史');
    Future<void> action(String label) async {
      final target = find.byTooltip(label).last;
      await t.ensureVisible(target);
      await f.flush();
      await t.tap(target);
      await t.pumpAndSettle();
    }

    await action('重新发送');
    expect(f.client.requests, hasLength(2));
    expect(find.textContaining('引用已失效'), findsOneWidget);
    await action('编辑消息');
    final editor = find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(TextField),
    );
    await t.enterText(editor, '现在讲讲木刻。');
    await f.tap('重新发送');
    await f.until(() => f.client.requests.length == 3);
    final wire = utf8.decode(f.client.requests.last.wire);
    expect(wire, isNot(contains('上次的答复')));
    expect(wire, isNot(contains('雾屿邮路的颜色约定')));
    await f.complete(2, '好。');
    expect(f.chat!.saved!.messages[2]['studyIntent'], isNull);
  });

  for (final entry in ['引用本课', '问提示', '用成绩追问']) {
    testWidgets('引用边界 · $entry 切走或清空后失效，清空草稿后仍可手输', (t) async {
      final f = _ChatFlow(t, [_Response(200), _Response(200)], chat: _Chat());
      await f.start();
      await f.ask(0, '给我出一道辨析题。');
      await f.checked(0, _otherQuiz);
      if (entry == '用成绩追问') {
        await f.tap('旱路');
        await f.tap('查看成绩');
        await f.scoreAction(entry);
      } else {
        await f.tap(entry);
      }
      final editor = find.byType(TextField).first;
      final text = t.widget<TextField>(editor).controller!.text;
      expect(text, isNotEmpty);
      if (entry == '引用本课') {
        await t.tap(find.byTooltip('更多'));
        await f.flush();
        await f.tap('上下文');
        await f.tap('清空上下文，保留历史');
      } else {
        await f.mount(active: false);
        await f.flush();
        await f.mount();
        await f.flush();
      }
      await t.tap(find.byTooltip('发送'));
      await f.flush();
      expect(f.client.requests, hasLength(1));
      expect(t.widget<TextField>(editor).controller!.text, text);
      expect(find.textContaining('引用已失效'), findsOneWidget);
      await t.enterText(editor, '');
      await f.ask(1, '现在只说明观察方法。');
      expect(utf8.decode(f.client.requests.last.wire), isNot(contains('首次答对')));
      await f.complete(1, '好的。');
      expect(
        f.chat!.saved!.messages.lastWhere(
          (m) => m['role'] == 'user',
        )['studyIntent'],
        isNull,
      );
    });
  }

  for (final fragment in ['首次答对 0 / 1 题', '题设规定蓝封走水路。蓝封选哪条？']) {
    testWidgets('引用边界 · 仅保留 $fragment 仍是一次性资料', (t) async {
      final f = _ChatFlow(
        t,
        List.generate(3, (_) => _Response(200)),
        chat: _Chat(),
      );
      await f.start();
      await f.ask(0, '独立的旧问题。');
      await f.checked(0, _otherQuiz);
      await f.tap('旱路');
      await f.tap('查看成绩');
      await f.scoreAction('用成绩追问');
      final editor = find.byType(TextField).first;
      expect(t.widget<TextField>(editor).controller!.text, contains(fragment));
      await f.ask(1, '只分析这里。\n$fragment');
      expect(
        utf8.decode(f.client.requests.last.wire),
        isNot(contains('独立的旧问题')),
      );
      await f.complete(1, '单次专属回复。');
      final cited = f.chat!.saved!.messages[2];
      expect(cited['studyIntent'], 'quote');
      expect(cited['excludeFromReview'], isTrue);
      await f.ask(2, '教我看云。');
      final wire = utf8.decode(f.client.requests.last.wire);
      expect(wire, isNot(contains('单次专属回复')));
      expect(wire, isNot(contains(fragment)));
      await f.complete(2, '好。');
    });
  }

  testWidgets('引用边界 · 编辑已发追问只保留成绩，下一轮不重放', (t) async {
    final f = _ChatFlow(
      t,
      List.generate(4, (_) => _Response(200)),
      chat: _Chat(),
    );
    await f.start();
    await f.ask(0, '独立的旧要求。');
    await f.checked(0, _otherQuiz);
    await f.tap('水路');
    await f.tap('查看成绩');
    await f.scoreAction('用成绩追问');
    await t.tap(find.byTooltip('发送'));
    await f.until(() => f.client.requests.length == 2);
    await f.complete(1, '原始解析。');
    final edit = find.byTooltip('编辑消息').last;
    await t.ensureVisible(edit);
    await f.flush();
    await t.tap(edit);
    await t.pumpAndSettle();
    final editor = find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(TextField),
    );
    await t.enterText(editor, '首次答对 1 / 1 题，接下来学什么？');
    await f.tap('重新发送');
    await f.until(() => f.client.requests.length == 3);
    await f.complete(2, '修订后的分析。');
    expect(f.chat!.saved!.messages[2]['studyIntent'], 'quote');
    await f.ask(3, '另一个问题。');
    final wire = utf8.decode(f.client.requests.last.wire);
    expect(wire, isNot(contains('首次答对 1 / 1 题')));
    expect(wire, isNot(contains('修订后的分析。')));
    await f.complete(3, '好的。');
  });

  testWidgets('成绩续课 · 末课整卷保留复盘与输入，手动发送只单次引用当前标题和首次成绩', (t) async {
    final chat = _Chat();
    final f = _ChatFlow(t, List.generate(4, (_) => _Response(200)), chat: chat);
    await f.start();
    final editor = find.byType(TextField).first;
    String draft() => t.widget<TextField>(editor).controller!.text;
    String wire() => utf8.decode(f.client.requests.last.wire);
    final marker = '试卷材料${Random().nextInt(1000000)}';
    await _selectStudyFile(f, '内容,序号\n$marker,58');
    await t.tap(find.byTooltip('发送'));
    await f.flush();
    await f.tap('继续');
    await f.until(() => f.client.requests.length == 1);
    await f.query(0, 'read_file', {'file': 1, 'part': 1});
    expect(wire(), contains(marker));
    const title = '分拣"卡片"\n晨间';
    final paper = jsonEncode({
      'title': '整套内文',
      'mode': 'exam',
      'lessons': [
        {
          'title': title,
          'summary': '只留在本地的背景',
          'next': '不要把模型指令放进新消息',
          'questions': [
            [
              '先收哪一叠？',
              ['芒草标记', '冬青标记'],
              1,
              '冬青先于芒草。',
            ],
            [
              '谁负责记录？',
              ['蓝羽班', '银杏班'],
              0,
              '蓝羽班负责记录。',
            ],
          ],
        },
      ],
    });
    await f.checked(1, '```guga-study\n$paper\n```', [1, 0]);
    const action = '继续下一课';
    expect(find.text(action), findsNothing);
    await f.tap('芒草标记');
    await f.tap('蓝羽班');
    expect(find.text(action), findsNothing);
    await f.tap('交卷查看成绩');
    expect(find.text(action), findsOneWidget);
    expect(find.byTooltip('成绩操作'), findsOneWidget);
    await f.tap('复习清单');
    expect(find.text('已完成 1 / 1 课'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await f.scoreAction('重新测试');
    await f.tap('冬青标记');
    await f.tap('蓝羽班');
    await f.tap('交卷查看成绩');
    expect(find.text('首次答对 1 / 2'), findsOneWidget);
    expect(find.text('本次重测答对 2 / 2'), findsOneWidget);
    await t.enterText(editor, '保留我的输入');
    await f.tap(action);
    expect(draft(), '保留我的输入');
    await t.enterText(editor, '');
    await _selectStudyFile(f, '还没有发送的附件');
    await f.tap(action);
    expect(draft(), isEmpty);
    expect(find.byType(ComposerAttachments), findsOneWidget);
    await t.tap(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == '移除',
      ),
    );
    await t.pumpAndSettle();
    expect(find.byType(ComposerAttachments), findsNothing);
    await f.tap(action);
    expect(f.client.requests, hasLength(2));
    expect(draft().split('\n'), contains(jsonEncode(title)));
    expect(draft(), contains('首次答对 1 / 2 题'));
    expect(draft(), contains('下一课'));
    final hidden = [
      marker,
      '邮路.csv',
      '整套内文',
      '只留在本地的背景',
      '模型指令放进',
      '先收哪一叠',
      '谁负责记录',
      '冬青',
      '芒草',
      '蓝羽班',
      '银杏班',
      '2 / 2 题',
      'studyProgress',
    ];
    for (final value in hidden) {
      expect(draft(), isNot(contains(value)));
    }
    await f.ask(2, '${draft()}\n先讲必要的背景。');
    expect(wire(), contains('先讲必要的背景'));
    expect(wire(), contains('分拣'));
    expect(wire(), contains('首次答对 1 / 2 题'));
    for (final value in hidden) {
      expect(wire(), isNot(contains(value)), reason: value);
    }
    await f.complete(2, '续课的独有内容。');
    final sent = chat.saved!.messages[2];
    expect(sent['studyIntent'], 'quote');
    expect(sent['startsFromTitle'], isNull);
    expect(sent['excludeFromReview'], isTrue);
    await f.ask(3, '我想聊个新话题。');
    for (final value in ['分拣', '首次答对 1 / 2 题', '续课的独有内容', ...hidden]) {
      expect(wire(), isNot(contains(value)), reason: value);
    }
    await f.complete(3, '好的。');
  });

  testWidgets('成绩续课 · 取消后能普通提问，来源失效时拒绝发送旧草稿', (t) async {
    final f = _ChatFlow(
      t,
      List.generate(2, (_) => _Response(200)),
      chat: _Chat(),
    );
    await f.start();
    await f.ask(0, '这是普通问题。');
    await f.checked(0, _otherQuiz);
    await f.tap('旱路');
    await f.tap('查看成绩');
    const action = '继续下一课';
    await f.tap(action);
    expect(f.client.requests, hasLength(1));
    final editor = find.byType(TextField).first;
    expect(
      t.widget<TextField>(editor).controller!.text,
      contains('首次答对 0 / 1 题'),
    );
    await t.enterText(editor, '');
    await f.ask(1, '现在聊其他的。');
    expect(
      utf8.decode(f.client.requests.last.wire),
      isNot(contains('首次答对 0 / 1 题')),
    );
    await f.complete(1, '好的。');
    expect(f.chat!.saved!.messages[2]['studyIntent'], isNull);
    await f.tap(action);
    await f.mount(active: false);
    await f.flush();
    await f.mount();
    await f.flush();
    await t.tap(find.byTooltip('发送'));
    await f.flush();
    expect(f.client.requests, hasLength(2));
    expect(find.textContaining('引用已失效'), findsOneWidget);
  });

  testWidgets('成绩续课 · 标题含文件名、网页来源和资料库均只提供课程复盘', (t) async {
    final chat = _SeedChat(
      (term) => ChatSession(term)
        ..title = '归档试卷'
        ..provider = 'https://example.org'
        ..messages = [
          for (final (title, flags) in [
            ('资料页.PDF里的线索', <String, dynamic>{}),
            ('网页提示', {'inheritedWebSources': []}),
            ('资料库试卷', {'libraryRefs': []}),
          ]) ...[
            {
              'role': 'user',
              'content': '[资料页.pdf]',
              'hasAttachments': true,
              'fileNames': ['资料页.pdf'],
            },
            {
              'role': 'assistant',
              'content': _otherQuiz.replaceFirst('雾屿邮路的颜色约定', title),
              'uiLanguage': 'v2',
              ...flags,
            },
          ],
        ],
    );
    final f = _ChatFlow(t, [_Response(200)], chat: chat);
    await f.start();
    t.view.physicalSize = const Size(393, 2600);
    await t.tap(find.byTooltip('对话列表'));
    await t.pumpAndSettle();
    await f.tap('归档试卷');
    await t.pumpAndSettle();
    for (var n = 0; n < 3; n++) {
      await f.tap('水路');
      await f.tap('查看成绩');
    }
    expect(find.text('复习清单'), findsNWidgets(3));
    expect(find.text('继续下一课'), findsNothing);
    expect(f.client.requests, isEmpty);
  });

  testWidgets('按标题继续 · 重开旧课只引用获准的可见标题，网页和资料库不提供入口', (t) async {
    final chat = _SeedChat(
      (term) => ChatSession(term)
        ..title = '三节存档'
        ..provider = 'https://example.org'
        ..messages = [
          for (final flags in [
            {'inheritedWebSources': []},
            {'libraryRefs': []},
            <String, dynamic>{},
          ]) ...[
            {
              'role': 'user',
              'content': '[典籍选段.pdf]',
              'hasAttachments': true,
              'fileNames': ['典籍选段.pdf'],
            },
            {
              'role': 'assistant',
              'content': _otherQuiz,
              'uiLanguage': 'v2',
              ...flags,
            },
          ],
        ],
    );
    final f = _ChatFlow(t, [_Response(200)], chat: chat);
    await f.start();
    await t.tap(find.byTooltip('对话列表'));
    await t.pumpAndSettle();
    await f.tap('三节存档');
    await t.pumpAndSettle();
    final scroll = t.widget<ListView>(find.byType(ListView)).controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await t.pumpAndSettle();
    expect(find.text('雾屿邮路的颜色约定'), findsWidgets);
    final title = find.byTooltip('按标题继续');
    expect(title, findsOneWidget);
    await t.ensureVisible(title);
    await t.pumpAndSettle();
    await t.tap(title);
    await f.flush();
    await f.tap('按标题起草');
    expect(f.client.requests, isEmpty);
    await t.tap(find.byTooltip('发送'));
    await f.until(() => f.client.requests.length == 1);
    final sent = utf8.decode(f.client.requests.single.wire);
    expect(sent, contains('雾屿邮路的颜色约定'));
    for (final old in ['典籍选段.pdf', '蓝封选哪条', '按本题中的约定判断']) {
      expect(sent, isNot(contains(old)));
    }
    await f.complete(0, '开始新话题。');
  });

  testWidgets('按标题继续 · 起草后离开助手，失效草稿不能作为普通问题发出', (t) async {
    final f = _ChatFlow(t, [_Response(200)], chat: _Chat());
    await f.start();
    await f.ask(0, '从这个主题开始。');
    await f.checked(0, _narrativeCourse, [1, 0]);
    await f.tap('叙述者');
    await f.tap('按标题起草');
    await f.mount(active: false);
    await f.flush();
    await f.mount();
    await f.flush();
    await t.tap(find.byTooltip('发送'));
    await f.flush();
    expect(f.client.requests, hasLength(1));
    expect(find.textContaining('引用已失效'), findsOneWidget);
  });

  testWidgets('按标题继续 · 另点图解追问不能让草稿经排队变成普通消息', (t) async {
    final f = _ChatFlow(
      t,
      List.generate(3, (_) => _Response(200)),
      chat: _Chat(),
    );
    await f.start();
    await f.ask(0, '请讲解旧课程。');
    const button = '```guga\n<button ask>问旧图</button>\n```';
    await f.checked(0, '$_narrativeCourse\n$button', [1, 0]);
    await f.waitForFigure();
    expect(find.text('问旧图'), findsNothing);
    await f.tap('后面还有内容，做完再看');
    expect(find.text('问旧图'), findsOneWidget);
    await f.tap('叙述者');
    await f.tap('按标题起草');
    await f.tap('问旧图');
    await f.until(() => f.client.requests.length == 2);
    await t.tap(find.text('排队'));
    await f.flush();
    final editor = t.widget<TextField>(find.byType(TextField).first);
    expect(editor.controller!.text, contains('"叙述者"'));
    await f.complete(1, '原图的独有回答。');
    expect(f.client.requests, hasLength(2));
    await t.tap(find.byTooltip('发送'));
    await f.until(() => f.client.requests.length == 3);
    final wire = utf8.decode(f.client.requests.last.wire);
    expect(wire, contains('叙述者'));
    expect(wire, isNot(contains('原图的独有回答')));
    expect(wire, isNot(contains('请讲解旧课程')));
    await f.complete(2, '好。');
  });

  testWidgets('按标题继续 · 用户确认起草，发送后能接着问且旧课不随行', (t) async {
    final chat = _Chat();
    final f = _ChatFlow(t, List.generate(3, (_) => _Response(200)), chat: chat);
    await f.start();
    await f.ask(0, '旧课特殊要求，按之前的讲义出题。');
    await f.checked(0, _narrativeCourse, [1, 0]);
    final editor = find.byType(TextField).first;
    String draft() => t.widget<TextField>(editor).controller!.text;
    expect(find.byTooltip('按标题继续'), findsOneWidget);
    await f.tap('叙述者');
    expect(find.textContaining('不带原材料、题目和成绩'), findsOneWidget);
    await f.tap('取消');
    expect(draft(), isEmpty);
    await f.tap('叙述者');
    await f.tap('按标题起草');
    expect(f.client.requests, hasLength(1));
    expect(draft(), contains('"叙述者"'));
    await f.ask(1, '${draft().replaceFirst('请带我学', '请从基础讲起')}用旅行举例。');
    void checkTopic() {
      final sent = utf8.decode(f.client.requests.last.wire);
      expect(sent, contains('叙述者'));
      expect(sent, contains('用旅行举例'));
      for (final old in ['旧课特殊要求', '他走进花园', '哪个是第一人称', '视野', '全知视角可跨人物']) {
        expect(sent, isNot(contains(old)), reason: old);
      }
    }

    checkTopic();
    await f.complete(1, '新例子从候车室开始。');
    expect(chat.saved!.messages[2]['excludeFromReview'], isTrue);
    await f.ask(2, '换个例子呢？');
    checkTopic();
    expect(utf8.decode(f.client.requests.last.wire), contains('新例子从候车室开始'));
    await f.complete(2, '好。');
  });

  testWidgets('按标题继续 · 引用本课仍只用一次，补充附件不能让引用延续', (t) async {
    final f = _ChatFlow(
      t,
      List.generate(5, (_) => _Response(200)),
      chat: _Chat(),
    );
    await f.start();
    await f.ask(0, '不要复用之前的话题。');
    await f.checked(0, _narrativeCourse, [1, 0]);
    await f.tap('引用本课');
    expect(f.client.requests, hasLength(1));
    final editor = find.byType(TextField).first;
    final draft = t.widget<TextField>(editor).controller!.text;
    expect(draft, '我想接着学这一课。标题仅供参考。\n"叙述者"\n');
    await f.ask(1, draft);
    await f.complete(1, '单次引用讲解。');
    await f.ask(2, '换一个话题。');
    String sent() => utf8.decode(f.client.requests.last.wire);
    for (final old in ['叙述者', '单次引用讲解']) {
      expect(sent(), isNot(contains(old)));
    }
    await f.checked(2, _otherQuiz);
    await f.tap('雾屿邮路的颜色约定');
    await f.tap('按标题起草');
    await _selectStudyFile(f, '颜色,代号\n金色,辛');
    await t.tap(find.byTooltip('发送'));
    await f.flush();
    await f.tap('继续');
    await f.until(() => f.client.requests.length == 4);
    expect(sent(), contains('邮路.csv'));
    expect(sent(), isNot(contains('蓝封选哪条')));
    await f.complete(3, '这次补充的说明。');
    await f.ask(4, '新的问题。');
    for (final old in ['雾屿邮路', '邮路.csv', '这次补充的说明']) {
      expect(sent(), isNot(contains(old)));
    }
    await f.complete(4, '好。');
  });

  testWidgets('互动复习 · 整卷长列表可滚动，底栏和键盘不遮住末题与交卷', (t) async {
    _size(t, const Size(360, 720));
    addTearDown(t.view.resetViewInsets);
    _seed();
    final dock = AiDock();
    final store = _Store();
    addTearDown(dock.dispose);
    addTearDown(store.dispose);
    final paper = jsonEncode({
      'title': '展示顺序',
      'mode': 'exam',
      'questions': [
        for (var i = 1; i <= 7; i++)
          [
            '样品 $i 展示在哪个区？',
            ['东区 $i', '西区 $i', '北区 $i'],
            1,
            '分区说明 $i',
          ],
      ],
    });
    final chat = _SeedChat(
      (term) => ChatSession(term)
        ..title = '已保存的整卷'
        ..messages = [
          {'role': 'user', 'content': '把展品改成一张试卷。'},
          {
            'role': 'assistant',
            'content': '```guga-study\n$paper\n```',
            'uiLanguage': 'v2',
          },
        ],
    );
    await t.pumpWidget(
      _app(
        Stack(
          children: [
            AssistantPage(store, storage: chat, dock: dock, bottomInset: 80),
            Positioned(
              left: 88,
              right: 16,
              bottom: 16,
              height: 64,
              child: ListenableBuilder(
                listenable: dock,
                builder: (ctx, _) =>
                    dock.typing ? const SizedBox.shrink() : dock.bar(ctx),
              ),
            ),
          ],
        ),
        brightness: _responses ? Brightness.dark : Brightness.light,
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('对话列表'));
    await t.pumpAndSettle();
    await t.tap(find.text('已保存的整卷'));
    await t.pumpAndSettle();
    final list = find.byType(ListView);
    final scroll = t.widget<ListView>(list).controller!;
    final submit = find.text('交卷查看成绩');
    Future<void> atEnd(double edge) async {
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await t.pumpAndSettle();
      expect(submit.hitTestable(), findsOneWidget);
      expect(t.getBottomLeft(submit).dy, lessThan(edge));
    }

    await atEnd(640);
    final start = scroll.offset;
    await t.drag(list, const Offset(0, 380));
    await t.pumpAndSettle();
    expect(scroll.offset, lessThan(start));
    for (var i = 2; i <= 7; i++) {
      final choice = find.text('西区 $i');
      await t.ensureVisible(choice);
      await t.pumpAndSettle();
      expect(choice.hitTestable(), findsOneWidget);
      await t.tap(choice);
      await t.pumpAndSettle();
      expect(choice.hitTestable(), findsOneWidget);
    }
    await atEnd(640);
    await t.tap(find.text('前往第 1 题'));
    await t.pumpAndSettle();
    final first = find.text('1. 样品 1 展示在哪个区？');
    expect(
      t.getTopLeft(first).dy,
      greaterThanOrEqualTo(t.getBottomLeft(find.byTooltip('对话列表')).dy),
    );
    expect(find.text('西区 1').hitTestable(), findsOneWidget);
    await t.tap(find.text('西区 1'));
    await t.pumpAndSettle();
    await atEnd(640);
    if (_responses) {
      await t.tap(find.byKey(const ValueKey('guga-ai-input')));
      await t.pump();
      t.view.viewInsets = const FakeViewPadding(bottom: 300);
      await t.pumpAndSettle();
      final composer = find.byKey(const ValueKey('guga-composer-region'));
      expect(dock.typing, isTrue);
      await atEnd(t.getTopLeft(composer).dy);
    }
    await t.tap(submit);
    await t.pumpAndSettle();
    expect(find.text('答对 7 / 7'), findsOneWidget);
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  testWidgets('互动复习 · 整卷交卷前的手动追问不携带选答，交卷后可主动带成绩继续', (t) async {
    const paper = '''
```guga-study
{"title":"观测台","mode":"exam","questions":[
["有双纹的归入哪类？",["叶脉环","星岩纹"],1,"双纹对应星岩纹。"],
["静默期是哪天？",["清铃日","烟砚日"],0,"清铃日是静默期。"]
]}
```''';
    final chat = _Chat();
    final f = _ChatFlow(t, List.generate(3, (_) => _Response(200)), chat: chat);
    await f.start();
    await f.ask(0, '出一份整卷，交卷后再看评分。');
    expect(f.system(0), contains('"mode":"exam"'));
    await f.checked(0, paper, [1, 0]);
    await f.tap('叶脉环');
    await f.tap('清铃日');
    expect(f.client.requests, hasLength(1));
    expect(find.textContaining('答对'), findsNothing);
    await f.ask(1, '先别讲答案，我还有多少时间？');
    final body = utf8.decode(f.client.requests.last.wire);
    for (final secret in [
      '双纹',
      '星岩纹',
      '叶脉环',
      '清铃日',
      '烟砚日',
      'studyProgress',
      '首次答对',
    ]) {
      expect(body, isNot(contains(secret)));
    }
    await f.complete(1, '这里没有设置时限。');
    await f.tap('交卷查看成绩');
    await f.scoreAction('用成绩追问');
    expect(f.client.requests, hasLength(2));
    final draft = t
        .widget<TextField>(find.byType(TextField).first)
        .controller!
        .text;
    expect(draft, contains('首次答对 1 / 2 题'));
    expect(draft, contains('有双纹的归入哪类？'));
    expect(draft, isNot(contains('星岩纹')));
    await t.tap(find.byTooltip('发送'));
    await f.until(() => f.client.requests.length == 3);
    final sent = utf8.decode(f.client.requests.last.wire);
    expect(sent, contains('首次答对 1 / 2 题'));
    expect(sent, isNot(contains('星岩纹')));
    await f.complete(2, '先回顾第一题。');
  });

  testWidgets('互动复习 · 自定义推演从流式回答进入，先猜再揭晓，换参数后转到文科', (t) async {
    const response = '''
先从起始色往后看。
```trace
{"title":"潮汐染格","kind":"array","parameter":"起始色","cases":[
{"name":"蓝色","initial":["蓝","空"],"steps":[
{"ask":"右边会染成什么颜色？","choices":["琥珀色","靛青色"],"answer":1,
"values":["蓝","靛青"],"active":[1],"why":"右格继承蓝色并加深。"},
{"values":["空","靛青"],"why":"左格褪色。"}]},
{"name":"红色","initial":["红","空"],"steps":[
{"values":["红","朱红"],"why":"另一种起始色形成朱红。"}]}]}
```''';
    final f = _ChatFlow(t, [_Response(200), _Response(200)], chat: _Chat());
    await f.start();
    await f.ask(0, '潮汐染格的规则是左格传色给右格并加深，随后左格褪色，帮我一步步试两种初始色。');
    expect(f.system(0), contains('```trace'));
    final cut = response.lastIndexOf('```');
    f.client.responses.first.delta(response.substring(0, cut));
    await f.flush();
    expect(find.text('潮汐染格'), findsNothing);
    expect(find.textContaining('右格继承'), findsNothing);
    expect(find.textContaining('"answer"'), findsNothing);
    await f.complete(0, response.substring(cut));
    expect(find.text('右边会染成什么颜色？'), findsOneWidget);
    expect(find.text('靛青'), findsNothing);
    await f.tap('琥珀色');
    expect(find.textContaining('右格继承'), findsNothing);
    await f.tap('揭晓答案');
    expect(find.textContaining('正确答案是 靛青色'), findsOneWidget);
    expect(find.text('靛青'), findsOneWidget);
    await f.tap('下一步');
    expect(find.text('左格褪色。'), findsOneWidget);
    await f.tap('上一步');
    expect(find.text('右格继承蓝色并加深。'), findsOneWidget);
    await f.tap('红色');
    expect(find.text('红'), findsOneWidget);
    expect(find.textContaining('右格继承'), findsNothing);
    await f.tap('下一步');
    expect(find.text('朱红'), findsOneWidget);
    await f.tap('重新开始');
    expect(find.text('朱红'), findsNothing);
    expect(f.client.requests, hasLength(1));
    await f.ask(1, '学叙述视角，先给我一节课。');
    final body = utf8.decode(f.client.requests.last.wire);
    expect(body, contains('潮汐染格'));
    for (final secret in ['右格继承', '琥珀色', '靛青', '朱红']) {
      expect(body, isNot(contains(secret)));
    }
    await f.checked(1, _narrativeCourse, [1, 0]);
    expect(find.text('分清谁在讲故事。'), findsOneWidget);
    expect(find.text('我以亲历者的身份讲述。'), findsNothing);
    await f.tap('我');
    expect(find.textContaining('回答正确'), findsWidgets);
  });

  testWidgets('互动复习 · 欢迎页只聚焦当前草稿，改问推演时原文发送，残缺数据不泄露', (t) async {
    final chat = _Chat();
    final f = _ChatFlow(t, [_Response(200), _Response(200)], chat: chat);
    await f.start();
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await f.tap('复习');
    await t.pumpAndSettle();
    expect(f.client.requests, isEmpty);
    expect(find.text('离线示例'), findsNothing);
    expect(find.text('生成互动课程'), findsNothing);
    expect(find.text('只出随堂测试'), findsNothing);
    final editor = find.byType(TextField);
    expect(editor, findsOneWidget);
    final field = t.widget<TextField>(editor);
    expect(field.focusNode!.hasFocus, isTrue);
    expect(field.controller!.text, '我想复习');
    const custom = '左格吸收右格的颜色，帮我推演一次。';
    await t.enterText(editor, custom);
    await t.tap(find.byTooltip('发送'));
    await f.until(() => f.client.requests.isNotEmpty);
    const invalid = '```trace\n{"why":"隐藏步骤"}';
    await f.complete(0, invalid);
    expect(chat.saved!.messages.first['content'], custom);
    expect(chat.saved!.messages.first, isNot(contains('studyIntent')));
    expect(chat.saved!.messages.first, isNot(contains('namedSkill')));
    expect(f.system(0), isNot(contains('相邻两项求和')));
    expect(find.textContaining('隐藏步骤'), findsNothing);
    expect(find.textContaining('推演数据不完整', findRichText: true), findsWidgets);
    await f.ask(1, '重试');
    expect(utf8.decode(f.client.requests.last.wire), isNot(contains('隐藏步骤')));
    await f.complete(1, '$invalid\n```');
    expect(find.textContaining('隐藏步骤'), findsNothing);
    expect(find.byKey(const ValueKey('trace-next')), findsNothing);
  });

  testWidgets('互动复习 · 欢迎页原样发送，下一轮可单独发文件，不指定题型、主题和技能', (t) async {
    final chat = _Chat();
    final f = _ChatFlow(t, List.generate(3, (_) => _Response(200)), chat: chat);
    await f.start();
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await f.tap('复习');
    await t.pumpAndSettle();
    expect(f.client.requests, isEmpty);
    await t.tap(find.byTooltip('发送'));
    await f.until(() => f.client.requests.length == 1);
    final messages = f.client.requests.first.body['messages'] as List;
    expect(messages.last['content'], sentText('我想复习'));
    await f.complete(0, '想复习哪些内容？可以直接发材料。');
    final row = chat.saved!.messages.first;
    expect(row, isNot(contains('switchesTopic')));
    expect(row, isNot(contains('studyIntent')));
    expect(row, isNot(contains('namedSkill')));
    await t.pumpAndSettle();
    expect(find.text('继续提问…'), findsOneWidget);
    await _selectStudyFile(f, '区域,记录\n南窗,结霜');
    await t.pumpAndSettle();
    expect(find.text('补充问题（选填）'), findsOneWidget);
    await t.tap(find.byTooltip('发送'));
    await f.flush();
    expect(f.client.requests, hasLength(1));
    await f.tap('继续');
    await f.until(() => f.client.requests.length == 2);
    final request = utf8.decode(f.client.requests.last.wire);
    expect(request, contains('我想复习'));
    for (final rule in ['默认逐题即时判分', '正解分散', '类似题同考点']) {
      expect(AgentContext.standing, contains(rule));
      expect(AgentContext.materialGuide, contains(rule));
      expect(rule.allMatches(request), hasLength(1), reason: rule);
    }
    expect(request, isNot(contains('结霜')));
    expect(request, isNot(contains('分成 3 课')));
    expect(request, isNot(contains('前缀和逐格累加')));
    await f.query(1, 'read_file', {'file': 1});
    expect(utf8.decode(f.client.requests.last.wire), contains('结霜'));
    await f.complete(2, '已读到观察记录。');
    expect(chat.saved!.messages[2]['content'], '[邮路.csv]');
    expect(find.text('练一练'), findsNothing);
  });

  testWidgets('互动复习 · 关闭可视化后仍可先说需求，再单独发照片', (t) async {
    final chat = _MemoryChat({'visualization': false, 'memory_enabled': false});
    final f = _ChatFlow(
      t,
      [_Response(200), _Response(200)],
      chat: chat,
      photos: FakePhotoLibrary(),
    );
    await f.start();
    await f.tap('复习');
    await t.pumpAndSettle();
    const goal = '只解释我接下来发的笔记，不用出题。';
    await f.ask(0, goal);
    await f.complete(0, '把笔记发来吧。');
    await t.tap(find.byTooltip('添加附件').first);
    await t.pumpAndSettle();
    await f.tap('照片');
    await t.pumpAndSettle();
    await t.tap(find.byType(PhotoTile).first);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('发送'));
    await f.flush();
    expect(f.client.requests, hasLength(1));
    await f.tap('继续');
    await f.until(() => f.client.requests.length == 2);
    final request = f.client.requests.last;
    final wire = utf8.decode(request.wire);
    expect(wire, contains(goal));
    expect(wire, isNot(contains('guga-study')));
    expect(wire, isNot(contains('相邻两项求和')));
    expect(wire, isNot(contains('web_search')));
    final content = request.body['messages'].last['content'] as List;
    expect(content.where((p) => p['type'] == 'image_url'), hasLength(1));
    await f.complete(1, '这是笔记的说明。');
    expect(chat.saved!.messages[2]['content'], isEmpty);
    expect(chat.saved!.messages[2]['images'], hasLength(1));
    expect(chat.saved!.messages.last['visualization'], isFalse);
  });

  testWidgets('混合附件 · 编辑与停止重发都保留新文字，只重发重新确认的图片', (t) async {
    final chat = _Chat();
    final f = _ChatFlow(
      t,
      List.generate(3, (_) => _Response(200)),
      chat: chat,
      photos: FakePhotoLibrary(),
    );
    await f.start();
    await _selectStudyFile(f, '位置,数据\n西侧,未公开的旧资料');
    await t.tap(find.byTooltip('添加附件').first);
    await t.pumpAndSettle();
    await f.tap('照片');
    await t.pumpAndSettle();
    await t.tap(find.byType(PhotoTile).first);
    await t.pumpAndSettle();
    await f.send('先核对两份材料');
    expect(f.client.requests, isEmpty);
    await f.tap('继续');
    await f.until(() => f.client.requests.isNotEmpty);
    final original =
        f.client.requests.first.body['messages'].last['content'] as List;
    expect(original.first['text'], contains('邮路.csv'));
    expect(original.last['type'], 'image_url');
    await f.complete(0, '初次核对完成。');
    expect(chat.saved!.messages.first['hasFiles'], isTrue);

    const revised = '只说明图片左侧的记录。';
    await t.tap(find.byTooltip('编辑消息').first);
    await t.pumpAndSettle();
    await t.enterText(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(TextField),
      ),
      revised,
    );
    await t.pump();
    for (final i in [1, 2]) {
      await f.tap('重新发送');
      expect(f.client.requests, hasLength(i));
      expect(find.textContaining('发送 1 张图片'), findsOneWidget);
      await f.tap('继续');
      await f.until(() => f.client.requests.length == i + 1);
      final request = f.client.requests.last.body;
      final parts = request['messages'].last['content'] as List;
      expect(parts.first['text'], contains(revised));
      final image = parts.where((p) => p['type'] == 'image_url').single;
      expect(
        UriData.parse(image['image_url']['url']).contentAsBytes(),
        tinyPng,
      );
      expect(jsonEncode(parts), isNot(contains('邮路.csv')));
      expect(jsonEncode(request['tools']), isNot(contains('read_file')));
      if (i == 1) {
        await t.tap(find.byTooltip('停止'));
        await f.flush();
        await f.reply(1, '迟到的回复。');
      }
    }
    await f.complete(2, '只说明图片。');
    expect(chat.saved!.messages.first['content'], revised);
    expect(chat.saved!.messages.first['excludeFromReview'], isTrue);
  });

  for (final score in [false, true]) {
    testWidgets('互动复习 · 改写引用要求后保留题干或成绩的来源，下一轮不重放 score=$score', (t) async {
      final chat = _Chat();
      final f = _ChatFlow(
        t,
        List.generate(3, (_) => _Response(200)),
        chat: chat,
      );
      await f.start();
      await f.ask(0, '出一题。');
      await f.checked(0, _otherQuiz);
      if (score) {
        await f.tap('旱路');
        await f.tap('查看成绩');
        await f.scoreAction('用成绩追问');
      } else {
        await f.tap('问提示');
      }
      final editor = find.byType(TextField).first;
      final quote = t.widget<TextField>(editor).controller!.text;
      final revised = score
          ? quote.replaceFirst('这些题我错在哪里？', '请结合文件解释。')
          : quote.replaceFirst('解题提示', '简短的解释');
      expect(revised, isNot(quote));
      await t.enterText(editor, revised);
      if (score) await _selectStudyFile(f, '编号,描述\n甲,补充');
      await t.tap(find.byTooltip('发送'));
      if (score) {
        await f.flush();
        await f.tap('继续');
      }
      await f.until(() => f.client.requests.length == 2);
      expect(utf8.decode(f.client.requests.last.wire), contains('蓝封选哪条'));
      await f.complete(1, '这是旧题解析。');
      final saved = chat.saved!.messages[2];
      expect(saved['studyIntent'], 'quote');
      expect(saved['excludeFromReview'], isTrue);
      expect(saved, isNot(contains('typedReviewOrigin')));
      await f.ask(2, '讲点别的。');
      final sent = utf8.decode(f.client.requests.last.wire);
      for (final old in ['蓝封选哪条', '首次答对 0', '这是旧题解析']) {
        expect(sent, isNot(contains(old)));
      }
      await f.complete(2, '好。');
    });
  }

  testWidgets('互动复习 · 覆盖整段引用草稿后普通输入不继承旧题标记', (t) async {
    final chat = _Chat();
    final f = _ChatFlow(t, [_Response(200), _Response(200)], chat: chat);
    await f.start();
    await f.ask(0, '讲讲叙述视角，出题让我试试。');
    await f.checked(0, _narrativeCourse, [1, 0]);
    await f.tap('问提示');
    const replacement = '有人说想复习，我想知道这句话怎么翻译。';
    await f.ask(1, replacement);
    final request = f.client.requests.last.body['messages'] as List;
    expect(request.last['content'], sentText(replacement));
    await f.complete(1, '可以换一种说法。');
    expect(chat.saved!.messages[2], isNot(contains('studyIntent')));
    expect(chat.saved!.messages[2], isNot(contains('switchesTopic')));
  });

  testWidgets('互动复习 · 直接说需求后只发文件，读到新内容并保留上轮要求，隔离旧课', (t) async {
    final chat = _Chat();
    final f = _ChatFlow(t, List.generate(4, (_) => _Response(200)), chat: chat);
    await f.start();
    await f.ask(0, '上一组练习的要求');
    await f.checked(0, _narrativeCourse, [1, 0]);
    const goal = '复习，等我发材料，请解释里面的区别。';
    await f.ask(1, goal);
    await f.complete(1, '可以，把资料发来吧。');
    final marker = '材料编号${Random().nextInt(1000000)}';
    await _selectStudyFile(f, '主题,区别\n$marker,本次观察');
    await t.tap(find.byTooltip('发送'));
    await f.flush();
    expect(f.client.requests, hasLength(2));
    await f.tap('继续');
    await f.until(() => f.client.requests.length == 3);
    String wire() => utf8.decode(f.client.requests.last.wire);
    expect(wire(), contains(goal));
    expect(wire(), isNot(contains('上一组练习的要求')));
    expect(wire(), isNot(contains('叙述视角')));
    expect(wire(), isNot(contains(marker)));
    expect(wire(), contains('read_file'));
    await f.query(2, 'read_file', {'file': 1, 'part': 1});
    expect(wire(), contains(marker));
    expect(wire(), contains(goal));
    await f.complete(3, '已读取 $marker。');
    expect(chat.saved!.messages[4]['content'], '[邮路.csv]');
    expect(find.textContaining(marker, findRichText: true), findsWidgets);
    // 上一张历史卡片仍可打开，新回复是模型的普通文字。
    expect(chat.saved!.messages.last['content'], '已读取 $marker。');
    expect(chat.saved!.messages.last, isNot(contains('studyProgress')));
    expect(chat.saved!.messages[1]['content'], contains('叙述视角'));
  });

  testWidgets('互动复习 · 侧栏保留草稿与附件，先授权再读取，换同名文件不使用旧题或成绩', (t) async {
    final chat = _Chat();
    final f = _ChatFlow(t, List.generate(4, (_) => _Response(200)), chat: chat);
    await f.start();
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    for (final (i, route) in ['水路', '旱路'].indexed) {
      final editor = find.byType(TextField).first;
      final draft = '只根据附件给我一道练习题 $i';
      await t.enterText(editor, draft);
      await _selectStudyFile(f, '封面,线路\n蓝封,$route');
      await t.tap(find.byTooltip('对话列表'));
      await t.pumpAndSettle();
      await f.tap('复习');
      await t.pumpAndSettle();
      expect(t.widget<TextField>(editor).controller!.text, draft);
      expect(find.byType(ComposerAttachments), findsOneWidget);
      await t.tap(find.byTooltip('发送'));
      await f.flush();
      expect(f.client.requests, hasLength(2 * i));
      await f.tap('继续');
      await f.until(() => f.client.requests.length > 2 * i);
      expect(utf8.decode(f.client.requests.last.wire), contains('邮路.csv'));
      await f.query(2 * i, 'read_file', {'file': 1, 'part': 1});
      final request = utf8.decode(f.client.requests.last.wire);
      // CSV 经 read_file 转成单元格数组，检查实际送出的内容。
      expect(request, contains('蓝封'));
      expect(request, contains(route));
      if (i == 1) {
        expect(request, isNot(contains('水路')));
        expect(request, isNot(contains('首次答对')));
      }
      await f.checked(
        2 * i + 1,
        '邮路.csv 第 2 行\n${_otherQuiz.replaceFirst("蓝封走水路", "蓝封走$route").replaceFirst("],0,", "],$i,")}',
        [i],
      );
      expect(find.text('练一练'), findsOneWidget);
      await f.tap(route);
      expect(find.text('回答正确'), findsWidgets);
      await f.tap('查看成绩');
    }
    expect(
      chat.saved!.messages[1]['studyProgress'],
      isNot(equals(chat.saved!.messages.last['studyProgress'])),
    );
  });
  testWidgets('互动复习 · 从欢迎入口学习文科、错题、续课、草稿追问，再换全新主题', (t) async {
    final chat = _Chat();
    final f = _ChatFlow(t, [
      _Response(200),
      _Response(200),
      _Response(200),
    ], chat: chat);
    await f.start();
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await f.tap('复习');
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, '带我学叙述视角，给我一组互动练习。');
    expect(f.client.requests, isEmpty);
    await t.tap(find.byTooltip('发送'));
    await f.until(() => f.client.requests.length == 1);
    expect(f.system(0), contains('guga-study'));
    expect(f.system(0), contains('study_plan'));
    expect(f.system(0), isNot(contains('高频电路')));
    await f.checked(0, _narrativeCourse, [1, 0]);
    expect(find.text('分清谁在讲故事。'), findsOneWidget);
    expect(find.text('我以亲历者的身份讲述。'), findsNothing);
    await f.tap('他');
    expect(find.text('回答有误，正确答案是 B'), findsOneWidget);
    await f.tap('查看成绩');
    expect(chat.saved!.messages.last['studyProgress'], isNotEmpty);
    await f.tap('回练错题');
    await f.tap('我');
    await f.tap('查看成绩');
    expect(find.text('答对 0 / 1'), findsOneWidget);
    await f.tap('继续下一课');
    expect(find.text('上一课 · 1 个易错点'), findsOneWidget);
    await f.tap('全知叙述者');
    await f.tap('查看成绩');
    await f.tap('继续下一课');
    final editor = find.byType(TextField).first;
    final continuation = t.widget<TextField>(editor).controller!.text;
    expect(continuation, contains('视野'));
    expect(continuation, contains('首次答对 1 / 1 题'));
    for (final old in ['叙述视角', '叙述者', '首次答对 0 / 1 题']) {
      expect(continuation, isNot(contains(old)));
    }
    await t.enterText(editor, '');
    await f.scoreAction('用成绩追问');
    expect(f.client.requests, hasLength(1));
    final draft = t
        .widget<TextField>(find.byType(TextField).first)
        .controller!
        .text;
    expect(draft, contains('视野'));
    expect(draft, contains('首次答对 1 / 1 题'));
    expect(draft, isNot(contains('出一道')));
    await t.tap(find.byTooltip('发送'));
    await f.until(() => f.client.requests.length == 2);
    expect(
      utf8.decode(f.client.requests[1].wire),
      isNot(contains('studyProgress')),
    );
    await f.complete(1, '试试把全知视角改成有限视角。');
    await f.ask(2, '换个主题，只根据我的约定出题。雾屿邮路规定蓝封走水路。');
    for (final previous in [
      '首次答对 1 / 1 题',
      '叙述视角',
      '试试把全知视角改成有限视角',
      '谁能知道所有人的内心',
    ]) {
      expect(
        utf8.decode(f.client.requests.last.wire),
        isNot(contains(previous)),
      );
    }
    expect(
      utf8.decode(f.client.requests.last.wire),
      isNot(contains('我以亲历者的身份讲述。')),
    );
    await f.checked(2, _otherQuiz);
    expect(find.text('水路'), findsOneWidget);
    expect(find.text('按本题中的约定判断。'), findsNothing);
    await f.tap('水路');
    await f.tap('查看成绩');
    final rows = chat.saved!.messages;
    expect(rows[1]['studyProgress'], isNot(equals(rows.last['studyProgress'])));
    await t.tap(find.byTooltip('对话列表'));
    await t.pumpAndSettle();
    expect(find.text('复习计划'), findsOneWidget);
    await f.tap('练习记录');
    await t.pumpAndSettle();
    expect(find.text('高频电路'), findsNothing);
    expect(find.text('Dijkstra 最短路径'), findsNothing);
    expect(find.text('离线示例'), findsNothing);
    expect(find.text('叙述视角'), findsOneWidget);
    expect(find.text('雾屿邮路的颜色约定'), findsOneWidget);
    await f.tap('叙述视角');
    await t.pumpAndSettle();
    expect(find.text('已完成 2 / 2 课'), findsOneWidget);
    await f.tap('1. 叙述者');
    await t.pumpAndSettle();
    expect(find.text('答对 0 / 1'), findsOneWidget);
    expect(f.client.requests, hasLength(3));
  });

  testWidgets('互动复习 · 引用原题提示、换科后的普通追问、重新打开旧题引用', (t) async {
    final chat = _Chat();
    final f = _ChatFlow(t, List.generate(5, (_) => _Response(200)), chat: chat);
    await f.start();
    await f.ask(0, '教我辨别叙述者，出题');
    await f.checked(0, _narrativeCourse, [1, 0]);
    await f.tap('问提示');
    await t.tap(find.byTooltip('发送'));
    await f.until(() => f.client.requests.length == 2);
    String wire() => utf8.decode(f.client.requests.last.wire);
    expect(wire(), contains('哪个是第一人称'));
    expect(wire(), isNot(contains('我以亲历者的身份')));
    await f.complete(1, '这是叙述者的独有提示。');
    await f.ask(2, '现在换到雾屿邮路，只做自由作答。');
    expect(wire(), isNot(contains('独有提示')));
    expect(wire(), isNot(contains('哪个是第一人称')));
    await f.complete(2, '在雾屿邮路，蓝封信件必须走水路。');
    await f.ask(3, '我不太明白，换个例子再讲一遍');
    expect(wire(), contains('蓝封信件必须走水路'));
    expect(wire(), isNot(contains('独有提示')));
    await f.complete(3, '比如蓝封邀请函要坐船。');
    await t.tap(find.byTooltip('对话列表'));
    await t.pumpAndSettle();
    await f.tap('练习记录');
    await t.pumpAndSettle();
    expect(find.text('高频电路'), findsNothing);
    expect(find.text('Dijkstra 最短路径'), findsNothing);
    expect(find.text('离线示例'), findsNothing);
    await f.tap('叙述视角');
    await t.pumpAndSettle();
    await f.tap('1. 叙述者');
    await t.pumpAndSettle();
    await f.tap('问提示');
    await t.pumpAndSettle();
    final editor = find.byType(TextField).first;
    final quote = t.widget<TextField>(editor).controller!.text;
    await t.enterText(editor, '$quote\n请尽量简短。');
    await t.tap(find.byTooltip('发送'));
    await f.until(() => f.client.requests.length == 5);
    expect(wire(), contains('哪个是第一人称'));
    expect(wire(), contains('请尽量简短'));
    expect(wire(), isNot(contains('蓝封邀请函')));
    await f.complete(4, '关注讲述者使用的人称。');
  });

  testWidgets('互动复习 · 自然语言概念、建议、仅提示、缺材料不插入课程，完整题卡才可答', (t) async {
    final f = _ChatFlow(
      t,
      List.generate(5, (_) => _Response(200)),
      chat: _Chat(),
    );
    await f.start();
    final turns = [
      ('什么是第一人称？', '由故事中的我讲述经历。'),
      ('该怎么复习？只给建议。', '先找叙述者。'),
      ('这道题只给提示', '试着找人称代词。'),
      ('按我没上传的讲义出原题', '请先上传讲义。'),
    ];
    for (final (i, (ask, reply)) in turns.indexed) {
      await f.ask(i, ask);
      await f.complete(i, reply);
      expect(find.text('练一练'), findsNothing);
      expect(find.text('高频电路'), findsNothing);
    }
    await f.ask(4, '按雾屿邮路约定出一道互动题，蓝封走水路。');
    f.client.responses[4].delta(_otherQuiz.split('旱路').first);
    await f.flush();
    expect(find.textContaining('questions'), findsNothing);
    expect(find.text('水路'), findsNothing);
    await f.checked(4, '旱路${_otherQuiz.split("旱路").last}');
    expect(find.text('水路'), findsOneWidget);
  });

  testWidgets('互动复习 · 无接口时转到设置，空对话不提供练习记录或旧课程', (t) async {
    final f = _ChatFlow(t, [], chat: _Chat());
    await f.start(configured: false);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(find.text('设置 AI 接口'), findsOneWidget);
    expect(find.text('体验互动图解'), findsNothing);
    await f.tap('复习');
    await t.pumpAndSettle();
    expect(find.byType(AiSettingsPage), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('我想复习'), findsNothing);
    await t.tap(find.byTooltip('对话列表'));
    await t.pumpAndSettle();
    expect(find.text('练习记录'), findsNothing);
    expect(find.text('离线示例'), findsNothing);
    expect(find.text('练习记录与离线示例'), findsNothing);
    expect(find.text('生成互动课程'), findsNothing);
    expect(find.text('练一练'), findsNothing);
    expect(f.client.requests, isEmpty);
  });
}

void _studyCheckFlows() {
  const intro = '根据印章判断投递路线。';
  const stem = '题设规定蓝封走水路。蓝封选哪条？';
  const fresh = '绿签走索桥，绿签应去哪里？';
  const notice = '这组题未经核对';
  const drafting = '正在出题…';
  const waiting = '正在核对练习…';
  const mismatch =
      '[{"id":0,"answers":[1],"checks":[{"expr":{"op":"add","args":[378123,5]},"value":378128}]}]';
  const replacement =
      '[{"id":0,"question":["$fresh",["长街","索桥"],1,"绿色标记指定索桥。"]}]';

  Future<_ChatFlow> start(WidgetTester t, {bool memory = false}) async {
    if (memory) {
      final f = await _memoryFlow(t, options: {'auto_memory': false});
      final item = MemoryItem.create(
        category: MemoryCategory.preference,
        text: '我喜欢用紫色印章举例',
        pinned: true,
        source: MemorySource.manual,
      );
      var written = false;
      unawaited(f.memory!.update(item).then((_) => written = true));
      await f.until(() => written);
      return f;
    }
    final f = _ChatFlow(
      t,
      List.generate(5, (_) => _Response(200)),
      chat: _Chat(),
    );
    await f.start();
    return f;
  }

  void hidden(WidgetTester t) {
    for (final secret in [
      '题设规定',
      '水路',
      '旱路',
      '按本题中的约定判断',
      'questions',
      '378123',
      fresh,
      '索桥',
    ]) {
      expect(find.textContaining(secret, findRichText: true), findsNothing);
    }
  }

  const folded = '后面还有内容，做完再看';
  const tail = '总结中的独有结论。';

  void expectWait(WidgetTester t, String? label) {
    for (final text in [drafting, waiting]) {
      if (text == label) {
        expect(_reading(t), contains(text));
        final node = t.getSemantics(find.text(text));
        expect(node.label, text);
        expect(node.flagsCollection.isLiveRegion, isTrue);
      } else {
        expect(_reading(t), isNot(contains(text)));
        expect(find.bySemanticsLabel(text), findsNothing);
      }
    }
  }

  testWidgets('核对练习 · 等待文字和读屏随出题、核对切换，核对失败后清除', (t) async {
    final f = await start(t);
    await f.ask(0, '出一题。');
    final draft = f.client.responses.first;
    final split = _otherQuiz.indexOf('旱路');
    draft.delta('$intro\n${_otherQuiz.substring(0, split)}');
    await f.flush();
    expectWait(t, drafting);
    final id = t.getSemantics(find.text(drafting)).id;
    draft.delta(_otherQuiz.substring(split));
    await f.flush();
    expectWait(t, drafting);
    unawaited(draft.finish());
    await f.until(() => f.client.requests.length == 2);
    await f.flush();
    expectWait(t, waiting);
    expect(t.getSemantics(find.text(waiting)).id, id);
    await f.complete(1, '[]');
    expectWait(t, null);
    expect(find.text(notice), findsOneWidget);
    expect(find.text('水路'), findsOneWidget);
    expect(f.chat!.saved!.messages.last['content'], '$intro\n$_otherQuiz');
  });

  Future<void> reopenTail(_ChatFlow f) async {
    final t = f.tester;
    final chat = f.chat!;
    chat.initial = ChatSession.read(
      jsonDecode(jsonEncode(chat.saved!.toJson())),
    )..title = '题后内容回放';
    await t.pumpWidget(const SizedBox.shrink());
    t.view.physicalSize = const Size(320, 820);
    await t.pumpWidget(
      _app(
        AssistantPage(f.store, storage: chat, studyPlanStore: f.plans),
        brightness: _responses ? Brightness.dark : Brightness.light,
        scale: 1.3,
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('对话列表'));
    await t.pumpAndSettle();
    await f.tap('题后内容回放');
    expect(t.takeException(), isNull);
  }

  testWidgets('题后正文 · 分片、核对及未答阶段只收起最后一组之后的内容，答完自动展开', (t) async {
    final f = await start(t);
    await f.ask(0, '出两组题。');
    final draft = f.client.responses.first;
    const between = '以下规则适用于下一组。';
    draft.delta('$intro\n$_narrativeCourse\n$between\n$_otherQuiz\n');
    await f.flush();
    expect(find.textContaining(between, findRichText: true), findsWidgets);
    expect(find.text(folded), findsNothing);
    for (final chunk in ['总结中的', '独有结论。', '\n~~~dart\nprint(9027);\n~~~']) {
      draft.delta(chunk);
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 50));
        expect(_reading(t), isNot(contains('总结中的')));
        expect(find.byTooltip('复制代码'), findsNothing);
      }
      expect(find.text(folded), findsOneWidget);
    }
    unawaited(draft.finish());
    await f.until(() => f.client.requests.length == 2);
    hidden(t);
    expect(_reading(t), contains(intro));
    expect(find.textContaining(between, findRichText: true), findsWidgets);
    expect(find.textContaining(tail, findRichText: true), findsNothing);
    expect(find.text(folded), findsOneWidget);
    await f.complete(1, _studyResult([1, 0, 0]));
    expect(find.textContaining(between, findRichText: true), findsWidgets);
    expect(find.textContaining(tail, findRichText: true), findsNothing);
    expect(find.text(folded), findsOneWidget);
    await f.tap('水路');
    expect(find.text(folded), findsNothing);
    expect(find.textContaining(tail, findRichText: true), findsWidgets);
    expect(find.byTooltip('复制代码'), findsOneWidget);
    expect(f.client.requests, hasLength(2));
  });

  testWidgets('题后正文 · 整卷答满仍收起，可提前打开，重开后以交卷状态为准', (t) async {
    final f = await start(t);
    final paper = _otherQuiz.replaceFirst('"title"', '"mode":"exam","title"');
    await f.ask(0, '出一份整卷。');
    await f.checked(0, '$paper\n$tail');
    await f.tap('水路');
    expect(find.text(folded), findsOneWidget);
    expect(find.textContaining(tail, findRichText: true), findsNothing);
    await f.tap(folded);
    expect(find.textContaining(tail, findRichText: true), findsWidgets);
    await reopenTail(f);
    expect(find.text(folded), findsOneWidget);
    expect(find.textContaining(tail, findRichText: true), findsNothing);
    await f.tap('交卷查看成绩');
    expect(find.textContaining(tail, findRichText: true), findsWidgets);
    await reopenTail(f);
    expect(find.text(folded), findsNothing);
    expect(find.textContaining(tail, findRichText: true), findsWidgets);
    expect(f.client.requests, hasLength(1));
  });

  testWidgets('练习卡回归 · 重测收起题后正文，放弃、手动展开和交卷恢复', (t) async {
    final f = await start(t);
    final paper = _otherQuiz.replaceFirst('"title"', '"mode":"exam","title"');
    await f.ask(0, '出一份整卷。');
    await f.checked(0, '$paper\n$tail');
    final summary = find.textContaining(tail, findRichText: true);
    await f.tap(folded);
    await f.tap('水路');
    await f.tap('交卷查看成绩');
    expect(summary, findsWidgets);
    await f.scoreAction('重新测试');
    expect(summary, findsNothing);
    await f.tap('返回成绩');
    expect(summary, findsWidgets);
    await f.scoreAction('重新测试');
    await f.tap(folded);
    expect(summary, findsWidgets);
    await f.tap('返回成绩');
    await f.scoreAction('重新测试');
    await f.tap('水路');
    expect(summary, findsNothing);
    await f.tap('交卷查看成绩');
    expect(summary, findsWidgets);
    await reopenTail(f);
    expect(find.text('本次重测答对 1 / 1'), findsOneWidget);
    expect(summary, findsWidgets);
  });

  testWidgets('练习卡回归 · 清单退出重测恢复总结，逐题答完同步对话', (t) async {
    final f = await start(t);
    await f.ask(0, '出一道题。');
    await f.checked(0, '$_otherQuiz\n$tail');
    await f.tap('水路');
    await f.tap('查看成绩');
    final summary = find.textContaining(tail, findRichText: true);
    Future<void> back() async {
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
    }

    await f.tap('复习清单');
    await f.tap('1. 雾屿邮路的颜色约定');
    await f.scoreAction('重新测试');
    await back();
    await back();
    expect(summary, findsWidgets);
    expect(find.text('答对 1 / 1'), findsOneWidget);
    await f.tap('复习清单');
    await f.tap('1. 雾屿邮路的颜色约定');
    await f.scoreAction('重新测试');
    await f.tap('旱路');
    await back();
    await back();
    expect(find.text('首次答对 1 / 1'), findsOneWidget);
    expect(find.text('本次重测答对 0 / 1'), findsOneWidget);
    expect(find.text('回练错题'), findsOneWidget);
    await f.scoreAction('重新测试');
    expect(find.text(folded), findsOneWidget);
    await f.tap('水路');
    expect(summary, findsWidgets);
    await f.tap('查看成绩');
    expect(find.text('本次重测答对 1 / 1'), findsOneWidget);
    expect(find.text('回练错题'), findsNothing);
  });

  testWidgets('题后正文 · 多课最后一课完成后自动展开', (t) async {
    final f = await start(t);
    await f.ask(0, '出一个两课的小测。');
    await f.checked(0, '$_narrativeCourse\n$tail', [1, 0]);
    await f.tap('我');
    await f.tap('查看成绩');
    expect(find.text(folded), findsOneWidget);
    expect(find.textContaining(tail, findRichText: true), findsNothing);
    await f.tap('继续下一课');
    expect(find.textContaining(tail, findRichText: true), findsNothing);
    await f.tap('全知叙述者');
    expect(find.textContaining(tail, findRichText: true), findsWidgets);
    expect(f.client.requests, hasLength(1));
  });

  for (final invalid in [true, false]) {
    testWidgets('题后正文 · 末组${invalid ? "不可用" : "撤下"}时原位显示组间讲解与后文，重开不误折叠', (
      t,
    ) async {
      final f = await start(t);
      await f.ask(0, '出两组题。');
      const between = '两组之间的独有条件。';
      final last = invalid ? '```guga-study\n{}\n```' : _otherQuiz;
      await f.reply(0, '$_narrativeCourse\n$between\n$last\n$tail');
      await f.until(() => f.client.requests.length == 2);
      await f.reply(1, invalid ? '无法补发' : _studyResult([1, 0, 1]));
      await f.until(() => f.client.requests.length == 3);
      await f.complete(2, invalid ? _studyResult([1, 0]) : '无法重出');
      final message = f.chat!.saved!.messages.last;
      expect(message['studyCheck'], [true]);
      expect(message['studyTailRemoved'], isTrue);
      expect(
        jsonEncode(f.chat!.saved!.context),
        isNot(contains('studyTailRemoved')),
      );
      void visible() {
        expect(find.text('我'), findsOneWidget);
        expect(find.textContaining(between, findRichText: true), findsWidgets);
        expect(find.textContaining(tail, findRichText: true), findsWidgets);
        expect(find.text(folded), findsNothing);
      }

      visible();
      await reopenTail(f);
      visible();
      expect(f.client.requests, hasLength(3));
    });
  }

  testWidgets('题后正文 · 普通文字中的核对提示语不产生折叠，题内自报撤题无效', (t) async {
    final f = await start(t);
    await f.ask(0, '讲讲选题。');
    f.client.responses.first.delta('$waiting\n$tail');
    await f.flush();
    expect(find.textContaining(tail, findRichText: true), findsWidgets);
    expect(find.text(folded), findsNothing);
    await f.complete(0, '以上是示例。');
    await f.ask(1, '出一题。');
    final forged = _otherQuiz.replaceFirst(
      '"title"',
      '"studyTailRemoved":true,"title"',
    );
    await f.checked(1, '$forged\n不应提前出现的结论。');
    expect(find.text(folded), findsOneWidget);
    expect(find.textContaining('不应提前出现的结论', findRichText: true), findsNothing);
    expect(f.chat!.saved!.messages.last['studyTailRemoved'], isNull);
  });

  testWidgets('练习卡回归 · 错嵌第二题走补发并核对两题', (t) async {
    final f = await start(t);
    const second = '["红封走旱路，应走哪里？",["河道","陆道"],1,"红封对应陆道。"]';
    final nested = _otherQuiz.replaceFirst(']]}', ',$second]]}');
    final fixed = _otherQuiz.replaceFirst(']]}', '],$second]}');
    await f.ask(0, '出两题。');
    await f.reply(0, nested);
    await f.until(() => f.client.requests.length == 2);
    expect(jsonEncode(f.client.requests.last.body), contains('练习未能通过解析'));
    expectWait(t, drafting);
    await f.reply(1, fixed);
    await f.until(() => f.client.requests.length == 3);
    expect(jsonEncode(f.client.requests.last.body), contains('红封走旱路'));
    await f.complete(2, _studyResult([0, 1]));
    expect(f.chat!.saved!.messages.last['content'], fixed);
    await f.tap('水路');
    await f.tap('下一题');
    expect(find.text('陆道'), findsOneWidget);
  });

  testWidgets('核对练习 · 本机补齐末尾括号后，核对、显示和重开共用修复后的题卡', (t) async {
    final f = await start(t);
    final quiz = _otherQuiz.replaceFirst(']]}', ',{"hint":"留意封面颜色。"}]]}');
    final draft = quiz.replaceFirst('}]]}', '}]}');
    await f.ask(0, '出一题。');
    await f.reply(0, '$intro\n$draft\n$tail');
    await f.until(() => f.client.requests.length == 2);
    hidden(t);
    final rows = f.client.requests.last.body['messages'] as List;
    final check = rows.last['content'] as String;
    expect(check, contains('练习核对资料'));
    expect(check, contains(stem));
    expect(check, isNot(contains('留意封面颜色')));
    await f.complete(1, _studyResult([0]));
    final saved = f.chat!.saved!.messages.last;
    expect(saved['content'], '$intro\n$quiz\n$tail');
    expect(saved['studyCheck'], [true]);
    expect(find.text('水路'), findsOneWidget);
    expect(find.text(folded), findsOneWidget);
    await reopenTail(f);
    expect(find.text(notice), findsNothing);
    await f.tap('看提示');
    expect(find.text('留意封面颜色。'), findsOneWidget);
    await f.tap('水路');
    expect(find.text('回答正确'), findsOneWidget);
    expect(find.textContaining(tail, findRichText: true), findsWidgets);
    expect(f.client.requests, hasLength(2));
  });

  testWidgets('核对练习 · 讲解先显示，原题和重出题在核对期间逐帧隐藏，过程只记录一步', (t) async {
    final f = await start(t);
    await f.ask(0, '出一题。');
    final draft = f.client.responses.first;
    _emitModel(draft, {'reasoning_content': '原题思考标记'});
    for (final chunk in [
      '$intro\n```guga-st',
      'udy\n${_otherQuiz.split("\n")[1].split("旱路").first}',
      '旱路${_otherQuiz.split("旱路").last}',
    ]) {
      draft.delta(chunk);
      for (var i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 50));
        hidden(t);
      }
      expect(_reading(t), contains(intro));
    }
    expectWait(t, drafting);
    unawaited(draft.finish());
    await f.until(() => f.client.requests.length == 2);
    for (final (i, text) in [mismatch, replacement].indexed) {
      final response = f.client.responses[i + 1];
      _emitModel(response, {'reasoning_content': '核对内部推理378123'});
      response.delta(text);
      await f.flush();
      hidden(t);
      expectWait(t, waiting);
      unawaited(response.finish());
      await f.until(() => f.client.requests.length == i + 3);
      hidden(t);
    }
    expect(utf8.decode(f.client.requests[2].wire), contains('378123'));
    final second = utf8.decode(f.client.requests[3].wire);
    expectWait(t, waiting);
    expect(second, contains(fresh));
    for (final old in ['378123', stem, '绿色标记指定索桥。']) {
      expect(second, isNot(contains(old)));
    }
    await f.complete(3, _studyResult([1]));
    expect(_reading(t), contains(fresh));
    expect(find.text('索桥'), findsOneWidget);
    expectWait(t, null);
    expect(find.text(notice), findsNothing);
    expect(find.textContaining('核对练习'), findsOneWidget);
    final session = f.chat!.saved!;
    final answer = session.messages.last;
    expect(answer['studyCheck'], [true]);
    expect(
      (answer['processSteps'] as List).where((s) => s['name'] == 'study_check'),
      hasLength(1),
    );
    expect(answer['content'], contains(fresh));
    await f.ask(4, '讲讲下一步。');
    final sent = utf8.decode(f.client.requests.last.wire);
    for (final raw in [jsonEncode(session.toJson()), sent]) {
      for (final private in [
        stem,
        '按本题中的约定判断',
        '原题思考标记',
        '378123',
        '练习核对资料',
        '练习重出资料',
      ]) {
        expect(raw, isNot(contains(private)));
      }
    }
    expect(sent, isNot(contains('studyCheck')));
    expect(sent, isNot(contains(fresh)));
    await f.complete(4, '可以。');
  });

  for (final before in [true, false]) {
    testWidgets('核对练习 · 最后一题在工具${before ? "前" : "后"}，保留代码并排除推演和题后总结', (
      t,
    ) async {
      final f = await start(t);
      await f.ask(0, '出一题并计算。');
      const code = '```dart\nprint(12345);\n```';
      const trace = '~~~trace\n{"title":"私有推演内容"}\n~~~';
      const summary = '蓝封的答案是水路。';
      const ending = '最后再强调选第一项。';
      const quiz = '$_otherQuiz\n$summary\n';
      f.client.responses.first.delta(
        '$intro\n$code\n$trace\n${before ? quiz : ""}',
      );
      await f.flush();
      await f.query(0, 'calculate', {
        'expr': {
          'op': 'add',
          'args': [12, 3],
        },
      });
      await f.reply(1, before ? ending : '$quiz$ending');
      await f.until(() => f.client.requests.length == 3);
      final wire = utf8.decode(f.client.requests.last.wire);
      expect(wire, contains('print(12345)'));
      expect(wire, isNot(contains('私有推演内容')));
      expect(wire, isNot(contains(summary)));
      expect(wire, isNot(contains(ending)));
      await f.complete(2, _studyResult([0]));
      final saved = f.chat!.saved!.messages.last;
      expect(saved['studyCheck'], [true]);
      expect(saved['content'], contains(summary));
      expect(saved['content'], contains(ending));
    });
  }

  testWidgets('核对练习 · 工具前后各有题块，合并一次核对，工具历史不带原答案', (t) async {
    final f = await start(t);
    await f.ask(0, '分两组出题。');
    f.client.responses.first.delta('$intro\n$_otherQuiz\n');
    await f.flush();
    hidden(t);
    await f.query(0, 'calculate', {
      'expr': {
        'op': 'add',
        'args': [12, 3],
      },
    });
    hidden(t);
    await f.reply(1, _narrativeCourse);
    await f.until(() => f.client.requests.length == 3);
    hidden(t);
    for (final req in f.client.requests.skip(1)) {
      final wire = utf8.decode(req.wire);
      expect(wire, isNot(contains('按本题中的约定判断')));
      expect(wire, isNot(contains('我以亲历者的身份讲述')));
    }
    final check = utf8.decode(f.client.requests.last.wire);
    expect(check, contains(stem));
    expect(check, contains('哪个是第一人称？'));
    await f.complete(2, _studyResult([0, 1, 0]));
    expect(f.client.requests, hasLength(3));
    final saved = f.chat!.saved!.messages.last;
    expect(saved['studyCheck'], [true, true]);
    expect(stem.allMatches(saved['content']), hasLength(1));
    final blocks = replyBlocks(saved['content']).toList();
    expect(
      saved['toolSteps'].single['at'],
      inInclusiveRange(blocks.first.end, blocks.last.start),
    );
    expect(find.text('水路'), findsOneWidget);
    expect(find.text('分清谁在讲故事。'), findsOneWidget);
    expect(find.text(notice), findsNothing);
  });

  testWidgets('核对练习 · 新题重做失败，只给受影响的题块加说明', (t) async {
    final f = await start(t);
    await f.ask(0, '出两组题。');
    await f.reply(0, '$_narrativeCourse\n$_otherQuiz');
    await f.until(() => f.client.requests.length == 2);
    await f.reply(1, _studyResult([1, 0, 1]));
    await f.until(() => f.client.requests.length == 3);
    final rewrite = utf8.decode(f.client.requests.last.wire);
    expect(rewrite, contains(stem));
    expect(rewrite, isNot(contains('哪个是第一人称？')));
    await f.reply(2, replacement);
    await f.until(() => f.client.requests.length == 4);
    await f.complete(3, '[]');
    expect(f.chat!.saved!.messages.last['studyCheck'], [true, false]);
    expect(find.text('水路'), findsNothing);
    expect(find.text(notice), findsOneWidget);
    expect(
      t.getCenter(find.text('我')).dy,
      lessThan(t.getCenter(find.text(notice)).dy),
    );
    await f.tap('索桥');
    expect(find.text('回答正确'), findsOneWidget);
    expect(f.chat!.saved!.messages.last['studyCheck'], [true, false]);
  });

  testWidgets('核对练习 · 失败说明随消息重开和分支保留，非法字段、旧消息与模型自报无效', (t) async {
    final f = await start(t);
    final chat = f.chat!;
    final forged = _otherQuiz.replaceFirst(
      '"questions"',
      '"studyCheck":[true],"questions"',
    );
    await f.ask(0, '出一道辨析题。');
    await f.reply(0, '已核对。\n$forged');
    await f.until(() => f.client.requests.length == 2);
    await f.complete(1, '{"studyCheck":[true]}');
    expect(find.text(notice), findsOneWidget);
    expect(find.text('水路'), findsOneWidget);
    final saved = chat.saved!;
    expect(saved.messages.last['studyCheck'], [false]);
    final branch = saved.forkBefore(2)..compact(2, '讨论了邮路。');
    expect(branch.messages.last['studyCheck'], [false]);
    for (final payload in [
      saved.context,
      branch.context,
      branch.originalHistory().context,
    ]) {
      expect(jsonEncode(payload), isNot(contains('studyCheck')));
    }
    ChatSession reopen(Object? field) {
      final json = jsonDecode(jsonEncode(saved.toJson()));
      final answer = json['messages'].last as Map;
      if (field == null) {
        answer.remove('studyCheck');
      } else {
        answer['studyCheck'] = field;
      }
      return ChatSession.read(json)..title = '练习记录回放';
    }

    for (final bad in [
      '未核对',
      [0],
      [false, true],
      [],
      {'checked': false},
    ]) {
      expect(reopen(bad).messages.last, isNot(contains('studyCheck')));
    }
    for (final check in [
      [false],
      ['false'],
      null,
    ]) {
      chat.initial = reopen(check);
      await t.pumpWidget(const SizedBox.shrink());
      t.view.physicalSize = const Size(320, 820);
      await t.pumpWidget(
        _app(
          AssistantPage(f.store, storage: chat, studyPlanStore: f.plans),
          brightness: _responses ? Brightness.dark : Brightness.light,
          scale: 1.3,
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('对话列表'));
      await t.pumpAndSettle();
      await f.tap('练习记录回放');
      expectWait(t, null);
      expect(find.text('水路'), findsOneWidget);
      expect(
        find.text(notice),
        check is List<bool> ? findsOneWidget : findsNothing,
      );
      expect(t.takeException(), isNull);
    }
    expect(f.client.requests, hasLength(2));
  });

  testWidgets('核对练习 · 等待另一组补发时停止，保留已在本机修好的题', (t) async {
    final f = await start(t);
    final draft = _otherQuiz.replaceFirst(']]}', ']}');
    await f.ask(0, '出两组题。');
    await f.reply(0, '$intro\n$draft\n```guga-study\n{}\n```');
    await f.until(() => f.client.requests.length == 2);
    hidden(t);
    await t.tap(find.byTooltip('停止'));
    await f.flush();
    await f.reply(1, _narrativeCourse);
    expectWait(t, null);
    final saved = f.chat!.saved!.messages.last;
    expect(saved['content'], contains(_otherQuiz));
    expect(saved['studyCheck'], [false]);
    expect(find.text('水路'), findsOneWidget);
    expect(find.text(notice), findsOneWidget);
    expect(f.client.requests, hasLength(2));
  });

  testWidgets('核对练习 · 发现分歧后点停止，撤下原题且不采纳迟到的新题', (t) async {
    final f = await start(t);
    await f.ask(0, '出一题。');
    _emitModel(f.client.responses.first, {'reasoning_content': '原题思考标记'});
    await f.reply(0, '$intro\n$_otherQuiz');
    await f.until(() => f.client.requests.length == 2);
    await f.reply(1, mismatch);
    await f.until(() => f.client.requests.length == 3);
    await t.tap(find.byTooltip('停止'));
    await f.flush();
    await f.reply(2, replacement);
    hidden(t);
    expectWait(t, null);
    expect(f.chat!.saved!.messages.last['content'], contains('没有通过核对'));
    expect(find.textContaining('没有通过核对', findRichText: true), findsOneWidget);
    expect(find.text(notice), findsNothing);
    expect(f.client.requests, hasLength(3));
    final archive = jsonEncode(f.chat!.saved!.toJson());
    for (final private in [stem, fresh, '原题思考标记', '378123']) {
      expect(archive, isNot(contains(private)));
    }
  });

  for (final before in [true, false]) {
    testWidgets('核对练习 · 核对${before ? "前" : "中"}切到普通对话，后台完成后只写回原对话', (t) async {
      final f = await start(t);
      final chat = f.chat!;
      const question = '按印章出一道路线题。';
      await f.ask(0, question);
      if (before) await f.fresh();
      await f.reply(0, '$intro\n$_otherQuiz');
      await f.until(() => f.client.requests.length == 2);
      if (!before) await f.fresh();
      final pending = chat.saved!;
      expect(pending.messages.first['content'], question);
      expect(pending.messages.last['interrupted'], isTrue);
      hidden(t);
      expectWait(t, null);
      if (before) {
        await f.reply(1, _studyResult([0]));
      } else {
        await f.reply(1, mismatch);
        await f.until(() => f.client.requests.length == 3);
        hidden(t);
        expect(utf8.decode(f.client.requests.last.wire), contains('378123'));
        await f.reply(2, replacement);
        await f.until(() => f.client.requests.length == 4);
        hidden(t);
        expect(utf8.decode(f.client.requests.last.wire), contains(fresh));
        await f.reply(3, _studyResult([1]));
      }
      await f.until(() => chat.saved?.messages.last['interrupted'] != true);
      final saved = chat.saved!;
      expect(saved.id, pending.id);
      expect(saved.messages.last['studyCheck'], [true]);
      expect(saved.messages.last['content'], contains(before ? stem : fresh));
      expect(
        saved.messages.last['content'],
        isNot(contains(before ? fresh : stem)),
      );
      hidden(t);
      expect(_reading(t), isNot(contains(intro)));

      final next = before ? 2 : 4;
      await f.ask(next, '这一轮只聊绘画。');
      final sent = utf8.decode(f.client.requests.last.wire);
      for (final text in [question, intro, stem, fresh, '378123']) {
        expect(sent, isNot(contains(text)));
      }
      await f.complete(next, '先看笔触。');
      expect(chat.saved!.id, isNot(saved.id));
      hidden(t);
      chat.initial = saved;
      await t.tap(find.byTooltip('对话列表'));
      await t.pumpAndSettle();
      await f.tap(saved.title);
      expect(find.text(before ? '水路' : '索桥'), findsOneWidget);
      expect(find.text(notice), findsNothing);
      expect(find.textContaining(waiting, findRichText: true), findsNothing);
      expectWait(t, null);
      expect(f.client.requests, hasLength(next + 1));
    });
  }

  for (final action in ['停止', '首字超时', '收回记忆权限', '切走后收回记忆权限', '更换接口']) {
    testWidgets('核对练习 · $action 后不接收迟到分歧，不继续请求', (t) async {
      final f = await start(t, memory: action.endsWith('收回记忆权限'));
      await f.ask(0, '根据我的偏好出题。');
      await f.reply(0, '$intro\n$_otherQuiz');
      await f.until(() => f.client.requests.length == 2);
      hidden(t);
      final dynamic page = t.state(find.byType(AssistantPage));
      switch (action) {
        case '停止':
          await t.tap(find.byTooltip('停止'));
        case '首字超时':
          await t.pump(const Duration(seconds: 151));
        case '切走后收回记忆权限':
        case '收回记忆权限':
          expect(utf8.decode(f.client.requests.last.wire), contains('紫色印章'));
          if (action == '切走后收回记忆权限') {
            await f.fresh();
            expect(f.chat!.saved!.messages.last['interrupted'], isTrue);
          }
          // 回复中设置页禁止打开，直接变更当前权限以检验收包时的复查。
          page.capabilityPolicy = const AiCapabilityPolicy(
            disabled: {AiCapability.readMemory},
          );
        case '更换接口':
          _seed(model: 'other-local');
          await page.loadSettings();
      }
      await f.flush();
      final pending = f.chat!.saved;
      await f.reply(1, mismatch);
      await f.until(() => find.byTooltip('停止').evaluate().isEmpty);
      expectWait(t, null);
      if (action == '切走后收回记忆权限') {
        await f.until(() => !identical(f.chat!.saved, pending));
        expect(f.chat!.saved!.id, pending!.id);
        expect(f.chat!.saved!.messages.last['content'], isEmpty);
        expect(f.chat!.saved!.messages.last['studyCheck'], isNull);
      }
      expect(f.client.requests, hasLength(2));
      final saved = f.chat!.saved;
      expect(jsonEncode(saved?.toJson()), isNot(contains('378123')));
      if (action == '停止' || action == '首字超时') {
        expect(find.text(notice), findsOneWidget);
        expect(find.text('水路'), findsOneWidget);
        expect(saved!.messages.last['studyCheck'], [false]);
        await f.tap('水路');
        expect(find.text('回答正确'), findsOneWidget);
      } else {
        hidden(t);
        expect(saved?.messages.lastOrNull?['studyCheck'], isNot([true]));
      }
      if (f.memory != null) await f.drainMemoryReads();
    });
  }
}
