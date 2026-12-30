import 'package:flutter/material.dart';

import 'features/ai/glass.dart' show svgPath;

/// AI 设置和二级页图标的样式。三种都只用一个颜色，跟着界面主色走。
enum FeatureIconStyle {
  /// 浅色大形加深色重点。
  duotone('双色'),

  /// 整块实心，细节镂空。
  solid('几何'),

  /// 前后两片叠放，前片磨砂。
  glass('玻璃');

  const FeatureIconStyle(this.label);
  final String label;

  static FeatureIconStyle parse(Object? name) =>
      values.where((s) => s.name == name).firstOrNull ?? duotone;
}

/// 挂在主题上的图标样式，[FeatureIcon] 从这里取。
class FeatureIconTheme extends ThemeExtension<FeatureIconTheme> {
  const FeatureIconTheme(this.style);
  final FeatureIconStyle style;

  /// 只有 AI 页面的主题里有；为空时设置行用原来的彩色方块。
  static FeatureIconStyle? of(BuildContext context) =>
      Theme.of(context).extension<FeatureIconTheme>()?.style;

  @override
  FeatureIconTheme copyWith({FeatureIconStyle? style}) =>
      FeatureIconTheme(style ?? this.style);

  @override
  FeatureIconTheme lerp(FeatureIconTheme? other, double t) =>
      t < .5 || other == null ? this : other;
}

/// 按 [IconData] 找到对应的自绘图形，用当前样式画。没有画过的图标退回原来的字形。
class FeatureIcon extends StatelessWidget {
  const FeatureIcon(
    this.icon, {
    super.key,
    this.size = 28,
    this.color,
    this.style,
  });
  final IconData icon;
  final double size;

  /// 默认用界面主色。
  final Color? color;

  /// 默认用主题里选的样式。
  final FeatureIconStyle? style;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = this.color ?? theme.colorScheme.primary;
    final style =
        this.style ?? FeatureIconTheme.of(context) ?? FeatureIconStyle.duotone;
    final glyph = featureGlyphs[icon];
    if (glyph == null) return Icon(icon, size: size * .86, color: color);
    return CustomPaint(
      size: Size.square(size),
      painter: _GlyphPainter(
        style == FeatureIconStyle.glass ? glyph.glass ?? glyph : glyph,
        color,
        style,
        theme.brightness == Brightness.dark,
      ),
    );
  }
}

/// 一个图标的分层图形，坐标是 24×24。每一笔是一行文字：
/// `r x y 宽 高 圆角`、`c x y 半径`、`p 路径`（填充）、`s 线宽 路径`（描边）。
/// 三种样式都从同一组图层推出来，新图标只画一次。
class FeatureGlyph {
  const FeatureGlyph(
    this.base, {
    this.detail = const [],
    this.solidDetail,
    this.extra = const [],
    this.badge = const [],
    this.glassBadge = true,
    this.squareBack = false,
    this.glass,
  });

  /// 主体大形，只能用填充。
  final List<String> base;

  /// 主体里面的重点：双色时是深色，几何时镂空。
  final List<String> detail;

  /// 几何样式的镂空和 [detail] 不同时才给。
  final List<String>? solidDetail;

  /// 主体外面的部件，始终实心。
  final List<String> extra;

  /// 压在主体上的部件，几何时四周留一圈空隙。
  final List<String> badge;

  /// 玻璃样式的后片已经占了角标的位置时不再画 [badge]。
  final bool glassBadge;

  /// 玻璃样式的后片用圆角方形，默认是圆形。
  final bool squareBack;

  /// 分层图形叠上后片会显得乱时，玻璃样式改画这一个。
  final FeatureGlyph? glass;
}

typedef _Stroke = ({Path path, double? width});

final _strokes = <String, _Stroke>{};
final _bases = <FeatureGlyph, Path>{};

_Stroke _parse(String line) => _strokes.putIfAbsent(line, () {
  final body = line.substring(2);
  List<double> numbers() => body.split(' ').map(double.parse).toList();
  switch (line[0]) {
    case 'r':
      final [x, y, w, h, r] = numbers();
      return (
        path: Path()
          ..addRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x, y, w, h),
              Radius.circular(r),
            ),
          ),
        width: null,
      );
    case 'c':
      final [x, y, r] = numbers();
      return (
        path: Path()..addOval(Rect.fromCircle(center: Offset(x, y), radius: r)),
        width: null,
      );
    case 's':
      final space = body.indexOf(' ');
      return (
        path: svgPath(body.substring(space + 1)),
        width: double.parse(body.substring(0, space)),
      );
    default:
      return (path: svgPath(body), width: null);
  }
});

Path _basePath(FeatureGlyph glyph) => _bases.putIfAbsent(
  glyph,
  () => glyph.base
      .map((line) => _parse(line).path)
      .reduce((a, b) => Path.combine(PathOperation.union, a, b)),
);

class _GlyphPainter extends CustomPainter {
  const _GlyphPainter(this.glyph, this.color, this.style, this.dark);
  final FeatureGlyph glyph;
  final Color color;
  final FeatureIconStyle style;
  final bool dark;

  /// [grow] 让每一笔向外多出一圈，用来在底下的图形上抠出空隙。
  void _draw(
    Canvas canvas,
    List<String> lines,
    Paint paint, {
    double grow = 0,
  }) {
    for (final line in lines) {
      final (:path, :width) = _parse(line);
      if (width == null) {
        canvas.drawPath(path, paint..style = PaintingStyle.fill);
        if (grow == 0) continue;
      }
      canvas.drawPath(
        path,
        paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = (width ?? 0) + grow * 2
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24);
    switch (style) {
      case FeatureIconStyle.duotone:
        canvas.drawPath(
          _basePath(glyph),
          Paint()..color = color.withValues(alpha: dark ? .36 : .28),
        );
        for (final layer in [glyph.detail, glyph.extra, glyph.badge]) {
          _draw(canvas, layer, Paint()..color = color);
        }
      case FeatureIconStyle.solid:
        const area = Rect.fromLTWH(-2, -2, 28, 28);
        canvas.saveLayer(area, Paint());
        canvas.drawPath(_basePath(glyph), Paint()..color = color);
        _draw(canvas, glyph.extra, Paint()..color = color);
        Paint hole() => Paint()..blendMode = BlendMode.dstOut;
        _draw(canvas, glyph.solidDetail ?? glyph.detail, hole());
        _draw(canvas, glyph.badge, hole(), grow: 1.4);
        _draw(canvas, glyph.badge, Paint()..color = color);
        canvas.restore();
      case FeatureIconStyle.glass:
        _paintGlass(canvas);
    }
    canvas.restore();
  }

  void _paintGlass(Canvas canvas) {
    Color light(double t) => Color.lerp(color, Colors.white, t)!;
    const area = Rect.fromLTWH(0, 0, 24, 24);
    Shader gradient(Color from, Color to) => LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [from, to],
    ).createShader(area);
    final back = _parse(
      glyph.squareBack ? 'r 9 2.2 12.8 12.8 4.2' : 'c 16 7.8 5.8',
    ).path;
    canvas.drawPath(back, Paint()..shader = gradient(light(.35), color));
    canvas
      ..translate(.2, 4.4)
      ..scale(.8);
    final front = _basePath(glyph);
    // 前片盖住的范围里只留模糊后的后片，做出磨砂透光；底色取卡片色。
    canvas.save();
    canvas.clipPath(front);
    canvas.drawPath(
      front,
      Paint()..color = dark ? const Color(0xFF1E2126) : Colors.white,
    );
    canvas
      ..scale(1 / .8)
      ..translate(-.2, -4.4);
    canvas.drawPath(
      back,
      Paint()
        ..color = color
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.6),
    );
    canvas.restore();
    canvas.drawPath(
      front,
      Paint()
        ..shader = gradient(
          light(.8).withValues(alpha: dark ? .5 : .8),
          light(.45).withValues(alpha: dark ? .3 : .5),
        ),
    );
    canvas.drawPath(
      front,
      Paint()
        ..color = Colors.white.withValues(alpha: dark ? .45 : .9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = .85,
    );
    final mark = dark ? light(.75) : Color.lerp(color, Colors.black, .12)!;
    for (final layer in [
      glyph.detail,
      glyph.extra,
      if (glyph.glassBadge) glyph.badge,
    ]) {
      _draw(canvas, layer, Paint()..color = mark);
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter old) =>
      old.glyph != glyph ||
      old.color != color ||
      old.style != style ||
      old.dark != dark;
}

// —— 图形 ——

const _disc = 'c 12 12 9.5';
const _card = 'r 3 3 18 18 5';
const _page =
    'p M7.5 2.5h6.2a3 3 0 0 1 2.1 .9l3.3 3.4a3 3 0 0 1 .9 2.1v8.100a4.500 4.500 0 0 1 -4.500 4.500h-8a4.500 4.500 0 0 1 -4.500 -4.500v-10a4.500 4.500 0 0 1 4.500 -4.500z';
const _calendar = 'r 3 4.3 18 16.7 4.5';
const _calendarHead =
    'p M3 10v-1.200a4.500 4.500 0 0 1 4.500 -4.500h9a4.500 4.500 0 0 1 4.500 4.500v1.200z';
const _calendarPegs = ['r 7 2 2.4 4.6 1.2', 'r 14.6 2 2.4 4.6 1.2'];
const _calendarGap = 'r 3 9.2 18 1.6 0';
const _bell =
    'p M12 2.800a6.600 6.600 0 0 0 -6.600 6.600v3.700l-1.700 2.900c-.7 1.200 .1 2.500 1.400 2.500h13.800c1.300 0 2.100 -1.300 1.400 -2.500l-1.700 -2.900v-3.700a6.600 6.600 0 0 0 -6.600 -6.600z';
const _bellClap = 'p M8.800 20h6.400a3.200 2.600 0 0 1 -6.400 0z';
const _bubble =
    'p M7.500 3h9a5 5 0 0 1 5 5v5.500a5 5 0 0 1 -5 5h-4l-4.300 3.100c-.7 .5 -1.400 .1 -1.400 -.7v-2.450a5 5 0 0 1 -4.300 -4.950v-5.500a5 5 0 0 1 5 -5z';
const _bubbleStar =
    'p M12 5.100q1.340 4.260 5.600 5.600q-4.260 1.340 -5.600 5.600q-1.340 -4.260 -5.600 -5.600q4.260 -1.340 5.600 -5.600z';
const _shield =
    'p M10.900 2.700a3 3 0 0 1 2.200 0l5.400 2.100a3 3 0 0 1 1.900 2.800v4.200c0 4.600 -3 8 -7.300 9.700a3 3 0 0 1 -2.200 0c-4.300 -1.700 -7.300 -5.100 -7.300 -9.700v-4.200a3 3 0 0 1 1.900 -2.800z';
const _image = 'r 2.5 4 19 16 4.5';
const _stack = 's 2.2 M8.200 2.900h8.800a4 4 0 0 1 4 4v8.800';
const _stacked = 'r 2.500 6 15.5 15.5 4.2';

const _calendarGlass = FeatureGlyph(
  ['r 2.8 3.2 19.4 18.1 5.2'],
  detail: ['s 2.4 M7.600 9.600h9.500M7.600 14.800h4.500'],
  squareBack: true,
);

const _aiGlyph = FeatureGlyph([_bubble], detail: [_bubbleStar]);
const _dateGlyph = FeatureGlyph(
  [_calendar],
  detail: [_calendarHead, 'r 12.8 13 4.8 4.8 1.6'],
  solidDetail: [_calendarGap, 'r 13 13.4 4.4 4.4 1.4'],
  extra: _calendarPegs,
  glass: _calendarGlass,
);
const _clockGlyph = FeatureGlyph(
  [_disc],
  detail: ['s 2.2 M12 6.800v5.400l3.600 2.200'],
);
const _refreshGlyph = FeatureGlyph(
  [_disc],
  detail: [
    's 2.1 M15.800 6.800v3.400h-3.400',
    's 2.1 M15.600 10a4.700 4.700 0 1 0 .9 4',
  ],
);
const _downloadGlyph = FeatureGlyph(
  ['r 2.5 12 19 9.5 4.2'],
  badge: ['s 2.4 M12 3v11.500', 's 2.4 M7.800 10.600l4.200 4.200l4.200 -4.200'],
);
const _shieldCheck = FeatureGlyph(
  [_shield],
  detail: ['s 2.3 M8.300 12l2.600 2.600l4.900 -5'],
);

/// AI 设置和二级页用到的全部图标。那里新增设置行时在这里补图形，
/// `test/feature_icons_test.dart` 会查漏。
final featureGlyphs = <IconData, FeatureGlyph>{
  Icons.add_rounded: const FeatureGlyph(
    [_disc],
    detail: ['s 2.4 M12 7.800v8.400M7.800 12h8.400'],
  ),
  Icons.remove_rounded: const FeatureGlyph(
    [_disc],
    detail: ['s 2.4 M7.800 12h8.400'],
  ),
  Icons.check_rounded: const FeatureGlyph(
    [_disc],
    detail: ['s 2.4 M7.4 12.1L10.6 15.3L16.8 8.8'],
  ),
  Icons.close_rounded: const FeatureGlyph(
    [_disc],
    detail: ['s 2.4 M8.4 8.4L15.6 15.6M15.6 8.4L8.4 15.6'],
  ),
  Icons.auto_awesome_outlined: _aiGlyph,
  Icons.auto_awesome_rounded: _aiGlyph,
  Icons.autorenew_rounded: _refreshGlyph,
  Icons.refresh_rounded: _refreshGlyph,
  Icons.history_rounded: const FeatureGlyph(
    [_bubble],
    detail: ['s 2.1 M12 6.600v4.500l3 1.800'],
  ),
  Icons.bookmark_rounded: const FeatureGlyph(
    [
      'p M8.500 2.500h7a4 4 0 0 1 4 4v13.200c0 1.500 -1.600 2.300 -2.800 1.500l-4.700 -3.200l-4.700 3.200c-1.200 .8 -2.800 0 -2.800 -1.500v-13.200a4 4 0 0 1 4 -4z',
    ],
    detail: [
      'p M12 5.200q1.200 3.600 4.800 4.800q-3.600 1.200 -4.800 4.800q-1.200 -3.600 -4.800 -4.800q3.600 -1.200 4.800 -4.800z',
    ],
  ),
  Icons.collections_bookmark_rounded: const FeatureGlyph(
    [_stacked],
    detail: [
      'p M7.200 6h6.200v8.700c0 .8 -.8 1.200 -1.400 .7l-1.700 -1.400l-1.700 1.400c-.6 .5 -1.400 .1 -1.400 -.7z',
    ],
    extra: [_stack],
    squareBack: true,
  ),
  Icons.bubble_chart_rounded: const FeatureGlyph(
    ['c 8.6 14 6.6'],
    detail: ['c 6.8 12.2 1.7'],
    extra: ['c 17.3 6.8 4.2', 'c 18.4 17.8 2.6'],
  ),
  Icons.calendar_today_rounded: _dateGlyph,
  Icons.event_rounded: _dateGlyph,
  Icons.code_rounded: const FeatureGlyph(
    [_card],
    detail: [
      's 2.1 M9.300 8.800l-3.200 3.200l3.200 3.200M14.700 8.800l3.200 3.200l-3.200 3.200',
    ],
    squareBack: true,
  ),
  Icons.content_copy_rounded: const FeatureGlyph(
    [_stacked],
    detail: ['s 2 M6.500 12h7.500M6.500 16h4.500'],
    extra: [_stack],
    squareBack: true,
  ),
  Icons.content_paste_rounded: const FeatureGlyph(
    ['r 3.8 4 16.4 17.5 4.2'],
    detail: ['s 2 M8.200 12.300h7.600M8.200 16.300h4.600'],
    badge: ['r 8 2 8 4.8 2.2'],
  ),
  Icons.delete_outline_rounded: const FeatureGlyph(
    [
      'p M4.800 8.500h14.400l-.8 9.200a4.200 4.200 0 0 1 -4.200 3.800h-4.400a4.200 4.200 0 0 1 -4.200 -3.800z',
    ],
    detail: ['s 2 M10 12.300v5M14 12.300v5'],
    extra: ['s 2.4 M4 5.800h16M9.500 3.200h5'],
  ),
  Icons.notes_rounded: const FeatureGlyph(
    [_card],
    detail: ['s 2.1 M7.500 8.300h9M7.500 12h9M7.500 15.700h5'],
  ),
  Icons.edit_note_rounded: const FeatureGlyph(
    [_page],
    detail: ['s 2 M7.500 8.500h4.500M7.500 12.500h3'],
    badge: [
      'p M18.700 10.600a2 2 0 0 1 2.800 2.800l-6.700 6.700l-3.600 .8l.8 -3.600z',
    ],
  ),
  Icons.dns_rounded: const FeatureGlyph(
    ['r 2.500 3.200 19 8 3', 'r 2.500 12.800 19 8 3'],
    detail: [
      'c 7 7.2 1.4',
      'c 7 16.8 1.4',
      's 2 M12.500 7.200h5M12.500 16.800h5',
    ],
  ),
  Icons.file_download_outlined: _downloadGlyph,
  Icons.folder_open_rounded: const FeatureGlyph(
    [
      'p M6 3.500h3.200a3 3 0 0 1 2.300 1l1.100 1.300h5.400a3.500 3.500 0 0 1 3.500 3.500v7.700a3.500 3.500 0 0 1 -3.500 3.500h-12a3.500 3.500 0 0 1 -3.500 -3.500v-10a3.500 3.500 0 0 1 3.500 -3.500z',
    ],
    badge: ['r 2.500 11 19 9.500 3.500'],
  ),
  Icons.extension_outlined: const FeatureGlyph(
    ['r 2.800 7 14.2 14.2 3.6'],
    badge: ['c 10 6 3', 'c 18 14 3'],
  ),
  Icons.image_search_rounded: const FeatureGlyph(
    [_image],
    detail: ['c 7.700 9.200 1.9'],
    badge: [
      's 2.300 M13.300 13.800a3.400 3.400 0 1 0 6.800 0a3.400 3.400 0 1 0 -6.800 0M19.300 16.400l2.700 2.700',
    ],
  ),
  Icons.import_export_rounded: const FeatureGlyph(
    [_disc],
    detail: [
      's 2.1 M9 16.500v-8.500M6.500 10.300l2.500 -2.500l2.500 2.500M15 7.500v8.500M12.500 13.700l2.500 2.500l2.500 -2.500',
    ],
  ),
  Icons.info_outline_rounded: const FeatureGlyph(
    [_disc],
    detail: ['s 2.4 M12 11.500v5', 'c 12 7.700 1.4'],
  ),
  Icons.key_rounded: const FeatureGlyph(
    ['c 8.300 15.200 6.300'],
    detail: ['c 7.600 15.900 2'],
    extra: ['s 2.600 M12.900 10.600l7.100 -7.100M16.800 6.700l3 3'],
  ),
  Icons.notifications_rounded: const FeatureGlyph(
    [_bell],
    extra: [_bellClap],
    badge: ['c 17.800 5.600 3.3'],
    glassBadge: false,
  ),
  Icons.palette_rounded: const FeatureGlyph(
    [
      'p M12 2.500a9.500 9.500 0 1 0 0 19c1.900 0 2.700 -1.300 2.300 -2.700c-.5 -1.700 .5 -3.100 2.300 -3.100h1.700a3.200 3.200 0 0 0 3.200 -3.300c-.2 -5.600 -4.300 -9.900 -9.500 -9.900z',
    ],
    detail: [
      'c 7.300 12.200 1.65',
      'c 10.300 7.400 1.65',
      'c 15.600 7.900 1.65',
    ],
  ),
  Icons.schedule_rounded: _clockGlyph,
  Icons.search_rounded: const FeatureGlyph(
    ['c 10.500 10.500 8'],
    detail: ['s 2.1 M6.800 10.500a3.700 3.700 0 0 1 3.700 -3.700'],
    extra: ['s 2.900 M17 17l4 4'],
  ),
  Icons.shield_outlined: const FeatureGlyph(
    [_shield],
    detail: ['c 12 10.300 2.1', 's 2.200 M12 11v4.500'],
  ),
  Icons.verified_user_outlined: _shieldCheck,
  Icons.speed_rounded: const FeatureGlyph(
    [
      'p M12 3.500a10 10 0 0 1 8.700 14.900a3 3 0 0 1 -2.600 1.600h-12.200a3 3 0 0 1 -2.600 -1.600a10 10 0 0 1 8.700 -14.900z',
    ],
    detail: ['c 12 14.500 2.1', 's 2.200 M12 14.500l3.700 -5'],
  ),
  Icons.tune_rounded: const FeatureGlyph(
    [_card],
    detail: [
      's 1.900 M6.800 9h10.400M6.800 15h10.400',
      'c 14.500 9 2.2',
      'c 9.500 15 2.2',
    ],
  ),
  Icons.visibility_outlined: const FeatureGlyph(
    [
      'p M12 4.500c4.500 0 7.800 2.900 9.500 5.900a3.200 3.200 0 0 1 0 3.200c-1.700 3 -5 5.900 -9.500 5.900s-7.800 -2.900 -9.500 -5.900a3.200 3.200 0 0 1 0 -3.200c1.700 -3 5 -5.900 9.500 -5.900z',
    ],
    detail: ['c 12 12 3.4'],
  ),
};
