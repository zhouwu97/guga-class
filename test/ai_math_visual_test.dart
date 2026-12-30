import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/calculation_tools.dart';
import 'package:guga_schedule/features/ai/generative_ui/expression.dart';
import 'package:guga_schedule/features/ai/generative_ui/inline_steps.dart';
import 'package:guga_schedule/features/ai/generative_ui/parser.dart';
import 'package:guga_schedule/features/ai/generative_ui/protocol.dart';
import 'package:guga_schedule/features/ai/generative_ui/replay_validation.dart';

Map<String, dynamic> op(String name, List args) => {'op': name, 'args': args};
void main() {
  final calc = calculationTools.singleWhere((t) => t.name == 'calculate');
  final eval = GugaExprEvaluator(stateValues: const {}, computedDefs: const {});
  test('计算工具说明与二元运算实际行为一致', () async {
    final info = calc.schema['function']['description'] as String;
    expect(info, contains('sub、div、pow、mod 只接收两个参数'));
    final nested = op('sub', [
      op('add', [7, 4, 9]),
      op('add', [3, 1, 2, 1]),
    ]);
    expect(jsonDecode(await calc.execute({'expr': nested}))['value'], 13);
    final invalid = await calc.execute({
      'expr': op('sub', [7, 4, 1]),
    });
    expect(jsonDecode(invalid)['error'], contains('sub 参数个数错误'));
  });
  test('计算工具接受多参连加连乘，其余错误说明原因', () async {
    Future<Map> run(Object? expr) async =>
        jsonDecode(await calc.execute({'expr': expr})) as Map;
    final pi = op('pi', []);
    // 4.7 kΩ 与 0.22 μF 的截止频率。模型会把分母写成一次四参乘法。
    final cutoff = await run(
      op('div', [
        1,
        op('mul', [2, pi, 4700, 0.00000022]),
      ]),
    );
    expect(cutoff['value'], closeTo(153.92, 0.01));
    expect((await run(op('add', [1, 2, 3, 4, 5])))['value'], 15);
    expect(
      (await run(op('mul', [for (var i = 0; i < 32; i++) 2])))['value'],
      math.pow(2, 32),
    );
    for (final (expr, reason) in [
      (op('sub', [3, 2, 1]), 'sub 参数个数错误'),
      (op('mul', [2]), 'mul 参数个数错误'),
      (op('add', [for (var i = 0; i < 33; i++) 1]), '参数列表长度非法'),
      (
        {
          ...op('mul', [1, 2, 3]),
          'note': 'x',
        },
        '非法表达式操作符结构',
      ),
      (op('div', [1, 0]), '除零'),
      ('1/2', '请提供 expr 表达式'),
    ]) {
      expect('${await run(expr)}', contains(reason), reason: '$expr');
    }
  });

  test('计算工具与图解数学操作遵循相同弧度、自然对数和参数契约', () async {
    final pi = op('pi', []);
    for (final (expr, expected) in [
      (pi, math.pi),
      (
        op('sin', [
          op('div', [pi, 2]),
        ]),
        1,
      ),
      (op('cos', [pi]), -1),
      (
        op('tan', [
          op('div', [pi, 4]),
        ]),
        1,
      ),
      (op('exp', [0]), 1),
      (op('log', [math.e]), 1),
      (
        op('log', [
          op('exp', [-2.5]),
        ]),
        -2.5,
      ),
    ]) {
      validateGugaExpr(expr, knownIdentifiers: {});
      expect(eval.evaluate(expr), closeTo(expected, 1e-12));
      expect(
        jsonDecode(await calc.execute({'expr': expr}))['value'],
        closeTo(expected, 1e-12),
      );
    }
    for (final expr in [
      op('pi', [1]),
      op('log', [0]),
      op('log', [-1]),
      op('exp', [1000]),
      op('tan', [
        op('div', [pi, 2]),
      ]),
      op('cos', []),
      op('sin', [1, 2]),
    ]) {
      expect(
        () => eval.evaluate(expr),
        throwsA(isA<GugaUiProtocolException>()),
      );
      expect(jsonDecode(await calc.execute({'expr': expr})), contains('error'));
    }
    expect(
      () => validateGugaExpr(
        op('if', [false, op('log', []), 1]),
        knownIdentifiers: {},
      ),
      throwsA(isA<GugaUiProtocolException>()),
    );
  });

  test('大指数保留纯计算结果，曲线与读数超出可显示范围时安全降级', () async {
    final expr = op('exp', [700]);
    final value = math.exp(700);
    expect(eval.evaluate(expr), value);
    expect(jsonDecode(await calc.execute({'expr': expr}))['value'], value);
    expect(formatGugaNumber(value, digits: 6), value.toStringAsExponential(6));
    for (final node in <Map<String, dynamic>>[
      {
        'type': 'function_plot',
        'x': [-1, 1],
        'fns': [
          {'y': expr},
        ],
      },
      {'type': 'metric', 'label': '数值', 'value': expr, 'digits': 6},
    ]) {
      final raw = expandInlineFigure({
        'kind': 'compose',
        'children': [node],
      }, basic: true);
      final doc = parseGugaUiJsonl(raw);
      expect(
        () => validateUiRuntime(doc),
        throwsA(isA<GugaUiProtocolException>()),
      );
    }
  });
}
