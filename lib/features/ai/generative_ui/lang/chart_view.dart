part of 'lang_view.dart';

// 分类色按固定次序分配，不随数值大小变化。两套色值分别在浅色卡片底
// 和深色卡片底上核对过明度、对比度与色觉区分度。
// 第六种灰色仅用于饼图的末项或汇总项。
const _chartLight = [
  0xFF346BD9,
  0xFFC9731E,
  0xFF7A55D3,
  0xFF36A18C,
  0xFFBB3444,
  0xFF9299A6,
];
const _chartDark = [
  0xFF4B8DF0,
  0xFFD9822B,
  0xFF9B7BEA,
  0xFF2FA48C,
  0xFFE2606E,
  0xFF7C8494,
];
Color _chartColor(BuildContext context, int index) =>
    Color((IosColors.of(context).dark ? _chartDark : _chartLight)[index]);

/// 数据表和本机搜索使用相同的精度和分组。
String chartReading(GugaChartData data, double? v) {
  if (v == null) return '—';
  final text = data.digits != null
      ? formatGugaNumber(v, digits: data.digits!)
      : v.abs() >= 1e15 || v != 0 && v.abs() < 1e-4
      ? v.toStringAsExponential(3)
      : gugaDisplay(v, digits: 4);
  final dot = text.indexOf('.');
  final head = dot < 0 ? text : text.substring(0, dot);
  if (!RegExp(r'^-?\d{5,}$').hasMatch(head)) return text;
  final grouped = head.replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => ',');
  return dot < 0 ? grouped : '$grouped${text.substring(dot)}';
}

/// 刻度值用“万”“亿”缩写，读数仍给完整数值。
String _axisText(double v, double step) {
  if (v == 0) return '0';
  final a = v.abs();
  if (a >= 1e13 || a < 1e-4 || step < 1e-5) return v.toStringAsExponential(2);
  final (scale, tail) = a >= 1e8
      ? (1e8, '亿')
      : a >= 1e4
      ? (1e4, '万')
      : (1.0, '');
  // 2.5 × 10^k 比 2 × 10^k 多一位小数。
  final digits = (1 - (math.log(step / scale) / math.ln10 + 1e-9).floor())
      .clamp(0, 8);
  final text = (v / scale).toStringAsFixed(digits);
  final short = text.contains('.')
      ? text.replaceFirst(RegExp(r'\.?0+$'), '')
      : text;
  return '$short$tail';
}

typedef _Axis = ({double min, double max, double step});

_Axis _niceAxis(double lo, double hi) {
  if (lo == 0 && hi == 0) return (min: 0, max: 1, step: .25);
  if (hi - lo < lo.abs() * 1e-3) {
    final pad = lo.abs() * .05;
    lo = lo > 0 ? math.max(0, lo - pad) : lo - pad;
    hi += pad;
  }
  final raw = (hi - lo) / 4;
  final base = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
  final factor = const [
    1,
    2,
    2.5,
    5,
    10,
  ].firstWhere((f) => f * base >= raw * .999, orElse: () => 10);
  final step = base * factor;
  return (
    min: (lo / step + 1e-9).floor() * step,
    max: (hi / step - 1e-9).ceil() * step,
    step: step,
  );
}

// 同一张图滚出再滚回时不重播。只记住内容指纹，不保留数据。
final _playedCharts = <int>{};

typedef _ChartReading = ({int? selected, bool table, int firstRow});

class _Chart extends StatefulWidget {
  const _Chart(this.data, {required this.locked, required this.path});
  final String path;
  final GugaChartData data;
  final bool locked;
  @override
  State<_Chart> createState() => _ChartState();
}

class _ChartState extends State<_Chart> with SingleTickerProviderStateMixin {
  late final _grow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 620),
    value: 1,
  );
  int? selected;
  bool table = false, _started = false;
  int firstRow = 0;
  _ChartLayout? _layout;
  GugaChartData get data => widget.data;
  String get path => widget.path;
  _ChartReading get readingState =>
      (selected: selected, table: table, firstRow: firstRow);

  @override
  void initState() {
    super.initState();
    final reading = context
        .findAncestorStateOfType<_FigurePageState>()
        ?.charts
        .remove(path);
    if (reading != null && !widget.locked) {
      if ((reading.selected ?? 0) < data.labels.length) {
        selected = reading.selected;
      }
      table = reading.table;
      if (reading.firstRow < data.labels.length) firstRow = reading.firstRow;
    }
  }

  int get _print => Object.hash(
    data.type,
    data.title,
    Object.hashAll(data.labels),
    Object.hashAll([for (final s in data.series) ...s.values]),
  );

  void _play() {
    if (MediaQuery.disableAnimationsOf(context)) {
      _grow.value = 1;
      return;
    }
    if (!_playedCharts.add(_print)) return;
    if (_playedCharts.length > 200) _playedCharts.remove(_playedCharts.first);
    // 生成中的图表只在首次可绘制时生长，闭合后不清空重播。
    _grow.forward(from: 0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) {
      if (MediaQuery.disableAnimationsOf(context)) _grow.value = 1;
      return;
    }
    _started = true;
    _play();
  }

  @override
  void didUpdateWidget(_Chart oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.data;
    if (old != data) _layout = null;
    if (widget.locked ||
        !_sameValue(old.labels, data.labels) ||
        old.round != data.round) {
      selected = null;
      firstRow = 0;
      if (widget.locked) table = false;
    }
    if (old.type != data.type) _play();
  }

  @override
  void dispose() {
    _grow.dispose();
    super.dispose();
  }

  String number(double? v) => chartReading(data, v);

  String reading(double? v) =>
      v == null || data.unit.isEmpty ? number(v) : '${number(v)} ${data.unit}';

  void _select(int? i) {
    if (i == selected) return;
    if (i != null) HapticFeedback.selectionClick();
    setState(() => selected = i);
  }

  Widget _swatch(Color color) => Container(
    width: 9,
    height: 9,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(3),
    ),
  );

  Widget _header(BuildContext context) {
    final ios = IosColors.of(context);
    final toggle = widget.locked ? null : () => setState(() => table = !table);
    final note = TextStyle(
      fontSize: 12.5,
      fontWeight: FontWeight.w400,
      color: ios.secondary,
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 3),
            child: data.title.isEmpty
                ? Text(
                    data.unit.isEmpty ? '' : '单位 ${data.unit}',
                    style: note,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  )
                : Text.rich(
                    TextSpan(
                      text: data.title,
                      children: [
                        if (data.unit.isNotEmpty)
                          TextSpan(text: '  ${data.unit}', style: note),
                      ],
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15.5,
                      height: 1.35,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
          ),
        ),
        Semantics(
          button: true,
          enabled: toggle != null,
          onTap: toggle,
          label: table ? '看图表' : '看表格',
          child: ExcludeSemantics(
            child: IosPressable(
              onTap: toggle,
              child: SizedBox.square(
                dimension: 44,
                child: Icon(
                  table ? Icons.bar_chart_rounded : Icons.table_rows_outlined,
                  size: 18,
                  color: ios.secondary,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 图例和读数共用一处。选中后数值就地出现，图形和版面都不跳动。
  Widget _legend(BuildContext context) {
    final ios = IosColors.of(context);
    final quiet = TextStyle(fontSize: 12.5, height: 1.5, color: ios.secondary);
    final i = selected;
    if (data.series.length == 1 && i == null) {
      return Text(
        widget.locked
            ? data.series.single.label
            : data.type == 'radar'
            ? '点按各项查看数值'
            : '点按或横向拖动查看数值',
        style: quiet,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    return Wrap(
      spacing: 14,
      runSpacing: 3,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (i != null)
          Text(
            data.labels[i],
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 12.5,
              height: 1.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        for (final (j, s) in data.series.indexed)
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 5,
            children: [
              _swatch(_chartColor(context, j)),
              Flexible(
                child: Text(
                  s.label,
                  style: quiet,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (i != null)
                Flexible(
                  flex: 2,
                  child: Text(
                    reading(s.values[i]),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: quiet.copyWith(
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                ),
            ],
          ),
      ],
    );
  }

  Widget _table(BuildContext context) {
    final ios = IosColors.of(context);
    final line = BorderSide(color: ios.separator, width: .6);
    Widget cell(String text, {bool head = false, bool end = false}) => Padding(
      padding: EdgeInsets.fromLTRB(end ? 14 : 0, 7, 0, 7),
      child: Text(
        text,
        textAlign: end ? TextAlign.end : TextAlign.start,
        style: TextStyle(
          fontSize: 13.5,
          fontWeight: head ? FontWeight.w600 : FontWeight.w400,
          color: head ? ios.secondary : null,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
    // 沿用聊天的纵向滚动。限制单页行数，避免翻页按钮落在数屏以外。
    const cap = 10;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: box.maxWidth),
              child: Table(
                defaultColumnWidth: const IntrinsicColumnWidth(flex: 1),
                border: TableBorder(horizontalInside: line, bottom: line),
                children: [
                  TableRow(
                    children: [
                      cell(data.axisLabel, head: true),
                      for (final s in data.series)
                        cell(s.label, head: true, end: true),
                    ],
                  ),
                  for (final (i, label)
                      in data.labels.indexed.skip(firstRow).take(cap))
                    TableRow(
                      children: [
                        cell(label),
                        for (final s in data.series)
                          cell(number(s.values[i]), end: true),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
        if (data.labels.length > cap)
          Row(
            children: [
              IconButton(
                tooltip: '上一页',
                onPressed: firstRow == 0
                    ? null
                    : () => setState(() => firstRow -= cap),
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              Expanded(
                child: Text(
                  '${firstRow + 1}–${math.min(firstRow + cap, data.labels.length)} / ${data.labels.length}',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: ios.secondary),
                ),
              ),
              IconButton(
                tooltip: '下一页',
                onPressed: firstRow + cap >= data.labels.length
                    ? null
                    : () => setState(() => firstRow += cap),
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ],
          ),
      ],
    );
  }

  Widget _round(BuildContext context) {
    final ios = IosColors.of(context);
    final values = [for (final v in data.series.single.values) v ?? 0.0];
    final total = values.fold<double>(0, (a, b) => a + b);
    final colors = [
      for (var i = 0; i < values.length; i++) _chartColor(context, i),
    ];
    String share(double v) {
      final percent = v / total * 100;
      if (percent < .05) return '<0.1%';
      if (values.length > 1 && percent >= 99.95) return '>99.9%';
      return '${gugaDisplay(percent, digits: 1)}%';
    }

    final i = selected;

    Widget center(double size) => SizedBox.square(
      dimension: size,
      child: Center(
        child: SizedBox(
          width: size * .52,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  i == null ? number(total) : share(values[i]),
                  style: const TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              Text(
                i == null
                    ? '合计${data.unit.isEmpty ? '' : ' ${data.unit}'}'
                    : data.labels[i],
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: ios.secondary),
              ),
            ],
          ),
        ),
      ),
    );

    void tap(TapUpDetails e, double size) {
      final p = e.localPosition - Offset(size / 2, size / 2);
      if (p.distance > size / 2 + 6) return;
      if (data.type == 'donut' && p.distance < (size / 2 - 3) * .62) return;
      final turn = (math.atan2(p.dy, p.dx) + math.pi / 2) % (2 * math.pi);
      var end = 0.0;
      for (final (j, v) in values.indexed) {
        end += v / total * 2 * math.pi;
        if (turn <= end) return _select(j == selected ? null : j);
      }
    }

    Widget ring(double size) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: widget.locked ? null : (e) => tap(e, size),
      child: AnimatedBuilder(
        animation: _grow,
        builder: (context, child) => CustomPaint(
          size: Size.square(size),
          painter: _RingPainter(
            values: values,
            total: total,
            colors: colors,
            hole: data.type == 'donut' ? .62 : 0,
            selected: i,
            progress: Curves.easeOutCubic.transform(_grow.value),
          ),
          child: child,
        ),
        child: data.type == 'donut' ? center(size) : null,
      ),
    );

    Widget row(int j) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.locked ? null : () => _select(j == selected ? null : j),
      child: AnimatedOpacity(
        opacity: i == null || i == j ? 1 : .45,
        duration: const Duration(milliseconds: 160),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(
            spacing: 8,
            children: [
              _swatch(colors[j]),
              Expanded(
                flex: 2,
                child: Text(
                  data.labels[j],
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13.5, height: 1.35),
                ),
              ),
              Expanded(
                flex: 2,
                child: FittedBox(
                  alignment: Alignment.centerRight,
                  fit: BoxFit.scaleDown,
                  child: Text(
                    number(values[j]),
                    textAlign: TextAlign.end,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
              // 百分比单独占一列，位数不同时数值也能右对齐。
              Expanded(
                flex: 2,
                child: FittedBox(
                  alignment: Alignment.centerRight,
                  fit: BoxFit.scaleDown,
                  child: Text(
                    share(values[j]),
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: ios.secondary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final legend = Column(
      mainAxisSize: MainAxisSize.min,
      children: [for (var j = 0; j < values.length; j++) row(j)],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final narrow =
            box.maxWidth < MediaQuery.textScalerOf(context).scale(320) ||
            values.any((value) => number(value).length > 5);
        if (narrow) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [ring(math.min(150, box.maxWidth)), legend],
          );
        }
        return Row(
          spacing: 18,
          children: [
            ring((box.maxWidth * .38).clamp(108, 150)),
            Expanded(child: legend),
          ],
        );
      },
    );
  }

  Widget _plot(BuildContext context) {
    final ios = IosColors.of(context);
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth.isFinite ? box.maxWidth : 320.0;
        final scaler = MediaQuery.textScalerOf(context);
        final style = DefaultTextStyle.of(context).style.copyWith(
          fontSize: 11,
          height: 1.2,
          color: ios.secondary,
          fontWeight: FontWeight.w400,
          fontFeatures: const [FontFeature.tabularFigures()],
        );
        // 拖动只改变选中行，复用刻度、排版和路径。
        if (_layout?.size.width != width ||
            _layout?.scaler != scaler ||
            _layout?.style != style) {
          _layout = _ChartLayout(
            data,
            width: width,
            scaler: scaler,
            style: style,
          );
        }
        final layout = _layout!;
        final colors = [
          for (var i = 0; i < data.series.length; i++) _chartColor(context, i),
        ];
        final drag = !widget.locked && data.type != 'radar';
        void pick(Offset p) => _select(layout.hit(p));
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: widget.locked
              ? null
              : (e) {
                  final i = layout.hit(e.localPosition);
                  _select(i == selected ? null : i);
                },
          onHorizontalDragStart: drag ? (e) => pick(e.localPosition) : null,
          onHorizontalDragUpdate: drag ? (e) => pick(e.localPosition) : null,
          child: AnimatedBuilder(
            animation: _grow,
            builder: (context, _) => CustomPaint(
              size: layout.size,
              painter: _ChartPainter(
                layout,
                colors: colors,
                ink: Theme.of(context).colorScheme.onSurface,
                selected: selected,
                progress: Curves.easeOutCubic.transform(_grow.value),
              ),
            ),
          ),
        );
      },
    );
  }

  String get _semantics {
    const names = {
      'bar': '柱状图',
      'line': '折线图',
      'area': '面积图',
      'pie': '饼图',
      'donut': '环形图',
      'radar': '雷达图',
    };
    String describe(GugaChartSeries s) {
      final items = [
        for (final (i, v) in s.values.take(12).indexed)
          '${data.labels[i]} ${reading(v)}',
      ].join('，');
      final more = s.values.length > 12 ? '，共 ${s.values.length} 项' : '';
      return '${s.label}：$items$more';
    }

    return [
      '${names[data.type]} ${data.title}'.trim(),
      ...data.series.map(describe),
    ].join('。');
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      _header(context),
      if (!table && !data.round) ...[
        _legend(context),
        const SizedBox(height: 8),
      ] else
        const SizedBox(height: 6),
      if (table)
        _table(context)
      else
        Semantics(
          label: _semantics,
          excludeSemantics: true,
          child: data.round ? _round(context) : _plot(context),
        ),
    ],
  );
}

/// 断开处重新起笔。插值只参与轮廓，不作为可选的采样点。
class _LineLayer {
  final line = Path(), fill = Path();
  final markers = <({int index, Offset point, bool edge})>[];

  void addRun(List<Offset> top, List<Offset> base) {
    if (top.length < 2) return;
    line.addPolygon(top, false);
    if (base.isNotEmpty) fill.addPolygon([...top, ...base.reversed], true);
  }
}

typedef _Knot = ({double x, int? index, List<double?> values});

/// 坐标、刻度和命中共用一份排版，绘制与点按不会错位。
class _ChartLayout {
  _ChartLayout(
    this.data, {
    required double width,
    required this.scaler,
    required this.style,
  }) {
    // 值域两端可能接近浮点上限，先换算坐标单位，读数仍用原值。
    final peak = data.series
        .expand((s) => s.values)
        .nonNulls
        .fold<double>(0, (a, b) => math.max(a, b.abs()));
    final extent = math.max(
      peak,
      math.max(data.range?.$1.abs() ?? 0.0, data.range?.$2.abs() ?? 0.0),
    );
    scale = extent > 1e280 || extent > 0 && extent < 1e-280 ? extent : 1;
    if (data.type == 'radar') {
      final labelSpace = text('数\n值', lines: 2).height;
      size = Size(width, data.height + math.max(36, labelSpace * 2));
      area = Offset.zero & size;
      axis = _niceAxis(0, math.max(peak, data.range?.$2 ?? 0.0) / scale);
      return;
    }
    axis = _range();
    final rows = ((axis.max - axis.min) / axis.step).round();
    for (var i = 0; i <= rows; i++) {
      final raw = axis.min + i * axis.step;
      final v = raw.abs() < axis.step * 1e-6 ? 0.0 : raw;
      final original = v * scale;
      if (!original.isFinite || v != 0 && original == 0) continue;
      final label = _axisText(original, axis.step * scale);
      if (ticks.isNotEmpty && ticks.last.$2.text?.toPlainText() == label) {
        continue;
      }
      ticks.add((v, text(label, max: math.max(20.0, width * .42))));
    }
    final gutter = ticks.map((t) => t.$2.width).reduce(math.max) + 8;
    final top = ticks.first.$2.height / 2 + 2;
    area = Rect.fromLTRB(
      gutter,
      top,
      math.max(gutter + 16, width - 4),
      top + data.height,
    );
    final names = data.labels;
    final cell = area.width / names.length;
    // 按实际落点留间距。首尾文字会向图内移动，不能只比较采样点间距。
    final wrap = names.length <= 8 && cell >= scaler.scale(22);
    final limit = wrap
        ? math.max(12.0, cell - 6)
        : math.min(area.width, scaler.scale(100));
    var bottom = 0.0;
    var next = 0.0, candidate = 0.0;
    for (var i = 0; i < names.length; i++) {
      if (x(i) < candidate) continue;
      final painter = text(names[i], max: limit, lines: wrap ? 2 : 1);
      final left = (x(i) - painter.width / 2)
          .clamp(
            math.max(0.0, area.left - 4),
            math.max(area.left, width - painter.width),
          )
          .toDouble();
      if (left < next ||
          i > 0 && i < names.length - 1 && x(i) + painter.width / 2 > width) {
        candidate = next + painter.width / 2;
        painter.dispose();
        continue;
      }
      captions.add((left, painter));
      next = left + painter.width + (wrap ? 5 : 7);
      // 密集序列无需给两次标注之间的每个点创建 TextPainter。
      candidate = next + painter.width / 2;
      bottom = math.max(bottom, painter.height);
    }
    size = Size(width, area.bottom + bottom + 8);
  }

  final GugaChartData data;
  final TextScaler scaler;
  final TextStyle style;
  late final double scale;
  late final Size size;
  late final Rect area;
  late final _Axis axis;
  final ticks = <(double, TextPainter)>[];
  final captions = <(double, TextPainter)>[];

  bool get bars => data.type == 'bar';

  TextPainter text(String s, {double? max, int lines = 1}) => TextPainter(
    text: TextSpan(text: s, style: style),
    textDirection: TextDirection.ltr,
    textAlign: TextAlign.center,
    textScaler: scaler,
    maxLines: lines,
    ellipsis: '…',
  )..layout(maxWidth: max ?? double.infinity);

  _Axis _range() {
    var lo = double.infinity, hi = double.negativeInfinity;
    if (data.stacked) {
      for (var i = 0; i < data.labels.length; i++) {
        var up = 0.0, down = 0.0;
        for (final s in data.series) {
          final raw = s.values[i];
          if (raw == null) {
            if (data.type == 'area') break;
            continue;
          }
          final v = raw / scale;
          v >= 0 ? up += v : down += v;
        }
        hi = math.max(hi, up);
        lo = math.min(lo, down);
      }
    } else {
      for (final v in data.series.expand((s) => s.values).nonNulls) {
        lo = math.min(lo, v / scale);
        hi = math.max(hi, v / scale);
      }
    }
    final length = data.type != 'line';
    if (data.range case (final a, final b)) {
      // 显式范围也要容纳全部数据，柱与面积的负数系列必须包含零线。
      lo = math.min(lo, a / scale);
      hi = math.max(hi, b / scale);
      if (!length) return _niceAxis(lo, hi);
    }
    // 柱与面积用长度表示大小，必须从零起。折线只在起伏太小时放大量程。
    if (length || lo >= 0 && lo < (hi - lo) * 1.5) {
      lo = math.min(lo, 0);
      hi = math.max(hi, 0);
    }
    return _niceAxis(lo, hi);
  }

  double get slot => area.width / data.labels.length;
  bool get _slotted => bars || data.labels.length == 1;
  double x(int i) => _slotted
      ? area.left + slot * (i + .5)
      : area.left + 6 + (area.width - 12) * i / (data.labels.length - 1);
  double y(double v) =>
      area.bottom - (v - axis.min) / (axis.max - axis.min) * area.height;

  // 每组过零都会改变上方各组的底边斜率。先插入共同的转折点，
  // 再沿正、负两侧独立描边，避免一条色带穿过其他系列。
  Iterable<_Knot> _knots() sync* {
    List<double?>? previous;
    for (var i = 0; i < data.labels.length; i++) {
      final values = <double?>[];
      var known = true;
      for (final s in data.series) {
        final raw = s.values[i];
        // 底数缺失时，依赖它的累计高度也未知。读数与表格仍取原数据。
        if (data.stacked && raw == null) known = false;
        values.add(known && raw != null ? raw / scale : null);
      }
      if (data.stacked && previous != null) {
        final left = previous;
        final crossings = <int, double>{};
        for (final (j, b) in values.indexed) {
          final a = left[j];
          if (a == null ||
              b == null ||
              a == 0 ||
              b == 0 ||
              (a < 0) == (b < 0)) {
            continue;
          }
          crossings[j] = a.abs() / (a.abs() + b.abs());
        }
        for (final t in crossings.values.toSet().toList()..sort()) {
          yield (
            x: x(i - 1) + (x(i) - x(i - 1)) * t,
            index: null,
            values: [
              for (final (j, b) in values.indexed)
                left[j] == null || b == null
                    ? null
                    : crossings[j] == t
                    ? 0.0
                    : left[j]! * (1 - t) + b * t,
            ],
          );
        }
      }
      yield (x: x(i), index: i, values: values);
      previous = values;
    }
  }

  // 路径只随布局和数据变化，生长动画每帧仅改变裁切范围。
  late final layers = _lineLayers();

  List<_LineLayer> _lineLayers() {
    final knots = _knots().toList();
    final layers = <_LineLayer>[];
    for (var j = 0; j < data.series.length; j++) {
      final layer = _LineLayer();
      layers.add(layer);
      for (final negative in [false, if (data.stacked) true]) {
        final top = <Offset>[], base = <Offset>[];
        void flush() {
          layer.addRun(top, base);
          top.clear();
          base.clear();
        }

        for (final (k, knot) in knots.indexed) {
          final v = knot.values[j];
          if (v == null || data.stacked && v != 0 && (v < 0) != negative) {
            flush();
            continue;
          }
          final left = k > 0 ? knots[k - 1].values[j] : null;
          final right = k + 1 < knots.length ? knots[k + 1].values[j] : null;
          var floor = 0.0;
          if (data.stacked) {
            if (v == 0) {
              // 零厚度的端点只收拢相邻色带，不在另一侧补出整段折线。
              final up = (left ?? 0) > 0 || (right ?? 0) > 0;
              final down = (left ?? 0) < 0 || (right ?? 0) < 0;
              if (negative ? !down : !up && down) {
                flush();
                continue;
              }
            }
            for (var m = 0; m < j; m++) {
              final lower = knot.values[m]!;
              if ((lower < 0) == negative) floor += lower;
            }
          }
          final p = Offset(knot.x, y(floor + v));
          top.add(p);
          if (data.type == 'area') base.add(Offset(knot.x, y(floor)));
          if (knot.index case final index?) {
            final edge =
                (k > 0 && left == null) ||
                (k + 1 < knots.length && right == null) ||
                knots.length == 1;
            layer.markers.add((index: index, point: p, edge: edge));
          }
        }
        flush();
      }
    }
    return layers;
  }

  // 雷达图中心、半径与各轴方向。
  Offset get center => Offset(size.width / 2, size.height / 2);
  double get radius =>
      math.max(30, math.min(size.width / 2 - 66, size.height / 2 - 28));
  Offset ray(int i) =>
      Offset.fromDirection(-math.pi / 2 + 2 * math.pi * i / data.labels.length);

  int? hit(Offset p) {
    final n = data.labels.length;
    if (data.type == 'radar') {
      final d = p - center;
      if (d.distance < 6) return null;
      final turn = (d.direction + math.pi / 2) % (2 * math.pi);
      return (turn / (2 * math.pi) * n).round() % n;
    }
    final raw = _slotted
        ? (p.dx - area.left) / slot - .5
        : (p.dx - area.left - 6) / (area.width - 12) * (n - 1);
    return raw.round().clamp(0, n - 1);
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter(
    this.at, {
    required this.colors,
    required this.ink,
    required this.selected,
    required this.progress,
  });
  final _ChartLayout at;
  final List<Color> colors;
  final Color ink;
  final int? selected;
  final double progress;
  GugaChartData get data => at.data;

  Paint _hair(double alpha, [double width = .8]) => Paint()
    ..color = ink.withValues(alpha: alpha)
    ..style = PaintingStyle.stroke
    ..strokeWidth = width;

  // 标记外圈直接擦出底色，图可以放在任意背景上。
  void _dot(Canvas canvas, Offset p, Color color, double r) => canvas
    ..drawCircle(p, r + 2, Paint()..blendMode = BlendMode.clear)
    ..drawCircle(p, r, Paint()..color = color);

  @override
  void paint(Canvas canvas, Size size) {
    if (data.type == 'radar') return _radar(canvas, size);
    final area = at.area;
    for (final (v, label) in at.ticks) {
      final y = at.y(v);
      canvas.drawLine(
        Offset(area.left, y),
        Offset(area.right, y),
        v == 0 && at.axis.min < 0 ? _hair(.42, 1) : _hair(.1),
      );
      label.paint(
        canvas,
        Offset(area.left - 8 - label.width, y - label.height / 2),
      );
    }
    for (final (x, label) in at.captions) {
      label.paint(canvas, Offset(x, area.bottom + 6));
    }
    final i = selected;
    if (i != null && !at.bars) {
      canvas.drawLine(
        Offset(at.x(i), area.top),
        Offset(at.x(i), area.bottom),
        _hair(.35, 1),
      );
    }
    final room = area.inflate(7);
    canvas.saveLayer(room, Paint());
    if (at.bars) {
      _bars(canvas);
    } else {
      canvas.clipRect(
        Rect.fromLTRB(
          room.left,
          room.top,
          room.left + room.width * progress,
          room.bottom,
        ),
      );
      _lines(canvas);
    }
    canvas.restore();
  }

  void _bars(Canvas canvas) {
    final groups = data.stacked ? 1 : data.series.length;
    final room = at.slot * (at.slot > 24 ? .66 : .78);
    final gap = groups > 1 && room / groups > 6 ? 2.0 : 0.0;
    final width = math.min(26.0, (room - gap * (groups - 1)) / groups);
    final zero = at.y(0.0.clamp(at.axis.min, at.axis.max));
    double lift(double v) => zero + (at.y(v) - zero) * progress;
    for (var i = 0; i < data.labels.length; i++) {
      final fade = selected == null || selected == i ? 1.0 : .32;
      final left = at.x(i) - (width * groups + gap * (groups - 1)) / 2;
      final lastUp = data.series.lastIndexWhere((s) => (s.values[i] ?? 0) > 0);
      final lastDown = data.series.lastIndexWhere(
        (s) => (s.values[i] ?? 0) < 0,
      );
      var up = 0.0, down = 0.0;
      for (final (j, s) in data.series.indexed) {
        final raw = s.values[i];
        if (raw == null || raw == 0) continue;
        final v = raw / at.scale;
        final from = !data.stacked
            ? 0.0
            : v > 0
            ? up
            : down;
        if (data.stacked) v > 0 ? up += v : down += v;
        var a = lift(from);
        final b = lift(from + v);
        // 堆叠段之间留出底色缝，柱脚仍贴在零线上。
        if (from != 0 && (a - b).abs() > 3) a += v > 0 ? -1.5 : 1.5;
        final x = data.stacked ? left : left + j * (width + gap);
        final rect = Rect.fromLTRB(
          x,
          math.min(a, b),
          x + width,
          math.max(a, b),
        );
        final tip = !data.stacked || j == (v > 0 ? lastUp : lastDown);
        final r = tip
            ? Radius.circular(math.min(4, math.min(width / 2, rect.height)))
            : Radius.zero;
        canvas.drawRRect(
          RRect.fromRectAndCorners(
            rect,
            topLeft: v > 0 ? r : Radius.zero,
            topRight: v > 0 ? r : Radius.zero,
            bottomLeft: v < 0 ? r : Radius.zero,
            bottomRight: v < 0 ? r : Radius.zero,
          ),
          Paint()..color = colors[j].withValues(alpha: fade),
        );
      }
    }
  }

  void _lines(Canvas canvas) {
    if (data.type == 'area') {
      for (final (j, layer) in at.layers.indexed) {
        final fill = Paint();
        if (data.stacked) {
          fill.color = colors[j].withValues(alpha: .5);
        } else {
          fill.shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              colors[j].withValues(alpha: .3),
              colors[j].withValues(alpha: .04),
            ],
          ).createShader(at.area);
        }
        canvas.drawPath(layer.fill, fill);
      }
    }
    final n = data.labels.length;
    final dots = n <= 14 && at.area.width / n > 14;
    for (final (j, layer) in at.layers.indexed) {
      final pen = Paint()
        ..color = colors[j]
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round;
      canvas.drawPath(layer.line, pen);
      for (final marker in layer.markers) {
        final chosen = marker.index == selected;
        if (chosen || dots || marker.edge) {
          _dot(canvas, marker.point, colors[j], chosen ? 4.5 : 3);
        }
      }
    }
  }

  void _radar(Canvas canvas, Size size) {
    final n = data.labels.length, c = at.center, r = at.radius;
    for (var k = 1; k <= 4; k++) {
      canvas.drawPath(
        Path()..addPolygon([
          for (var i = 0; i < n; i++) c + at.ray(i) * (r * k / 4),
        ], true),
        _hair(.13),
      );
    }
    for (var i = 0; i < n; i++) {
      final ray = at.ray(i);
      canvas.drawLine(
        c,
        c + ray * r,
        selected == i ? _hair(.5, 1.2) : _hair(.13),
      );
      final label = at.text(data.labels[i], max: 58, lines: 2);
      final p = c + ray * (r + 10);
      label.paint(
        canvas,
        Offset(
          (p.dx + (ray.dx - 1) * label.width / 2).clamp(
            0.0,
            math.max(0.0, size.width - label.width),
          ),
          (p.dy + (ray.dy - 1) * label.height / 2).clamp(
            0.0,
            math.max(0.0, size.height - label.height),
          ),
        ),
      );
    }
    canvas.saveLayer(Offset.zero & size, Paint());
    for (final (j, s) in data.series.indexed) {
      final points = [
        for (final (i, v) in s.values.indexed)
          c +
              at.ray(i) *
                  r *
                  (v! / at.scale / at.axis.max).clamp(0.0, 1.0) *
                  progress,
      ];
      final path = Path()..addPolygon(points, true);
      // 多组只画轮廓，避免叠色遮住网格和前一组的标记。
      if (data.series.length == 1) {
        canvas.drawPath(
          path,
          Paint()..color = colors[j].withValues(alpha: .14),
        );
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = colors[j]
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = 2,
      );
      for (final (i, p) in points.indexed) {
        _dot(canvas, p, colors[j], selected == i ? 4.5 : 2.6);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ChartPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.selected != selected ||
      oldDelegate.data != data ||
      oldDelegate.ink != ink ||
      oldDelegate.at != at ||
      !_sameValue(oldDelegate.colors, colors);
}

class _RingPainter extends CustomPainter {
  const _RingPainter({
    required this.values,
    required this.total,
    required this.colors,
    required this.hole,
    required this.selected,
    required this.progress,
  });
  final List<double> values;
  final double total, hole, progress;
  final List<Color> colors;
  final int? selected;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero), r = size.shortestSide / 2 - 3;
    canvas.saveLayer(Offset.zero & size, Paint());
    final cut = Paint()
      ..blendMode = BlendMode.clear
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final edges = <double>[];
    var start = -math.pi / 2;
    for (final (i, v) in values.indexed) {
      final sweep = v / total * 2 * math.pi * progress;
      final box = Rect.fromCircle(
        center: c,
        radius: r + (selected == i ? 3 : 0),
      );
      final paint = Paint()
        ..color = colors[i].withValues(
          alpha: selected == null || selected == i ? 1 : .32,
        );
      if (values.length == 1 && progress == 1) {
        canvas.drawOval(box, paint);
      } else {
        canvas.drawArc(box, start, sweep, true, paint);
        edges.add(start);
      }
      start += sweep;
    }
    if (values.length > 1) {
      for (final a in edges) {
        canvas.drawLine(c, c + Offset.fromDirection(a, r + 4), cut);
      }
    }
    if (hole > 0) {
      canvas.drawCircle(c, r * hole, Paint()..blendMode = BlendMode.clear);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.selected != selected ||
      oldDelegate.hole != hole ||
      !_sameValue(oldDelegate.values, values) ||
      !_sameValue(oldDelegate.colors, colors);
}
