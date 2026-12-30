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
part 'function_plot.dart';
part 'geometry_view.dart';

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
