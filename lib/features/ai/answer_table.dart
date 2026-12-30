import 'dart:math' as math;

import 'package:flutter/gestures.dart' show Drag, PointerDeviceKind;
import 'package:flutter/rendering.dart'
    show RenderFittedBox, RenderInlineChildrenContainerDefaults;
import 'package:flutter/widgets.dart';

/// 用单元格实际排版宽度计入字体、缩放、行内样式和内边距。
class AnswerTable extends StatelessWidget {
  const AnswerTable({
    super.key,
    required this.children,
    required this.border,
    required this.horizontalPadding,
  });

  final List<TableRow> children;
  final TableBorder? border;
  final double Function(int column) horizontalPadding;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.hasBoundedWidth ? constraints.maxWidth : 0.0;
      final count = children.first.children.length;
      final em = MediaQuery.textScalerOf(context).scale(14);
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: width),
          // 将最少所需宽度与可用宽度中较大者作为表宽，避免按比例扩展时
          // 一列达到下限，另一列却把整表挤出屏幕。
          child: IntrinsicWidth(
            child: Stack(
              fit: StackFit.passthrough,
              children: [
                Table(
                  border: border,
                  defaultVerticalAlignment: TableCellVerticalAlignment.top,
                  defaultColumnWidth: const IntrinsicColumnWidth(),
                  columnWidths: {
                    if (width > 0)
                      for (var i = 0; i < count; i++)
                        i: _ContentColumn(
                          count <= 4 ? width : double.infinity,
                          em,
                          horizontalPadding(i),
                        ),
                  },
                  children: children,
                ),
                Positioned.fill(child: _TableDrag(viewport: width)),
              ],
            ),
          ),
        ),
      );
    },
  );
}

// Android 的 SelectableText 会先抢到横拖，导致手指落在单元格内容上时整表滑不动。
// 只在超宽表接管横向触摸，仍让文字接收点击、长按和鼠标选择。
class _TableDrag extends StatefulWidget {
  const _TableDrag({required this.viewport});
  final double viewport;

  @override
  State<_TableDrag> createState() => _TableDragState();
}

class _TableDragState extends State<_TableDrag> {
  Drag? drag;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth <= widget.viewport) {
        return const SizedBox.shrink();
      }
      final position = Scrollable.of(context).position;
      return GestureDetector(
        behavior: HitTestBehavior.translucent,
        supportedDevices: const {PointerDeviceKind.touch},
        excludeFromSemantics: true,
        onHorizontalDragStart: (details) =>
            drag = position.drag(details, () => drag = null),
        onHorizontalDragUpdate: (details) => drag?.update(details),
        onHorizontalDragEnd: (details) => drag?.end(details),
        onHorizontalDragCancel: () => drag?.cancel(),
      );
    },
  );
}

/// 伸缩括号、分式等可能要到真正布局时才有宽度，不能对其做固有尺寸查询。
/// 表格先按上次实测值排版，尺寸改变才让所在列在下一帧重新取宽。
class TableFormula extends SingleChildRenderObjectWidget {
  const TableFormula({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTableFormula();
}

class _RenderTableFormula extends RenderFittedBox {
  _RenderTableFormula() : super(fit: BoxFit.scaleDown);

  Size _natural = Size.zero;

  @override
  double computeMaxIntrinsicWidth(double height) => _natural.width;

  @override
  double computeMinIntrinsicWidth(double height) => _natural.width;

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      constraints.constrain(_natural);

  @override
  void performLayout() {
    super.performLayout();
    final measured = child!.size;
    if (_natural == measured) return;
    _natural = measured;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached) markNeedsLayout();
    });
  }
}

class _ContentColumn extends IntrinsicColumnWidth {
  const _ContentColumn(this.width, this.em, this.padding);
  final double width;
  final double em;
  final double padding;

  double _peak(Iterable<RenderBox> cells) =>
      super.maxIntrinsicWidth(cells, double.infinity);

  // 行内组件不能像正文那样折行。取最宽的一项，余下文字仍按原规则换行。
  double _inlineWidth(Iterable<RenderBox> cells) {
    var widest = 0.0;
    void visit(RenderObject node) {
      if (node is RenderInlineChildrenContainerDefaults) {
        for (
          var child = node.firstChild;
          child != null;
          child = node.childAfter(child)
        ) {
          final extent = child.getDryLayout(const BoxConstraints()).width;
          if (extent.isFinite) widest = math.max(widest, extent);
        }
        return;
      }
      node.visitChildren(visit);
    }

    cells.forEach(visit);
    return widest == 0 ? 0 : (widest + padding).ceilToDouble();
  }

  @override
  double maxIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) {
    final peak = _peak(cells);
    final inline = _inlineWidth(cells);
    if (!width.isFinite) return math.max(peak, inline);
    final text = peak - padding;
    if (text <= width / 2) return math.max(inline, peak.ceilToDouble());
    // 长列至少给约四个汉字。若最长单元格预计超过八行，优先横滑，
    // 普通文字单列至多占一个视口，避免一行长句需要来回横滑才能读完。
    final readable = padding + math.max(4 * em, text / 8);
    return math.max(inline, math.min(peak, math.min(width, readable)));
  }

  @override
  double minIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) =>
      maxIntrinsicWidth(cells, containerWidth);

  @override
  double? flex(Iterable<RenderBox> cells) {
    final text = _peak(cells) - padding;
    return text > width / 2 ? text : null;
  }
}
