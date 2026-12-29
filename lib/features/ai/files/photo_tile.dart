part of 'photo_drawer.dart';

/// 一格照片：点选中，按住或点左下角预览。选中时缩成圆角卡片，序号圈弹出。
class PhotoTile extends StatefulWidget {
  const PhotoTile({
    super.key,
    required this.item,
    required this.thumbs,
    required this.order,
    required this.dim,
    required this.sweeping,
    required this.burst,
    required this.calm,
    required this.onTap,
    required this.onPreview,
  });

  final PhotoItem item;
  final PhotoThumbs thumbs;
  final int order;
  final bool dim, sweeping, calm;
  final int? burst;
  final void Function(Rect from) onTap;
  final VoidCallback onPreview;

  @override
  State<PhotoTile> createState() => _PhotoTileState();
}

class _PhotoTileState extends State<PhotoTile> {
  bool _pressed = false;
  late Future<Uint8List?> _thumb = widget.thumbs.of(widget.item);

  @override
  void didUpdateWidget(PhotoTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id) {
      _thumb = widget.thumbs.of(widget.item);
    }
  }

  Rect _rect() {
    final box = context.findRenderObject() as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  @override
  Widget build(BuildContext context) {
    final selected = widget.order >= 0;
    final calm = widget.calm;
    final spring = calm ? Duration.zero : const Duration(milliseconds: 260);
    final scale = selected ? (_pressed ? .86 : .9) : (_pressed ? .95 : 1.0);
    return Semantics(
      button: true,
      selected: selected,
      label: selected ? '照片，第 ${widget.order + 1} 张已选中' : '照片',
      onLongPressHint: '预览',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: () => widget.onTap(_rect()),
        onLongPress: () {
          setState(() => _pressed = false);
          HapticFeedback.mediumImpact();
          widget.onPreview();
        },
        child: Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            AnimatedOpacity(
              duration: const Duration(milliseconds: 160),
              opacity: widget.dim ? .35 : 1,
              child: AnimatedScale(
                scale: scale,
                duration: spring,
                curve: Curves.easeOutBack,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(end: selected ? 10 : 3),
                  duration: spring,
                  curve: Curves.easeOut,
                  builder: (_, r, child) => ClipRRect(
                    borderRadius: BorderRadius.circular(r),
                    child: child,
                  ),
                  child: FutureBuilder<Uint8List?>(
                    future: _thumb,
                    builder: (context, snap) {
                      final ios = IosColors.of(context);
                      final bytes = snap.data;
                      return bytes == null
                          ? ColoredBox(color: ios.fill)
                          : Image.memory(
                              bytes,
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                              errorBuilder: (_, _, _) =>
                                  ColoredBox(color: ios.fill),
                            );
                    },
                  ),
                ),
              ),
            ),
            if (widget.sweeping)
              IgnorePointer(
                child: ColoredBox(
                  color: const Color(0xff2f7cf6).withValues(alpha: .12),
                ),
              ),
            AnimatedPositioned(
              duration: spring,
              top: selected ? 9 : 6,
              right: selected ? 9 : 6,
              child: _Badge(order: widget.order, calm: calm),
            ),
            AnimatedPositioned(
              duration: spring,
              left: selected ? 4 : 1,
              bottom: selected ? 4 : 1,
              child: Semantics(
                button: true,
                label: '预览',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onPreview,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Container(
                      width: 24,
                      height: 24,
                      decoration: const BoxDecoration(
                        color: Color(0x5C000000),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.open_in_full_rounded,
                        size: 13,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (widget.burst != null && !calm)
              Positioned(
                top: 21,
                right: 21,
                child: _Burst(key: ValueKey(widget.burst)),
              ),
          ],
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.order, required this.calm});
  final int order;
  final bool calm;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final selected = order >= 0;
    final fill = selected
        ? (ios.dark ? const Color(0xfff2f2f4) : const Color(0xff1c1c1e))
        : const Color(0x29000000);
    final text = ios.dark ? const Color(0xff14161a) : Colors.white;
    final circle = Container(
      width: 24,
      height: 24,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: fill,
        shape: BoxShape.circle,
        border: Border.all(
          color: selected && ios.dark ? const Color(0xff14161a) : Colors.white,
          width: 1.5,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x40000000),
            blurRadius: 3,
            offset: Offset(0, 1),
          ),
        ],
      ),
      child: AnimatedSwitcher(
        duration: Duration(milliseconds: calm ? 0 : 200),
        transitionBuilder: (child, a) => FadeTransition(
          opacity: a,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0, .35),
              end: Offset.zero,
            ).animate(a),
            child: child,
          ),
        ),
        child: Text(
          selected ? '${order + 1}' : '',
          key: ValueKey(order),
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: text,
            height: 1,
          ),
        ),
      ),
    );
    if (calm) return circle;
    // 选中弹出：0.3 → 1.22 → 1；取消时轻轻回弹。
    return TweenAnimationBuilder<double>(
      key: ValueKey(selected),
      tween: Tween(begin: selected ? .3 : .7, end: 1),
      duration: Duration(milliseconds: selected ? 320 : 200),
      curve: selected ? const _Pop() : Curves.easeOut,
      builder: (_, s, child) => Transform.scale(scale: s, child: child),
      child: circle,
    );
  }
}

/// 冲过头再回落的弹出曲线：60% 处到 1.22 倍。
class _Pop extends Curve {
  const _Pop();
  @override
  double transformInternal(double t) {
    // 起点 .3，终点 1。把 1.22 换算到 tween 的进度。
    const peak = (1.22 - .3) / .7;
    if (t < .6) return Curves.easeOut.transform(t / .6) * peak;
    return peak + (1 - peak) * Curves.easeInOut.transform((t - .6) / .4);
  }
}

class _Burst extends StatefulWidget {
  const _Burst({super.key});
  @override
  State<_Burst> createState() => _BurstState();
}

class _BurstState extends State<_Burst> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  )..forward();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: AnimatedBuilder(
      animation: _c,
      builder: (_, _) => CustomPaint(
        size: const Size(4, 4),
        painter: _BurstPainter(Curves.easeOut.transform(_c.value)),
      ),
    ),
  );
}

class _BurstPainter extends CustomPainter {
  _BurstPainter(this.t);
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    if (t >= 1) return;
    final paint = Paint()
      ..color = const Color(0xffff7a45).withValues(alpha: 1 - t);
    for (var i = 0; i < 6; i++) {
      final a = i / 6 * math.pi * 2;
      final d = 6 + 14 * t;
      canvas.drawCircle(
        Offset(math.cos(a) * d, math.sin(a) * d),
        2.2 * (1 - .7 * t),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_BurstPainter old) => old.t != t;
}
