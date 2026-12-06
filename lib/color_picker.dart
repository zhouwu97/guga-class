import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import 'ios.dart';
import 'oklch.dart';

/// 按弹簧展开或收起的一块内容：高度从 0 长出来，内容稍晚淡入、从上方落下一点。
/// 展开时略带回弹，收起时干脆不弹；中途反向接着当前速度走。
class SpringReveal extends StatefulWidget {
  const SpringReveal({
    super.key,
    required this.open,
    required this.child,
    this.onProgress,
  });
  final bool open;
  final Widget child;

  /// 每帧的展开进度，给外面转箭头、淡出摘要用。
  final ValueChanged<double>? onProgress;

  @override
  State<SpringReveal> createState() => _SpringRevealState();
}

class _SpringRevealState extends State<SpringReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _p = AnimationController.unbounded(
    vsync: this,
    value: widget.open ? 1 : 0,
  )..addListener(() => widget.onProgress?.call(_p.value));

  @override
  void didUpdateWidget(SpringReveal old) {
    super.didUpdateWidget(old);
    if (old.open == widget.open) return;
    final target = widget.open ? 1.0 : 0.0;
    if (MediaQuery.disableAnimationsOf(context)) {
      _p.value = target;
      return;
    }
    _p.animateWith(
      SpringSimulation(
        SpringDescription.withDurationAndBounce(
          duration: Duration(milliseconds: widget.open ? 460 : 340),
          bounce: widget.open ? .16 : 0,
        ),
        _p.value,
        target,
        _p.velocity,
      ),
    );
  }

  @override
  void dispose() {
    _p.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _p,
    builder: (context, child) {
      final p = _p.value;
      if (p <= .001 && !widget.open) {
        return const SizedBox(width: double.infinity);
      }
      return ClipRect(
        child: Align(
          alignment: Alignment.topCenter,
          heightFactor: p.clamp(0.0, 1.04),
          child: Opacity(
            opacity: (p * 1.6 - .3).clamp(0.0, 1.0),
            child: Transform.translate(
              offset: Offset(0, -10 * (1 - p.clamp(0.0, 1.0).toDouble())),
              child: child,
            ),
          ),
        ),
      );
    },
    child: widget.child,
  );
}

/// 设置分组里能原地展开的一行：点标题行展开下面的内容，右侧摘要在展开时淡出、箭头转向下。
class ExpandingRow extends StatefulWidget {
  const ExpandingRow({
    super.key,
    required this.title,
    required this.summary,
    required this.expanded,
    required this.onToggle,
    required this.child,
  });
  final String title;
  final Widget summary;
  final bool expanded;
  final VoidCallback onToggle;
  final Widget child;

  @override
  State<ExpandingRow> createState() => _ExpandingRowState();
}

class _ExpandingRowState extends State<ExpandingRow> {
  late final _progress = ValueNotifier<double>(widget.expanded ? 1 : 0);

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = IosColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: widget.expanded,
          child: IosPressable(
            onTap: () {
              HapticFeedback.selectionClick();
              widget.onToggle();
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 50),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: ValueListenableBuilder(
                  valueListenable: _progress,
                  builder: (context, p, _) => Row(
                    children: [
                      Expanded(
                        child: Text(
                          widget.title,
                          style: TextStyle(
                            fontSize: 16.5,
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                        ),
                      ),
                      Opacity(
                        opacity: (1 - p * 1.4).clamp(0.0, 1.0),
                        child: widget.summary,
                      ),
                      const SizedBox(width: 6),
                      Transform.rotate(
                        angle: math.pi / 2 * p.clamp(0.0, 1.05),
                        child: Icon(
                          Icons.chevron_right_rounded,
                          size: 22,
                          color: c.secondary.withValues(alpha: .6),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        SpringReveal(
          open: widget.expanded,
          onProgress: (p) => _progress.value = p,
          child: widget.child,
        ),
      ],
    );
  }
}

/// 一个色块：纯色、一圈渐变（多色方案），「自动」带星芒，「自定义」是虚线圈加号。
class Swatch {
  const Swatch({
    required this.value,
    required this.name,
    this.color,
    this.colors,
    this.auto = false,
    this.custom = false,
  });

  /// 存进课表外观的值；纯色为 `#RRGGBB`。
  final String value;

  /// 只给读屏和长按提示，界面上不写。
  final String name;
  final Color? color;
  final List<Color>? colors;
  final bool auto, custom;
}

/// 色块网格：第一排是推荐（自动、取自壁纸），下面是常用色，最后一个是自定义。
/// 一行 8 个，按宽度均分间距。
class SwatchGrid extends StatelessWidget {
  const SwatchGrid({
    super.key,
    required this.lead,
    required this.presets,
    required this.selected,
    required this.onPick,
    this.warn = const {},
  });
  final List<Swatch> lead, presets;
  final String? selected;
  final ValueChanged<Swatch> onPick;

  /// 在当前课程块上看不清的值，色块角上标一个「!」。
  final Set<String> warn;

  static const size = 34.0, columns = 8;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final gap = (box.maxWidth - columns * size) / (columns - 1);
      Widget wrap(List<Swatch> list) => Wrap(
        spacing: gap,
        runSpacing: 12,
        children: [
          for (final s in list)
            _SwatchButton(
              key: ValueKey(s.value),
              swatch: s,
              selected: s.value == selected,
              warn: warn.contains(s.value),
              onTap: () => onPick(s),
            ),
        ],
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [wrap(lead), const SizedBox(height: 16), wrap(presets)],
      );
    },
  );
}

class _SwatchButton extends StatefulWidget {
  const _SwatchButton({
    super.key,
    required this.swatch,
    required this.selected,
    required this.warn,
    required this.onTap,
  });
  final Swatch swatch;
  final bool selected, warn;
  final VoidCallback onTap;

  @override
  State<_SwatchButton> createState() => _SwatchButtonState();
}

class _SwatchButtonState extends State<_SwatchButton>
    with TickerProviderStateMixin {
  late final _scale = AnimationController.unbounded(vsync: this, value: 1);
  late final _ring = AnimationController.unbounded(
    vsync: this,
    value: widget.selected ? 1 : 0,
  );

  void _spring(
    AnimationController c,
    double target, {
    double duration = .3,
    double bounce = .4,
    double? velocity,
  }) {
    if (MediaQuery.disableAnimationsOf(context)) {
      c.value = target;
      return;
    }
    c.animateWith(
      SpringSimulation(
        SpringDescription.withDurationAndBounce(
          duration: Duration(milliseconds: (duration * 1000).round()),
          bounce: bounce,
        ),
        c.value,
        target,
        velocity ?? c.velocity,
      ),
    );
  }

  @override
  void didUpdateWidget(_SwatchButton old) {
    super.didUpdateWidget(old);
    if (old.selected == widget.selected) return;
    if (widget.selected) {
      // 选中：外圈从小处弹出来，色块被顶一下再回弹。
      _ring.value = .55;
      _spring(_ring, 1, duration: .34, bounce: .45);
      _spring(_scale, 1, duration: .3, bounce: .5, velocity: -2.4);
    } else {
      _spring(_ring, 0, duration: .22, bounce: 0);
    }
  }

  @override
  void dispose() {
    _scale.dispose();
    _ring.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.swatch;
    final scheme = Theme.of(context).colorScheme;
    final c = IosColors.of(context);
    final color = s.color;
    final light = color != null && color.computeLuminance() > .8;
    Widget face;
    if (s.custom && color == null) {
      face = CustomPaint(
        painter: _DashedCircle(c.secondary.withValues(alpha: .6)),
        child: Center(
          child: Icon(Icons.add_rounded, size: 20, color: c.secondary),
        ),
      );
    } else {
      face = DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color,
          gradient: s.colors == null
              ? null
              : SweepGradient(colors: [...s.colors!, s.colors!.first]),
          border: light ? Border.all(color: c.separator, width: .8) : null,
        ),
        child: s.auto
            ? const Center(
                child: Icon(
                  Icons.auto_awesome_rounded,
                  size: 16,
                  color: Colors.white,
                  shadows: [Shadow(color: Color(0x73000000), blurRadius: 3)],
                ),
              )
            : s.custom
            ? Center(
                child: Icon(
                  Icons.tune_rounded,
                  size: 16,
                  color: color!.computeLuminance() > .5
                      ? const Color(0xFF1C1C1E)
                      : Colors.white,
                ),
              )
            : null,
      );
    }
    return Semantics(
      button: true,
      selected: widget.selected,
      label: s.name,
      child: Tooltip(
        message: s.name,
        triggerMode: TooltipTriggerMode.longPress,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => _spring(_scale, .84, duration: .16, bounce: 0),
          onTapCancel: () => _spring(_scale, 1, bounce: .5),
          onTapUp: (_) => _spring(_scale, 1, bounce: .5),
          onTap: () {
            HapticFeedback.selectionClick();
            widget.onTap();
          },
          child: AnimatedBuilder(
            animation: Listenable.merge([_scale, _ring]),
            builder: (context, child) => Transform.scale(
              scale: _scale.value,
              child: SizedBox.square(
                dimension: SwatchGrid.size,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    if (_ring.value > .001)
                      Positioned.fill(
                        left: -5,
                        top: -5,
                        right: -5,
                        bottom: -5,
                        child: Opacity(
                          opacity: _ring.value.clamp(0.0, 1.0),
                          child: Transform.scale(
                            scale: .7 + .3 * _ring.value,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: scheme.onSurface,
                                  width: 2,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    Positioned.fill(child: child!),
                    if (widget.warn)
                      Positioned(
                        top: -4,
                        right: -4,
                        child: Container(
                          width: 15,
                          height: 15,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: const Color(0xFFFF9500),
                            border: Border.all(color: c.cell, width: 1.5),
                          ),
                          child: const Text(
                            '!',
                            style: TextStyle(
                              fontSize: 10,
                              height: 1,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            child: face,
          ),
        ),
      ),
    );
  }
}

class _DashedCircle extends CustomPainter {
  const _DashedCircle(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final rect = (Offset.zero & size).deflate(.75);
    const dashes = 16;
    for (var i = 0; i < dashes; i++) {
      canvas.drawArc(
        rect,
        i * 2 * math.pi / dashes,
        math.pi / dashes,
        false,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_DashedCircle old) => old.color != color;
}

/// 自定义颜色：上面拖色相，下面拖明暗；彩度固定，拖出来的颜色都是能直接用的。
class HueLightStrips extends StatelessWidget {
  const HueLightStrips({
    super.key,
    required this.hue,
    required this.light,
    required this.chroma,
    required this.onChanged,
    required this.onEnd,
  });
  final double hue, light, chroma;
  final void Function(double hue, double light) onChanged;
  final VoidCallback onEnd;

  static const minLight = .22, maxLight = .96;

  @override
  Widget build(BuildContext context) {
    final current = fromOklch(light, chroma, hue);
    return Column(
      children: [
        _Strip(
          key: const ValueKey('guga-custom-hue'),
          semantics: '色相',
          gradient: LinearGradient(
            colors: [
              for (var i = 0; i <= 12; i++) fromOklch(.72, .13, i * 30.0),
            ],
          ),
          value: hue / 360,
          thumb: current,
          onChanged: (t) => onChanged(t * 360, light),
          onEnd: onEnd,
        ),
        const SizedBox(height: 14),
        _Strip(
          key: const ValueKey('guga-custom-light'),
          semantics: '明暗',
          gradient: LinearGradient(
            colors: [
              fromOklch(minLight, chroma, hue),
              fromOklch(.6, chroma, hue),
              fromOklch(maxLight, .04, hue),
            ],
          ),
          value: (light - minLight) / (maxLight - minLight),
          thumb: current,
          onChanged: (t) =>
              onChanged(hue, minLight + t * (maxLight - minLight)),
          onEnd: onEnd,
        ),
      ],
    );
  }
}

class _Strip extends StatelessWidget {
  const _Strip({
    super.key,
    required this.semantics,
    required this.gradient,
    required this.value,
    required this.thumb,
    required this.onChanged,
    required this.onEnd,
  });
  final String semantics;
  final Gradient gradient;
  final double value;
  final Color thumb;
  final ValueChanged<double> onChanged;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final width = box.maxWidth;
      double at(Offset p) => ((p.dx - 15) / (width - 30)).clamp(0.0, 1.0);
      return Semantics(
        slider: true,
        label: semantics,
        value: '${(value * 100).round()}%',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => onChanged(at(d.localPosition)),
          onTapUp: (_) => onEnd(),
          onHorizontalDragStart: (d) => onChanged(at(d.localPosition)),
          onHorizontalDragUpdate: (d) => onChanged(at(d.localPosition)),
          onHorizontalDragEnd: (_) => onEnd(),
          child: SizedBox(
            height: 34,
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                Container(
                  height: 26,
                  decoration: BoxDecoration(
                    gradient: gradient,
                    borderRadius: BorderRadius.circular(13),
                  ),
                ),
                Positioned(
                  left: value.clamp(0.0, 1.0) * (width - 30),
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: thumb,
                      border: Border.all(color: Colors.white, width: 3),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x40000000),
                          blurRadius: 8,
                          offset: Offset(0, 2),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
