import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'features/workspaces/workspace.dart';
import 'oklch.dart';

/// 壁纸取色结果，选图时算一次存进课表外观（`palette` 主色、`average` 平均色），
/// 课表渲染只读存下的值，不再解码图片。
class WallpaperTint {
  const WallpaperTint({
    required this.swatches,
    required this.average,
    required this.mask,
    this.dark = false,
  });

  /// 按面积和鲜艳度排序的主色，最多 4 个；纯灰壁纸只有平均色一个。
  final List<Color> swatches;
  final Color average;

  /// 实际生效的遮罩强度：浅色模式盖白、深色模式盖黑。
  final double mask;
  final bool dark;

  /// 课程块和表头文字实际压着的底色：平均色叠上遮罩。
  Color get backdrop =>
      Color.lerp(average, dark ? Colors.black : Colors.white, mask)!;

  /// 图片背景且已取过色时才有。深色模式用单独存的遮罩强度（`darkMask`），
  /// 和浅色模式互不影响。
  static WallpaperTint? of(LocalTerm term, Brightness brightness) {
    final a = term.appearance;
    final palette = a['palette'], average = a['average'];
    final dark = brightness == Brightness.dark;
    if (a['background'] != '图片' ||
        a['image'] is! String ||
        palette is! List ||
        average is! int) {
      return null;
    }
    final avg = Color(average);
    return WallpaperTint(
      swatches: [for (final c in palette) Color(c as int)],
      average: avg,
      mask:
          (a[dark ? 'darkMask' : 'mask'] as num?)?.toDouble() ??
          (dark ? defaultDarkMask : autoMask(avg)),
      dark: dark,
    );
  }

  /// 课程配色向壁纸主色靠拢：色相最多偏 15°，保留各门课之间的区分；
  /// 彩度压到壁纸的气质附近。在 OKLCH 里统一明度，黄色和蓝色的块看起来一样亮，
  /// 课程块像同一套颜色。
  List<Color> harmonize(List<Color> base) {
    final seed = toOklch(swatches.first);
    final cap = (seed.c + .03).clamp(.06, .12);
    return [
      for (final c in base)
        () {
          final o = toOklch(c);
          final diff = ((seed.h - o.h + 540) % 360) - 180;
          return fromOklch(
            .8,
            math.min(o.c, cap),
            (o.h + (diff * .5).clamp(-15, 15) + 360) % 360,
          );
        }(),
    ];
  }
}

/// 深色模式下未手动调过遮罩时的默认黑色遮罩强度。
const defaultDarkMask = .5;

/// 未手动调过遮罩时的默认值：把壁纸平均亮度抬到表头深色文字读得清的程度。
double autoMask(Color average) {
  for (var v = .2; v < .8; v += .05) {
    if (Color.lerp(average, Colors.white, v)!.computeLuminance() >= .45) {
      return v;
    }
  }
  return .8;
}

/// 在课程块（[card] 按 [opacity] 叠在 [backdrop] 上）上，白字和同色深字哪个对比度高用哪个。
Color readableText(Color card, double opacity, Color backdrop, Color dark) {
  final under = Color.alphaBlend(card.withValues(alpha: opacity), backdrop);
  double contrast(Color c) {
    final a = c.computeLuminance(), b = under.computeLuminance();
    return (math.max(a, b) + .05) / (math.min(a, b) + .05);
  }

  return contrast(Colors.white) >= contrast(dark) ? Colors.white : dark;
}

/// 背景图缩到刚好盖满竖屏的尺寸（[factor] 倍），编成 PNG。原图常有几千像素，
/// 按原尺寸每次启动都要多解码几倍的像素；只读文件头就能判断，已经不比屏幕大多少时返回空。
/// 取景编辑用的原图留 [factor] 倍余量，放大后不至于发糊。
Future<Uint8List?> shrinkWallpaper(File file, {double factor = 1}) async {
  final screen = ui.PlatformDispatcher.instance.implicitView?.physicalSize;
  if (screen == null || screen.isEmpty) return null;
  final buffer = await ui.ImmutableBuffer.fromFilePath(file.path);
  final descriptor = await ui.ImageDescriptor.encoded(buffer);
  try {
    final w = descriptor.width, h = descriptor.height;
    final scale =
        math.max(screen.shortestSide / w, screen.longestSide / h) * factor;
    if (scale > .9) return null;
    final codec = await descriptor.instantiateCodec(
      targetWidth: (w * scale).ceil(),
      targetHeight: (h * scale).ceil(),
    );
    final image = (await codec.getNextFrame()).image;
    codec.dispose();
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return png!.buffer.asUint8List();
  } finally {
    descriptor.dispose();
    buffer.dispose();
  }
}

/// 缩到 48px 宽后按 12 段色相分桶：低饱和像素只计入平均色，
/// 桶按像素数 × 鲜艳度排序，占比不到 3% 的不算主色。
Future<({List<int> palette, int average})> extractWallpaper(File file) async {
  final codec = await ui.instantiateImageCodec(
    await file.readAsBytes(),
    targetWidth: 48,
  );
  final image = (await codec.getNextFrame()).image;
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  image.dispose();
  codec.dispose();
  final total = bytes.lengthInBytes ~/ 4;
  var (r, g, b) = (0, 0, 0);
  final buckets = List.generate(12, (_) => _Bucket());
  for (var i = 0; i < total; i++) {
    final pr = bytes.getUint8(i * 4),
        pg = bytes.getUint8(i * 4 + 1),
        pb = bytes.getUint8(i * 4 + 2);
    r += pr;
    g += pg;
    b += pb;
    final hsl = HSLColor.fromColor(Color.fromARGB(255, pr, pg, pb));
    if (hsl.saturation < .15 || hsl.lightness < .08 || hsl.lightness > .95) {
      continue;
    }
    buckets[hsl.hue ~/ 30 % 12]
      ..count += 1
      ..r += pr
      ..g += pg
      ..b += pb
      ..vivid += hsl.saturation;
  }
  final average = Color.fromARGB(255, r ~/ total, g ~/ total, b ~/ total);
  final ranked = buckets.where((k) => k.count >= total * .03).toList()
    ..sort((x, y) => y.vivid.compareTo(x.vivid));
  final palette = [
    for (final k in ranked.take(4))
      Color.fromARGB(
        255,
        k.r ~/ k.count,
        k.g ~/ k.count,
        k.b ~/ k.count,
      ).toARGB32(),
  ];
  return (
    palette: palette.isEmpty ? [average.toARGB32()] : palette,
    average: average.toARGB32(),
  );
}

class _Bucket {
  int count = 0, r = 0, g = 0, b = 0;

  /// 桶内像素饱和度之和，即像素数 × 平均鲜艳度。
  double vivid = 0;
}
