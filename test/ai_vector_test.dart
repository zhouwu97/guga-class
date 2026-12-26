import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/generative_ui/expression.dart';
import 'package:guga_schedule/features/ai/generative_ui/figure_context.dart';
import 'package:guga_schedule/features/ai/generative_ui/inline_steps.dart';
import 'package:guga_schedule/features/ai/generative_ui/parser.dart';
import 'package:guga_schedule/features/ai/generative_ui/protocol.dart';
import 'package:guga_schedule/features/ai/generative_ui/replay_decoder.dart';
import 'package:guga_schedule/features/ai/generative_ui/replay_validation.dart';
import 'package:guga_schedule/features/ai/generative_ui/state.dart';

import 'fixtures/replay_standard.dart';

const _k = {'ref': 'k'};
const _arm = {
  'kind': 'arrow',
  'points': [
    [120, 100],
    [180, 100],
  ],
  'color': 'blue',
};
const _tag = {
  'kind': 'label',
  'points': [
    [160, 182],
  ],
  'text': '转角 <<a>>°',
};

Map<String, dynamic> _card(List shapes, {bool controls = true}) => {
  'kind': 'compose',
  'state': {
    'k': {'type': 'number', 'initial': 0, 'min': 0, 'max': 3, 'step': 1},
  },
  'computed': {
    'a': {
      'op': 'mul',
      'args': [30, _k],
    },
  },
  'children': [
    {'type': 'vector', 'description': '转轴与指针', 'shapes': shapes},
    if (controls) {'type': 'stepper', 'label': '阶段', 'bind': 'k'},
  ],
};

String _compile(List shapes, {bool controls = true}) =>
    expandInlineFigure(_card(shapes, controls: controls), basic: false);

void main() {
  final rejected = throwsA(isA<GugaUiProtocolException>());
  test('矢量坐标不能冒充可核对的学科原始数据，不能自称来源已验证', () {
    final doc = parseGugaUiJsonl(_compile([_arm], controls: false));
    expect(doc.nodes.values.where((n) => n.type == 'vector'), isNotEmpty);
    expect(
      () => parseGugaUiJsonl(
        _compile([
          {..._tag, 'text': '本机已核算'},
        ]),
      ),
      rejected,
    );
    expect(
      () => parseGugaUiJsonl(
        _compile([
          {..._tag, 'text': '查找步骤由本机计算'},
        ]),
      ),
      rejected,
    );
  });

  test('图解追问使用同作用域、同文档的可见标签，选项和控制表达式不外传', () {
    const visible = {'ref': 'open'};
    final input = _card([
      _arm,
      {..._tag, 'text': '接通', 'visible': visible},
      {
        ..._tag,
        'text': '断开',
        'visible': {
          'op': 'not',
          'args': [visible],
        },
      },
    ], controls: false);
    input['state'] = {
      ...input['state'],
      'open': {'type': 'boolean', 'initial': false},
      'privateChoice': {
        'type': 'string',
        'initial': '未选',
        'options': ['未选', '隐藏选项'],
      },
    };
    (input['children'] as List).add({
      'type': 'checkbox',
      'label': '显示支路',
      'bind': 'open',
    });
    final raw = expandInlineFigure(input, basic: false);
    final doc = parseGugaUiJsonl(raw);
    validateUiRuntime(doc);
    final registry = GugaUiStateRegistry();
    addTearDown(registry.disposeAll);
    final a = registry.obtain(scopeKey: 'w:B|s:first|m:1|c:0', document: doc);
    registry.obtain(scopeKey: 'w:B|s:second|m:1|c:0', document: doc);
    a.set('open', true);
    a.set('privateChoice', '隐藏选项');
    String summary(String id) => figureContext(
      wrapReplay(raw),
      vectorLabels: (block, current, node) =>
          registry.vectorLabels('w:B|s:$id|m:1|c:$block', current, node),
    );
    expect(summary('first'), contains('接通'));
    expect(summary('first'), isNot(contains('断开')));
    expect(summary('first'), isNot(contains('隐藏选项')));
    expect(summary('first'), isNot(contains('privateChoice')));
    expect(summary('second'), contains('断开'));
    final changed = parseGugaUiJsonl(raw.replaceFirst('转轴与指针', '新的图'));
    expect(registry.vectorLabels('w:B|s:first|m:1|c:0', changed, 'v0'), isNull);
    registry.clearSession('first');
    expect(summary('first'), contains('断开'));
  });
  test('完整教学提供矢量词汇，简写可编译，只有一个可见属性变化也能联动', () {
    for (final shape in [
      {
        ..._arm,
        'angle': {'ref': 'a'},
      },
      {
        ..._arm,
        'angle': 45,
        'pivot': [_k, 75],
      },
      {
        ..._arm,
        'points': [
          [25, _k],
          [30, 30],
        ],
      },
      {
        ..._arm,
        'visible': {
          'op': 'gt',
          'args': [_k, 1],
        },
      },
      {
        'kind': 'circle',
        'points': [
          [10, 20],
        ],
        'radius': {
          'op': 'add',
          'args': [1, _k],
        },
      },
      _tag,
    ]) {
      final doc = parseGugaUiJsonl(_compile([_arm, shape]));
      validateUiRuntime(doc);
      expect(gugaTeachingIssues(doc, stepwise: true), isEmpty);
    }
  });
  test('静态图与永久隐藏的变化不能通过死控件检查', () {
    for (final shape in [
      _arm,
      {..._arm, 'visible': false, 'angle': _k},
      {
        ..._arm,
        'points': [
          [_k, 80],
          [_k, 80],
        ],
      },
      {
        ..._arm,
        'points': [
          [_k, 80],
          [100, 100],
        ],
        'pivot': [0, 0],
        'angle': 90,
      },
    ]) {
      final doc = parseGugaUiJsonl(_compile([_arm, shape]));
      expect(() => validateUiRuntime(doc), rejected);
    }
  });
  test('旋出视口的图元统一过滤，部分可见的图形和箭头翼保留', () {
    const turn = {
      'pivot': [0, 0],
      'angle': 90,
    };
    final hidden = resolveGugaVector({
      'description': '视口外',
      'shapes': [
        for (final kind in gugaVectorKinds.keys)
          {
            ...turn,
            'kind': kind,
            'points': [
              [120, 40],
              if (kind != 'label' && kind != 'circle') [80, 90],
              if (kind == 'curve' || kind == 'polygon') [70, 50],
            ],
            if (kind == 'circle') 'radius': 10,
            if (kind == 'label') 'text': '隐藏',
          },
      ],
    }, const {});
    expect(hidden.shapes, isEmpty);
    expect(hidden.labels, isEmpty);
    final visible = resolveGugaVector({
      'description': '视口边缘',
      'shapes': [
        for (final kind in ['rect', 'ellipse'])
          {
            ...turn,
            'angle': 45,
            'kind': kind,
            'points': [
              [10, 30],
              [110, 130],
            ],
          },
        {
          ...turn,
          'kind': 'circle',
          'points': [
            [120, 5],
          ],
          'radius': 10,
        },
        {
          ...turn,
          'kind': 'arrow',
          'points': [
            [30, 2],
            [100, 2],
          ],
        },
      ],
    }, const {});
    expect(visible.shapes.map((s) => s.kind), [
      'rect',
      'ellipse',
      'circle',
      'arrow',
    ]);
  });
  test('实线圆自转不能充当联动，绕外部点旋转和虚线相位变化有效', () {
    const circle = {
      'kind': 'circle',
      'points': [
        [155, 100],
      ],
      'radius': 12,
      'angle': {'ref': 'a'},
    };
    final doc = parseGugaUiJsonl(_compile([_arm, circle]));
    expect(() => validateUiRuntime(doc), rejected);
    for (final shape in [
      {
        ...circle,
        'pivot': [120, 100],
      },
      {...circle, 'dashed': true},
    ]) {
      validateUiRuntime(parseGugaUiJsonl(_compile([_arm, shape])));
    }
  });
  test('形状、样式、表达式及文本白名单逐层生效，包括隐藏分支', () {
    for (final shape in [
      {..._arm, 'kind': 'image'},
      {..._arm, 'onTap': 'open'},
      {..._arm, 'href': 'file:///x'},
      {..._arm, 'color': 'pink'},
      {..._arm, 'dashed': 'yes'},
      {..._arm, 'fill': true},
      {..._arm, 'radius': 10},
      {
        ..._arm,
        'points': [
          [1, 2],
        ],
      },
      {
        ..._arm,
        'pivot': [1, 2, 3],
      },
      {..._arm, 'visible': 1},
      {..._arm, 'angle': true},
      {
        ..._arm,
        'visible': false,
        'angle': {'ref': 'absent'},
      },
      {
        ..._arm,
        'visible': {
          'op': 'if',
          'args': [
            true,
            true,
            {
              'op': 'run',
              'args': [1],
            },
          ],
        },
      },
      {..._tag, 'text': '<<missing>>'},
      {..._tag, 'text': '<script>'},
      {..._tag, 'text': 'https://example.org'},
      {
        ..._arm,
        'points': [
          [0, -1],
          [120, 20],
        ],
      },
      {
        ..._arm,
        'pivot': [321, 0],
      },
      {..._arm, 'angle': 1e18},
      {
        'kind': 'circle',
        'points': [
          [10, 10],
        ],
        'radius': 0,
      },
    ]) {
      expect(
        () => validateUiRuntime(
          parseGugaUiJsonl(_compile([_arm, shape], controls: false)),
        ),
        rejected,
        reason: '$shape',
      );
    }
    expect(() => parseGugaUiJsonl(_compile(List.filled(49, _arm))), rejected);
  });
  test('非法中间态不显示，控制器回滚且可继续操作', () {
    final doc = parseGugaUiJsonl(
      _compile([
        {
          ..._arm,
          'pivot': [
            {
              'op': 'if',
              'args': [
                {
                  'op': 'eq',
                  'args': [_k, 2],
                },
                -1,
                100,
              ],
            },
            50,
          ],
          'angle': {'ref': 'a'},
        },
      ]),
    );
    expect(() => validateUiRuntime(doc), rejected);
    final controller = GugaUiController(doc);
    addTearDown(controller.dispose);
    controller.set('k', 1);
    expect(() => controller.set('k', 2), rejected);
    expect(controller.get('k'), 1);
    expect(controller.get('a'), 30);
    controller.set('k', 3);
    expect(controller.lastError, isNull);
    controller.resetState();
    expect(controller.get('k'), 0);
  });
  test('追问仅摘要可见的图意和当前值，禁图与无效图保留正文', () {
    final shapes = [
      {
        ..._arm,
        'angle': {'ref': 'a'},
      },
      _tag,
      {..._tag, 'visible': false, 'text': '隐去的标注'},
    ];
    final text =
        '先观察基准线。\n\n```guga-ui\n${jsonEncode(_card(shapes))}\n```\n\n注意旋转方向。';
    String render(String input, {bool basic = false, bool allow = true}) =>
        ReplayDecoder(
          basic: basic,
          allowFigures: allow,
          explaining: true,
        ).present(input, streaming: false);
    final compiled = render(text);
    expect(compiled, contains('```guga-ui'));
    final summary = figureContext(compiled, current: (_) => {'k': 2});
    expect(summary, contains('转轴与指针'));
    expect(summary, contains('转角 60°'));
    expect(summary, isNot(contains('隐去的标注')));
    expect(summary, isNot(contains('points')));
    expect(summary, isNot(contains('"op"')));
    for (final output in [
      render(text, basic: true),
      render(text, allow: false),
      render(text.replaceFirst('arrow', 'svg')),
    ]) {
      expect(output, contains('先观察基准线'));
      expect(output, contains('注意旋转方向'));
      expect(output, isNot(contains('guga-ui')));
    }
  });
}
