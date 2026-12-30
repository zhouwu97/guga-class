part of 'teaching.dart';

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
