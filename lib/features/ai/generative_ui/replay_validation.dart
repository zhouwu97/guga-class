import 'dart:convert';
import 'expression.dart';
import 'protocol.dart';

const uiFallback = '交互组件生成失败，请尝试简化要求或改用文字说明。';

final _fence = RegExp(
  r'^```guga[-_]ui[ \t]*\r?\n([\s\S]*?)(?:^```[ \t]*\r?$|(?![\s\S]))',
  multiLine: true,
);
final _raw = RegExp(r'^(?:guga[-_]ui\s*)?\{[^\n]*"kind"\s*:\s*"start"');
String? uiBody(String answer) {
  final s = answer.trim();
  final match = _fence.firstMatch(s);
  if (match != null) return match[1]!.trim();
  if (_raw.hasMatch(s)) return s.substring(s.indexOf('{'));
  return null;
}

/// 确定性结构预处理：不放宽任何安全校验，仅在 JSONL 行结构完整时补全缺失的末尾 end 记录。
String deterministicUiPreRepair(String body) {
  var s = body.trim();
  if (_raw.hasMatch(s) && !s.startsWith('{')) {
    s = s.substring(s.indexOf('{')).trim();
  }
  final lines = s
      .split(RegExp(r'\r?\n'))
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  if (lines.length >= 2 &&
      lines.first.startsWith('{') &&
      lines.first.contains('"start"') &&
      lines.every((l) => l.startsWith('{') && l.endsWith('}')) &&
      !lines.any((l) => RegExp(r'"kind"\s*:\s*"end"').hasMatch(l))) {
    lines.add('{"kind":"end"}');
    return lines.join('\n');
  }
  return s;
}

bool _hasDynamicDisplay(GugaUiDocument doc) {
  for (final node in doc.nodes.values) {
    if (node.isDegraded) continue;
    final p = node.props;
    switch (node.type) {
      case 'metric':
      case 'progress':
      case 'donut_chart':
      case 'bar_chart':
      case 'line_chart':
      case 'cells':
      case 'diagram':
      case 'function_plot':
      case 'geometry':
      case 'vector':
      case 'matrix':
      case 'graph':
        return true;
      case 'code':
        if ((p['highlight'] as List?)?.isNotEmpty == true) return true;
      case 'math':
        if ((p['vars'] as Map?)?.isNotEmpty == true) return true;
      case 'text':
      case 'callout':
        if (p['value'] is Map) return true;
      case 'table':
        for (final row in p['rows'] as List) {
          for (final cell in row as List) {
            if (cell is Map) return true;
          }
        }
    }
  }
  return false;
}

bool isInteractiveControl(GugaUiNodeRecord node) =>
    !node.isDegraded &&
    const {
      'slider',
      'stepper',
      'segmented',
      'select',
      'checkbox',
    }.contains(node.type) &&
    node.props['bind'] is String;

/// 运行时验证层：执行初始求值与边界值/典型值扫描，拦截除零、越界和无联动死控件。
void validateUiRuntime(GugaUiDocument doc) {
  final initialVals = <String, Object>{
    for (final e in doc.header.state.entries) e.key: e.value.initial,
  };
  final baseEval = GugaExprEvaluator(
    stateValues: initialVals,
    computedDefs: doc.header.computed,
  );
  baseEval.evaluateAll();
  validateBarRanges(doc, baseEval);
  final baseSnapshot = jsonEncode(evaluateDisplayValues(doc, baseEval));

  final boundStates = <String>{
    for (final node in doc.nodes.values)
      if (isInteractiveControl(node)) node.props['bind'] as String,
  };
  if (boundStates.isEmpty) return;

  // 保持 32 次预算。小状态空间逐一验算，否则先覆盖各变量边界，再交错补测。
  const budget = 32;
  final samples = <String, List<Object>>{};
  var combinations = 1;
  for (final key in boundStates) {
    final def = doc.header.state[key]!;
    final probes = <Object>{};
    switch (def.kind) {
      case GugaStateKind.number:
        final lo = def.min!, hi = def.max!, step = def.step ?? 1.0;
        final count = ((hi - lo) / step).round();
        probes.addAll([lo, hi, lo + (count / 2).round() * step]);
        if (count < budget) {
          for (var i = 1; i < count; i++) {
            probes.add(lo + i * step);
          }
        } else {
          combinations = budget + 1;
        }
      case GugaStateKind.boolean:
        probes.addAll([true, false]);
      case GugaStateKind.string:
        probes.addAll(def.options);
    }
    if (combinations <= budget) combinations *= probes.length;
    samples[key] = probes.toList();
  }
  var anyChanged = false;
  void check(Map<String, Object> values) {
    final ev = GugaExprEvaluator(
      stateValues: values,
      computedDefs: doc.header.computed,
    );
    ev.evaluateAll();
    validateBarRanges(doc, ev);
    if (jsonEncode(evaluateDisplayValues(doc, ev)) != baseSnapshot) {
      anyChanged = true;
    }
  }

  if (combinations <= budget) {
    for (var i = 0; i < combinations; i++) {
      var cursor = i;
      final next = {...initialVals};
      for (final entry in samples.entries) {
        next[entry.key] = entry.value[cursor % entry.value.length];
        cursor ~/= entry.value.length;
      }
      check(next);
    }
  } else {
    var remaining = budget;
    if (samples.length > 1) {
      for (var i = 0; i < 2; i++) {
        check({
          ...initialVals,
          for (final e in samples.entries) e.key: e.value[i % e.value.length],
        });
        remaining--;
      }
    }
    for (var i = 0; i < budget && remaining > 0; i++) {
      for (final entry in samples.entries) {
        if (i >= entry.value.length ||
            entry.value[i] == initialVals[entry.key]) {
          continue;
        }
        check({...initialVals, entry.key: entry.value[i]});
        if (--remaining == 0) break;
      }
    }
  }
  if (_hasDynamicDisplay(doc) && !anyChanged) {
    throw const GugaUiProtocolException('交互控件在边界测试中未联动任何展示结果', code: 'runtime');
  }
}
