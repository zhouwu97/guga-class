import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../mascot.dart';
import 'stage.dart';

/// 立绘小咕嘎在 AI 页里的布局，像面对面说话：她从头到裙摆站在画面里，位置不随内容变；
/// 身前自下而上是输入框、卡片和她说的话。上拉对话框展开成抽屉，看完整对话，她缩到顶上露个头。
class LivePetScene extends StatefulWidget {
  const LivePetScene({
    super.key,
    required this.controller,
    required this.mood,
    required this.active,
    required this.chat,
    required this.open,
    required this.asking,
    required this.talk,
    required this.log,
    required this.title,
    required this.status,
    required this.paper,
    required this.top,
    required this.bottom,
    required this.composer,
    this.menu,
    this.menuBarrier,
    required this.lift,
    required this.liftMost,
    required this.onKeyboard,
    required this.onReveal,
    required this.speech,
    required this.onInteract,
    required this.onDismissSpeech,
    required this.onMiss,
  });

  final LivePetController controller;
  final PetMood mood;

  final bool active;

  /// 已经开始对话，可以展开抽屉。
  final bool chat;

  /// 对话框是否展开成抽屉。
  final ValueNotifier<bool> open;

  /// 有要确认的内容，允许长得更高。
  final bool asking;

  /// 她身前的话和卡片。参数是对话框顶上的横杠。
  final Widget Function(Widget grip) talk;

  /// 抽屉里的完整对话，展开或拖动时才挂载。
  final WidgetBuilder log;
  final String title;

  /// 抽屉展开时她旁边的状态气泡，没什么可说时不显示。
  final Widget status;
  final Color paper;

  /// 顶栏下沿、底栏占去的高度。
  final double top, bottom;

  /// 常驻的输入框，停在底栏上方，键盘弹起时贴住键盘。
  final Widget composer;
  final Widget? menu, menuBarrier;

  /// 选图抽屉占去的高度，超过 [liftMost] 时输入框不再跟着抬。
  final ValueListenable<double> lift;
  final double liftMost;
  final ValueChanged<double> onKeyboard;

  /// 抽屉刚露出来，页面把列表滚到该看的地方。
  final VoidCallback onReveal;
  final PetSpeech? speech;
  final ValueChanged<PetInteraction> onInteract;
  final VoidCallback onDismissSpeech, onMiss;

  /// 抽屉展开时她露头的高度。
  static const head = 72.0, corner = 26.0, gap = 8.0, composerHeight = 52.0;

  /// 抽屉里至少要留这么高给消息，不够就不展开。
  static const _readable = 150.0;

  @override
  State<LivePetScene> createState() => _LivePetSceneState();
}

class _LivePetSceneState extends State<LivePetScene>
    with SingleTickerProviderStateMixin {
  late final _drawer = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 360),
    value: widget.open.value && widget.chat ? 1 : 0,
  );
  bool _fits = true, _still = false, _ticking = true, _dragging = false;
  bool _revealed = false;
  double _dragged = 0, _reach = 1, _target = 0;

  @override
  void initState() {
    super.initState();
    widget.controller
      ..addListener(_ready)
      ..load();
    widget.open.addListener(_move);
    _drawer.addListener(_reveal);
  }

  void _ready() {
    if (mounted) setState(() {});
  }

  void _reveal() {
    final shown = _drawer.value > 0;
    if (shown == _revealed) return;
    _revealed = shown;
    if (shown) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _revealed) widget.onReveal();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    _ticking = TickerMode.valuesOf(context).enabled;
    _move();
    _sync();
  }

  @override
  void didUpdateWidget(LivePetScene old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller
        ..removeListener(_ready)
        ..show(this, visible: false, still: _still);
      widget.controller
        ..addListener(_ready)
        ..load();
    }
    if (old.open != widget.open) {
      old.open.removeListener(_move);
      widget.open.addListener(_move);
    }
    _move();
    _sync();
  }

  void _sync() => widget.controller.sync(widget.mood);

  void _move() {
    if (!mounted) return;
    // 拖动时要跟手，曲线只用在松手以后。
    if (!_dragging) {
      final to = widget.open.value && widget.chat && _fits ? 1.0 : 0.0;
      if (_still || !widget.active) {
        _drawer.value = to;
      } else if (_target != to || !_drawer.isAnimating && _drawer.value != to) {
        _target = to;
        _drawer.animateTo(to, curve: Curves.easeOutCubic);
      }
    }
    widget.controller.show(
      this,
      visible: widget.active && _ticking,
      still: _still,
    );
  }

  void _dragStart(DragStartDetails _) {
    setState(() => _dragging = true);
    _drawer.stop();
    _target = -1;
    _dragged = _drawer.value;
  }

  void _drag(DragUpdateDetails event) {
    _dragged -= event.delta.dy / _reach;
    _drawer.value = _dragged.clamp(0, 1);
  }

  void _dragEnd([DragEndDetails? event]) {
    if (!_dragging || !mounted) return;
    setState(() => _dragging = false);
    final speed = event?.primaryVelocity ?? 0;
    final open = speed.abs() > 300 ? speed < 0 : _drawer.value > .4;
    if (widget.open.value != open) {
      widget.open.value = open;
    } else {
      _move();
    }
  }

  @override
  void dispose() {
    widget.controller
      ..removeListener(_ready)
      ..show(this, visible: false, still: _still);
    widget.open.removeListener(_move);
    _drawer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 键盘每动一帧只重排，话和完整对话用同一份部件，不跟着重建。
    final talk = widget.talk(_grip(context, false));
    final log = Builder(builder: widget.log);
    return ValueListenableBuilder(
      valueListenable: widget.lift,
      builder: (context, sheet, _) {
        final keyboard = MediaQuery.viewInsetsOf(context).bottom;
        widget.onKeyboard(keyboard);
        final lift = math.max(keyboard, math.min(sheet, widget.liftMost));
        return _scene(context, _rise(lift), talk, log);
      },
    );
  }

  double _rise(double inset) =>
      math.max(widget.bottom, inset > 0 ? inset + LivePetScene.gap : 0);

  Widget _scene(BuildContext context, double bottom, Widget talk, Widget log) =>
      LayoutBuilder(
        builder: (context, box) {
          final fits =
              box.maxHeight - widget.top - LivePetScene.head >=
              LivePetScene._readable;
          if (fits != _fits) {
            _fits = fits;
            WidgetsBinding.instance.addPostFrameCallback((_) => _move());
          }
          _reach = math.max(160, (box.maxHeight - widget.top) * .5);
          final scheme = Theme.of(context).colorScheme;
          final dark = scheme.brightness == Brightness.dark;
          Color tint(double a) => Color.alphaBlend(
            scheme.primary.withValues(alpha: a),
            widget.paper,
          );
          // 她站的位置按输入框停在底栏上方时算，键盘弹起时不动。
          final stand =
              widget.bottom + LivePetScene.composerHeight + LivePetScene.gap;
          return CustomMultiChildLayout(
            delegate: _SceneLayout(
              drawer: _drawer,
              asking: widget.asking,
              home: !widget.chat,
              top: widget.top,
              bottom: bottom,
              stand: stand,
            ),
            children: [
              LayoutId(
                id: _Part.backdrop,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onMiss,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          tint(dark ? .26 : .22),
                          tint(dark ? .15 : .1),
                          widget.paper,
                        ],
                        stops: const [0, .58, 1],
                      ),
                    ),
                    child: DecoratedBox(
                      // 她身后一圈柔光，把人从底色里托出来。
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          center: const Alignment(0, -.28),
                          radius: .66,
                          colors: [
                            dark
                                ? scheme.primary.withValues(alpha: .2)
                                : Colors.white.withValues(alpha: .85),
                            (dark ? scheme.primary : Colors.white).withValues(
                              alpha: 0,
                            ),
                          ],
                        ),
                      ),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
              LayoutId(
                id: _Part.stage,
                child: AnimatedOpacity(
                  opacity: widget.controller.ready ? 1 : 0,
                  duration: Duration(milliseconds: _still ? 0 : 260),
                  child: TextFieldTapRegion(
                    child: LivePetStage(
                      widget.controller,
                      top: widget.top,
                      bottom: stand,
                      drawer: _drawer,
                      onInteract: widget.onInteract,
                    ),
                  ),
                ),
              ),
              // 裙摆在卡片两侧和底栏后面淡进背景，不留切口。
              LayoutId(
                id: _Part.fade,
                child: _veil(
                  widget.paper,
                  _SceneLayout.veil / (stand + _SceneLayout.veil),
                ),
              ),
              LayoutId(
                id: _Part.talk,
                child: AnimatedBuilder(
                  animation: _drawer,
                  child: TextFieldTapRegion(child: talk),
                  builder: (_, child) {
                    final d = _drawer.value;
                    return IgnorePointer(
                      ignoring: d > 0,
                      child: ExcludeSemantics(
                        excluding: d > 0,
                        child: Visibility.maintain(
                          visible: d < .4,
                          // 层级不能随进度变，否则拖到一半横杠被重建，收不到松手。
                          child: Opacity(
                            opacity: (1 - d * 2.5).clamp(0, 1),
                            child: child,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              LayoutId(
                id: _Part.drawer,
                child: AnimatedBuilder(
                  animation: _drawer,
                  builder: (context, _) => _drawer.value == 0 && !_dragging
                      ? const SizedBox.shrink()
                      : _sheet(context, bottom),
                ),
              ),
              LayoutId(
                id: _Part.status,
                child: AnimatedBuilder(
                  animation: _drawer,
                  child: TextFieldTapRegion(child: widget.status),
                  builder: (_, child) => _drawer.value < .5
                      ? const SizedBox.shrink()
                      : Opacity(opacity: _drawer.value * 2 - 1, child: child),
                ),
              ),
              LayoutId(
                id: _Part.speech,
                child: TextFieldTapRegion(
                  child: PetSpeechBubble(
                    speech: widget.speech,
                    onDismiss: widget.onDismissSpeech,
                  ),
                ),
              ),
              if (widget.menuBarrier case final barrier?)
                LayoutId(id: _Part.barrier, child: barrier),
              LayoutId(
                key: const ValueKey(_Part.composer),
                id: _Part.composer,
                child: widget.composer,
              ),
              if (widget.menu case final menu?)
                LayoutId(id: _Part.menu, child: menu),
            ],
          );
        },
      );

  Widget _veil(Color color, double solid) => IgnorePointer(
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withValues(alpha: 0), color],
          stops: [0, solid],
        ),
      ),
      child: const SizedBox.expand(),
    ),
  );

  Widget _sheet(BuildContext context, double bottom) {
    // 键盘弹起时消息跟着让开，平时从输入框和底栏后面滚过。
    final covered = math.max(0.0, bottom - widget.bottom);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: widget.paper,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(LivePetScene.corner),
        ),
        boxShadow: const [BoxShadow(color: Color(0x1a1e2846), blurRadius: 24)],
      ),
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(LivePetScene.corner),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Padding(
              padding: EdgeInsets.only(bottom: covered),
              child: widget.log(context),
            ),
            // 正文从横杠下面淡出，不和它叠在一起。
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 46,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        widget.paper,
                        widget.paper,
                        widget.paper.withValues(alpha: 0),
                      ],
                      stops: const [0, .6, 1],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: bottom + LivePetScene.composerHeight + 28,
              child: _veil(widget.paper, .3),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 34,
              child: _grip(context, true),
            ),
          ],
        ),
      ),
    );
  }

  /// 横杠：上拉或点一下展开整段对话，下拉收回。
  Widget _grip(BuildContext context, bool open) {
    final ink = Theme.of(context).colorScheme.onSurface;
    void toggle() => widget.open.value = !open;
    return _GripGuard(
      // 横杠在拖动中被撤走时没有松手事件，按松手处理。
      onGone: _dragEnd,
      child: Semantics(
        button: true,
        label: open ? '收起完整对话' : '展开完整对话',
        onTap: toggle,
        excludeSemantics: true,
        child: GestureDetector(
          key: ValueKey(open ? 'guga-pet-log-grip' : 'guga-pet-grip'),
          behavior: HitTestBehavior.opaque,
          onTap: toggle,
          onVerticalDragStart: _dragStart,
          onVerticalDragUpdate: _drag,
          onVerticalDragEnd: _dragEnd,
          onVerticalDragCancel: _dragEnd,
          child: Stack(
            children: [
              Align(
                alignment: const Alignment(0, -.45),
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: ink.withValues(alpha: .2),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              if (open)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    child: FractionallySizedBox(
                      widthFactor: .4,
                      child: Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: ink.withValues(alpha: .6),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GripGuard extends StatefulWidget {
  const _GripGuard({required this.onGone, required this.child});
  final VoidCallback onGone;
  final Widget child;

  @override
  State<_GripGuard> createState() => _GripGuardState();
}

class _GripGuardState extends State<_GripGuard> {
  @override
  void dispose() {
    final gone = widget.onGone;
    WidgetsBinding.instance.addPostFrameCallback((_) => gone());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

enum _Part {
  backdrop,
  stage,
  fade,
  talk,
  drawer,
  status,
  speech,
  barrier,
  composer,
  menu,
}

class _SceneLayout extends MultiChildLayoutDelegate {
  _SceneLayout({
    required this.drawer,
    required this.asking,
    required this.home,
    required this.top,
    required this.bottom,
    required this.stand,
  }) : super(relayout: drawer);
  final Animation<double> drawer;
  final bool asking, home;
  final double top, bottom, stand;

  static const _gap = 12.0, veil = 130.0;

  @override
  void performLayout(Size size) {
    final d = drawer.value;
    var floor = size.height - bottom;
    {
      final wide = math.min(size.width - 32, 620.0);
      final field = layoutChild(
        _Part.composer,
        BoxConstraints(
          minWidth: wide,
          maxWidth: wide,
          maxHeight: math.max(0, floor - top),
        ),
      );
      floor -= field.height;
      positionChild(_Part.composer, Offset((size.width - wide) / 2, floor));
      // 输入卡会随草稿、附件和工具行增高。菜单贴住实际卡片上沿。
      if (hasChild(_Part.barrier)) {
        layoutChild(_Part.barrier, BoxConstraints.tight(size));
        positionChild(_Part.barrier, Offset.zero);
      }
      if (hasChild(_Part.menu)) {
        final menu = layoutChild(
          _Part.menu,
          BoxConstraints(
            minWidth: wide,
            maxWidth: wide,
            maxHeight: math.max(0, floor - top),
          ),
        );
        positionChild(
          _Part.menu,
          Offset((size.width - wide) / 2, floor - menu.height),
        );
      }
    }
    // 横屏放不下上下两层，她站左边，话在右边。
    final side = size.height < 520 && size.width > size.height * 1.2;
    final column = side ? size.width / 2 : size.width;
    final width = math.min(column - 32, 560.0);
    // 平时最多占一半，脸始终露着；要确认的内容多给一些。
    final room = floor - top - _gap;
    final most = side
        ? room
        : math.max(
            120.0,
            room *
                (asking
                    ? .6
                    : home
                    ? .56
                    : .5),
          );
    final talk = layoutChild(
      _Part.talk,
      BoxConstraints(
        minWidth: width,
        maxWidth: width,
        maxHeight: math.max(0, math.min(room, most)),
      ),
    );
    final talkTop = floor - talk.height;
    positionChild(
      _Part.talk,
      Offset(size.width - column + (column - width) / 2, talkTop + d * 24),
    );

    layoutChild(_Part.backdrop, BoxConstraints.tight(size));
    positionChild(_Part.backdrop, Offset.zero);
    layoutChild(_Part.stage, BoxConstraints.tight(size));
    final left = side ? column / 2 * (1 - d) : 0.0;
    positionChild(_Part.stage, Offset(-left, 0));
    // 到输入框上沿正好全白，裙摆的切口在它下面。
    final hem = size.height - stand - veil;
    layoutChild(
      _Part.fade,
      BoxConstraints.tight(Size(size.width, math.max(0, size.height - hem))),
    );
    positionChild(_Part.fade, Offset(0, hem));

    final full = math.max(0.0, size.height - top - LivePetScene.head);
    layoutChild(_Part.drawer, BoxConstraints.tight(Size(size.width, full)));
    positionChild(_Part.drawer, Offset(0, size.height - full * d));

    // 抽屉展开时她只露头，气泡在旁边。
    final beside = size.width / 2 + 50;
    final status = layoutChild(
      _Part.status,
      BoxConstraints(
        maxWidth: math.max(0, math.min(size.width - beside - 8, 170)),
        maxHeight: 84,
      ),
    );
    positionChild(
      _Part.status,
      Offset(math.min(beside, size.width - status.width - 8), top + 4),
    );
    final bubble = layoutChild(
      _Part.speech,
      BoxConstraints(maxWidth: math.max(0, size.width - 28), maxHeight: 120),
    );
    final edge = d > .5 ? top + LivePetScene.head : talkTop;
    positionChild(
      _Part.speech,
      Offset((size.width - bubble.width) / 2 - left, edge - 10 - bubble.height),
    );
  }

  @override
  bool shouldRelayout(_SceneLayout old) =>
      old.top != top ||
      old.bottom != bottom ||
      old.stand != stand ||
      old.asking != asking ||
      old.home != home ||
      old.drawer != drawer;
}
