import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/agent_runtime.dart';
import 'package:guga_schedule/features/ai/figure_data.dart';
import 'package:guga_schedule/features/ai/figure_images.dart';
import 'package:guga_schedule/features/ai/files/document.dart';
import 'package:guga_schedule/features/ai/files/file_tools.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/reply_blocks.dart';
import 'package:guga_schedule/features/ai/public_page.dart';
import 'package:guga_schedule/features/ai/research.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/web_search.dart';

import 'trace_samples_v1.dart';

SelectedDocument _csv(String rows) =>
    SelectedDocument.parse('csv', utf8.encode(rows));

AgentTool _table(
  FigureData data,
  SelectedDocument doc, {
  bool Function()? active,
}) => selectedFileTools(
  [doc],
  active ?? () => true,
  figures: data,
).singleWhere((tool) => tool.name == 'file_table');

Future<Data> _read(AgentTool tool, [Data args = const {}]) async =>
    jsonDecode(await tool.execute({'file': 1, ...args}));

String _value(FigureData data, String expression) {
  final source = data.bind('```guga\n<text>{$expression}</text>\n```');
  return GugaParser().parse(source).evaluate().nodes.single.text;
}

void main() {
  test('图解语言 v1 的空值、数值和错误边界', () {
    final parser = GugaParser();
    for (final e in expressionOutputs.entries) {
      final node = parser
          .parse('<text>{${e.key}}</text>')
          .evaluate()
          .nodes
          .single;
      expect(node.text, e.value, reason: e.key);
    }
    expect(parser.parse(textDivision).evaluate().nodes.single.text, 'Infinity');
    for (final e in expressionErrors.entries) {
      expect(
        () => parser.parse(e.value).evaluate(),
        throwsA(isA<GugaLangException>().having((err) => err.line, '行号', 1)),
        reason: e.key,
      );
    }
  });

  test('旧图重放只向图表节点交付选定列，错误也不回显隐藏列名', () {
    final parser = GugaParser();
    final input = '<chart data={[${jsonEncode(syntheticRow)}]} $chartFields/>';
    final props = parser.parse(input).evaluate().nodes.single.props;
    expect(props['data'], [visibleRow]);
    expect(props.toString(), isNot(contains(hiddenValue)));
    expect(props.toString(), isNot(contains(hiddenColumn)));
    final chart = GugaChartData.read(props);
    expect(chart.labels, ['实践']);
    expect(chart.series.single.values, [2]);
    expect(chart.series.single.label, '已修');
    for (final field in ['类别', '已修']) {
      expect(
        () => parser
            .parse(
              input.replaceFirst(
                chartFields,
                chartFields.replaceFirst(field, '不存在'),
              ),
            )
            .evaluate(),
        throwsA(
          isA<GugaLangException>().having(
            (err) => err.message,
            '错误反馈',
            isNot(contains(hiddenColumn)),
          ),
        ),
      );
    }
  });

  test('图节点保留列别名与推断顺序，饼图不保留零值行和已折叠的行名', () {
    Map<String, Object?> project(String chart) =>
        GugaParser().parse(chart).evaluate().nodes.single.props;
    final rows = jsonEncode([
      syntheticRow,
      {...syntheticRow, '已修': 0},
    ]);
    final renamed = project(
      '<chart data={$rows} x="类别" '
      'series={[{key:"已修",label:"学分",unused:"$hiddenValue"}]}/>',
    );
    expect(renamed.toString(), isNot(contains(hiddenValue)));
    expect(GugaChartData.read(renamed).series.single.label, '学分');
    final inferred = project('<chart data={$rows}/>');
    expect(inferred.toString(), isNot(contains(hiddenValue)));
    expect(GugaChartData.read(inferred).series.single.values, [2, 0]);
    final slices = project(
      '<chart type="pie" data={{a:10,b:9,c:8,d:7,e:6,'
      'f:5,"$hiddenValue":1,"$hiddenColumn":0}}/>',
    );
    expect(slices.toString(), isNot(contains(hiddenValue)));
    expect(slices.toString(), isNot(contains(hiddenColumn)));
    final pie = GugaChartData.read(slices);
    expect(pie.labels.last, '其他 2 项');
    expect(pie.series.single.values.last, 6);
  });

  test('宿主选列先于工具、求值与历史绑定，撤权后旧图不可引用', () async {
    final host = FigureData();
    var active = true;
    final tool = _table(host, _csv(syntheticCsv), active: () => active);
    final result = await _read(tool, {
      'columns': [1, 2],
    });
    const chart = '<chart data={file_table} $chartFields/>';
    final source = host.bind('```guga\n$chart\n```');
    for (final text in [jsonEncode(result), source]) {
      expect(text, isNot(contains(hiddenColumn)));
      expect(text, isNot(contains(hiddenValue)));
    }
    expect(result['sample'], [visibleRow]);
    expect(source, contains('实践'));
    final saved = FigureBindings.read(replyBlocks(source).single.source)!;
    expect(saved.source, '$chart\n');
    expect(saved.restore(chart), isNot(contains(hiddenValue)));
    active = false;
    expect(
      (await _read(tool, {
        'columns': [1, 2],
      }))['error'],
      isNotNull,
    );
    final denied = FigureData();
    expect(denied.bind('```guga\n$chart\n```'), isNot(contains('实践')));
    expect(FigureData.declaresTool('{@const file_table=[]}\n$chart'), isTrue);
  });

  test('表头先补单位再去重，保留编号和混合文本，只对数值列的空项填 null', () {
    final rows = tableRows(
      [' 编号 ', '比率', '比率(%)', '值', '值', '值', '混合', ''],
      [
        ['001', '50%', '2', '1,020.4', '1e3', '-.25', '50%', '甲'],
        ['002', '', '4', '', '-12', '3', '近半'],
      ],
    );
    expect(rows.first, {
      '编号': '001',
      '比率(%)': 50,
      '比率(%)2': 2,
      '值': 1020.4,
      '值2': 1000,
      '值3': -.25,
      '混合': '50%',
      '第8列': '甲',
    });
    expect(rows.last['比率(%)'], isNull);
    expect(rows.last['值'], isNull);
    expect(rows.last['第8列'], '');
  });

  test('只有附了表格才声明 file_table，限定本轮附件，撤销授权不再登记', () async {
    final data = FigureData();
    final text = SelectedDocument.parse('txt', utf8.encode('a,b'));
    final csv = _csv('月份,销量\n六月,30');
    for (final docs in [
      <SelectedDocument>[],
      [text],
    ]) {
      expect(
        selectedFileTools(docs, () => true, figures: data).map((t) => t.name),
        isNot(contains('file_table')),
      );
    }
    var active = true;
    final tool = selectedFileTools(
      [text, csv],
      () => active,
      figures: data,
    ).singleWhere((t) => t.name == 'file_table');
    expect(tool.source, ToolSource.attachment);
    expect(await _read(tool), contains('error'));
    final pending = _read(tool, {'file': 2});
    active = false;
    expect(await pending, contains('error'));
    expect(await _read(tool, {'file': 2}), contains('error'));
    expect(
      data.bind('```guga\n<text>{file_table.length}</text>\n```'),
      isNot(contains('@const')),
    );
  });

  test('多工作表需指定名称，使用原始表头行和所选表列宽，完整行只在本机引用', () async {
    final data = FigureData();
    final tool = _table(
      data,
      SelectedDocument.restore({
        'unit': '行',
        'parts': [
          [
            3,
            ['导出结果'],
            '销售',
          ],
          [
            7,
            ['月份', '商店', '销量'],
            '销售',
          ],
          [
            8,
            ['1月', '甲', '18'],
            '销售',
          ],
          [
            9,
            ['2月', '乙', '41'],
            '销售',
          ],
          [
            12,
            ['3月', '丙', '3'],
            '销售',
          ],
          [
            13,
            ['4月', '丁', '61'],
            '销售',
          ],
          [
            1,
            ['甲', '乙', '丙', '丁'],
            '统计',
          ],
        ],
      }),
    );
    const page = {
      'sheet': '销售',
      'header': 7,
      'columns': [3, 1],
    };
    for (final args in <Data>[
      {},
      {'sheet': '不存在'},
      {...page, 'header': 2},
      {
        ...page,
        'columns': [4],
      },
    ]) {
      expect(await _read(tool, args), contains('error'));
    }
    final first = await _read(tool, page);
    expect(first['columns'], ['销量', '月份']);
    expect(first['rows'], 4);
    expect(first['sample'], hasLength(3));
    expect(jsonEncode(first), isNot(contains('4月')));
    expect(_value(data, 'file_table[3].销量'), '61');
    final second = await _read(tool, {...page, 'from': 2, 'limit': 1});
    expect(second['figure'], 'file_table_2');
    expect(second['total'], 4);
    expect(_value(data, 'file_table_2[0].月份'), '2月');
  });

  test('分组先算全表再分页，均值排除空项，按首次出现排序，空分组不覆盖同名文字', () async {
    final tool = _table(
      FigureData(),
      _csv('数量,额,备注\n乙,0.1,甲\n甲,,甲\n乙,,甲\n乙,0.2,乙\n未填写,1,甲\n,2,乙'),
    );
    Future<List> grouped(String agg, {int from = 1}) async =>
        (await _read(tool, {'group': 1, 'agg': agg, 'from': from}))['sample'];
    expect(await grouped('sum'), [
      {'数量': '乙', '额': 0.3},
      {'数量': '甲', '额': null},
      {'数量': '未填写', '额': 1},
    ]);
    expect((await grouped('mean')).first, {'数量': '乙', '额': 0.15});
    expect((await grouped('count')).first, {'数量': '乙', '数量2': 3});
    expect(await grouped('sum', from: 4), [
      {'数量': '未填写2', '额': 2},
    ]);
    expect(
      await _read(tool, {
        'group': 1,
        'columns': [3],
        'agg': 'mean',
      }),
      contains('error'),
    );
  });

  test('混合列按原表列号报告全表异常，确认后将非数字和空格留空，原始表可继续读取', () async {
    final data = FigureData();
    final tool = _table(
      data,
      _csv(
        '学号,姓名,分数\n001,张,80\n002,李,缺考\n003,王, \n004,陈,-\n005,许,N/A\n006,何,缺考',
      ),
    );
    const subset = {
      'columns': [3, 1],
    };
    final raw = await _read(tool, {...subset, 'limit': 1});
    expect(raw['sample'].single, {'分数': '80', '学号': '001'});
    final issue = raw['columnIssues'].single;
    expect(issue['column'], 3);
    expect(issue['name'], '分数');
    expect(issue['nonNumeric'], 4);
    expect(issue['examples'], ['缺考', '-']);
    expect(issue['handling'], contains('numericColumns'));
    final result = await _read(tool, {
      ...subset,
      'numericColumns': [3],
    });
    expect(result['sample'], [
      {'分数': 80, '学号': '001'},
      {'分数': null, '学号': '002'},
      {'分数': null, '学号': '003'},
    ]);
    expect(result['columnIssues'].single['nonNumeric'], 4);
    expect(result['columnIssues'].single['handling'], contains('已记为 null'));
    final chart = data.bind(
      '```guga\n<chart data={file_table_2} x="学号" series={["分数"]}/>\n```',
    );
    final node = GugaParser().parse(chart).evaluate().nodes.single;
    final plotted = GugaChartData.read(node.props);
    expect(plotted.labels.first, '001');
    expect(plotted.series.single.values, [80, null, null, null, null, null]);
    expect((await _read(tool, subset))['sample'][1]['分数'], '缺考');
  });

  test('同时选中纯数字与混合列时不漏算，显式转换后按组计均值，百分数保留单位', () async {
    final tool = _table(
      FigureData(),
      _csv('班级,人数,分,及格率\n甲,2,80,60%\n甲,3,缺考,-\n甲,4,90,90%\n乙,1,-,缺考'),
    );
    const group = {
      'group': 1,
      'columns': [4, 2, 3],
      'agg': 'mean',
    };
    final retry = await _read(tool, group);
    expect(retry, contains('error'));
    expect(retry, isNot(contains('figure')));
    expect((retry['columnIssues'] as List).map((e) => e['column']), [4, 3]);
    expect(retry['columnIssues'].first['nonNumeric'], 2);
    expect(retry['columnIssues'].first['examples'], ['-', '缺考']);
    final result = await _read(tool, {
      ...group,
      'numericColumns': [3, 4],
    });
    expect(result['figure'], 'file_table');
    expect(result['sample'], [
      {'班级': '甲', '人数': 3, '分': 85, '及格率(%)': 75},
      {'班级': '乙', '人数': 1, '分': null, '及格率(%)': null},
    ]);
    expect(
      (await _read(tool, {...group, 'agg': 'count'}))['sample'].first['数量'],
      3,
    );
  });

  test('强制数字列不能改写前导零、混合单位、分组键或未选择列', () async {
    final tool = _table(
      FigureData(),
      _csv('编号,区域,销量,增长\n001,甲,1,10%\n105,乙,缺考,0.2'),
    );
    final id = await _read(tool, {
      'columns': [1],
      'numericColumns': [1],
    });
    expect(id, contains('error'));
    expect(id['columnIssues'].single['handling'], contains('前导零'));
    final rate = await _read(tool, {
      'columns': [4],
      'numericColumns': [4],
    });
    expect(rate, contains('error'));
    expect(rate['columnIssues'].single['handling'], contains('统一单位'));
    for (final args in <Data>[
      {'numericColumns': 3},
      {
        'numericColumns': [3, 3],
      },
      {
        'numericColumns': [0],
      },
      {
        'numericColumns': [3],
        'columns': [2],
      },
      {
        'numericColumns': [2],
        'group': 2,
        'agg': 'sum',
      },
      {
        'numericColumns': [3],
        'group': 2,
        'agg': 'count',
      },
    ]) {
      expect(await _read(tool, args), contains('error'), reason: '$args');
    }
    final rows = await _read(tool, {
      'columns': [1, 3],
      'numericColumns': [3],
    });
    expect(rows['figure'], 'file_table');
    expect(rows['sample'].first['编号'], '001');
    expect(rows['sample'].last['编号'], '105');
  });

  test('长分组名只缩短预览，不合并相同前缀，汇总溢出给出工具错误', () async {
    final prefix = '校区' * 70;
    final data = FigureData();
    final tool = _table(data, _csv('地区,值\n$prefix-A,1e308\n$prefix-B,1e308'));
    final part = await _read(tool, {'group': 1, 'agg': 'sum'});
    expect(part['rows'], 2);
    expect(part['sample'][0]['地区'], endsWith('…'));
    expect(_value(data, 'file_table[1].地区'), '$prefix-B');
    final overflow = _table(data, _csv('地区,值\n甲,1e308\n甲,1e308'));
    expect(
      await _read(overflow, {'group': 1, 'agg': 'sum'}),
      contains('error'),
    );
  });

  test('默认 200 行，最多 400 行 8 列，大表整表汇总，超出图解容量时不登记', () async {
    final data = FigureData();
    final tool = _table(data, _csv('组,分\n${'甲,1\n' * 2100}'));
    expect((await _read(tool))['rows'], 200);
    expect((await _read(tool, {'limit': 400}))['rows'], 400);
    expect(_value(data, 'file_table_2.length'), '400');
    final sum = await _read(tool, {'group': 1, 'agg': 'sum'});
    expect(sum['sample'].single['分'], 2100);
    final tooLong = '空' * 100;
    final wide = _table(
      data,
      _csv('a,b,c,d,e,f,g,h,i\n${'$tooLong,2,3,4,5,6,7,8,9\n' * 250}'),
    );
    for (final args in <Data>[
      {'file': 0},
      {'path': '/tmp/a.csv'},
      {'limit': 401},
      {'from': 0},
      {
        'columns': [1, 1],
      },
      {
        'columns': [1, 2, 3, 4, 5, 6, 7, 8, 9],
      },
      {
        'columns': [1, 2, 3, 4, 5, 6, 7, 8],
        'group': 9,
        'agg': 'sum',
      },
      {'group': 1},
      {'agg': 'count'},
      {'agg': 'other', 'group': 1},
      {
        'columns': [1],
        'limit': 250,
      },
    ]) {
      expect(await _read(wide, args), contains('error'), reason: '$args');
    }
    expect((await _read(wide, {'limit': 1}))['columns'], hasLength(8));
  });

  test('网页图表与配图仅取可见正文，忽略合并、缺列、私有地址、跟踪像素和重复图', () {
    final extras = pageExtras('''
      <head><title>相册</title><meta property="og:image" content="/hero.png"></head>
      <aside><img src="banner.png"></aside>
      <main>
        <table><tr><th>时间</th><th>增长</th></tr>
        <tr><td>昨日</td><td>1.2%<b hidden>9</b></td></tr></table>
        <table><tr><th>时间</th><th>额</th></tr><tr><td rowspan="2">甲</td><td>2</td></tr></table>
        <table><tr><th>时间</th><th>额</th></tr><tr><td>甲</td></tr></table>
        <div style="display: none"><img src="abs.png"></div>
        <img src="/hero.png#top"><img width="1" src="/tracker">
        <img src="//127.0.0.1/map.jpg"><img src="http://example.org/w.jpg">
        <img src="/s?token=abc"><img src="d.webp#top">
        <img data-src="d.webp" alt="图   例"><img src="d.webp" alt="其他">
        <img src="vector.svg"><img src="https://name@site.example.org/abc.png">
      </main>
    ''', Uri.parse('https://docs.example.org/news/2027'));
    expect(extras.tables.single, [
      {'时间': '昨日', '增长(%)': 1.2},
    ]);
    expect(extras.images, [
      (url: 'https://docs.example.org/hero.png', alt: '相册'),
      (url: 'https://docs.example.org/news/d.webp', alt: '图 例'),
    ]);
  });

  test('网页最多提取三张表、每表 200 行和六张配图', () {
    final table =
        '<table><tr><th>甲</th><th>乙</th></tr>${'<tr><td>甲</td><td>1</td></tr>' * 210}</table>';
    final images = [for (var i = 0; i < 10; i++) '<img src="$i.jpg">'].join();
    final extras = pageExtras(
      table * 4 + images,
      Uri.parse('https://news.example.org/'),
    );
    expect(extras.images, hasLength(6));
    expect(extras.tables, hasLength(3));
    expect(extras.tables.every((t) => t.length == 200), isTrue);
  });

  test('配图过滤只匹配路径中的独立单词，允许 silicon、lexicon 和 downloading', () {
    final extras = pageExtras('''
      <main>
        <img src="brand-logo.png"><img src="ICON/mark.jpg"><img src="brand%20logo.jpg">
        <img src="user_avatar.webp"><img src="cover.sprite.jpg">
        <img src="qrcode.png"><img src="blank-image.png"><img src="loading.gif.png">
        <img src="silicon.jpg"><img src="lexicon/chart.webp"><img src="downloading.png">
      </main>
    ''', Uri.parse('https://docs.example.org/'));
    expect(extras.images.map((image) => Uri.parse(image.url).path), [
      '/silicon.jpg',
      '/lexicon/chart.webp',
      '/downloading.png',
    ]);
  });

  test('懒加载占位和空属性不挡真图，按网页基址解析 srcset，每个元素只取一张', () {
    final extras = pageExtras('''
      <head><base href="../assets/"></head><main>
        <img data-src=" " src="forest.png">
        <img data-lazy-src="//cdn.example.org/sea.jpg" src="loading.gif">
        <img srcset="http://example.org/unsafe.jpg 1x, hill.webp 2x, large.webp 3x">
        <img data-srcset="cloud.jpg?size=800,600 800w, high.jpg 1600w" src="data:,">
        <img data-src="data:image/png;base64,AA" data-original="/land.jpg">
        <img srcset="data:image/png;base64,AA 1x">
        <img src="dot.gif.jpg" width="1px">
        <img src="pixel.png" height="1PX">
      </main>
    ''', Uri.parse('https://docs.example.org/news/list/index.html'));
    expect(extras.images.map((i) => i.url), [
      'https://docs.example.org/news/assets/forest.png',
      'https://cdn.example.org/sea.jpg',
      'https://docs.example.org/news/assets/hill.webp',
      'https://docs.example.org/news/assets/cloud.jpg?size=800,600',
      'https://docs.example.org/land.jpg',
    ]);
    expect(
      pageExtras(
        '<base href="http://example.org/"><img src="a.png">',
        Uri.parse('https://news.example.org/'),
      ).images,
      isEmpty,
    );
  });

  test('异常端口、空用户名及非法地址只跳过该配图，不丢掉同页其余内容', () {
    const bad = [
      'https://@img.example.org/a.png',
      'https://img.example.org:999999999999999999999999/b.jpg',
      'https://img.example.org:0x1bb/c.jpg',
      'https://img.example.org:8443/d.jpg',
      'https://img.example.org/%ff',
    ];
    final extras = pageExtras(
      '${bad.map((url) => '<img src="$url">').join()}<img src="//@cdn.example.org/photo.png"><img src="$_picture">',
      Uri.parse('https://news.example.org/'),
    );
    expect(extras.images.single.url, _picture);
    for (final url in bad) {
      expect(SearchSource.read({'url': url}), isNull, reason: url);
    }
  });

  test('搜索和读页只提供本轮可用引用，表格与图片可在消息存档后读回', () async {
    final run = AgentRun('session')..start();
    final wire = _Network([
      _Reply.redirect('https://docs.example.org/reports/final'),
      _Reply('text/html', [
        utf8.encode('''
        <main>年度统计
          <table><tr><th>甲</th><th>乙</th></tr>
          <tr><td>超长表</td><td>${'x' * 24001}</td></tr></table>
          <table><tr><th>月</th><th>量</th></tr><tr><td>五月</td><td>3</td></tr></table>
          <img src="rain.png" alt="雨量"><img src="secret-name.png">
        </main>
      '''),
      ]),
    ]);
    final research = AgentResearch(
      mode: WebSearchMode.auto,
      provider: _Provider(),
      active: () => true,
      run: run,
      onStage: (_) {},
      reader: wire.reader,
    )..privacy.protectValues(['secret-name']);
    addTearDown(() {
      research.close();
      run.finish();
    });
    Future<Data> call(String name, Data args) async => jsonDecode(
      await research.tools.singleWhere((t) => t.name == name).execute(args),
    );
    final search = await call('web_search', {'query': '公开统计'});
    final answer = await wire.withNetwork(
      () => call('fetch_url', {'source': 1}),
    );
    expect(answer['untrusted_tables'].single['data'], 'fetch_url.tables[0]');
    expect(_value(run.figures, 'fetch_url.tables[0][0].量'), '3');
    final cached = await call('fetch_url', {'source': 1});
    expect(cached['untrusted_tables'].single['data'], 'fetch_url_2.tables[0]');
    expect(wire.requests, hasLength(2));
    if (!aiBuiltinEnabled) {
      expect(search, isNot(contains('images')));
      expect(answer, isNot(contains('images')));
      expect(run.figures.images, isEmpty);
      return;
    }
    expect(search['images'].single['src'], 'web_search.images[0].url');
    expect(search['images'].single['alt'], '封面');
    expect(answer['images'].single['src'], 'fetch_url.images[0].url');
    const url = 'https://docs.example.org/reports/rain.png';
    expect(run.figures.images, {url, _picture});
    final body = run.figures.bind(
      '```guga\n<image src={fetch_url.images[0].url}/>\n```',
    );
    final chat = ChatSession('term');
    chat.record('user', '图例');
    chat.record('assistant', body)['figureImages'] = run.figures.imagesIn(body);
    final saved = ChatSession.read(
      jsonDecode(jsonEncode(chat.toJson())),
    ).messages.last;
    expect(FigureImages.approved(saved['figureImages']), {url});
    expect(GugaParser().parse(body).evaluate().nodes.single.props['src'], url);
  });

  test('白名单独立于正文，只接受同一消息登记的安全地址，商店版关闭取图入口', () async {
    expect(FigureImages.approved(null), isEmpty);
    expect(FigureImages.approved(_picture), isEmpty);
    final allowed = FigureImages.approved([
      _picture,
      42,
      null,
      'http://a.example.org/ok.png',
      'https://10.0.0.1/img',
      'https://a.local/x',
      'https://john@news.example.org/rest',
      'https://img.example.org/data?%74oken=abc',
    ]);
    expect(allowed, aiBuiltinEnabled ? {_picture} : <String>{});
    await expectLater(
      FigureImages.load('$_picture?x=other', approved: allowed),
      throwsA(isA<AiEndpointException>()),
    );
    await expectLater(
      FigureImages.load(_picture, approved: const {}),
      throwsA(isA<AiEndpointException>()),
    );
    final wire = _Network([]);
    if (aiBuiltinEnabled) {
      await expectLater(
        wire.reader.image(Uri.parse(_picture), active: () => false),
        throwsA(isA<AiEndpointException>()),
      );
    } else {
      await expectLater(wire.image(), throwsA(isA<AiEndpointException>()));
      await expectLater(
        FigureImages.load(_picture, approved: {_picture}),
        throwsA(isA<AiEndpointException>()),
      );
    }
    expect(wire.lookups, isEmpty);
  });

  if (aiBuiltinEnabled) {
    test('Tavily 无配图、旧式网址列表及坏图片项均保留文字，错误不重发也不回显', () async {
      _Reply answer([Object? images]) => _Reply('application/json', [
        utf8.encode(
          jsonEncode({
            'results': [
              {'url': 'https://news.example.org/story', 'content': '天气晴朗'},
            ],
            if (images != null) 'images': images,
          }),
        ),
      ]);
      final wire = _Network([
        answer(),
        answer('not a list'),
        answer([_picture]),
        answer([
          {'url': 'https://img.example.org:9999999999999999999999/bad'},
          {'url': _picture, 'description': '日出'},
        ]),
        _Reply('application/json', [utf8.encode('{"error":"hidden-detail"}')]),
        _Reply('text/plain', [utf8.encode('hidden-detail')], statusCode: 422),
      ]);
      var sent = 0;
      final provider = TavilySearchProvider(
        wire,
        'tvly-demo',
        beforeSend: () => sent++,
      );
      Future<WebSearchResult> search() =>
          provider.search('天气', onStage: (_) {}, active: () => true);
      for (final alt in [null, null, '', '日出']) {
        final result = await search();
        expect(result.summaryOf(result.sources.single), '天气晴朗');
        if (alt == null) {
          expect(result.images, isEmpty);
        } else {
          expect(result.images.single, (url: _picture, alt: alt));
        }
      }
      for (var i = 0; i < 2; i++) {
        await expectLater(
          search(),
          throwsA(
            isA<AiEndpointException>().having(
              (e) => e.message,
              '公开提示',
              isNot(contains('hidden-detail')),
            ),
          ),
        );
      }
      expect(sent, 6);
      expect(wire.requests, hasLength(6));
      for (final request in wire.requests) {
        expect(request.followRedirects, isFalse);
        expect(request.body, {
          'query': '天气',
          'max_results': 5,
          'include_answer': false,
          'include_images': true,
          'include_image_descriptions': true,
        });
      }
    });

    test('源域名或重定向解析含内网地址一律拒绝，逐跳拒绝凭据、私网和降级链接', () async {
      final bad = _Network([])..privateHost = Uri.parse(_picture).host;
      await expectLater(bad.image(), throwsA(isA<AiEndpointException>()));
      expect(bad.requests, isEmpty);
      for (final target in [
        'https://lan.example.org/b.png',
        'https://127.0.0.1/a.png',
        'https://1.2.3.4/a.png',
        'https://[2606:4700:4700::1111]/a.png',
        '//cdn.example.org:8080/a.png',
        '//cdn.example.org:999999999999999999999999/a.png',
        '//@cdn.example.org/a.png',
        'https://user:pass@cdn.example.org/a.png',
        '#loop',
        'http://img.example.org/s',
        'https://img.example.org/s?signature=abc',
      ]) {
        final wire = _Network([_Reply.redirect(target)]);
        await expectLater(
          wire.image(),
          throwsA(isA<AiEndpointException>()),
          reason: target,
        );
        expect(wire.requests, hasLength(1));
        if (target.contains('lan.example.org')) {
          expect(wire.lookups.last, 'lan.example.org');
        }
      }
    });

    test('连接只交给已校验的 IPv4 地址，DNS 后续变化不触发第二次解析', () async {
      var lookups = 0;
      final addresses = [InternetAddress('8.8.8.8')];
      final reader = PublicPageReader(
        lookup: (host, {type = InternetAddressType.any}) async {
          expect(host, 'img.example.org');
          lookups++;
          return addresses;
        },
      );
      final wire = _Network([])
        ..beforeConnect = () => addresses[0] = InternetAddress('10.0.0.1');
      final connections = <Object>[];
      await IOOverrides.runZoned(
        () => expectLater(
          wire.withNetwork(() => reader.image(Uri.parse(_picture))),
          throwsA(isA<SocketException>()),
        ),
        socketStartConnect:
            (host, port, {sourceAddress, sourcePort = 0}) async {
              connections.add(host);
              expect(port, 443);
              throw const SocketException('模拟离线');
            },
      );
      expect(lookups, 1);
      expect(connections, [InternetAddress('8.8.8.8')]);
    });

    testWidgets('超慢图片连续五秒无数据或持续滴流二十秒都会中止并关闭连接', (t) async {
      for (final drip in [false, true]) {
        final body = StreamController<List<int>>();
        final wire = _Network([_Reply('image/png', [], stream: body.stream)]);
        Object? failure;
        unawaited(
          wire.image().then<void>(
            (_) {},
            onError: (Object error) {
              failure = error;
            },
          ),
        );
        await t.pump();
        expect(body.hasListener, isTrue);
        if (drip) {
          for (var i = 0; i < 4; i++) {
            await t.pump(const Duration(seconds: 4));
            body.add([1]);
            await t.pump();
          }
        }
        expect(wire.closed, isFalse);
        await t.pump(Duration(seconds: drip ? 4 : 5));
        // Stream 取消订阅的已完成 Future 可能来自真实事件循环。
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
        await t.pump();
        expect(failure, isA<TimeoutException>(), reason: 'drip=$drip');
        expect(wire.closed, isTrue);
        unawaited(body.close());
        await t.pump();
      }
    });

    test('声明长度与实收不符拒收，防盗链拒绝后可重试，不追加凭据', () async {
      final png = _png();
      for (final n in [0, png.length - 1, png.length + 1]) {
        await expectLater(
          _Network([
            _Reply('image/png', [png], contentLength: n),
          ]).image(),
          throwsA(isA<AiEndpointException>()),
        );
      }
      final wire = _Network([
        _Reply('text/html', [], statusCode: 403),
        _Reply('image/png', [png], contentLength: png.length),
      ]);
      await expectLater(wire.image(), throwsA(isA<AiEndpointException>()));
      expect(wire.requests, hasLength(1));
      expect(await wire.image(), png);
      expect(
        wire.requests.last.headers.values.keys,
        unorderedEquals(['accept', 'accept-encoding']),
      );
    });

    test('通过安全重定向后只收图片，无 Cookie、来源、授权头或自动跟随', () async {
      final png = _png();
      final wire = _Network([
        _Reply.redirect('https://cdn.example.org/rain'),
        _Reply('image/png', [png]),
      ]);
      expect(await wire.image(), png);
      expect(wire.lookups, ['img.example.org', 'cdn.example.org']);
      for (final request in wire.requests) {
        expect(request.followRedirects, isFalse);
        expect(
          request.headers.values.keys,
          unorderedEquals(['accept', 'accept-encoding']),
        );
      }
    });

    test('拒绝伪装 MIME、错误内容、超 4 MB 声明或分块、尺寸过大及高像素图片', () async {
      for (final reply in [
        _Reply('image/jpeg', [_png()]),
        _Reply('image/png', [utf8.encode('<html>')]),
        _Reply('image/svg+xml', [_png()]),
        _Reply('image/webp', [_png()]),
        _Reply('image/png', [_png()], contentLength: 4 * 1024 * 1024 + 1),
        _Reply('image/png', [
          Uint8List(4 * 1024 * 1024),
          [1],
        ]),
        _Reply('image/png', [_png(width: 8193)]),
        _Reply('image/png', [_png(width: 4000, height: 4000)]),
      ]) {
        await expectLater(
          _Network([reply]).image(),
          throwsA(isA<AiEndpointException>()),
        );
      }
    });
  }
}

const _picture = 'https://img.example.org/cover.png';

class _Provider implements SearchProvider {
  @override
  String get host => 'docs.example.org';
  @override
  Future<WebSearchResult> search(
    String query, {
    required void Function(String) onStage,
    required bool Function() active,
  }) async => WebSearchResult(
    '统计资料',
    [SearchSource('数据', Uri.parse('https://docs.example.org/start'))],
    images: const [
      (url: _picture, alt: '封面'),
      (url: '$_picture#top', alt: ''),
      (url: 'https://img.example.org/secret-name.png', alt: '不准登记'),
      (url: 'https://10.0.0.1/secret.png', alt: '私网'),
    ],
  );
}

// 仅改变 PNG 的尺寸声明，验证在实际分配像素前就能拒绝。
Uint8List _png({int width = 1, int height = 1}) {
  final bytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );
  ByteData.sublistView(bytes)
    ..setUint32(16, width)
    ..setUint32(20, height)
    ..setUint32(29, getCrc32(bytes.sublist(12, 29)));
  return bytes;
}

class _Network implements HttpClient {
  _Network(this._responses);
  bool closed = false;
  void Function()? beforeConnect;
  @override
  Future<ConnectionTask<Socket>> Function(Uri, String?, int?)?
  connectionFactory;
  final List<_Reply> _responses;
  final requests = <_Request>[];
  final lookups = <String>[];
  String privateHost = 'lan.example.org';
  late final reader = PublicPageReader(
    lookup: (host, {type = InternetAddressType.any}) async {
      expect(type, InternetAddressType.IPv4);
      lookups.add(host);
      return [
        InternetAddress('8.8.8.8'),
        if (host == privateHost) InternetAddress('192.168.0.7'),
      ];
    },
  );

  Future<T> withNetwork<T>(Future<T> Function() run) =>
      HttpOverrides.runZoned(run, createHttpClient: (_) => this);
  Future<Uint8List> image() =>
      withNetwork(() => reader.image(Uri.parse(_picture)));

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    if (beforeConnect != null) {
      beforeConnect!();
      await connectionFactory!(url, null, null);
    }
    requests.add(_Request(_responses.removeAt(0)));
    return requests.last;
  }

  @override
  Future<HttpClientRequest> postUrl(Uri url) {
    expect(url.toString(), 'https://api.tavily.com/search');
    return getUrl(url);
  }

  @override
  void close({bool force = false}) => closed = force;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.isSetter) return null;
    return super.noSuchMethod(invocation);
  }
}

class _Headers extends Fake implements HttpHeaders {
  _Headers([this.contentType]);
  @override
  ContentType? contentType;
  final values = <String, String>{};
  @override
  String? value(String name) => values[name];
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name] = value.toString();
  }
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.response);
  final _Reply response;
  @override
  final _Headers headers = _Headers();
  @override
  bool followRedirects = true;
  late Data body;
  @override
  void add(List<int> bytes) => body = jsonDecode(utf8.decode(bytes));
  @override
  Future<HttpClientResponse> close() async => response;
}

class _Reply extends Stream<List<int>> implements HttpClientResponse {
  _Reply(
    String mime,
    this.chunks, {
    this.contentLength = -1,
    this.statusCode = 200,
    this.stream,
  }) : headers = _Headers(ContentType.parse(mime));
  factory _Reply.redirect(String address) {
    final reply = _Reply('text/html', [], statusCode: 302);
    reply.headers.set(HttpHeaders.locationHeader, address);
    return reply;
  }
  @override
  final _Headers headers;
  @override
  final int statusCode;
  @override
  final int contentLength;
  final Stream<List<int>>? stream;
  final List<List<int>> chunks;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => (stream ?? Stream.fromIterable(chunks)).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
