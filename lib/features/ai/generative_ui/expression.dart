import 'dart:math' as math;

import 'protocol.dart';
import 'schema.dart';

part 'vector.dart';

/// 沿派生变量检查依赖，供代码高亮质检和步进器的读屏说明共用。
bool gugaUsesState(
  Object? expression,
  Set<String> bindings,
  Map<String, Object?> computed,
) {
  final visited = <String>{};
  bool uses(Object? value) {
    if (value is List) return value.any(uses);
    if (value is! Map) return false;
    final ref = value['ref'];
    if (ref is String) {
      return bindings.contains(ref) ||
          (visited.add(ref) && uses(computed[ref]));
    }
    return uses(value['args']);
  }

  return uses(expression);
}

const gugaMathOps =
    'sin/cos/tan 用弧度，log 为自然对数且真数为正，exp 为自然指数，均为一参。pi 的 args 为 []。asin/acos/atan 一参，atan2(y,x) 返回弧度。dot 的参数依次为两个等长向量的全部数字。matrixAt(零基行,零基列,列数,按行排列的值…)。';

const Set<String> allowedGugaOps = {
  'at',
  'dot',
  'matrixAt',
  'asin',
  'acos',
  'atan',
  'atan2',
  'abs',
  'sqrt',
  'pi',
  'sin',
  'cos',
  'tan',
  'log',
  'exp',
  'pow',
  'mod',
  'floor',
  'ceil',
  'add',
  'sub',
  'mul',
  'div',
  'eq',
  'lt',
  'lte',
  'gt',
  'gte',
  'and',
  'or',
  'not',
  'if',
  'round',
  'min',
  'max',
  'clamp',
  'sum',
  'mean',
  'median',
};

/// 跨语言统一展示舍入规则：运算阶段始终保留原始双精度浮点数，仅在展示时做四舍五入（远离零半入）。
String formatGugaNumber(double value, {int digits = 1}) {
  if (!value.isFinite) {
    throw const GugaUiProtocolException('非有限数值无法格式化');
  }
  final d = digits.clamp(0, 6);
  // 过大的值乘小数倍率后可能溢出，或在转整数时饱和成错误的读数。
  if (value.abs() > _displayLimit) {
    return value.toStringAsExponential(math.max(3, d));
  }
  if (d == 0) {
    final rounded = value >= 0
        ? (value + 0.5 + 1e-12).floor()
        : (value - 0.5 - 1e-12).ceil();
    return rounded == 0 ? '0' : '$rounded';
  }
  final factor = math.pow(10, d).toDouble();
  final scaled = value * factor;
  final roundedInt = scaled >= 0
      ? (scaled + 0.5 + 1e-12).floor()
      : (scaled - 0.5 - 1e-12).ceil();
  final sign = roundedInt < 0 ? '-' : '';
  final absInt = roundedInt.abs();
  final div = factor.round();
  final whole = absInt ~/ div;
  final frac = (absInt % div).toString().padLeft(d, '0');
  return '$sign$whole.$frac';
}

/// 同一读数在卡片和历史图解中使用相同精度。只格式化显示值，计算保留原值。
String formatGugaMetric(num value, {int? digits, bool trimZeros = false}) {
  final number = value.toDouble();
  if (digits != null && !trimZeros) {
    return formatGugaNumber(number, digits: digits);
  }
  if (number.abs() <= _displayLimit &&
      (number - number.roundToDouble()).abs() < 1e-9) {
    return '${number.round()}';
  }
  final text = formatGugaNumber(number, digits: digits ?? 4);
  final point = text.indexOf('.');
  if (point < 0 || text.contains('e')) return text;
  var end = text.length;
  while (end > point && text.codeUnitAt(end - 1) == 48) {
    end--;
  }
  return text.substring(0, end == point + 1 ? point : end);
}

/// 静态校验受限表达式 AST 结构与深度（拒绝未知操作符、非法引用、超深嵌套）。
void validateGugaExpr(
  Object? expr, {
  required Set<String> knownIdentifiers,
  int depth = 0,
}) {
  if (depth > GugaUiLimits.maxDepth) {
    throw const GugaUiProtocolException('表达式嵌套深度超过上限（24）');
  }
  if (isValidGugaScalar(expr)) return;
  if (expr is! Map) {
    throw const GugaUiProtocolException('非法表达式节点');
  }
  if (expr.containsKey('ref')) {
    if (expr.length != 1 || !isSafeGugaId(expr['ref'])) {
      throw const GugaUiProtocolException('非法变量引用格式');
    }
    final key = expr['ref'] as String;
    if (!knownIdentifiers.contains(key)) {
      throw GugaUiProtocolException('引用了未声明的状态或计算变量：$key');
    }
    return;
  }
  if (expr.length != 2 ||
      !expr.containsKey('op') ||
      !expr.containsKey('args')) {
    throw const GugaUiProtocolException('非法表达式操作符结构');
  }
  final op = expr['op'];
  final args = expr['args'];
  if (op is! String || !allowedGugaOps.contains(op)) {
    throw GugaUiProtocolException('不支持的表达式操作符：$op');
  }
  if (args is! List ||
      (args.isEmpty && op != 'pi') ||
      args.length > GugaUiLimits.maxOpArgs) {
    throw const GugaUiProtocolException('表达式参数列表长度非法');
  }
  // 静态检查所有分支，即使运行时短路也不能藏有非法参数个数。
  final validArity = switch (op) {
    'pi' => args.isEmpty,
    'at' => args.length >= 2,
    'matrixAt' => args.length >= 4,
    'dot' => args.length >= 2 && args.length.isEven,
    'asin' || 'acos' || 'atan' => args.length == 1,
    'min' || 'max' || 'sum' || 'mean' || 'median' => true,
    'abs' ||
    'sin' ||
    'cos' ||
    'tan' ||
    'log' ||
    'exp' ||
    'sqrt' ||
    'round' ||
    'not' ||
    'floor' ||
    'ceil' => args.length == 1,
    'if' || 'clamp' => args.length == 3,
    _ => args.length == 2,
  };
  if (!validArity) {
    throw GugaUiProtocolException('操作符 $op 参数个数错误', code: 'arity');
  }
  for (final arg in args) {
    validateGugaExpr(arg, knownIdentifiers: knownIdentifiers, depth: depth + 1);
  }
}

class _EvalBudget {
  _EvalBudget(this.left);
  int left;
}

/// 受限表达式安全求值器：
/// - 无 eval、无任意代码执行、无文件/网络/反射能力；
/// - `if` / `and` / `or` 短路求值；
/// - 检测除零、NaN/Infinity、循环依赖、深度上限（24）和步数上限（4096）。
class GugaExprEvaluator {
  GugaExprEvaluator({required this.stateValues, required this.computedDefs});

  final Map<String, Object> stateValues;
  final Map<String, Object?> computedDefs;

  Object evaluate(Object? expr, {Map<String, Object>? cache}) {
    final c = cache ?? <String, Object>{};
    final active = <String>{};
    final budget = _EvalBudget(GugaUiLimits.maxEvalSteps);
    return _eval(expr, c, active, budget, 0);
  }

  Map<String, Object> evaluateAll() {
    final cache = <String, Object>{};
    final budget = _EvalBudget(GugaUiLimits.maxEvalSteps);
    final out = <String, Object>{...stateValues};
    for (final k in computedDefs.keys) {
      out[k] = _eval({'ref': k}, cache, <String>{}, budget, 0);
    }
    return out;
  }

  Object _eval(
    Object? expr,
    Map<String, Object> cache,
    Set<String> active,
    _EvalBudget budget,
    int depth,
  ) {
    if (--budget.left < 0 || depth > GugaUiLimits.maxDepth) {
      throw const GugaUiProtocolException('表达式求值超出步数或深度上限');
    }
    if (isValidGugaScalar(expr)) {
      if (expr is num) return expr.toDouble();
      return expr!;
    }
    if (expr is! Map) {
      throw const GugaUiProtocolException('非法表达式类型');
    }

    Object ev(Object? sub) => _eval(sub, cache, active, budget, depth + 1);

    if (expr.containsKey('ref')) {
      final k = expr['ref'];
      if (expr.length != 1 || !isSafeGugaId(k)) {
        throw const GugaUiProtocolException('非法变量引用');
      }
      final key = k as String;
      if (stateValues.containsKey(key)) {
        final v = stateValues[key]!;
        return v is num ? v.toDouble() : v;
      }
      if (cache.containsKey(key)) return cache[key]!;
      if (!computedDefs.containsKey(key)) {
        throw GugaUiProtocolException('未知变量引用：$key');
      }
      if (!active.add(key)) {
        throw GugaUiProtocolException('检测到计算变量循环依赖：$key');
      }
      final value = ev(computedDefs[key]);
      active.remove(key);
      cache[key] = value;
      return value;
    }

    if (expr.length != 2 ||
        expr['op'] is! String ||
        expr['args'] is! List ||
        (expr['args'] as List).length > GugaUiLimits.maxOpArgs) {
      throw const GugaUiProtocolException('非法操作符节点');
    }

    final op = expr['op'] as String;
    final args = expr['args'] as List;

    void arity(int n) {
      if (args.length != n) {
        throw GugaUiProtocolException('操作符 $op 参数个数错误：需要 $n，收到 ${args.length}');
      }
    }

    double numArg(Object? raw) {
      final v = ev(raw);
      if (v is! num || !v.isFinite) {
        throw GugaUiProtocolException('操作符 $op 需要有限数字');
      }
      return v.toDouble();
    }

    bool boolArg(Object? raw) {
      final v = ev(raw);
      if (v is! bool) {
        throw GugaUiProtocolException('操作符 $op 需要布尔值');
      }
      return v;
    }

    List<double> numList() => [for (final x in args) numArg(x)];

    Object result;
    switch (op) {
      case 'pi':
        arity(0);
        result = math.pi;
      case 'sin':
      case 'cos':
      case 'tan':
      case 'log':
      case 'exp':
        arity(1);
        final x = numArg(args.first);
        if (op == 'log' && x <= 0) {
          throw const GugaUiProtocolException('对数的真数必须为正');
        }
        if (op == 'tan' && math.cos(x).abs() < 1e-12) {
          throw const GugaUiProtocolException('正切在此位置无法可靠求值');
        }
        result = switch (op) {
          'sin' => math.sin(x),
          'cos' => math.cos(x),
          'tan' => math.tan(x),
          'log' => math.log(x),
          _ => math.exp(x),
        };
      case 'abs':
        arity(1);
        result = numArg(args.first).abs();
      case 'floor':
        arity(1);
        result = numArg(args.first).floorToDouble();
      case 'ceil':
        arity(1);
        result = numArg(args.first).ceilToDouble();
      case 'sqrt':
        arity(1);
        final x = numArg(args.first);
        if (x < 0) throw const GugaUiProtocolException('负数不能开平方');
        result = math.sqrt(x);
      case 'pow':
        arity(2);
        result = math.pow(numArg(args.first), numArg(args.last));
      case 'mod':
        arity(2);
        final divisor = numArg(args.last);
        if (divisor == 0) throw const GugaUiProtocolException('取模除数不能为零');
        result = numArg(args.first) % divisor;
      case 'asin':
      case 'acos':
      case 'atan':
        arity(1);
        final x = numArg(args.first);
        result = switch (op) {
          'asin' => math.asin(x),
          'acos' => math.acos(x),
          _ => math.atan(x),
        };
      case 'atan2':
        arity(2);
        final y = numArg(args.first), x = numArg(args.last);
        if (y == 0 && x == 0) throw const GugaUiProtocolException('零向量没有方向');
        result = math.atan2(y, x);
      case 'dot':
        if (args.isEmpty || args.length.isOdd) {
          throw const GugaUiProtocolException('点积需要等长向量');
        }
        final n = args.length ~/ 2;
        var sum = 0.0;
        for (var i = 0; i < n; i++) {
          sum += numArg(args[i]) * numArg(args[i + n]);
        }
        result = sum;
      case 'matrixAt':
        if (args.length < 4) throw const GugaUiProtocolException('矩阵参数不足');
        final row = numArg(args[0]),
            col = numArg(args[1]),
            width = numArg(args[2]);
        final size = args.length - 3;
        if (width < 1 ||
            width > size ||
            width != width.truncate() ||
            size % width != 0 ||
            col < 0 ||
            col >= width ||
            col != col.truncate() ||
            row < 0 ||
            row >= size / width ||
            row != row.truncate()) {
          throw const GugaUiProtocolException('矩阵维度或下标越界');
        }
        result = ev(args[3 + (row * width + col).toInt()]);
      case 'at':
        if (args.length < 2) {
          throw const GugaUiProtocolException('at 需要索引与候选值');
        }
        final index = numArg(args.first);
        if (index < 0 ||
            index >= args.length - 1 ||
            index != index.truncate()) {
          throw const GugaUiProtocolException('at 索引必须是范围内的整数');
        }
        result = ev(args[1 + index.toInt()]);
      case 'if':
        arity(3);
        result = ev(boolArg(args[0]) ? args[1] : args[2]);
      case 'and':
        arity(2);
        result = boolArg(args[0]) && boolArg(args[1]);
      case 'or':
        arity(2);
        result = boolArg(args[0]) || boolArg(args[1]);
      case 'not':
        arity(1);
        result = !boolArg(args[0]);
      case 'eq':
        arity(2);
        final left = ev(args[0]);
        final right = ev(args[1]);
        if (left is num && right is num) {
          result = (left.toDouble() - right.toDouble()).abs() < 1e-12;
        } else {
          result = left == right;
        }
      case 'add':
        arity(2);
        result = numArg(args[0]) + numArg(args[1]);
      case 'sub':
        arity(2);
        result = numArg(args[0]) - numArg(args[1]);
      case 'mul':
        arity(2);
        result = numArg(args[0]) * numArg(args[1]);
      case 'div':
        arity(2);
        final x = numArg(args[0]);
        final y = numArg(args[1]);
        if (y == 0) {
          throw const GugaUiProtocolException('表达式出现除零错误');
        }
        result = x / y;
      case 'lt':
        arity(2);
        result = numArg(args[0]) < numArg(args[1]);
      case 'lte':
        arity(2);
        result = numArg(args[0]) <= numArg(args[1]);
      case 'gt':
        arity(2);
        result = numArg(args[0]) > numArg(args[1]);
      case 'gte':
        arity(2);
        result = numArg(args[0]) >= numArg(args[1]);
      case 'round':
        arity(1);
        final v = numArg(args[0]);
        result = (v >= 0 ? (v + 0.5).floor() : (v - 0.5).ceil()).toDouble();
      case 'clamp':
        arity(3);
        final x = numArg(args[0]);
        final lo = numArg(args[1]);
        final hi = numArg(args[2]);
        if (lo > hi) {
          throw const GugaUiProtocolException('clamp 上下限无效');
        }
        result = math.min(hi, math.max(lo, x));
      case 'min':
        if (args.isEmpty) throw const GugaUiProtocolException('min 参数不能为空');
        final list = numList();
        result = list.reduce(math.min);
      case 'max':
        if (args.isEmpty) throw const GugaUiProtocolException('max 参数不能为空');
        final list = numList();
        result = list.reduce(math.max);
      case 'median':
        if (args.isEmpty) throw const GugaUiProtocolException('median 参数不能为空');
        final list = numList()..sort();
        final mid = list.length ~/ 2;
        result = list.length.isOdd
            ? list[mid]
            : (list[mid - 1] + list[mid]) / 2;
      case 'mean':
      case 'sum':
        if (args.isEmpty) throw GugaUiProtocolException('$op 参数不能为空');
        final list = numList();
        final total = list.fold<double>(0.0, (a, b) => a + b);
        result = op == 'mean' ? total / list.length : total;
      default:
        throw GugaUiProtocolException('未知表达式操作符：$op');
    }

    if (!isValidGugaScalar(result)) {
      throw const GugaUiProtocolException('表达式求值结果为非有限数或超长字符串');
    }
    return result;
  }
}

void validateBarRanges(GugaUiDocument doc, GugaExprEvaluator evaluator) {
  for (final node in doc.nodes.values) {
    if (node.type != 'bar_chart' || node.isDegraded) continue;
    final props = node.props;
    final max = props.containsKey('max')
        ? evaluator.evaluate(props['max'])
        : null;
    if (max != null && (max is! num || !max.isFinite || max <= 0)) {
      throw GugaUiProtocolException(
        'max 必须为正数',
        code: 'range',
        nodeId: node.id,
      );
    }
    for (final entry in props['series'] as List) {
      final n = evaluator.evaluate(entry['value']);
      if (n is! num || !n.isFinite || n < 0 || (max is num && n > max)) {
        throw GugaUiProtocolException(
          '柱状图数据超出量程',
          code: 'range',
          nodeId: node.id,
        );
      }
    }
  }
}

// 绘图采样和读数最多放大 10^6 后取整，范围限制不影响独立算术。
const double _displayLimit = 1e12;

/// 所有可见表达式均须在提交新状态之前成功求值。
List<Object?> evaluateDisplayValues(
  GugaUiDocument doc,
  GugaExprEvaluator evaluator,
) {
  final out = <Object?>[];
  for (final node in doc.nodes.values) {
    if (node.isDegraded) continue;
    final p = node.props;
    switch (node.type) {
      case 'text':
      case 'callout':
        out.add(evaluator.evaluate(p['value']));
      case 'metric':
        final v = evaluator.evaluate(p['value']);
        if (v is num && (!v.isFinite || v.abs() > _displayLimit)) {
          throw GugaUiProtocolException(
            'metric 计算结果超出显示范围',
            code: 'runtime',
            nodeId: node.id,
          );
        }
        out.add(v);
      case 'progress':
        final v = evaluator.evaluate(p['value']);
        if (v is! num || !v.isFinite) {
          throw GugaUiProtocolException(
            'progress 值非法',
            code: 'runtime',
            nodeId: node.id,
          );
        }
        out.add(v);
        if (p.containsKey('max')) {
          final mx = evaluator.evaluate(p['max']);
          if (mx is! num || !mx.isFinite || mx < 0) {
            throw GugaUiProtocolException(
              'progress max 非法',
              code: 'runtime',
              nodeId: node.id,
            );
          }
          out.add(mx);
        }
      case 'table':
        for (final row in p['rows'] as List) {
          for (final cell in row as List) {
            out.add(evaluator.evaluate(cell));
          }
        }
      case 'donut_chart':
        final c = evaluator.evaluate(p['center']);
        if (c is! num || !c.isFinite) {
          throw GugaUiProtocolException(
            'donut_chart 中心值非法',
            code: 'runtime',
            nodeId: node.id,
          );
        }
        out.add(c);
        for (final s in p['series'] as List) {
          final v = evaluator.evaluate((s as Map)['value']);
          if (v is! num || !v.isFinite || v < 0) {
            throw GugaUiProtocolException(
              'donut_chart 系列值非法',
              code: 'runtime',
              nodeId: node.id,
            );
          }
          out.add(v);
        }
      case 'bar_chart':
        for (final s in p['series'] as List) {
          out.add(evaluator.evaluate((s as Map)['value']));
        }
      case 'line_chart':
        for (final pt in p['points'] as List) {
          final v = evaluator.evaluate((pt as Map)['value']);
          if (v is! num || !v.isFinite) {
            throw GugaUiProtocolException(
              'line_chart 点位值非法',
              code: 'runtime',
              nodeId: node.id,
            );
          }
          out.add(v);
        }
      case 'code':
        final source = p['source'] as String;
        final lineCount = '\n'.allMatches(source.trimRight()).length + 1;
        for (final expr in (p['highlight'] as List?) ?? const []) {
          final line = evaluator.evaluate(expr);
          if (line is! num ||
              !line.isFinite ||
              line != line.truncate() ||
              line < 1 ||
              line > lineCount) {
            throw GugaUiProtocolException(
              'code 高亮行号必须在 1–$lineCount 之间',
              code: 'runtime',
              nodeId: node.id,
            );
          }
          out.add(line);
        }
      case 'cells':
        final items = p['items'] as List;
        for (final e in items) {
          out.add(evaluator.evaluate(e));
        }
        for (final e in (p['states'] as List?) ?? const []) {
          final s = evaluator.evaluate(e);
          if (s is! String || !gugaCellStates.contains(s)) {
            throw GugaUiProtocolException(
              'cells 状态必须是 ${gugaCellStates.join(",")} 之一',
              code: 'runtime',
              nodeId: node.id,
            );
          }
          out.add(s);
        }
        for (final e in (p['captions'] as List?) ?? const []) {
          out.add(evaluator.evaluate(e));
        }
        for (final a in (p['arcs'] as List?) ?? const []) {
          for (final key in const ['from', 'to']) {
            final i = evaluator.evaluate((a as Map)[key]);
            if (i is! num || i != i.truncate() || i < 0 || i >= items.length) {
              throw GugaUiProtocolException(
                'cells 弧线下标必须是 0–${items.length - 1} 的整数',
                code: 'runtime',
                nodeId: node.id,
              );
            }
            out.add(i);
          }
        }
        void index(Object? expr, String what, int lo, int hi) {
          final i = evaluator.evaluate(expr);
          if (i is! num || i != i.truncate() || i < lo || i > hi) {
            throw GugaUiProtocolException(
              'cells $what 必须是 $lo 到 $hi 的整数',
              code: 'runtime',
              nodeId: node.id,
            );
          }
          out.add(i);
        }

        for (final m in (p['marks'] as List?) ?? const []) {
          index((m as Map)['at'], '标记位置', -1, items.length - 1);
        }
        if (p['range'] case final Map r) {
          // 空区间可从右侧越过末项，或在左侧退到首项之前。
          index(r['from'], '区间起点', 0, items.length);
          index(r['to'], '区间终点', -1, items.length - 1);
        }
      case 'math':
        final vars = (p['vars'] as Map?) ?? const {};
        for (final e in vars.entries) {
          final v = evaluator.evaluate(e.value);
          if (v is num && !v.isFinite) {
            throw GugaUiProtocolException(
              'math 变量 ${e.key} 非法',
              code: 'runtime',
              nodeId: node.id,
            );
          }
          out.add(v);
        }
      case 'function_plot':
        final base = evaluator.evaluateAll();
        final xr = (p['x'] as List).cast<num>();
        double finite(Object? expr, String what) {
          final v = evaluator.evaluate(expr);
          if (v is! num || !v.isFinite) {
            throw GugaUiProtocolException(
              'function_plot $what 必须是有限数值',
              code: 'runtime',
              nodeId: node.id,
            );
          }
          return v.toDouble();
        }

        for (final f in p['fns'] as List) {
          var drawable = 0;
          for (var i = 0; i <= 8; i++) {
            final x = xr[0] + (xr[1] - xr[0]) * i / 8;
            final y = gugaSampleFn((f as Map)['y'], base, x.toDouble());
            if (y != null) drawable++;
            out.add(y == null ? null : (y * 1e6).round() / 1e6);
          }
          if (drawable == 0) {
            throw GugaUiProtocolException(
              'function_plot 曲线在 x 范围内没有可画的点',
              code: 'runtime',
              nodeId: node.id,
            );
          }
        }
        for (final pt in (p['points'] as List?) ?? const []) {
          out.add(finite((pt as Map)['x'], '标注点 x'));
          if (pt.containsKey('y')) out.add(finite(pt['y'], '标注点 y'));
        }
        for (final g in (p['guides'] as List?) ?? const []) {
          out.add(finite((g as Map)['x'] ?? g['y'], '辅助线'));
        }
      case 'vector':
        final scene = resolveGugaVector(p, evaluator.evaluateAll());
        out.add(scene.displayValues);
      case 'geometry':
        for (final e in (p['points'] as Map).entries) {
          for (final c in e.value as List) {
            final v = evaluator.evaluate(c);
            if (v is! num || !v.isFinite || v.abs() > 1e6) {
              throw GugaUiProtocolException(
                'geometry 点 ${e.key} 的坐标必须是有限数值',
                code: 'runtime',
                nodeId: node.id,
              );
            }
            out.add(v);
          }
        }
        final base = evaluator.evaluateAll();
        final texts = [
          for (final sh in p['shapes'] as List)
            if ((sh as Map)['label'] is String) sh['label'] as String,
          for (final l in (p['labels'] as List?) ?? const [])
            (l as Map)['text'] as String,
        ];
        for (final t in texts) {
          out.add(gugaFillText(t, base));
        }
      case 'matrix':
        final values = p['values'] as List;
        for (final row in values) {
          for (final expr in row as List) {
            final value = evaluator.evaluate(expr);
            if (value is num && !value.isFinite) {
              throw GugaUiProtocolException(
                'matrix 单元格计算结果非法',
                code: 'runtime',
                nodeId: node.id,
              );
            }
            out.add(value);
          }
        }
        for (final mark in (p['marks'] as List?) ?? const []) {
          final row = evaluator.evaluate((mark as Map)['row']);
          final column = evaluator.evaluate(mark['column']);
          if (row is! num ||
              column is! num ||
              !row.isFinite ||
              !column.isFinite ||
              row != row.truncate() ||
              column != column.truncate() ||
              row < 0 ||
              row >= values.length ||
              column < 0 ||
              column >= (values.first as List).length) {
            throw GugaUiProtocolException(
              'matrix 标记索引超出范围',
              code: 'runtime',
              nodeId: node.id,
            );
          }
          out
            ..add(row)
            ..add(column);
        }
      case 'graph':
        final byId = {
          for (final vertex in p['nodes'] as List)
            (vertex as Map)['id'] as String: vertex,
        };
        for (final edge in (p['edges'] as List?) ?? const []) {
          final from = byId[(edge as Map)['from']] as Map;
          final to = byId[edge['to']] as Map;
          final length = math.sqrt(
            math.pow((from['x'] as num) - (to['x'] as num), 2) +
                math.pow((from['y'] as num) - (to['y'] as num), 2),
          );
          if (!length.isFinite || length < 0.025) {
            throw GugaUiProtocolException(
              'graph 的边端点重合，无法安全绘制',
              code: 'runtime',
              nodeId: node.id,
            );
          }
        }
        for (final vertex in p['nodes'] as List) {
          final state = (vertex as Map)['state'];
          if (state != null) {
            final value = evaluator.evaluate(state);
            if (value is! String || !gugaCellStates.contains(value)) {
              throw GugaUiProtocolException(
                'graph 顶点状态非法',
                code: 'runtime',
                nodeId: node.id,
              );
            }
            out.add(value);
          }
        }
      case 'diagram':
        final count = evaluator.evaluate(p['count']);
        if (count is! num ||
            count != count.truncate() ||
            count < 1 ||
            count > 12) {
          throw GugaUiProtocolException(
            'diagram count 必须是 1–12 的整数',
            code: 'runtime',
            nodeId: node.id,
          );
        }
        out.add(count);
        void index(Object? expr, String what) {
          final i = evaluator.evaluate(expr);
          if (i is! num || i != i.truncate() || i < 0 || i > count) {
            throw GugaUiProtocolException(
              'diagram $what 必须是 0–${count.toInt()} 的整数',
              code: 'runtime',
              nodeId: node.id,
            );
          }
          out.add(i);
        }

        if (p.containsKey('cur')) index(p['cur'], 'cur');
        final values = (p['values'] as List?) ?? const [];
        if (values.isNotEmpty && values.length != count + 1) {
          throw GugaUiProtocolException(
            'diagram values 需要 count+1 项',
            code: 'runtime',
            nodeId: node.id,
          );
        }
        for (final e in values) {
          out.add(evaluator.evaluate(e));
        }
        for (final a in (p['arrows'] as List?) ?? const []) {
          index((a as Map)['from'], 'arrows.from');
          index(a['to'], 'arrows.to');
        }
    }
  }
  return out;
}

/// 在状态与计算值快照 [base] 上求数值；给了 [x] 时把它作为自变量 x（覆盖同名状态）。
/// 除零、开方负数等求值失败或结果非有限数时返回 null，绘图时据此断线。
double? gugaSampleFn(Object? expr, Map<String, Object> base, [double? x]) {
  try {
    final v = GugaExprEvaluator(
      stateValues: x == null ? base : {...base, 'x': x},
      computedDefs: const {},
    ).evaluate(expr);
    return v is num && v.isFinite && v.abs() <= _displayLimit
        ? v.toDouble()
        : null;
  } catch (_) {
    return null;
  }
}

/// 把文字里的 `<<name>>`（可带 `:color`）替换为快照中的当前值，数字最多两位小数。
String gugaFillText(String text, Map<String, Object> base) => text
    .replaceAllMapped(RegExp(r'<<([A-Za-z][A-Za-z0-9_]*)(?::[a-z]+)?>>'), (m) {
      final v = base[m[1]];
      if (v is num) {
        final d = v.toDouble();
        if ((d - d.roundToDouble()).abs() < 1e-9) return '${d.round()}';
        return d
            .toStringAsFixed(2)
            .replaceFirst(RegExp(r'0+$'), '')
            .replaceFirst(RegExp(r'\.$'), '');
      }
      return v == null ? '' : '$v';
    });
