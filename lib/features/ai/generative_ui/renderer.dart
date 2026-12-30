import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../ios.dart';
import '../answer_table.dart';
import '../security/capabilities.dart';
import '../../workspaces/workspace.dart';
import 'actions.dart';
import 'expression.dart';
import 'line_style.dart';
import 'local_views.dart';
import 'parser.dart';
import 'plots.dart';
import 'protocol.dart';
import 'registry.dart';
import 'state.dart';
import 'svg_diagram.dart' show parseSvgColor;
import 'teaching.dart';
import 'vector_view.dart';

part 'renderer_layout.dart';
part 'renderer_content.dart';
part 'renderer_controls.dart';
part 'renderer_charts.dart';

/// 数据色（线与点），取自《咕嘎智能回答界面规范》第 4 节。
Color gugaSeriesColor(String? token, {required bool dark}) => switch (token) {
  'blue' => dark ? const Color(0xFF7EB0F7) : const Color(0xFF346BD9),
  'teal' => dark ? const Color(0xFF4CC4AC) : const Color(0xFF36A18C),
  'purple' => dark ? const Color(0xFFB59AF2) : const Color(0xFF7A55D3),
  'orange' => dark ? const Color(0xFFF0A35A) : const Color(0xFFC9731E),
  'green' => dark ? const Color(0xFF4CC4AC) : const Color(0xFF149478),
  'red' => dark ? const Color(0xFFFF8995) : const Color(0xFFBB3444),
  _ =>
    (token?.startsWith('#') == true ? parseSvgColor(token) : null) ??
        (dark ? const Color(0xFFA7ADBA) : const Color(0xFF9299A6)),
};

/// 数据色的可读文字版：用于指针、读数、坐标和公式里的彩色数字，
/// 在卡片底上对比度不低于 4.5:1（规范第 4 节第三列）。
Color gugaTextColor(String? token, {required bool dark}) => switch (token) {
  'blue' => dark ? const Color(0xFFA5C9FF) : const Color(0xFF204FA9),
  'teal' => dark ? const Color(0xFF7FDCCB) : const Color(0xFF1C6E5F),
  'purple' => dark ? const Color(0xFFCDB7FF) : const Color(0xFF6235B1),
  'orange' => dark ? const Color(0xFFFFC58B) : const Color(0xFF914408),
  'green' => dark ? const Color(0xFF81E2CE) : const Color(0xFF08614E),
  'red' => dark ? const Color(0xFFFFADB5) : const Color(0xFF982031),
  _ =>
    (token?.startsWith('#') == true ? parseSvgColor(token) : null) ??
        (dark ? const Color(0xFFC3C8D0) : const Color(0xFF4B5363)),
};

const _tabularFigures = [FontFeature.tabularFigures()];
final _placeholderRef = RegExp(r'<<([A-Za-z][A-Za-z0-9_]*)(?::[a-z]+)?>>');

/// 注册内置组件，支持的类型与 gugaSchemas 保持一致。
GugaComponentRegistry createDefaultGugaComponentRegistry() {
  return GugaComponentRegistry([
    GugaComponentSpec.fromSchema('card', _buildCard),
    GugaComponentSpec.fromSchema('column', _buildColumn),
    GugaComponentSpec.fromSchema('row', _buildRow),
    GugaComponentSpec.fromSchema('grid', _buildGrid),
    GugaComponentSpec.fromSchema('tabs', _buildTabs),
    GugaComponentSpec.fromSchema('divider', _buildDivider),
    GugaComponentSpec.fromSchema('text', _buildText),
    GugaComponentSpec.fromSchema('metric', _buildMetric),
    GugaComponentSpec.fromSchema('progress', _buildProgress),
    GugaComponentSpec.fromSchema('callout', _buildCallout),
    GugaComponentSpec.fromSchema('table', _buildTable),
    GugaComponentSpec.fromSchema('slider', _buildSlider),
    GugaComponentSpec.fromSchema('segmented', _buildSegmented),
    GugaComponentSpec.fromSchema('select', _buildSelect),
    GugaComponentSpec.fromSchema('checkbox', _buildCheckbox),
    GugaComponentSpec.fromSchema('donut_chart', _buildDonutChart),
    GugaComponentSpec.fromSchema('bar_chart', _buildBarChart),
    GugaComponentSpec.fromSchema('line_chart', _buildLineChart),
    GugaComponentSpec.fromSchema('button', _buildButton),
    GugaComponentSpec.fromSchema('cells', buildGugaCells),
    GugaComponentSpec.fromSchema('stepper', buildGugaStepper),
    GugaComponentSpec.fromSchema('lookup', buildGugaLookup),
    GugaComponentSpec.fromSchema('math', buildGugaMath),
    GugaComponentSpec.fromSchema('code', buildGugaCode),
    GugaComponentSpec.fromSchema('diagram', buildGugaDiagram),
    GugaComponentSpec.fromSchema('function_plot', buildGugaFunctionPlot),
    GugaComponentSpec.fromSchema('geometry', buildGugaGeometry),
    GugaComponentSpec.fromSchema('vector', buildGugaVector),
    GugaComponentSpec.fromSchema('matrix', buildGugaMatrix),
    GugaComponentSpec.fromSchema('graph', buildGugaGraph),
    GugaComponentSpec.fromSchema('timeline', buildGugaTimeline),
    GugaComponentSpec.fromSchema('week_grid', buildGugaWeekGrid),
  ]);
}

final GugaComponentRegistry defaultGugaComponentRegistry =
    createDefaultGugaComponentRegistry();

/// 对外主入口 Widget：解析或接入 `GugaUiController`，渐进渲染 `guga-ui` 围栏块。
/// 任何解析或节点错误均安全降级，绝不影响正常 Markdown 回复。
class GugaUiRenderer extends StatefulWidget {
  const GugaUiRenderer({
    super.key,
    required this.raw,
    required this.scopeKey,
    this.stateRegistry,
    this.registry,
    this.actionCallbacks = const GugaActionCallbacks(),
    required this.fallback,
    this.streaming = false,
    this.term,
    this.capabilities = AiCapabilityPolicy.allowAll,
  });

  final String raw;
  final String scopeKey;
  final GugaUiStateRegistry? stateRegistry;
  final GugaComponentRegistry? registry;
  final GugaActionCallbacks actionCallbacks;
  final WidgetBuilder fallback;
  final bool streaming;

  /// 本机课表，供 timeline / week_grid 取日期与课程。
  final LocalTerm? term;
  final AiCapabilityPolicy capabilities;

  @override
  State<GugaUiRenderer> createState() => _GugaUiRendererState();
}

class _GugaUiRendererState extends State<GugaUiRenderer> {
  GugaUiController? _ownedController;
  GugaUiController? _activeController;
  String? _parseError;

  @override
  void initState() {
    super.initState();
    _syncDocument();
  }

  @override
  void didUpdateWidget(GugaUiRenderer old) {
    super.didUpdateWidget(old);
    if (old.raw != widget.raw ||
        old.streaming != widget.streaming ||
        old.scopeKey != widget.scopeKey) {
      _syncDocument();
    }
  }

  void _syncDocument() {
    try {
      final doc = parseGugaUiJsonl(
        widget.raw,
        partial: widget.streaming,
        lenientNodes: true,
      );
      _parseError = null;
      if (widget.stateRegistry != null) {
        _activeController = widget.stateRegistry!.obtain(
          scopeKey: widget.scopeKey,
          document: doc,
        );
      } else if (_ownedController != null) {
        _ownedController!.mergeStreamingDocument(doc);
        _activeController = _ownedController;
      } else {
        _ownedController = GugaUiController(doc);
        _activeController = _ownedController;
      }
    } on GugaUiProtocolException catch (e) {
      // 流式中间态第一行尚未收完时保留占位；若流已结束且无可用节点则记录错误退回 fallback
      if (_activeController == null) {
        _parseError = e.message;
      }
    }
  }

  @override
  void dispose() {
    _ownedController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _activeController;
    if (controller == null) {
      if (widget.streaming) {
        return const _GugaStreamingSkeletonCard();
      }
      return widget.fallback(context);
    }

    final registry = widget.registry ?? defaultGugaComponentRegistry;
    final dispatcher = GugaActionDispatcher(callbacks: widget.actionCallbacks);

    return GugaUiDocumentView(
      controller: controller,
      registry: registry,
      dispatcher: dispatcher,
      streaming: widget.streaming,
      bannerNotice: _parseError,
      term: widget.term,
      capabilities: widget.capabilities,
    );
  }
}

/// 已持有 [GugaUiController] 时的纯原生渲染视图（便于独立 Widget 测试、预览和增量补丁）。
class GugaUiDocumentView extends StatelessWidget {
  const GugaUiDocumentView({
    super.key,
    required this.controller,
    this.registry,
    this.dispatcher = const GugaActionDispatcher(),
    this.streaming = false,
    this.bannerNotice,
    this.term,
    this.capabilities = AiCapabilityPolicy.allowAll,
  });

  final LocalTerm? term;
  final AiCapabilityPolicy capabilities;
  final GugaUiController controller;
  final GugaComponentRegistry? registry;
  final GugaActionDispatcher dispatcher;
  final bool streaming;
  final String? bannerNotice;

  @override
  Widget build(BuildContext context) {
    final reg = registry ?? defaultGugaComponentRegistry;
    return ListenableBuilder(
      listenable: controller.structure,
      builder: (context, _) {
        final doc = controller.document;
        // 仅关联共用同一变量的指针和读数，数值偶然相等不能改变颜色。
        final markStates = <String, List>{};
        for (final cells in doc.nodes.values) {
          if (cells.isDegraded || cells.type != 'cells') continue;
          final states = cells.props['states'];
          if (states is! List) continue;
          for (final mark in cells.props['marks'] as List? ?? const []) {
            if (mark['at'] case {'ref': final String name}) {
              markStates[name] = states;
            }
          }
        }
        Widget renderNode(String nodeId) {
          final node = doc.nodes[nodeId];
          if (node == null) {
            return _GugaNodePlaceholder(
              key: ValueKey('guga-placeholder-$nodeId'),
            );
          }
          if (node.isDegraded) {
            return _GugaDegradedNode(node: node);
          }
          final spec = reg.lookup(node.type);
          if (spec == null) {
            return _GugaDegradedNode(
              node: GugaUiNodeRecord(
                id: node.id,
                type: node.type,
                props: node.props,
                degradedReason: '未注册的组件类型：${node.type}',
              ),
            );
          }
          final linked = <String>{};
          Object? stepExplanation;
          bool confirmed(String ref) {
            final index = controller.get(ref);
            final states = markStates[ref]!;
            if (index is! num || index < 0 || index >= states.length) {
              return false;
            }
            final state = controller.evaluate(states[index.toInt()]);
            return state == 'cur' || state == 'pick';
          }

          Widget buildNode(BuildContext context) {
            try {
              return spec.builder(
                context,
                node,
                GugaRenderContext(
                  controller: controller,
                  dispatcher: dispatcher,
                  renderChild: renderNode,
                  confirmedRefs: linked.where(confirmed).toSet(),
                  stepExplanation: stepExplanation == null
                      ? null
                      : gugaDisplay(controller.evaluate(stepExplanation)),
                  streaming: streaming || !doc.ended,
                  capabilities: capabilities,
                  term: const {'timeline', 'week_grid'}.contains(node.type)
                      ? term
                      : null,
                ),
              );
            } catch (e) {
              return _GugaDegradedNode(
                node: GugaUiNodeRecord(
                  id: node.id,
                  type: node.type,
                  props: node.props,
                  degradedReason: '组件渲染异常：$e',
                ),
              );
            }
          }

          final dependencies = <String>{};
          void collect(Object? value) {
            if (value is Map) {
              for (final entry in value.entries) {
                if ((entry.key == 'bind' || entry.key == 'ref') &&
                    entry.value is String) {
                  dependencies.add(entry.value);
                } else {
                  collect(entry.value);
                }
              }
            } else if (value is List) {
              value.forEach(collect);
            } else if (value is String && value.contains('<<')) {
              // geometry 文字里的 <<变量>> 也要随状态刷新。
              for (final m in _placeholderRef.allMatches(value)) {
                dependencies.add(m[1]!);
              }
            }
          }

          collect(node.props);
          if (node.type == 'stepper') {
            // 只读与这一步关联的说明。说明所需的其他变量变化时也更新语义。
            final binding = node.props['bind'] as String;
            stepExplanation = doc.nodes.values
                .where((n) => !n.isDegraded && n.type == 'callout')
                .map((n) => n.props['value'])
                .where((v) => gugaUsesState(v, {binding}, doc.header.computed))
                .singleOrNull;
            collect(stepExplanation);
          }
          if (node.type == 'metric' || node.type == 'math') {
            linked.addAll(dependencies.where(markStates.containsKey));
            for (final ref in linked) {
              collect(markStates[ref]);
            }
          }
          final key = ValueKey('guga-node-${node.id}');
          if (dependencies.isEmpty) {
            return KeyedSubtree(key: key, child: buildNode(context));
          }
          return ListenableBuilder(
            key: key,
            listenable: Listenable.merge(
              dependencies.map(controller.listenableFor).toList(),
            ),
            builder: (context, _) => buildNode(context),
          );
        }

        final warnings = [
          ...doc.warnings,
          if (bannerNotice != null) bannerNotice!,
          if (controller.lastError != null) controller.lastError!,
        ];
        final types = doc.nodes.values.map((n) => n.type).toSet();
        final origin = types.contains('vector')
            ? (types.contains('lookup') ? '查找步骤由本机计算，矢量图为模型示意' : '模型示意')
            : types.contains('lookup')
            ? '查找步骤由本机计算'
            : types.intersection({
                'cells',
                'graph',
                'matrix',
                'diagram',
                'bar_chart',
                'line_chart',
                'donut_chart',
              }).isNotEmpty
            ? '模型示意'
            : null;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            renderNode(doc.header.root),
            if (origin != null)
              Padding(
                padding: const EdgeInsets.only(top: 5, left: 4),
                child: Text(
                  origin,
                  style: TextStyle(
                    fontSize: 11,
                    color: IosColors.of(context).secondary,
                  ),
                ),
              ),
            if (warnings.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6, left: 4),
                child: Text(
                  warnings.join(' · '),
                  style: TextStyle(
                    fontSize: 12,
                    color: IosColors.of(context).secondary,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

// ───────────────────────── 流式占位与降级组件 ─────────────────────────

class _GugaNodePlaceholder extends StatelessWidget {
  const _GugaNodePlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    return Container(
      height: 28,
      decoration: BoxDecoration(
        color: ios.fill,
        borderRadius: BorderRadius.circular(10),
      ),
    );
  }
}

class _GugaStreamingSkeletonCard extends StatelessWidget {
  const _GugaStreamingSkeletonCard();

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: dark ? ios.cell : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: ios.separator, width: .8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const CupertinoActivityIndicator(radius: 8),
              const SizedBox(width: 8),
              Text(
                '正在构建交互组件…',
                style: TextStyle(fontSize: 13.5, color: ios.secondary),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const _GugaNodePlaceholder(),
          const SizedBox(height: 10),
          const _GugaNodePlaceholder(),
        ],
      ),
    );
  }
}

class _GugaDegradedNode extends StatelessWidget {
  const _GugaDegradedNode({required this.node});
  final GugaUiNodeRecord node;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: ios.fill.withValues(alpha: .65),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline_rounded, size: 16, color: ios.secondary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '组件已降级（${node.type}）：${node.degradedReason ?? '参数不合法'}',
              style: TextStyle(fontSize: 12.5, color: ios.secondary),
            ),
          ),
        ],
      ),
    );
  }
}

/// 白色圆钮 + 柔和投影，与讲解组件步骤条的圆钮一致。
class _GugaThumb extends SliderComponentShape {
  const _GugaThumb({required this.dark});
  final bool dark;

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) =>
      const Size.fromRadius(11);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final canvas = context.canvas;
    canvas.drawCircle(
      center.translate(0, 1),
      11,
      Paint()
        ..color = Colors.black.withValues(alpha: dark ? .45 : .22)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
    );
    canvas.drawCircle(center, 11, Paint()..color = Colors.white);
  }
}
