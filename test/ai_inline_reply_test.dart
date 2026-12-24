import 'dart:convert';
import 'package:guga_schedule/features/ai/reply_intent.dart';

import 'dart:math';
import 'package:guga_schedule/features/ai/generative_ui/tree_layout.dart';

import 'package:flutter/cupertino.dart' show CupertinoTextField;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/answer_format.dart';
import 'package:guga_schedule/features/ai/generative_ui/figure_context.dart';
import 'package:guga_schedule/features/ai/generative_ui/replay_decoder.dart';
import 'package:guga_schedule/features/ai/generative_ui/inline_steps.dart';
import 'package:guga_schedule/features/ai/generative_ui/lookup.dart';
import 'package:guga_schedule/features/ai/generative_ui/parser.dart';

import 'package:guga_schedule/features/ai/generative_ui/protocol.dart';
import 'package:guga_schedule/features/ai/generative_ui/renderer.dart';
import 'package:guga_schedule/features/ai/generative_ui/replay_validation.dart';
import 'package:guga_schedule/features/ai/generative_ui/state.dart';
import 'package:guga_schedule/features/ai/session.dart';

const _sum = {
  'kind': 'steps',
  'title': '逐列求和',
  'operation': 'add',
  'frames': [
    {
      'items': [7, 4, 11, '?'],
      'focus': 2,
      'sources': [0, 1],
      'note': '首列相加。',
    },
    {
      'items': [7, 4, 11, 15],
      'focus': 3,
      'sources': [1, 2],
      'note': '再加末项。',
    },
  ],
};
const _bars = {
  'kind': 'bars',
  'title': '配额',
  'items': [7, 11, 8],
  'labels': ['早', '中', '晚'],
  'unit': '箱',
};
const _lookup = {
  'kind': 'lookup',
  'title': '找数',
  'method': 'binary',
  'target': 66,
  'items': [1, 3, 6, 8, 12, 27, 49, 66],
};
const _quiz = {
  'kind': 'quiz',
  'title': '哪个较大？',
  'options': ['72', '54', '37'],
  'answer': 0,
  'explain': '比较最高位。',
};

String _wrap(Map<String, dynamic> v) => wrapReplay(jsonEncode(v));
ReplayDecoder _setup({bool basic = false, bool allow = true}) =>
    ReplayDecoder(basic: basic, allowFigures: allow, explaining: true);
Widget _app(
  Map<String, dynamic> v,
  GugaUiStateRegistry registry, {
  bool streaming = false,
  Brightness mode = Brightness.light,
}) => MaterialApp(
  theme: ThemeData(platform: TargetPlatform.iOS, brightness: mode),
  home: Scaffold(
    body: SingleChildScrollView(
      child: GugaUiRenderer(
        raw: expandInlineFigure(v, basic: false),
        scopeKey: 'case',
        stateRegistry: registry,
        streaming: streaming,
        fallback: (_) => const Text('failed'),
      ),
    ),
  ),
);

void main() {
  testWidgets('长标注和多条边保留在图中，端点与标签分行显示', (tester) async {
    final reg = GugaUiStateRegistry();
    const network = {
      'kind': 'compose',
      'children': [
        {
          'type': 'graph',
          'nodes': [
            {'id': 'r', 'label': '[1–4] 和=13', 'x': .5, 'y': 0},
            {'id': 'a', 'label': '[1–2] 和=3', 'x': .25, 'y': .5},
            {
              'id': 'b',
              'label': '[3–4] 和=10',
              'x': .75,
              'y': .5,
              'color': 'green',
            },
            {'id': 'p', 'label': '[1] 值=2', 'x': .125, 'y': 1},
            {'id': 'q', 'label': '[2] 值=1', 'x': .375, 'y': 1},
            {'id': 's', 'label': '[3] 值=7', 'x': .625, 'y': 1},
            {'id': 't', 'label': '[4] 值=3', 'x': .875, 'y': 1},
          ],
          'edges': [
            {'from': 'r', 'to': 'a'},
            {'from': 'r', 'to': 'b'},
            {'from': 'a', 'to': 'p'},
            {'from': 'a', 'to': 'q'},
            {'from': 'b', 'to': 's'},
            {'from': 'b', 'to': 't'},
          ],
        },
      ],
    };
    for (final width in [320.0, 384.0]) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 768);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(_app(network, reg));
      expect(find.byKey(const ValueKey('graph-links')), findsOneWidget);
      expect(find.text('13'), findsOneWidget);
      final bounds = <Rect>[];
      for (final id in ['r', 'a', 'b', 'p', 'q', 's', 't']) {
        final box = tester.getRect(find.byKey(ValueKey('graph-node-$id')));
        expect(bounds.any((r) => r.overlaps(box)), isFalse);
        bounds.add(box);
      }
      expect(bounds.first.bottom, lessThan(bounds[1].top));
      expect(bounds[1].bottom, lessThan(bounds.last.top));
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    reg.disposeAll();
  });

  testWidgets('每步合写的名称只出现一次，保留可读的前后值', (tester) async {
    final reg = GugaUiStateRegistry();
    const raw = {
      'kind': 'steps',
      'title': '传感器',
      'parents': [-1, 0, 0],
      'frames': [
        {
          'items': ['总量：7', '冷端：3', '热端：4'],
          'focus': 1,
          'note': '观察原值。',
        },
        {
          'items': ['总量：9', '冷端：5', '热端：4'],
          'focus': 0,
          'sources': [1, 2],
          'note': '读数增加。',
        },
      ],
    };
    await tester.pumpWidget(_app(raw, reg));
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    expect(find.text('总量'), findsOneWidget);
    expect(find.text('7 → 9'), findsOneWidget);
    expect(find.text('3 → 5'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    reg.disposeAll();
  });

  test('纯文字、源码和字符画偏好只按当前请求生效', () {
    for (final q in ['用 ASCII 画一棵树', '只要文字', '给我字符画', '输出 Mermaid 源码']) {
      expect(ReplyIntent.declined(q), isTrue, reason: q);
    }
    expect(ReplyIntent.declined('不要用字符画，画成真正的图'), isFalse);
  });

  test('重画时恢复可核对的层级。流和回放一致，不修改普通代码或缺失数据', () {
    const drawing = r"""           [1,4]: 13
          /           \
      [1,2]: 3        [3,4]: 10
       /    \           /     \
 [1,1]: 2  [2,2]: 1   [3,3]: 7   [4,4]: 3""";
    const block = '```text\n$drawing\n```';
    const answer = '看层级关系。\n\n$block\n\n从右侧向上更新。';
    final reply = _setup();
    for (var i = 1; i <= answer.length; i++) {
      final visible = reply.present(answer.substring(0, i), streaming: true);
      expect(visible, isNot(contains('```text')));
      expect(visible, isNot(contains('[1,4]: 13')));
    }
    final complete = reply.present(answer, streaming: false);
    expect(complete, reply.replayDrawings(answer));
    expect(complete, startsWith('看层级关系。\n\n```guga-ui'));
    expect(complete, endsWith('从右侧向上更新。'));
    expect(figureContext(complete), contains('[-1,0,0,1,1,2,2]'));
    expect(
      figureContext(complete),
      contains('["13","3","10","2","1","7","3"]'),
    );
    for (final other in [
      answer.replaceFirst('[4,4]: 3', ''),
      answer.replaceFirst('text', 'python'),
      answer.replaceFirst('[3,4]', '[2,4]'),
      '说明。\n```text\nx / y\nreturn 3\n```',
      '说明。\n```text\n根\n├── 一\n│       └── 跳层\n```',
    ]) {
      expect(reply.present(other, streaming: false), other);
    }
    expect(_setup(allow: false).present(answer, streaming: false), answer);
    const outline = '分为三支。\n```text\n云\n├── 雨\n│   └── 河\n├── 雪\n└── 冰\n```';
    expect(
      figureContext(reply.present(outline, streaming: false)),
      contains('[-1,0,1,0,0]'),
    );
  });

  test('模型自由组合共享变量、嵌套布局和计算，不依赖题名或固定算例', () {
    final reply = _setup();
    for (final k in [2, 5, 11, 17]) {
      final raw = {
        'kind': 'compose',
        'state': {
          'flux': {
            'type': 'number',
            'min': 0,
            'max': 30,
            'initial': 3,
            'step': 1,
          },
        },
        'computed': {
          'yieldRate': {
            'op': 'mul',
            'args': [
              {'ref': 'flux'},
              k,
            ],
          },
        },
        'children': [
          {'type': 'text', 'style': 'heading', 'value': '分流实验'},
          {
            'type': 'row',
            'children': [
              {
                'type': 'metric',
                'label': '流量',
                'value': {'ref': 'flux'},
              },
              {
                'type': 'metric',
                'label': '总量',
                'value': {'ref': 'yieldRate'},
              },
            ],
          },
          {
            'type': 'matrix',
            'values': [
              [
                {'ref': 'flux'},
                k,
              ],
              [
                0,
                {'ref': 'yieldRate'},
              ],
            ],
          },
          {'type': 'slider', 'label': '单管流量', 'bind': 'flux'},
        ],
      };
      final answer = reply.present(
        '先看流向。\n\n${_wrap(raw)}\n\n比较总量。',
        streaming: true,
      );
      expect(answer, contains('分流实验'));
      final doc = parseGugaUiJsonl(uiBody(answer)!);
      final c = GugaUiController(doc);
      for (final n in [0, 17, 30]) {
        c.set('flux', n);
        expect(c.get('yieldRate'), n * k);
        final m = doc.nodes.values.firstWhere((v) => v.type == 'matrix');
        expect(c.evaluate(m.props['values'][1][1]), n * k);
      }
      c.dispose();
      final follow = figureContext(answer, current: (_) => {'flux': 19});
      expect(follow, contains('单管流量'));
      expect(follow, contains('19'));
      expect(follow, isNot(contains('guga-ui')));
    }
    for (final type in [
      'button',
      'week_grid',
      'timeline',
      'script',
      'unknown',
    ]) {
      final blocked = {
        'kind': 'compose',
        'children': [
          {
            'type': 'column',
            'children': [
              {'type': type},
            ],
          },
        ],
      };
      expect(
        reply.present('开头。\n${_wrap(blocked)}', streaming: false),
        contains(uiFallback),
      );
    }
  });

  test('单字切分不露出裸协议，普通 JSON 仍保留', () {
    final reply = _setup();
    for (final prefix in ['', 'guga-ui\n']) {
      final data = '$prefix${jsonEncode(_quiz)}';
      for (var i = 1; i <= data.length; i++) {
        expect(reply.present(data.substring(0, i), streaming: true), isEmpty);
      }
      expect(reply.present(data, streaming: false), contains('哪个较大'));
    }
    expect(reply.present('{"kind":"cat"}', streaming: true), '{"kind":"cat"}');
  });

  test('树允许乱序、非二叉和不等深，拒绝断链、越界、环与互相矛盾的区间', () {
    final r = Random(437);
    for (var n = 2; n <= 16; n++) {
      for (var round = 0; round < 24; round++) {
        final order = List.generate(n, (i) => i)..shuffle(r);
        final parents = List.filled(n, -1);
        for (var j = 1; j < n; j++) {
          parents[order[j]] = order[r.nextInt(j)];
        }
        final layout = TreeLayout.parse(parents, n);
        expect(layout.root, order.first);
        for (var i = 0; i < n; i++) {
          if (parents[i] >= 0) {
            expect(layout.depth[i], layout.depth[parents[i]] + 1);
          }
          for (var j = 0; j < i; j++) {
            if (layout.depth[i] == layout.depth[j]) {
              expect(
                (layout.x[i] - layout.x[j]).abs(),
                greaterThanOrEqualTo(1),
              );
            }
          }
        }
      }
    }
    for (final p in [
      [-1, 2, 1],
      [-1, 1],
      [-1, -1, 1],
      [-1, 5],
      [1, 0],
      [-2, -1],
    ]) {
      expect(
        () => TreeLayout.parse(p, p.length),
        throwsA(isA<GugaUiProtocolException>()),
      );
    }
    expect(TreeLayout.intervals(['[1,3]', '[1,2]', '[2,3]']), isNull);
    expect(TreeLayout.intervals(['[1,3]', '[1,1]', '[3,3]']), isNull);
    expect(TreeLayout.intervals(['[2,2]', '[1,2]', '[1,1]'])!.children[1], [
      2,
      0,
    ]);
    expect(
      () => expandInlineFigure({
        'kind': 'tree',
        'title': '任意',
        'items': [3, 1, 2],
        'labels': ['[1,2]', '[1,1]', '[2,2]'],
        'parents': [1, -1, 1],
      }, basic: true),
      throwsA(isA<GugaUiProtocolException>()),
    );
  });

  testWidgets('旧消息按完整区间重建层级，前进和回退保留正确的变动路径', (tester) async {
    final reg = GugaUiStateRegistry();
    const data = {
      'kind': 'steps',
      'title': '更新第 3 项',
      'labels': ['[1,4]', '[1,2]', '[3,4]', '[1,1]', '[2,2]', '[3,3]', '[4,4]'],
      'frames': [
        {
          'items': [11, 3, 8, 2, 1, 5, 3],
          'focus': 5,
          'note': '找到第 3 项。',
        },
        {
          'items': [11, 3, 8, 2, 1, 7, 3],
          'focus': 5,
          'note': '修改叶子。',
        },
        {
          'items': [11, 3, 10, 2, 1, 7, 3],
          'focus': 2,
          'sources': [5, 6],
          'note': '更新右侧区间。',
        },
        {
          'items': [13, 3, 10, 2, 1, 7, 3],
          'focus': 0,
          'sources': [1, 2],
          'note': '最后更新根节点。',
        },
      ],
    };
    await tester.pumpWidget(_app(data, reg));
    Offset center(int i) =>
        tester.getCenter(find.byKey(ValueKey('tree-node-$i')));
    expect(center(0).dy, lessThan(center(2).dy));
    expect(center(2).dy, lessThan(center(5).dy));
    expect(center(5).dx, lessThan(center(6).dx));
    for (var i = 0; i < 3; i++) {
      await tester.ensureVisible(find.text('下一步'));
      await tester.tap(find.text('下一步'));
      await tester.pumpAndSettle();
    }
    for (final s in ['11 → 13', '8 → 10', '5 → 7']) {
      expect(find.text(s), findsOneWidget);
    }
    await tester.tap(find.text('上一步'));
    await tester.pumpAndSettle();
    expect(find.text('11 → 13'), findsNothing);
    expect(find.text('8 → 10'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    reg.disposeAll();
  });

  testWidgets('无区间的多分支树在基础模式、窄屏及深色下按父节点排布', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 700);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final reg = GugaUiStateRegistry();
    const raw = {
      'kind': 'tree',
      'title': '来源关系',
      'items': ['云', '雨', '雪', '冰', '水'],
      'parents': [4, 0, 0, 0, -1],
    };
    final compiled = _setup(
      basic: true,
    ).present('水的变化。\n${_wrap(raw)}', streaming: false);
    expect(figureContext(compiled), contains('[4,0,0,0,-1]'));
    await tester.pumpWidget(_app(raw, reg, mode: Brightness.dark));
    expect(
      tester.getCenter(find.text('水')).dy,
      lessThan(tester.getCenter(find.text('云')).dy),
    );
    expect(
      tester.getCenter(find.text('雨')).dy,
      tester.getCenter(find.text('冰')).dy,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    reg.disposeAll();
  });

  test('逐字符接收多个未知数据图，图前正文先到、闭合后就绪，后文继续', () {
    final reply = _setup();
    final one = _wrap(_sum), two = _wrap(_bars);
    final full = '先解释。\n\n$one\n\n接下来比较。\n\n$two\n\n总结。';
    final firstEnd = full.indexOf(one) + one.length;
    final secondEnd = full.indexOf(two) + two.length;
    String? stable;
    for (var i = 1; i <= full.length; i++) {
      final visible = reply.present(full.substring(0, i), streaming: true);
      if (i >= 4) expect(visible, startsWith('先解释。'));
      expect(visible, isNot(contains('"kind":"steps"')));
      expect(visible, isNot(contains('"kind":"bars"')));
      if (i < firstEnd) {
        expect(visible, isNot(contains('`')));
        expect(reply.hasFigure, isFalse);
      } else {
        stable ??= visible;
        expect(visible, startsWith(stable));
        expect(visible, contains('逐列求和'));
        expect(reply.hasFigure, isTrue);
        if (i < secondEnd) expect(visible, isNot(contains('配额')));
      }
    }
    final complete = reply.present(full, streaming: false);
    expect(complete, reply.present(full, streaming: true));
    expect(complete.indexOf('接下来'), greaterThan(complete.indexOf('逐列求和')));
    expect(complete.indexOf('配额'), greaterThan(complete.indexOf('接下来')));
    expect(reply.compiledBlocks, hasLength(2));
    expect(complete, endsWith('总结。'));
    expect(figureContext(complete), isNot(contains('guga-ui')));
  });

  test('禁图、代码示例、残缺帧和不安全扩展都不能变成操作', () {
    final reply = _setup(), disabled = _setup(allow: false);
    final content = _wrap(_sum);
    expect(disabled.present('可行。\n$content', streaming: false), '可行。');
    expect(
      reply.present('看图。\n```guga-ui\n{"kind":"steps"', streaming: true),
      '看图。',
    );
    expect(reply.composing, isTrue);
    expect(
      reply.present('看图。\n```guga-ui\n{"kind":"steps"', streaming: false),
      contains(uiFallback),
    );
    const code = '```python\nprint("guga-ui")\n```';
    expect(reply.present(code, streaming: true), code);
    expect(reply.present('一段普通的 `v` 文字。', streaming: false), '一段普通的 `v` 文字。');
    expect(
      reply.present(
        '原文。\n${_wrap({..._sum, 'action': 'send_prompt'})}',
        streaming: false,
      ),
      '原文。\n$uiFallback',
    );
    for (final invalid in [
      {
        ..._lookup,
        'items': [5, 3, 4],
      },
      {..._lookup, 'target': 9999999},
      {..._quiz, 'answer': 3},
      {
        ..._quiz,
        'options': ['A', 'A'],
      },
      {..._sum, 'operation': 'mul'},
      {..._sum, 'operation': 'div'},
      {
        ..._bars,
        'items': [1, -1, 1],
      },
      {
        ..._bars,
        'labels': ['A'],
      },
      {
        ..._sum,
        'frames': [
          {
            'items': [1, 2],
            'focus': 2,
            'note': '越界',
          },
          {
            'items': [1, 2],
            'focus': 1,
            'note': '正确',
          },
        ],
      },
    ]) {
      expect(
        () => expandInlineFigure(invalid, basic: false),
        throwsA(isA<GugaUiProtocolException>()),
      );
    }
  });

  test('模型先写图时等待自己的引入段，不擅加客户端讲解或题目', () {
    final reply = _setup();
    final raw = _wrap(_lookup);
    expect(reply.present(raw, streaming: true), isEmpty);
    expect(reply.present('$raw\n\n先想一想', streaming: true), '先想一想');
    final text = reply.present('$raw\n\n先想一想。\n\n再继续。', streaming: true);
    expect(text, startsWith('先想一想。\n\n```guga-ui'));
    expect(text, endsWith('再继续。'));
    expect(
      reply.present('$raw\n\n先想一想。', streaming: false),
      startsWith('先想一想。'),
    );
    expect(reply.present('只用文字回答。', streaming: false), '只用文字回答。');
  });

  test('简写均经正式解析器校验，图间互不替换，确认可见后不为自测强制再生成', () async {
    for (final basic in [true, false]) {
      final reply = _setup(basic: basic);
      final docs = [_sum, _bars, _lookup, _quiz];
      for (final raw in docs) {
        final jsonl = expandInlineFigure(raw, basic: basic);
        final doc = parseGugaUiJsonl(jsonl);
        validateUiRuntime(doc);
        expect(
          doc.nodes.values.every((n) => !n.isDegraded && n.type != 'button'),
          isTrue,
        );
        final rendered = reply.present(
          '推导。\n${_wrap(raw)}\n结论。',
          streaming: false,
        );
        expect(
          rendered,
          isNot(contains(uiFallback)),
          reason: raw['kind'].toString(),
        );
        expect(reply.present(rendered, streaming: false), rendered);
      }
    }
  });

  test('二分和顺序查找任意目标均与遍历结果一致，空区间不残留指针', () {
    for (final items in [
      [0],
      [-10, -10, -4, 3, 8, 9, 14, 20],
      [1, 4, 8, 10, 11, 14, 16, 17, 31, 42, 56],
    ]) {
      for (var target = -12; target <= 58; target++) {
        for (final binary in [false, true]) {
          final frames = lookupTrace(items, target, binary: binary);
          expect(frames.length, lessThanOrEqualTo(items.length + 1));
          expect(frames.last.hit, items.contains(target));
          if (frames.last.hit) {
            expect(items[frames.last.current], target);
          } else {
            expect(frames.last.empty, isTrue);
            expect(frames.last.current, -1);
          }
          for (var i = 1; i < frames.length; i++) {
            expect(
              frames[i].right - frames[i].left,
              lessThan(frames[i - 1].right - frames[i - 1].left),
            );
          }
        }
      }
    }
  });

  testWidgets('改目标、前进、回退和流式结束保留当前位置，摘要只读取同作用域的实际数字', (tester) async {
    final reg = GugaUiStateRegistry();
    await tester.pumpWidget(_app(_lookup, reg, streaming: true));
    expect(find.text('failed'), findsNothing);
    expect(find.textContaining('小于 66'), findsOneWidget);
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    expect(reg.currentNumbers('case')['step'], 2);
    await tester.tap(find.byKey(const ValueKey('lookup-target-target')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(CupertinoTextField), '13');
    await tester.pump();
    await tester.tap(find.text('重新查找'));
    await tester.pumpAndSettle();
    expect(reg.currentNumbers('case'), {'step': 1, 'target': 13});
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(_lookup, reg));
    await tester.pumpAndSettle();
    expect(find.textContaining('大于 13'), findsOneWidget);
    final content = _setup().present(
      '过程。\n${_wrap(_lookup)}\n总结。',
      streaming: false,
    );
    final notes = figureContext(
      content,
      current: (_) => reg.currentNumbers('case'),
    );
    expect(notes, contains('"当前目标":13'));
    expect(notes, contains('"当前步骤":2'));
    expect(notes, isNot(contains('guga-ui')));
    expect(reg.currentNumbers('unrelated'), isEmpty);
    final session = ChatSession('mock')
      ..messages.add({
        'role': 'assistant',
        'content': content,
        'explanation': true,
      });
    expect(session.context.single['content'], contains('"当前目标":66'));
    expect(session.messages.single['content'], content);
    await tester.tap(find.text('上一步'));
    await tester.pumpAndSettle();
    expect(reg.currentNumbers('case')['step'], 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    reg.disposeAll();
  });

  testWidgets('窄屏两种主题可自测和改选，答案与操作留在本地', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 660);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final mode in Brightness.values) {
      final reg = GugaUiStateRegistry();
      await tester.pumpWidget(_app(_quiz, reg, mode: mode));
      expect(find.textContaining('比较最高位'), findsNothing);
      await tester.tap(find.text('54'));
      await tester.pumpAndSettle();
      expect(find.textContaining('再想一想'), findsOneWidget);
      await tester.tap(find.text('72'));
      await tester.pumpAndSettle();
      expect(find.textContaining('答对了'), findsOneWidget);
      expect(reg.currentNumbers('case'), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      reg.disposeAll();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('多行等式中单独的等号不会变标题，分片期间不显示未完成的 LaTeX', (tester) async {
    const eq = r'''引入。

\[
\text{路径数}
=
\text{红色路径}+\text{蓝色路径}
\]

看 \(dp[7]\) 即可。''';
    expect(prepareAnswerMath('正文。\\[a=', streaming: true), '正文。');
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Answer(eq))),
    );
    expect(
      find.textContaining('路径数 = 红色路径+蓝色路径', findRichText: true),
      findsWidgets,
    );
    expect(find.textContaining(r'\text', findRichText: true), findsNothing);
    expect(find.textContaining('dp[7]', findRichText: true), findsWidgets);
  });
}
