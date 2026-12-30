import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../ui.dart';
import '../generative_ui/renderer.dart' show gugaTextColor;
import 'trace_lesson.dart';

/// 只画调用方交给本帧的值，不向后读取预测结果。点位只随图本身改变。
class TraceGraph extends StatelessWidget {
  const TraceGraph({
    super.key,
    required this.data,
    required this.values,
    required this.active,
    required this.links,
  });

  final TraceCase data;
  final List<String> values;
  final List<int> active, links;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    final paper = ios.dark ? ios.page : Colors.white;
    final blue = gugaTextColor('blue', dark: ios.dark);
    final n = data.labels.length;
    final edges = data.edges;
    final scale =
        MediaQuery.textScalerOf(context).scale(14).clamp(14.0, 16.1) / 14;
    final labelStyle = DefaultTextStyle.of(
      context,
    ).style.copyWith(fontSize: 14, height: 1.2, fontWeight: FontWeight.w600);
    final valueStyle = labelStyle.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w500,
    );
    double measure(String s) => s.contains('\n')
        ? double.infinity
        : TextPainter.computeWidth(
            text: TextSpan(text: s, style: labelStyle),
            textDirection: Directionality.of(context),
          );
    final widths = data.labels.map(measure).toList();
    final diameter = widths.any((w) => w > 42 && w <= 60) ? 74.0 : 56.0;
    final radius = diameter * scale / 2;
    // 不把长路径挤进圆内。整张图统一用短标题，完整状态列在下方。
    final details =
        widths.any((w) => w > 60) ||
        values.any((value) => measure(value) > diameter - 18);
    final order = _ringOrder(n, edges);
    final direction = data.directed ? '→' : '—';
    String edgeText(int i) {
      final e = edges[i];
      final from = data.labels[e.from], to = data.labels[e.to];
      final pair = '$from $direction $to';
      if (e.label.isEmpty ||
          e.label == pair ||
          e.label == '$from$direction$to') {
        return pair;
      }
      return '$pair   ${e.label}';
    }

    Widget line(String s, bool selected) => Text(
      s,
      style: TextStyle(
        fontSize: 14,
        height: 1.55,
        color: selected ? blue : ink,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
      ),
    );
    Widget node(int i, Offset center) {
      final selected = active.contains(i);
      final title = widths[i] > 60 ? '#${i + 1}' : data.labels[i];
      final value = values[i];
      return Positioned.fromRect(
        rect: Rect.fromCircle(center: center, radius: radius),
        child: Semantics(
          key: ValueKey('trace-node-$i'),
          excludeSemantics: true,
          selected: selected,
          label: '${data.labels[i]}，$value',
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: 5 * scale),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: selected ? blue : paper,
              border: Border.all(
                color: selected ? blue : ios.secondary,
                width: 1.3,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  style: labelStyle.copyWith(color: selected ? paper : ink),
                ),
                if (!details && value.isNotEmpty)
                  Text(
                    value,
                    maxLines: 1,
                    style: valueStyle.copyWith(
                      color: selected ? paper : ios.secondary,
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final span = n < 2
            ? 0.0
            : (diameter + 52) * scale / math.sin(math.pi / n);
        final w = math.max(span + 2 * radius + 8, math.min(available, 520.0));
        // 同一点的自环从内向外依次绘制，三次贝塞尔弧占控制点高度的 3/4。
        final loops = List.filled(n, 0);
        for (final e in edges) {
          if (e.from == e.to) loops[e.from]++;
        }
        final count = loops.reduce(math.max);
        final pad = count == 0 ? 0.0 : _loopHeight(count - 1) * .75;
        final h = (n < 3 ? pad : span + 2 * pad) + 2 * radius + 8;
        final center = Offset(w / 2, n < 3 ? radius + 4 + pad : h / 2);
        final points = [
          for (final slot in order)
            if (n == 1)
              center
            else
              center +
                  Offset(
                    -(w / 2 - radius - 4) * math.cos(2 * math.pi * slot / n),
                    -span / 2 * math.sin(2 * math.pi * slot / n),
                  ),
        ];
        final paths = _segments(edges, points, radius, center.dy);
        final occupied = [
          for (final p in points)
            Rect.fromCircle(center: p, radius: radius + 2),
        ];
        final labels = <Widget>[];
        final missing = <int>[];
        for (final (i, e) in edges.indexed) {
          if (e.label.isEmpty || e.from == e.to) {
            missing.add(i);
            continue;
          }
          final width = math.max(20.0, measure(e.label) + 8) * scale;
          final rect = width > 68 * scale
              ? null
              : _place(
                  paths,
                  i,
                  Size(width, 21 * scale),
                  occupied,
                  data.directed,
                );
          if (rect == null) {
            missing.add(i);
            continue;
          }
          occupied.add(rect.inflate(3));
          final selected = links.contains(i);
          labels.add(
            Positioned.fromRect(
              rect: rect,
              child: Semantics(
                key: ValueKey('trace-edge-$i'),
                label: '边 ${edgeText(i)}',
                excludeSemantics: true,
                selected: selected,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: selected ? blue : paper,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Center(
                    child: Text(
                      e.label,
                      maxLines: 1,
                      style: valueStyle.copyWith(color: selected ? paper : ink),
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        // 简图上能直接读出的边权无需在图下重复列出。
        final needsList =
            w > available || missing.isNotEmpty || edges.length > 6;
        final summary = <int>{
          if (needsList) ...links,
          if (missing.length <= 3) ...missing,
        };
        Widget legend(int i, {bool expanded = false}) {
          final selected = links.contains(i);
          final text = line(edgeText(i), selected);
          if (!missing.contains(i) || expanded && summary.contains(i)) {
            return ExcludeSemantics(child: text);
          }
          return Semantics(
            key: ValueKey('trace-edge-$i'),
            label: '边 ${edgeText(i)}',
            selected: selected,
            excludeSemantics: true,
            child: text,
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.15,
                  child: SizedBox(
                    width: w,
                    height: h,
                    child: CustomPaint(
                      painter: _Connections(
                        paths,
                        data.directed,
                        links,
                        paper,
                        ios.secondary.withValues(alpha: .72),
                        blue,
                      ),
                      child: Stack(
                        children: [
                          ...labels,
                          for (final (i, point) in points.indexed)
                            node(i, point),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (w > available)
              Text(
                '左右滑动查看全图',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: ios.secondary),
              ),
            if (details)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(
                  spacing: 16,
                  runSpacing: 4,
                  children: [
                    for (var i = 0; i < n; i++)
                      line(
                        '${widths[i] > 60 ? "#${i + 1}  " : ""}${data.labels[i]}   ${values[i]}',
                        active.contains(i),
                      ),
                  ],
                ),
              ),
            if (summary.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(
                  spacing: 16,
                  runSpacing: 4,
                  children: [for (final i in summary) legend(i)],
                ),
              ),
            if (edges.isNotEmpty && needsList)
              IosDisclosure(
                title: '查看全部 ${edges.length} 条连线',
                expandedTitle: '收起连线',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < edges.length; i++)
                      legend(i, expanded: true),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

// 最多 10 个点。固定第一个点在左侧，交换其他位置来减少交叉。
List<int> _ringOrder(int n, List<TraceEdge> edges) {
  final slots = List.generate(n, (i) => i);
  int crossings() {
    var total = 0;
    for (final (i, edge) in edges.indexed) {
      final a = slots[edge.from], b = slots[edge.to];
      final lo = math.min(a, b), hi = math.max(a, b);
      for (var j = 0; j < i; j++) {
        final u = slots[edges[j].from], v = slots[edges[j].to];
        if (u == a || u == b || v == a || v == b) continue;
        if ((lo < u && u < hi) != (lo < v && v < hi)) total++;
      }
    }
    return total;
  }

  var best = crossings();
  for (var i = 1; i < n && best > 0; i++) {
    for (var j = i + 1; j < n && best > 0; j++) {
      final a = slots[i], b = slots[j];
      slots[i] = b;
      slots[j] = a;
      final count = crossings();
      if (count < best) {
        best = count;
      } else {
        slots[i] = a;
        slots[j] = b;
      }
    }
  }
  return slots;
}

double _loopHeight(int lane) => 44.0 + lane * 12;

typedef _Segment = ({Offset from, Offset to, double loop});

// 正反向和重边共用一组平行线，在圆周处截断，箭头不会被顶点盖住。
List<_Segment> _segments(
  List<TraceEdge> edges,
  List<Offset> points,
  double r,
  double middle,
) {
  final groups = <(int, int), List<int>>{};
  for (final (i, e) in edges.indexed) {
    final pair = (math.min(e.from, e.to), math.max(e.from, e.to));
    (groups[pair] ??= []).add(i);
  }
  return List.generate(edges.length, (i) {
    final e = edges[i];
    final group = groups[(math.min(e.from, e.to), math.max(e.from, e.to))]!;
    if (e.from == e.to) {
      final node = points[e.from];
      final sign = node.dy <= middle ? -1.0 : 1.0;
      final anchor = node + Offset(0, sign * (r - 1));
      return (
        from: anchor - const Offset(11, 0),
        to: anchor + const Offset(11, 0),
        loop: sign * _loopHeight(group.indexOf(i)),
      );
    }
    final lane = group.length == 1
        ? 0.0
        : group.indexOf(i) / (group.length - 1) - .5;
    final shift = lane * r * (e.from < e.to ? 1 : -1);
    final a = points[e.from], b = points[e.to];
    final d = (b - a) / (b - a).distance;
    final offset = Offset(-d.dy, d.dx) * shift;
    final trim = d * (math.sqrt(r * r - shift * shift) + 1);
    return (from: a + offset + trim, to: b + offset - trim, loop: 0.0);
  });
}

// 标注沿本边寻找空位。交叉处和过长的标注移到图下，避免误认边权。
Rect? _place(
  List<_Segment> paths,
  int i,
  Size size,
  List<Rect> occupied,
  bool directed,
) {
  final p = paths[i];
  final d = p.to - p.from;
  final end = directed ? p.to - d / d.distance * 10 : p.to;
  for (final t in [.5, .35, .65, .2, .8]) {
    final rect = Offset.lerp(p.from, end, t)! - size.center(Offset.zero) & size;
    if (occupied.any(rect.overlaps) || directed && rect.contains(end)) continue;
    bool crosses(_Segment other) {
      if (other == p ||
          !Rect.fromPoints(other.from, other.to).inflate(2).overlaps(rect)) {
        return false;
      }
      final v = other.to - other.from;
      final c = rect.center - other.from;
      return (v.dx * c.dy - v.dy * c.dx).abs() <=
          (v.dx.abs() * (size.height + 4) + v.dy.abs() * (size.width + 4)) / 2;
    }

    if (!paths.any(crosses)) return rect;
  }
  return null;
}

class _Connections extends CustomPainter {
  const _Connections(
    this.paths,
    this.directed,
    this.links,
    this.paper,
    this.line,
    this.blue,
  );
  final List<_Segment> paths;
  final bool directed;
  final List<int> links;
  final Color paper, line, blue;

  @override
  void paint(Canvas canvas, Size size) {
    final brush = Paint()..strokeCap = StrokeCap.round;
    for (final selected in [false, true]) {
      for (final (i, p) in paths.indexed) {
        if (links.contains(i) != selected) continue;
        if (p.loop != 0) {
          final arc = Path()
            ..moveTo(p.from.dx, p.from.dy)
            ..cubicTo(
              p.from.dx - 18,
              p.from.dy + p.loop,
              p.to.dx + 18,
              p.to.dy + p.loop,
              p.to.dx,
              p.to.dy,
            );
          canvas.drawPath(
            arc,
            brush
              ..style = PaintingStyle.stroke
              ..color = selected ? blue : line
              ..strokeWidth = selected ? 2.8 : 1.3,
          );
          brush.style = PaintingStyle.fill;
        } else {
          if (selected) {
            canvas.drawLine(
              p.from,
              p.to,
              brush
                ..color = paper
                ..strokeWidth = 6,
            );
          }
          brush
            ..color = selected ? blue : line
            ..strokeWidth = selected ? 2.8 : 1.3;
          canvas.drawLine(p.from, p.to, brush);
        }
        if (!directed) continue;
        final tangent = p.loop == 0 ? p.to - p.from : Offset(-18, -p.loop);
        final d = tangent / tangent.distance;
        final base = p.to - d * 9, wing = Offset(-d.dy, d.dx) * 4.5;
        canvas.drawPath(
          Path()
            ..moveTo(p.to.dx, p.to.dy)
            ..lineTo(base.dx + wing.dx, base.dy + wing.dy)
            ..lineTo(base.dx - wing.dx, base.dy - wing.dy)
            ..close(),
          brush,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_Connections old) =>
      old.paths != paths ||
      old.links != links ||
      old.directed != directed ||
      old.paper != paper ||
      old.line != line ||
      old.blue != blue;
}
