import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/figure_data.dart';
import 'package:guga_schedule/features/ai/files/document.dart';
import 'package:guga_schedule/features/ai/files/file_tools.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/reply_blocks.dart';

import '../tool/lang_capture.dart' show loadFonts, previewTheme, savePreview;
import 'fixtures/visual_samples.dart';

// 显式指定导出目录才加载本机字体、生成样例截图。普通测试无需额外资源。
const _export = String.fromEnvironment('VISUAL_SAMPLE_DIR');
const _budget = '''
{@state cap=50}
{@const spent=[42,68,50,39,56,32,48]}
<card title="一周餐费结余">
<chart unit="元" labels={["一","二","三","四","五","六","日"]} series={[{label:"每日结余",values:spent.map(v=>cap-v)}]}/>
<stepper label="每日预算" min={30} max={80} step={5} bind:value={cap}/>
<text>本周结余 {cap*7-spent.reduce((a,b)=>a+b,0)} 元</text>
</card>''';
const _radar = '''
<card title="两次模考对比">
<chart type="radar" unit="分" y={[0,100]} labels={["阅读","听力","写作","翻译","词汇"]} series={[{label:"一模",values:[78,52,74,80,86]},{label:"二模",values:[85,76,81,76,90]}]}/>
<text>听力进步了 24 分，翻译下降了 4 分。</text>
</card>''';
const _club = '''
<card title="社团活动经费">
<chart type="donut" unit="元" data={{场地:430,器材:210,餐饮:135,交通:85,印刷:60,奖品:40,邮寄:25,文具:15}}/>
<text>共 1,000 元。奖品、邮寄和文具合计 80 元。</text>
</card>''';
const _studyPlan = '''
{@state course="高数",n=45}
<card title="考前专注计划">
<input label="科目" bind:value={course}/>
<input label="可用时间" type="number" unit="分钟" bind:value={n}/>
<text>可以完成 {Math.floor((n??0)/25)} 轮专注</text>
<timer minutes={25} label="专注一轮"/>
<button ask>帮我安排{n??0}分钟的{course}复习</button>
</card>''';
const _curve = '''
{@state h=1}
<card title="抛物线的水平平移">
<plot x={[-5,5]} y={[-1,10]} curves={[{fn:x=>x*x,dashed:true,label:"原曲线"},{fn:x=>(x-h)*(x-h),label:"平移后"}]} marks={[[h,0]]}/>
<stepper label="向右平移" min={0} max={3} bind:value={h}/>
<text>平移后顶点为 ({h}, 0)</text>
</card>''';

Future<String> _fromTable(
  String csv,
  String source,
  Map<String, dynamic> args,
) async {
  final data = FigureData();
  final tool = selectedFileTools(
    [SelectedDocument.parse('csv', utf8.encode(csv))],
    () => true,
    figures: data,
  ).singleWhere((entry) => entry.name == 'file_table');
  final result = jsonDecode(await tool.execute(args));
  expect(result['figure'], 'file_table');
  return replyBlocks(data.bind('```guga\n$source\n```')).single.source;
}

const _direct = {
  'budget': _budget,
  'radar': _radar,
  'club': _club,
  'focus': _studyPlan,
  'curve': _curve,
};

Future<String> _source(String id) async => switch (id) {
  'study' => _fromTable(studyCsv, studyFigure, {
    'file': 1,
    'columns': [1, 2, 3],
  }),
  'grade' => _fromTable(gradeCsv, gradeFigure, gradeArgs),
  _ => _direct[id]!,
};

void main() {
  if (_export.isNotEmpty) {
    setUpAll(() async {
      await loadFonts();
      final dir = Directory(_export)..createSync(recursive: true);
      for (final item in {'study': studyCsv, 'grade': gradeCsv}.entries) {
        File('${dir.path}/${item.key}.csv').writeAsStringSync(item.value);
      }
    });
  }
  for (final id in ['study', 'grade', ..._direct.keys]) {
    for (final narrow in [false, true]) {
      final mode = narrow ? 'dark' : 'light';
      testWidgets('校园样例 $id $mode', (t) async {
        final source = (await t.runAsync(() => _source(id)))!;
        final log = GugaLangDiagnostics();
        final key = GlobalKey();
        final sent = <String>[];
        final brightness = narrow ? Brightness.dark : Brightness.light;
        t.view
          ..physicalSize = Size(narrow ? 320 : 390, 1350)
          ..devicePixelRatio = 1;
        addTearDown(t.view.reset);
        await t.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: _export.isEmpty
                ? ThemeData(brightness: brightness)
                : previewTheme(brightness),
            home: Scaffold(
              body: MediaQuery(
                data: MediaQueryData(
                  textScaler: TextScaler.linear(narrow ? 1.4 : 1),
                ),
                child: SingleChildScrollView(
                  child: RepaintBoundary(
                    key: key,
                    child: Material(
                      color: narrow ? const Color(0xff181a1f) : Colors.white,
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: GugaLangView(
                          source,
                          tools: true,
                          diagnostics: log,
                          onDraftPrompt: (s) {
                            sent.add(s);
                            return true;
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        void check() {
          expect(t.takeException(), isNull);
          expect(log.renderErrors, isEmpty);
          expect(log.warnings, isEmpty);
          expect(find.text('图解暂时无法显示'), findsNothing);
        }

        Future<void> capture([String state = '']) async {
          await t.pumpAndSettle();
          check();
          if (_export.isNotEmpty) {
            await savePreview(t, key, File('$_export/$id-$mode$state.png'));
          }
        }

        Future<void> tap(String label) async {
          await t.tap(find.bySemanticsLabel(label));
          await t.pumpAndSettle();
        }

        await capture();
        switch (id) {
          case 'study':
            await tap('看表格');
            expect(find.text('—'), findsOneWidget);
            expect(find.text('0'), findsOneWidget);
            expect(find.text('90'), findsOneWidget);
            await capture('-table');
            await tap('看图表');
            expect(find.bySemanticsLabel(RegExp('柱状图')), findsOneWidget);
          case 'grade':
            await tap('看表格');
            for (final text in ['1.10', '1.1', '80', '50']) {
              expect(find.text(text), findsOneWidget);
            }
            await capture('-table');
          case 'budget':
            expect(find.text('本周结余 15 元'), findsOneWidget);
            await t.tap(find.byKey(const ValueKey('guga-step-next-cap')));
            await capture('-raised');
            expect(find.text('本周结余 50 元'), findsOneWidget);
            await tap('看表格');
            expect(find.text('-13'), findsOneWidget);
          case 'radar':
            await tap('看表格');
            for (final text in ['52', '76', '80', '90']) {
              expect(find.text(text), findsWidgets);
            }
            await capture('-table');
          case 'club':
            await tap('看表格');
            expect(find.text('其他 3 项'), findsOneWidget);
            expect(find.text('80'), findsOneWidget);
            await capture('-table');
          case 'focus':
            await t.enterText(find.byType(TextField).first, '线性代数');
            await t.pump();
            await t.enterText(find.byType(TextField).last, '80');
            await t.pump();
            expect(find.text('可以完成 3 轮专注'), findsOneWidget);
            expect(sent, isEmpty);
            await t.tap(find.bySemanticsLabel('开始计时'));
            await t.pump(const Duration(seconds: 3));
            await t.tap(find.bySemanticsLabel('暂停'));
            await t.pump(const Duration(seconds: 2));
            expect(find.text('24:57'), findsOneWidget);
            await capture('-paused');
            const follow = '帮我安排80分钟的线性代数复习';
            await t.tap(find.text(follow));
            await t.pumpAndSettle();
            expect(sent, [follow]);
          case 'curve':
            expect(find.text('平移后顶点为 (1, 0)'), findsOneWidget);
            await t.tap(find.byKey(const ValueKey('guga-step-next-h')));
            await capture('-shift');
            expect(find.text('平移后顶点为 (2, 0)'), findsOneWidget);
        }
        check();
      });
    }
  }
}
