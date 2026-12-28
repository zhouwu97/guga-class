import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ios.dart' show showIosOverlay;

/// 背后是一直在动的立绘时，浮起的按钮和卡片改用不透明底色：原来的底色只透 4%～6%，
/// 看不出差别，却要每帧重算一次模糊。弹出菜单仍用毛玻璃。
class AiGlassScope extends InheritedNotifier<ValueListenable<bool>> {
  const AiGlassScope({
    super.key,
    ValueListenable<bool>? solid,
    required super.child,
  }) : super(notifier: solid);

  static bool solidOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<AiGlassScope>()
          ?.notifier
          ?.value ??
      false;
}

/// 咕嘎 AI 页浮起的按钮和卡片（质感 v2，学 ChatGPT）：近乎纯白、0.5px 黑 7% 细描边、
/// 两层极淡的影子；内容滚到底下时仍有一层毛玻璃。只给 AI 页用，底栏和其他页面不变。
class AiGlass extends StatelessWidget {
  const AiGlass({
    super.key,
    required this.radius,
    required this.child,
    this.menu = false,
    this.raised = false,
    this.reveal,
  });
  final double radius;
  final Widget child;

  /// 弹出菜单：通透的毛玻璃，背后的页面透出来。
  final bool menu;

  /// 输入框：描边稍深、影子稍大。
  final bool raised;

  /// 弹出进度 0～1。毛玻璃外面不能套透明度动画：半透明期间取不到背后的画面，
  /// 模糊会等动画结束才突然出现。所以由玻璃自己把模糊、底色和内容一起渐变。
  final Animation<double>? reveal;

  static ui.ImageFilter filter(double blur, double saturation) {
    final s = saturation, r = .2126 * (1 - s), g = .7152 * (1 - s);
    final b = .0722 * (1 - s);
    return ui.ImageFilter.compose(
      outer: ColorFilter.matrix([
        r + s, g, b, 0, 0, //
        r, g + s, b, 0, 0, //
        r, g, b + s, 0, 0, //
        0, 0, 0, 1, 0,
      ]),
      inner: ui.ImageFilter.blur(
        sigmaX: blur / 2,
        sigmaY: blur / 2,
        tileMode: TileMode.clamp,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final reveal = this.reveal;
    if (reveal == null) return _glass(context, 1, child);
    return AnimatedBuilder(
      animation: reveal,
      child: FadeTransition(opacity: reveal, child: child),
      builder: (context, child) =>
          _glass(context, reveal.value.clamp(0.0, 1.0), child!),
    );
  }

  Widget _glass(BuildContext context, double t, Widget child) {
    Color fade(Color c) => c.withValues(alpha: c.a * t);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final solid = !menu && AiGlassScope.solidOf(context);
    final r = BorderRadius.circular(radius);
    final shadows = menu
        ? [
            BoxShadow(
              color: Colors.black.withValues(alpha: dark ? .4 : .06),
              blurRadius: 32,
              // 阴影只留在轮廓外，避免被毛玻璃采样后再盖一层暗底。
              blurStyle: BlurStyle.outer,
            ),
          ]
        : [
            BoxShadow(
              color: Colors.black.withValues(alpha: dark ? .3 : .04),
              blurRadius: 2,
              offset: const Offset(0, 1),
            ),
            BoxShadow(
              color: Colors.black.withValues(
                alpha: dark ? .35 : (raised ? .05 : .035),
              ),
              blurRadius: raised ? 20 : 10,
              offset: Offset(0, raised ? 6 : 2),
            ),
          ];
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: r,
        boxShadow: [for (final s in shadows) s.copyWith(color: fade(s.color))],
      ),
      position: DecorationPosition.background,
      child: ClipRRect(
        borderRadius: r,
        child: BackdropFilter(
          enabled: !solid && t > 0,
          filter: menu
              ? filter(40 * t, 1 + .8 * t)
              : filter(18 * t, 1 + .6 * t),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: r,
              color: fade(
                menu
                    ? (dark ? const Color(0x992C2F36) : const Color(0x78FFFFFF))
                    : (dark ? const Color(0xF02C2F36) : const Color(0xF5FFFFFF))
                          .withValues(alpha: solid ? 1 : null),
              ),
              border: Border.all(
                width: .5,
                color: fade(
                  menu
                      ? (dark
                            ? const Color(0x1FFFFFFF)
                            : const Color(0x0F000000))
                      : dark
                      ? const Color(0x14FFFFFF)
                      : Color.fromRGBO(0, 0, 0, raised ? .09 : .07),
                ),
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 按下缩一下、松手弹簧回弹（替代 Material 水波纹），每次点按轻触感。
/// [scale] 为 1 时只压暗 5%，用在成对按钮里。
class AiPressable extends StatefulWidget {
  const AiPressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.scale = .92,
    this.tooltip,
    this.radius = 999,
  });
  final Widget child;
  final VoidCallback? onTap, onLongPress;
  final double scale;
  final String? tooltip;
  final double radius;

  @override
  State<AiPressable> createState() => _AiPressableState();
}

class _AiPressableState extends State<AiPressable>
    with SingleTickerProviderStateMixin {
  late final c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 100),
    reverseDuration: const Duration(milliseconds: 320),
  );

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  void down() => c.forward();
  void up() => c.reverse();

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    final still = MediaQuery.disableAnimationsOf(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final shade = widget.scale >= 1 || still;
    Widget body = AnimatedBuilder(
      animation: c,
      child: widget.child,
      builder: (context, child) {
        // 按下 ease-out，松手带一点过冲的弹簧（照稿子 cubic-bezier(.3,1.5,.5,1)）。
        final t = c.status == AnimationStatus.reverse
            ? const Cubic(.3, 1.5, .5, 1).transform(c.value)
            : Curves.easeOut.transform(c.value);
        if (shade) {
          return DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(widget.radius),
              color: (dark ? Colors.white : Colors.black).withValues(
                alpha: .05 * c.value,
              ),
            ),
            child: child,
          );
        }
        return Transform.scale(scale: 1 - (1 - widget.scale) * t, child: child);
      },
    );
    body = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: enabled ? (_) => down() : null,
      onTapUp: enabled ? (_) => up() : null,
      onTapCancel: enabled ? up : null,
      onTap: widget.onTap == null
          ? null
          : () {
              HapticFeedback.lightImpact();
              widget.onTap!();
            },
      onLongPress: widget.onLongPress == null
          ? null
          : () {
              up();
              HapticFeedback.mediumImpact();
              widget.onLongPress!();
            },
      child: Opacity(opacity: enabled ? 1 : .45, child: body),
    );
    final tip = widget.tooltip;
    return Semantics(
      button: true,
      enabled: enabled,
      label: tip,
      child: tip == null
          ? body
          : Tooltip(message: tip, excludeFromSemantics: true, child: body),
    );
  }
}

/// 线框图标（质感 v2）：24 网格、线宽约 1.7、圆头圆角，路径照设计稿的 SVG。
enum AiIcons {
  menu(['M4 8h16M4 16h10']),
  copy([
    'M9 6V5a2 2 0 0 1 2-2h8a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2h-1',
    'M5 8h8a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-9a2 2 0 0 1 2-2z',
  ]),
  pencil(['M4 16 16 4a2.8 2.8 0 0 1 4 4L8 20l-5 1z', 'M14 6l4 4']),
  edit([
    'M12 4H6a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-6',
    'M17.5 3.5a2.1 2.1 0 0 1 3 3L12 15l-4 1 1-4z',
  ]),
  temporary([
    'M3.5 11h17M6.5 11l1.2-5.2a1.6 1.6 0 0 1 2.2-1.1l1.3.5a2.4 2.4 0 0 0 1.6 0l1.3-.5a1.6 1.6 0 0 1 2.2 1.1L17.5 11',
    'M4.3 16.5a3 3 0 1 0 6 0a3 3 0 1 0-6 0M13.7 16.5a3 3 0 1 0 6 0a3 3 0 1 0-6 0M10.3 16.2a2.6 2.6 0 0 1 3.4 0',
  ]),
  more([], dots: true),
  retry(['M21 12a9 9 0 1 1-9-9c2.52 0 4.93 1 6.74 2.74L21 8', 'M21 3v5h-5']),
  image([
    'M6 3h12a3 3 0 0 1 3 3v12a3 3 0 0 1-3 3H6a3 3 0 0 1-3-3V6a3 3 0 0 1 3-3z',
    'M11 9a2 2 0 1 1-4 0a2 2 0 1 1 4 0z',
    'm21 15-5-5L5 21',
  ]),
  pauseCircle(['M21 12a9 9 0 1 1-18 0a9 9 0 1 1 18 0z', 'M10 9v6M14 9v6']),
  taskList(['M9 6h12M9 12h12M9 18h12M3 6h1M3 12h1M3 18h1']),
  tick(['M4 12l5 5L20 6']),
  clock(['M21 12a9 9 0 1 1-18 0a9 9 0 1 1 18 0z', 'M12 7v5l3 2']),
  swap(['M7 4 3 8l4 4M3 8h14M17 20l4-4-4-4M21 16H7']),
  book([
    'M2 5h6a4 4 0 0 1 4 4v11a3 3 0 0 0-3-3H2z',
    'M22 5h-6a4 4 0 0 0-4 4v11a3 3 0 0 1 3-3h7z',
  ]),
  folder([
    'M4 6h5l2 2.5h9a1.5 1.5 0 0 1 1.5 1.5v8a2 2 0 0 1 -2 2H4.5a2 2 0 0 1 -2 -2V7.5A1.5 1.5 0 0 1 4 6z',
  ]),
  chat([
    'M21 11.5a8.5 8.5 0 0 1 -12.7 7.4L3 20l1.2 -4.8A8.5 8.5 0 1 1 21 11.5z',
  ]),
  calendar([
    'M6 5h12a2.5 2.5 0 0 1 2.5 2.5v10a2.5 2.5 0 0 1 -2.5 2.5H6a2.5 2.5 0 0 1 -2.5 -2.5v-10A2.5 2.5 0 0 1 6 5z',
    'M8 3v4M16 3v4M3.5 10h17',
  ]),
  exam([
    'M9 5H7a2 2 0 0 0 -2 2v12a2 2 0 0 0 2 2h10a2 2 0 0 0 2 -2V7a2 2 0 0 0 -2 -2h-2',
    'M10 3h4a1 1 0 0 1 1 1v2a1 1 0 0 1 -1 1h-4a1 1 0 0 1 -1 -1V4a1 1 0 0 1 1 -1z',
    'M9 12h6M9 16h4',
  ]),
  chart(['M5 19V12M12 19V5M19 19V9M3 19h18']),
  plus(['M12 5v14M5 12h14']),
  up(['M12 19V5M6 11l6-6 6 6']),
  search(['M18 11a7 7 0 1 1-14 0a7 7 0 1 1 14 0z', 'm20 20-4-4']),
  server([
    'M5 4h14a2 2 0 0 1 2 2v3a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2z',
    'M5 13h14a2 2 0 0 1 2 2v3a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-3a2 2 0 0 1 2-2z',
  ]),
  import([
    'M9 4h6v3H9z',
    'M15 5h2a2 2 0 0 1 2 2v3M9 5H7a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h5',
    'M15 17h7M19 14l3 3-3 3',
  ]),
  gear([
    'M15 12a3 3 0 1 1-6 0a3 3 0 1 1 6 0z',
    'M19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-2.8 1.2V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-2.9-1.2l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1A1.7 1.7 0 0 0 3.2 14H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.2-2.9l-.1-.1A2 2 0 1 1 7 4.2l.1.1A1.7 1.7 0 0 0 10 3.1V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 2.9 1.2l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0 1.2 2.9H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z',
  ]),
  brain([
    'M12 5a3 3 0 0 0 -5.6 -1.5A3 3 0 0 0 4 8a3 3 0 0 0 0 6a3 3 0 0 0 3 4a3 3 0 0 0 5 1z',
    'M12 5a3 3 0 0 1 5.6 -1.5A3 3 0 0 1 20 8a3 3 0 0 1 0 6a3 3 0 0 1 -3 4a3 3 0 0 1 -5 1z',
  ]),
  stop([], square: true);

  const AiIcons(this.paths, {this.dots = false, this.square = false});
  final List<String> paths;
  final bool dots, square;
}

class AiIcon extends StatelessWidget {
  const AiIcon(this.icon, {super.key, this.size = 22, this.color, this.width});
  final AiIcons icon;
  final double size;
  final Color? color;

  /// 线宽（24 网格里的单位），默认 1.7。
  final double? width;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(
      painter: _AiIconPainter(
        icon,
        color ?? IconTheme.of(context).color ?? Colors.black,
        width ?? 1.7,
      ),
    ),
  );
}

class _AiIconPainter extends CustomPainter {
  _AiIconPainter(this.icon, this.color, this.width);
  final AiIcons icon;
  final Color color;
  final double width;
  static final _cache = <String, Path>{};

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    final fill = Paint()..color = color;
    if (icon.dots) {
      for (final x in [5.0, 12.0, 19.0]) {
        canvas.drawCircle(Offset(x, 12), 1.25, fill);
      }
      return;
    }
    if (icon.square) {
      canvas.drawRRect(
        RRect.fromLTRBR(7, 7, 17, 17, const Radius.circular(2)),
        fill,
      );
      return;
    }
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (final d in icon.paths) {
      canvas.drawPath(_cache.putIfAbsent(d, () => svgPath(d)), stroke);
    }
  }

  @override
  bool shouldRepaint(_AiIconPainter old) =>
      old.icon != icon || old.color != color || old.width != width;
}

/// 够画图标用的 SVG path 解析：M L H V C S Q A Z（大小写都支持）。
Path svgPath(String d) {
  final path = Path();
  final tokens = RegExp(
    r'[MmLlHhVvCcSsQqAaZz]|-?(?:\d+\.?\d*|\.\d+)',
  ).allMatches(d).map((m) => m.group(0)!).toList();
  var i = 0, cmd = 'M';
  var x = 0.0, y = 0.0, sx = 0.0, sy = 0.0, cx = 0.0, cy = 0.0;
  bool isCmd(String t) => RegExp(r'^[A-Za-z]$').hasMatch(t);
  double n() => double.parse(tokens[i++]);
  while (i < tokens.length) {
    if (isCmd(tokens[i])) cmd = tokens[i++];
    final rel = cmd == cmd.toLowerCase();
    final ox = rel ? x : 0.0, oy = rel ? y : 0.0;
    switch (cmd.toUpperCase()) {
      case 'M':
        x = ox + n();
        y = oy + n();
        path.moveTo(x, y);
        sx = x;
        sy = y;
        cmd = rel ? 'l' : 'L';
      case 'L':
        x = ox + n();
        y = oy + n();
        path.lineTo(x, y);
      case 'H':
        x = ox + n();
        path.lineTo(x, y);
      case 'V':
        y = oy + n();
        path.lineTo(x, y);
      case 'C':
        final x1 = ox + n(), y1 = oy + n();
        cx = ox + n();
        cy = oy + n();
        x = ox + n();
        y = oy + n();
        path.cubicTo(x1, y1, cx, cy, x, y);
      case 'S':
        final x1 = 2 * x - cx, y1 = 2 * y - cy;
        cx = ox + n();
        cy = oy + n();
        x = ox + n();
        y = oy + n();
        path.cubicTo(x1, y1, cx, cy, x, y);
      case 'Q':
        final x1 = ox + n(), y1 = oy + n();
        x = ox + n();
        y = oy + n();
        path.quadraticBezierTo(x1, y1, x, y);
      case 'A':
        final rx = n(), ry = n(), rot = n(), large = n() != 0;
        final sweep = n() != 0;
        x = ox + n();
        y = oy + n();
        path.arcToPoint(
          Offset(x, y),
          radius: Radius.elliptical(rx, ry),
          rotation: rot,
          largeArc: large,
          clockwise: sweep,
        );
      case 'Z':
        path.close();
        x = sx;
        y = sy;
    }
    if (cmd.toUpperCase() != 'C' && cmd.toUpperCase() != 'S') {
      cx = x;
      cy = y;
    }
  }
  return path;
}

/// 新对话入场：上浮 8 并淡入，按 [delay] 依次出现（每条间隔 40ms）。
/// 系统开了「减少动态效果」时只淡入。
class AiRise extends StatefulWidget {
  const AiRise({super.key, required this.child, this.delay = Duration.zero});
  final Widget child;
  final Duration delay;

  @override
  State<AiRise> createState() => _AiRiseState();
}

class _AiRiseState extends State<AiRise> with SingleTickerProviderStateMixin {
  late final Timer _start;
  late final c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );

  @override
  void initState() {
    super.initState();
    _start = Timer(widget.delay, () => c.forward());
  }

  @override
  void dispose() {
    _start.cancel();
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    return AnimatedBuilder(
      animation: c,
      child: widget.child,
      builder: (context, child) {
        final t = const Cubic(.2, .8, .2, 1).transform(c.value);
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, still ? 0 : 8 * (1 - t)),
            child: child,
          ),
        );
      },
    );
  }
}

class AiMenuEntry<T> {
  const AiMenuEntry(
    this.value,
    this.label,
    this.icon, {
    this.trailing,
    this.subtitle,
    this.checked = false,
    this.red = false,
  });
  final T value;
  final String label;
  final IconData icon;
  final String? trailing, subtitle;
  final bool red, checked;
}

/// 对话菜单和附件菜单共用的玻璃面板。空项在两组操作间画分隔线。
class AiMenuPanel<T> extends StatelessWidget {
  const AiMenuPanel({
    super.key,
    required this.entries,
    required this.onSelected,
    this.title,
    this.reveal,
  });

  final List<AiMenuEntry<T>?> entries;
  final ValueChanged<T> onSelected;
  final String? title;

  /// 弹出进度，见 [AiGlass.reveal]。
  final Animation<double>? reveal;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ink = Theme.of(context).colorScheme.onSurface;
    final sub = dark ? const Color(0xff8e8e93) : const Color(0xff8a8a8e);
    final sep = dark ? const Color(0x80545458) : const Color(0x213c3c43);
    if (entries.any((e) => e?.subtitle != null)) {
      return AiGlass(
        radius: 24,
        menu: true,
        reveal: reveal,
        child: Material(
          type: MaterialType.transparency,
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final e in entries)
                  if (e == null)
                    Container(height: .5, color: sep)
                  else
                    Semantics(
                      selected: e.checked,
                      child: AiPressable(
                        scale: 1,
                        radius: 0,
                        onTap: () => onSelected(e.value),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 60),
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      e.label,
                                      style: TextStyle(
                                        color: ink,
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    if (e.subtitle case final hint?)
                                      Text(
                                        hint,
                                        style: TextStyle(
                                          color: sub,
                                          fontSize: 12.5,
                                          height: 1.45,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              SizedBox(
                                width: 18,
                                child: e.checked
                                    ? Icon(
                                        e.icon,
                                        size: 18,
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.primary,
                                      )
                                    : null,
                              ),
                            ],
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
    return AiGlass(
      radius: 28,
      menu: true,
      reveal: reveal,
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (title case final heading?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 4, 22, 6),
                  child: Text(
                    heading,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: sub),
                  ),
                ),
              for (final e in entries)
                if (e == null)
                  Container(
                    height: .5,
                    margin: const EdgeInsets.symmetric(
                      horizontal: 22,
                      vertical: 6,
                    ),
                    color: sep,
                  )
                else
                  AiPressable(
                    scale: 1,
                    radius: 0,
                    onTap: () => onSelected(e.value),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            e.icon,
                            size: 21,
                            color: e.red ? const Color(0xffff3b30) : ink,
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              children: [
                                Text(
                                  e.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 16,
                                    color: e.red
                                        ? const Color(0xffff3b30)
                                        : ink,
                                  ),
                                ),
                                if (e.trailing case final hint?)
                                  Text(
                                    hint,
                                    style: TextStyle(fontSize: 13, color: sub),
                                  ),
                              ],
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
    );
  }
}

/// 右上角「···」菜单从按钮处展开，点外面关闭。
Future<T?> showAiMenu<T>(
  BuildContext context, {
  required List<AiMenuEntry<T>?> entries,
  String? title,
  required double top,
  double right = 12,
  bool centered = false,
}) => showIosOverlay<T>(
  context: context,
  barrierDismissible: true,
  barrierLabel: '关闭菜单',
  barrierColor: Colors.transparent,
  transitionDuration: const Duration(milliseconds: 220),
  // 不能在这里整体淡入（不传也会默认淡入），由菜单的玻璃自己渐变。
  transitionBuilder: (_, _, _, child) => child,
  pageBuilder: (ctx, a, _) {
    final t = CurvedAnimation(parent: a, curve: Curves.easeOutBack);
    return Stack(
      children: [
        // 学 ChatGPT：背后不压暗也不糊白，只有菜单本身是通透的毛玻璃。
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.pop(ctx),
          ),
        ),
        Positioned(
          top: top,
          right: centered ? null : right,
          left: centered ? 16 : null,
          width: centered ? MediaQuery.sizeOf(ctx).width - 32 : 270,
          child: ScaleTransition(
            scale: Tween(begin: .9, end: 1.0).animate(t),
            alignment: centered ? Alignment.topCenter : Alignment.topRight,
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: centered ? 288 : 270,
                  maxHeight: centered
                      ? (MediaQuery.sizeOf(ctx).height -
                                top -
                                MediaQuery.paddingOf(ctx).bottom)
                            .clamp(0, double.infinity)
                      : double.infinity,
                ),
                child: SizedBox(
                  width: double.infinity,
                  child: AiMenuPanel<T>(
                    title: title,
                    reveal: CurvedAnimation(
                      parent: a,
                      curve: Curves.easeOutCubic,
                    ),
                    entries: entries,
                    onSelected: (value) => Navigator.pop(ctx, value),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  },
);

/// 等待回复时的状态字：一道高光从左扫到右（学 ChatGPT 的「思考中」）。
class AiShimmerLabel extends StatefulWidget {
  const AiShimmerLabel(this.text, {super.key, this.size = 15, this.color});
  final String text;
  final double size;
  final Color? color;

  @override
  State<AiShimmerLabel> createState() => _AiShimmerLabelState();
}

class _AiShimmerLabelState extends State<AiShimmerLabel>
    with SingleTickerProviderStateMixin {
  late final c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  )..repeat();

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ink = Theme.of(context).colorScheme.onSurface;
    final dim = widget.color ?? ink.withValues(alpha: .35);
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final t = c.value;
        return ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (r) => LinearGradient(
            begin: Alignment(-1 + t * 4 - 1.5, 0),
            end: Alignment(t * 4 - 1.5, 0),
            colors: [dim, ink, dim],
            stops: const [0, .5, 1],
          ).createShader(r),
          child: Text(
            widget.text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: widget.size,
              fontWeight: FontWeight.w500,
              letterSpacing: .2,
            ),
          ),
        );
      },
    );
  }
}
