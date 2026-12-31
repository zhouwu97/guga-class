import 'dart:convert';
import 'dart:math' as math;

import 'agent_runtime.dart';
import 'generative_ui/expression.dart';
import 'generative_ui/lookup.dart';
import 'generative_ui/protocol.dart';
import 'session.dart' show Data;

/// 与交互图解共用同一套受限表达式和查找轨迹。没有脚本解释器。
final calculationTools = calculationsFor();

/// 模型常把连加、连乘写成一次多参调用。受限表达式只收两参，这里对半折成嵌套，
/// 层数按对数增长，其余参数个数错误仍由校验报出。
Object? _pairwise(Object? node, [int depth = 0]) {
  if (node is! Map || node['args'] is! List || depth > GugaUiLimits.maxDepth) {
    return node;
  }
  final args = [for (final a in node['args']) _pairwise(a, depth + 1)];
  final op = node['op'];
  if (op != 'add' && op != 'mul' ||
      node.length != 2 ||
      args.length < 3 ||
      args.length > GugaUiLimits.maxOpArgs) {
    return {...node.cast<String, dynamic>(), 'args': args};
  }
  Object? join(List<Object?> list) => list.length == 1
      ? list.single
      : <String, dynamic>{
          'op': op,
          'args': [
            join(list.sublist(0, list.length ~/ 2)),
            join(list.sublist(list.length ~/ 2)),
          ],
        };
  return join(args);
}

// 练习与计算工具共用校验和求值，避免两处允许的运算或边界不同。
num? calculateExpression(Object? expression) {
  final expr = _pairwise(expression);
  if (expr is! Data) return null;
  validateGugaExpr(expr, knownIdentifiers: const {});
  final result = GugaExprEvaluator(
    stateValues: const {},
    computedDefs: const {},
  ).evaluate(expr);
  return isFiniteNumber(result) ? result as num : null;
}

List<AgentTool> calculationsFor([void Function(String)? onLookup]) => [
  AgentTool(
    toolSchema(
      'calculate',
      '计算数值表达式。expr 是 {"op":"add","args":[1,2]} 形式的对象，支持嵌套 add/sub/mul/div/pow/mod/sqrt/abs/min/max/sum/mean/median。'
          'sub、div、pow、mod 只接收两个参数。连减可将后续项先用 add 求和，再从首项扣除。$gugaMathOps',
      {
        'expr': {'type': 'object'},
      },
    ),
    '计算表达式',
    (args) {
      if (args.length != 1 || args['expr'] is! Data) {
        return toolError('请提供 expr 表达式');
      }
      try {
        final result = calculateExpression(args['expr']);
        if (result != null) return jsonEncode({'value': result});
      } on GugaUiProtocolException catch (e) {
        final why = String.fromCharCodes(e.message.runes.take(80));
        return toolError('$why。请检查运算符、参数和数值范围');
      }
      return toolError('表达式必须返回有限数值');
    },
  ),
  AgentTool(
    toolSchema('describe_numbers', '计算 1–256 个数的总和、均值、中位数、极值与总体标准差。', {
      'values': {
        'type': 'array',
        'minItems': 1,
        'maxItems': 256,
        'items': {'type': 'number'},
      },
    }),
    '统计数值',
    (args) {
      final list = args['values'];
      if (args.length != 1 ||
          list is! List ||
          list.isEmpty ||
          list.length > 256 ||
          list.any((v) => v is! num || !v.isFinite || v.abs() > 1e12)) {
        return toolError('请提供 1–256 个绝对值不超过 10^12 的有限数值');
      }
      final values = list.cast<num>().toList()..sort();
      final n = values.length;
      final sum = values.fold<double>(0, (s, x) => s + x);
      final mean = sum / n;
      final variance =
          values.fold<double>(0, (s, x) => s + (x - mean) * (x - mean)) / n;
      return jsonEncode({
        'count': n,
        'sum': sum,
        'mean': mean,
        'min': values.first,
        'max': values.last,
        'median': (values[(n - 1) ~/ 2] + values[n ~/ 2]) / 2,
        'populationStdDev': math.sqrt(variance),
      });
    },
  ),
  AgentTool(
    toolSchema(
      'lookup_trace',
      '本机逐步执行二分或顺序查找，按约定返回下标，未命中返回 -1。按原始输入和返回的步骤解释，不改数据。二分要求升序，indexFrom 默认 0。',
      {
        'items': {
          'type': 'array',
          'minItems': 1,
          'maxItems': 16,
          'items': {'type': 'integer'},
        },
        'method': {
          'type': 'string',
          'enum': ['binary', 'linear'],
        },
        'target': {'type': 'integer'},
        'indexFrom': {
          'type': 'integer',
          'enum': [0, 1],
        },
      },
      optional: {'indexFrom'},
    ),
    '验证查找步骤',
    (args) {
      final target = args['target'];
      if (args.keys.any(
            (k) =>
                !const {'items', 'method', 'target', 'indexFrom'}.contains(k),
          ) ||
          target is! int ||
          target.abs() > lookupLimit) {
        return toolError('请提供合法查找参数');
      }
      try {
        final items = lookupValues(args['items'], args['method']);
        final binary = args['method'] == 'binary';
        final indexFrom = lookupIndexFrom(args);
        final input = {
          'items': items,
          'method': args['method'],
          'target': target,
          'indexFrom': indexFrom,
        };
        final frames = lookupTrace(
          items,
          target,
          binary: binary,
          indexFrom: indexFrom,
        );
        onLookup?.call(jsonEncode(input));
        return jsonEncode({
          'indexFrom': indexFrom,
          'index': frames.last.hit ? frames.last.current + indexFrom : -1,
          'steps': [
            for (final f in frames)
              {
                'left': f.left + indexFrom,
                'right': f.right + indexFrom,
                'index': f.empty ? -1 : f.current + indexFrom,
                'hit': f.hit,
              },
          ],
          'input': input,
        });
      } on GugaUiProtocolException catch (e) {
        return toolError(e.message);
      }
    },
  ),
];
