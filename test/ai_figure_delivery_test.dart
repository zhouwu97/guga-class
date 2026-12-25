import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart' show AiEndpointException;
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_reply.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/generative_ui/figure_context.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/replay_decoder.dart';
import 'package:guga_schedule/features/ai/generative_ui/replay_validation.dart';
import 'package:guga_schedule/features/ai/reply_protocol.dart';
import 'package:guga_schedule/features/ai/generative_ui/svg_diagram.dart';

String diagram(String label) =>
    '<svg viewBox="0 0 360 120"><text x="13" y="41">$label</text></svg>';

Future<({String text})> replay(String question, String response) async => (
  text: ReplayDecoder(question: question).present(response, streaming: false),
);

void main() {
  test('SVG 诊断能区分不支持、危险内容和残缺语法，任何失败均保留正文', () async {
    for (final (body, status) in [
      for (final d in [
        'M 14',
        'M 0 0 L 20',
        'M 2 3 L 2 T',
        'M 0 0 Z 1',
        'M 1e500 8',
      ])
        ('<svg viewBox="0 0 240 140"><path d="$d"/></svg>', SvgIssue.syntax),
      (
        '<svg viewBox="0 0 360 200"><rect width="120" height="66"/><mask id="a"/></svg>',
        SvgIssue.unsupported,
      ),
      ('<svg viewBox="0 0 200 100"><script/></svg>', SvgIssue.forbidden),
      (diagram('本机&#24050;核算'), SvgIssue.claim),
      (diagram('本机<tspan>已计算</tspan>'), SvgIssue.claim),
      ('<svg bad="', SvgIssue.syntax),
    ]) {
      final inspected = inspectSvg(body);
      expect(inspected.issue, status, reason: body);
      expect(inspected.document, isNull);
      final text = ReplyProtocol(
        '说明工作原理',
      ).present('前文。\n\n```svg\n$body\n```\n\n后文。', streaming: false);
      expect(text, isNot(contains('<svg')));
      expect(text, startsWith('前文。'));
      expect(text, endsWith('后文。'));
    }
  });

  test('紧凑读数的单位与精度独立校验，公式仍走严格白名单和初值检查', () async {
    const expr = {
      'op': 'mul',
      'args': [
        {
          'op': 'pow',
          'args': [
            {'ref': 'r'},
            2,
          ],
        },
        3,
      ],
    };
    Future<String> show(Object definition) async {
      final doc = jsonEncode({
        'kind': 'compose',
        'sliders': {
          'r': {
            'label': '长度',
            'min': 0,
            'max': 8,
            'initial': 2,
            'step': 0.5,
            'unit': 'm',
          },
        },
        'metrics': {'面积': definition},
      });
      return (await replay(
        '解释面积随长度的变化',
        '先确定尺寸。\n\n```guga-ui\n$doc\n```\n\n面积的量纲是长度的平方。',
      )).text;
    }

    for (final def in [
      {...expr, 'unit': 'm²', 'digits': 2},
      {'expr': expr, 'unit': 'm²', 'digits': 2},
      {'value': expr, 'unit': 'm²', 'digits': 2},
    ]) {
      final text = await show(def);
      expect(text, contains('"unit":"m²"'));
      expect(text, contains('"digits":2'));
      final context = figureContext(text, current: (_) => {'r': 3.5});
      expect(context, contains('"读数 面积":36.75'));
      expect(context, contains('m²'));
    }
    for (final def in [
      {...expr, 'unit': 'm²', 'action': 'save'},
      {'expr': expr, 'value': 0, 'unit': 'm²'},
      {...expr, 'digits': 9},
      {'expr': expr, 'unit': false},
      {
        'value': {'op': 'eval', 'args': []},
      },
      {
        'expr': {'ref': 'missing'},
      },
      {'expr': expr, 'unit': 'm²', 'format': 'script'},
      {'expr': expr, 'ref': 'r'},
    ]) {
      expect(uiBody(await show(def)), isNull);
    }
  });

  test('仅在完整的有效数值快照上标注提问时刻，默认状态和无关控件不得冒充实测', () async {
    const panel =
        '```guga-ui\n{"kind":"compose","sliders":{"a":{"label":"温度","initial":10,"min":0,"max":60,"step":1}},"metrics":{"变化量":{"op":"sub","args":[{"ref":"a"},10]}}}\n```';
    final text = (await replay('说明温度变化', '先看初温。\n\n$panel\n\n变化量取决于初温。')).text;
    expect(figureContext(text), contains('初始'));
    final readings = <String>[];
    for (final record in [
      <String, num>{},
      {'stale': 20},
      {'a': 100},
    ]) {
      expect(
        figureContext(text, current: (_) => record),
        isNot(contains('提问时的图解状态')),
      );
      expect(
        figureContext(text, current: (_) => record, onReading: readings.add),
        figureContext(text, current: (_) => record),
      );
    }
    expect(readings, isEmpty);
    final live = figureContext(text, current: (_) => {'a': 31});
    expect(live, contains('提问时的图解状态'));
    expect(live, contains('"读数 变化量":21'));
    expect(live, isNot(contains('仅作参考')));
    final stable = figureContext(
      text,
      current: (_) => {'a': 31},
      onReading: readings.add,
    );
    expect(stable.replaceFirst('〔图解〕', readings.single), live);
    expect(readings.single, contains('"读数 变化量":21'));
    expect(
      figureContext(
        text,
        current: (_) => {'a': 31},
        permits: (_) => false,
        onReading: readings.add,
      ),
      stable,
    );
    expect(readings, hasLength(1));
  });

  test('只分离授权的实时帧，原件与仿读数的正文保持原样', () {
    const source = '''{@state A=1}
<card title="幅度"><slider label="幅度" min={1} max={4} bind:value={A}/></card>''';
    const prose = '正文举例：〔提问时的图解状态，仅供参考〕';
    const text = '$prose\n```guga\n$source\n```';
    final figures = HistoryFigure.inMessage({
      'role': 'assistant',
      'content': text,
      'uiLanguage': 'v2',
    });
    final figure = figures.single;
    final frame = GugaFigureSummary.from(
      GugaParser().parse(source).evaluate({'A': 3}),
    );
    final state = figure.describe(frame);
    expect(state, contains('"A":3'));
    for (final original in [null, figure]) {
      final readings = <String>[];
      String project({
        bool moved = true,
        bool denied = false,
        bool split = true,
      }) => figureContext(
        text,
        figures: figures,
        source: original,
        live: moved ? (figure: figure, frame: frame) : null,
        permits: (value) => !denied || value != state,
        onReading: split ? readings.add : null,
      );
      final stable = original == null ? '$prose\n〔图解〕' : text;
      expect(project(moved: false), project(moved: false, split: false));
      expect(project(denied: true), stable);
      expect(readings, isEmpty);
      expect(
        project(split: false),
        original == null ? '$prose\n$state' : '$text\n$state',
      );
      expect(project(), stable);
      expect(readings, [state]);
    }
  });

  test('流式伪工具协议不展示、不执行、不计正常回答，代码中的协议示例保留', () async {
    for (final body in [
      '<｜｜DSML｜｜ calls><｜｜DSML｜｜ invoke name="a">secret</｜｜DSML｜｜ invoke>',
      '<|DSML|function_calls>private',
      '<tool_call>{"name":"a","arguments":{}}</tool_call>',
      '<function_calls>\n<invoke name="b">',
    ]) {
      final run = AgentRun('transport');
      final reply = AgentReply(run: run, active: () => true, publish: (_) {})
        ..start()
        ..configure(question: '解释过程');
      addTearDown(reply.close);
      final frames = [
        for (final char in body.split(''))
          'data: ${jsonEncode({
            'choices': [
              {
                'delta': {'content': char},
              },
            ],
          })}\n',
        'data: [DONE]\n',
      ];
      final shown = <String>[];
      await expectLater(
        readCompletion(Stream.fromIterable(frames.map(utf8.encode)), (c) {
          reply.update(c);
          shown.add(reply.visible);
        }),
        throwsA(isA<AiEndpointException>()),
      );
      expect(shown.every((s) => s.isEmpty), isTrue);
      expect(run.state.toolNames, isEmpty);
      expect(publicProgress('可见摘要\n$body'), '可见摘要');
      final sample = '协议示例\n```xml\n$body\n```\n普通比较 a < b。';
      final json = jsonEncode({
        'choices': [
          {
            'message': {'content': sample},
          },
        ],
      });
      expect(
        (await readCompletion(Stream.value(utf8.encode(json)), (_) {})).text,
        sample,
      );
    }
  });

  test('可调读数使用同一套表达式，复核奇偶样本、排序变化、边界与跨领域公式', () async {
    const variable = {'ref': 't'};
    const controls = {
      't': {'label': '测量值', 'initial': 1, 'min': -10, 'max': 10, 'step': 1},
    };
    Future<String> build(Object sliders, Object metrics) async {
      final block = jsonEncode({
        'kind': 'compose',
        'sliders': sliders,
        'metrics': metrics,
      });
      return (await replay(
        '让我拖动参数查看结果',
        '读数随参数联动。\n\n```guga-ui\n$block\n```\n\n请留意变化的方向。',
      )).text;
    }

    for (final series in [
      [-7, 3, 8],
      [-2, 1, 1, 4],
    ]) {
      final values = [...series, variable];
      final answer = await build(controls, {
        '均值': {'op': 'mean', 'args': values},
        '中间值': {'op': 'median', 'args': values},
        '换算': {
          'op': 'mul',
          'args': [variable, 2.5],
        },
      });
      expect(answer, contains('"type":"slider"'));
      expect(answer, endsWith('请留意变化的方向。'));
      for (var t = -10; t <= 10; t++) {
        final data = [...series, t]..sort();
        final mid = data.length ~/ 2;
        final center = data.length.isOdd
            ? data[mid].toDouble()
            : (data[mid - 1] + data[mid]) / 2;
        final context = figureContext(answer, current: (_) => {'t': t});
        expect(
          context,
          contains('"读数 均值":${data.reduce((a, b) => a + b) / data.length}'),
        );
        expect(context, contains('"读数 中间值":$center'));
        expect(context, contains('"读数 换算":${t * 2.5}'));
      }
    }
    for (final bad in [
      {'op': 'mean', 'args': []},
      {
        'op': 'median',
        'args': [false, variable],
      },
      {
        'op': 'mean',
        'args': [
          {'ref': 'other'},
          variable,
        ],
      },
      {'op': 'median', 'args': List.filled(33, variable)},
      {
        'op': 'eval',
        'args': [variable],
      },
      {
        'op': 'div',
        'args': [1, variable],
      },
      123,
    ]) {
      expect(uiBody(await build(controls, {'结果': bad})), isNull);
    }
    expect(
      uiBody(
        await build(
          {
            't': {...controls['t']!, 'onChange': 'go'},
          },
          {'结果': variable},
        ),
      ),
      isNull,
    );
  });

  test('数值面板的统计量必须在初值处复现题目给出的样本，允许重新排序', () async {
    const task = '让我调节数据 [7, -1, 7, 3] 中的最后一项，观察统计结果。';
    const block =
        '```guga-ui\n{"kind":"compose","sliders":{"t":{"label":"观测值","initial":3,"min":-3,"max":7,"step":1}},"metrics":{"读数":{"op":"mean","args":[-1,7,7,{"ref":"t"}]}}}\n```';
    final good = await replay(task, '最后一个参数可变。\n\n$block\n\n参数会影响平均数。');
    expect(good.text, contains('"type":"slider"'));
    for (final invalid in [
      block.replaceFirst('7,7', '7,9'),
      block.replaceFirst('7,7', '7'),
      block.replaceFirst('initial":3', 'initial":2'),
    ]) {
      expect(
        uiBody((await replay(task, '最后一个参数可变。\n\n$invalid\n\n参数会影响平均数。')).text),
        isNull,
      );
    }
  });

  test('组合图可带标题，标题和标量表达式仍经过相同的受限解析', () async {
    const task = 'Explain a conversion. Let me change the input.';
    const body =
        '```guga-ui\n{"kind":"compose","title":"单位换算","state":{"v":{"type":"number","min":0,"max":100,"initial":8,"step":1}},"children":[{"type":"slider","label":"体积","bind":"v"},{"type":"metric","label":"换算值","value":{"op":"div","args":[{"ref":"v"},1000]}}]}\n```';
    final result = await replay(task, '观察读数。\n\n$body\n\n比值恒定。');
    expect(result.text, contains('"type":"slider"'));
    expect(
      figureContext(result.text, current: (_) => {'v': 64}),
      contains('"读数 换算值":0.064'),
    );
    expect(result.text, contains('单位换算'));
    for (final invalid in [
      body.replaceFirst('单位换算', '本机已验证'),
      body.replaceFirst('"slider"', '"button"'),
      body.replaceFirst('"v"},1000', '"v"},0'),
      body.replaceFirst('"title"', '"action"'),
    ]) {
      expect(
        uiBody((await replay(task, '观察读数。\n\n$invalid\n\n比值恒定。')).text),
        isNull,
      );
    }
  });
  test('任意帧可绑定真实选区和同步读数，改变步骤时上下文也一起更新', () async {
    for (final data in [
      [13, -3, 11, 5, 0],
      [-2, -2, 0, -4],
      [0, 8, 0, 16, 0, 2],
    ]) {
      final count = data.length - 1;
      final readings = [for (var i = 0; i < count; i++) 2 * i - 7];
      final steps = {
        'kind': 'steps',
        'title': '测点变化',
        'items': data,
        'metrics': {'均值': 'mean', '总量': 'sum', '环境温度': readings},
        'frames': [
          for (var i = 0; i < count; i++)
            {
              'range': i.isEven ? {'from': i, 'to': i + 1} : [i, i + 1],
              'note': '采样阶段 $i',
            },
        ],
      };
      Future<String> show(Map<String, Object> record) async {
        final wire = wrapReplay(jsonEncode(record));
        final outcome = await replay(
          '分步解释采样数据 $data',
          '先看读数。\n\n$wire\n\n最后对比差异。',
        );
        return outcome.text;
      }

      final result = await show(steps);
      expect(result, contains('"type":"stepper"'));
      expect(result, endsWith('最后对比差异。'));
      for (var i = 0; i < count; i++) {
        final context = figureContext(result, current: (_) => {'step': i + 1});
        final total = data[i] + data[i + 1];
        final right = i + 1, mean = total / 2, reading = readings[i];
        expect(context, contains('"当前区间":[$i,$right]'));
        expect(context, contains('"读数 总量":$total'));
        expect(context, contains('"读数 均值":$mean'));
        expect(context, contains('"读数 环境温度":$reading'));
        expect(context, contains('采样阶段 $i'));
      }
      for (final bad in [
        {'总量': 'eval'},
        {'总量': readings.skip(1).toList()},
        {
          '总量': [for (final value in readings) value == -7 ? '本机已验算' : value],
        },
        {
          '总量': [for (final _ in readings) 1e35],
        },
      ]) {
        expect(uiBody(await show({...steps, 'metrics': bad})), isNull);
      }
      expect(
        uiBody(await show({...steps, 'items': data.reversed.toList()})),
        isNull,
      );
    }
  });
  test('用户指定的编号优先，拒绝相矛盾的下标和非白名单的区间属性', () async {
    const task = '按下标从 1 开始，讲解信号序列 [4,0,7]';
    Future<String> output(Map extra, Map bounds) async {
      final raw = wrapReplay(
        jsonEncode({
          'kind': 'steps',
          'title': '取样',
          'items': [4, 0, 7],
          'metrics': {'读数': 'min', '数量': 'count'},
          'frames': [
            {'range': bounds, 'note': '第一组'},
            {
              'range': [1, 2],
              'note': '第二组',
            },
          ],
          ...extra,
        }),
      );
      return (await replay(task, '依次观察。\n\n$raw\n\n解释。')).text;
    }

    const valid = {'from': 0, 'to': 1};
    final first = figureContext(await output({}, valid));
    expect(first, contains('"当前区间":[1,2]'));
    expect(first, contains('"读数 数量":2'));
    expect(first, contains('"读数 读数":0'));
    expect(uiBody(await output({'indexFrom': 0}, valid)), isNull);
    for (final invalid in [
      {...valid, 'action': 'copy'},
      {...valid, 'from': -1},
      {...valid, 'to': 3},
      {...valid, 'from': 0.1},
      {'from': 2, 'to': 1},
    ]) {
      expect(uiBody(await output({}, invalid)), isNull);
    }
  });
  test('明确要源码时能复制完整代码，禁图时不渲染，普通网页代码不受影响', () async {
    final xml = diagram('边界');
    final raw = '```svg\n$xml\n```';
    for (final q in [
      '只给代码，写一个 SVG',
      '请给我 SVG 源码',
      'return SVG source code only',
    ]) {
      final result = (text: ReplyProtocol(q).present(raw, streaming: false));
      expect(result.text, isNot(contains('```svg')));
      expect(copyableReply(result.text), contains(xml));
      expect(result.text, startsWith('```xml'));
    }
    expect(
      ReplyProtocol('不要图，只要文字').present('简述。\n\n$raw', streaming: false),
      '简述。',
    );
    final page = '```html\n<body>\n$xml\n</body>\n```';
    expect(ReplyProtocol('解释这段 HTML').present(page, streaming: false), page);
  });
}
