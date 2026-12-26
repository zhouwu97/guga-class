import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter_math_fork/flutter_math.dart';

import '../../../glass_dock.dart';
import '../../../ios.dart';
import '../answer_format.dart';
import 'expression.dart';
import 'formula.dart';
import 'lookup.dart';
import 'tree_layout.dart';
import 'protocol.dart';
import 'registry.dart';
import 'svg_diagram.dart' show parseSvgColor;
import 'renderer.dart' show gugaSeriesColor, gugaTextColor;

part 'tree_view.dart';

/// 讲解类组件：cells（数组格子）、stepper（步骤播放器）、math（公式）、code（代码）、diagram（台阶图）。
/// 视觉参数对应 output/design/guga-ui-components.html v1 设计稿。

const _tabular = [FontFeature.tabularFigures()];

/// 数据元素的浅底色（格子、图形），随深浅色主题切换；容器不使用。
Color gugaTint(String? token, {required bool dark}) => switch (token) {
  'blue' => dark ? const Color(0xFF1F2D44) : const Color(0xFFEAF1FD),
  'purple' => dark ? const Color(0xFF2C2640) : const Color(0xFFF0EBFC),
  'green' => dark ? const Color(0xFF17342E) : const Color(0xFFE3F4EE),
  'teal' => dark ? const Color(0xFF16332E) : const Color(0xFFDEF1ED),
  'orange' => dark ? const Color(0xFF3A2C1D) : const Color(0xFFFCEFE0),
  'red' => dark ? const Color(0xFF40201F) : const Color(0xFFFCE5E7),
  _ when token?.startsWith('#') == true =>
    (parseSvgColor(token) ?? Colors.grey).withValues(alpha: dark ? .24 : .12),
  _ => dark ? const Color(0xFF262A31) : const Color(0xFFF3F4F6),
};

/// 普通格子的描边。
Color gugaOutline(bool dark) =>
    dark ? const Color(0xFF5B616B) : const Color(0xFFA3ABB8);

/// 待算、已排除格子的浅描边。
Color gugaFaintLine(bool dark) =>
    dark ? const Color(0xFF353A43) : const Color(0xFFE3E5E9);

/// 卡片与图框的 1px 描边。
Color gugaCardLine(bool dark) =>
    dark ? const Color(0xFF2E333B) : const Color(0xFFE5E7EB);

/// 卡片纯色底。
Color gugaCellFill(bool dark) =>
    dark ? const Color(0xFF1E2126) : const Color(0xFFFFFFFF);

/// 数字保留指定精度内的有效小数，字符串原样。
String gugaDisplay(Object? v, {int digits = 2}) {
  if (v is num) {
    final d = v.toDouble();
    if ((d - d.roundToDouble()).abs() < 1e-9) return '${d.round()}';
    var s = formatGugaNumber(d, digits: digits);
    if (s.contains('.')) {
      s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
    }
    return s;
  }
  return '$v';
}

bool _dark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

// ───────────────────────── cells ─────────────────────────

typedef _Arc = ({int from, int to, String color});
typedef _Mark = ({int at, String label, String color, bool top});
typedef _Range = ({int from, int to, String color});

int? _intIn(Object? v, int lo, int hi) =>
    v is num && v == v.truncate() && v >= lo && v <= hi ? v.toInt() : null;

Widget buildGugaCells(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final p = node.props;
  final c = render.controller;
  final items = [
    for (final e in p['items'] as List)
      gugaDisplay(c.evaluate(e), digits: render.v2 ? 4 : 2),
  ];
  List<String> strings(String key) => [
    for (final e in (p[key] as List?) ?? const [])
      render.v2 ? gugaDisplay(c.evaluate(e), digits: 4) : '${c.evaluate(e)}',
  ];
  final arcs = <_Arc>[];
  for (final a in (p['arcs'] as List?) ?? const []) {
    final from = c.evaluate((a as Map)['from']);
    final to = c.evaluate(a['to']);
    if (from is num &&
        to is num &&
        from == from.truncate() &&
        to == to.truncate() &&
        from >= 0 &&
        to >= 0 &&
        from < items.length &&
        to < items.length &&
        from != to) {
      arcs.add((
        from: from.toInt(),
        to: to.toInt(),
        color: (a['color'] as String?) ?? 'blue',
      ));
    }
  }
  final marks = <_Mark>[
    for (final m in (p['marks'] as List?) ?? const [])
      if (_intIn(c.evaluate((m as Map)['at']), 0, items.length - 1)
          case final at?)
        (
          at: at,
          label: m['label'] as String,
          color: (m['color'] as String?) ?? 'blue',
          top: m['top'] == true,
        ),
  ];
  _Range? range;
  if (p['range'] case final Map r) {
    final from = _intIn(c.evaluate(r['from']), -1, items.length);
    final to = _intIn(c.evaluate(r['to']), -1, items.length);
    if (from != null && to != null) {
      final lo = math.max(0, from), hi = math.min(items.length - 1, to);
      if (lo <= hi) {
        range = (from: lo, to: hi, color: (r['color'] as String?) ?? 'blue');
      }
    }
  }
  final tree = TreeLayout.fromCells(p);
  if (tree != null &&
      arcs.every(
        (a) => tree.parents[a.from] == a.to || tree.parents[a.to] == a.from,
      )) {
    final original = GugaExprEvaluator(
      stateValues: {
        for (final e in c.document.header.state.entries) e.key: e.value.initial,
      },
      computedDefs: c.document.header.computed,
    );
    return _TreeView(tree, items, strings('captions'), strings('states'), [
      for (final e in p['items'] as List)
        gugaDisplay(original.evaluate(e), digits: render.v2 ? 4 : 2),
    ]);
  }
  final indexFrom = (p['indexFrom'] as int?) ?? 0;
  final where = [
    for (final m in marks) '${m.label} 在 ${m.at + indexFrom}',
    if (range != null) '区间 ${range.from + indexFrom} 到 ${range.to + indexFrom}',
  ];
  return Semantics(
    excludeSemantics: true,
    label: '数组 ${items.join('，')}${where.isEmpty ? '' : '；${where.join('，')}'}',
    child: _CellsView(
      items: items,
      states: strings('states'),
      captions: strings('captions'),
      arcs: arcs,
      marks: marks,
      range: range,
      large: p['size'] == 'l',
      indexFrom: indexFrom,
    ),
  );
}

class _CellsView extends StatelessWidget {
  const _CellsView({
    required this.items,
    required this.states,
    required this.captions,
    required this.arcs,
    required this.marks,
    required this.range,
    required this.large,
    required this.indexFrom,
  });

  final List<String> items, states, captions;
  final List<_Arc> arcs;
  final List<_Mark> marks;
  final _Range? range;
  final bool large;
  final int indexFrom;

  @override
  Widget build(BuildContext context) {
    final dark = _dark(context);
    return LayoutBuilder(
      builder: (context, box) {
        final gap = large ? 6.0 : 4.0;
        final n = items.length;
        // 有区间框时左右各留 4，框线外扩 3 不会被裁掉。
        final pad = range == null ? 0.0 : 4.0;
        // 格子铺满卡片宽度，太多时保持最小宽度并横向滚动。
        final digits = items.fold(0, (n, text) => math.max(n, text.length));
        final minCw = digits <= 2
            ? (large ? 30.0 : 24.0)
            : (MediaQuery.textScalerOf(context).scale(large ? 10 : 8) * digits +
                      10)
                  .clamp(36.0, 140.0);
        final maxCw = math.max(minCw, large ? 64.0 : 40.0);
        final avail = box.maxWidth - pad * 2;
        final cw = ((avail - (n - 1) * gap) / n).clamp(minCw, maxCw);
        final inner = n * cw + (n - 1) * gap;
        final width = inner + pad * 2;
        final cellH = large ? 46.0 : 36.0;
        final arcH = arcs.isEmpty ? 0.0 : 50.0;
        final labelH = math.max(
          22.0,
          MediaQuery.textScalerOf(context).scale(12.5) * 1.5 + 6,
        );
        final topH = marks.any((m) => m.top) ? labelH : pad;
        final bottomH = marks.any((m) => !m.top) ? labelH : 0.0;
        final rowTop = arcH + topH;
        final centers = [
          for (var i = 0; i < n; i++) pad + i * (cw + gap) + cw / 2,
        ];
        Iterable<Widget> markLabels(bool top) sync* {
          final grouped = <int, List<_Mark>>{};
          for (final m in marks.where((m) => m.top == top)) {
            (grouped[m.at] ??= []).add(m);
          }
          for (final e in grouped.entries) {
            final hit =
                e.key < states.length &&
                (states[e.key] == 'cur' || states[e.key] == 'pick');
            final color = hit ? 'green' : e.value.first.color;
            yield Positioned(
              left: centers[e.key] - (cw + gap) / 2,
              width: cw + gap,
              top: top ? arcH : null,
              bottom: top ? null : 0,
              height: labelH,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    e.value.map((m) => m.label).join(' = '),
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: gugaTextColor(color, dark: dark),
                      fontFeatures: _tabular,
                    ),
                  ),
                ),
              ),
            );
          }
        }

        final row = SizedBox(
          width: width,
          child: Stack(
            children: [
              if (arcs.isNotEmpty)
                Positioned(
                  left: 0,
                  top: 0,
                  width: width,
                  height: arcH,
                  child: CustomPaint(
                    painter: _ArcsPainter(
                      arcs: arcs,
                      centers: centers,
                      dark: dark,
                    ),
                  ),
                ),
              ...markLabels(true),
              if (range case final r?)
                AnimatedPositioned(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  left: pad + r.from * (cw + gap) - 3.5,
                  width: (r.to - r.from + 1) * cw + (r.to - r.from) * gap + 7,
                  top: rowTop - 3.5,
                  height: cellH + 7,
                  child: CustomPaint(
                    painter: GugaDashedRRect(
                      color: gugaSeriesColor(
                        r.from == r.to &&
                                r.from < states.length &&
                                (states[r.from] == 'cur' ||
                                    states[r.from] == 'pick')
                            ? 'green'
                            : r.color,
                        dark: dark,
                      ),
                      radius: large ? 13 : 11,
                    ),
                  ),
                ),
              Padding(
                padding: EdgeInsets.fromLTRB(pad, rowTop, pad, bottomH),
                child: Row(
                  children: [
                    for (var i = 0; i < n; i++) ...[
                      SizedBox(
                        width: cw,
                        child: _CellItem(
                          text: items[i],
                          state: i < states.length
                              ? states[i]
                              : (items[i] == '?' ? 'pend' : 'done'),
                          caption: i < captions.length
                              ? captions[i]
                              : '${indexFrom + i}',
                          large: large,
                          dark: dark,
                        ),
                      ),
                      if (i < n - 1) SizedBox(width: gap),
                    ],
                  ],
                ),
              ),
              ...markLabels(false),
            ],
          ),
        );
        if (width <= box.maxWidth + .5) {
          return Align(alignment: Alignment.centerLeft, child: row);
        }
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: row,
        );
      },
    );
  }
}

class _CellItem extends StatelessWidget {
  const _CellItem({
    required this.text,
    required this.state,
    required this.caption,
    required this.large,
    required this.dark,
  });

  final String text, state, caption;
  final bool large, dark;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    final blue = gugaSeriesColor('blue', dark: dark);
    final purple = gugaSeriesColor('purple', dark: dark);
    final green = gugaSeriesColor('green', dark: dark);
    final orange = gugaSeriesColor('orange', dark: dark);
    final faint = gugaFaintLine(dark);
    final (Color fill, Color line, Color fg) = switch (state) {
      'srcA' => (gugaTint('blue', dark: dark), blue, ink),
      'srcB' => (gugaTint('purple', dark: dark), purple, ink),
      'mid' => (gugaTint('orange', dark: dark), orange, ink),
      'cur' || 'pick' => (gugaTint('green', dark: dark), green, ink),
      'skip' => (Colors.transparent, faint, gugaTextColor(null, dark: dark)),
      'pend' => (
        dark ? const Color(0xFF1E2126) : const Color(0xFFFAFAFB),
        faint,
        gugaTextColor(null, dark: dark),
      ),
      _ => (gugaTint(null, dark: dark), gugaOutline(dark), ink),
    };
    final h = large ? 46.0 : 36.0;
    final bold = state == 'cur' || state == 'pick' || state == 'mid';
    final inner = Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: Text(
            text,
            style: TextStyle(
              fontSize: large ? 20 : 16,
              fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
              color: fg,
              fontFeatures: _tabular,
            ),
          ),
        ),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 160),
          height: h,
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(large ? 10 : 8),
            border: Border.all(color: line, width: 1.5),
          ),
          child: inner,
        ),
        const SizedBox(height: 5),
        Text(
          caption,
          maxLines: 1,
          overflow: TextOverflow.fade,
          softWrap: false,
          style: TextStyle(
            fontSize: 12,
            fontWeight: state == 'pick' ? FontWeight.w700 : FontWeight.w400,
            color: state == 'pick'
                ? gugaTextColor('green', dark: dark)
                : ios.secondary,
            fontFeatures: _tabular,
          ),
        ),
      ],
    );
  }
}

class GugaDashedRRect extends CustomPainter {
  const GugaDashedRRect({required this.color, required this.radius});
  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(.75),
          Radius.circular(radius),
        ),
      );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    for (final metric in path.computeMetrics()) {
      var d = 0.0;
      while (d < metric.length) {
        canvas.drawPath(metric.extractPath(d, d + 4), paint);
        d += 7;
      }
    }
  }

  @override
  bool shouldRepaint(GugaDashedRRect old) =>
      old.color != color || old.radius != radius;
}

class _ArcsPainter extends CustomPainter {
  const _ArcsPainter({
    required this.arcs,
    required this.centers,
    required this.dark,
  });
  final List<_Arc> arcs;
  final List<double> centers;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final landing = <int, int>{};
    for (final (i, a) in arcs.indexed) {
      final color = gugaSeriesColor(a.color, dark: dark);
      final k = landing[a.to] = (landing[a.to] ?? -1) + 1;
      final total = arcs.where((e) => e.to == a.to).length;
      final dx = (k - (total - 1) / 2) * 7;
      final x1 = centers[a.from];
      final x2 = centers[a.to] + dx;
      final span = (a.to - a.from).abs();
      final lift = math.min(size.height - 10, 12.0 + 9.0 * span + i * 2);
      final yb = size.height - 4;
      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round;
      final path = Path()
        ..moveTo(x1, yb)
        ..cubicTo(x1, yb - lift * 1.4, x2, yb - lift * 1.4, x2, yb - 3);
      canvas.drawPath(path, paint);
      final head = Path()
        ..moveTo(x2 - 4.5, yb - 9)
        ..lineTo(x2, yb - 2)
        ..lineTo(x2 + 4.5, yb - 9);
      canvas.drawPath(head, paint..strokeJoin = StrokeJoin.round);
    }
  }

  @override
  bool shouldRepaint(_ArcsPainter old) =>
      old.arcs != arcs || old.centers != centers || old.dark != dark;
}

/// 目标在本机修改，只有再次提问才会将最新数值放入本会话的图解摘要。
Widget buildGugaLookup(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final props = node.props, controller = render.controller;
  final binary = props['method'] == 'binary';
  final values = lookupValues(props['items'], props['method']);
  final stepKey = props['bind'] as String;
  final targetKey = props['target']['ref'] as String;
  final target = (controller.get(targetKey) as num).toInt();
  final initial = (controller.document.header.state[targetKey]!.initial as num)
      .toInt();
  final indexFrom = lookupIndexFrom(props);
  final frames = lookupTrace(
    values,
    target,
    binary: binary,
    indexFrom: indexFrom,
  );
  final index = ((controller.get(stepKey) as num).toInt() - 1).clamp(
    0,
    frames.length - 1,
  );
  final frame = frames[index];
  final ios = IosColors.of(context);
  final dark = _dark(context);
  void change(int value) {
    if (!context.mounted) return;
    controller.set(stepKey, 1);
    controller.set(targetKey, value);
  }

  Future<void> edit() async {
    int? read(String text) {
      final n = int.tryParse(text);
      return n != null && n.abs() <= lookupLimit ? n : null;
    }

    final text = await showIosInput(
      context,
      title: '查找目标',
      value: '$target',
      placeholder: '整数',
      action: '重新查找',
      keyboardType: const TextInputType.numberWithOptions(signed: true),
      validator: (v) => read(v) == null ? '请输入不超过六位的整数' : null,
    );
    final next = text == null ? null : read(text);
    if (next != null && context.mounted) change(next);
  }

  final states = [
    for (var i = 0; i < values.length; i++)
      if (i < frame.left || i > frame.right)
        'skip'
      else if (i == frame.current)
        frame.hit
            ? 'pick'
            : binary
            ? 'mid'
            : 'cur'
      else if (binary && i == frame.left)
        'srcA'
      else if (binary && i == frame.right)
        'srcB'
      else
        'done',
  ];
  final cells = GugaUiNodeRecord(
    id: 'values',
    type: 'cells',
    props: {
      'items': values,
      'states': states,
      'indexFrom': indexFrom,
      'range': {'from': frame.left, 'to': frame.right},
      if (!frame.empty)
        'marks': [
          if (binary && frame.left == frame.right)
            {
              'at': frame.left,
              'label': 'L = R',
              'color': frame.hit ? 'green' : 'gray',
            }
          else if (binary) ...[
            {
              'at': frame.left,
              'label': 'L',
              'color': frame.hit && frame.current == frame.left
                  ? 'green'
                  : 'blue',
            },
            {
              'at': frame.right,
              'label': 'R',
              'color': frame.hit && frame.current == frame.right
                  ? 'green'
                  : 'purple',
            },
          ],
          {
            'at': frame.current,
            'label': binary ? 'mid' : 'i',
            'top': true,
            'color': frame.hit ? 'green' : 'orange',
          },
        ],
    },
  );
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              '查找目标',
              style: TextStyle(fontSize: 14, color: ios.secondary),
            ),
          ),
          IconButton(
            tooltip: '减小目标',
            onPressed: target > -lookupLimit ? () => change(target - 1) : null,
            icon: const Icon(Icons.remove_rounded, size: 19),
          ),
          OutlinedButton(
            key: ValueKey('lookup-target-$targetKey'),
            onPressed: edit,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(62, 44),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              side: BorderSide(color: ios.separator),
            ),
            child: Text(
              '$target',
              semanticsLabel: '目标值 $target，轻点编辑',
              style: TextStyle(
                color: gugaTextColor('blue', dark: dark),
                fontWeight: FontWeight.w600,
                fontFeatures: _tabular,
              ),
            ),
          ),
          IconButton(
            tooltip: '增大目标',
            onPressed: target < lookupLimit ? () => change(target + 1) : null,
            icon: const Icon(Icons.add_rounded, size: 19),
          ),
        ],
      ),
      if (initial != target)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: ValueKey('lookup-reset-$targetKey'),
            onPressed: () => change(initial),
            icon: const Icon(Icons.restart_alt_rounded, size: 17),
            label: Text(
              '恢复原例中的目标 $initial',
              style: const TextStyle(fontSize: 13),
            ),
            style: TextButton.styleFrom(
              foregroundColor: ios.secondary,
              padding: const EdgeInsets.symmetric(horizontal: 4),
            ),
          ),
        ),
      const SizedBox(height: 10),
      buildGugaCells(context, cells, render),
      const SizedBox(height: 12),
      Text(
        frame.note,
        style: TextStyle(
          height: 1.5,
          fontSize: 15,
          color: frame.hit ? gugaTextColor('green', dark: dark) : null,
        ),
      ),
      if (frames.length > 1) ...[
        const SizedBox(height: 12),
        _StepperView(
          node: GugaUiNodeRecord(
            id: 'progress',
            type: 'stepper',
            props: {'bind': stepKey, 'label': '第', 'unit': '步'},
          ),
          render: render,
          count: frames.length,
          explanation: frame.note,
        ),
      ],
    ],
  );
}

// ───────────────────────── stepper ─────────────────────────

Widget buildGugaStepper(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) => _StepperView(node: node, render: render);

class _StepperView extends StatefulWidget {
  const _StepperView({
    required this.node,
    required this.render,
    this.count,
    this.explanation,
  });
  final int? count;
  final String? explanation;
  final GugaUiNodeRecord node;
  final GugaRenderContext render;

  @override
  State<_StepperView> createState() => _StepperViewState();
}

class _StepperViewState extends State<_StepperView>
    with WidgetsBindingObserver {
  final _trackFocus = FocusNode();
  Timer? _timer;
  ScrollPosition? _scrollPosition;
  bool _framePending = false;
  bool _advancing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _pause();
  }

  @override
  void didUpdateWidget(_StepperView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.render.controller != widget.render.controller ||
        oldWidget.node.props['bind'] != _bind) {
      oldWidget.render.controller.removeListener(_onControllerChanged);
      _stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = Scrollable.maybeOf(context)?.position;
    if (next != _scrollPosition) {
      _scrollPosition?.removeListener(_afterScroll);
      _scrollPosition = next;
      next?.addListener(_afterScroll);
    }
    if (!TickerMode.valuesOf(context).enabled) _stop();
  }

  void _afterScroll() {
    if (_timer == null || _framePending) return;
    _framePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _framePending = false;
      if (mounted && _timer != null && !_isVisible()) _pause();
    });
  }

  bool _isVisible() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    final view = View.of(context);
    var visible = (box.localToGlobal(Offset.zero) & box.size).intersect(
      Offset.zero & (view.physicalSize / view.devicePixelRatio),
    );
    // 聊天列表可能只占屏幕的一部分。逐层检查实际视口，包括嵌套滚动。
    for (var p = box.parent; p != null; p = p.parent) {
      if (p is RenderBox && p is RenderAbstractViewport) {
        visible = visible.intersect(p.localToGlobal(Offset.zero) & p.size);
      }
    }
    return !visible.isEmpty;
  }

  void _onControllerChanged() {
    if (!_advancing) _pause();
  }

  void _pause() {
    if (mounted && _timer != null) setState(_stop);
  }

  String get _bind => widget.node.props['bind'] as String;
  GugaStateDef get _def =>
      widget.render.controller.document.header.state[_bind]!;
  int get _count =>
      widget.count ?? ((_def.max! - _def.min!) / _def.step!).round() + 1;
  double get _index {
    final v = (widget.render.controller.get(_bind) as num).toDouble();
    final position = (v - _def.min!) / _def.step!;
    final tick = position.roundToDouble();
    return (position - tick).abs() <= 1e-7 ? tick : position;
  }

  // 非整档初值向任一方向移动时，先到该方向的第一个刻度。
  int get _next => _index.floor() + 1;
  int get _previous => _index.ceil() - 1;

  void _goto(int i, {bool stopPlayback = true}) {
    if (stopPlayback) _pause();
    final next = i.clamp(0, _count - 1);
    if (next == _index) return;
    if (stopPlayback) HapticFeedback.selectionClick();
    _advancing = true;
    try {
      widget.render.controller.set(_bind, _def.min! + next * _def.step!);
    } on GugaUiProtocolException {
      _pause(); // 控制器已回滚，本次播放不能继续。
    } finally {
      _advancing = false;
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    widget.render.controller.removeListener(_onControllerChanged);
  }

  void _togglePlay() {
    if (_timer != null) return _pause();
    if (_index >= _count - 1) _goto(0);
    widget.render.controller.addListener(_onControllerChanged);
    setState(() {
      _timer = Timer.periodic(const Duration(milliseconds: 900), (t) {
        if (!mounted) return t.cancel();
        if (!_isVisible()) return _pause();
        _goto(_next, stopPlayback: false);
        if (_index >= _count - 1) _pause();
      });
    });
  }

  @override
  void dispose() {
    _stop();
    _scrollPosition?.removeListener(_afterScroll);
    _trackFocus.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = _dark(context);
    final ios = IosColors.of(context);
    final label = widget.node.props['label'] as String;
    final unit = widget.node.props['unit'] as String?;
    final u = unit != null && unit.isNotEmpty ? ' $unit' : '';
    final value = (widget.render.controller.get(_bind) as num).toDouble();
    final locked = widget.render.v2 && widget.render.streaming;
    final idx = _index, n = _count;
    final shown = '${gugaDisplay(value, digits: widget.render.v2 ? 4 : 2)}$u';
    final caption = widget.node.props['labelIncludesValue'] == true
        ? label
        : '$label $shown';
    final tickStyle = TextStyle(
      fontSize: 12,
      color: ios.secondary,
      fontFeatures: _tabular,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Focus(
          key: ValueKey('guga-step-focus-$_bind'),
          focusNode: _trackFocus,
          includeSemantics: false,
          onFocusChange: (_) {
            if (mounted) setState(() {});
          },
          onKeyEvent: (node, event) {
            if (locked || event is! KeyDownEvent) return KeyEventResult.ignored;
            if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
              _goto(_next);
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
              _goto(_previous);
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.space &&
                node.hasPrimaryFocus) {
              _togglePlay();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: Semantics(
            key: ValueKey('guga-step-summary-$_bind'),
            focusable: true,
            focused: _trackFocus.hasPrimaryFocus,
            onFocus: _trackFocus.requestFocus,
            slider: true,
            container: true,
            liveRegion: true,
            excludeSemantics: true,
            label: [
              if (idx == idx.round() && idx >= 0 && idx < n)
                '$caption，第 ${idx.round() + 1} 步，共 $n 步'
              else
                caption,
              ?(widget.explanation ?? widget.render.stepExplanation),
            ].join('。'),
            onIncrease: !locked && idx < n - 1 ? () => _goto(_next) : null,
            onDecrease: !locked && idx > 0 ? () => _goto(_previous) : null,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: _trackFocus.hasPrimaryFocus
                    ? Border.all(
                        color: Theme.of(context).colorScheme.onSurface,
                        width: 2,
                      )
                    : null,
                borderRadius: BorderRadius.circular(12),
              ),
              child: _StepTrack(
                count: n,
                index: idx.clamp(0.0, n - 1.0),
                dark: dark,
                onSelect: _goto,
              ),
            ),
          ),
        ),
        ExcludeSemantics(
          child: Row(
            children: [
              Expanded(
                child: Text(
                  gugaDisplay(_def.min!, digits: widget.render.v2 ? 4 : 2),
                  style: tickStyle,
                ),
              ),
              Expanded(
                flex: 3,
                child: Text(
                  caption,
                  textAlign: TextAlign.center,
                  style: tickStyle.copyWith(
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  gugaDisplay(
                    _def.min! + (n - 1) * _def.step!,
                    digits: widget.render.v2 ? 4 : 2,
                  ),
                  textAlign: TextAlign.right,
                  style: tickStyle,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 7),
        Row(
          children: [
            Expanded(
              child: _StepButton(
                key: ValueKey('guga-step-prev-$_bind'),
                label: '上一步',
                icon: Icons.chevron_left_rounded,
                iconFirst: true,
                dark: dark,
                onTap: !locked && idx > 0 ? () => _goto(_previous) : null,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _StepButton(
                key: ValueKey('guga-step-next-$_bind'),
                label: '下一步',
                icon: Icons.chevron_right_rounded,
                dark: dark,
                onTap: !locked && idx < n - 1 ? () => _goto(_next) : null,
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 48,
              child: _StepButton(
                key: ValueKey('guga-step-play-$_bind'),
                label: _timer != null ? '暂停' : (idx >= n - 1 ? '重新演示' : '播放'),
                icon: _timer != null
                    ? Icons.pause_rounded
                    : (idx >= n - 1
                          ? Icons.replay_rounded
                          : Icons.play_arrow_rounded),
                iconOnly: true,
                dark: dark,
                onTap: locked ? null : _togglePlay,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// 上一步 / 下一步 / 播放：统一描边按钮，不用实心主色。
class _StepButton extends StatelessWidget {
  const _StepButton({
    super.key,
    required this.label,
    required this.icon,
    required this.dark,
    required this.onTap,
    this.iconOnly = false,
    this.iconFirst = false,
  });

  final String label;
  final IconData icon;
  final bool dark, iconOnly, iconFirst;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final ink = Theme.of(context).colorScheme.onSurface;
    final fg = enabled
        ? ink
        : IosColors.of(context).secondary.withValues(alpha: .5);
    final text = Flexible(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(label, style: TextStyle(fontSize: 14, color: fg)),
      ),
    );
    final ic = Icon(icon, size: iconOnly ? 20 : 17, color: fg);
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      container: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(19),
        child: ExcludeSemantics(
          child: Padding(
            padding: EdgeInsets.symmetric(
              vertical: 5,
              horizontal: iconOnly ? 5 : 0,
            ),
            child: Container(
              height: 38,
              padding: iconOnly
                  ? null
                  : const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: gugaCellFill(dark),
                borderRadius: BorderRadius.circular(19),
                border: Border.all(color: gugaCardLine(dark)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: iconOnly
                    ? [ic]
                    : iconFirst
                    ? [ic, const SizedBox(width: 2), text]
                    : [text, const SizedBox(width: 2), ic],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StepTrack extends StatelessWidget {
  const _StepTrack({
    required this.count,
    required this.index,
    required this.dark,
    required this.onSelect,
  });

  final int count;
  final double index;
  final bool dark;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        const pad = 11.0;
        void pick(double dx) {
          final w = box.maxWidth - pad * 2;
          onSelect(((dx - pad) / w * (count - 1)).round().clamp(0, count - 1));
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => pick(d.localPosition.dx),
          onHorizontalDragStart: (d) => pick(d.localPosition.dx),
          onHorizontalDragUpdate: (d) => pick(d.localPosition.dx),
          child: SizedBox(
            height: 48,
            width: double.infinity,
            child: CustomPaint(
              painter: _TrackPainter(
                count: count,
                index: index,
                dark: dark,
                pad: pad,
                rail: IosColors.of(context).fill,
                card: gugaCellFill(dark),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _TrackPainter extends CustomPainter {
  const _TrackPainter({
    required this.count,
    required this.index,
    required this.dark,
    required this.pad,
    required this.rail,
    required this.card,
  });
  final int count;
  final double index;
  final bool dark;
  final double pad;
  final Color rail, card;

  @override
  void paint(Canvas canvas, Size size) {
    // 灰色轨道 + 白色圆钮（带轻投影），与网页版一致。
    final y = size.height / 2;
    final w = size.width - pad * 2;
    double x(double i) => pad + (count == 1 ? 0 : w * i / (count - 1));
    canvas.drawRRect(
      RRect.fromLTRBR(0, y - 3, size.width, y + 3, const Radius.circular(3)),
      Paint()..color = rail,
    );
    final c = Offset(x(index), y);
    canvas.drawCircle(
      c.translate(0, 1),
      11,
      Paint()
        ..color = Colors.black.withValues(alpha: dark ? .45 : .22)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
    );
    canvas.drawCircle(c, 11, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_TrackPainter old) =>
      old.count != count ||
      old.index != index ||
      old.dark != dark ||
      old.rail != rail;
}

// ───────────────────────── math ─────────────────────────

final _placeholder = RegExp(r'<<([A-Za-z][A-Za-z0-9_]*)(?::([a-z]+))?>>');

/// 把 `<<name>>` / `<<name:blue>>` 替换成当前数值；带颜色时用 \textcolor 着色。
String gugaTexSubstitute(
  String tex,
  Map<String, Object?> values, {
  required bool dark,
  Set<String> confirmed = const {},
  int digits = 2,
}) => tex.replaceAllMapped(_placeholder, (m) {
  final raw = gugaDisplay(
    values[m[1]],
    digits: digits,
  ).replaceAll(RegExp(r'[\\{}$%&#^_~]'), '');
  if (m[2] == null) return '{$raw}';
  final color = m[2] != 'red' && confirmed.contains(m[1]) ? 'green' : m[2];
  final hex = gugaTextColor(
    color,
    dark: dark,
  ).toARGB32().toRadixString(16).padLeft(8, '0').substring(2);
  return '{\\textcolor{#$hex}{$raw}}';
});

Widget buildGugaMath(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final dark = _dark(context);
  final p = node.props;
  final source = p['tex'] as String;
  final template = prepareGugaTex(source, v2: render.v2);
  if (template == null) return Text(source);
  final values = <String, Object?>{
    for (final e in ((p['vars'] as Map?) ?? const {}).entries)
      e.key as String: render.controller.evaluate(e.value),
  };
  final tex = gugaTexSubstitute(
    template,
    values,
    dark: dark,
    digits: render.v2 ? 4 : 2,
    confirmed: {
      for (final e in ((p['vars'] as Map?) ?? const {}).entries)
        if (render.isConfirmed(e.value)) e.key as String,
    },
  );
  final block = p['display'] != 'inline';
  final ink = Theme.of(context).colorScheme.onSurface;
  final formula = SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Math.tex(
      tex,
      mathStyle: block ? MathStyle.display : MathStyle.text,
      settings: const TexParserSettings(maxExpand: 128),
      textStyle: TextStyle(fontSize: block ? 17 : 16, color: ink),
      onErrorFallback: (_) => Text(
        tex.replaceAll(RegExp(r'\\textcolor\{[^}]*\}'), ''),
        style: TextStyle(fontSize: 15, color: ink),
      ),
    ),
  );
  return Semantics(
    excludeSemantics: true,
    label: '公式 $tex'.replaceAll(RegExp(r'\\textcolor\{[^}]*\}|[{}]'), ''),
    // 公式不加框，居中一行。
    child: block
        ? Center(child: formula)
        : Align(alignment: Alignment.centerLeft, child: formula),
  );
}

// ───────────────────────── code ─────────────────────────

String _langName(String lang) => switch (lang) {
  'python' || 'py' => 'Python',
  'cpp' || 'c++' => 'C++',
  'javascript' || 'js' => 'JavaScript',
  'typescript' || 'ts' => 'TypeScript',
  'java' => 'Java',
  'c' => 'C',
  'dart' => 'Dart',
  'go' => 'Go',
  'rust' => 'Rust',
  'sql' => 'SQL',
  _ => lang,
};

Widget buildGugaCode(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final dark = _dark(context);
  final ios = IosColors.of(context);
  final ink = Theme.of(context).colorScheme.onSurface;
  final lang = (node.props['lang'] as String).toLowerCase();
  final colors = codeBlockColors(dark);
  final source = (node.props['source'] as String).trimRight();
  final lines = source.split('\n');
  final marks = <int>{};
  for (final expression in (node.props['highlight'] as List?) ?? const []) {
    final line = render.controller.evaluate(expression);
    if (line is num &&
        line.isFinite &&
        line == line.truncate() &&
        line >= 1 &&
        line <= lines.length) {
      marks.add(line.toInt());
    }
  }
  const fontSize = 12.5, height = 1.6;
  final lineH = MediaQuery.textScalerOf(context).scale(fontSize) * height;
  final style = TextStyle(
    fontFamily: 'monospace',
    fontSize: fontSize,
    height: height,
    color: ink,
  );
  const strut = StrutStyle(
    fontFamily: 'monospace',
    fontSize: fontSize,
    height: height,
    forceStrutHeight: true,
  );
  final numberStyle = style.copyWith(
    color: ios.secondary.withValues(alpha: .7),
  );
  return Container(
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: colors.surface,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          color: colors.edge,
          padding: const EdgeInsets.only(left: 12),
          child: Row(
            children: [
              Icon(Icons.code_rounded, size: 15, color: ios.secondary),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  _langName(lang),
                  style: TextStyle(fontSize: 12.5, color: ios.secondary),
                ),
              ),
              IconButton(
                tooltip: '复制代码',
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: source));
                  showDockToast(context, '已复制');
                },
                icon: Icon(Icons.copy_rounded, size: 16, color: ios.secondary),
              ),
              const SizedBox(width: 2),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Stack(
              children: [
                for (final n in marks)
                  if (n <= lines.length)
                    Positioned(
                      key: ValueKey('guga-code-highlight-$n'),
                      left: 0,
                      right: 0,
                      top: (n - 1) * lineH,
                      height: lineH,
                      child: ColoredBox(
                        color: gugaSeriesColor(
                          'green',
                          dark: dark,
                        ).withValues(alpha: .10),
                      ),
                    ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 22,
                        child: Text(
                          [
                            for (var i = 1; i <= lines.length; i++) '$i',
                          ].join('\n'),
                          textAlign: TextAlign.left,
                          style: numberStyle,
                          strutStyle: strut,
                        ),
                      ),
                      Text.rich(
                        codeSpan(source, lang, dark),
                        style: style,
                        strutStyle: strut,
                        softWrap: false,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

// ───────────────────────── diagram（台阶图） ─────────────────────────

typedef _StairArrow = ({int from, int to, String color, String? label});

Widget buildGugaDiagram(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final p = node.props;
  final c = render.controller;
  final count = (c.evaluate(p['count']) as num).toInt().clamp(1, 12);
  final cur = p.containsKey('cur')
      ? (c.evaluate(p['cur']) as num).toInt().clamp(0, count)
      : count;
  final values = [
    for (final e in (p['values'] as List?) ?? const [])
      gugaDisplay(c.evaluate(e), digits: render.v2 ? 4 : 2),
  ];
  final arrows = <_StairArrow>[
    for (final a in (p['arrows'] as List?) ?? const [])
      (
        from: (c.evaluate((a as Map)['from']) as num).toInt().clamp(0, count),
        to: (c.evaluate(a['to']) as num).toInt().clamp(0, count),
        color: (a['color'] as String?) ?? 'blue',
        label: a['label'] as String?,
      ),
  ];
  final ios = IosColors.of(context);
  final dark = _dark(context);
  return Semantics(
    label: '台阶图，共 $count 级，当前第 $cur 级',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        LayoutBuilder(
          builder: (context, box) {
            const vw = 342.0;
            final arcTop = arrows.isEmpty ? 6.0 : 17.0 + 15.0 * arrows.length;
            final vh = arcTop + 118;
            final s = box.maxWidth / vw;
            return SizedBox(
              height: vh * s,
              child: CustomPaint(
                painter: _StairsPainter(
                  count: count,
                  cur: cur,
                  values: values,
                  arrows: arrows,
                  arcTop: arcTop,
                  dark: dark,
                  secondary: ios.secondary,
                  ink: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            );
          },
        ),
        if (arrows.any((a) => a.label != null)) ...[
          const SizedBox(height: 8),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 14,
            runSpacing: 4,
            children: [
              for (final a in arrows)
                if (a.label != null)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 14,
                        height: 4,
                        decoration: BoxDecoration(
                          color: gugaSeriesColor(a.color, dark: dark),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        a.label!,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: ios.secondary,
                        ),
                      ),
                    ],
                  ),
            ],
          ),
        ],
      ],
    ),
  );
}

class _StairsPainter extends CustomPainter {
  const _StairsPainter({
    required this.count,
    required this.cur,
    required this.values,
    required this.arrows,
    required this.arcTop,
    required this.dark,
    required this.secondary,
    required this.ink,
  });

  final int count, cur;
  final List<String> values;
  final List<_StairArrow> arrows;
  final double arcTop;
  final bool dark;
  final Color secondary, ink;

  @override
  void paint(Canvas canvas, Size size) {
    const vw = 342.0;
    canvas.scale(size.width / vw);
    final n = count + 1;
    final bw = math.min(46.0, (vw - 20) / n);
    final x0 = (vw - bw * n) / 2;
    final base = arcTop + 113;
    final startHeight = values.isEmpty ? 29.0 : 47.0;
    final step = math.min(22.0, (113 - startHeight) / count);
    double hgt(int i) => startHeight + i * step;
    double top(int i) => base - hgt(i);
    double cx(int i) => x0 + i * bw + bw / 2;

    final tint = <int, String>{for (final a in arrows) a.from: a.color};
    for (var i = 0; i <= count; i++) {
      final isCur = i == cur;
      final token = isCur ? 'green' : tint[i];
      final fill = gugaTint(token, dark: dark);
      final line = token == null
          ? gugaOutline(dark)
          : gugaSeriesColor(token, dark: dark);
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x0 + i * bw + 1, top(i), bw - 2, hgt(i)),
        const Radius.circular(7),
      );
      canvas.drawRRect(rect, Paint()..color = fill);
      canvas.drawRRect(
        rect,
        Paint()
          ..color = line
          ..style = PaintingStyle.stroke
          ..strokeWidth = token == null ? 1.2 : 1.6,
      );
      final color = token == null
          ? secondary
          : gugaTextColor(token, dark: dark);
      _text(canvas, '$i', Offset(cx(i), top(i) + 6), 16, color, bold: true);
      if (i < values.length) {
        _text(canvas, values[i], Offset(cx(i), top(i) + 26), 12, color);
      }
    }
    canvas.drawLine(
      Offset(4, base + 1),
      Offset(vw - 4, base + 1),
      Paint()
        ..color = gugaOutline(dark)
        ..strokeWidth = 1.5,
    );

    final order = [...arrows]
      ..sort((a, b) => (a.to - a.from).abs().compareTo((b.to - b.from).abs()));
    final landing = <int, int>{};
    for (final (rank, a) in order.indexed) {
      final color = gugaSeriesColor(a.color, dark: dark);
      final k = landing[a.to] = (landing[a.to] ?? -1) + 1;
      final total = order.where((e) => e.to == a.to).length;
      final dx = (k - (total - 1) / 2) * 9;
      final start = Offset(cx(a.from), top(a.from) - 8);
      final end = Offset(cx(a.to) + dx, top(a.to) - 6);
      final peak = math.min(start.dy, end.dy) - 22 - rank * 20;
      final c1 = Offset(start.dx, peak - 6);
      final c2 = Offset(end.dx, peak - 6);
      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round;
      final path = Path()
        ..moveTo(start.dx, start.dy)
        ..cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, end.dx, end.dy);
      if ((a.to - a.from).abs() >= 2) {
        for (final m in path.computeMetrics()) {
          var d = 0.0;
          while (d < m.length) {
            canvas.drawPath(m.extractPath(d, math.min(d + 6, m.length)), paint);
            d += 11;
          }
        }
      } else {
        canvas.drawPath(path, paint);
      }
      final ang = math.atan2(end.dy - c2.dy, end.dx - c2.dx);
      final tip = end.translate(math.cos(ang) * 2, math.sin(ang) * 2);
      final head = Path()
        ..moveTo(tip.dx, tip.dy)
        ..lineTo(
          tip.dx - math.cos(ang - .45) * 9,
          tip.dy - math.sin(ang - .45) * 9,
        )
        ..lineTo(
          tip.dx - math.cos(ang + .45) * 9,
          tip.dy - math.sin(ang + .45) * 9,
        )
        ..close();
      canvas.drawPath(head, Paint()..color = color);
    }
  }

  void _text(
    Canvas canvas,
    String text,
    Offset topCenter,
    double size,
    Color color, {
    bool bold = false,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: size,
          color: color,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w600,
          fontFeatures: _tabular,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout(maxWidth: 44);
    tp.paint(canvas, topCenter.translate(-tp.width / 2, 0));
  }

  @override
  bool shouldRepaint(_StairsPainter old) =>
      old.count != count ||
      old.cur != cur ||
      old.dark != dark ||
      '${old.values}${old.arrows}' != '$values$arrows';
}
