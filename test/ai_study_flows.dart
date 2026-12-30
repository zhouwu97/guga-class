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
    await _selectStudyFile(f, '区域,记录\n南窗,结霜');
    await t.tap(find.byTooltip('发送'));
    await f.flush();
    expect(f.client.requests, hasLength(1));
    await f.tap('继续');
    await f.until(() => f.client.requests.length == 2);
    final request = utf8.decode(f.client.requests.last.wire);
    expect(request, contains('我想复习'));
    expect(request, isNot(contains('结霜')));
    expect(request, isNot(contains('分成 3 课')));
    expect(request, isNot(contains('前缀和逐格累加')));
    await f.query(1, 'read_file', {'file': 1});
    expect(utf8.decode(f.client.requests.last.wire), contains('结霜'));
    await f.complete(2, '已读到观察记录。');
    expect(chat.saved!.messages[2]['content'], '[邮路.csv]');
    expect(find.text('已答 0 / 1 题'), findsNothing);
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
      await f.complete(0, _otherQuiz);
      if (score) {
        await f.tap('旱路');
        await f.tap('查看成绩');
        await f.tap('用成绩和题干起草追问');
      } else {
        await f.tap('引用原题要提示');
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
    await f.complete(0, _narrativeCourse);
    await f.tap('引用原题要提示');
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
    await f.complete(0, _narrativeCourse);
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
    await f.tap('复习');
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, '带我学叙述视角，给我一组互动练习。');
    expect(f.client.requests, isEmpty);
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
    await f.tap('练习记录');
    await t.pumpAndSettle();
    expect(find.text('高频电路'), findsNothing);
    expect(find.text('Dijkstra 最短路径'), findsNothing);
    expect(find.text('离线示例'), findsNothing);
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
    expect(find.text('随堂测试'), findsNothing);
    expect(f.client.requests, isEmpty);
  });
}
