import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const startupFullEdition = String.fromEnvironment('GUGA_EDITION') == 'full';

/// 开屏总时长 2 秒：头像从系统启动图标的位置浮起（0–0.6s），三段字依次淡入，
/// 出齐后停一会儿，最后 [_handoff] 起 0.35 秒淡出到课表。
const _total = Duration(milliseconds: 2000);
const _handoff = .825;
const _icon = 'assets/branding/app-icon.jpg';

/// 每次应用根组件创建时展示一次；前后台切换不会重新计时。
class StartupGate extends StatefulWidget {
  const StartupGate({super.key, required this.builder, required this.enabled});

  final WidgetBuilder builder;
  final bool enabled;

  @override
  State<StartupGate> createState() => _StartupGateState();
}

class _StartupGateState extends State<StartupGate>
    with SingleTickerProviderStateMixin {
  late final controller = AnimationController(vsync: this, duration: _total);

  @override
  void initState() {
    super.initState();
    if (!widget.enabled) {
      controller.value = 1;
      return;
    }
    controller.addStatusListener((status) {
      if (status == AnimationStatus.completed) setState(() {});
    });
    // 课表从第一帧起就建在开屏底下：它的首帧最重（毛玻璃、壁纸），放在动画之前
    // 做完，淡出时才不会卡掉。开屏先停在和系统启动页一样的画面，等头像解码好、
    // 课表画完第一帧再开始计时，免得开头几帧被跳过。
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // 头像最多等 0.5 秒，解码出问题也不至于把开屏卡住。
      await Future.any([
        precacheImage(const AssetImage(_icon), context),
        Future<void>.delayed(const Duration(milliseconds: 500)),
      ]);
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) controller.forward();
    });
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      KeyedSubtree(key: const ValueKey('app'), child: widget.builder(context)),
      if (!controller.isCompleted)
        AnimatedBuilder(
          key: const ValueKey('startup'),
          animation: controller,
          // 淡出前开屏挡住点按，免得点到底下看不见的课表。
          builder: (context, child) => IgnorePointer(
            ignoring: controller.value >= _handoff,
            child: child,
          ),
          child: AbsorbPointer(
            child: FadeTransition(
              opacity: controller.drive(
                Tween(begin: 1.0, end: 0.0).chain(
                  CurveTween(
                    curve: const Interval(_handoff, 1, curve: Curves.easeOut),
                  ),
                ),
              ),
              child: StartupPage(animation: controller),
            ),
          ),
        ),
    ],
  );
}

/// 开屏配色：浅色暖白底、深色同色相的深棕，字色取自头像的棕紫。
class _Palette {
  const _Palette(this.page, this.glow, this.title, this.slogan, this.english);
  final Color page, glow, title, slogan, english;

  static const light = _Palette(
    Color(0xFFFCF9F8),
    Color(0xFFF7DCE1),
    Color(0xFF4A3A3F),
    Color(0xFF76666B),
    Color(0xFF9E8F94),
  );
  static const dark = _Palette(
    Color(0xFF231A1C),
    Color(0xFF4A2E35),
    Color(0xFFF4E7E7),
    Color(0xFFC6B4B8),
    Color(0xFF8F7D82),
  );
}

/// 安卓 12+ 系统启动页把图标画在整屏正中，可见圆直径 192dp；开屏头像从这里接手。
const _systemIcon = 192.0;
const _avatar = 120.0;

class StartupPage extends StatelessWidget {
  const StartupPage({super.key, this.animation});

  final Animation<double>? animation;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final p = dark ? _Palette.dark : _Palette.light;
    final still = animation == null || MediaQuery.disableAnimationsOf(context);
    final run = animation ?? kAlwaysCompleteAnimation;
    Animation<double> span(
      double begin,
      double end, [
      Curve c = Curves.easeOutCubic,
    ]) => run.drive(CurveTween(curve: Interval(begin, end, curve: c)));

    /// 一段字在 [begin]–[end] 之间淡入并上移 8。
    Widget enter(double begin, double end, Widget child) {
      final t = span(begin, end);
      return FadeTransition(
        opacity: t,
        child: still
            ? child
            : AnimatedBuilder(
                animation: t,
                child: child,
                builder: (context, child) => Transform.translate(
                  offset: Offset(0, 8 * (1 - t.value)),
                  child: child,
                ),
              ),
      );
    }

    // 白边、阴影和背后的光晕在头像落定前后淡入；系统启动图标没有这些。
    final dress = span(.15, .35);
    final avatar = SizedBox.square(
      dimension: _avatar,
      child: Stack(
        fit: StackFit.expand,
        children: [
          FadeTransition(
            opacity: dress,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: dark
                        ? const Color(0x66000000)
                        : const Color(0x297A4A55),
                    blurRadius: 28,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
            ),
          ),
          ClipOval(
            child: Image.asset(
              _icon,
              fit: BoxFit.cover,
              excludeFromSemantics: true,
            ),
          ),
          FadeTransition(
            opacity: dress,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: dark ? const Color(0x33FFFFFF) : Colors.white,
                  width: 3,
                ),
              ),
            ),
          ),
        ],
      ),
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Material(
        color: p.page,
        child: LayoutBuilder(
          builder: (context, box) {
            // 头像中心在整屏 42% 处，名字在它下面，整组的视觉重心约在 44%。
            final cy = box.maxHeight * .42;
            final from = box.maxHeight / 2 - cy;
            final move = span(0, .3, Curves.easeInOutCubic);
            return Stack(
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  top: cy - 170,
                  child: Center(
                    child: FadeTransition(
                      opacity: dress,
                      child: Container(
                        width: 340,
                        height: 340,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(
                            colors: [p.glow, p.glow.withValues(alpha: 0)],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: cy - _avatar / 2,
                  child: Center(
                    child: still
                        ? avatar
                        : AnimatedBuilder(
                            animation: move,
                            child: avatar,
                            builder: (context, child) {
                              final t = move.value;
                              return Transform.translate(
                                offset: Offset(0, from * (1 - t)),
                                child: Transform.scale(
                                  scale:
                                      1 + (_systemIcon / _avatar - 1) * (1 - t),
                                  child: child,
                                ),
                              );
                            },
                          ),
                  ),
                ),
                Positioned(
                  left: 24,
                  right: 24,
                  top: cy + _avatar / 2 + 26,
                  child: enter(
                    .225,
                    .425,
                    Text(
                      '咕嘎课程表',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: 'GugaKuaiLe',
                        fontSize: 34,
                        height: 1.2,
                        letterSpacing: 4,
                        color: p.title,
                      ),
                    ),
                  ),
                ),
                if (startupFullEdition)
                  Positioned(
                    left: 24,
                    right: 24,
                    bottom: MediaQuery.paddingOf(context).bottom + 36,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        enter(
                          .325,
                          .525,
                          Text(
                            '干翻沈理校园',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontFamily: 'GugaKuaiLe',
                              fontSize: 17,
                              letterSpacing: 3,
                              color: p.slogan,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        enter(
                          .4,
                          .6,
                          Text(
                            'BEAT SYLULIVE',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontFamily: 'GugaPoppins',
                              fontWeight: FontWeight.w500,
                              fontSize: 12,
                              letterSpacing: 4,
                              color: p.english,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
