part of 'guga_lang.dart';

double? gugaNumber(Object? value, {bool dimension = true}) {
  final n = value is num
      ? value.toDouble()
      : value is String
      ? double.tryParse(value)
      : null;
  if (n == null || !n.isFinite) return null;
  return dimension ? n.clamp(-100000.0, 100000.0) : n;
}

extension GugaControlProperties on GugaNode {
  double number(String key, [double fallback = 0]) {
    // 像素上限只管布局，保留物理量的科学计数值。
    final quantity =
        (type == 'slider' || type == 'stepper') &&
        const {'min', 'max', 'step', 'value'}.contains(key);
    return gugaNumber(props[key], dimension: !quantity) ?? fallback;
  }

  /// 与渲染控件共用同一离散取值范围，避免探测不可到达的小数步。
  (double, double, int) get controlRange {
    final min = number('min', type == 'lookup' ? 1 : 0);
    final max = number('max', min + 100);
    final span = max - min;
    if (!span.isFinite || span <= 0) return (min, 1.0, 0);
    final requested = number('step', 1);
    final step = (requested > 0 ? requested : 1.0).clamp(span / 100000, span);
    final ticks = span / step;
    final nearest = ticks.round();
    final reachesEnd =
        min + nearest * step == max ||
        (nearest * step - span).abs() <= span * 1e-14;
    final count = (reachesEnd ? nearest : ticks.floor()).clamp(1, 100000);
    if (min + step == min ||
        max - step == max ||
        !(min + count * step).isFinite) {
      return (min, 1.0, 0);
    }

    return (min, step, count);
  }

  double controlTick(double min, double step, int index) => index == 0
      ? min
      : GugaStateDef.tickValue(
          min,
          step,
          index,
        ).clamp(min, number('max', min + 100));
}

const _controls = {
  'slider',
  'stepper',
  'lookup',
  'segmented',
  'select',
  'checkbox',
  'button',
  'input',
  'date',
};

/// 只带回纯数据。事件在后台按真实快照执行，不把组件树和事件闭包传给主线程。
class GugaInspection {
  const GugaInspection(
    this.stage, {
    this.error,
    this.renderError,
    this.editFailure,
    this.unchanged = false,
    this.editChanges = const [],
    this.editLosses = const [],
    this.samples = 0,
    this.staticStates = const {},
    this.warnings = const [],
    this.ignoredAttributes = const {},
    this.limited = false,
    this.frames = const [],
    this.states = const {},
    this.controls = const {},
    this.labels = const {},
    this.anchors = const {},
    this.readings = const [],
    this.figure,
    this.sampleFailure = false,
  });
  final String stage;
  final GugaLangException? error;
  final String? renderError;
  final String? editFailure;
  final bool unchanged;
  final List<String> editChanges;

  /// 修改稿比原图少了哪些可操作的内容。是否符合要求由模型对照用户原话判断。
  final List<String> editLosses;
  final int samples;
  final Set<String> staticStates;
  final List<String> warnings;
  final Set<String> ignoredAttributes;
  final bool limited;
  final List<Map<String, Object?>> frames;
  final Set<String> states, controls, labels;
  final Map<String, int> anchors;
  bool get usesLocalData => anchors.containsKey('本机数据');
  final List<String> readings;
  final GugaFigureSummary? figure;
  final bool sampleFailure;
  bool get initialFailure => stage != '运行抽样' && !sampleFailure;
  bool get empty => stage == '可见性';

  bool get failed =>
      error != null || renderError != null || editFailure != null;

  GugaInspection withRenderError(
    String message, {
    String phase = '布局或绘制',
    bool sample = false,
  }) => GugaInspection(
    phase,
    renderError: message,
    editChanges: editChanges,
    editLosses: editLosses,
    samples: samples,
    staticStates: staticStates,
    warnings: warnings,
    ignoredAttributes: ignoredAttributes,
    limited: limited,
    states: states,
    controls: controls,
    labels: labels,
    anchors: anchors,
    readings: readings,
    figure: figure,
    sampleFailure: sample,
  );
  String get summary {
    if (unchanged) return '图解内容未发生变化';
    if (editFailure != null) return '原件对照失败，$editFailure';
    if (stage == '围栏' || stage == '校验') return renderError!;
    if (empty) return '无可见节点，未抽样';
    if (renderError != null) {
      return '解析与首次求值通过，抽样 $samples 次，$stage失败，$renderError';
    }
    final status = error == null ? '通过' : '失败，$error';
    if (stage == '解析') return '解析$status，未抽样';
    if (stage == '首次求值') return '解析通过，首次求值$status，未抽样';
    return '解析与首次求值通过，抽样 $samples 次$status${limited ? "（达到抽样上限）" : ""}';
  }
}

Iterable<Object?> _samples(GugaNode node) sync* {
  switch (node.type) {
    case 'slider':
    case 'stepper':
    case 'lookup':
      final (min, step, count) = node.controlRange;
      for (final i in {0, count, (count / 2).round()}) {
        yield node.controlTick(min, step, i);
      }
    case 'select':
    case 'segmented':
      if (node.props['options'] case final List options) {
        final seen = <String>{};
        for (final option in options.take(32)) {
          final v = option is Map ? option['value'] : option;
          if ((v is num || v is bool || v is String) && seen.add('$v')) yield v;
        }
      }
    case 'checkbox':
      yield false;
      yield true;
  }
}

/// 第一遍与展示路径完全相同。每个值独立从原始事件快照出发，只有
/// 连续点击在自己的分支上前进，且不跨越条件分支点击另一个按钮。
GugaInspection inspectGuga(
  String source, {
  String? editSource,
  int limit = 192,
  int frameLimit = 0,
}) {
  var stage = '解析';
  var samples = 0;
  GugaLangException? firstError;
  final warnings = <String>[];
  final ignoredAttributes = <String>{};
  final staticStates = <String>{};
  final frames = <Map<String, Object?>>[];
  final states = <String>{}, controls = <String>{}, labels = <String>{};
  final anchors = <String, int>{};
  final readings = <String>[];
  GugaFigureSummary? figure;
  final editChanges = editSource == null ? const <String>[] : <String>[];
  final editLosses = editSource == null ? const <String>[] : <String>[];
  void keep(String key) => anchors[key] = (anchors[key] ?? 0) + 1;
  final frameWarnings = <String>{};
  void collectIssues(GugaResult result) {
    for (final n in result.allNodes) {
      final message = n.type == '#omitted'
          ? '${n.text}（${n.props['reason']}）'
          : n.scatterNotice;
      if (message != null && frameWarnings.add(message)) warnings.add(message);
    }
  }

  void sample(GugaResult result) {
    collectIssues(result);
    if (frames.length < frameLimit) frames.add(result.state);
  }

  GugaInspection finish({GugaLangException? error, bool limited = false}) =>
      GugaInspection(
        stage,
        error: error ?? firstError,
        editChanges: editChanges,
        editLosses: editLosses,
        samples: samples,
        staticStates: staticStates,
        warnings: warnings,
        ignoredAttributes: ignoredAttributes,
        limited: limited,
        frames: frames,
        states: states,
        controls: controls,
        labels: labels,
        anchors: anchors,
        readings: readings,
        figure: figure,
      );
  try {
    GugaLangException? syntax;
    late final GugaTemplate template;
    try {
      template = _Parser(
        source,
        gugaComponentNames,
        ignoredAttributes: ignoredAttributes,
      ).parse();
    } on GugaLangException catch (e) {
      // 只从已完整解析的前缀收集原始数据和控件约束。前缀绝不作为成功结果。
      syntax = e;
      template = GugaParser().parsePrefix(source);
    }
    states.addAll(template.stateNames);
    // 遍历源码中所有分支，避免把尚未显示的写入控件误判为缺失。
    staticStates.addAll(template.stateNames);
    void visit(List<_Block> body) {
      for (final block in body) {
        switch (block) {
          case _Declaration(:final name, :final value):
            if (value is _Literal ||
                value is _Array ||
                value is _Object ||
                value is _Unary) {
              keep('数据 $name ${_literalData(value)}');
            }
          case _Element():
            if (const {'timeline', 'week_grid'}.contains(block.type)) {
              keep('本机数据');
            }
            if (gugaFigureNames.contains(block.type) ||
                const {
                  'metric',
                  'progress',
                  'sequence',
                  'callout',
                  'svg',
                  'lookup',
                  'table',
                  'chart',
                  'image',
                  'timer',
                  'bar_chart',
                  'line_chart',
                  'donut_chart',
                  'diagram',
                  'cells',
                  'matrix',
                  'geometry',
                  'function_plot',
                  'graph',
                  'vector',
                }.contains(block.type)) {
              keep('输出 ${block.type}');
            }
            if (_controls.contains(block.type)) {
              final writes = {
                if (block.binding != null) block.binding!,
                for (final event in block.events.values)
                  for (final write in event.writes) write.$1,
              }.toList()..sort();
              keep('控件 ${block.type} $writes');
            }
            for (final key in {
              if (block.type == 'button') 'ask',
              'unit',
              'label',
              'title',
              'items',
              'data',
              'value',
              'values',
              'rows',
              'series',
              if (block.type == 'bar_chart') 'labels',
              if (block.type == 'sequence') ...['actors', 'messages'],
              if (block.type == 'progress') 'before',
              if (block.type == 'progress' || block.type == 'bar_chart') 'max',
              if (block.type == 'list-item') ...['tag', 'group'],
              if (block.type == 'title') 'tag',
              'points',
              'target',
              'indexFrom',
              'options',
              if (gugaFigureNames.contains(block.type))
                ..._figures[block.type]!.split(' '),
            }) {
              final prop = block.props[key];
              if (prop is _Literal ||
                  prop is _Array ||
                  prop is _Object ||
                  prop is _Unary) {
                keep('$key ${_literalData(prop!)}');
              }
            }
            staticStates.remove(block.binding);
            for (final event in block.events.values) {
              for (final write in event.writes) {
                staticStates.remove(write.$1);
              }
            }
            visit(block.body);
          case _Text(value: _Literal(value: final String text)):
            if (text.trim().isNotEmpty) keep('文本 ${text.trim()}');
          case _Each():
            visit(block.body);
          case _If():
            for (final branch in block.branches) {
              visit(branch.$2);
            }
          default:
            break;
        }
      }
    }

    visit(template._body);
    // 后台只检查模板，不接触课表。保留所有分支的本机组件标记，
    // 由交付检查在首次绘制或送修之前统一处理，包括未闭合的围栏。
    if (syntax != null) return finish(error: syntax);
    if (editSource != null) {
      stage = '原件对照';
      final changed = _recordEditChanges(
        GugaParser().parse(editSource),
        template,
        editChanges,
        editLosses,
      );
      if (!changed) {
        return GugaInspection(
          stage,
          unchanged: true,
          editFailure: '图解内容未发生变化',
          anchors: anchors,
        );
      }
    }
    stage = '首次求值';
    final run = _Runtime(template, delivery: true);
    final first = run.render(const {});
    collectIssues(first);
    if (editSource != null &&
        editLosses.isEmpty &&
        run._omissions.any((part) => _controls.contains(part.$1.type))) {
      // 坏控件仍在 AST 中，不能仅靠节点数量通过对照。
      editLosses.add('未能显示的控件');
    }
    for (final entry in first.state.entries) {
      if (readings.length == 6) break;
      if (entry.value is num || entry.value is bool) {
        readings.add('${entry.key} = ${entry.value}');
      }
    }
    for (final key in staticStates) {
      warnings.add('静态状态 @state $key 没有控件或事件写入');
    }
    if (!first.hasVisibleNodes) {
      stage = '可见性';
      return finish(error: const GugaLangException(1, 1, '无可见节点'));
    }
    if (!anchors.containsKey('本机数据')) {
      figure = GugaFigureSummary.from(first);
    }
    stage = '运行抽样';
    final inputs = first.allNodes
        .where((n) => _controls.contains(n.type))
        .toList();
    for (final (i, node) in inputs.indexed) {
      if (node.events.isNotEmpty || node.draftQuestion != null) {
        controls.add(node.type);
        for (final label in [
          ...node.eventTargets,
          if (node.props['label'] case final String l) l,
          if (node.type == 'button') node.text.trim(),
        ]) {
          labels.add('${node.type}:$label');
        }
      }
      if (node.draftQuestion == null && !first.drivesOutput(node)) {
        warnings.add('控件 ${i + 1} <${node.type}> 未驱动可见输出');
      }
    }
    run.probing = true;
    final occurrences = <int, int>{};
    for (final node in inputs) {
      if (node.type == 'button') {
        final occurrence = occurrences[node._offset] ?? 0;
        occurrences[node._offset] = occurrence + 1;
        GugaNode? button = node;
        for (var i = 0; i < 3; i++) {
          if (button == null || button.props['disabled'] == true) break;
          final click = button.events['onClick'];
          if (click == null) break;
          if (samples >= limit) return finish(limited: true);
          samples++;
          late final GugaResult next;
          try {
            next = click();
            sample(next);
          } on GugaLangException catch (e) {
            firstError ??= e;
            break;
          }
          button = next.allNodes
              .where((n) => n._offset == node._offset && n.type == 'button')
              .elementAtOrNull(occurrence);
        }
      } else {
        final change = node.events['onChange'];
        if (change == null) continue;
        for (final value in _samples(node)) {
          if (samples >= limit) return finish(limited: true);
          samples++;
          try {
            sample(change(value));
          } on GugaLangException catch (e) {
            firstError ??= e;
          }
        }
      }
    }
    return finish();
  } on GugaLangException catch (e) {
    return finish(error: e);
  }
}

// 只锁定可比较的字面数据。表达式的等价性仍需人工核对。
Object? _literalData(_Expr e) => switch (e) {
  _Literal(:final value) => value is String ? ('字符串', value) : value,
  _Array(:final items) => items.map(_literalData).toList(),
  _Object(:final entries) => [
    for (final (key, value) in entries)
      (key == null ? null : _literalData(key), _literalData(value)),
  ],
  _Name(:final name) => name,
  _Unary(:final op, :final value) => (op, _literalData(value)),
  _ => null,
};
