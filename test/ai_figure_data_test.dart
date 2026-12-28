import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/agent_reply.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/chat_turn.dart';
import 'package:guga_schedule/features/ai/completion.dart';
import 'package:guga_schedule/features/ai/figure_data.dart';
import 'package:guga_schedule/features/ai/files/document.dart';
import 'package:guga_schedule/features/ai/files/file_tools.dart';
import 'package:guga_schedule/features/ai/generative_ui/figure_context.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/delivery_text.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/repair.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/reply_blocks.dart';
import 'package:guga_schedule/features/ai/generative_ui/state.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/turn_access.dart';
import 'package:guga_schedule/features/ai/turn_history.dart';
import 'package:guga_schedule/features/ai/turn_input.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

const _chart = '<chart data={get_statistics.课时} unit="节"/>';
String _wrap(String source) => '```guga\n$source\n```';
GugaResult _read(String text) =>
    GugaParser().parse(replyBlocks(text).single.source).evaluate();

void main() {
  test('流式三张大表反复追加，只复用相同的常量，改值、换作用域和禁止键仍生效', () {
    final data = FigureData();
    var prefix = '';
    final first = <String>[];
    for (var i = 1; i <= 3; i++) {
      final rows = [
        for (var j = 0; j < 400; j++)
          {'月': '第$j期', '量': i * 1000 + j, '成本': j * 3, '备注': '内部007隐藏列'},
      ];
      final name = data.add('file_table', rows)!;
      final source = '<chart type="line" data={$name} x="月" series={["量"]}/>';
      final session = GugaPrefixSession();
      for (final tail in [
        '',
        '<text>{$name[399].量}',
        '<text>{$name[399].量}</text>',
      ]) {
        final text = data.bind('$prefix```guga\n$source$tail', streaming: true);
        final blocks = replyBlocks(text, streaming: true).toList();
        expect(blocks.take(i - 1).map((b) => b.source), first);
        final result = session.preview(blocks.last.source)!;
        expect(
          (result.nodes.first.props['data'] as List).last['量'],
          i * 1000 + 399,
        );
      }
      prefix += '${_wrap('$source<text>{$name[399].量}</text>')}\n';
      final block = replyBlocks(data.bind(prefix, streaming: true)).last;
      first.add(block.source);
      expect(session.finish(block.source).nodes.last.text, '${i * 1000 + 399}');
    }
    final source = first.first;
    final parser = GugaParser();
    expect(
      parser
          .parse(source.replaceFirst('1399', '8399'))
          .evaluate()
          .nodes
          .last
          .text,
      '8399',
    );
    expect(
      () => parser.parse('$source{@const file_table=[]}'),
      throwsA(isA<GugaLangException>()),
    );
    expect(
      () => parser.parse(source.replaceFirst('备注', 'constructor')),
      throwsA(isA<GugaLangException>()),
    );
    expect(FigureData.declaresTool(source), isTrue);
  });

  test('file_table 用班级原文分组，数值相等的编号和带百分号的组不能被改写', () async {
    final doc = SelectedDocument.parse(
      'csv',
      utf8.encode('班级,成绩,权重\n1.10,80,10%\n1.1,缺考,10%\n1.10,90,20%\n1.1,60,20%'),
    );
    final tool = selectedFileTools(
      [doc],
      () => true,
      figures: FigureData(),
    ).singleWhere((t) => t.name == 'file_table');
    final grades = jsonDecode(
      await tool.execute({
        'file': 1,
        'group': 1,
        'columns': [2],
        'numericColumns': [2],
        'agg': 'mean',
      }),
    );
    expect(grades['sample'], [
      {'班级': '1.10', '成绩': 85},
      {'班级': '1.1', '成绩': 60},
    ]);
    final count = jsonDecode(
      await tool.execute({'file': 1, 'group': 3, 'agg': 'count'}),
    );
    expect(count['sample'], [
      {'权重': '10%', '数量': 2},
      {'权重': '20%', '数量': 2},
    ]);
  });

  testWidgets('历史只读屏幕采用的字段，忽略叶子组件的子树、未知属性和落选值', (t) async {
    const secret = '私有0731';
    final data = FigureData()
      ..add('file_table', [
        {'量': 897, '备注': secret},
      ]);
    final saved = data.bind(
      _wrap(
        '<metric label="数量" value={file_table[0].量}>{file_table[0].备注}</metric>'
        '<chart data={{件:file_table[0].量}} value={file_table[0].备注}>'
        '<text>{file_table[0].备注}</text></chart>'
        '<image title={file_table[0].备注} alt="示意图"/>'
        '<slider min={0} max={99} value={file_table[0].备注}/>'
        '<select label="班级" options={["甲班","乙班"]} value={file_table[0].备注}/>',
      ),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Answer(saved, uiLanguage: UiLanguage.v2),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.text('甲班'), findsOneWidget);
    expect(find.textContaining(secret, findRichText: true), findsNothing);
    final history = figureContext(saved);
    expect(history, contains('数量 897'));
    expect(history, contains('甲班'));
    expect(history, isNot(contains(secret)));
  });

  test('回答从裸图起笔或缩进三格都能绑定，流式、入档和再次绑定一致', () {
    final data = FigureData()..add('file_table', [81, '内部明细']);
    for (final indent in ['', '   ']) {
      final raw = '$indent<card>成绩{file_table[0]}</card>';
      final saved = data.bind(raw, streaming: true);
      expect(FigureData.hasBindings(saved), isTrue);
      expect(_read(saved).nodes.single.text, '成绩81');
      expect(data.bind(raw), saved);
      expect(data.bind(saved), saved);
      expect(copyableReply(saved), '$indent[互动图解]');
    }
  });

  test('缺失版本的裸图和旧版不识别的围栏不把注入行当普通正文发出', () {
    final data = FigureData()..add('file_table', [81, '内部明细']);
    for (final (version, raw) in [
      (null, '  <card>{file_table[0]}</card>'),
      ('v2', '  <card>{file_table[0]}'),
      ('legacy', _wrap('<text>{file_table[0]}</text>')),
      (null, '```guga\n<text>{file_table[0]}</text>'),
    ]) {
      final source = data.bind('前文\n$raw', streaming: true);
      expect(source, contains('内部明细'));
      final s = ChatSession('term')..record('user', '问');
      s.record('assistant', source)['uiLanguage'] = version;
      expect(
        s.context.last['content'],
        allOf(contains('前文'), contains('〔图解〕'), isNot(contains('内部明细'))),
      );
      expect(s.canRecallPair(0), isFalse);
    }
  });

  test('中断副本、停止和分支保留本机图和获准图片，重试不继承旧工具或隐藏值', () {
    const url = 'https://cdn.example.org/a.jpg';
    final s = ChatSession('学期');
    final turn = ChatTurn(
      target: s,
      budget: AgentBudget(),
      isCurrent: () => true,
      publish: (_) {},
      onTimeout: () {},
    );
    addTearDown(turn.stop);
    turn.run.start();
    s.record('user', '本轮问题');
    turn.markSent();
    turn.run.figures
      ..add('fetch_url', {'值': 442, '隐': '内部明细'})
      ..addImages([
        (url: url, alt: '甲'),
        (url: 'https://cdn.example.org/b.jpg', alt: '乙'),
      ]);
    turn.reply.update(
      Completion()
        ..text = _wrap('<text>{fetch_url.值}</text><image src="$url"/>'),
    );
    final stopped = turn.captureStopped()!;
    expect(stopped.figureImages, {url});
    expect(stopped.partial, contains('内部明细'));
    final saved = turn.interruptedCopy(reason: '回复中断')!;
    saved.title = '改过的标题';
    final reopened = ChatSession.read(jsonDecode(jsonEncode(saved.toJson())));
    expect(reopened.title, '改过的标题');
    expect(canRetryAnswer(reopened, reopened.messages.last), isTrue);
    for (final copy in [
      reopened,
      reopened.forkBefore(2),
      reopened.forkBefore(2, inPlace: true),
    ]) {
      final answer = copy.messages.last;
      expect(answer['figureImages'], [url]);
      expect(answer['content'], stopped.partial);
      expect(
        copy.context.last['content'],
        allOf(contains('〔图解〕'), isNot(contains('内部明细')), isNot(contains(url))),
      );
      expect(copy.dataFigureAccess(1), isFalse);
      expect(copy.canRecallPair(0), isFalse);
    }
    expect(reopened.forkBefore(0, inPlace: true).messages, isEmpty);
    expect(copyableReply(stopped.partial), '[互动图解]');
    final next = AgentRun(s.id);
    expect(next.figures.images, isEmpty);
    expect(next.figures.add('fetch_url', {'值': 555}), 'fetch_url');
    expect(
      _read(
        next.figures.bind(_wrap('<text>{fetch_url.值}</text>')),
      ).nodes.single.text,
      '555',
    );
  });

  test('四种课表数据及其第二次调用都只留占位，不能借同条回答的附件图拿到原件', () {
    for (final tool in [
      'get_schedule',
      'get_exams',
      'get_statistics',
      'find_free_time',
    ]) {
      final data = FigureData()
        ..observe(tool, [8831])
        ..observe(tool, [8832])
        ..add('file_table', [294]);
      final private = _wrap('<text>课程{$tool[0]}</text>');
      final mixed = _wrap('<text>混合{${tool}_2[0]+file_table[0]}</text>');
      final session = ChatSession('term')..record('user', '画图');
      final a = session.record('assistant', data.bind('$private\n$mixed'))
        ..['uiLanguage'] = 'v2';
      expect(session.dataFigureAccess(1), isFalse, reason: tool);
      expect(session.inHistory(1), isFalse);
      expect(session.canRecallPair(0), isFalse);
      expect(session.context.last['content'], '〔图解〕\n〔图解〕');
      a['content'] = data.bind(
        '$private\n$mixed\n${_wrap('<text>可见{file_table[0]}</text>')}',
      );
      expect(session.dataFigureAccess(1), isTrue);
      final projected = session.context.last['content'] as String;
      expect(projected, startsWith('〔图解〕\n〔图解〕\n'));
      expect(projected, contains('可见294'));
      expect(projected, isNot(contains(tool)));
      expect(
        HistoryFigure.inMessage(
          a,
        ).where((f) => f.dataOriginal != null).single.index,
        2,
      );
    }
  });

  test('受限、失败或未核实的问答缺少 privateFigures 时也不能降级到原件访问', () {
    final data = FigureData()..add('fetch_url', [5731, '不公开']);
    final body = data.bind(_wrap('<text>读数{fetch_url[0]}</text>'));
    for (final (user, key, value) in [
      (true, 'fromCard', true),
      (true, 'failed', true),
      (false, 'failed', true),
      (true, 'status', 'old'),
      (false, 'status', 'old'),
      (true, 'story', true),
      (false, 'story', true),
      (true, 'scene', 'enter'),
      (true, 'scene', 'story'),
      (false, 'hasAttachments', true),
      (false, 'hasImages', true),
      (false, 'interrupted', true),
      (false, 'insufficientEvidence', true),
      (false, 'unverifiedWeb', true),
      (false, 'contextRead', true),
      (false, 'externalTool', true),
      (true, 'externalTool', true),
    ]) {
      final s = ChatSession('term');
      final q = s.record('user', '画图');
      final a = s.record('assistant', body)..['uiLanguage'] = 'v2';
      (user ? q : a)[key] = value;
      final reason = '${user ? '用户' : '助手'} $key=$value';
      expect(s.dataFigureAccess(1), isFalse, reason: reason);
      expect(s.inHistory(1), isFalse, reason: reason);
      final rows = s.outbound(memoryAllowed: (_) => true);
      expect(jsonEncode(rows), isNot(contains('5731')), reason: reason);
      expect(jsonEncode(rows), isNot(contains('fetch_url')), reason: reason);
    }
    final orphan = ChatSession('term')..record('assistant', body);
    orphan.messages.last['uiLanguage'] = 'v2';
    expect(orphan.dataFigureAccess(0), isFalse);
    expect(jsonEncode(orphan.context), isNot(contains('5731')));
  });

  test('选窗后撤回文件、记忆或对话来源，出站历史和已选的改图目标同时失效', () {
    final term = LocalTerm.create('撤权');
    final data = FigureData()..add('web_search', [4729, '不公开']);
    final body = data.bind(_wrap('<text>读数{web_search[0]}</text>'));
    for (final key in [
      'libraryRefs',
      'inheritedLibraryRefs',
      'readChats',
      'chatReferences',
      'memoryOrigin',
      'memoryRevisions',
      'memories',
      'exposedMemories',
    ]) {
      final s = ChatSession(term.id)..record('user', '画图');
      s.record('assistant', body).addAll({
        'uiLanguage': 'v2',
        'privateFigures': true,
        key: switch (key) {
          'memoryOrigin' => 'local',
          'exposedMemories' || 'memoryRevisions' => {'m': 1},
          _ => <Data>[],
        },
      });
      const question = '换成卡片';
      s.record('user', question);
      var permitted = true;
      final h = TurnHistory.prepare(
        session: s,
        decision: TurnAccess.resolve(text: question),
        term: term,
        question: question,
        content: question,
        contextualInput: false,
        figures: GugaUiStateRegistry(),
        cards: () => null,
        allowAvailability: false,
        memoryAllowed: (_) => permitted,
      );
      final edit = h.edit;
      expect(edit, isNotNull, reason: key);
      expect(edit!.current(), isTrue);
      expect(edit.historyContent, contains('读数4729'));
      expect(edit.historyContent, isNot(contains('不公开')));
      permitted = false;
      expect(edit.current(), isFalse, reason: key);
      expect(s.dataFigureAccess(1, memoryAllowed: (_) => permitted), isFalse);
      expect(
        jsonEncode(s.outbound(memoryAllowed: (_) => permitted)),
        isNot(contains('4729')),
      );
      expect(s.canRecallPair(0), isFalse);
    }
  });

  test('未展示列的长度不改变上下文计量、压缩触发和切分位置，覆盖长历史缓存', () {
    ChatSession build(int size) {
      final data = FigureData()
        ..add('file_table', [341, '隐' * size, '明细' * size]);
      final body = data.bind(_wrap('<text>合计{file_table[0]}</text>'));
      final s = ChatSession('a');
      for (var i = 0; i < 3; i++) {
        s.record('user', '表格$i')['hasAttachments'] = true;
        s.record('assistant', body).addAll({
          'uiLanguage': 'v2',
          'privateFigures': true,
        });
      }
      return s;
    }

    final a = build(1), b = build(3900);
    for (final n in [3, 128]) {
      for (final s in [a, b]) {
        while (s.messages.length < 2 * n) {
          s.record('user', '下一个问题');
          s.record('assistant', '普通回答');
        }
        expect(s.tokens, estimateTokens(jsonEncode(s.context)));
      }
      expect(a.tokens, b.tokens);
      expect(a.shouldCompact(16384), b.shouldCompact(16384));
      expect(
        a.automaticSplit(16384, historyRoom: 2048),
        b.automaticSplit(16384, historyRoom: 2048),
      );
    }
  });

  test('每次成功调用各有名称，跨图只绑定引用，重复展示不会再加声明', () {
    final data = FigureData();
    final stats = {
      '课时': {'代数': 2},
    };
    data.observe('get_statistics', stats);
    data.observe('get_statistics', stats);
    data.observe('get_statistics', {
      '课时': {'代数': 6},
    });
    data.observe('read_context', {'记录': '不可引用'});
    final first = _wrap(_chart);
    final second = _wrap(
      '<text>{get_statistics_2.课时.代数 + get_statistics_3.课时.代数}</text>',
    );
    final answer = data.bind('前言\n$first\n说明\n$second');
    final parts = replyBlocks(answer).toList();
    expect(parts, hasLength(2));
    expect(parts.first.source, isNot(contains('get_statistics_2')));
    expect(parts.last.source, isNot(contains('get_statistics=')));
    expect(
      GugaParser().parse(parts.last.source).evaluate().nodes.single.text,
      '8',
    );
    expect(data.bind(answer), answer);
    expect(FigureData.withoutBindings(answer), '前言\n$first\n说明\n$second');
    final denied = _wrap('<text>{read_context.记录}</text>');
    expect(data.bind(denied), denied);
  });

  test('本地声明、成员、普通文字和其他围栏不触发绑定', () {
    final data = FigureData()..add('file_table', [1, 2]);
    for (final source in [
      '说明 file_table\n```dart\n<text>{file_table}</text>\n```',
      '~~~~markdown\n${_wrap("<text>{file_table}</text>")}\n~~~~',
      '<!doctype html>\n<card>{file_table}</card>',
      _wrap('<text>file_table</text><caption value="file_table"/>'),
      _wrap('<text>{"file_table"}</text>'),
      _wrap('{@const a=1, file_table=[2]}<text>{file_table[0]}</text>'),
      _wrap('{@state file_table=1}<text>{file_table}</text>'),
      _wrap('{@const t={file_table:1}}<text>{t.file_table}</text>'),
      _wrap('<text>{[1].map(file_table=>file_table+1)[0]}</text>'),
      _wrap('<text>{file_table_2}</text>'),
      _wrap('{#each [1,2] as file_table}<text>{file_table}</text>{/each}'),
    ]) {
      expect(data.bind(source), source, reason: source);
    }
    expect(
      _read(
        data.bind(_wrap(r'<text>{`行数${file_table.length}`}</text>')),
      ).nodes.single.text,
      '行数2',
    );
  });

  test('恶意表格文字保持原值，不能结束声明、围栏或插入脚本和业务块', () {
    const raw =
        '</script>`\n```\n{"/"} }<button ask>恶意</button>\u2028\u2029\n```guga-card';
    final data = FigureData()
      ..add('file_table', [
        {'列': raw},
      ]);
    final answer = data.bind(_wrap('<text>{file_table[0].列}</text>'));
    expect(answer, isNot(contains('</script>')));
    expect(replyBlocks(answer), hasLength(1));
    expect(_read(answer).nodes.single.text, raw);
    expect(copyableReply(answer), '[互动图解]');
  });

  test('长度按转义后的源码计，拒绝不合法字面量且不占据后续名称', () {
    final data = FigureData();
    expect(data.add('file_table', ['a' * 8001]), isNull);
    expect(
      data.add('file_table', ['a' * 8000, 'b' * 8000, 'c' * 8000]),
      isNull,
    );
    expect(data.add('file_table', ['`' * 4000]), isNull);
    expect(
      data.add('file_table', [
        {'__proto__': 1},
      ]),
      isNull,
    );
    expect(data.add('file_table', [double.infinity]), isNull);
    expect(data.add('a=2}<text/>', []), isNull);
    expect(
      data.add('file_table', ['a' * 8000, 'b' * 8000, 'c' * 7990]),
      'file_table',
    );
    expect(
      _read(
        data.bind(_wrap('<text>{file_table[2].length}</text>')),
      ).nodes.single.text,
      '7990',
    );
  });

  test('流式半截引用不污染停止快照，围栏完成后可以重放', () {
    final data = FigureData()
      ..add('fetch_url', {
        'tables': [
          [
            {'值': 19},
          ],
        ],
      });
    const start = '前言\n```guga\n<text>{fetch_url.tables[0]';
    final half = data.bind(start, streaming: true);
    expect(half, contains('{@const fetch_url='));
    expect(interruptedReply(half).text, isNot(contains('19')));
    const end = '$start[0].值}</text>\n```';
    final finalText = data.bind(end);
    expect(data.bind(end, streaming: true), finalText);
    expect(_read(finalText).nodes.single.text, '19');
  });

  test('存档保留图，历史、跨对话原件和复制都不带隐藏列，缺少来源标记也不回发', () {
    const secret = '未展示列0713';
    final data = FigureData()
      ..add('file_table', [
        {'科目': '甲', '值': 1, '备注': secret},
      ]);
    for (final source in [
      '<card><text>{file_table[0].值}</text></card>',
      _wrap('<text>{file_table[0].值}</text>'),
      '<card><text>{file_table[0].坏属性}</text></card>',
    ]) {
      final saved = data.bind('前文\n$source\n后文');
      expect(saved, contains(secret));
      final session = ChatSession('term')
        ..record('user', '请画图')
        ..record('assistant', saved);
      session.messages.last['uiLanguage'] = 'v2';
      final read = ChatSession.read(jsonDecode(jsonEncode(session.toJson())));
      expect(read.messages.last['content'], saved);
      final history = read.context.last['content'] as String;
      expect(history, isNot(contains(secret)));
      expect(history, isNot(contains('{@const file_table=')));
      if (!source.contains('坏属性')) {
        expect(history, contains('file_table[0].值'));
        expect(history, contains('图解初始数据'));
      }
      expect(read.canRecallPair(0), isFalse);
      expect(copyableReply(saved), '前文\n[互动图解]\n后文');
    }
  });

  test('只按实际表格和图表取行，长序列注明完整行数并限制历史增量', () {
    final values = [
      for (var i = 0; i < 180; i++)
        {'月': '第$i期', '销量': 341 + i, '成本': 641 + i, '备注': '未展示列'},
    ];
    final data = FigureData()..add('file_table', values);
    final answer = data.bind(
      _wrap(
        '<chart type="line" data={file_table} x="月" series={["销量","成本"]}/>',
      ),
    );
    final history = figureContext(answer);
    expect(history, contains('180行'));
    expect(history, contains('仅列前'));
    expect(history, contains('["月","销量","成本"]'));
    expect(history, contains('["第9期",350,650]'));
    expect(history, isNot(contains('第179期')));
    expect(history, isNot(contains('未展示列')));
    expect(history.length, lessThan(1600));
    final table = figureContext(
      data.bind(
        _wrap(
          '<table columns={["月份","成本"]} rows={file_table.slice(3,5).map(r=>[r.月,r.成本])}/>'
          '<metric label="首期成本" value={file_table[0].成本}/>'
          '{#if false}<text>{file_table[0].备注}</text>{/if}',
        ),
      ),
    );
    expect(table, contains('["第3期",644]'));
    expect(table, contains('["第4期",645]'));
    expect(table, contains('首期成本 641'));
    for (final value in ['第5期', '未展示列', '销量', '341']) {
      expect(table, isNot(contains(value)));
    }
  });

  test('混有课表的图完全隔离；同一消息的附件图独立授权，拒绝敏感读数和失效来源', () {
    final data = FigureData()
      ..add('file_table', [45])
      ..add('get_schedule', [55])
      ..add('get_schedule', [56]);
    final mixed = _wrap('<text>合计{file_table[0]+get_schedule_2[0]}</text>');
    final single = _wrap('<text>读数{file_table[0]}</text>');
    final answer = data.bind('$mixed\n$single');
    expect(figureContext(answer), startsWith('〔图解〕\n'));
    expect(figureContext(answer), contains('读数45'));
    expect(
      figureContext(answer, permits: (s) => !s.contains('读数45')),
      '〔图解〕\n〔图解〕',
    );
    final session = ChatSession('a')..record('user', '看附件');
    session.messages.last['hasAttachments'] = true;
    final saved = session.record('assistant', answer)
      ..addAll({'uiLanguage': 'v2', 'privateFigures': true, 'libraryRefs': []});
    expect(session.outbound(memoryAllowed: (_) => false), isEmpty);
    expect(
      session.outbound(memoryAllowed: (_) => true).last['content'],
      contains('读数45'),
    );
    saved['interrupted'] = true;
    expect(
      jsonEncode(session.outbound(memoryAllowed: (_) => true)),
      isNot(contains('读数45')),
    );
  });

  test('重画优先绑定本轮结果，没有同名结果时仅复用唯一匹配的原件', () {
    FigureBindings saved(int n) {
      final data = FigureData()..add('file_table', [n]);
      return FigureBindings.read(
        replyBlocks(
          data.bind(_wrap('<text>{file_table[0]}</text>')),
        ).single.source,
      )!;
    }

    final a = saved(17), b = saved(28);
    final redraw = _wrap('<text>值{file_table[0]}</text>');
    final data = FigureData();
    expect(_read(data.bind(redraw, originals: [a])).nodes.single.text, '值17');
    expect(data.bind(redraw, originals: [a, b]), redraw);
    data.add('file_table', [39]);
    expect(_read(data.bind(redraw, originals: [a])).nodes.single.text, '值39');
  });

  test('关闭后早期网页不触发额外压缩，切回时恢复估算，保留服务商计量下限', () {
    final s = ChatSession('demo');
    for (var i = 0; i < 4; i++) {
      s.record('user', '问题$i');
      s.record(
        'assistant',
        i == 3 ? '结论\n```html\n<p>${'a' * 72000}</p>\n```' : '回答$i',
      );
    }
    const window = 16384;
    expect(s.shouldCompact(window), isTrue);
    expect(s.shouldCompact(window, visualization: false), isFalse);
    expect(s.historyTokens(visualization: false), lessThan(300));
    expect(s.shouldCompact(window, usage: 16000, visualization: false), isTrue);
    expect(
      s.automaticSplit(window, historyRoom: 4096, visualization: false),
      4,
    );
    expect(s.automaticSplit(window, historyRoom: 4096), 8);
    expect(s.shouldCompact(window), isTrue);
  });

  test('关闭可视化只发旧表图可见数据和正文，既不发网页也不影响恢复编辑', () {
    final data = FigureData()
      ..add('file_table', [
        {'月份': '9月', '销量': 374, '备注': '未展示'},
      ]);
    final chart = _wrap('<chart data={file_table} x="月份" series={["销量"]}/>');
    final term = LocalTerm.create('班级');
    final s = ChatSession(term.id)
      ..record('user', '网页')
      ..record('assistant', '正文\n```html\n<h1>旧页面</h1>\n```');
    s.record('user', '表格')['hasAttachments'] = true;
    final body = data.bind(chart);
    s.record('assistant', body).addAll({
      'uiLanguage': 'v2',
      'privateFigures': true,
    });
    const question = '几月的销量？';
    s.record('user', question);
    TurnHistory history(bool enabled) => TurnHistory.prepare(
      session: s,
      decision: TurnAccess.resolve(text: question),
      term: term,
      question: question,
      content: question,
      contextualInput: false,
      figures: GugaUiStateRegistry(),
      cards: () => null,
      allowAvailability: false,
      visualization: enabled,
    );
    final before = history(true);
    expect(before.edit, isNotNull);
    final disabled = history(false);
    final plain = jsonEncode(disabled.messages);
    expect(disabled.edit, isNull);
    for (final expected in ['9月', '374', '正文']) {
      expect(plain, contains(expected));
    }
    for (final hidden in ['file_table', '未展示', '旧页面', '改图', '<chart']) {
      expect(plain, isNot(contains(hidden)));
    }
    expect(jsonEncode(history(false).messages), plain);
    expect(s.messages[3]['content'], body);
    expect(history(true).messages, before.messages);
  });

  test('同轮两次取表各画一图，追问重取首表后仍能单独修第二张图', () async {
    final data = FigureData()
      ..add('file_table', [157, '甲未展示'])
      ..add('file_table', [238, '乙未展示']);
    final one = _wrap('<text>甲班{file_table[0]}</text>');
    final two = _wrap('<text>乙班{file_table_2[0]}</text>');
    final term = LocalTerm.create('班级');
    final session = ChatSession(term.id);
    session.record('user', '对比')['hasAttachments'] = true;
    session.record('assistant', data.bind('$one\n$two')).addAll({
      'uiLanguage': 'v2',
      'privateFigures': true,
    });
    const question = '改下第二张图';
    session.record('user', question);
    final history = TurnHistory.prepare(
      session: session,
      decision: TurnAccess.resolve(text: question),
      term: term,
      question: question,
      content: question,
      contextualInput: false,
      figures: GugaUiStateRegistry(),
      cards: () => null,
      allowAvailability: false,
    );
    final edit = history.edit!;
    expect(edit.bindings.keys, [1, 2]);
    expect(jsonEncode(history.messages), isNot(contains('未展示')));
    final run = AgentRun('next')..start();
    addTearDown(run.finish);
    expect(run.figures.add('file_table', [369]), 'file_table');
    final redraw = run.figures.bind(
      '$one\n$two',
      originals: edit.bindings.values,
    );
    expect(
      replyBlocks(
        redraw,
      ).map((b) => GugaParser().parse(b.source).evaluate().nodes.single.text),
      ['甲班369', '乙班238'],
    );
    final patched = await checkGugaReply(
      '```guga-patch\n[["乙班","第二班"]]\n```',
      run: run,
      active: () => true,
      plain: false,
      contextLimit: 32000,
      editSource: edit.source,
      originals: edit.originals,
      bindings: edit.bindings,
      request: (_) => fail('唯一匹配本地图不需另发请求'),
    );
    expect(_read(patched).nodes.single.text, '第二班238');
    expect(patched, contains('乙未展示'));
    expect(patched, isNot(contains('甲未展示')));
  });

  test('过长的原件仅给摘要，整图重写仅在该摘要实际入窗且授权有效时能取旧值', () async {
    final term = LocalTerm.create('旧图');
    final data = FigureData()..add('file_table', [872, '内部记录']);
    const question = '做成一张卡片';
    final session = ChatSession(term.id)
      ..record('user', '看表')
      ..record(
        'assistant',
        data.bind(
          _wrap('{@const memo="${'示例' * 1400}"}<text>件数{file_table[0]}</text>'),
        ),
      );
    session.messages.last.addAll({'uiLanguage': 'v2', 'privateFigures': true});
    session.record('user', question);
    final history = TurnHistory.prepare(
      session: session,
      decision: TurnAccess.resolve(text: question),
      term: term,
      question: question,
      content: question,
      contextualInput: false,
      figures: GugaUiStateRegistry(),
      cards: () => null,
      allowAvailability: false,
    );
    final text = history.messages[1]['content'] as String;
    expect(text, contains('件数872'));
    expect(text, isNot(contains('memo')));
    expect(text, isNot(contains('内部记录')));
    final run = AgentRun('redraw')..start();
    addTearDown(run.finish);
    final edit = history.edit!;
    final reply = AgentReply(run: run, active: () => true, publish: (_) {})
      ..pendingEdit = () => edit;
    addTearDown(reply.close);
    reply.update(Completion()..text = _wrap('<card>件数{file_table[0]}</card>'));
    expect(reply.visible, isNot(contains('内部记录')));
    edit.sent = true;
    expect(reply.visible, contains('内部记录'));
    expect(_read(reply.visible).nodes.single.text, '件数872');
    session.reset();
    expect(reply.visible, isNot(contains('内部记录')));
  });

  test('补丁按原图分别还原本地数据，不能猜测、覆盖或伪造注入行', () async {
    final run = AgentRun('bound-edit');
    final data = FigureData()..add('file_table', [582, 627]);
    final source = replyBlocks(
      data.bind(_wrap('<text>甲班{file_table[0]}</text>')),
    ).single.source;
    final original = FigureBindings.read(source)!;
    Future<String> update(String match, String change) => checkGugaReply(
      '```guga-patch\n${jsonEncode([
        [match, change],
      ])}\n```',
      run: run,
      active: () => true,
      plain: false,
      contextLimit: 32000,
      editSource: original.source,
      originals: {1: original.source},
      bindings: {1: original},
      request: (prompt) => fail('不得把本地图送修'),
    );
    final good = await update('甲班', '一班');
    expect(replyBlocks(good).single.source, source.replaceFirst('甲班', '一班'));
    for (final (find, replace) in [
      ('627', '311'),
      ('<text>', '{@const file_table=[311]}\n<text>'),
      ('<text>', '{@state x=2, file_table_2 = [311]}<text>'),
      ('甲班', '{@const fetch_url = [311]}乙班'),
    ]) {
      final result = await update(find, replace);
      expect(replyBlocks(result).single.source, source);
    }
  });

  test('补丁合并后才绑定本轮工具，出错的图不送在线修复', () async {
    final run = AgentRun('patch');
    run.figures.add('get_statistics', {
      '课时': {'数学': 5},
    });
    const old = '<text>课时</text>\n';
    final patch =
        '```guga-patch\n${jsonEncode([
          ['课时', '{get_statistics.课时.数学}'],
        ])}\n```';
    expect(run.figures.bind(patch), patch);
    Future<String> check(String body, {String? original}) => checkGugaReply(
      body,
      editSource: original,
      run: run,
      active: () => true,
      plain: false,
      contextLimit: 32000,
      request: (prompt) => fail('不得发起在线修复'),
    );
    final result = await check(patch, original: old);
    expect(_read(result).nodes.single.text, '5');
    final bad = run.figures.bind(
      _wrap('<chart data={get_statistics.课时} type="unknown"/>'),
    );
    final failed = await check(bad);
    expect(copyableReply(failed), isNot(contains('数学')));
  });

  testWidgets('在同一条流式消息中逐段补齐真实数据图表，前面的文字始终可见', (t) async {
    final data = FigureData()
      ..add('get_statistics', {
        '课时': {'代数': 42, '物理': 32},
      });
    const start = '```guga\n<title>本学期</title>\n';
    for (final tail in [
      '',
      '<chart data={get_sta',
      '<chart data={get_statistics.课时}',
      _chart,
      '$_chart\n```',
    ]) {
      final live = !tail.endsWith('```');
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Answer(
                data.bind('$start$tail', streaming: live),
                uiLanguage: UiLanguage.v2,
                streaming: live,
              ),
            ),
          ),
        ),
      );
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('本学期'), findsOneWidget);
      expect(find.text('图解暂时无法显示'), findsNothing);
      expect(t.takeException(), isNull);
    }
    await t.pumpAndSettle();
    expect(find.byIcon(Icons.ios_share_rounded), findsOneWidget);
  });
}
