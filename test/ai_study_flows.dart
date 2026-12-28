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

void _studyFlows() {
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
    await f.complete(1, _narrativeCourse);
    expect(find.text('分清谁在讲故事。'), findsOneWidget);
    expect(find.text('我以亲历者的身份讲述。'), findsNothing);
    await f.tap('我');
    expect(find.textContaining('回答正确'), findsWidgets);
  });

  testWidgets('互动复习 · 交互推演先出草稿，残缺或无效数据不展示原文', (t) async {
    final f = _ChatFlow(t, [_Response(200), _Response(200)], chat: _Chat());
    await f.start();
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await f.tap('互动复习');
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, '染格');
    await f.tap('交互推演');
    await t.pumpAndSettle();
    expect(f.client.requests, isEmpty);
    final text = t
        .widget<TextField>(find.byType(TextField).first)
        .controller!
        .text;
    expect(text, contains('染格'));
    expect(text, contains('交互推演'));
    await t.tap(find.byTooltip('发送'));
    await f.until(() => f.client.requests.isNotEmpty);
    const invalid = '```trace\n{"why":"隐藏步骤"}';
    await f.complete(0, invalid);
    expect(find.textContaining('隐藏步骤'), findsNothing);
    expect(find.textContaining('推演数据不完整', findRichText: true), findsWidgets);
    await f.ask(1, '重试');
    expect(utf8.decode(f.client.requests.last.wire), isNot(contains('隐藏步骤')));
    await f.complete(1, '$invalid\n```');
    expect(find.textContaining('隐藏步骤'), findsNothing);
    expect(find.byKey(const ValueKey('trace-next')), findsNothing);
  });

  testWidgets('互动复习 · 资料入口先授权再读取，换同名文件不使用旧题或成绩', (t) async {
    final chat = _Chat();
    final f = _ChatFlow(t, List.generate(4, (_) => _Response(200)), chat: chat);
    await f.start();
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    for (final (i, route) in ['水路', '旱路'].indexed) {
      final bytes = utf8.encode('封面,线路\n蓝封,$route');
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
      if (i == 1) {
        await t.tap(find.byTooltip('对话列表'));
        await t.pumpAndSettle();
      }
      await f.tap('互动复习');
      await t.pumpAndSettle();
      await f.tap('用学习资料开始');
      await t.pumpAndSettle();
      await f.tap('文件');
      await f.until(
        () => find.byType(ComposerAttachments).evaluate().isNotEmpty,
      );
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
      await f.complete(
        2 * i + 1,
        '邮路.csv 第 2 行\n${_otherQuiz.replaceFirst("蓝封走水路", "蓝封走$route").replaceFirst("],0,", "],$i,")}',
      );
      expect(find.text('已答 0 / 1 题'), findsOneWidget);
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
    await f.tap('互动复习');
    await t.pumpAndSettle();
    expect(find.text('离线示例'), findsOneWidget);
    await f.tap('生成互动课程');
    expect(find.textContaining('请输入要学的主题'), findsOneWidget);
    await t.enterText(find.byType(TextField).last, '叙述视角');
    await f.tap('生成互动课程');
    await t.pumpAndSettle();
    expect(f.client.requests, isEmpty);
    expect(
      t.widget<TextField>(find.byType(TextField).first).controller!.text,
      contains('叙述视角'),
    );
    await t.tap(find.byTooltip('发送'));
    await f.until(() => f.client.requests.length == 1);
    expect(f.system(0), contains('guga-study'));
    expect(f.system(0), contains('study_plan'));
    expect(f.system(0), isNot(contains('高频电路')));
    await f.complete(0, _narrativeCourse);
    expect(find.text('分清谁在讲故事。'), findsOneWidget);
    expect(find.text('我以亲历者的身份讲述。'), findsNothing);
    await f.tap('他');
    expect(find.text('回答有误，正确答案是 B'), findsOneWidget);
    await f.tap('查看成绩');
    expect(chat.saved!.messages.last['studyProgress'], isNotEmpty);
    await f.tap('回练错题');
    await f.tap('我');
    await f.tap('查看成绩');
    expect(find.text('首次答对 0 / 1 题'), findsOneWidget);
    await f.tap('带成绩进入第 2 课');
    expect(find.text('上一课 · 1 个易错点'), findsOneWidget);
    await f.tap('全知叙述者');
    await f.tap('查看成绩');
    await f.tap('用成绩和题干起草追问');
    expect(f.client.requests, hasLength(1));
    final draft = t
        .widget<TextField>(find.byType(TextField).first)
        .controller!
        .text;
    expect(draft, contains('视野'));
    expect(draft, contains('首次答对 1 / 1 题'));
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
    await f.complete(2, _otherQuiz);
    expect(find.text('水路'), findsOneWidget);
    expect(find.text('按本题中的约定判断。'), findsNothing);
    await f.tap('水路');
    await f.tap('查看成绩');
    final rows = chat.saved!.messages;
    expect(rows[1]['studyProgress'], isNot(equals(rows.last['studyProgress'])));
    await t.tap(find.byTooltip('对话列表'));
    await t.pumpAndSettle();
    expect(find.text('复习计划'), findsOneWidget);
    await f.tap('互动复习');
    await t.pumpAndSettle();
    expect(find.text('叙述视角'), findsOneWidget);
    expect(find.text('雾屿邮路的颜色约定'), findsOneWidget);
    await f.tap('叙述视角');
    await t.pumpAndSettle();
    expect(find.text('已完成 2 / 2 课'), findsOneWidget);
    await f.tap('1. 叙述者');
    await t.pumpAndSettle();
    expect(find.text('首次答对 0 / 1 题'), findsOneWidget);
    expect(f.client.requests, hasLength(3));
  });

  testWidgets('互动复习 · 引用原题提示、换科后的普通追问、重新打开旧题引用', (t) async {
    final chat = _Chat();
    final f = _ChatFlow(t, List.generate(5, (_) => _Response(200)), chat: chat);
    await f.start();
    await f.ask(0, '教我辨别叙述者，出题');
    await f.complete(0, _narrativeCourse);
    await f.tap('引用原题要提示');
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
    await f.tap('互动复习');
    await t.pumpAndSettle();
    await f.tap('叙述视角');
    await t.pumpAndSettle();
    await f.tap('1. 叙述者');
    await t.pumpAndSettle();
    await f.tap('引用原题要提示');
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
      expect(find.text('随堂测试'), findsNothing);
      expect(find.text('高频电路'), findsNothing);
    }
    await f.ask(4, '按雾屿邮路约定出一道互动题，蓝封走水路。');
    f.client.responses[4].delta(_otherQuiz.split('旱路').first);
    await f.flush();
    expect(find.textContaining('questions'), findsNothing);
    expect(find.text('水路'), findsNothing);
    await f.complete(4, '旱路${_otherQuiz.split("旱路").last}');
    expect(find.text('水路'), findsOneWidget);
  });

  testWidgets('互动复习 · 无接口时只提供设置与主动离线体验', (t) async {
    final f = _ChatFlow(t, [], chat: _Chat());
    await f.start(configured: false);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await f.tap('互动复习');
    await t.pumpAndSettle();
    expect(find.text('设置 AI 接口'), findsOneWidget);
    expect(find.text('离线示例'), findsOneWidget);
    expect(find.text('生成互动课程'), findsNothing);
    expect(find.text('随堂测试'), findsNothing);
    expect(f.client.requests, isEmpty);
  });
}
