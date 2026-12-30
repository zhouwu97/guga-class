part of 'lang_view.dart';

/// 表达式可能给出两档之间的值，例如初值 95、刻度 80, 82, …, 100。
/// 仅在装入这份快照时保留原值，用户操作仍按原控件的范围和步长校验。
class _BetweenTicks extends GugaStateDef {
  const _BetweenTicks({
    required double super.initial,
    required super.min,
    required super.max,
    required super.step,
  }) : super.number();

  @override
  Object validateValue(Object? value) =>
      value == initial ? initial : super.validateValue(value);
}

/// 原生组件仍通过注册表构造。每个控件只向本围栏暴露自己的 value，
/// 不转发旧协议动作，也不把模板中的数据当作状态声明。
class _Registered extends StatefulWidget {
  const _Registered({
    required this.node,
    required this.locked,
    required this.term,
    required this.capabilities,
    required this.log,
    required this.children,
    required this.change,
  });
  final GugaNode node;
  final bool locked;
  final LocalTerm? term;
  final AiCapabilityPolicy capabilities;
  final GugaLangDiagnostics log;
  final List<Widget> children;
  final ValueChanged<Object?> change;

  @override
  State<_Registered> createState() => _RegisteredState();
}

class _RegisteredState extends State<_Registered> {
  GugaUiController? controller;
  GugaNode get node => widget.node;
  String get bind => node.boundState ?? 'value';
  bool syncing = false;
  final optionValues = <String, Object?>{};

  GugaStateDef? _definition(Map<String, dynamic> props) {
    final kind = gugaSchemas[node.type]?.binding;
    if (kind == null) return null;
    props['bind'] = bind;
    props['label'] = node.str('label');
    switch (kind) {
      case GugaStateKind.number:
        final (min, step, count) = node.controlRange;
        final value = node.number('value', min);
        final index = ((value - min) / step).clamp(0, count).round();
        final max = node.controlTick(min, step, count);
        final snapped = node.controlTick(min, step, index);
        if (count > 0 &&
            (node.type == 'slider' || node.type == 'stepper') &&
            ((value - min) / step).isFinite &&
            (value - snapped).abs() > 1e-7 * step) {
          return _BetweenTicks(initial: value, min: min, max: max, step: step);
        }
        return GugaStateDef.number(
          initial: snapped,
          min: min,
          max: max,
          step: step,
        );
      case GugaStateKind.boolean:
        return GugaStateDef.boolean(initial: node.props['value'] == true);
      case GugaStateKind.string:
        final options = node.props['options'];
        final items = <Map<String, String>>[];
        optionValues.clear();
        if (options is List) {
          for (final opt in options.take(32)) {
            final value = opt is Map ? opt['value'] : opt;
            if (value is! String && value is! num && value is! bool) continue;
            final key = '$value';
            if (optionValues.containsKey(key)) continue;
            optionValues[key] = value;
            items.add({
              'label': opt is Map && opt['label'] is String
                  ? opt['label'] as String
                  : gugaDisplay(value, digits: 4),
              'value': key,
            });
          }
        }
        props['options'] = items;
        final keys = optionValues.keys.toList();
        if (keys.isEmpty) keys.add('');
        final current = "${node.props['value']}";
        return GugaStateDef.string(
          initial: keys.contains(current) ? current : keys.first,
          options: keys,
        );
    }
  }

  void _changed() {
    if (syncing || !mounted) return;
    if (node.type == 'lookup') setState(() {});
    final v = controller!.get(bind);
    widget.change(optionValues[v] ?? v);
  }

  void _sync(Map<String, dynamic> props) {
    final def = _definition(props);
    final old = controller?.document.header.state[bind];
    final lookup = node.type == 'lookup';
    if (lookup) props['target'] = {'ref': 'lookupTarget'};
    if (controller == null ||
        old?.kind != def?.kind ||
        old?.min != def?.min ||
        old?.max != def?.max ||
        old?.step != def?.step ||
        def is _BetweenTicks && old?.initial != def.initial ||
        !_sameValue(old?.options, def?.options) ||
        lookup &&
            controller!.document.header.state['lookupTarget']?.initial !=
                node.number('target').round()) {
      controller?.dispose();
      controller = GugaUiController(
        GugaUiDocument(
          header: GugaUiStartRecord(
            version: 1,
            root: 'item',
            computed: const {},
            state: {
              if (def != null) bind: def,
              if (lookup)
                'lookupTarget': GugaStateDef.number(
                  initial: node.number('target').round(),
                  min: -999999,
                  max: 999999,
                  step: 1,
                ),
            },
          ),
          nodes: const {},
          ended: true,
        ),
      )..addListener(_changed);
    } else if (def != null &&
        controller!.get(bind) != def.initial &&
        (!lookup || node.boundState != null)) {
      syncing = true;
      try {
        controller!.set(bind, def.initial);
      } finally {
        syncing = false;
      }
    }
  }

  @override
  void dispose() {
    controller?.dispose();
    super.dispose();
  }

  Map<String, dynamic> _props() {
    final fields = gugaSchemas[node.type]!.fields;
    final p = <String, dynamic>{};
    for (final e in fields.entries) {
      final v = node.props[e.key];
      final kind = e.value.replaceFirst('?', '');
      if (kind == 'str' || kind == 'color' || kind.contains('|')) {
        if (v is String) {
          p[e.key] = v;
        } else if (!e.value.startsWith('?')) {
          p[e.key] = '';
        }
      } else if (kind.startsWith('[') || kind == 'series') {
        if (v is List) {
          p[e.key] = v;
        } else if (!e.value.startsWith('?')) {
          p[e.key] = const [];
        }
      } else if (kind == 'bool') {
        if (v is bool) p[e.key] = v;
      } else if (kind.startsWith('0..')) {
        if (v is num && v.isFinite) {
          p[e.key] = v.toInt().clamp(0, int.parse(kind.substring(3)));
        }
      } else if (kind == 'expr' &&
          (v == null || v is List || v is Map || v is num && !v.isFinite)) {
        if (!e.value.startsWith('?')) p[e.key] = 0;
      } else if (v != null) {
        p[e.key] = v;
      }
    }
    switch (node.type) {
      case 'progress':
        for (final key in ['before', 'showMax', 'target']) {
          if (node.props.containsKey(key)) p[key] = node.props[key];
        }
      case 'bar_chart':
      case 'donut_chart':
        // 原协议每项必填颜色，Lang 允许省略。这里仅构造渲染副本。
        const palette = ['blue', 'green', 'orange', 'purple', 'teal', 'gray'];
        if (p['series'] case final List rows) {
          p['series'] = [
            for (final (i, row) in rows.indexed)
              if (row is Map && !row.containsKey('color'))
                {
                  ...row,
                  'color': node.type == 'donut_chart'
                      ? palette[i % palette.length]
                      : node.props['ranked'] == true
                      ? 'green'
                      : 'blue',
                }
              else
                row,
          ];
        }
      case 'cells':
        // 解释器只有一种 JS number，树形布局要求整数下标。
        if (p['parents'] case final List parents) {
          p['parents'] = [
            for (final v in parents)
              if (v is num && v.isFinite && v == v.truncate()) v.toInt() else v,
          ];
        }
      case 'slider':
        p['plainTrack'] = true;
      case 'stepper':
        if (node.boundState != null &&
            node.propDependencies['label']?.contains(node.boundState) == true) {
          p['labelIncludesValue'] = true;
        }
      case 'math':
        p['tex'] = node.str('value', node.str('tex', node.text));
        p['display'] = node.props['block'] == false
            ? 'inline'
            : node.str('display', 'block');
        if (p['vars'] is! Map) p.remove('vars');
      case 'code':
        p['source'] = node.str('source', node.text);
      case 'lookup':
        p['items'] = [
          for (final v in p['items'] as List)
            if (v is num && v.isFinite) v.toInt(),
        ];
      case 'tabs':
        if ((p['labels'] as List).length < 2 || widget.children.length < 2) {
          p['labels'] = const [];
        }
    }
    return p;
  }

  // 原生绘制器用字符串保存颜色。按当前主题解析，再传入标准 #RRGGBBAA。
  // 只转换 schema 指定的颜色槽，不递归遍历用户数据或改变原快照。
  void _colors(BuildContext context, Map<String, dynamic> props) {
    Object? resolve(Object? token) {
      if (gugaUiAllowedColors.contains(token)) return token;
      if (token == 'success') return 'green';
      if (token == 'danger') return 'red';
      if (token == 'warning') return 'orange';
      final color = _color(context, token, foreground: node.type == 'metric');
      if (color == null) return null;
      final argb = color.toARGB32().toRadixString(16).padLeft(8, '0');
      return '#${argb.substring(2)}${argb.substring(0, 2)}';
    }

    Object? item(Object? v) => v is Map && v.containsKey('color')
        ? {...v, 'color': resolve(v['color'])}
        : v;
    for (final key in props.keys.toList()) {
      final v = props[key];
      if (key == 'color') {
        props[key] = resolve(v);
      } else if (key == 'range') {
        props[key] = item(v);
      } else if (v is List &&
          const {
            'series',
            'arcs',
            'marks',
            'arrows',
            'fns',
            'points',
            'guides',
            'shapes',
            'labels',
            'nodes',
            'edges',
          }.contains(key)) {
        props[key] = v.map(item).toList();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (node.type == 'bar_chart' && node.props.containsKey('labels')) {
      return _GroupedBars(node, locked: widget.locked);
    }
    if (node.type == 'callout' && node.props['inline'] == true) {
      return _status(context, node);
    }
    final spec = defaultGugaComponentRegistry.lookup(node.type);
    if (spec == null) return const SizedBox.shrink();
    try {
      final props = _props();
      if (node.type == 'tabs' && (props['labels'] as List).isEmpty) {
        return widget.children.firstOrNull ?? const SizedBox.shrink();
      }
      _sync(props);
      // Painter 与 LayoutBuilder 会在构造函数返回后再访问数组、边和顶点。
      // 先按原生组件契约检查，避免坏数据在布局或绘制阶段才抛出异常。
      if (const {
        'cells',
        'matrix',
        'table',
        'graph',
        'geometry',
        'vector',
        'diagram',
        'function_plot',
        'bar_chart',
        'line_chart',
        'donut_chart',
      }.contains(node.type)) {
        GugaUiStreamParser.validateNodeProps(
          'item',
          node.type,
          props,
          controller!.document.header,
          // 色值回退由 _colors 处理，数据结构及表达式仍按原协议校验。
          acceptsColor: (v) => v is String,
        );
      }
      _colors(context, props);
      if (node.type == 'bar_chart' && node.props['ranked'] == true) {
        props['ranked'] = true;
      }
      if (node.type == 'donut_chart' && node.props['percent'] == true) {
        props['percent'] = true;
      }
      final record = GugaUiNodeRecord(
        id: 'item',
        type: node.type,
        props: props,
        children: List.generate(widget.children.length, (i) => '$i'),
      );
      final render = GugaRenderContext(
        controller: controller!,
        dispatcher: const GugaActionDispatcher(),
        renderChild: (id) => widget.children[int.parse(id)],
        streaming: widget.locked,
        v2: true,
        term: widget.term,
        capabilities: widget.capabilities,
      );
      Widget child = spec.builder(context, record, render);
      if (node.type == 'slider' && node.props['marks'] is List) {
        final marks = node.props['marks'] as List;
        child = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            child,
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              children: [
                for (final mark in marks.take(20))
                  Text(
                    gugaDisplay(
                      mark is Map ? mark['label'] ?? mark['value'] : mark,
                      digits: 4,
                    ),
                    style: TextStyle(
                      fontSize: 12,
                      color: IosColors.of(context).secondary,
                    ),
                  ),
              ],
            ),
          ],
        );
      }
      return child;
    } on Object catch (e) {
      if (widget.locked) return const SizedBox.shrink();
      widget.log.warnings.add('<${node.type}> 数据无效：$e');
      return Text(
        node.str('label', '组件数据不完整'),
        style: TextStyle(color: IosColors.of(context).secondary),
      );
    }
  }
}

Widget _status(BuildContext context, GugaNode node) {
  final (icon, tone) = switch (node.str('tone')) {
    'success' => ('check-circle', 'green'),
    'danger' => ('alert-circle', 'red'),
    'warning' => ('alert-circle', 'orange'),
    _ => ('info', 'blue'),
  };
  final ink = gugaTextColor(tone, dark: IosColors.of(context).dark);
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    spacing: 4,
    children: [
      if (node.str('title').isNotEmpty)
        Text(
          node.str('title'),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
      Row(
        spacing: 4,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: _icon(icon, ink, 15),
          ),
          Expanded(
            child: Text(
              node.content,
              style: TextStyle(color: ink, fontSize: 12.5, height: 1.5),
            ),
          ),
        ],
      ),
    ],
  );
}
