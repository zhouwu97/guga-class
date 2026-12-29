part of 'renderer.dart';

// ───────────────────────── 图表组件 ─────────────────────────

Widget _buildDonutChart(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  final digits = (node.props['digits'] as num?)?.toInt() ?? 1;
  final unit = node.props['unit'] as String?;
  final centerLabel = node.props['centerLabel'] as String? ?? '';
  final centerRaw = render.controller.evaluate(node.props['center']);
  if (centerRaw is! num || !centerRaw.isFinite) {
    throw const GugaUiProtocolException('donut_chart 中心值必须为有限数字');
  }
  final centerText = _numberLabel(render, node, centerRaw.toDouble(), digits);

  final series = <({String label, double value, Color color})>[];
  for (final raw in node.props['series'] as List) {
    final s = raw as Map;
    final v = render.controller.evaluate(s['value']);
    if (v is! num || !v.isFinite || v < 0) {
      throw const GugaUiProtocolException('donut_chart 系列值必须为非负有限数字');
    }
    series.add((
      label: s['label'] as String,
      value: v.toDouble(),
      color: gugaSeriesColor(s['color'] as String?, dark: dark),
    ));
  }

  final percent = render.v2 && node.props['percent'] == true;
  final total = series.fold<double>(0, (sum, s) => sum + s.value);
  final center = percent ? '$centerText${unit ?? ""}' : centerText;
  Widget ring(double size) => SizedBox.square(
    dimension: size,
    child: Stack(
      alignment: Alignment.center,
      children: [
        CustomPaint(
          size: Size.square(size),
          painter: _DonutChartPainter(
            values: [for (final s in series) (s.value, s.color)],
            trackColor: ios.fill,
            strokeWidth: size * .145,
          ),
        ),
        SizedBox(
          width: size * .62,
          height: size * .61,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  center,
                  style: TextStyle(
                    fontSize: percent ? 23 : 21,
                    fontWeight: FontWeight.w700,
                    fontFeatures: _tabularFigures,
                  ),
                ),
                if (centerLabel.isNotEmpty)
                  Text(
                    centerLabel,
                    style: TextStyle(fontSize: 10.5, color: ios.secondary),
                  ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
  final legend = Column(
    mainAxisSize: MainAxisSize.min,
    spacing: 10,
    children: [
      for (final s in series)
        Row(
          spacing: 7,
          children: [
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(color: s.color, shape: BoxShape.circle),
            ),
            Expanded(
              flex: 3,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.label,
                    style: const TextStyle(fontSize: 13.5, height: 1.35),
                  ),
                  if (percent)
                    Text(
                      '${_numberLabel(render, node, s.value, digits)}${unit != null && unit.isNotEmpty ? ' $unit' : ''}',
                      style: TextStyle(fontSize: 12.5, color: ios.secondary),
                    ),
                ],
              ),
            ),
            Flexible(
              flex: 2,
              child: Align(
                alignment: Alignment.centerRight,
                child: Text(
                  percent
                      ? (total > 0
                            ? '${gugaDisplay(s.value / total * 100, digits: 1)}%'
                            : '—')
                      : '${_numberLabel(render, node, s.value, digits)}${unit != null && unit.isNotEmpty ? ' $unit' : ''}',
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: percent ? FontWeight.w600 : FontWeight.w400,
                    fontFeatures: _tabularFigures,
                  ),
                ),
              ),
            ),
          ],
        ),
    ],
  );
  return Semantics(
    label: '环形图 $centerLabel $center',
    child: LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth < 275 ||
            MediaQuery.textScalerOf(context).scale(14) > 17) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [ring(math.min(128, box.maxWidth)), legend],
          );
        }
        return Row(
          spacing: 14,
          children: [
            ring((box.maxWidth * .40).clamp(100, 135)),
            Expanded(child: legend),
          ],
        );
      },
    ),
  );
}

class _DonutChartPainter extends CustomPainter {
  const _DonutChartPainter({
    required this.values,
    required this.trackColor,
    required this.strokeWidth,
  });

  final List<(double, Color)> values;
  final Color trackColor;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) - strokeWidth) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..color = trackColor;
    canvas.drawCircle(center, radius, trackPaint);

    final total = values.fold<double>(0.0, (sum, e) => sum + e.$1);
    if (total <= 0) return;

    var startAngle = -math.pi / 2;
    for (final (v, color) in values) {
      if (v <= 0) continue;
      final sweep = (v / total) * math.pi * 2;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.butt
        ..color = color;
      canvas.drawArc(rect, startAngle, sweep, false, paint);
      startAngle += sweep;
    }
  }

  @override
  bool shouldRepaint(_DonutChartPainter old) =>
      old.values != values ||
      old.trackColor != trackColor ||
      old.strokeWidth != strokeWidth;
}

Widget _buildBarChart(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  final title = node.props['title'] as String?;
  final digits = (node.props['digits'] as num?)?.toInt() ?? 1;
  final unit = node.props['unit'] as String? ?? '';
  final rows = <({String label, double value, Color color})>[];
  final limit = node.props.containsKey('max')
      ? render.controller.evaluate(node.props['max'])
      : null;
  if (limit != null && (limit is! num || !limit.isFinite || limit <= 0)) {
    throw const GugaUiProtocolException('量程必须为正数');
  }
  var maxVal = (limit as num?)?.toDouble() ?? 0.0;
  for (final raw in node.props['series'] as List) {
    final s = raw as Map;
    final v = render.controller.evaluate(s['value']);
    if (v is! num || !v.isFinite || v < 0) {
      throw const GugaUiProtocolException('bar_chart 值必须为非负有限数字');
    }
    final d = v.toDouble();
    if (limit != null && d > maxVal) {
      throw const GugaUiProtocolException('数据超过固定量程');
    }
    if (d > maxVal) maxVal = d;
    rows.add((
      label: s['label'] as String,
      value: d,
      color: gugaSeriesColor(s['color'] as String?, dark: dark),
    ));
  }

  final ranked = render.v2 && node.props['ranked'] == true;
  // 用原下标打破平局，保持同分项在每次联动时的相对次序。
  final order = List.generate(rows.length, (i) => i);
  if (ranked) {
    order.sort((a, b) {
      final byValue = rows[b].value.compareTo(rows[a].value);
      return byValue != 0 ? byValue : a.compareTo(b);
    });
  }
  final ranks = <int>[];
  for (final (i, idx) in order.indexed) {
    ranks.add(
      i > 0 && rows[order[i - 1]].value == rows[idx].value ? ranks.last : i + 1,
    );
  }

  final stacked =
      MediaQuery.textScalerOf(context).scale(14) > 17 ||
      rows.any((r) => r.label.runes.length > 7);
  Widget bar(int i) {
    final r = rows[order[i]];
    final gain = ranked && r.value > 0 ? '+' : '';
    final value =
        '$gain${_numberLabel(render, node, r.value, digits)}${unit.isEmpty ? '' : ' $unit'}';
    final label = Text(
      r.label,
      style: const TextStyle(fontSize: 13.5, height: 1.4),
    );
    final number = Text(
      value,
      textAlign: TextAlign.end,
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: ranked
            ? gugaTextColor('green', dark: dark)
            : Theme.of(context).colorScheme.onSurface,
        fontFeatures: _tabularFigures,
      ),
    );
    final track = ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Container(
        height: ranked ? 17 : 12,
        color: ios.fill,
        alignment: Alignment.centerLeft,
        child: AnimatedFractionallySizedBox(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 150),
          alignment: Alignment.centerLeft,
          widthFactor: maxVal <= 0 ? 0 : (r.value / maxVal).clamp(0.0, 1.0),
          child: Container(
            color: ranked && ranks[i] > 1
                ? r.color.withValues(alpha: .48)
                : r.color,
          ),
        ),
      ),
    );
    final rank = Text(
      '${ranks[i]}',
      style: TextStyle(
        fontSize: 13.5,
        color: ios.secondary,
        fontFeatures: _tabularFigures,
      ),
    );
    return Semantics(
      label:
          '${ranked ? "第${ranks[i]}名，" : ""}${r.label} $value，量程 ${render.v2 ? gugaDisplay(maxVal, digits: 4) : maxVal}',
      excludeSemantics: true,
      child: LayoutBuilder(
        builder: (context, bounds) {
          // 比较时所有轨道必须等宽。窄列或大字体将整组标签移到条上方。
          if (stacked || bounds.maxWidth < 270) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              spacing: 5,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    if (ranked) rank,
                    Expanded(flex: 2, child: label),
                    Flexible(
                      child: Align(
                        alignment: Alignment.topRight,
                        child: number,
                      ),
                    ),
                  ],
                ),
                track,
              ],
            );
          }
          return Row(
            spacing: 8,
            children: [
              if (ranked) SizedBox(width: 20, child: rank),
              SizedBox(width: bounds.maxWidth * .24, child: label),
              Expanded(child: track),
              SizedBox(width: bounds.maxWidth * .22, child: number),
            ],
          );
        },
      ),
    );
  }

  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    spacing: ranked ? 14 : 10,
    children: [
      if (title != null && title.isNotEmpty)
        Text(
          title,
          style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
        ),
      for (var i = 0; i < order.length; i++) bar(i),
    ],
  );
}

Widget _buildLineChart(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  final title = node.props['title'] as String?;
  final digits = (node.props['digits'] as num?)?.toInt() ?? 1;
  final unit = node.props['unit'] as String? ?? '';
  final color = gugaSeriesColor(
    node.props['color'] as String? ?? 'blue',
    dark: dark,
  );
  final stroke = GugaLineStyle(node.props, GugaLineStyle.chartWidth);
  final points = <({String label, double value})>[];
  for (final raw in node.props['points'] as List) {
    final p = raw as Map;
    final v = render.controller.evaluate(p['value']);
    if (v is! num || !v.isFinite) {
      throw const GugaUiProtocolException('line_chart 点位必须为有限数字');
    }
    points.add((label: p['label'] as String, value: v.toDouble()));
  }

  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (title != null && title.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            title,
            style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
          ),
        ),
      // 始终显示整条曲线。按实际文字宽度稀疏刻度，保留首尾和全部读屏值。
      if (points.isNotEmpty)
        LayoutBuilder(
          builder: (context, bounds) {
            final labels = [
              for (final p in points)
                '${p.label}\n${_numberLabel(render, node, p.value, digits)}$unit',
            ];
            final style = DefaultTextStyle.of(context).style.copyWith(
              fontSize: 11.5,
              color: ios.secondary,
              fontFeatures: _tabularFigures,
            );
            final measure = TextPainter(
              text: TextSpan(text: labels.join('\n'), style: style),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
            )..layout();
            final width = measure.width.ceilToDouble() + 6;
            measure.dispose();
            final last = labels.length - 1;
            final count = math.min(
              labels.length,
              bounds.hasBoundedWidth
                  ? math.max(2, (bounds.maxWidth / width).floor())
                  : labels.length,
            );
            final stride = count == 1 ? 1 : (last / (count - 1)).ceil();
            final cell = math.min(width, bounds.maxWidth / math.min(2, count));
            return Semantics(
              label: [
                if (stroke.explicit) stroke.describe('折线'),
                ...labels,
              ].join('，'),
              excludeSemantics: true,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 110,
                    child: CustomPaint(
                      painter: _LineChartPainter(
                        values: [for (final p in points) p.value],
                        lineColor: color,
                        stroke: stroke,
                        gridColor: ios.separator,
                        inset: cell / 2,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Stack(
                    children: [
                      for (var i = 0; i <= last; i++)
                        if (i == last || i % stride == 0 && i + stride <= last)
                          Align(
                            alignment: Alignment(
                              last == 0 ? 0 : 2 * i / last - 1,
                              0,
                            ),
                            child: SizedBox(
                              width: cell,
                              child: Text(
                                labels[i],
                                textAlign: TextAlign.center,
                                style: style,
                              ),
                            ),
                          ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      if (stroke.explicit)
        GugaLineLegend([(label: '折线', color: color, style: stroke)]),
    ],
  );
}

class _LineChartPainter extends CustomPainter {
  const _LineChartPainter({
    required this.values,
    required this.lineColor,
    required this.stroke,
    required this.gridColor,
    required this.inset,
  });

  final List<double> values;
  final Color lineColor;
  final GugaLineStyle stroke;
  final Color gridColor;
  final double inset;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = .6;
    for (var i = 0; i <= 2; i++) {
      final y = size.height * i / 2;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final minV = values.reduce(math.min);
    final maxV = values.reduce(math.max);
    final span = (maxV - minV).abs() < 1e-9 ? 1.0 : (maxV - minV);
    const padY = 10.0;
    final usableH = math.max(1.0, size.height - padY * 2);

    final pts = <Offset>[];
    for (var i = 0; i < values.length; i++) {
      final x = values.length == 1
          ? size.width / 2
          : (size.width - inset * 2) * i / (values.length - 1) + inset;
      final norm = (values[i] - minV) / span;
      final y = size.height - padY - norm * usableH;
      pts.add(Offset(x, y));
    }

    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (var i = 1; i < pts.length; i++) {
      path.lineTo(pts[i].dx, pts[i].dy);
    }
    canvas.drawPath(
      stroke.dashed ? gugaDashedPath(path) : path,
      Paint()
        ..color = lineColor
        ..strokeWidth = stroke.width
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round,
    );

    final dotPaint = Paint()..color = lineColor;
    for (final pt in pts) {
      canvas.drawCircle(pt, 4, dotPaint);
    }
  }

  @override
  bool shouldRepaint(_LineChartPainter old) =>
      old.values != values ||
      old.lineColor != lineColor ||
      old.stroke.width != stroke.width ||
      old.stroke.dashed != stroke.dashed ||
      old.gridColor != gridColor ||
      old.inset != inset;
}
