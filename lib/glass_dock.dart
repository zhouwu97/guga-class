import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import 'glass/glass_bar.dart';
import 'haptic_curve.dart';
import 'ios.dart';
import 'platform/projection.dart' show schedulePlatform;

/// 苹果风液态玻璃：半透明磨砂 + 顶亮底暗的描边高光 + 只落在外侧的柔和投影。
/// 尺寸照沈理液态玻璃导航（高 64、圆角 32）。
class GlassSurface extends StatelessWidget {
  const GlassSurface({super.key, required this.radius, required this.child});
  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final r = BorderRadius.circular(radius);
    return CustomPaint(
      painter: _GlassPainter(radius, dark, foreground: false),
      foregroundPainter: _GlassPainter(radius, dark, foreground: true),
      child: ClipRRect(
        borderRadius: r,
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: ColoredBox(
            color: dark ? const Color(0xD92A2E31) : const Color(0xE0FFFFFF),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _GlassPainter extends CustomPainter {
  const _GlassPainter(this.radius, this.dark, {required this.foreground});
  final double radius;
  final bool dark, foreground;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    if (foreground) {
      // 描边：顶部一道亮边，往下渐隐，像玻璃边缘反光。
      canvas.drawRRect(
        rrect.deflate(.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: dark
                ? const [Color(0x33FFFFFF), Color(0x0FFFFFFF)]
                : const [Color(0xF2FFFFFF), Color(0x14000000)],
          ).createShader(rect),
      );
      return;
    }
    // 投影只画在玻璃外侧，避免透过半透明玻璃把底色压灰。
    canvas.save();
    canvas.clipPath(
      Path.combine(
        PathOperation.difference,
        Path()..addRect(rect.inflate(60)),
        Path()..addRRect(rrect),
      ),
    );
    for (final (alpha, blur, dy) in [
      (dark ? .5 : .16, 15.0, 10.0),
      (dark ? .4 : .08, 1.5, 1.0),
    ]) {
      canvas.drawRRect(
        rrect.shift(Offset(0, dy)),
        Paint()
          ..color = Colors.black.withValues(alpha: alpha)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, blur),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlassPainter old) =>
      old.radius != radius || old.dark != dark;
}

/// 右下圆钮在当前标签下做的事。
class DockAction {
  const DockAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.onHold,
    this.charge = false,
  });
  final IconData icon;

  /// 读屏说明；图标随标签变化，靠它说清这一下做什么。
  final String label;
  final VoidCallback onTap;

  /// 长按：默认按住 0.45 秒触发；[charge] 为真时要按满 1.3 秒、外圈走完一圈才触发。
  final VoidCallback? onHold;
  final bool charge;
}

/// 咕嘎底栏：左侧液态玻璃胶囊是「今天 / 课表 / 导入 / 设置」四个标签，
/// 右侧玻璃圆钮随标签换成那一页最常用的操作。
class GugaDock extends StatefulWidget {
  const GugaDock({
    super.key,
    required this.tab,
    required this.onTab,
    required this.action,
    this.search,
    this.searchFocus,
    this.onSearchEnd,
    this.collapsed = false,
    this.onExpand,
    this.onFold,
    this.accessory,
  });

  final int tab;
  final ValueChanged<int> onTab;
  final DockAction action;

  /// 给出时进入底部搜索：胶囊收成左边小圆（点它退出），圆钮拉长成搜索框。
  /// 展开时不自动聚焦，点到搜索框才弹键盘；[searchFocus] 让外面知道键盘是否因它弹着。
  final TextEditingController? search;
  final FocusNode? searchFocus;
  final VoidCallback? onSearchEnd;

  /// 往下滚时收起：胶囊收成只剩当前标签的小圆（点它展开），中间空出来放 [accessory]，
  /// 对应 iOS 26 标签栏的 minimize 和 bottomAccessory。
  final bool collapsed;
  final VoidCallback? onExpand;

  /// 底栏配件（「下一节」小条）。展开时托在底栏上方，收起时同一块玻璃先收窄、再落进底栏中间，
  /// 展开时反过来先升起再铺开，全程连贯不闪。[fold] 为 0 时是上方的完整样式，1 时是嵌进底栏的样式。
  final Widget Function(double fold)? accessory;

  /// 按住配件上下拖：形变直接跟手，松手按位置和速度决定收起或展开，结果交给外面记下。
  final ValueChanged<bool>? onFold;

  static const height = 64.0;

  /// 配件托在底栏上方时的高度和与底栏的间距。
  static const accessoryHeight = 50.0, accessoryGap = 10.0;

  /// 胶囊按内容宽度画：四个入口各 80，左右各留 4。
  static const capsuleWidth = 4 * 80.0 + 8;

  static const _tabItems = [
    (Icons.today_rounded, '今天', 'guga-dock-today'),
    (Icons.calendar_view_week_rounded, '课表', 'guga-dock-schedule'),
    (Icons.download_rounded, '导入', 'guga-dock-import'),
    (Icons.settings_outlined, '设置', 'guga-dock-settings'),
  ];

  @override
  State<GugaDock> createState() => _GugaDockState();
}

class _GugaDockState extends State<GugaDock> with TickerProviderStateMixin {
  bool get _folded => widget.search == null && widget.collapsed;

  /// 胶囊收窄（收起或搜索）、配件横向收窄、下落、长高、出现，各用一根弹簧。
  /// 每根弹簧快慢、回弹不同，动作自然错开：收起时配件先收窄、胶囊缩回、配件最后落下；
  /// 展开反过来，配件先升起，胶囊和配件再铺开。中途反向时接着当前速度走。
  late final _narrow = _controller(widget.search != null || _folded ? 1 : 0);
  late final _across = _controller(_folded ? 1 : 0);
  late final _drop = _controller(_folded ? 1 : 0);
  late final _grow = _controller(_folded ? 1 : 0);
  late final _presence = _controller(widget.accessory == null ? 0 : 1);

  /// 右侧圆钮拉长成搜索框；和左边胶囊收成小圆用同一套弹簧参数，两边同时动、同时落定。
  late final _search = _controller(widget.search == null ? 0 : 1);

  /// 退出搜索时输入框还在淡出，记下最后的文字，免得去读外面已经丢掉的控制器。
  String _lastQuery = '';

  AnimationController _controller(double value) =>
      AnimationController.unbounded(vsync: this, value: value);

  /// 正在显示的配件；消失动画期间还留着上一次的内容。
  late Widget Function(double)? _shown = widget.accessory;

  /// 每根弹簧正奔向的终点；页面每次重建都会走到这里，终点没变就不打断正在走的弹簧。
  final _to = <AnimationController, double>{};

  /// 手指正拖着配件：形变跟手，外面的重建不去打断。
  bool _dragging = false;
  double _dragFrom = 0, _dragAt = 0;

  /// 拖一格（收起与展开之间）对应的手指位移。
  static const _travel = 70.0;

  /// 收起和展开时各根弹簧的（响应秒数, 回弹）。回弹约 0.3，玻璃收缩到位时轻轻颠一下。
  static const _collapse = {
    #narrow: (.40, .33),
    #across: (.30, .25),
    #drop: (.50, .35),
    #grow: (.48, .37),
  };
  static const _expand = {
    #narrow: (.48, .35),
    #across: (.48, .31),
    #drop: (.36, .30),
    #grow: (.38, .30),
  };

  Map<Symbol, AnimationController> get _morph => {
    #narrow: _narrow,
    #across: _across,
    #drop: _drop,
    #grow: _grow,
  };

  @override
  void didUpdateWidget(GugaDock old) {
    super.didUpdateWidget(old);
    if (!_dragging) {
      final fold = _folded ? 1.0 : 0.0;
      final narrow = widget.search != null || _folded ? 1.0 : 0.0;
      final tune = fold == 1 || narrow == 1 ? _collapse : _expand;
      _spring(_narrow, narrow, tune[#narrow]!);
      for (final key in const [#across, #drop, #grow]) {
        _spring(_morph[key]!, fold, tune[key]!);
      }
    }
    final searching = widget.search != null ? 1.0 : 0.0;
    _spring(
      _search,
      searching,
      searching == 1 ? _collapse[#narrow]! : _expand[#narrow]!,
    );
    final query = old.search;
    if (widget.search == null && query != null) _lastQuery = query.text;
    if (widget.accessory != null) {
      _shown = widget.accessory;
      _spring(_presence, 1, (.46, .35));
    } else if (_shown != null) {
      _spring(
        _presence,
        0,
        (.32, .25),
        done: () {
          if (widget.accessory == null) setState(() => _shown = null);
        },
      );
    }
  }

  void _spring(
    AnimationController c,
    double target,
    (double, double) tune, {
    double? velocity,
    VoidCallback? done,
  }) {
    if (velocity == null && (_to[c] ?? c.value) == target) return;
    _to[c] = target;
    if (MediaQuery.disableAnimationsOf(context)) {
      c.value = target;
      done?.call();
      return;
    }
    final (response, bounce) = tune;
    // 弹簧按容差判停，停时离终点还差一丝；走完（不是被新弹簧打断）就对齐到终点。
    c
        .animateWith(
          SpringSimulation(
            SpringDescription.withDurationAndBounce(
              duration: Duration(milliseconds: (response * 1000).round()),
              bounce: bounce,
            ),
            c.value,
            target,
            velocity ?? c.velocity,
          ),
        )
        .then((_) {
          if (!mounted || _to[c] != target) return;
          c.value = target;
          done?.call();
        });
  }

  /// UIScrollView 的橡皮筋：拖过头越拖越沉，最多挪出 [limit]。
  static double _rubber(double x, double limit) =>
      (1 - 1 / (x * .55 / limit + 1)) * limit;

  void _dragStart(DragStartDetails _) {
    _dragging = true;
    _dragFrom = _folded ? 1 : 0;
    _dragAt = _dragFrom;
    for (final c in _morph.values) {
      c.stop();
    }
  }

  void _dragUpdate(DragUpdateDetails d) {
    if (!_dragging) return;
    _dragAt += d.delta.dy / _travel;
    var f = _dragAt;
    if (f < 0) f = -_rubber(-f * _travel, 22) / _travel;
    if (f > 1) f = 1 + _rubber((f - 1) * _travel, 14) / _travel;
    // 跟手时横向收窄比下落快，和弹簧走的先后一致。
    _across.value = f <= 0 || f >= 1 ? f : math.min(1.0, f * 1.7);
    _drop.value = f;
    _grow.value = f;
    if (widget.search == null) _narrow.value = f;
  }

  void _dragEnd(DragEndDetails d) {
    if (!_dragging) return;
    _dragging = false;
    final velocity = (d.primaryVelocity ?? 0) / _travel;
    final projected = _drop.value + velocity * .16;
    final fold = projected > .5 ? 1.0 : 0.0;
    final tune = fold == 1 ? _collapse : _expand;
    for (final e in _morph.entries) {
      _spring(e.value, fold, tune[e.key]!, velocity: velocity);
    }
    if ((fold == 1) != _folded) {
      HapticFeedback.selectionClick();
      widget.onFold?.call(fold == 1);
    }
  }

  @override
  void dispose() {
    for (final c in [..._morph.values, _presence, _search]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final shown = _shown;
    const lift = GugaDock.accessoryHeight + GugaDock.accessoryGap;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: SizedBox(
        // 有配件时多出上方一格给它；底栏一行始终贴底，这一格出现、消失时底栏不动。
        height: GugaDock.height + (shown == null ? 0 : lift),
        // 胶囊靠左、圆钮靠右，多出的宽度留作中间空隙；窄屏时胶囊缩短，空隙至少 8。
        child: LayoutBuilder(
          builder: (context, box) {
            final width = box.maxWidth;
            final full = math.min(
              GugaDock.capsuleWidth,
              width - GugaDock.height - 8,
            );
            final row = shown == null ? 0.0 : lift;
            return AnimatedBuilder(
              animation: Listenable.merge([
                ..._morph.values,
                _presence,
                _search,
              ]),
              builder: (context, _) {
                // 回弹时小圆会略缩过头再弹回；缩得快时被挤得略高，像一滴被捏扁的玻璃。
                final narrow = _narrow.value;
                final squeeze = still
                    ? 0.0
                    : math.min(
                        .06,
                        _narrow.velocity.abs() *
                            (full - GugaDock.height) /
                            8000,
                      );
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: 0,
                      top: row,
                      bottom: 0,
                      width: ui
                          .lerpDouble(full, GugaDock.height, narrow)!
                          .clamp(GugaDock.height - 10, full + 12),
                      child: Transform(
                        alignment: Alignment.center,
                        transform: Matrix4.diagonal3Values(
                          1 - squeeze * .4,
                          1 + squeeze,
                          1,
                        ),
                        child: _capsule(full, narrow.clamp(0.0, 1.0)),
                      ),
                    ),
                    _searchBody(width, row, still),
                    // 配件画在最上面：落下途中从缩回的胶囊上方经过，磨砂玻璃透出下面那层。
                    if (shown != null) _accessory(shown, row, still),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }

  /// 胶囊收成小圆：四个标签按原位、原尺寸不动，胶囊像窗口一样从右往左收，把它们裁进去并很快淡掉；
  /// 底下垫一颗跟着收缩的玻璃，收到后半程，当前标签（或搜索时的退出）图标才在小圆中央浮现。
  /// 展开倒着走：小圆里的图标先淡掉，四个标签在原位被慢慢露出来。标签不会被挤扁。
  Widget _capsule(double full, double narrow) {
    final search = widget.search, tab = widget.tab;
    final mini = search != null || _folded;
    // 图标透明度按 0.05 一档变，玻璃图集不用每帧重画。
    // 标签在 0.1～0.6 淡出，小圆图标在 0.45～0.75 接上，中途不留两边都看不清的空档。
    final icon = (((narrow - .45) / .3).clamp(0.0, 1.0) * 20).round() / 20;
    return Stack(
      fit: StackFit.expand,
      children: [
        // 两层一直挂着，只是不画：收展时不用临时新建玻璃，第一帧就是完整的样子。
        Visibility(
          visible: mini || narrow > .001,
          maintainState: true,
          child: IgnorePointer(
            ignoring: !mini,
            child: GlassBar(
              alwaysAccent: true,
              contentOpacity: icon,
              pressable: narrow > .98,
              onTap: (_) => search != null
                  ? widget.onSearchEnd?.call()
                  : widget.onExpand?.call(),
              items: [
                search != null
                    ? const GlassItem(
                        Icons.download_rounded,
                        '',
                        key: ValueKey('guga-dock-search-exit'),
                        semanticLabel: '退出搜索',
                      )
                    : GlassItem(
                        GugaDock._tabItems[tab].$1,
                        '',
                        key: const ValueKey('guga-dock-expand'),
                        semanticLabel: '${GugaDock._tabItems[tab].$2}，展开标签栏',
                      ),
              ],
            ),
          ),
        ),
        Visibility(
          visible: !mini || narrow < .999,
          maintainState: true,
          child: IgnorePointer(
            ignoring: mini,
            child: Opacity(
              opacity: ((.6 - narrow) / .5).clamp(0.0, 1.0),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(GugaDock.height / 2),
                child: OverflowBox(
                  alignment: Alignment.centerLeft,
                  minWidth: full,
                  maxWidth: full,
                  child: _tabs(),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 右侧同一块玻璃：平时是圆钮，搜索时向左拉长成输入框。圆钮图标在前半程淡出，
  /// 输入内容在后半程浮现；拉得快时被拉得略扁，和左边小圆的挤压呼应。
  Widget _searchBody(double width, double row, bool still) {
    final search = widget.search;
    final s = _search.value;
    final wide = width - GugaDock.height - 8;
    final stretch = still
        ? 0.0
        : math.min(
            .05,
            _search.velocity.abs() * (wide - GugaDock.height) / 9000,
          );
    final content = ((s - .35) / .4).clamp(0.0, 1.0);
    return Positioned(
      right: 0,
      top: row,
      bottom: 0,
      width: ui
          .lerpDouble(GugaDock.height, wide, s)!
          .clamp(GugaDock.height - 6, wide + 10),
      child: Transform(
        alignment: Alignment.centerRight,
        transform: Matrix4.diagonal3Values(1, 1 - stretch, 1),
        child: Stack(
          fit: StackFit.expand,
          children: [
            _ActionButton(
              widget.action,
              tab: widget.tab,
              iconOpacity: (1 - s * 2.5).clamp(0.0, 1.0),
              onSearchTap: search == null
                  ? null
                  : () => widget.searchFocus?.requestFocus(),
            ),
            // 输入内容按拉满时的宽度排好、贴着左边缘，玻璃拉长时把它一点点露出来，提示字不会被挤成省略号。
            if (content > 0)
              Opacity(
                opacity: content,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(GugaDock.height / 2),
                  child: OverflowBox(
                    alignment: Alignment.centerLeft,
                    minWidth: wide,
                    maxWidth: wide,
                    child: search != null
                        ? _SearchField(search, widget.searchFocus)
                        : IgnorePointer(child: _SearchField.ghost(_lastQuery)),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 配件的形变：收起时先收窄到两颗圆钮之间，再落进底栏、长到底栏的高度，落定时轻轻一颠；
  /// 展开时倒着走，先升起，再铺满宽度。下落越快被拉得越长。
  Widget _accessory(Widget Function(double) build, double row, bool still) {
    const lift = GugaDock.accessoryHeight + GugaDock.accessoryGap;
    const inset = GugaDock.height + 8;
    final across = _across.value.clamp(-.15, 1.1),
        drop = _drop.value.clamp(-.5, 1.3),
        grow = _grow.value.clamp(-.3, 1.2),
        presence = _presence.value.clamp(0.0, 1.1);
    final stretch = still
        ? 0.0
        : math.min(.07, _drop.velocity.abs() * lift / 4200);
    final scale = .6 + .4 * presence;
    // 消失时缩小、沉回底栏；出现时从底栏弹出来。
    final sink = (1 - math.min(1.0, presence)) * 22;
    return Positioned(
      left: inset * across,
      right: inset * across,
      top: row - lift * (1 - drop) + sink,
      height:
          GugaDock.accessoryHeight +
          (GugaDock.height - GugaDock.accessoryHeight) * grow,
      child: IgnorePointer(
        // 正在消失的配件不再接点按和拖动。
        ignoring: widget.accessory == null,
        child: GestureDetector(
          onVerticalDragStart: _dragStart,
          onVerticalDragUpdate: _dragUpdate,
          onVerticalDragEnd: _dragEnd,
          onVerticalDragCancel: () => _dragEnd(DragEndDetails()),
          child: Opacity(
            opacity: (presence * 1.4).clamp(0.0, 1.0),
            child: Transform(
              alignment: Alignment.center,
              transform: Matrix4.diagonal3Values(
                (1 - stretch * .5) * scale,
                (1 + stretch) * scale,
                1,
              ),
              child: build(grow.clamp(0.0, 1.0)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tabs() => _PressBounce(
    key: const ValueKey('tabs'),
    child: GlassBar(
      selected: widget.tab,
      onTap: widget.onTab,
      items: [
        for (final (icon, label, key) in GugaDock._tabItems)
          GlassItem(icon, label, key: ValueKey(key)),
      ],
    ),
  );
}

/// 按住底栏上下拖：底栏带 iOS 橡皮筋阻尼跟手，松手弹回原位，只是手感，不改收展。
/// 收展交给页面滚动；唯一的例外是收起后把小圆往上拖或往上甩，等于把底栏拉回来，跨过门槛当下展开并轻震。
/// 往下拖的阻尼更重，手感上就告诉人这个方向没有事情发生。
class DockSwipe extends StatefulWidget {
  const DockSwipe({
    super.key,
    required this.collapsed,
    required this.onChanged,
    this.enabled = true,
    required this.child,
  });
  final bool collapsed, enabled;
  final ValueChanged<bool> onChanged;
  final Widget child;

  @override
  State<DockSwipe> createState() => _DockSwipeState();
}

class _DockSwipeState extends State<DockSwipe>
    with SingleTickerProviderStateMixin {
  late final offset = AnimationController.unbounded(vsync: this);
  double drag = 0;

  @override
  void dispose() {
    offset.dispose();
    super.dispose();
  }

  /// UIScrollView 的橡皮筋公式：拖得越远越拖不动；往上最多挪出 36，往下只给 16。
  static double rubber(double x) {
    final limit = x < 0 ? 36.0 : 16.0;
    final r = (1 - 1 / (x.abs() * .55 / limit + 1)) * limit;
    return x < 0 ? -r : r;
  }

  void expand() {
    if (!widget.collapsed) return;
    HapticFeedback.selectionClick();
    widget.onChanged(false);
  }

  void update(DragUpdateDetails d) {
    drag += d.delta.dy;
    if (!MediaQuery.disableAnimationsOf(context)) offset.value = rubber(drag);
    if (drag < -24) expand();
  }

  void end(DragEndDetails d) {
    if ((d.primaryVelocity ?? 0) < -500) expand();
    drag = 0;
    offset.animateWith(
      IosSpring.smooth.simulation(offset.value, 0, offset.velocity),
    );
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    onVerticalDragUpdate: widget.enabled ? update : null,
    onVerticalDragEnd: widget.enabled ? end : null,
    child: AnimatedBuilder(
      animation: offset,
      builder: (_, child) =>
          Transform.translate(offset: Offset(0, offset.value), child: child),
      child: widget.child,
    ),
  );
}

/// 按下时整条胶囊轻轻胀大并轻震，松手带一点过冲弹回；只改缩放，不抢玻璃透镜的手势。
class _PressBounce extends StatefulWidget {
  const _PressBounce({super.key, required this.child});
  final Widget child;
  @override
  State<_PressBounce> createState() => _PressBounceState();
}

class _PressBounceState extends State<_PressBounce>
    with SingleTickerProviderStateMixin {
  late final scale = AnimationController.unbounded(vsync: this, value: 1);

  @override
  void dispose() {
    scale.dispose();
    super.dispose();
  }

  void to(double target, IosSpring spring) {
    if (MediaQuery.disableAnimationsOf(context)) return;
    scale.animateWith(spring.simulation(scale.value, target, scale.velocity));
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) {
      HapticFeedback.lightImpact();
      to(1.04, IosSpring.snappy);
    },
    onPointerUp: (_) => to(1, IosSpring.bouncy),
    onPointerCancel: (_) => to(1, IosSpring.bouncy),
    child: ScaleTransition(scale: scale, child: widget.child),
  );
}

/// 底部搜索框：拉长后的圆钮，点进去才聚焦，有字时右侧给清除。
/// 搜索框的内容层，透明地叠在右侧那块拉长的玻璃上。
class _SearchField extends StatelessWidget {
  const _SearchField(TextEditingController this.controller, this.focus)
    : text = '';

  /// 退出搜索时淡出用的只读样子。
  const _SearchField.ghost(this.text) : controller = null, focus = null;

  final TextEditingController? controller;
  final FocusNode? focus;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurface.withValues(alpha: .45);
    final style = TextStyle(fontSize: 17, color: scheme.onSurface);
    final hint = TextStyle(fontSize: 17, color: muted);
    final controller = this.controller;
    return Row(
      children: [
        const SizedBox(width: 18),
        Icon(Icons.search_rounded, size: 22, color: muted),
        const SizedBox(width: 8),
        Expanded(
          child: controller == null
              ? Text(
                  text.isEmpty ? '搜索学校或教务系统' : text,
                  maxLines: 1,
                  overflow: TextOverflow.clip,
                  softWrap: false,
                  style: text.isEmpty ? hint : style,
                )
              : TextField(
                  key: const ValueKey('guga-dock-search'),
                  controller: controller,
                  focusNode: focus,
                  textInputAction: TextInputAction.search,
                  style: style,
                  decoration: InputDecoration.collapsed(
                    hintText: '搜索学校或教务系统',
                    hintStyle: hint,
                  ),
                ),
        ),
        if (controller == null)
          const SizedBox(width: 18)
        else
          ListenableBuilder(
            listenable: controller,
            builder: (_, _) => controller.text.isEmpty
                ? const SizedBox(width: 18)
                : IconButton(
                    tooltip: '清除',
                    onPressed: controller.clear,
                    icon: Icon(Icons.cancel_rounded, size: 20, color: muted),
                  ),
          ),
      ],
    );
  }
}

/// 圆钮换操作时先被挤扁、在最扁处换图标，再回弹；长按时按 [DockAction] 弹菜单或蓄满一圈。
class _ActionButton extends StatefulWidget {
  const _ActionButton(
    this.action, {
    required this.tab,
    this.iconOpacity = 1,
    this.onSearchTap,
  });
  final DockAction action;
  final int tab;

  /// 拉长成搜索框途中圆钮图标淡掉。
  final double iconOpacity;

  /// 给出时正在搜索：点玻璃空白处把焦点交回输入框，不做圆钮本来的操作，也不响应长按。
  final VoidCallback? onSearchTap;
  @override
  State<_ActionButton> createState() => _ActionButtonState();
}

class _ActionButtonState extends State<_ActionButton>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final squish = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 460),
  );
  late final charge = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: chargeMs),
  )..addStatusListener(charged);
  late IconData from = widget.action.icon;
  Timer? hold;

  /// 长按已经触发，松手时玻璃按钮报的那次点按不再算数。
  bool held = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    warm();
  }

  @override
  void didUpdateWidget(_ActionButton old) {
    super.didUpdateWidget(old);
    if (old.tab == widget.tab) return;
    from = old.action.icon;
    cancel();
    warm();
    if (!MediaQuery.disableAnimationsOf(context)) squish.forward(from: 0);
  }

  /// 离开前台（切后台、锁屏、拉控制中心）就把整段蓄力收回：
  /// 不收的话动画只是暂停，回来接着走满，会误触发重击和长按动作。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      warm();
    } else {
      cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    hold?.cancel();
    if (charge.isAnimating) chargeHaptic('stop');
    squish.dispose();
    charge.dispose();
    super.dispose();
  }

  void down(PointerDownEvent _) {
    held = false;
    final action = widget.action;
    if (action.onHold == null || widget.onSearchTap != null) return;
    if (action.charge) {
      chargeHaptic('start');
      charge.forward(from: 0);
    } else {
      hold = Timer(const Duration(milliseconds: 450), () {
        held = true;
        HapticFeedback.mediumImpact();
        action.onHold!();
      });
    }
  }

  /// 圆钮这一页有蓄力长按时，提前把 iOS 的触感引擎启动起来，免得第一下轻点迟到。
  void warm() {
    if (widget.action.charge) chargeHaptic('warm');
  }

  /// 蓄力震动：Android、iOS 交给原生按 [chargeTune] 播按下轻点、渐强、重击和余震；
  /// 完成时机由 [charge] 动画决定。原生做不了（设备不支持、调用失败）时才用 [fallback] 补一下；
  /// 用户在系统里关了触感时原生照样报已处理，不补。
  Future<void> chargeHaptic(String phase, {VoidCallback? fallback}) async {
    var done = false;
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        done =
            await schedulePlatform.invokeMethod<bool>('chargeHaptic', {
              'phase': phase,
              if (phase == 'start')
                'tune': chargeTune.value.toMap(
                  rhythm: androidChargeRhythm.value,
                ),
            }) ??
            false;
      } catch (_) {}
    }
    if (!done) fallback?.call();
  }

  void charged(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    held = true;
    chargeHaptic('finish', fallback: HapticFeedback.heavyImpact);
    charge.value = 0;
    widget.action.onHold?.call();
  }

  void cancel([PointerEvent? _]) {
    hold?.cancel();
    if (charge.isAnimating) {
      chargeHaptic('stop');
      charge.animateBack(0, duration: const Duration(milliseconds: 200));
    }
  }

  void tap(int _) {
    if (held) {
      held = false;
      return;
    }
    final search = widget.onSearchTap;
    if (search != null) return search();
    widget.action.onTap();
  }

  /// 前 35% 压扁到 84%×108%，之后带一点过冲弹回。
  (double, double) scale(double t) {
    if (!squish.isAnimating) return (1, 1);
    if (t < .35) {
      final e = Curves.easeOut.transform(t / .35);
      return (1 - .16 * e, 1 + .08 * e);
    }
    final e = Curves.easeOutBack.transform((t - .35) / .65);
    return (.84 + .16 * e, 1.08 - .08 * e);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final action = widget.action;
    return Listener(
      onPointerDown: down,
      onPointerUp: cancel,
      onPointerCancel: cancel,
      child: AnimatedBuilder(
        animation: Listenable.merge([squish, charge]),
        builder: (context, _) {
          final (sx, sy) = scale(squish.value);
          final icon = squish.isAnimating && squish.value < .35
              ? from
              : action.icon;
          return Transform(
            alignment: Alignment.center,
            transform: Matrix4.diagonal3Values(sx, sy, 1),
            child: SizedBox.expand(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: GlassBar(
                      alwaysAccent: true,
                      iconSize: 28,
                      contentOpacity: (widget.iconOpacity * 20).round() / 20,
                      onTap: tap,
                      items: [
                        GlassItem(
                          icon,
                          '',
                          key: const ValueKey('guga-dock-action'),
                          semanticLabel: action.label,
                        ),
                      ],
                    ),
                  ),
                  if (charge.value > 0)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: CustomPaint(
                          painter: _ChargeRing(charge.value, scheme.primary),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 蓄力外圈：从正上方顺时针走。
class _ChargeRing extends CustomPainter {
  const _ChargeRing(this.progress, this.color);
  final double progress;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawArc(
      (Offset.zero & size).inflate(4),
      -math.pi / 2,
      2 * math.pi * progress,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_ChargeRing old) =>
      old.progress != progress || old.color != color;
}

/// 轻提示：胶囊形，浮在底栏上方，不盖住底栏。
void showDockToast(BuildContext context, String text) {
  // 弹层里的 context 可能处在 SafeArea 内，直接取窗口的系统边距。
  final inset = MediaQueryData.fromView(View.of(context)).padding.bottom;
  ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(text, textAlign: TextAlign.center),
        behavior: SnackBarBehavior.floating,
        shape: const StadiumBorder(),
        margin: EdgeInsets.fromLTRB(
          32,
          0,
          32,
          inset + 12 + GugaDock.height + 10,
        ),
        duration: const Duration(seconds: 2),
      ),
    );
}

class GlassMenuEntry<T> {
  const GlassMenuEntry(
    this.value,
    this.label,
    this.icon, {
    this.current = false,
  });
  final T value;
  final String label;
  final IconData icon;
  final bool current;
}

/// 从底栏上方弹出的圆角玻璃菜单；`null` 表示分隔线。
Future<T?> showGlassMenu<T>(
  BuildContext context, {
  required List<GlassMenuEntry<T>?> entries,
  double right = 16,

  /// 给出时从顶部向下展开（右上角学期标签），否则从底栏上方弹出。
  double? top,
}) {
  final bottom =
      MediaQuery.paddingOf(context).bottom + 12 + GugaDock.height + 12;
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭菜单',
    barrierColor: Colors.black.withValues(alpha: .06),
    transitionDuration: const Duration(milliseconds: 200),
    transitionBuilder: (ctx, a, _, child) {
      final t = CurvedAnimation(parent: a, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: t,
        child: ScaleTransition(
          scale: Tween(begin: .92, end: 1.0).animate(t),
          alignment: top == null ? Alignment.bottomRight : Alignment.topRight,
          child: child,
        ),
      );
    },
    pageBuilder: (ctx, a1, a2) {
      final scheme = Theme.of(ctx).colorScheme;
      final dark = Theme.of(ctx).brightness == Brightness.dark;
      final maxH = MediaQuery.sizeOf(ctx).height * .6;
      return Align(
        alignment: top == null ? Alignment.bottomRight : Alignment.topRight,
        child: Padding(
          padding: top == null
              ? EdgeInsets.only(right: right, bottom: bottom)
              : EdgeInsets.only(right: right, top: top),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxH),
            child: SizedBox(
              width: 220,
              child: GlassSurface(
                radius: 24,
                child: Material(
                  type: MaterialType.transparency,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final e in entries)
                          if (e == null)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 3,
                              ),
                              child: Divider(
                                height: 1,
                                thickness: .5,
                                color: scheme.onSurface.withValues(alpha: .1),
                              ),
                            )
                          else
                            InkWell(
                              borderRadius: BorderRadius.circular(16),
                              onTap: () => Navigator.pop(ctx, e.value),
                              child: Ink(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(16),
                                  color: e.current
                                      ? scheme.primary.withValues(
                                          alpha: dark ? .16 : .12,
                                        )
                                      : null,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 11,
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      e.icon,
                                      size: 20,
                                      color: e.current
                                          ? scheme.primary
                                          : scheme.onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 12),
                                    Flexible(
                                      child: Text(
                                        e.label,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: e.current
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                          color: e.current
                                              ? scheme.primary
                                              : scheme.onSurface,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
