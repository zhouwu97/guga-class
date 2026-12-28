import 'package:flutter/material.dart';

import 'ios.dart';

/// 单日摘要。给插画独立留白，长课名、放大字号和无课提示都能自然换行。
class SkyCard extends StatelessWidget {
  const SkyCard({
    super.key,
    required this.title,
    required this.label,
    this.details,
    this.footer,
    this.onTap,
    this.color,
    this.background,
  });

  final String title;
  final Widget label;
  final Widget? details, footer;
  final VoidCallback? onTap;

  /// 强调色：左侧色条、标签、插画都用它；不传用主题主色。课程卡传课程色。
  final Color? color;

  /// 卡片底色；不传用主题的浅表面色。
  final Color? background;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final accent = color ?? scheme.primary;
    final ink = scheme.onSurface;
    final soft = IosColors.of(context).secondary;
    final chipInk = dark
        ? Color.lerp(accent, Colors.white, .35)!
        : Color.lerp(accent, Colors.black, .3)!;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: IosPressable(
        onTap: onTap,
        pressedScale: onTap == null ? null : .98,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: background ?? scheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(25),
            boxShadow: dark
                ? null
                : [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: .04),
                      offset: const Offset(0, 2),
                      blurRadius: 10,
                    ),
                  ],
          ),
          child: LayoutBuilder(
            builder: (context, box) {
              final art =
                  box.maxWidth >= 275 &&
                  MediaQuery.textScalerOf(context).scale(1) < 1.5;
              return Stack(
                children: [
                  Positioned(
                    left: 0,
                    top: 24,
                    bottom: 24,
                    width: 5,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: accent,
                        borderRadius: const BorderRadius.horizontal(
                          right: Radius.circular(3),
                        ),
                      ),
                    ),
                  ),
                  if (art)
                    Positioned(
                      right: 0,
                      top: 0,
                      width: box.maxWidth * .42,
                      height: 116,
                      child: ClipRect(
                        child: TweenAnimationBuilder<double>(
                          duration: MediaQuery.disableAnimationsOf(context)
                              ? Duration.zero
                              : const Duration(milliseconds: 420),
                          tween: Tween(begin: 0, end: 1),
                          curve: Curves.easeOutBack,
                          builder: (_, value, _) => CustomPaint(
                            painter: SkyFlightPainter(value, accent),
                          ),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 18, 19, 18),
                    child: DefaultTextStyle.merge(
                      style: TextStyle(
                        color: ink,
                        fontWeight: FontWeight.w500,
                        fontSize: 13,
                      ),
                      child: IconTheme(
                        data: IconThemeData(color: soft, size: 15),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: EdgeInsets.only(
                                right: art ? box.maxWidth * .31 : 0,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: accent.withValues(
                                        alpha: dark ? .22 : .12,
                                      ),
                                      borderRadius: BorderRadius.circular(40),
                                    ),
                                    child: DefaultTextStyle.merge(
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: chipInk,
                                      ),
                                      child: label,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    title,
                                    style: const TextStyle(
                                      fontSize: 23,
                                      fontWeight: FontWeight.w800,
                                      height: 1.26,
                                    ),
                                  ),
                                  if (details != null) ...[
                                    const SizedBox(height: 6),
                                    DefaultTextStyle.merge(
                                      style: TextStyle(color: soft),
                                      child: details!,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            if (footer != null) ...[
                              const SizedBox(height: 20),
                              footer!,
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 今天页和手环导出共用同一张纸飞机插画。
class SkyFlightPainter extends CustomPainter {
  const SkyFlightPainter(this.progress, this.accent);
  final double progress;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 163, size.height / 132);
    final paint = Paint();
    void cloud(double x, double y, double scale) {
      canvas.save();
      canvas.translate(x, y);
      canvas.scale(scale);
      canvas.drawPath(
        Path()
          ..moveTo(0, 0)
          ..quadraticBezierTo(1, -8, 10, -8)
          ..cubicTo(12, -21, 29, -24, 36, -11)
          ..quadraticBezierTo(45, -12, 48, -4)
          ..quadraticBezierTo(56, -5, 59, 0)
          ..close(),
        paint..color = accent.withValues(alpha: .08),
      );
      canvas.restore();
    }

    cloud(93, 30, 1);
    cloud(15, 54, .68);
    cloud(76, 113, 1.8);
    cloud(116, 128, 1.2);
    for (final center in [const Offset(61, 30), const Offset(139, 66)]) {
      final star = Path()
        ..moveTo(0, -7)
        ..lineTo(2, -2)
        ..lineTo(7, 0)
        ..lineTo(2, 2)
        ..lineTo(0, 7)
        ..lineTo(-2, 2)
        ..lineTo(-7, 0)
        ..lineTo(-2, -2)
        ..close();
      canvas.drawPath(
        star.shift(center),
        paint..color = accent.withValues(alpha: .35),
      );
    }
    final trail = Path()
      ..moveTo(3, 115)
      ..cubicTo(42, 111, 69, 77, 48, 74)
      ..cubicTo(30, 72, 38, 108, 83, 69);
    final metric = trail.computeMetrics().first;
    paint
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.7
      ..strokeCap = StrokeCap.round
      ..color = accent.withValues(alpha: .4);
    for (double at = 0; at < metric.length * progress; at += 9) {
      canvas.drawPath(metric.extractPath(at, at + 4), paint);
    }
    canvas.translate(-19 * (1 - progress), 14 * (1 - progress));
    paint.style = PaintingStyle.fill;
    void fold(Color color, Offset a, Offset b, Offset c) {
      canvas.drawPath(
        Path()..addPolygon([a, b, c], true),
        paint..color = color,
      );
    }

    const tip = Offset(138, 25);
    fold(
      Color.lerp(accent, Colors.white, .55)!,
      const Offset(57, 54),
      tip,
      const Offset(86, 64),
    );
    fold(
      Color.lerp(accent, Colors.white, .3)!,
      const Offset(85, 63),
      tip,
      const Offset(90, 80),
    );
    fold(
      accent,
      const Offset(90, 80),
      const Offset(93, 61),
      const Offset(110, 67),
    );
    fold(
      Color.lerp(accent, Colors.white, .78)!,
      tip,
      const Offset(113, 85),
      const Offset(93, 62),
    );
  }

  @override
  bool shouldRepaint(SkyFlightPainter old) =>
      old.progress != progress || old.accent != accent;
}
