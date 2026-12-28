import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../ios.dart';
import 'expression.dart';
import 'line_style.dart';
import 'protocol.dart';
import 'registry.dart';
import 'renderer.dart' show gugaSeriesColor, gugaTextColor;
import 'schema.dart';
import 'teaching.dart';

part 'network_view.dart';

/// 通用绘图组件涵盖矩阵、图与树、函数图像和几何图。
/// 视觉参数对应 output/design/guga-ui-plot-geometry.html v1 设计稿；
/// 坐标、刻度、零点、缩放都由本机计算，模型只给表达式。

const _tabular = [FontFeature.tabularFigures()];

String _num(double v) => gugaDisplay(v).replaceFirst('-', '−');

bool _dark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

Widget buildGugaMatrix(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final values = node.props['values'] as List;
  final rows = [
    for (final row in values)
      [for (final expr in row as List) render.controller.evaluate(expr)],
  ];
  final rowLabels = node.props['rowLabels'] as List? ?? const [];
  final columnLabels = node.props['columnLabels'] as List? ?? const [];
  final marks = <String, String>{};
  for (final mark in (node.props['marks'] as List?) ?? const []) {
    final row = (render.controller.evaluate((mark as Map)['row']) as num)
        .toInt();
    final column = (render.controller.evaluate(mark['column']) as num).toInt();
    marks['$row:$column'] = mark['state'] as String? ?? 'current';
  }
  final dark = _dark(context);
  final ink = Theme.of(context).colorScheme.onSurface;
  final secondary = IosColors.of(context).secondary;
  Color tint(String state) => switch (state) {
    'current' => gugaTint('orange', dark: dark),
    'result' => gugaTint('green', dark: dark),
    'error' => gugaTint('red', dark: dark),
    _ => gugaCellFill(dark),
  };
  Color line(String state) => switch (state) {
    'current' => gugaSeriesColor('orange', dark: dark),
    'result' => gugaSeriesColor('green', dark: dark),
    'error' => gugaSeriesColor('red', dark: dark),
    _ => IosColors.of(context).separator,
  };
  String display(Object? value) => value is num
      ? gugaDisplay(value, digits: render.v2 ? 4 : 6).replaceFirst('-', '−')
      : '$value';
  final words = [
    for (var r = 0; r < rows.length; r++)
      for (var c = 0; c < rows[r].length; c++)
        '${rowLabels.isEmpty ? '第 ${r + 1} 行' : rowLabels[r]}，'
            '${columnLabels.isEmpty ? '第 ${c + 1} 列' : columnLabels[c]}，'
            '${display(rows[r][c])}'
            '${marks['$r:$c'] == 'current' ? '，当前焦点' : ''}'
            '${marks['$r:$c'] == 'result' ? '，结果' : ''}'
            '${marks['$r:$c'] == 'error' ? '，错误' : ''}',
  ];
  return Semantics(
    container: true,
    label: '矩阵 ${rows.length} 行 ${rows.first.length} 列。 ${words.join('；')}',
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: ExcludeSemantics(
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          defaultVerticalAlignment: TableCellVerticalAlignment.middle,
          border: TableBorder(
            horizontalInside: BorderSide(
              color: IosColors.of(context).separator,
            ),
            verticalInside: BorderSide(color: IosColors.of(context).separator),
            top: BorderSide(color: IosColors.of(context).separator),
            bottom: BorderSide(color: IosColors.of(context).separator),
            left: BorderSide(color: IosColors.of(context).separator),
            right: BorderSide(color: IosColors.of(context).separator),
          ),
          children: [
            if (columnLabels.isNotEmpty)
              TableRow(
                decoration: BoxDecoration(color: tint('')),
                children: [
                  if (rowLabels.isNotEmpty)
                    const _MatrixCell(value: '', header: true),
                  for (var c = 0; c < rows.first.length; c++)
                    _MatrixCell(
                      value: columnLabels.isEmpty
                          ? ''
                          : columnLabels[c] as String,
                      header: true,
                      ink: secondary,
                    ),
                ],
              ),
            for (var r = 0; r < rows.length; r++)
              TableRow(
                children: [
                  if (rowLabels.isNotEmpty)
                    _MatrixCell(
                      value: rowLabels[r] as String,
                      header: true,
                      ink: secondary,
                    ),
                  for (var c = 0; c < rows[r].length; c++)
                    _MatrixCell(
                      key: ValueKey('guga-matrix-$r-$c'),
                      value: display(rows[r][c]),
                      ink: ink,
                      fill: tint(marks['$r:$c'] ?? ''),
                      outline: marks.containsKey('$r:$c')
                          ? line(marks['$r:$c']!)
                          : null,
                    ),
                ],
              ),
          ],
        ),
      ),
    ),
  );
}

class _MatrixCell extends StatelessWidget {
  const _MatrixCell({
    super.key,
    required this.value,
    this.header = false,
    this.ink,
    this.fill,
    this.outline,
  });
  final String value;
  final bool header;
  final Color? ink, fill, outline;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minWidth: 46, minHeight: 42),
    alignment: Alignment.center,
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
    decoration: BoxDecoration(
      color: fill,
      border: outline == null ? null : Border.all(color: outline!, width: 2),
    ),
    child: Text(
      value,
      style: TextStyle(
        color: ink ?? IosColors.of(context).secondary,
        fontWeight: header ? FontWeight.w600 : FontWeight.w400,
        fontFeatures: _tabular,
      ),
    ),
  );
}

Widget buildGugaGraph(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final vertices = [
    for (final vertex in node.props['nodes'] as List)
      {
        ...vertex as Map,
        if (vertex['state'] != null)
          'state': render.controller.evaluate(vertex['state']),
      },
  ];
  final edges = (node.props['edges'] as List? ?? const []).cast<Map>();
  final labels = {for (final v in vertices) v['id']: v['label'] as String};
  const states = {
    'mid': '当前观察点',
    'cur': '当前结果',
    'pick': '已选中',
    'srcA': '来源 A',
    'srcB': '来源 B',
    'done': '已完成',
    'pend': '待处理',
    'skip': '已跳过',
  };
  final description = [
    for (final vertex in vertices)
      '${vertex['label']}${vertex['state'] == null ? '' : '，${states[vertex['state']]}'}',
    for (final edge in edges)
      '${labels[edge['from']]} ${edge['directed'] == true ? '指向' : '连接'} ${labels[edge['to']]}${edge['label'] == null ? '' : '，${edge['label']}'}',
  ];
  final painter = _GraphPainter(
    vertices: vertices,
    edges: edges,
    dark: _dark(context),
  );
  return Semantics(
    container: true,
    excludeSemantics: true,
    label:
        '图与树，${vertices.length} 个节点，${edges.length} 条边。 ${description.join('；')}',
    child: LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        if (!width.isFinite ||
            !painter.fits(Size(width, width / _GraphPainter.aspect)) ||
            MediaQuery.textScalerOf(context).scale(11) > 14) {
          return _NetworkView(
            vertices,
            edges,
            description,
            width.isFinite ? width : 320,
          );
        }
        return _PlotBox(aspect: _GraphPainter.aspect, painter: painter);
      },
    ),
  );
}

class _GraphPainter extends CustomPainter {
  const _GraphPainter({
    required this.vertices,
    required this.edges,
    required this.dark,
  });
  static const aspect = 1.7;
  final List<Map> vertices, edges;
  final bool dark;

  Offset _center(Map vertex, Size size) {
    const inset = 30.0;
    return Offset(
      inset + (size.width - inset * 2) * (vertex['x'] as num).toDouble(),
      inset + (size.height - inset * 2) * (vertex['y'] as num).toDouble(),
    );
  }

  bool fits(Size size) {
    if (size.height < 60) return false;
    final centers = <Offset>[];
    for (final vertex in vertices) {
      final point = _center(vertex, size);
      if ((vertex['label'] as String).runes.length > 2 ||
          centers.any((other) => (point - other).distance < 52)) {
        return false;
      }
      centers.add(point);
    }
    return edges.every(
      (edge) => (edge['label'] as String? ?? '').runes.length <= 4,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    Offset center(Map vertex) => _center(vertex, size);
    final byId = {for (final v in vertices) v['id']: v};
    for (final edge in edges) {
      final from = center(byId[edge['from']] as Map);
      final to = center(byId[edge['to']] as Map);
      final delta = to - from;
      if (delta.distance < 1) continue;
      final unit = delta / delta.distance;
      final start = from + unit * 18;
      final end = to - unit * 20;
      final color = gugaSeriesColor(edge['color'] as String?, dark: dark);
      final paint = Paint()
        ..color = color
        ..strokeWidth = 2;
      canvas.drawLine(start, end, paint);
      if (edge['directed'] == true) {
        final normal = Offset(-unit.dy, unit.dx);
        final path = Path()
          ..moveTo(end.dx, end.dy)
          ..lineTo(
            end.dx - unit.dx * 9 + normal.dx * 5,
            end.dy - unit.dy * 9 + normal.dy * 5,
          )
          ..lineTo(
            end.dx - unit.dx * 9 - normal.dx * 5,
            end.dy - unit.dy * 9 - normal.dy * 5,
          )
          ..close();
        canvas.drawPath(path, Paint()..color = color);
      }
      final label = edge['label'];
      if (label is String && label.isNotEmpty) {
        final painter = _tp(
          label,
          11,
          gugaTextColor(edge['color'] as String?, dark: dark),
        );
        final origin =
            (start + end) / 2 - Offset(painter.width / 2, painter.height / 2);
        canvas.drawRect(
          (origin & painter.size).inflate(2),
          Paint()..color = gugaCellFill(dark),
        );
        painter.paint(canvas, origin);
        painter.dispose();
      }
    }
    for (final vertex in vertices) {
      final c = center(vertex);
      final state = vertex['state'];
      final token =
          vertex['color'] as String? ??
          switch (state) {
            'mid' => 'orange',
            'cur' || 'pick' => 'green',
            'srcA' => 'blue',
            'srcB' => 'purple',
            _ => 'gray',
          };
      final fill = token == 'gray'
          ? gugaCellFill(dark)
          : gugaTint(token, dark: dark);
      canvas.drawCircle(c, 17, Paint()..color = fill);
      canvas.drawCircle(
        c,
        17,
        Paint()
          ..color = gugaSeriesColor(token, dark: dark)
          ..style = PaintingStyle.stroke
          ..strokeWidth = state == 'mid' || state == 'cur' || state == 'pick'
              ? 3
              : 1.5,
      );
      final text = _tp(
        vertex['label'] as String,
        11,
        gugaTextColor(token, dark: dark),
        weight: FontWeight.w600,
      );
      text.paint(canvas, c - Offset(text.width / 2, text.height / 2));
      text.dispose();
    }
  }

  @override
  bool shouldRepaint(_GraphPainter oldDelegate) =>
      oldDelegate.vertices != vertices ||
      oldDelegate.edges != edges ||
      oldDelegate.dark != dark;
}

/// 1、2、5 × 10ⁿ 的“好看”步长。
double gugaNiceStep(double span, {int target = 6}) {
  if (!(span > 0)) return 1;
  final raw = span / target;
  final mag = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
  final f = raw / mag;
  final nice = f < 1.5
      ? 1
      : f < 3
      ? 2
      : f < 7
      ? 5
      : 10;
  return nice * mag;
}

TextPainter _tp(
  String text,
  double size,
  Color color, {
  FontWeight weight = FontWeight.w400,
  bool italic = false,
}) => TextPainter(
  text: TextSpan(
    text: text,
    style: TextStyle(
      fontFamily: 'sans-serif',
      fontSize: size,
      color: color,
      fontWeight: weight,
      fontStyle: italic ? FontStyle.italic : FontStyle.normal,
      fontFeatures: _tabular,
    ),
  ),
  textDirection: TextDirection.ltr,
  maxLines: 1,
)..layout();

void _dashLine(Canvas canvas, Offset a, Offset b, Paint paint) {
  final d = b - a;
  final len = d.distance;
  if (len == 0) return;
  final u = d / len;
  for (var t = 0.0; t < len; t += 8) {
    canvas.drawLine(a + u * t, a + u * math.min(t + 4, len), paint);
  }
}

class _PlotBox extends StatelessWidget {
  const _PlotBox({required this.aspect, required this.painter});
  final double aspect;
  final CustomPainter painter;

  @override
  Widget build(BuildContext context) {
    final dark = _dark(context);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: gugaCellFill(dark),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: gugaCardLine(dark)),
      ),
      child: AspectRatio(
        aspectRatio: aspect,
        child: CustomPaint(painter: painter),
      ),
    );
  }
}

/// 图下方的一行说明：数值按数据颜色着色，不画色块标签。
class _Facts extends StatelessWidget {
  const _Facts(this.items);
  final List<({String text, String color, bool line})> items;

  @override
  Widget build(BuildContext context) {
    final dark = _dark(context);
    // 坐标整体换行，避免窄屏把一对坐标拆到两行。
    return Wrap(
      spacing: 14,
      runSpacing: 2,
      children: [
        for (final it in items)
          Text.rich(
            TextSpan(
              children: [
                if (it.line)
                  WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Container(
                      width: 12,
                      height: 3,
                      margin: const EdgeInsets.only(right: 5),
                      decoration: BoxDecoration(
                        color: gugaSeriesColor(it.color, dark: dark),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                TextSpan(text: it.text),
              ],
            ),
            style: TextStyle(
              color: gugaTextColor(it.color, dark: dark),
              fontWeight: FontWeight.w600,
              fontSize: 13.5,
              height: 1.6,
              fontFeatures: _tabular,
            ),
          ),
      ],
    );
  }
}

// ───────────────────────── function_plot ─────────────────────────

typedef GugaPlotCurve = ({
  List<double?> ys,
  String color,
  GugaLineStyle style,
  String label,
});
typedef GugaPlotPoint = ({
  double x,
  double y,
  String? label,
  String color,
  bool hollow,
  bool coords,
  bool pin,
});
typedef GugaPlotGuide = ({bool vertical, double v, String color});

/// 函数图像的本机计算结果，便于测试。
class GugaPlotModel {
  GugaPlotModel({
    required this.x0,
    required this.x1,
    required this.y0,
    required this.y1,
    required this.xs,
    required this.curves,
    required this.points,
    required this.guides,
    required this.labels,
  });

  final double x0, x1, y0, y1;
  final List<double> xs;
  final List<GugaPlotCurve> curves;
  final List<GugaPlotPoint> points;
  final List<GugaPlotGuide> guides;
  final List<({String text, String color})> labels;

  /// 曲线 i 是否在给定 x 附近断开（求值失败或越界跳变）。
  bool brokenNear(int i, double x) {
    final k = xs.indexWhere((v) => v >= x);
    return k >= 0 && curves[i].ys[k] == null;
  }
}

const gugaPlotSamples = 160;

GugaPlotModel buildGugaPlot(Map<String, dynamic> p, Map<String, Object> base) {
  final xr = (p['x'] as List).cast<num>();
  final x0 = xr[0].toDouble(), x1 = xr[1].toDouble();
  final xs = [
    for (var i = 0; i <= gugaPlotSamples; i++)
      x0 + (x1 - x0) * i / gugaPlotSamples,
  ];
  const palette = ['blue', 'purple', 'teal'];
  final curves = <GugaPlotCurve>[];
  final labels = <({String text, String color})>[];
  for (final (i, f) in (p['fns'] as List).indexed) {
    final m = f as Map;
    final color = (m['color'] as String?) ?? palette[i % 3];
    curves.add((
      ys: [for (final x in xs) gugaSampleFn(m['y'], base, x)],
      color: color,
      style: GugaLineStyle(m, GugaLineStyle.functionWidth),
      label: m['label'] as String? ?? '第 ${i + 1} 条',
    ));
    if (m['label'] is String) {
      labels.add((text: m['label'] as String, color: color));
    }
  }

  double y0, y1;
  if (p['y'] case final List yr) {
    y0 = (yr[0] as num).toDouble();
    y1 = (yr[1] as num).toDouble();
  } else {
    // 自动范围：去掉两端 2% 的极值，避免渐近线把整张图压扁。
    final all = [
      for (final c in curves)
        for (final y in c.ys)
          if (y != null) y,
    ]..sort();
    if (all.isEmpty) {
      y0 = -1;
      y1 = 1;
    } else {
      final cut = (all.length * .02).floor();
      y0 = math.min(0, all[cut]);
      y1 = math.max(0, all[all.length - 1 - cut]);
      if (y1 - y0 < 1e-9) {
        y0 -= 1;
        y1 += 1;
      }
      final pad = (y1 - y0) * .08;
      final step = gugaNiceStep(y1 - y0 + pad * 2);
      y0 = ((y0 - pad) / step).floor() * step;
      y1 = ((y1 + pad) / step).ceil() * step;
    }
  }

  final points = <GugaPlotPoint>[];
  for (final (i, raw) in ((p['points'] as List?) ?? const []).indexed) {
    final m = raw as Map;
    final px = gugaSampleFn(m['x'], base);
    if (px == null || px < x0 || px > x1) continue;
    final py = m.containsKey('y')
        ? gugaSampleFn(m['y'], base, px)
        : gugaSampleFn((p['fns'] as List).first['y'], base, px);
    if (py == null || py < y0 || py > y1) continue;
    points.add((
      x: px,
      y: py,
      label: m['label'] as String?,
      color: (m['color'] as String?) ?? (i == 0 ? 'green' : 'purple'),
      hollow: m['hollow'] == true,
      coords: m['coords'] == true,
      pin: m['pin'] == true,
    ));
  }
  final guides = <GugaPlotGuide>[
    for (final raw in (p['guides'] as List?) ?? const [])
      if (gugaSampleFn((raw as Map)['x'] ?? raw['y'], base) case final v?)
        (
          vertical: raw.containsKey('x'),
          v: v,
          color: (raw['color'] as String?) ?? 'green',
        ),
  ];
  return GugaPlotModel(
    x0: x0,
    x1: x1,
    y0: y0,
    y1: y1,
    xs: xs,
    curves: curves,
    points: points,
    guides: guides,
    labels: labels,
  );
}

String _ptText(GugaPlotPoint p) =>
    '${p.label ?? ''}${p.coords ? '${p.label == null ? '' : ' '}(${_num(p.x)}, ${_num(p.y)})' : ''}';

Widget buildGugaFunctionPlot(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final model = buildGugaPlot(node.props, render.controller.snapshot);
  final dark = _dark(context);
  final ios = IosColors.of(context);
  final legend = <GugaLineKey>[
    if (model.curves.any((c) => c.style.explicit))
      for (final c in model.curves)
        (
          label: c.label,
          color: gugaSeriesColor(c.color, dark: dark),
          style: c.style,
        ),
  ];
  final facts = [
    if (legend.isEmpty && model.labels.length > 1)
      for (final l in model.labels) (text: l.text, color: l.color, line: true),
    for (final p in model.points)
      if (p.label != null || p.coords)
        (text: _ptText(p), color: p.color, line: false),
  ];
  return Semantics(
    excludeSemantics: true,
    label: [
      '函数图像，x 从 ${_num(model.x0)} 到 ${_num(model.x1)}',
      for (final line in legend) line.style.describe(line.label),
      for (final fact in facts) fact.text,
    ].join('；'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _PlotBox(
          aspect: 340 / 230,
          painter: _FunctionPainter(
            model: model,
            dark: dark,
            sub: ios.secondary,
            grid: ios.fill,
            card: gugaCellFill(dark),
          ),
        ),
        if (legend.isNotEmpty) GugaLineLegend(legend),
        if (facts.isNotEmpty) ...[const SizedBox(height: 10), _Facts(facts)],
      ],
    ),
  );
}

class _FunctionPainter extends CustomPainter {
  _FunctionPainter({
    required this.model,
    required this.dark,
    required this.sub,
    required this.grid,
    required this.card,
  });

  final GugaPlotModel model;
  final bool dark;
  final Color sub, grid, card;

  @override
  void paint(Canvas canvas, Size size) {
    final m = model;
    final w = size.width, h = size.height;
    double sx(double x) => (x - m.x0) / (m.x1 - m.x0) * w;
    double sy(double y) => h - (y - m.y0) / (m.y1 - m.y0) * h;
    canvas.clipRect(Offset.zero & size);

    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    final xStep = gugaNiceStep(m.x1 - m.x0, target: 8);
    final yStep = gugaNiceStep(m.y1 - m.y0, target: 6);
    final xTicks = [
      for (var k = (m.x0 / xStep).ceil(); k * xStep <= m.x1 + 1e-9; k++)
        k * xStep,
    ];
    final yTicks = [
      for (var k = (m.y0 / yStep).ceil(); k * yStep <= m.y1 + 1e-9; k++)
        k * yStep,
    ];
    for (final x in xTicks) {
      canvas.drawLine(Offset(sx(x), 0), Offset(sx(x), h), gridPaint);
    }
    for (final y in yTicks) {
      canvas.drawLine(Offset(0, sy(y)), Offset(w, sy(y)), gridPaint);
    }

    // 坐标轴：0 在范围内才画，否则刻度沿边缘排列。
    final axisPaint = Paint()
      ..color = sub
      ..strokeWidth = 1.2;
    final ax = (m.y0 <= 0 && m.y1 >= 0) ? sy(0) : h;
    final ay = (m.x0 <= 0 && m.x1 >= 0) ? sx(0) : 0.0;
    if (m.y0 <= 0 && m.y1 >= 0) {
      canvas.drawLine(Offset(0, ax), Offset(w, ax), axisPaint);
    }
    if (m.x0 <= 0 && m.x1 >= 0) {
      canvas.drawLine(Offset(ay, 0), Offset(ay, h), axisPaint);
    }
    for (final x in xTicks) {
      // 轴上的标注点已有图下坐标，跳过会被点或曲线遮挡的刻度。
      if (x.abs() < 1e-9 ||
          m.points.any(
            (p) => (sx(x) - sx(p.x)).abs() < 12 && (ax - sy(p.y)).abs() < 12,
          )) {
        continue;
      }
      final t = _tp(_num(x), 10, sub);
      final px = sx(x) - t.width / 2;
      if (px >= 2 && px + t.width <= w - 2) {
        t.paint(canvas, Offset(px, math.min(ax + 3, h - t.height - 1)));
      }
      t.dispose();
    }
    for (final y in yTicks) {
      if (y.abs() < 1e-9 ||
          m.points.any(
            (p) => (sy(y) - sy(p.y)).abs() < 14 && (ay - sx(p.x)).abs() < 14,
          )) {
        continue;
      }
      final t = _tp(_num(y), 10, sub);
      final py = sy(y) - t.height / 2;
      if (py >= 2 && py + t.height <= h - 2) {
        t.paint(canvas, Offset(math.max(ay - 5 - t.width, 2), py));
      }
      t.dispose();
    }
    _tp('x', 11, sub, italic: true)
      ..paint(canvas, Offset(w - 12, ax - 16))
      ..dispose();
    _tp('y', 11, sub, italic: true)
      ..paint(canvas, Offset(ay + 5, 2))
      ..dispose();

    for (final g in m.guides) {
      final paint = Paint()
        ..color = gugaSeriesColor(g.color, dark: dark)
        ..strokeWidth = 1.3;
      if (g.vertical) {
        _dashLine(canvas, Offset(sx(g.v), 0), Offset(sx(g.v), h), paint);
      } else {
        _dashLine(canvas, Offset(0, sy(g.v)), Offset(w, sy(g.v)), paint);
      }
    }

    // 曲线：遇到无法求值的点或跨越整张图的跳变（渐近线）就断开。
    for (final c in m.curves) {
      final paint = Paint()
        ..color = gugaSeriesColor(c.color, dark: dark)
        ..style = PaintingStyle.stroke
        ..strokeWidth = c.style.width
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round;
      final path = Path();
      var pen = false;
      double? prev;
      for (var i = 0; i < m.xs.length; i++) {
        final y = c.ys[i];
        if (y == null ||
            (prev != null && (y - prev).abs() > (m.y1 - m.y0) * 3)) {
          pen = false;
          prev = y;
          if (y == null) continue;
        }
        final o = Offset(
          sx(m.xs[i]),
          sy(y.clamp(m.y0 - (m.y1 - m.y0), m.y1 + (m.y1 - m.y0))),
        );
        if (pen) {
          path.lineTo(o.dx, o.dy);
        } else {
          path.moveTo(o.dx, o.dy);
          pen = true;
        }
        prev = y;
      }
      canvas.drawPath(c.style.dashed ? gugaDashedPath(path) : path, paint);
    }

    for (final p in m.points) {
      final o = Offset(sx(p.x), sy(p.y));
      final color = gugaSeriesColor(p.color, dark: dark);
      if (p.hollow) {
        canvas.drawCircle(o, 5, Paint()..color = card);
        canvas.drawCircle(
          o,
          5,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.4,
        );
      } else {
        canvas.drawCircle(o, 6, Paint()..color = color);
        canvas.drawCircle(
          o,
          6,
          Paint()
            ..color = card
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      }
      if (p.pin) {
        final t = _tp(
          _ptText(p),
          12,
          gugaTextColor(p.color, dark: dark),
          weight: FontWeight.w700,
        );
        var lx = o.dx + 10;
        if (lx + t.width > w - 4) lx = o.dx - 10 - t.width;
        var ly = o.dy + 8;
        if (ly + t.height > h - 4) ly = o.dy - 8 - t.height;
        t.paint(canvas, Offset(math.max(4, lx), ly));
        t.dispose();
      }
    }
  }

  @override
  bool shouldRepaint(_FunctionPainter old) => true;
}

// ───────────────────────── geometry ─────────────────────────

typedef GugaGeoShape = ({
  String kind,
  List<Offset> pts,
  String? color,
  bool fill,
  bool dashed,
  String? label,
});

/// 几何图的本机计算结果（数学坐标，y 向上），便于测试。
class GugaGeometryModel {
  GugaGeometryModel({
    required this.points,
    required this.shapes,
    required this.labels,
    required this.bounds,
    required this.notices,
  });

  final Map<String, Offset> points;
  final List<GugaGeoShape> shapes;
  final List<({List<Offset> at, String text, String? color})> labels;
  final Rect bounds;
  final List<String> notices;

  /// 以 P→Q 为边、向左侧（数学坐标逆时针方向）作正方形的四个顶点。
  static List<Offset> squareOn(Offset p, Offset q) {
    final d = q - p;
    final n = Offset(-d.dy, d.dx);
    return [p, q, q + n, p + n];
  }
}

GugaGeometryModel computeGugaGeometry(
  Map<String, dynamic> p,
  Map<String, Object> base,
) {
  final points = <String, Offset>{};
  for (final e in (p['points'] as Map).entries) {
    final c = e.value as List;
    final x = gugaSampleFn(c[0], base);
    final y = gugaSampleFn(c[1], base);
    if (x != null && y != null) points[e.key as String] = Offset(x, y);
  }
  final shapes = <GugaGeoShape>[];
  final notices = <String>{};
  for (final raw in p['shapes'] as List) {
    final m = raw as Map;
    final of = [for (final n in m['of'] as List) points[n]];
    if (of.any((o) => o == null)) continue;
    final kind = m['kind'] as String;
    final pts = kind == 'square'
        ? GugaGeometryModel.squareOn(of[0]!, of[1]!)
        : of.cast<Offset>();
    if (kind == 'right') {
      final a = pts[0] - pts[1], b = pts[2] - pts[1];
      final length = a.distance * b.distance;
      if (length == 0 || pts[0] == pts[2]) {
        notices.add('三角形有一条边长为 0，无法标出直角。');
        continue;
      }
      if ((a.dx * b.dy - a.dy * b.dx).abs() <= length * 1e-9) {
        notices.add('三点共线，无法标出直角。');
        continue;
      }
      if ((a.dx * b.dx + a.dy * b.dy).abs() > length * 1e-6) {
        notices.add('两边不垂直，当前角不是直角。');
        continue;
      }
    }
    shapes.add((
      kind: kind,
      pts: pts,
      color: m['color'] as String?,
      fill: m['fill'] as bool? ?? (kind == 'square'),
      dashed: m['dashed'] == true,
      label: m['label'] is String
          ? gugaFillText(m['label'] as String, base)
          : null,
    ));
  }
  final labels = <({List<Offset> at, String text, String? color})>[];
  for (final raw in (p['labels'] as List?) ?? const []) {
    final m = raw as Map;
    final at = m['at'];
    final names = at is List
        ? [for (final n in at) '$n']
        : (points.containsKey(at) ? ['$at'] : ['${at[0]}', '${at[1]}']);
    final pts = [for (final n in names) points[n]];
    if (pts.any((o) => o == null)) continue;
    labels.add((
      at: pts.cast<Offset>(),
      text: gugaFillText(m['text'] as String, base),
      color: m['color'] as String?,
    ));
  }

  Rect bounds;
  if (p['view'] case final List v) {
    bounds = Rect.fromLTRB(
      (v[0] as num).toDouble(),
      (v[1] as num).toDouble(),
      (v[2] as num).toDouble(),
      (v[3] as num).toDouble(),
    );
  } else {
    final all = <Offset>[...points.values];
    for (final s in shapes) {
      all.addAll(s.pts);
      if (s.kind == 'circle') {
        final r = (s.pts[1] - s.pts[0]).distance;
        all
          ..add(s.pts[0] - Offset(r, r))
          ..add(s.pts[0] + Offset(r, r));
      }
    }
    if (all.isEmpty) {
      bounds = const Rect.fromLTRB(-1, -1, 1, 1);
    } else {
      var minX = all.first.dx, maxX = minX, minY = all.first.dy, maxY = minY;
      for (final o in all) {
        minX = math.min(minX, o.dx);
        maxX = math.max(maxX, o.dx);
        minY = math.min(minY, o.dy);
        maxY = math.max(maxY, o.dy);
      }
      final pad = math.max(maxX - minX, maxY - minY) * .04 + 1e-6;
      bounds = Rect.fromLTRB(minX - pad, minY - pad, maxX + pad, maxY + pad);
    }
  }
  return GugaGeometryModel(
    points: points,
    shapes: shapes,
    labels: labels,
    bounds: bounds,
    notices: notices.toList(),
  );
}

Widget buildGugaGeometry(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final model = computeGugaGeometry(node.props, render.controller.snapshot);
  final dark = _dark(context);
  final ios = IosColors.of(context);
  return Semantics(
    label: [
      '几何图',
      for (final s in model.shapes)
        if (s.label != null) s.label!,
      for (final l in model.labels) l.text,
    ].join('；'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _PlotBox(
          aspect: 340 / 300,
          painter: _GeometryPainter(
            model: model,
            dark: dark,
            ink: Theme.of(context).colorScheme.onSurface,
            sub: ios.secondary,
            card: gugaCellFill(dark),
          ),
        ),
        for (final notice in model.notices) Text(notice),
      ],
    ),
  );
}

class _GeometryPainter extends CustomPainter {
  _GeometryPainter({
    required this.model,
    required this.dark,
    required this.ink,
    required this.sub,
    required this.card,
  });

  final GugaGeometryModel model;
  final bool dark;
  final Color ink, sub, card;

  @override
  void paint(Canvas canvas, Size size) {
    final b = model.bounds;
    const margin = 14.0;
    final s = math.min(
      (size.width - margin * 2) / math.max(b.width, 1e-9),
      (size.height - margin * 2) / math.max(b.height, 1e-9),
    );
    final ox = (size.width - b.width * s) / 2 - b.left * s;
    final oy = (size.height + b.height * s) / 2 + b.top * s;
    Offset t(Offset p) => Offset(p.dx * s + ox, oy - p.dy * s);
    canvas.clipRect(Offset.zero & size);

    final all = model.points.values.map(t).toList();
    final centroid = all.isEmpty
        ? size.center(Offset.zero)
        : all.reduce((a, c) => a + c) / all.length.toDouble();
    Color stroke(String? c) => c == null ? ink : gugaSeriesColor(c, dark: dark);
    Paint line(String? c, {double w = 1.8}) => Paint()
      ..color = stroke(c)
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    void text(
      String str,
      Offset center,
      Color color, {
      double size = 13,
      bool italic = false,
    }) {
      final tp = _tp(str, size, color, weight: FontWeight.w700, italic: italic);
      tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));
      tp.dispose();
    }

    Path poly(List<Offset> pts) =>
        Path()..addPolygon([for (final p in pts) t(p)], true);

    // 1. 有填充的面（正方形、多边形、圆）在最底层。
    for (final sh in model.shapes) {
      if (!sh.fill) continue;
      final fill = Paint()
        ..color = sh.color == null ? card : gugaTint(sh.color, dark: dark);
      switch (sh.kind) {
        case 'polygon' || 'square':
          canvas.drawPath(poly(sh.pts), fill);
        case 'circle':
          canvas.drawCircle(
            t(sh.pts[0]),
            (sh.pts[1] - sh.pts[0]).distance * s,
            fill,
          );
      }
    }
    // 2. 线条。
    for (final sh in model.shapes) {
      final paint = line(
        sh.color,
        w: sh.kind == 'polygon' && sh.color == null ? 2.2 : 1.6,
      );
      switch (sh.kind) {
        case 'segment':
          if (sh.dashed) {
            _dashLine(canvas, t(sh.pts[0]), t(sh.pts[1]), paint);
          } else {
            canvas.drawLine(t(sh.pts[0]), t(sh.pts[1]), paint);
          }
        case 'polygon' || 'square':
          if (sh.dashed) {
            for (var i = 0; i < sh.pts.length; i++) {
              _dashLine(
                canvas,
                t(sh.pts[i]),
                t(sh.pts[(i + 1) % sh.pts.length]),
                paint,
              );
            }
          } else {
            canvas.drawPath(poly(sh.pts), paint);
          }
        case 'circle':
          canvas.drawCircle(
            t(sh.pts[0]),
            (sh.pts[1] - sh.pts[0]).distance * s,
            paint,
          );
        case 'right':
          final v = t(sh.pts[1]);
          final a = t(sh.pts[0]) - v, c = t(sh.pts[2]) - v;
          if (a.distance > 0 && c.distance > 0) {
            final ua = a / a.distance * 10, uc = c / c.distance * 10;
            canvas.drawPath(
              Path()
                ..moveTo((v + ua).dx, (v + ua).dy)
                ..lineTo((v + ua + uc).dx, (v + ua + uc).dy)
                ..lineTo((v + uc).dx, (v + uc).dy),
              line(sh.color, w: 1.4),
            );
          }
        case 'angle':
          final v = t(sh.pts[1]);
          final a = t(sh.pts[0]) - v, c = t(sh.pts[2]) - v;
          if (a.distance > 0 && c.distance > 0) {
            final start = a.direction;
            var sweep = c.direction - start;
            while (sweep > math.pi) {
              sweep -= 2 * math.pi;
            }
            while (sweep < -math.pi) {
              sweep += 2 * math.pi;
            }
            canvas.drawArc(
              Rect.fromCircle(center: v, radius: 18),
              start,
              sweep,
              false,
              line(sh.color ?? 'orange', w: 1.6),
            );
            final mid = start + sweep / 2;
            final deg = (sweep.abs() * 180 / math.pi);
            text(
              sh.label ?? '${_num((deg * 10).round() / 10)}°',
              v + Offset(math.cos(mid), math.sin(mid)) * 32,
              gugaTextColor(sh.color ?? 'orange', dark: dark),
              size: 12,
            );
          }
      }
    }
    // 3. 图形自带文字：正方形、多边形放中心，线段放中点外侧。
    for (final sh in model.shapes) {
      final label = sh.label;
      if (label == null || sh.kind == 'angle' || sh.kind == 'right') continue;
      final color = sh.color == null
          ? ink
          : gugaTextColor(sh.color, dark: dark);
      switch (sh.kind) {
        case 'polygon' || 'square':
          final c =
              sh.pts.map(t).reduce((a, b) => a + b) / sh.pts.length.toDouble();
          final side = (t(sh.pts[1]) - t(sh.pts[0])).distance;
          text(label, c, color, size: side >= 58 ? 13 : 11);
        case 'segment':
          text(label, _outside(t(sh.pts[0]), t(sh.pts[1]), centroid), color);
        case 'circle':
          text(label, t(sh.pts[0]) + const Offset(0, -12), color);
      }
    }
    // 4. 独立文字：点名放在离图形中心更远的一侧，两点放中点外侧。
    for (final l in model.labels) {
      final color = l.color == null ? ink : gugaTextColor(l.color, dark: dark);
      final Offset at;
      if (l.at.length == 1) {
        final p = t(l.at.first);
        final away = p - centroid;
        at =
            p +
            (away.distance < 1
                ? const Offset(0, -14)
                : away / away.distance * 14);
      } else {
        at = _outside(t(l.at[0]), t(l.at[1]), centroid);
      }
      text(l.text, at, color, italic: l.text.length <= 2);
    }
  }

  static Offset _outside(Offset a, Offset b, Offset centroid) {
    final mid = (a + b) / 2;
    final d = b - a;
    if (d.distance == 0) return mid;
    var n = Offset(-d.dy, d.dx) / d.distance;
    if ((mid + n - centroid).distance < (mid - n - centroid).distance) n = -n;
    return mid + n * 13;
  }

  @override
  bool shouldRepaint(_GeometryPainter old) => true;
}

/// geometry 支持的图形种类，供提示词说明使用。
String get gugaGeometryKindList => gugaGeometryKinds.keys.join('/');
