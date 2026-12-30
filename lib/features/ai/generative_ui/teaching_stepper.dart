part of 'teaching.dart';

// ───────────────────────── stepper ─────────────────────────

Widget buildGugaStepper(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) => _StepperView(node: node, render: render);

class _StepperView extends StatefulWidget {
  const _StepperView({
    required this.node,
    required this.render,
    this.count,
    this.explanation,
  });
  final int? count;
  final String? explanation;
  final GugaUiNodeRecord node;
  final GugaRenderContext render;

  @override
  State<_StepperView> createState() => _StepperViewState();
}

class _StepperViewState extends State<_StepperView>
    with WidgetsBindingObserver {
  final _trackFocus = FocusNode();
  Timer? _timer;
  ScrollPosition? _scrollPosition;
  bool _framePending = false;
  bool _advancing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _pause();
  }

  @override
  void didUpdateWidget(_StepperView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.render.controller != widget.render.controller ||
        oldWidget.node.props['bind'] != _bind) {
      oldWidget.render.controller.removeListener(_onControllerChanged);
      _stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = Scrollable.maybeOf(context)?.position;
    if (next != _scrollPosition) {
      _scrollPosition?.removeListener(_afterScroll);
      _scrollPosition = next;
      next?.addListener(_afterScroll);
    }
    if (!TickerMode.valuesOf(context).enabled) _stop();
  }

  void _afterScroll() {
    if (_timer == null || _framePending) return;
    _framePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _framePending = false;
      if (mounted && _timer != null && !_isVisible()) _pause();
    });
  }

  bool _isVisible() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    final view = View.of(context);
    var visible = (box.localToGlobal(Offset.zero) & box.size).intersect(
      Offset.zero & (view.physicalSize / view.devicePixelRatio),
    );
    // 聊天列表可能只占屏幕的一部分。逐层检查实际视口，包括嵌套滚动。
    for (var p = box.parent; p != null; p = p.parent) {
      if (p is RenderBox && p is RenderAbstractViewport) {
        visible = visible.intersect(p.localToGlobal(Offset.zero) & p.size);
      }
    }
    return !visible.isEmpty;
  }

  void _onControllerChanged() {
    if (!_advancing) _pause();
  }

  void _pause() {
    if (mounted && _timer != null) setState(_stop);
  }

  String get _bind => widget.node.props['bind'] as String;
  GugaStateDef get _def =>
      widget.render.controller.document.header.state[_bind]!;
  int get _count =>
      widget.count ?? ((_def.max! - _def.min!) / _def.step!).round() + 1;
  double get _index {
    final v = (widget.render.controller.get(_bind) as num).toDouble();
    final position = (v - _def.min!) / _def.step!;
    final tick = position.roundToDouble();
    return (position - tick).abs() <= 1e-7 ? tick : position;
  }

  // 非整档初值向任一方向移动时，先到该方向的第一个刻度。
  int get _next => _index.floor() + 1;
  int get _previous => _index.ceil() - 1;

  void _goto(int i, {bool stopPlayback = true}) {
    if (stopPlayback) _pause();
    final next = i.clamp(0, _count - 1);
    if (next == _index) return;
    if (stopPlayback) HapticFeedback.selectionClick();
    _advancing = true;
    try {
      widget.render.controller.set(_bind, _def.min! + next * _def.step!);
    } on GugaUiProtocolException {
      _pause(); // 控制器已回滚，本次播放不能继续。
    } finally {
      _advancing = false;
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    widget.render.controller.removeListener(_onControllerChanged);
  }

  void _togglePlay() {
    if (_timer != null) return _pause();
    if (_index >= _count - 1) _goto(0);
    widget.render.controller.addListener(_onControllerChanged);
    setState(() {
      _timer = Timer.periodic(const Duration(milliseconds: 900), (t) {
        if (!mounted) return t.cancel();
        if (!_isVisible()) return _pause();
        _goto(_next, stopPlayback: false);
        if (_index >= _count - 1) _pause();
      });
    });
  }

  @override
  void dispose() {
    _stop();
    _scrollPosition?.removeListener(_afterScroll);
    _trackFocus.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = _dark(context);
    final ios = IosColors.of(context);
    final label = widget.node.props['label'] as String;
    final unit = widget.node.props['unit'] as String?;
    final u = unit != null && unit.isNotEmpty ? ' $unit' : '';
    final value = (widget.render.controller.get(_bind) as num).toDouble();
    final locked = widget.render.v2 && widget.render.streaming;
    final idx = _index, n = _count;
    final shown = '${gugaDisplay(value, digits: widget.render.v2 ? 4 : 2)}$u';
    final caption = widget.node.props['labelIncludesValue'] == true
        ? label
        : '$label $shown';
    final tickStyle = TextStyle(
      fontSize: 12,
      color: ios.secondary,
      fontFeatures: _tabular,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Focus(
          key: ValueKey('guga-step-focus-$_bind'),
          focusNode: _trackFocus,
          includeSemantics: false,
          onFocusChange: (_) {
            if (mounted) setState(() {});
          },
          onKeyEvent: (node, event) {
            if (locked || event is! KeyDownEvent) return KeyEventResult.ignored;
            if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
              _goto(_next);
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
              _goto(_previous);
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.space &&
                node.hasPrimaryFocus) {
              _togglePlay();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: Semantics(
            key: ValueKey('guga-step-summary-$_bind'),
            focusable: true,
            focused: _trackFocus.hasPrimaryFocus,
            onFocus: _trackFocus.requestFocus,
            slider: true,
            container: true,
            liveRegion: true,
            excludeSemantics: true,
            label: [
              if (idx == idx.round() && idx >= 0 && idx < n)
                '$caption，第 ${idx.round() + 1} 步，共 $n 步'
              else
                caption,
              ?(widget.explanation ?? widget.render.stepExplanation),
            ].join('。'),
            onIncrease: !locked && idx < n - 1 ? () => _goto(_next) : null,
            onDecrease: !locked && idx > 0 ? () => _goto(_previous) : null,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: _trackFocus.hasPrimaryFocus
                    ? Border.all(
                        color: Theme.of(context).colorScheme.onSurface,
                        width: 2,
                      )
                    : null,
                borderRadius: BorderRadius.circular(12),
              ),
              child: _StepTrack(
                count: n,
                index: idx.clamp(0.0, n - 1.0),
                dark: dark,
                onSelect: _goto,
              ),
            ),
          ),
        ),
        ExcludeSemantics(
          child: Row(
            children: [
              Expanded(
                child: Text(
                  gugaDisplay(_def.min!, digits: widget.render.v2 ? 4 : 2),
                  style: tickStyle,
                ),
              ),
              Expanded(
                flex: 3,
                child: Text(
                  caption,
                  textAlign: TextAlign.center,
                  style: tickStyle.copyWith(
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  gugaDisplay(
                    _def.min! + (n - 1) * _def.step!,
                    digits: widget.render.v2 ? 4 : 2,
                  ),
                  textAlign: TextAlign.right,
                  style: tickStyle,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 7),
        Row(
          children: [
            Expanded(
              child: _StepButton(
                key: ValueKey('guga-step-prev-$_bind'),
                label: '上一步',
                icon: Icons.chevron_left_rounded,
                iconFirst: true,
                dark: dark,
                onTap: !locked && idx > 0 ? () => _goto(_previous) : null,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _StepButton(
                key: ValueKey('guga-step-next-$_bind'),
                label: '下一步',
                icon: Icons.chevron_right_rounded,
                dark: dark,
                onTap: !locked && idx < n - 1 ? () => _goto(_next) : null,
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 48,
              child: _StepButton(
                key: ValueKey('guga-step-play-$_bind'),
                label: _timer != null ? '暂停' : (idx >= n - 1 ? '重新演示' : '播放'),
                icon: _timer != null
                    ? Icons.pause_rounded
                    : (idx >= n - 1
                          ? Icons.replay_rounded
                          : Icons.play_arrow_rounded),
                iconOnly: true,
                dark: dark,
                onTap: locked ? null : _togglePlay,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// 上一步 / 下一步 / 播放：统一描边按钮，不用实心主色。
class _StepButton extends StatelessWidget {
  const _StepButton({
    super.key,
    required this.label,
    required this.icon,
    required this.dark,
    required this.onTap,
    this.iconOnly = false,
    this.iconFirst = false,
  });

  final String label;
  final IconData icon;
  final bool dark, iconOnly, iconFirst;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final ink = Theme.of(context).colorScheme.onSurface;
    final fg = enabled
        ? ink
        : IosColors.of(context).secondary.withValues(alpha: .5);
    final text = Flexible(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(label, style: TextStyle(fontSize: 14, color: fg)),
      ),
    );
    final ic = Icon(icon, size: iconOnly ? 20 : 17, color: fg);
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      container: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(19),
        child: ExcludeSemantics(
          child: Padding(
            padding: EdgeInsets.symmetric(
              vertical: 5,
              horizontal: iconOnly ? 5 : 0,
            ),
            child: Container(
              height: 38,
              padding: iconOnly
                  ? null
                  : const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: gugaCellFill(dark),
                borderRadius: BorderRadius.circular(19),
                border: Border.all(color: gugaCardLine(dark)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: iconOnly
                    ? [ic]
                    : iconFirst
                    ? [ic, const SizedBox(width: 2), text]
                    : [text, const SizedBox(width: 2), ic],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StepTrack extends StatelessWidget {
  const _StepTrack({
    required this.count,
    required this.index,
    required this.dark,
    required this.onSelect,
  });

  final int count;
  final double index;
  final bool dark;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        const pad = 11.0;
        void pick(double dx) {
          final w = box.maxWidth - pad * 2;
          onSelect(((dx - pad) / w * (count - 1)).round().clamp(0, count - 1));
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => pick(d.localPosition.dx),
          onHorizontalDragStart: (d) => pick(d.localPosition.dx),
          onHorizontalDragUpdate: (d) => pick(d.localPosition.dx),
          child: SizedBox(
            height: 48,
            width: double.infinity,
            child: CustomPaint(
              painter: _TrackPainter(
                count: count,
                index: index,
                dark: dark,
                pad: pad,
                rail: IosColors.of(context).fill,
                card: gugaCellFill(dark),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _TrackPainter extends CustomPainter {
  const _TrackPainter({
    required this.count,
    required this.index,
    required this.dark,
    required this.pad,
    required this.rail,
    required this.card,
  });
  final int count;
  final double index;
  final bool dark;
  final double pad;
  final Color rail, card;

  @override
  void paint(Canvas canvas, Size size) {
    // 灰色轨道 + 白色圆钮（带轻投影），与网页版一致。
    final y = size.height / 2;
    final w = size.width - pad * 2;
    double x(double i) => pad + (count == 1 ? 0 : w * i / (count - 1));
    canvas.drawRRect(
      RRect.fromLTRBR(0, y - 3, size.width, y + 3, const Radius.circular(3)),
      Paint()..color = rail,
    );
    final c = Offset(x(index), y);
    canvas.drawCircle(
      c.translate(0, 1),
      11,
      Paint()
        ..color = Colors.black.withValues(alpha: dark ? .45 : .22)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
    );
    canvas.drawCircle(c, 11, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_TrackPainter old) =>
      old.count != count ||
      old.index != index ||
      old.dark != dark ||
      old.rail != rail;
}
