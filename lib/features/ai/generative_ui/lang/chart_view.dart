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
