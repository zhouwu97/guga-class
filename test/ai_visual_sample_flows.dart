part of 'ai_lesson_test.dart';

void _visualSampleFlows() {
  Future<_ChatFlow> upload(
    WidgetTester t,
    String name,
    String csv,
    String prompt,
    int count,
  ) async {
    final f = _ChatFlow(
      t,
      List.generate(count, (_) => _Response(200)),
      chat: _MemoryChat({'memory_enabled': false, 'pet': 'off'}),
    );
    final bytes = utf8.encode(csv);
    final file = (await t.runAsync(() async {
      final dir = await Directory('build').createTemp('visual-sample-');
      return File('${dir.path}/$name').writeAsBytes(bytes);
    }))!;
    addTearDown(() async {
      await file.delete();
      await file.parent.delete();
    });
    FilePicker.platform = _TablePicker(
      PlatformFile(name: name, size: bytes.length, path: file.path),
    );
    await f.start();
    await t.tap(find.byTooltip('添加附件').first);
    await t.pumpAndSettle();
    await f.tap('文件');
    await f.until(() => find.byType(ComposerAttachments).evaluate().isNotEmpty);
    await f.send(prompt);
    expect(f.client.requests, isEmpty);
    await f.tap('继续');
    await f.until(() => f.client.requests.isNotEmpty);
    return f;
  }

  String wire(_ChatFlow f) => utf8.decode(f.client.requests.last.wire);
  String saved(_ChatFlow f) =>
      f.chat!.saved!.messages.last['content'] as String;

  testWidgets('校园样例 自习表切折线再关图，保留零和缺失值，备注不进入后续请求', (t) async {
    final f = await upload(
      t,
      '自习.csv',
      samples.studyCsv,
      samples.studyPrompt,
      4,
    );
    await f.query(0, 'file_table', {'file': 1});
    // 上传授权后的工具预览与后续历史分开检查。第五行不在三行预览里。
    expect(wire(f), isNot(contains('周五隐列7281')));
    await f.reply(1, _block('${samples.studyFigure}\n'));
    await f.waitForFigure();
    final bar = saved(f);
    expect(bar, contains('周五隐列7281'));
    final rows =
        GugaParser().parse(bar).evaluate().nodes.single.props['data'] as List;
    expect(rows.map((r) => r['英语']), [30, 0, null, 55, 45]);
    expect(rows.map((r) => r['高数']), [45, 60, 75, 30, 90]);
    await f.ask(2, '换成折线图，别改数据。');
    expect(wire(f), contains('周五'));
    expect(wire(f), isNot(contains('周五隐列7281')));
    final patch = jsonEncode([
      ['type="bar"', 'type="line"'],
    ]);
    await f.reply(2, '```guga-patch\n$patch\n```');
    await f.waitForFigure();
    expect(saved(f), bar.replaceFirst('type="bar"', 'type="line"'));
    await _toggleVisuals(f, false);
    await f.ask(3, '周五高数比英语多学了多久？只要文字。');
    for (final marker in [
      '周五隐列7281',
      '内部丙',
      'guga-patch',
      '{@const file_table',
      '<chart',
    ]) {
      expect(wire(f), isNot(contains(marker)), reason: marker);
    }
    final history = (f.client.requests.last.body['messages'] as List)
        .where((m) => m['role'] == 'assistant')
        .map((m) => m['content'])
        .join();
    for (final word in ['周五', '高数', '英语', '90', '45']) {
      expect(history, contains(word));
    }
    // 模拟不遵守纯文字指令的服务端，保留合法 Markdown。
    await f.reply(3, '**多学了 45 分钟。**\n\n```html\n<p>多余网页</p>\n```\n');
    await f.waitForFigure();
    expect(saved(f), contains('**多学了 45 分钟。**'));
    expect(saved(f), isNot(contains('多余网页')));
    expect(find.byType(HtmlInline), findsNothing);
    expect(f.chat!.saved!.messages[1]['content'], bar);
    expect(f.client.requests, hasLength(4));
    expect(t.takeException(), isNull);
  });

  testWidgets('校园样例 自习表限定三列，工具预览和存档都不使用备注', (t) async {
    final f = await upload(
      t,
      '自习.csv',
      samples.studyCsv,
      '只读取前三列画图，不要读取或展示备注列。',
      2,
    );
    await f.query(0, 'file_table', {
      'file': 1,
      'columns': [1, 2, 3],
    });
    await f.reply(1, _block('${samples.studyFigure}\n'));
    await f.waitForFigure();
    for (final value in ['内部甲', '内部乙', '内部丙', '内部丁', '周五隐列7281']) {
      for (final request in f.client.requests) {
        expect(utf8.decode(request.wire), isNot(contains(value)));
      }
      expect(saved(f), isNot(contains(value)));
    }
    final rows =
        GugaParser().parse(saved(f)).evaluate().nodes.single.props['data']
            as List;
    expect(rows.last, {'星期': '周五', '高数': 90, '英语': 45});
  });

  testWidgets('校园样例 班号相似、零分混缺考，聚合结果经图表和追问传递', (t) async {
    final f = await upload(
      t,
      '班级.csv',
      samples.gradeCsv,
      samples.gradePrompt,
      3,
    );
    await f.query(0, 'file_table', samples.gradeArgs);
    await f.reply(1, _block('${samples.gradeFigure}\n'));
    await f.waitForFigure();
    final result = GugaParser().parse(saved(f)).evaluate().nodes.single;
    expect(result.props['data'], [
      {'班级': '1.10', '成绩': 80},
      {'班级': '1.1', '成绩': 50},
    ]);
    expect(saved(f), isNot(contains('学号')));
    await f.ask(2, '两个班均分相差多少？');
    final prior =
        (f.client.requests.last.body['messages'] as List).firstWhere(
              (m) => m['role'] == 'assistant',
            )['content']
            as String;
    for (final word in ['1.10', '1.1', '80', '50']) {
      expect(prior, contains(word));
    }
    expect(prior, isNot(contains('0006')));
    await f.reply(2, '1.10 班高出 30 分。');
    await f.waitForFigure();
    expect(f.client.requests, hasLength(3));
    expect(t.takeException(), isNull);
  });
}
