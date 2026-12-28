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

// ───────────────────────── 交互组件 ─────────────────────────

/// 业务卡和教学图解共用轨道、滑钮及按压反馈。
SliderThemeData gugaSliderTheme(BuildContext context) {
  final ios = IosColors.of(context);
  final secondary = Theme.of(context).colorScheme.onSurfaceVariant;
  return SliderTheme.of(context).copyWith(
    trackHeight: 6,
    activeTrackColor: ios.fill,
    inactiveTrackColor: ios.fill,
    thumbColor: Colors.white,
    overlayColor: secondary.withValues(alpha: .12),
    thumbShape: _GugaThumb(dark: ios.dark),
    trackShape: const RoundedRectSliderTrackShape(),
    tickMarkShape: SliderTickMarkShape.noTickMark,
    overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
  );
}

Widget _buildSlider(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final label = node.props['label'] as String;
  final bind = node.props['bind'] as String;
  final unit = node.props['unit'] as String?;
  final dark = Theme.of(context).brightness == Brightness.dark;
  final def = render.controller.document.header.state[bind]!;
  final minV = def.min!;
  final maxV = def.max!;
  final step = def.step!;
  final divisions = ((maxV - minV) / step).round();
  final current = (render.controller.get(bind) as num).toDouble();
  // Flutter 的离散滑轨会把滑块位置也吸到最近的刻度。仅在显示非刻度值时
  // 改用连续滑轨，拖动仍由 change 按声明的步长取值。
  final position = (current - minV) / step;
  final onTick = (position - position.round()).abs() <= 1e-7;

  String displayVal(double v) {
    final s = gugaDisplay(v, digits: render.v2 ? 4 : 6);
    return unit != null && unit.isNotEmpty ? '$s $unit' : s;
  }

  void change(double raw) {
    final snapped = (minV + ((raw - minV) / step).round() * step).clamp(
      minV,
      maxV,
    );
    if ((snapped - current).abs() > 1e-9) {
      HapticFeedback.selectionClick();
      try {
        render.controller.set(bind, snapped);
      } catch (_) {}
    }
  }

  final secondary = Theme.of(context).colorScheme.onSurfaceVariant;
  // 离散参数提供无需拖动的 ± 调节（中性描边，不用主色）。
  final plain = node.props['plainTrack'] == true;
  final discrete = !plain && divisions >= 2 && divisions <= 30;
  Widget stepButton(bool up) {
    final enabled = up ? current < maxV : current > minV;
    return IconButton(
      tooltip: up ? '下一步' : '上一步',
      style: IconButton.styleFrom(
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        disabledForegroundColor: secondary.withValues(alpha: .4),
        side: BorderSide(color: gugaCardLine(dark)),
        minimumSize: const Size(32, 32),
        fixedSize: const Size(32, 32),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
      icon: Icon(
        up ? Icons.chevron_right_rounded : Icons.chevron_left_rounded,
        size: 20,
      ),
      onPressed: enabled ? () => change(current + (up ? step : -step)) : null,
    );
  }

  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (!plain || label.isNotEmpty)
        Row(
          children: [
            Expanded(child: Text(label, style: const TextStyle(fontSize: 14))),
            Text(
              displayVal(current),
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                fontFeatures: _tabularFigures,
              ),
            ),
          ],
        ),
      Semantics(
        slider: true,
        label: label,
        value: displayVal(current),
        child: SliderTheme(
          data: gugaSliderTheme(context),
          child: Row(
            children: [
              if (discrete) stepButton(false),
              Expanded(
                child: SizedBox(
                  height: 34,
                  child: Slider(
                    key: ValueKey('guga-slider-$bind'),
                    value: current.clamp(minV, maxV),
                    min: minV,
                    max: maxV,
                    divisions: onTick && divisions > 0 && divisions <= 500
                        ? divisions
                        : null,
                    onChanged: render.v2 && render.streaming ? null : change,
                  ),
                ),
              ),
              if (discrete) stepButton(true),
            ],
          ),
        ),
      ),
    ],
  );
}

Widget _buildSegmented(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final ink = Theme.of(context).colorScheme.onSurface;
  final label = node.props['label'] as String;
  final bind = node.props['bind'] as String;
  final options = node.props['options'] as List;
  final current = render.controller.get(bind) as String;

  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (label.trim().isNotEmpty) ...[
        Text(label, style: TextStyle(fontSize: 13.5, color: ios.secondary)),
        const SizedBox(height: 8),
      ],
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final raw in options)
            Builder(
              builder: (_) {
                final opt = raw as Map;
                final optLabel = opt['label'] as String;
                final optValue = opt['value'] as String;
                final selected = current == optValue;
                return Semantics(
                  button: true,
                  selected: selected,
                  label: '$label $optLabel',
                  child: InkWell(
                    key: ValueKey('guga-seg-$bind-$optValue'),
                    borderRadius: BorderRadius.circular(20),
                    onTap: render.v2 && render.streaming
                        ? null
                        : () {
                            if (!selected) {
                              HapticFeedback.selectionClick();
                              try {
                                render.controller.set(bind, optValue);
                              } catch (_) {}
                            }
                          },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: selected ? ios.fill : Colors.transparent,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        optLabel,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: selected ? ink : ios.secondary,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    ],
  );
}

Widget _buildSelect(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final label = node.props['label'] as String;
  final bind = node.props['bind'] as String;
  final options = node.props['options'] as List;
  final current = render.controller.get(bind) as String;

  return Row(
    children: [
      Expanded(
        child: Text(
          label,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
        ),
      ),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: ios.fill,
          borderRadius: BorderRadius.circular(14),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            key: ValueKey('guga-select-$bind'),
            value: current,
            borderRadius: BorderRadius.circular(14),
            items: [
              for (final raw in options)
                DropdownMenuItem<String>(
                  value: (raw as Map)['value'] as String,
                  child: Text(raw['label'] as String),
                ),
            ],
            onChanged: render.v2 && render.streaming
                ? null
                : (v) {
                    if (v != null) {
                      HapticFeedback.selectionClick();
                      try {
                        render.controller.set(bind, v);
                      } catch (_) {}
                    }
                  },
          ),
        ),
      ),
    ],
  );
}

Widget _buildCheckbox(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final ink = Theme.of(context).colorScheme.onSurface;
  final dark = Theme.of(context).brightness == Brightness.dark;
  final label = node.props['label'] as String;
  final bind = node.props['bind'] as String;
  final checked = render.controller.get(bind) as bool;

  return Semantics(
    checked: checked,
    label: label,
    child: InkWell(
      key: ValueKey('guga-checkbox-$bind'),
      borderRadius: BorderRadius.circular(12),
      onTap: render.v2 && render.streaming
          ? null
          : () {
              HapticFeedback.selectionClick();
              try {
                render.controller.set(bind, !checked);
              } catch (_) {}
            },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: checked ? ink : Colors.transparent,
                border: Border.all(
                  color: checked ? ink : ios.secondary,
                  width: 1.6,
                ),
              ),
              child: checked
                  ? Icon(
                      Icons.check_rounded,
                      size: 15,
                      color: dark ? ios.page : Colors.white,
                    )
                  : null,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(label, style: const TextStyle(fontSize: 15.5)),
            ),
          ],
        ),
      ),
    ),
  );
}

// ───────────────────────── 图表组件 ─────────────────────────

Widget _buildDonutChart(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  final digits = (node.props['digits'] as num?)?.toInt() ?? 1;
  final unit = node.props['unit'] as String?;
  final centerLabel = node.props['centerLabel'] as String? ?? '';
  final centerRaw = render.controller.evaluate(node.props['center']);
  if (centerRaw is! num || !centerRaw.isFinite) {
    throw const GugaUiProtocolException('donut_chart 中心值必须为有限数字');
  }
  final centerText = _numberLabel(render, node, centerRaw.toDouble(), digits);

  final series = <({String label, double value, Color color})>[];
  for (final raw in node.props['series'] as List) {
    final s = raw as Map;
    final v = render.controller.evaluate(s['value']);
    if (v is! num || !v.isFinite || v < 0) {
      throw const GugaUiProtocolException('donut_chart 系列值必须为非负有限数字');
    }
    series.add((
      label: s['label'] as String,
      value: v.toDouble(),
      color: gugaSeriesColor(s['color'] as String?, dark: dark),
    ));
  }

  final percent = render.v2 && node.props['percent'] == true;
  final total = series.fold<double>(0, (sum, s) => sum + s.value);
  final center = percent ? '$centerText${unit ?? ""}' : centerText;
  Widget ring(double size) => SizedBox.square(
    dimension: size,
    child: Stack(
      alignment: Alignment.center,
      children: [
        CustomPaint(
          size: Size.square(size),
          painter: _DonutChartPainter(
            values: [for (final s in series) (s.value, s.color)],
            trackColor: ios.fill,
            strokeWidth: size * .145,
          ),
        ),
        SizedBox(
          width: size * .62,
          height: size * .61,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  center,
                  style: TextStyle(
                    fontSize: percent ? 23 : 21,
                    fontWeight: FontWeight.w700,
                    fontFeatures: _tabularFigures,
                  ),
                ),
                if (centerLabel.isNotEmpty)
                  Text(
                    centerLabel,
                    style: TextStyle(fontSize: 10.5, color: ios.secondary),
                  ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
  final legend = Column(
    mainAxisSize: MainAxisSize.min,
    spacing: 10,
    children: [
      for (final s in series)
        Row(
          spacing: 7,
          children: [
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(color: s.color, shape: BoxShape.circle),
            ),
            Expanded(
              flex: 3,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.label,
                    style: const TextStyle(fontSize: 13.5, height: 1.35),
                  ),
                  if (percent)
                    Text(
                      '${_numberLabel(render, node, s.value, digits)}${unit != null && unit.isNotEmpty ? ' $unit' : ''}',
                      style: TextStyle(fontSize: 12.5, color: ios.secondary),
                    ),
                ],
              ),
            ),
            Flexible(
              flex: 2,
              child: Align(
                alignment: Alignment.centerRight,
                child: Text(
                  percent
                      ? (total > 0
                            ? '${gugaDisplay(s.value / total * 100, digits: 1)}%'
                            : '—')
                      : '${_numberLabel(render, node, s.value, digits)}${unit != null && unit.isNotEmpty ? ' $unit' : ''}',
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: percent ? FontWeight.w600 : FontWeight.w400,
                    fontFeatures: _tabularFigures,
                  ),
                ),
              ),
            ),
          ],
        ),
    ],
  );
  return Semantics(
    label: '环形图 $centerLabel $center',
    child: LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth < 275 ||
            MediaQuery.textScalerOf(context).scale(14) > 17) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [ring(math.min(128, box.maxWidth)), legend],
          );
        }
        return Row(
          spacing: 14,
          children: [
            ring((box.maxWidth * .40).clamp(100, 135)),
            Expanded(child: legend),
          ],
        );
      },
    ),
  );
}

class _DonutChartPainter extends CustomPainter {
  const _DonutChartPainter({
    required this.values,
    required this.trackColor,
    required this.strokeWidth,
  });

  final List<(double, Color)> values;
  final Color trackColor;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) - strokeWidth) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..color = trackColor;
    canvas.drawCircle(center, radius, trackPaint);

    final total = values.fold<double>(0.0, (sum, e) => sum + e.$1);
    if (total <= 0) return;

    var startAngle = -math.pi / 2;
    for (final (v, color) in values) {
      if (v <= 0) continue;
      final sweep = (v / total) * math.pi * 2;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.butt
        ..color = color;
      canvas.drawArc(rect, startAngle, sweep, false, paint);
      startAngle += sweep;
    }
  }

  @override
  bool shouldRepaint(_DonutChartPainter old) =>
      old.values != values ||
      old.trackColor != trackColor ||
      old.strokeWidth != strokeWidth;
}

Widget _buildBarChart(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  final title = node.props['title'] as String?;
  final digits = (node.props['digits'] as num?)?.toInt() ?? 1;
  final unit = node.props['unit'] as String? ?? '';
  final rows = <({String label, double value, Color color})>[];
  final limit = node.props.containsKey('max')
      ? render.controller.evaluate(node.props['max'])
      : null;
  if (limit != null && (limit is! num || !limit.isFinite || limit <= 0)) {
    throw const GugaUiProtocolException('量程必须为正数');
  }
  var maxVal = (limit as num?)?.toDouble() ?? 0.0;
  for (final raw in node.props['series'] as List) {
    final s = raw as Map;
    final v = render.controller.evaluate(s['value']);
    if (v is! num || !v.isFinite || v < 0) {
      throw const GugaUiProtocolException('bar_chart 值必须为非负有限数字');
    }
    final d = v.toDouble();
    if (limit != null && d > maxVal) {
      throw const GugaUiProtocolException('数据超过固定量程');
    }
    if (d > maxVal) maxVal = d;
    rows.add((
      label: s['label'] as String,
      value: d,
      color: gugaSeriesColor(s['color'] as String?, dark: dark),
    ));
  }

  final ranked = render.v2 && node.props['ranked'] == true;
  // 用原下标打破平局，保持同分项在每次联动时的相对次序。
  final order = List.generate(rows.length, (i) => i);
  if (ranked) {
    order.sort((a, b) {
      final byValue = rows[b].value.compareTo(rows[a].value);
      return byValue != 0 ? byValue : a.compareTo(b);
    });
  }
  final ranks = <int>[];
  for (final (i, idx) in order.indexed) {
    ranks.add(
      i > 0 && rows[order[i - 1]].value == rows[idx].value ? ranks.last : i + 1,
    );
  }

  final stacked =
      MediaQuery.textScalerOf(context).scale(14) > 17 ||
      rows.any((r) => r.label.runes.length > 7);
  Widget bar(int i) {
    final r = rows[order[i]];
    final gain = ranked && r.value > 0 ? '+' : '';
    final value =
        '$gain${_numberLabel(render, node, r.value, digits)}${unit.isEmpty ? '' : ' $unit'}';
    final label = Text(
      r.label,
      style: const TextStyle(fontSize: 13.5, height: 1.4),
    );
    final number = Text(
      value,
      textAlign: TextAlign.end,
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: ranked
            ? gugaTextColor('green', dark: dark)
            : Theme.of(context).colorScheme.onSurface,
        fontFeatures: _tabularFigures,
      ),
    );
    final track = ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Container(
        height: ranked ? 17 : 12,
        color: ios.fill,
        alignment: Alignment.centerLeft,
        child: AnimatedFractionallySizedBox(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 150),
          alignment: Alignment.centerLeft,
          widthFactor: maxVal <= 0 ? 0 : (r.value / maxVal).clamp(0.0, 1.0),
          child: Container(
            color: ranked && ranks[i] > 1
                ? r.color.withValues(alpha: .48)
                : r.color,
          ),
        ),
      ),
    );
    final rank = Text(
      '${ranks[i]}',
      style: TextStyle(
        fontSize: 13.5,
        color: ios.secondary,
        fontFeatures: _tabularFigures,
      ),
    );
    return Semantics(
      label:
          '${ranked ? "第${ranks[i]}名，" : ""}${r.label} $value，量程 ${render.v2 ? gugaDisplay(maxVal, digits: 4) : maxVal}',
      excludeSemantics: true,
      child: LayoutBuilder(
        builder: (context, bounds) {
          // 比较时所有轨道必须等宽。窄列或大字体将整组标签移到条上方。
          if (stacked || bounds.maxWidth < 270) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              spacing: 5,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    if (ranked) rank,
                    Expanded(flex: 2, child: label),
                    Flexible(
                      child: Align(
                        alignment: Alignment.topRight,
                        child: number,
                      ),
                    ),
                  ],
                ),
                track,
              ],
            );
          }
          return Row(
            spacing: 8,
            children: [
              if (ranked) SizedBox(width: 20, child: rank),
              SizedBox(width: bounds.maxWidth * .24, child: label),
              Expanded(child: track),
              SizedBox(width: bounds.maxWidth * .22, child: number),
            ],
          );
        },
      ),
    );
  }

  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    spacing: ranked ? 14 : 10,
    children: [
      if (title != null && title.isNotEmpty)
        Text(
          title,
          style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
        ),
      for (var i = 0; i < order.length; i++) bar(i),
    ],
  );
}

Widget _buildLineChart(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  final title = node.props['title'] as String?;
  final digits = (node.props['digits'] as num?)?.toInt() ?? 1;
  final unit = node.props['unit'] as String? ?? '';
  final color = gugaSeriesColor(
    node.props['color'] as String? ?? 'blue',
    dark: dark,
  );
  final stroke = GugaLineStyle(node.props, GugaLineStyle.chartWidth);
  final points = <({String label, double value})>[];
  for (final raw in node.props['points'] as List) {
    final p = raw as Map;
    final v = render.controller.evaluate(p['value']);
    if (v is! num || !v.isFinite) {
      throw const GugaUiProtocolException('line_chart 点位必须为有限数字');
    }
    points.add((label: p['label'] as String, value: v.toDouble()));
  }

  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (title != null && title.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            title,
            style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
          ),
        ),
      // 始终显示整条曲线。按实际文字宽度稀疏刻度，保留首尾和全部读屏值。
      if (points.isNotEmpty)
        LayoutBuilder(
          builder: (context, bounds) {
            final labels = [
              for (final p in points)
                '${p.label}\n${_numberLabel(render, node, p.value, digits)}$unit',
            ];
            final style = DefaultTextStyle.of(context).style.copyWith(
              fontSize: 11.5,
              color: ios.secondary,
              fontFeatures: _tabularFigures,
            );
            final measure = TextPainter(
              text: TextSpan(text: labels.join('\n'), style: style),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
            )..layout();
            final width = measure.width.ceilToDouble() + 6;
            measure.dispose();
            final last = labels.length - 1;
            final count = math.min(
              labels.length,
              bounds.hasBoundedWidth
                  ? math.max(2, (bounds.maxWidth / width).floor())
                  : labels.length,
            );
            final stride = count == 1 ? 1 : (last / (count - 1)).ceil();
            final cell = math.min(width, bounds.maxWidth / math.min(2, count));
            return Semantics(
              label: [
                if (stroke.explicit) stroke.describe('折线'),
                ...labels,
              ].join('，'),
              excludeSemantics: true,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 110,
                    child: CustomPaint(
                      painter: _LineChartPainter(
                        values: [for (final p in points) p.value],
                        lineColor: color,
                        stroke: stroke,
                        gridColor: ios.separator,
                        inset: cell / 2,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Stack(
                    children: [
                      for (var i = 0; i <= last; i++)
                        if (i == last || i % stride == 0 && i + stride <= last)
                          Align(
                            alignment: Alignment(
                              last == 0 ? 0 : 2 * i / last - 1,
                              0,
                            ),
                            child: SizedBox(
                              width: cell,
                              child: Text(
                                labels[i],
                                textAlign: TextAlign.center,
                                style: style,
                              ),
                            ),
                          ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      if (stroke.explicit)
        GugaLineLegend([(label: '折线', color: color, style: stroke)]),
    ],
  );
}

class _LineChartPainter extends CustomPainter {
  const _LineChartPainter({
    required this.values,
    required this.lineColor,
    required this.stroke,
    required this.gridColor,
    required this.inset,
  });

  final List<double> values;
  final Color lineColor;
  final GugaLineStyle stroke;
  final Color gridColor;
  final double inset;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = .6;
    for (var i = 0; i <= 2; i++) {
      final y = size.height * i / 2;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final minV = values.reduce(math.min);
    final maxV = values.reduce(math.max);
    final span = (maxV - minV).abs() < 1e-9 ? 1.0 : (maxV - minV);
    const padY = 10.0;
    final usableH = math.max(1.0, size.height - padY * 2);

    final pts = <Offset>[];
    for (var i = 0; i < values.length; i++) {
      final x = values.length == 1
          ? size.width / 2
          : (size.width - inset * 2) * i / (values.length - 1) + inset;
      final norm = (values[i] - minV) / span;
      final y = size.height - padY - norm * usableH;
      pts.add(Offset(x, y));
    }

    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (var i = 1; i < pts.length; i++) {
      path.lineTo(pts[i].dx, pts[i].dy);
    }
    canvas.drawPath(
      stroke.dashed ? gugaDashedPath(path) : path,
      Paint()
        ..color = lineColor
        ..strokeWidth = stroke.width
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round,
    );

    final dotPaint = Paint()..color = lineColor;
    for (final pt in pts) {
      canvas.drawCircle(pt, 4, dotPaint);
    }
  }

  @override
  bool shouldRepaint(_LineChartPainter old) =>
      old.values != values ||
      old.lineColor != lineColor ||
      old.stroke.width != stroke.width ||
      old.stroke.dashed != stroke.dashed ||
      old.gridColor != gridColor ||
      old.inset != inset;
}

// ───────────────────────── 动作按钮 ─────────────────────────

Widget _buildButton(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  final ink = Theme.of(context).colorScheme.onSurface;
  final label = node.props['label'] as String;
  final action = Map<String, dynamic>.from(node.props['action'] as Map);
  final isLocalOnly =
      action['type'] == 'set_state' || action['type'] == 'reset_state';
  final enabled = !render.streaming || isLocalOnly;

  if (action['type'] == 'draft_prompt') {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton(
        key: ValueKey('guga-draft-${node.id}'),
        style: OutlinedButton.styleFrom(
          foregroundColor: ink,
          side: BorderSide(color: ios.separator),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          minimumSize: const Size(0, 44),
        ),
        onPressed: enabled && render.dispatcher.callbacks.onDraftPrompt != null
            ? () => render.dispatcher.dispatch(
                context: context,
                controller: render.controller,
                action: action,
              )
            : null,
        child: Row(
          children: [
            Expanded(child: Text(label)),
            const SizedBox(width: 8),
            Icon(Icons.north_west_rounded, size: 16, color: ios.secondary),
          ],
        ),
      ),
    );
  }

  return SizedBox(
    height: 46,
    child: FilledButton(
      key: ValueKey('guga-button-${node.id}'),
      style: FilledButton.styleFrom(
        backgroundColor: ink,
        foregroundColor: dark ? ios.page : Colors.white,
        disabledBackgroundColor: ios.fill,
        disabledForegroundColor: ios.secondary,
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
      onPressed: enabled
          ? () {
              HapticFeedback.lightImpact();
              render.dispatcher.dispatch(
                context: context,
                controller: render.controller,
                action: action,
                userTriggered: true,
              );
            }
          : null,
      child: Text(label),
    ),
  );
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
