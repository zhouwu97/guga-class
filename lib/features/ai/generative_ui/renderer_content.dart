part of 'renderer.dart';

// ───────────────────────── 展示组件 ─────────────────────────

Widget _buildText(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final style = node.props['style'] as String? ?? 'body';
  final subtitle = node.props['subtitle'] as String?;
  final raw = render.controller.evaluate(node.props['value']);
  final text = raw is double && raw == raw.truncateToDouble()
      ? '${raw.toInt()}'
      : '$raw';

  if (style == 'heading') {
    // icon 仍可写（兼容旧回答），但不渲染成色块；tag 作为右侧灰色小字。
    final tag = node.props['tag'] as String?;
    final secondary = Theme.of(context).colorScheme.onSurfaceVariant;
    return Semantics(
      header: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(
                child: Text(
                  text,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    height: 1.35,
                  ),
                ),
              ),
              if (tag != null && tag.isNotEmpty) ...[
                const SizedBox(width: 10),
                Text(
                  tag,
                  style: TextStyle(
                    fontSize: 13,
                    color: secondary,
                    fontFeatures: _tabularFigures,
                  ),
                ),
              ],
            ],
          ),
          if (subtitle != null && subtitle.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                subtitle,
                style: TextStyle(fontSize: 13, height: 1.45, color: secondary),
              ),
            ),
        ],
      ),
    );
  }

  if (style == 'section') {
    return Semantics(
      header: true,
      child: Text(
        text,
        style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
      ),
    );
  }
  if (style == 'caption') {
    return Text(
      text,
      style: TextStyle(fontSize: 12.5, height: 1.45, color: ios.secondary),
    );
  }
  return Text(text, style: const TextStyle(fontSize: 15, height: 1.5));
}

String _numberLabel(
  GugaRenderContext render,
  GugaUiNodeRecord node,
  num value,
  int digits,
) {
  if (render.v2 && !node.props.containsKey('digits')) {
    return gugaDisplay(value, digits: 4);
  }
  return formatGugaNumber(value.toDouble(), digits: digits);
}

Widget _buildMetric(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  final label = node.props['label'] as String;
  final digits = (node.props['digits'] as num?)?.toInt() ?? 1;
  final unit = node.props['unit'] as String?;
  final accent = node.props['accent'] == true;
  final role = node.props['color'] as String?;
  final color =
      role != null && role != 'red' && render.isConfirmed(node.props['value'])
      ? 'green'
      : role;
  final val = render.controller.evaluate(node.props['value']);
  final formatted = val is! num
      ? '$val'
      : node.props['trimZeros'] == true &&
            (!render.v2 || node.props.containsKey('digits'))
      ? gugaDisplay(val, digits: digits)
      : _numberLabel(render, node, val.toDouble(), digits);
  // 数值是数据：可按含义着色（color），accent 等同蓝色；否则普通文字色。
  final valueColor = color != null
      ? gugaTextColor(color, dark: dark)
      : accent
      ? gugaTextColor('blue', dark: dark)
      : Theme.of(context).colorScheme.onSurface;

  return Semantics(
    label: '$label $formatted${unit != null ? ' $unit' : ''}',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!render.v2 || label.isNotEmpty) ...[
          Text(label, style: TextStyle(fontSize: 12.5, color: ios.secondary)),
          const SizedBox(height: 1),
        ],
        Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: formatted,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                  color: valueColor,
                  fontFeatures: _tabularFigures,
                ),
              ),
              if (unit != null && unit.isNotEmpty)
                TextSpan(
                  text: ' $unit',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: valueColor,
                  ),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}

Widget _buildProgress(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  final label = node.props['label'] as String;
  final unit = node.props['unit'] as String? ?? '';
  final digits = (node.props['digits'] as num?)?.toInt() ?? 0;
  final rawVal = render.controller.evaluate(node.props['value']);
  final rawMax = node.props.containsKey('max')
      ? render.controller.evaluate(node.props['max'])
      : 100.0;
  final val = rawVal is num ? rawVal.toDouble() : 0.0;
  final maxV = rawMax is num && rawMax > 0 ? rawMax.toDouble() : 100.0;
  final ratio = (val / maxV).clamp(0.0, 1.0);
  final barColor = gugaSeriesColor(
    node.props['color'] as String? ?? 'blue',
    dark: dark,
  );
  final before = node.props['before'] as num?;
  final target = node.props['target'] as num?;
  final showMax = node.props['showMax'] ?? (before == null && target == null);
  String reading(num n) =>
      '${_numberLabel(render, node, n, digits)}${unit.isEmpty ? '' : ' $unit'}';
  final value = [
    if (before != null) '${reading(before)} → ',
    reading(val),
    if (target != null) ' → ${reading(target)}',
    if (showMax == true) ' / ${reading(maxV)}',
  ].join();
  Widget track(double fraction, Color color, {bool overlay = false}) =>
      LinearProgressIndicator(
        value: fraction,
        minHeight: before == null ? 8 : 5,
        borderRadius: BorderRadius.circular(5),
        stopIndicatorRadius: 0,
        trackGap: 0,
        backgroundColor: overlay ? Colors.transparent : ios.fill,
        color: color,
      );

  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        spacing: 8,
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14,
                color: before != null || showMax != true ? null : ios.secondary,
              ),
            ),
          ),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: showMax == true && node.props['color'] != 'gray'
                    ? FontWeight.w600
                    : FontWeight.w400,
                color: showMax == true && node.props['color'] != 'gray'
                    ? Theme.of(context).colorScheme.onSurface
                    : ios.secondary,
                fontFeatures: _tabularFigures,
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 5),
      if (before != null) ...[
        track(before / maxV, gugaSeriesColor('gray', dark: dark)),
        const SizedBox(height: 3),
      ],
      if (target == null)
        track(ratio, barColor)
      else
        Stack(
          children: [
            ExcludeSemantics(
              child: track(
                target / maxV,
                barColor.withValues(alpha: dark ? .45 : .30),
              ),
            ),
            track(ratio, barColor, overlay: true),
          ],
        ),
    ],
  );
}

Widget _buildCallout(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  final ink = Theme.of(context).colorScheme.onSurface;
  final secondary = Theme.of(context).colorScheme.onSurfaceVariant;
  final tone = node.props['tone'] as String? ?? 'info';
  final title = node.props['title'] as String?;
  final value = render.controller.evaluate(node.props['value']);
  final val = render.v2 ? gugaDisplay(value, digits: 4) : '$value';
  // 普通说明留白。显式指定语气的旧提示框保留原有底色。
  if (render.v2 && node.props.containsKey('tone')) {
    final role = switch (tone) {
      'success' => 'green',
      'danger' => 'red',
      'warning' => 'orange',
      _ => 'blue',
    };
    final accent = gugaTextColor(role, dark: dark);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: gugaTint(role, dark: dark),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (title != null && title.isNotEmpty)
            Text(
              title,
              style: TextStyle(
                color: accent,
                fontWeight: FontWeight.w700,
                height: 1.6,
              ),
            ),
          Text(
            val,
            style: TextStyle(
              color: title == null || title.isEmpty ? accent : ink,
              height: 1.6,
            ),
          ),
        ],
      ),
    );
  }
  // 不加彩色底框：一句粗体结论 + 一行灰色说明；只有警告类结论文字带语义色。
  final titleColor = switch (tone) {
    'warning' => gugaSeriesColor('orange', dark: dark),
    'danger' => gugaSeriesColor('red', dark: dark),
    _ => ink,
  };
  final hasTitle = title != null && title.isNotEmpty;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (hasTitle)
        Text(
          title,
          style: TextStyle(
            fontSize: 14,
            height: 1.6,
            fontWeight: FontWeight.w700,
            color: titleColor,
          ),
        ),
      Text(
        val,
        style: TextStyle(
          fontSize: 14,
          height: 1.6,
          color: hasTitle ? secondary : ink,
        ),
      ),
    ],
  );
}

Widget _buildTable(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final columns = [for (final c in (node.props['columns'] as List)) '$c'];
  final rows = node.props['rows'] as List;
  final caption = node.props['caption'] as String?;

  String formatCell(Object? expr) {
    final v = render.controller.evaluate(expr);
    if (render.v2 && v is num) return gugaDisplay(v, digits: 4);
    if (v is double) {
      return v == v.truncateToDouble()
          ? '${v.toInt()}'
          : formatGugaNumber(v, digits: 1);
    }
    return '$v';
  }

  final formattedRows = [
    for (final row in rows) [for (final cell in row as List) formatCell(cell)],
  ];

  if (columns.isNotEmpty && columns.length <= 4) {
    final border = BorderSide(color: ios.separator, width: .6);
    EdgeInsets padding(int i, {bool header = false}) =>
        EdgeInsets.fromLTRB(render.v2 && i == 0 ? 0 : 6, header ? 6 : 8, 8, 8);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (caption != null && caption.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              caption,
              style: TextStyle(fontSize: 13, color: ios.secondary),
            ),
          ),
        AnswerTable(
          horizontalPadding: (i) => padding(i).horizontal,
          border: TableBorder(
            horizontalInside: border,
            bottom: render.v2 ? BorderSide.none : border,
          ),
          children: [
            TableRow(
              children: [
                for (final (i, col) in columns.indexed)
                  Padding(
                    padding: padding(i, header: true),
                    child: Text(
                      col,
                      textAlign: TextAlign.left,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: render.v2
                            ? FontWeight.w700
                            : FontWeight.w600,
                        height: 1.35,
                      ),
                    ),
                  ),
              ],
            ),
            for (final r in formattedRows)
              TableRow(
                children: [
                  for (var i = 0; i < columns.length; i++)
                    Padding(
                      padding: padding(i),
                      child: Text(
                        i < r.length ? r[i] : '',
                        textAlign: TextAlign.left,
                        style: const TextStyle(
                          fontSize: 13.5,
                          height: 1.4,
                          fontFeatures: _tabularFigures,
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ],
    );
  }

  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (caption != null && caption.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            caption,
            style: TextStyle(fontSize: 13, color: ios.secondary),
          ),
        ),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          headingRowHeight: 38,
          dataRowMinHeight: 36,
          dataRowMaxHeight: 46,
          horizontalMargin: 10,
          columnSpacing: 18,
          border: TableBorder(
            horizontalInside: BorderSide(color: ios.separator, width: .6),
            bottom: BorderSide(color: ios.separator, width: .6),
          ),
          columns: [
            for (final col in columns)
              DataColumn(
                label: Text(
                  col,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
          ],
          rows: [
            for (final r in formattedRows)
              DataRow(
                cells: [
                  for (final cell in r)
                    DataCell(
                      Text(
                        cell,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontFeatures: _tabularFigures,
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    ],
  );
}
