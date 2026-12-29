part of 'plots.dart';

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
