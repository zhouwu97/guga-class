import 'package:flutter/material.dart';

import '../../../ui.dart';
import '../generative_ui/renderer.dart' show gugaTextColor;
import '../glass.dart';
import 'dijkstra_lab.dart';
import 'quiz.dart';

/// 实验只在当前路由里运行。图、说明、猜测都读取同一轮状态。
class DijkstraView extends StatefulWidget {
  const DijkstraView({super.key});

  @override
  State<DijkstraView> createState() => _DijkstraViewState();
}

class _DijkstraViewState extends State<DijkstraView> {
  final lab = DijkstraLab();
  var edge = 'AB';
  final _detail = GlobalKey();

  void step(VoidCallback change) {
    setState(change);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final detail = _detail.currentContext;
      if (detail == null) return;
      Scrollable.ensureVisible(
        detail,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        duration: MediaQuery.disableAnimationsOf(detail)
            ? Duration.zero
            : const Duration(milliseconds: 210),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    final color = gugaTextColor('blue', dark: ios.dark);
    final weight = lab.weights[edge]!;
    final frame = lab.frame;
    final muted = TextStyle(color: ios.secondary, fontSize: 14, height: 1.5);
    final guess = lab.guess;
    final done = lab.done;
    final short = MediaQuery.sizeOf(context).height < 760;
    final advance = StudyButton(
      done
          ? '重新开始'
          : guess == null
          ? '下一步'
          : '揭晓答案',
      () => step(done ? lab.restart : lab.advance),
      key: ValueKey(done ? 'restart' : 'step-next'),
      primary: true,
    );
    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(20, short ? 6 : 16, 20, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  runSpacing: 4,
                  spacing: 12,
                  children: [
                    const Text(
                      '从 A 到 F',
                      style: TextStyle(
                        fontSize: 23,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text('第 ${lab.step} / 6 步', style: muted),
                  ],
                ),
                if (!short || lab.step == 1) ...[
                  const SizedBox(height: 6),
                  Text('d 表示到 A 的距离，点边权可修改。', style: muted),
                ],
                SizedBox(height: short ? 6 : 12),
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: _Network(
                      frame: frame,
                      weights: lab.weights,
                      selected: edge,
                      guess: guess,
                      chooseEdge: (e) => setState(() => edge = e),
                      predict: (n) => setState(() => lab.predict(n)),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text(
                      '$edge  $weight',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 15,
                        color: color,
                      ),
                    ),
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 4,
                          activeTrackColor: color,
                          inactiveTrackColor: ios.fill,
                          thumbColor: color,
                          activeTickMarkColor: Colors.transparent,
                          inactiveTickMarkColor: Colors.transparent,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 9,
                          ),
                        ),
                        child: Semantics(
                          label: '边 $edge 的权重',
                          child: Slider(
                            key: const ValueKey('weight-slider'),
                            value: weight.toDouble(),
                            max: 12,
                            divisions: 12,
                            onChanged: (value) => setState(
                              () => lab.setWeight(edge, value.round()),
                            ),
                          ),
                        ),
                      ),
                    ),
                    AiPressable(
                      key: const ValueKey('reset'),
                      onTap: () => setState(() {
                        lab.reset();
                        edge = 'AB';
                      }),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        child: Text('还原权重', style: muted),
                      ),
                    ),
                  ],
                ),
                Divider(
                  height: short ? 14 : 24,
                  color: ios.separator,
                  thickness: .6,
                ),
                _Explanation(key: _detail, frame: frame, done: done),
              ],
            ),
          ),
        ),
        if (short) Divider(height: 1, color: ios.separator, thickness: .5),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
          child: Column(
            children: [
              if (!done && (!short || lab.step == 1))
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    guess == null
                        ? '点一个空心节点猜下一步，也可以直接继续。'
                        : '你选了 $guess，揭晓前可以改选。',
                    style: muted.copyWith(
                      fontSize: 13,
                      color: guess == null ? ios.secondary : ink,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              Row(
                children: [
                  if (!done && lab.step > 1)
                    AiPressable(
                      tooltip: '重新开始',
                      onTap: () => setState(lab.restart),
                      child: SizedBox(
                        width: 42,
                        height: 48,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: AiIcon(AiIcons.retry, color: ink, size: 20),
                        ),
                      ),
                    ),
                  Expanded(
                    flex: 4,
                    child: IgnorePointer(
                      ignoring: lab.step == 1,
                      child: Opacity(
                        opacity: lab.step == 1 ? .4 : 1,
                        child: StudyButton(
                          '上一步',
                          () => step(lab.back),
                          muted: true,
                          key: const ValueKey('step-back'),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(flex: 5, child: advance),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

String _value(int? n) => n?.toString() ?? '∞';

class _Explanation extends StatelessWidget {
  const _Explanation({super.key, required this.frame, required this.done});
  final DijkstraFrame frame;
  final bool done;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final success = gugaTextColor('green', dark: ios.dark);
    final node = frame.node;
    final distance = frame.distance[node];
    final guess = frame.prediction;
    final ties = frame.candidates.length > 1;
    final reason = ties
        ? '${frame.candidates.join("、")} 的距离同为 $distance，任选其一都可以。'
        : '$node 的距离 $distance 在未确定的点中最短。';
    final note = switch (frame.correct) {
      true => '猜对了。$reason',
      false => '你猜了 $guess，当时它的距离是 ${_value(frame.before[guess])}。$reason',
      null => node == 'A' ? '起点距离为 0，先更新与 A 相邻的点。' : reason,
    };
    return Semantics(
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '确定 $node · 距离 $distance',
            style: const TextStyle(
              fontSize: 18,
              height: 1.4,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(note, style: const TextStyle(fontSize: 15, height: 1.5)),
          const SizedBox(height: 10),
          if (frame.improved.isEmpty && !done)
            Text(
              '经过 $node 没有更短的路，其他距离保持不变。',
              style: TextStyle(color: ios.secondary),
            ),
          for (final v in frame.improved)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Wrap(
                spacing: 16,
                runSpacing: 2,
                children: [
                  Text(
                    '$v    ${_value(frame.before[v])} → ${frame.distance[v]}',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 15,
                      height: 1.45,
                      color: success,
                    ),
                  ),
                  Text(
                    frame.pathTo(v).join(' → '),
                    style: TextStyle(
                      color: ios.secondary,
                      fontSize: 15,
                      height: 1.45,
                    ),
                  ),
                ],
              ),
            ),
          if (done) ...[
            Text(
              '最短路径 · 总距离 ${frame.distance["F"]}',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: success,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              frame.pathTo('F').join(' → '),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
          ],
        ],
      ),
    );
  }
}

class _Network extends StatelessWidget {
  const _Network({
    required this.frame,
    required this.weights,
    required this.selected,
    required this.guess,
    required this.chooseEdge,
    required this.predict,
  });
  final DijkstraFrame frame;
  final Map<String, int> weights;
  final String selected;
  final String? guess;
  final ValueChanged<String> chooseEdge, predict;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    final paper = ios.dark ? ios.page : Colors.white;
    final active = gugaTextColor('blue', dark: ios.dark);
    final success = gugaTextColor('green', dark: ios.dark);
    final route = frame.settled.length == DijkstraLab.nodes.length
        ? frame.pathTo('F')
        : const <String>[];
    final path = {
      for (var i = 1; i < route.length; i++)
        ([route[i - 1], route[i]]..sort()).join(),
    };
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = (w * .65).clamp(192.0, 267.0);
        final points = {
          'A': Offset(22, h / 2),
          'B': Offset(.33 * w, 44),
          'C': Offset(.33 * w, h - 44),
          'D': Offset(.67 * w, 44),
          'E': Offset(.67 * w, h - 44),
          'F': Offset(w - 22, h / 2),
        };
        Widget at(Offset p, Widget child) => Positioned(
          left: p.dx - 22,
          top: p.dy - 22,
          width: 44,
          height: 44,
          child: child,
        );
        Widget edge(String e) {
          final current = selected == e;
          final tint = path.contains(e)
              ? success
              : current
              ? active
              : ink;
          return Semantics(
            label: '边 $e，权重 ${weights[e]}',
            selected: current,
            button: true,
            child: GestureDetector(
              key: ValueKey('edge-$e'),
              behavior: HitTestBehavior.opaque,
              onTap: () => chooseEdge(e),
              child: Center(
                child: Container(
                  constraints: const BoxConstraints(minWidth: 24),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: current ? active : paper,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    '${weights[e]}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                      color: current ? paper : tint,
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        Widget node(String id) {
          final settled = frame.settled.contains(id);
          final color = route.contains(id)
              ? success
              : guess == id
              ? active
              : ink;
          final handler = settled ? null : () => predict(id);
          return Semantics(
            label:
                '$id，距起点 ${_value(frame.distance[id])}，${settled ? "已确定" : "待确定"}',
            enabled: !settled,
            button: !settled,
            selected: guess == id,
            child: GestureDetector(
              key: ValueKey('node-$id'),
              behavior: HitTestBehavior.opaque,
              onTap: handler,
              child: Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: 36,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: settled
                        ? color
                        : guess == id
                        ? Color.alphaBlend(active.withValues(alpha: .13), paper)
                        : paper,
                    border: Border.all(
                      color: settled || guess == id ? color : ios.secondary,
                      width: guess == id ? 2.5 : 1.4,
                    ),
                  ),
                  child: Text(
                    id,
                    style: TextStyle(
                      color: settled ? paper : color,
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        return MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.15,
          child: SizedBox(
            height: h,
            width: w,
            child: Stack(
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: _Connections(
                      points,
                      path,
                      selected,
                      ios.secondary.withValues(alpha: .5),
                      active,
                      success,
                    ),
                  ),
                ),
                for (final e in DijkstraLab.edges)
                  at((points[e[0]]! + points[e[1]]!) / 2, edge(e)),
                for (final entry in points.entries) ...[
                  at(entry.value, node(entry.key)),
                  Positioned(
                    left: entry.value.dx - 22,
                    width: 44,
                    top: entry.value.dy + ('BD'.contains(entry.key) ? -43 : 21),
                    child: ExcludeSemantics(
                      child: Text(
                        'd=${_value(frame.distance[entry.key])}',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.35,
                          color: ios.secondary,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

// 线段只作背景。节点和边权分别保留独立的点击区域和无障碍标注。
class _Connections extends CustomPainter {
  _Connections(
    this.points,
    this.path,
    this.selected,
    this.line,
    this.active,
    this.success,
  );
  final Map<String, Offset> points;
  final Set<String> path;
  final String selected;
  final Color line, active, success;

  @override
  void paint(Canvas canvas, Size size) {
    for (final edge in DijkstraLab.edges) {
      final highlight = path.contains(edge);
      final chosen = edge == selected && path.isEmpty;
      canvas.drawLine(
        points[edge[0]]!,
        points[edge[1]]!,
        Paint()
          ..color = highlight
              ? success
              : chosen
              ? active
              : line
          ..strokeWidth = highlight
              ? 3.5
              : chosen
              ? 2
              : 1.25,
      );
    }
  }

  @override
  bool shouldRepaint(_Connections oldDelegate) =>
      oldDelegate.selected != selected ||
      oldDelegate.line != line ||
      oldDelegate.path != path ||
      oldDelegate.active != active;
}
