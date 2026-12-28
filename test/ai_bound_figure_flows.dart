part of 'ai_lesson_test.dart';

// 保留取文件、解析、确认、工具调用和入档的正式路径，只替换系统文件选择器。
class _TablePicker extends FilePicker {
  _TablePicker(this.file);
  final PlatformFile file;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => FilePickerResult([file]);
}

void _boundFigureFlows() {
  String firstAnswer(_ChatFlow f) {
    final rows = f.client.requests.last.body['messages'] as List;
    final replies = rows.where((row) => row['role'] == 'assistant');
    expect(replies, isNotEmpty, reason: '图所在的历史回答必须可见');
    return replies.first['content'] as String;
  }

  String raw(_ChatFlow f) => utf8.decode(f.client.requests.last.wire);

  Future<void> attach(_ChatFlow f, {bool temporary = false}) async {
    final t = f.tester;
    final bytes = utf8.encode(
      '月份,甲店,内部备注\n7月,147,未展现单元格\n8月,196,乙\n9月,244,丙\n10月,321,丁\n11月,935,隐藏末行',
    );
    final file = (await t.runAsync(() async {
      final dir = await (await Directory(
        'build/par-b',
      ).create(recursive: true)).createTemp('figure-chat-');
      return File('${dir.path}/销量.csv').writeAsBytes(bytes);
    }))!;
    addTearDown(() async {
      await file.delete();
      await file.parent.delete();
    });
    FilePicker.platform = _TablePicker(
      PlatformFile(name: '销量.csv', size: bytes.length, path: file.path),
    );
    await f.start();
    if (temporary) {
      await t.tap(find.byTooltip('临时对话'));
      await t.pumpAndSettle();
    }
    await t.tap(find.byTooltip('添加附件').first);
    await t.pumpAndSettle();
    await f.tap('文件');
    await f.until(() => find.byType(ComposerAttachments).evaluate().isNotEmpty);
    await f.send('用前四个月的销量做一张图');
    await f.tap('继续');
    await f.until(() => f.client.requests.isNotEmpty);
  }

  testWidgets('可视化关闭后仍可读取表格并做统计，不发送作图指令或工具', (t) async {
    final f = _ChatFlow(t, [
      _Response(200),
      _Response(200),
    ], chat: _MemoryChat({'visualization': false, 'memory_enabled': false}));
    await attach(f);
    final wire = raw(f);
    expect(wire, contains('销量.csv'));
    expect(wire, isNot(contains('file_table')));
    expect(wire, isNot(contains('用表格画图')));
    expect(wire, isNot(contains('未展现单元格')));
    for (final tool in ['read_file', 'search_file', 'file_stats']) {
      expect(wire, contains(tool));
    }
    await f.query(0, 'file_stats', {'file': 1, 'column': 2});
    expect(raw(f), contains('935'));
    await f.reply(1, '最高销量为 935。');
    await f.waitForFigure();
    expect(f.chat!.saved!.messages.last['content'], '最高销量为 935。');
  });

  testWidgets('数据图追问 临时对话能接着问，退出后无存档也不向新对话带图', (t) async {
    final f = _ChatFlow(
      t,
      List.generate(4, (_) => _Response(200)),
      chat: _Chat(),
    );
    await attach(f, temporary: true);
    await f.query(0, 'file_table', {'file': 1});
    await f.reply(1, _block('<text>七月销量{file_table[0].甲店}</text>\n'));
    await f.until(() => find.byTooltip('停止').evaluate().isEmpty);
    await f.send('七月多少件？');
    await f.until(() => f.client.requests.length == 3);
    expect(firstAnswer(f), contains('七月销量147'));
    expect(raw(f), isNot(contains('未展现单元格')));
    await f.reply(2, '147 件。');
    await f.until(() => find.byTooltip('停止').evaluate().isEmpty);
    expect(f.chat!.saved, isNull);
    await t.tap(find.byTooltip('新对话'));
    await t.pumpAndSettle();
    await f.send('新的问题');
    await f.until(() => f.client.requests.length == 4);
    expect(raw(f), isNot(contains('七月销量')));
    expect(raw(f), isNot(contains('未展现单元格')));
    await f.reply(3, '新回答');
    await f.waitForFigure();
    expect(f.chat!.saved!.messages, hasLength(2));
  });

  testWidgets('数据图追问 表格只发可见行列，隔轮改折线再连改两次仍能重放完整数据', (t) async {
    final f = _ChatFlow(
      t,
      List.generate(6, (_) => _Response(200)),
      chat: _Chat(),
    );
    await attach(f);
    expect(
      jsonEncode(f.client.requests.first.body['tools']),
      contains('file_table'),
    );
    await f.query(0, 'file_table', {'file': 1});
    const ask = '甲店每月增长多少？';
    const source =
        '<chart type="bar" data={file_table.slice(0,4)} x="月份" series={["甲店"]}/>\n<button ask>$ask</button>\n';
    await f.reply(1, _block(source));
    await f.waitForFigure();
    final saved = f.chat!.saved!.messages.last['content'] as String;
    expect(saved, contains('隐藏末行'));
    await f.tap(ask);
    await f.until(() => f.client.requests.length == 3);
    final prior = firstAnswer(f);
    expect(prior, contains(source.trim()));
    for (final text in [
      '7月',
      '8月',
      '9月',
      '10月',
      '甲店',
      '147',
      '196',
      '244',
      '321',
    ]) {
      expect(prior, contains(text));
    }
    void noExtraData() {
      final sent = raw(f);
      for (final value in ['{@const file_table=', '未展现单元格', '内部备注', '隐藏末行']) {
        expect(sent.contains(value), isFalse, reason: value);
      }
      expect(firstAnswer(f), isNot(contains('935')));
      expect(
        jsonEncode(f.client.requests.last.body['tools']),
        isNot(contains('file_table')),
      );
    }

    noExtraData();
    await f.reply(2, '相邻两月依次增加 49、48、77 件。');
    await f.waitForFigure();
    expect(f.chat!.saved!.messages[2]['content'], ask);
    await f.send('改成折线图');
    await f.until(() => f.client.requests.length == 4);
    expect(utf8.encode(firstAnswer(f)), orderedEquals(utf8.encode(prior)));
    noExtraData();
    final patch = jsonEncode([
      [source.trim(), source.trim().replaceFirst('"bar"', '"line"')],
    ]);
    await f.reply(3, '```guga-patch\n$patch\n```');
    await f.waitForFigure();
    final updated = f.chat!.saved!.messages.last['content'] as String;
    expect(updated, saved.replaceFirst('"bar"', '"line"'));
    final chart = GugaParser().parse(updated).evaluate().nodes.first;
    expect(chart.props['type'], 'line');
    expect((chart.props['data'] as List).map((r) => r['甲店']), [
      147,
      196,
      244,
      321,
    ]);
    var expected = updated;
    for (final (i, oldType, newType) in [
      (4, 'line', 'area'),
      (5, 'area', 'bar'),
    ]) {
      await f.send('将刚才的图改成 $newType');
      await f.until(() => f.client.requests.length == i + 1);
      noExtraData();
      expect(firstAnswer(f), prior);
      final change = jsonEncode([
        ['type="$oldType"', 'type="$newType"'],
      ]);
      await f.reply(i, '```guga-patch\n$change\n```');
      await f.waitForFigure();
      expected = expected.replaceFirst('type="$oldType"', 'type="$newType"');
      expect(f.chat!.saved!.messages.last['content'], expected);
    }
    expect(t.takeException(), isNull);
  });

  testWidgets('数据图追问 搜索结果的可见读数可改成新图，其他说明和网址不回传', (t) async {
    final f = _ChatFlow(
      t,
      List.generate(4, (_) => _Response(200)),
      chat: _Chat(),
      allowTavily: true,
      paths: [
        'chat/completions',
        'https://api.tavily.com/search',
        'chat/completions',
        'chat/completions',
      ],
    );
    await f.start(profile: {'tavily_key': 'tvly-test-only'});
    await f.send('查询甲馆开放日的参观人数');
    f.requestTool(0, 'web_search', {'query': '甲馆开放日参观人数'});
    await f.flush();
    await t.tap(find.text('知道了'));
    await f.flush();
    await f.until(() => f.client.requests.length == 2);
    final web = f.client.responses[1];
    web.chunk(
      jsonEncode({
        'results': [
          {
            'url': 'https://hall.example.org/news',
            'title': '开放日统计',
            'content': '详见当日图片说明',
          },
        ],
        'images': [
          {
            'url': 'https://hall.example.org/seen.jpg',
            'description': '到访5173人次',
          },
          {
            'url': 'https://hall.example.org/other.jpg',
            'description': '未展示的图片说明',
          },
        ],
      }),
    );
    unawaited(web.events.close());
    await f.until(() => f.client.requests.length == 3);
    await f.reply(
      2,
      '据参观统计 [1]。\n\n${_block('<text>{web_search.images[0].alt}</text>\n')}',
    );
    await f.waitForFigure();
    expect(f.chat!.saved!.messages.last['content'], contains('未展示的图片说明'));
    expect(f.chat!.saved!.messages.last['figureImages'], [
      'https://hall.example.org/seen.jpg',
      'https://hall.example.org/other.jpg',
    ]);
    await f.send('把刚才的数据放进一张卡片');
    await f.until(() => f.client.requests.length == 4);
    expect(firstAnswer(f), contains('到访5173人次'));
    for (final value in [
      '{@const web_search=',
      '未展示的图片说明',
      'other.jpg',
      'seen.jpg',
    ]) {
      expect(raw(f).contains(value), isFalse, reason: value);
    }
    const card =
        '<card title="参观情况"><text>{web_search.images[0].alt}</text></card>\n';
    await f.reply(3, _block(card));
    await f.waitForFigure();
    expect(f.chat!.saved!.messages.last['figureImages'], isNull);
    final updated = f.chat!.saved!.messages.last['content'] as String;
    expect(updated, contains(card.trim()));
    expect(
      GugaParser().parse(updated).evaluate().nodes.single.children.single.text,
      '到访5173人次',
    );
  });

  testWidgets('数据图追问 读回网页表格后换接口先确认，获准后只带表内显示的单元格', (t) async {
    final chat = _Chat();
    final f = _ChatFlow(t, [_Response(200)], chat: chat);
    final data = FigureData()
      ..add('fetch_url', {
        'tables': [
          [
            {'馆名': '银杏馆', '票数': 675, '赠票名单': '未展示的赠票名单'},
            {'馆名': '水杉馆', '票数': 513, '赠票名单': '乙'},
          ],
        ],
      });
    const table =
        '<table columns={["场馆","张数"]} rows={fetch_url.tables[0].slice(0,1).map(r=>[r.馆名,r.票数])}/>\n';
    final session = ChatSession(f.store.book.active.id)
      ..provider = 'https://prior.example.org'
      ..title = '票务存档'
      ..record('user', '列出第一家场馆的票数')
      ..record('assistant', data.bind('数据来自公告 [1]。\n\n${_block(table)}'));
    // 正式联网轮也会在问题上记 webQuery，不能靠未标记的普通问题触发确认。
    session.messages.first['webQuery'] = true;
    session.messages.last.addAll({
      'uiLanguage': 'v2',
      'privateFigures': true,
      'agentSearch': true,
      'webSources': [
        {
          'url': 'https://hall.example.org/tickets',
          'title': '票务公告',
          'pageRead': true,
        },
      ],
    });
    await chat.save(session);
    chat.initial = chat.saved;
    await f.start();
    await t.tap(find.byTooltip('对话列表'));
    await t.pumpAndSettle();
    await f.tap('票务存档');
    expect(find.text('银杏馆'), findsOneWidget);
    for (final choice in ['取消', '继续']) {
      await f.send('刚才这家有多少票？');
      expect(find.text('更换服务商'), findsOneWidget);
      expect(f.client.requests, isEmpty);
      await f.tap(choice);
    }
    await f.until(() => f.client.requests.length == 1);
    expect(
      firstAnswer(f),
      allOf(contains('数据来自公告'), contains('银杏馆'), contains('675')),
    );
    for (final value in ['{@const fetch_url=', '水杉馆', '赠票名单']) {
      expect(raw(f).contains(value), isFalse, reason: value);
    }
    await f.reply(0, '共有675张。');
    await f.waitForFigure();
  });

  testWidgets('数据图追问 课表统计只留占位，下一轮仍可重新查询', (t) async {
    final f = _ChatFlow(
      t,
      List.generate(4, (_) => _Response(200)),
      chat: _Chat(),
    );
    const course = '稀有晶体测量课';
    f.store.book.active.saveManual((
      name: course,
      weekday: 1,
      startSection: 1,
      endSection: 2,
      weeks: [1, 2],
      teacher: null,
      location: null,
      note: null,
    ));
    await f.start();
    await f.send('查询课时并画图');
    await f.query(0, 'get_statistics', {});
    await f.reply(
      1,
      '按课程统计。\n\n${_block('<chart data={get_statistics.课时} title="本期课时图"/>\n')}',
    );
    await f.waitForFigure();
    expect(f.chat!.saved!.messages.last['content'], contains(course));
    await f.send('一共多少课时？');
    await f.until(() => f.client.requests.length == 3);
    expect(firstAnswer(f), contains('〔图解〕'));
    for (final value in ['{@const get_statistics=', course, '本期课时图']) {
      expect(raw(f).contains(value), isFalse, reason: value);
    }
    await f.query(2, 'get_statistics', {});
    expect(raw(f), contains(course));
    await f.reply(3, '共四课时。');
    await f.waitForFigure();
  });
}
