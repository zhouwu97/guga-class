part of 'plots.dart';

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
