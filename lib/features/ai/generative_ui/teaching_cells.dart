part of 'teaching.dart';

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
