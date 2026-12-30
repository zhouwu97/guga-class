import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart' show CupertinoDatePicker;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/chat_timeline.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/ai/generative_ui/state.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart'
    show UiLanguage;

Future<void> _show(WidgetTester t, Widget figure, {double scale = 1}) async {
  await t.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark(),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: SingleChildScrollView(
            child: SizedBox(width: 320, child: figure),
          ),
        ),
      ),
    ),
  );
  await t.pump();
  expect(t.takeException(), isNull);
}

void main() {
  for (final nested in [false, true]) {
    testWidgets('跨图追问 · 一条答复最多三个可选问题，不裁掉普通操作或改变图来源 $nested', (t) async {
      final sent = <(String, int)>[];
      const first = '<button ask>为何只看方向？</button>';
      const second = '''{@state n=2}
{#each [1,2,3,4] as i}<button ask>第{i}种情况？</button>{/each}
<button onClick={()=>n=n+1}>增加</button><text>现值{n}</text>''';
      final body = nested
          ? '${second.replaceFirst("{#each", "<column height={280}>{#each")}</column>'
          : second;
      await _show(
        t,
        Answer(
          '```guga\n$first\n```\n\n```guga\n$body\n```',
          uiLanguage: UiLanguage.v2,
          onDraftPrompt: (q, i, source) {
            sent.add((q, i));
            return true;
          },
        ),
      );
      expect(find.text('为何只看方向？'), findsOneWidget);
      expect(find.textContaining('种情况？'), findsNWidgets(2));
      await t.tap(find.text('增加'));
      await t.pumpAndSettle();
      expect(find.text('现值3'), findsOneWidget);
      expect(find.textContaining('种情况？'), findsNWidgets(2));
      expect(sent, isEmpty);
      await t.tap(find.text('第2种情况？'));
      await t.pumpAndSettle();
      expect(sent, [('第2种情况？', 1)]);
      await _show(t, const Answer('只有说明。', uiLanguage: UiLanguage.v2));
      expect(find.byType(TextButton), findsNothing);
    });
  }
  for (final (size, scale, keyboard, stacked) in [
    (const Size(386, 754), 1.0, 285.0, false),
    (const Size(320, 640), 1.6, 255.0, false),
    (const Size(386, 754), 1.0, 285.0, true),
  ]) {
    testWidgets('改数时保留键盘上方的联动读数 $size ×$scale ${stacked ? '双输入' : '单输入'}', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetViewInsets);
      final source =
          '''
{@state v=34,w=4}
<card title="测量">
<input type="number" label="边长" bind:value={v}/>
${stacked ? '<input type="number" label="数量" bind:value={w}/>' : ''}
<metric label="总长度" value={v*w} unit="cm"/>
</card>''';
      const viewport = ValueKey('reading');
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: Column(
              children: [
                const SizedBox(height: 80),
                Expanded(
                  child: SingleChildScrollView(
                    key: viewport,
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        const SizedBox(height: 238),
                        GugaLangView(source),
                        const SizedBox(height: 480),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 92),
              ],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final input = find.byType(TextField).first;
      await t.tap(input);
      await t.pumpAndSettle();
      t.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await t.pumpAndSettle();
      await t.enterText(input, '78');
      await t.pumpAndSettle();
      final clip = t.getRect(find.byKey(viewport));
      final value = find.textContaining('312', findRichText: true);
      expect(value, findsOneWidget);
      expect(t.getTopLeft(find.text('边长')).dy, greaterThanOrEqualTo(clip.top));
      expect(t.getTopLeft(input).dy, greaterThanOrEqualTo(clip.top));
      expect(t.getBottomLeft(input).dy, lessThanOrEqualTo(clip.bottom));
      expect(t.getBottomLeft(value).dy, lessThanOrEqualTo(clip.bottom));
      expect(
        t
            .widget<EditableText>(find.byType(EditableText).first)
            .focusNode
            .hasFocus,
        isTrue,
      );
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('首次点按预填数字可直接替换，之后能单独定位光标', (t) async {
    const source = '''
{@state a=137,b=8.25}
<input type="number" label="长度" bind:value={a}/>
<input type="number" label="宽度" bind:value={b}/>
<text>合计 {a+b}</text>
''';
    await _show(t, const GugaLangView(source));
    final inputs = find.byType(TextField);
    expect(inputs, findsNWidgets(2));
    Future<TextEditingController> focus(int i) async {
      await t.tap(inputs.at(i));
      await t.pumpAndSettle();
      return t.widget<TextField>(inputs.at(i)).controller!;
    }

    final a = await focus(0);
    expect(a.selection.textInside(a.text), '137');
    t.testTextInput.updateEditingValue(
      a.value
          .replaced(a.selection, '2')
          .copyWith(selection: const TextSelection.collapsed(offset: 1)),
    );
    await t.pump();
    expect(a.text, '2');
    expect(find.textContaining('合计 10.25', findRichText: true), findsOneWidget);
    final b = await focus(1);
    expect(b.selection.textInside(b.text), '8.25');
    await t.pump(const Duration(milliseconds: 600));
    await focus(1);
    expect(b.selection.isCollapsed, isTrue);
    await t.pump(const Duration(milliseconds: 650));
    await focus(0);
    await t.pump(const Duration(milliseconds: 650));
    final editable = t
        .state<EditableTextState>(find.byType(EditableText).last)
        .renderEditable;
    final second = editable
        .getLocalRectForCaret(const TextPosition(offset: 2))
        .center;
    await t.tapAt(editable.localToGlobal(second));
    await t.pumpAndSettle();
    expect(b.selection.isCollapsed, isTrue);
    expect(b.selection.extentOffset, 2);
    t.testTextInput.updateEditingValue(
      b.value
          .replaced(b.selection, '6')
          .copyWith(selection: const TextSelection.collapsed(offset: 3)),
    );
    await t.pump();
    expect(b.text, '8.625');
    expect(
      find.textContaining('合计 10.625', findRichText: true),
      findsOneWidget,
    );
    expect(a.text, '2');
    expect(t.takeException(), isNull);
  });

  testWidgets('数字输入 · 双参数计算器并排，连续改值、清空与负数可恢复', (t) async {
    const source = '''
{@state d=21000,f=6}
<card title="传播损耗">
<row><input label="距离（km）" type="number" bind:value={d}/>
<input label="频率（GHz）" type="number" bind:value={f}/></row>
{#if d>0 && f>0}
<metric label="损耗" value={92.44+20*Math.log10(d)+20*Math.log10(f)} digits={3} unit="dB"/>
{:else}<text>等待正数</text>{/if}
</card>''';
    await _show(t, const GugaLangView(source));
    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(2));
    expect(t.getTopLeft(fields.first).dy, t.getTopLeft(fields.last).dy);
    Future<void> check(String expected) async {
      await t.pumpAndSettle();
      expect(find.textContaining(expected, findRichText: true), findsOneWidget);
    }

    await check('194.447');
    await t.enterText(fields.first, '21000.5');
    await check('194.448');
    await t.enterText(fields.last, '6.25');
    await check('194.802');
    for (final value in ['', '-', '-1.5', '0']) {
      await t.enterText(fields.last, value);
      await check('等待正数');
      expect(t.widget<TextField>(fields.last).controller!.text, value);
    }
    await t.enterText(fields.last, '6.25');
    await check('194.802');
    expect(t.takeException(), isNull);
  });

  testWidgets('数字输入 · 高精度初值与计算使用相同数值', (t) async {
    const source = '''
{@state a=0.000000125,b=-12.34567891}
<input type="number" label="参考量" bind:value={a}/>
<input type="number" label="偏移量" bind:value={b}/>
<text>换算 {a*1000000000}</text>
''';
    await _show(t, const GugaLangView(source));
    final inputs = t.widgetList<TextField>(find.byType(TextField)).toList();
    expect(find.text('换算 125'), findsOneWidget);
    expect(num.tryParse(inputs.first.controller!.text), 0.000000125);
    expect(num.tryParse(inputs.last.controller!.text), -12.34567891);
  });

  testWidgets('数字输入 · 连续编辑负小数和空值，计算更新并保持焦点与光标', (t) async {
    const source = '''
{@state a=3,b=2}
<row><input type="number" label="位移" bind:value={a}/>
<input type="number" label="系数" bind:value={b}/></row>
<text>结果 {a==null||b==null?"待填写":a*b}</text>
''';
    await _show(t, const GugaLangView(source));
    final fields = find.byType(TextField);
    final first = t.widget<TextField>(fields.first);
    expect(
      first.keyboardType,
      const TextInputType.numberWithOptions(signed: true, decimal: true),
    );
    await t.showKeyboard(fields.first);
    Future<void> input(String raw, String output, {int? cursor}) async {
      final edit = TextEditingValue(
        text: raw,
        selection: TextSelection.collapsed(offset: cursor ?? raw.length),
      );
      t.testTextInput.updateEditingValue(edit);
      await t.pump();
      expect(t.widget<TextField>(fields.first).controller!.value, edit);
      expect(
        t
            .widget<EditableText>(find.byType(EditableText).first)
            .focusNode
            .hasFocus,
        isTrue,
      );
      expect(find.text('结果 $output'), findsOneWidget);
    }

    await input('', '待填写');
    await input('-', '待填写');
    await input('-2', '-4');
    await input('-2.', '-4');
    await input('-2.5', '-5');
    await input('-12.5', '-25', cursor: 2);
    await input('0', '0');
    await input('.75', '1.5');
    await t.enterText(fields.last, '-4');
    await t.pumpAndSettle();
    expect(find.text('结果 -3'), findsOneWidget);
    expect(t.widget<TextField>(fields.first).controller!.text, '.75');
    expect(t.takeException(), isNull);
  });

  for (final layout in ['row', 'grid']) {
    testWidgets('数字输入 · $layout 计算器窄屏大字断行保留输入区', (t) async {
      final source =
          '''
{@state a=21000,b=6}
<card><$layout>
<input label="测站之间的距离" type="number" unit="千米" bind:value={a}/>
<input label="信号频率" type="number" unit="吉赫兹" bind:value={b}/>
</$layout>
<text>读数 {a==null||b==null?"待填写":a*b}</text></card>
''';
      await _show(t, GugaLangView(source), scale: 1.8);
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(2));
      expect(
        t.getSize(find.byType(EditableText).first).width,
        greaterThan(100),
      );
      expect(
        t.getTopLeft(fields.last).dy,
        greaterThan(t.getBottomLeft(fields.first).dy),
      );
      await t.enterText(fields.first, '15.25');
      await t.pumpAndSettle();
      expect(find.text('读数 91.5'), findsOneWidget);
      // 正在录入小数时改变字号，单双列切换不应销毁编辑框。
      await t.enterText(fields.last, '15.');
      await _show(t, GugaLangView(source), scale: .9);
      expect(t.getTopLeft(fields.first).dy, t.getTopLeft(fields.last).dy);
      expect(t.widget<TextField>(fields.last).controller!.text, '15.');
      expect(
        t
            .widget<EditableText>(find.byType(EditableText).last)
            .focusNode
            .hasFocus,
        isTrue,
      );
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('流式中途补入第二个工具常量，原图和获准图片不卸载也不重复请求', (t) async {
    const url = 'https://example.com/photo.png';
    const first =
        '{@const fetch_url={"photo":"$url"}}\n'
        '{#if true}<image src={fetch_url.photo} alt="校园"/>{/if}'
        '<chart data={{甲:3,乙:2}}/>';
    const next =
        '{@const file_table=[{"月":"一月","值":4}]}\n$first'
        '<chart type="line" data={file_table}';
    final requests = <String>[];
    Future<void> draw(String source, {bool open = true}) async {
      await _show(
        t,
        GugaLangView(
          source,
          images: const {url},
          loadImage: (u) async {
            requests.add(u);
            throw const FormatException('占位');
          },
          incomplete: open,
          streaming: open,
        ),
      );
      await t.pumpAndSettle();
    }

    await draw(first);
    final chart = find.bySemanticsLabel(RegExp('柱状图'));
    final bounds = t.getRect(chart);
    await draw(next);
    expect(t.getRect(chart), bounds);
    expect(find.bySemanticsLabel(RegExp('折线图')), findsNothing);
    await draw('$next/>', open: false);
    expect(find.bySemanticsLabel(RegExp('折线图')), findsOneWidget);
    expect(requests, [url]);
  });

  test('Date.parse 只接受有效日期，跨闰日按 UTC 计算，不能访问本机时钟', () {
    final parser = GugaParser();
    final result = parser
        .parse(
          '{@state d="2028-03-01"}<metric label="还剩" value={(Date.parse(d)-Date.parse("2028-02-28"))/86400000}/>',
        )
        .evaluate();
    expect(result.nodes.single.props['value'], 2);
    for (final source in [
      '<text>{Date.now()}</text>',
      '<text>{Date.parse("2027-02-29")}</text>',
      '<text>{Date.parse("2027-13-01")}</text>',
      '<text>{Date.parse("2027-01-01T00:00:00Z")}</text>',
      '<date value="1999-01-01"/>',
      '<date min="2027-03-01" max="2027-01-01"/>',
      '<timer minutes={-1} seconds={120}/>',
      '<timer seconds={0}/>',
      '<timer minutes={1441}/>',
    ]) {
      expect(
        () => parser.parse(source).evaluate(),
        throwsA(isA<GugaLangException>()),
        reason: source,
      );
    }
  });

  testWidgets('输入联动正文，空数字为 null，只有点追问才带出明确文字，交互摘要不回传', (t) async {
    const source = '''
{@state q="",n=60}
<input label="科目" bind:value={q} placeholder="例如高数"/>
<input label="时长" type="number" unit="分" bind:value={n}/>
<text>时长{n??"-"}</text>
<button ask>复习{q}{n??"-"}分钟</button>
''';
    final registry = GugaUiStateRegistry();
    addTearDown(registry.disposeAll);
    final sent = <String>[];
    const key = 'w:w|s:session|m:m|c:guga/0';
    await _show(
      t,
      GugaLangView(
        source,
        onDraftPrompt: (value) {
          sent.add(value);
          return true;
        },
        onControlFrame: (frame) => registry.rememberFrame(key, source, frame),
      ),
    );
    await t.enterText(find.byType(TextField).first, '高数');
    await t.pump();
    await t.enterText(find.byType(TextField).last, '');
    await t.pump();
    expect(find.text('时长-'), findsOneWidget);
    expect(registry.controlState(key, source), {'q': '高数', 'n': null});
    await t.enterText(find.byType(TextField).last, '35.5');
    await t.pump();
    expect(find.text('时长35.5'), findsOneWidget);
    expect(registry.hasControlFrames, isFalse);
    expect(registry.controlFrame(key, source), isNull);
    expect(sent, isEmpty);
    await t.tap(find.text('复习高数35.5分钟'));
    await t.pump();
    expect(sent, ['复习高数35.5分钟']);
    registry.clearSession('session');
    expect(registry.controlState(key, source), isEmpty);
  });

  testWidgets('拼音组字不被表达式回写，选字和只清除组字区都能提交', (t) async {
    const source =
        '{@state q=""}<input value={q} onChange={v=>q=v.replace("z","Z")}/><text>内容{q}</text>';
    await _show(t, const GugaLangView(source));
    final field = find.byType(TextField);
    await t.showKeyboard(field);
    Future<void> type(String text, {bool composing = false}) async {
      final value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
        composing: composing
            ? TextRange(start: 0, end: text.length)
            : TextRange.empty,
      );
      t.testTextInput.updateEditingValue(value);
      await t.pump();
      if (composing) {
        expect(t.widget<TextField>(field).controller!.value, value);
      }
    }

    await type('zhong', composing: true);
    expect(find.text('内容'), findsOneWidget);
    await type('中');
    expect(find.text('内容中'), findsOneWidget);
    await type('zhong', composing: true);
    await type('zhong');
    expect(find.text('内容Zhong'), findsOneWidget);
  });

  testWidgets('无围栏输入后继续追加，流式结束按最终图源重建仍保留中文且只在本机', (t) async {
    final registry = GugaUiStateRegistry();
    addTearDown(registry.disposeAll);
    const scope = 'w:w|s:session|m:m|c:guga/0';
    const first = '{@state q=""}<input bind:value={q}/><text>科目{q}</text>';
    const next = '$first<text>尾注</text>';
    Future<void> draw(String source, {bool streaming = true}) async {
      await _show(
        t,
        GugaLangView(
          source,
          key: ValueKey(streaming),
          unfenced: true,
          tools: true,
          streaming: streaming,
          initialControls: registry.controlState(scope, source),
          onControlFrame: (frame) =>
              registry.rememberFrame(scope, source, frame),
        ),
      );
      await t.pumpAndSettle();
    }

    await draw(first);
    await t.enterText(find.byType(TextField), '数学');
    await t.pump();
    await draw(next);
    await draw(next, streaming: false);
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, '数学');
    expect(find.text('科目数学'), findsOneWidget);
    expect(registry.hasControlFrames, isFalse);
  });

  for (final failure in [false, true]) {
    testWidgets(
      failure
          ? '回答换成终态同帧的输入触发布局失败，可退回上次读数，不进入修图'
          : '回答换成终态同帧提交末字，重开仍保留且不会写入追问读数',
      (t) async {
        final registry = GugaUiStateRegistry();
        addTearDown(registry.disposeAll);
        const scope = 'w:w|s:session|m:m|c:guga';
        const source =
            '{@state q=""}<input bind:value={q}/><text>科目{q}</text>'
            '{#if q==="溢出"}<box height={2}><box height={40}/></box>{/if}\n';
        final repairs = <String>[];
        Future<void> draw({bool streaming = false}) => _show(
          t,
          Answer(
            '```guga\n$source```',
            uiLanguage: UiLanguage.v2,
            firstFigureKey: GlobalKey(),
            streaming: streaming,
            figureControls: (registry: registry, scope: scope),
            onRenderError: (_, message) => repairs.add(message),
          ),
        );
        final field = find.byType(TextField);
        await draw(streaming: true);
        await t.enterText(field, '语文');
        await t.pump();
        expect(find.text('科目语文'), findsOneWidget);
        final value = failure ? '溢出' : '语文课';
        t.testTextInput.updateEditingValue(
          TextEditingValue(
            text: value,
            selection: TextSelection.collapsed(offset: value.length),
          ),
        );
        // 不等下一次绘制，模拟同一帧内流式回答被已完成的消息替换。
        await draw();
        if (failure) {
          await t.tap(find.text('恢复上一步'));
          await t.pumpAndSettle();
        }
        final expected = failure ? '语文' : value;
        expect(find.text('科目$expected'), findsOneWidget);
        expect(registry.controlState('$scope/0', source), {'q': expected});
        expect(repairs, isEmpty);
        expect(registry.hasControlFrames, isFalse);
        await draw();
        expect(t.widget<TextField>(field).controller!.text, expected);
      },
    );
  }

  testWidgets('本帧待交接的输入不越过消息、图源或会话清理', (t) async {
    final registry = GugaUiStateRegistry();
    addTearDown(registry.disposeAll);
    const scope = 'w:w|s:session|m:m|c:guga';
    const source = '{@state q=""}<input bind:value={q}/><text>科目{q}</text>';
    Future<void> draw({
      bool streaming = false,
      String id = scope,
      String body = source,
    }) => _show(
      t,
      Answer(
        body,
        uiLanguage: UiLanguage.v2,
        firstFigureKey: GlobalKey(),
        streaming: streaming,
        figureControls: (registry: registry, scope: id),
      ),
    );
    final field = find.byType(TextField);
    Future<void> edit() async {
      await draw(streaming: true);
      await t.showKeyboard(field);
      t.testTextInput.updateEditingValue(const TextEditingValue(text: '仅本图可见'));
    }

    await edit();
    await draw(id: 'w:w|s:session|m:next|c:guga');
    expect(t.widget<TextField>(field).controller!.text, isEmpty);
    await edit();
    await draw(body: source.replaceFirst('科目', '课程'));
    expect(t.widget<TextField>(field).controller!.text, isEmpty);
    await edit();
    registry.clearSession('session');
    await draw();
    expect(t.widget<TextField>(field).controller!.text, isEmpty);
    expect(registry.hasControlFrames, isFalse);
  });

  testWidgets('日期点按打开滚轮，取消不改值，确认时按允许区间收束', (t) async {
    const source = '''
{@state d="2027-01-01"}
<date label="考试日期" min="2027-01-03" max="2027-01-12" bind:value={d}/>
<text>日期{d}</text>
''';
    await _show(t, const GugaLangView(source));
    await t.tap(find.text('考试日期'));
    await t.pumpAndSettle();
    expect(find.byType(CupertinoDatePicker), findsOneWidget);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(find.text('日期2027-01-01'), findsOneWidget);
    await t.tap(find.text('考试日期'));
    await t.pumpAndSettle();
    await t.tap(find.text('完成'));
    await t.pumpAndSettle();
    expect(find.text('日期2027-01-03'), findsOneWidget);
  });

  testWidgets('计时器重建不断计，暂停后保持，切换前后台可继续并归零；停止对话取消计时', (t) async {
    const source = '<timer seconds={4} label="专注"/>';
    await _show(t, const GugaLangView(source));
    await t.tap(find.bySemanticsLabel('开始计时'));
    await t.pump(const Duration(seconds: 1));
    await _show(t, const GugaLangView(source, tools: true));
    expect(find.text('00:03'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('暂停'));
    await t.pump(const Duration(seconds: 2));
    expect(find.text('00:03'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('开始计时'));
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump(const Duration(seconds: 4));
    expect(find.text('时间到'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('重新计时'));
    await t.pump();
    expect(find.text('00:04'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('开始计时'));
    await t.pump(const Duration(seconds: 1));
    await _show(t, const GugaLangView(source, stopped: true));
    await t.pump(const Duration(seconds: 5));
    expect(find.text('时间到'), findsNothing);
    expect(find.byIcon(Icons.pause_rounded), findsNothing);
    await _show(t, const SizedBox.shrink());
  });

  testWidgets('读屏能操作图标按钮、工具栏与计时器，暂停和屏外到点滚回后仍准确', (t) async {
    const source =
        '{@state x=1}<button label="重置" onClick={()=>x=0}><icon name="refresh"/></button><text>值{x}</text><timer seconds={4}/>';
    final c = ScrollController();
    addTearDown(c.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatTimeline(
            controller: c,
            padding: EdgeInsets.zero,
            count: 6,
            buildEntry: (_, i) => i == 0
                ? const GugaLangView(source, tools: true)
                : const SizedBox(height: 700),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    void accessible(String label, {bool tap = false}) {
      final node = t.getSemantics(find.bySemanticsLabel(label));
      expect(
        node.getSemanticsData().hasAction(ui.SemanticsAction.tap),
        isTrue,
        reason: label,
      );
      if (label != '重置') {
        expect(node.rect.shortestSide, greaterThanOrEqualTo(44));
      }
      if (tap) node.owner!.performAction(node.id, ui.SemanticsAction.tap);
    }

    accessible('保存或分享图解');
    accessible('全屏查看图解');
    accessible('重置', tap: true);
    await t.pumpAndSettle();
    expect(find.text('值0'), findsOneWidget);
    accessible('开始计时', tap: true);
    await t.pump(const Duration(seconds: 1));
    accessible('暂停', tap: true);
    await t.pump();
    Future<void> scrollAway() async {
      c.jumpTo(2200);
      await t.pump();
      await t.pump(const Duration(seconds: 5));
      await t.pump();
      c.jumpTo(0);
      await t.pumpAndSettle();
    }

    await scrollAway();
    expect(find.text('00:03'), findsOneWidget);
    accessible('开始计时', tap: true);
    await t.pump();
    await scrollAway();
    expect(find.text('时间到'), findsOneWidget);
    expect(
      t
          .getSemantics(find.text('时间到'))
          .getSemanticsData()
          .flagsCollection
          .isLiveRegion,
      isTrue,
    );
    accessible('重新计时', tap: true);
    await t.pump();
    expect(find.text('00:04'), findsOneWidget);
  });

  testWidgets('全屏沿用暂停和运行中的倒计时，横看后复位不影响原图', (t) async {
    await _show(
      t,
      const GugaLangView('<timer seconds={15} label="间歇"/>', tools: true),
    );
    Future<void> tap(Finder f) async {
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await t.tap(find.bySemanticsLabel('开始计时'));
    await t.pump(const Duration(seconds: 3));
    await tap(find.bySemanticsLabel('暂停'));
    await tap(find.bySemanticsLabel('全屏查看图解'));
    await tap(find.byTooltip('横着看'));
    expect(find.text('00:12'), findsOneWidget);
    await tap(find.bySemanticsLabel('重新计时'));
    expect(find.text('00:15'), findsOneWidget);
    await tap(find.byTooltip('关闭'));
    expect(find.text('00:12'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('开始计时'));
    await t.pump(const Duration(seconds: 3));
    await tap(find.bySemanticsLabel('全屏查看图解'));
    expect(find.bySemanticsLabel('暂停'), findsOneWidget);
    expect(find.text('00:09'), findsOneWidget);
    await t.pump(const Duration(seconds: 10));
    expect(find.text('时间到'), findsOneWidget);
    await tap(find.byTooltip('关闭'));
    expect(find.text('时间到'), findsOneWidget);
  });

  testWidgets('窄屏大字号下日期、长计时与表单可见，横滑能到最后一张', (t) async {
    const source = '''
{@state d="2027-12-31", q=""}
<card><date label="补考可选的最后一天" bind:value={d}/>
<input label="时间安排" unit="非常长的单位名称" bind:value={q}/>
<timer minutes={1440} label="距离截止时间还有"/></card>
<carousel itemWidth={230}><card title="第一张">早上</card><card title="第二张">中午</card><card title="第三张">晚上</card></carousel>
''';
    await _show(t, const GugaLangView(source), scale: 2);
    expect(find.text('24:00:00'), findsOneWidget);
    final ring = t.getRect(find.byType(CircularProgressIndicator));
    final clock = t.getRect(find.text('24:00:00'));
    final label = t.getRect(find.text('距离截止时间还有'));
    final reset = t.getRect(find.bySemanticsLabel('重新计时'));
    expect(clock.left - ring.right, inInclusiveRange(4, 18));
    expect(label.left, closeTo(clock.left, 1));
    expect(reset.left, closeTo(ring.left, 1));
    expect(reset.top, greaterThan(label.bottom));
    await t.ensureVisible(find.text('第一张'));
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.text('第三张')).dx, greaterThan(320));
    await t.drag(find.text('第一张'), const Offset(-500, 0));
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.text('第三张')).dx, lessThan(320));
    expect(t.takeException(), isNull);
  });

  testWidgets('轮播的短卡和图片说明底边对齐，默认图片更扁，指定比例可覆盖', (t) async {
    const source = '''
<carousel itemWidth={240}>
<card title="早上">背单词</card>
<image src="https://example.org/1.jpg" alt="没有获准的图片"/>
</carousel>''';
    for (final ratio in ['', 'ratio={1}']) {
      await _show(
        t,
        GugaLangView(source.replaceFirst('<image ', '<image $ratio ')),
      );
      final card = t.getRect(
        find
            .ancestor(of: find.text('早上'), matching: find.byType(DecoratedBox))
            .first,
      );
      final photo = t.getRect(
        find
            .ancestor(
              of: find.byIcon(Icons.image_not_supported_outlined),
              matching: find.byType(ClipRRect),
            )
            .first,
      );
      expect(card.bottom, closeTo(t.getBottomLeft(find.text('没有获准的图片')).dy, 1));
      expect(
        photo.width / photo.height,
        ratio.isEmpty ? greaterThan(2) : closeTo(1, .01),
      );
    }
  });

  testWidgets('图片按本轮地址加载，未授权、撤销与失败均保留同尺寸说明占位', (t) async {
    const url = 'https://example.com/photo.png';
    const source = '<image src="$url" alt="山景"/>';
    final allowed = <String>{};
    final requests = <String>[];
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
    );
    Future<void> draw({bool fail = false}) => _show(
      t,
      GugaLangView(
        source,
        images: allowed,
        loadImage: (u) async {
          requests.add(u);
          if (fail) throw const FormatException('图片已下线');
          return bytes;
        },
      ),
    );
    await draw();
    final size = t.getSize(find.byType(GugaLangView));
    expect(find.text('山景'), findsOneWidget);
    expect(requests, isEmpty);
    allowed.add(url);
    await draw();
    await t.pump();
    expect(requests, [url]);
    expect(find.byType(Image), findsOneWidget);
    expect(t.getSize(find.byType(GugaLangView)), size);
    allowed.clear();
    await draw();
    expect(find.byType(Image), findsNothing);
    expect(find.text('山景'), findsOneWidget);
    allowed.add(url);
    await draw(fail: true);
    await t.pump();
    expect(find.byIcon(Icons.image_not_supported_outlined), findsOneWidget);
    expect(t.getSize(find.byType(GugaLangView)), size);
  });

  testWidgets('全屏保留当前读数，可旋转、操作、返回，追问沿用原按钮发送权限', (t) async {
    const source = '''
{@state n=1}
<chart data={{甲:n,乙:3}}/>
<button onClick={()=>n=n+1}>加一</button>
<button ask>第{n}次</button>
''';
    final sent = <String>[];
    await _show(
      t,
      GugaLangView(
        source,
        tools: true,
        onDraftPrompt: (q) {
          sent.add(q);
          return true;
        },
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('加一'));
    await t.pumpAndSettle();
    await t.tap(find.bySemanticsLabel('全屏查看图解'));
    await t.pumpAndSettle();
    expect(find.text('第2次'), findsOneWidget);
    await t.tap(find.byTooltip('横着看'));
    await t.pumpAndSettle();
    expect(find.byTooltip('竖着看'), findsOneWidget);
    await t.tap(find.byTooltip('竖着看'));
    await t.pumpAndSettle();
    await t.tap(find.text('加一'));
    await t.pumpAndSettle();
    expect(find.text('第3次'), findsOneWidget);
    await t.tap(find.byTooltip('关闭'));
    await t.pumpAndSettle();
    expect(find.text('第2次'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('全屏查看图解'));
    await t.pumpAndSettle();
    await t.tap(find.text('第2次'));
    await t.pumpAndSettle();
    expect(sent, ['第2次']);
    expect(find.byTooltip('关闭'), findsNothing);
  });

  testWidgets('深色长图等获准图片加载后再分享，连点只导出一份限尺寸的 PNG', (t) async {
    final messenger = t.binding.defaultBinaryMessenger;
    late final Completer<MethodCall> capture;
    var calls = 0;
    const share = MethodChannel('dev.fluttercommunity.plus/share');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final temp = (Directory(
      'build/par-a',
    )..createSync(recursive: true)).createTempSync('chart-share-');
    addTearDown(() {
      messenger.setMockMethodCallHandler(share, null);
      messenger.setMockMethodCallHandler(paths, null);
      temp.deleteSync(recursive: true);
    });
    messenger.setMockMethodCallHandler(
      paths,
      (call) async => temp.absolute.path,
    );
    messenger.setMockMethodCallHandler(share, (call) async {
      calls++;
      if (!capture.isCompleted) capture.complete(call);
      return '';
    });
    const url = 'https://example.org/photo.png';
    final pending = Completer<Uint8List>();
    await _show(
      t,
      GugaLangView(
        '<image src="$url" alt="试样"/><chart data={{甲:3,乙:5}}/>${'<text>图解正文</text>' * 140}',
        tools: true,
        images: const {url},
        loadImage: (_) => pending.future,
      ),
    );
    final button = find.bySemanticsLabel('保存或分享图解');
    await t.ensureVisible(button);
    await t.pump();
    await t.tap(button);
    await t.pump();
    expect(find.text('图片正在加载，请稍后再分享'), findsOneWidget);
    expect(calls, 0);
    // 用纯红图片检查导出的是已解码内容，而不是空白占位。
    final photo = await t.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(const Color(0xffff0000), BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(4, 4);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      picture.dispose();
      return bytes!.buffer.asUint8List();
    });
    pending.complete(photo!);
    await t.pump();
    await t.pump();
    for (
      var i = 0;
      i < 50 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty;
      i++
    ) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await t.pump();
    }
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await t.pumpAndSettle();
    await t.runAsync(() async {
      capture = Completer<MethodCall>();
      await t.tap(button);
      await t.tap(button);
      final call = await capture.future.timeout(const Duration(seconds: 5));
      expect(call.method, 'shareFiles');
      final args = call.arguments as Map;
      expect(args['mimeTypes'], ['image/png']);
      expect(args.containsKey('text'), isFalse);
      final bytes = File(
        (args['paths'] as List).single as String,
      ).readAsBytesSync();
      expect(bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
      final codec = await ui.instantiateImageCodec(bytes);
      final image = (await codec.getNextFrame()).image;
      expect(image.width, greaterThan(320));
      expect(image.height, inInclusiveRange(8000, 8192));
      expect(image.height * image.width, lessThanOrEqualTo(8000000));
      final pixels = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      expect(pixels.getUint8(0), lessThan(100));
      expect(pixels.getUint8(3), 255);
      expect(
        pixels.getUint32((image.width * 100 + image.width ~/ 2) * 4),
        0xff0000ff,
      );
      image.dispose();
      codec.dispose();
      expect(calls, 1);
    });
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
}
