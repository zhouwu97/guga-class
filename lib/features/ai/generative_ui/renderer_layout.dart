part of 'renderer.dart';

// ───────────────────────── 布局组件 ─────────────────────────

Widget _buildCard(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  final children = node.children ?? const <String>[];
  // 容器素净：纯色底 + 1px 描边，不加渐变和阴影；颜色只留给数据。
  return Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: gugaCellFill(dark),
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: gugaCardLine(dark)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, childId) in children.indexed) ...[
          if (i > 0) const SizedBox(height: 14),
          render.renderChild(childId),
        ],
      ],
    ),
  );
}

Widget _buildColumn(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final children = node.children ?? const <String>[];
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final (i, id) in children.indexed) ...[
        if (i > 0) const SizedBox(height: 12),
        render.renderChild(id),
      ],
    ],
  );
}

Widget _buildRow(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final children = node.children ?? const <String>[];
  return LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < 320 && children.length > 2) {
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [for (final id in children) render.renderChild(id)],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (i, id) in children.indexed) ...[
            if (i > 0) const SizedBox(width: 14),
            Expanded(child: render.renderChild(id)),
          ],
        ],
      );
    },
  );
}

Widget _buildGrid(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final rawCols = (node.props['columns'] as num?)?.toInt() ?? 2;
  final children = node.children ?? const <String>[];
  return LayoutBuilder(
    builder: (context, constraints) {
      final cols = constraints.maxWidth < 260 ? 1 : rawCols.clamp(1, 4);
      final rows = <Widget>[];
      for (var i = 0; i < children.length; i += cols) {
        final slice = children.skip(i).take(cols).toList();
        rows.add(
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var j = 0; j < cols; j++) ...[
                if (j > 0) const SizedBox(width: 16),
                Expanded(
                  child: j < slice.length
                      ? render.renderChild(slice[j])
                      : const SizedBox.shrink(),
                ),
              ],
            ],
          ),
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, r) in rows.indexed) ...[
            if (i > 0) const SizedBox(height: 14),
            r,
          ],
        ],
      );
    },
  );
}

Widget _buildTabs(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final labels = [
    for (final l in (node.props['labels'] as List? ?? const [])) '$l',
  ];
  final children = node.children ?? const <String>[];
  return _GugaTabsWidget(
    labels: labels,
    children: [for (final id in children) render.renderChild(id)],
  );
}

class _GugaTabsWidget extends StatefulWidget {
  const _GugaTabsWidget({required this.labels, required this.children});
  final List<String> labels;
  final List<Widget> children;

  @override
  State<_GugaTabsWidget> createState() => _GugaTabsWidgetState();
}

class _GugaTabsWidgetState extends State<_GugaTabsWidget> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    final count = math.min(widget.labels.length, widget.children.length);
    if (count == 0) return const SizedBox.shrink();
    final safeIndex = _index.clamp(0, count - 1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        CupertinoSlidingSegmentedControl<int>(
          groupValue: safeIndex,
          children: {
            for (var i = 0; i < count; i++)
              i: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Text(
                  widget.labels[i],
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          },
          onValueChanged: (v) {
            if (v != null) setState(() => _index = v);
          },
        ),
        const SizedBox(height: 12),
        widget.children[safeIndex],
      ],
    );
  }
}

Widget _buildDivider(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) => Divider(height: 1, thickness: .7, color: IosColors.of(context).separator);
