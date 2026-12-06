import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

/// 背景图的取景：在原图上放大多少倍、屏幕中心对准原图的哪个点（0～1）。
/// 按比例记，换了屏幕尺寸也对得上。
class WallpaperCrop {
  const WallpaperCrop({this.zoom = 1, this.cx = .5, this.cy = .5});
  final double zoom, cx, cy;

  static WallpaperCrop of(Object? stored) {
    if (stored is List && stored.length == 3 && stored.every((v) => v is num)) {
      return WallpaperCrop(
        zoom: (stored[0] as num).toDouble(),
        cx: (stored[1] as num).toDouble(),
        cy: (stored[2] as num).toDouble(),
      );
    }
    return const WallpaperCrop();
  }

  List<double> toJson() => [zoom, cx, cy];

  bool get isDefault =>
      (zoom - 1).abs() < .005 &&
      (cx - .5).abs() < .002 &&
      (cy - .5).abs() < .002;
}

/// 竖屏的逻辑尺寸（短边 × 长边），取景框和烘焙出来的图都按它的比例。
Size portraitScreen() {
  final view = ui.PlatformDispatcher.instance.implicitView;
  final size = view == null
      ? Size.zero
      : view.physicalSize / view.devicePixelRatio;
  if (size.isEmpty) return const Size(390, 844);
  return Size(size.shortestSide, size.longestSide);
}

/// 照片铺满屏幕时的缩放（原图一个像素对应几个屏幕点）。
double _cover(Size screen, Size image) =>
    math.max(screen.width / image.width, screen.height / image.height);

/// 按取景把原图裁成刚好一屏大小的 PNG。课表和今天页照旧只铺一张屏幕大小的图，
/// 不用每次启动都解码大图再缩放。
Future<Uint8List> bakeWallpaper(File source, WallpaperCrop crop) async {
  final view = ui.PlatformDispatcher.instance.implicitView;
  final physical = view?.physicalSize ?? const Size(1080, 2340);
  final outW = physical.shortestSide.round(),
      outH = physical.longestSide.round();
  final codec = await ui.instantiateImageCodec(await source.readAsBytes());
  final image = (await codec.getNextFrame()).image;
  codec.dispose();
  try {
    final w = image.width.toDouble(), h = image.height.toDouble();
    final s = math.max(outW / w, outH / h) * crop.zoom;
    final sw = outW / s, sh = outH / s;
    final left = (crop.cx * w - sw / 2)
        .clamp(0.0, math.max(0.0, w - sw))
        .toDouble();
    final top = (crop.cy * h - sh / 2)
        .clamp(0.0, math.max(0.0, h - sh))
        .toDouble();
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawImageRect(
      image,
      Rect.fromLTWH(left, top, sw, sh),
      Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
      Paint()..filterQuality = FilterQuality.high,
    );
    final picture = recorder.endRecording();
    final out = await picture.toImage(outW, outH);
    picture.dispose();
    final png = await out.toByteData(format: ui.ImageByteFormat.png);
    out.dispose();
    return png!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

/// 打开取景编辑：照片从中间放大浮出，取消或完成时缩回去。返回空表示取消。
Future<WallpaperCrop?> openPhotoEditor(
  BuildContext context, {
  required File source,
  required WallpaperCrop initial,
  required Map<String, WidgetBuilder> previews,
  double mask = 0,
  double blur = 0,
  Color veil = Colors.white,
}) {
  return Navigator.of(context).push<WallpaperCrop>(
    PageRouteBuilder(
      transitionDuration: const Duration(milliseconds: 420),
      reverseTransitionDuration: const Duration(milliseconds: 300),
      pageBuilder: (_, _, _) => PhotoEditor(
        source: source,
        initial: initial,
        previews: previews,
        mask: mask,
        blur: blur,
        veil: veil,
      ),
      transitionsBuilder: (context, animation, _, child) {
        final curve = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return FadeTransition(
          opacity: curve,
          child: ScaleTransition(
            scale: Tween(begin: .92, end: 1.0).animate(curve),
            child: child,
          ),
        );
      },
    ),
  );
}

/// 全屏取景：黑底上一个手机比例的取景框，框里叠着课表或今天页，摆的时候就看得到
/// 课程块落在照片哪里。拖动、双指缩放、双击放大；拖出边界有阻力，松手带惯性弹回。
class PhotoEditor extends StatefulWidget {
  const PhotoEditor({
    super.key,
    required this.source,
    required this.initial,
    required this.previews,
    this.mask = 0,
    this.blur = 0,
    this.veil = Colors.white,
  });
  final File source;
  final WallpaperCrop initial;

  /// 叠在框里的界面，按名字切换；另有一个「纯图」。
  final Map<String, WidgetBuilder> previews;

  /// 和课表页一样的遮罩、模糊，框里看到的就是设好后的样子。
  final double mask, blur;
  final Color veil;

  @override
  State<PhotoEditor> createState() => _PhotoEditorState();
}

class _PhotoEditorState extends State<PhotoEditor>
    with TickerProviderStateMixin {
  static const maxZoom = 4.0;
  static const _yellow = Color(0xFFFFD60A);
  static final _settle = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 480),
    bounce: .12,
  );

  late final ImageProvider provider = FileImage(widget.source);
  ImageStream? stream;
  late final ImageStreamListener listener = ImageStreamListener(
    (info, _) {
      if (mounted && image == null) {
        setState(() {
          image = Size(
            info.image.width.toDouble(),
            info.image.height.toDouble(),
          );
          place(widget.initial);
        });
      }
      info.dispose();
    },
    onError: (_, _) {
      if (mounted) Navigator.of(context).pop();
    },
  );

  /// 原图像素尺寸，解码出来之前为空。
  Size? image;
  final screen = portraitScreen();

  /// 缩放倍数和平移（屏幕点）：都是无界控制器，拖动时直接改值，松手交给弹簧。
  late final zoom = AnimationController.unbounded(vsync: this, value: 1);
  late final dx = AnimationController.unbounded(vsync: this);
  late final dy = AnimationController.unbounded(vsync: this);

  late String mode = widget.previews.keys.firstOrNull ?? _plain;
  static const _plain = '纯图';

  bool grid = false, touched = false, outside = false;
  Timer? gridOff;

  // 手势起点。
  double z0 = 1, x0 = 0, y0 = 0;
  Offset f0 = Offset.zero, focal = Offset.zero;
  Offset? tapAt;

  // 最近一次排版的取景框：中心（手势区坐标）和缩放（框宽 / 屏宽）。
  Offset frameCenter = Offset.zero;
  double kk = 1;

  @override
  void initState() {
    super.initState();
    stream = provider.resolve(ImageConfiguration.empty)..addListener(listener);
  }

  @override
  void dispose() {
    stream?.removeListener(listener);
    gridOff?.cancel();
    zoom.dispose();
    dx.dispose();
    dy.dispose();
    super.dispose();
  }

  double scaleAt(double z) => _cover(screen, image!) * z;

  /// 平移的上限：照片边缘刚好贴住屏幕边。
  Offset bounds(double z) {
    final s = scaleAt(math.max(1, z));
    return Offset(
      math.max(0, (image!.width * s - screen.width) / 2),
      math.max(0, (image!.height * s - screen.height) / 2),
    );
  }

  void place(WallpaperCrop crop) {
    final z = crop.zoom.clamp(1.0, maxZoom), s = scaleAt(z), b = bounds(z);
    zoom.value = z;
    dx.value = ((.5 - crop.cx) * image!.width * s).clamp(-b.dx, b.dx);
    dy.value = ((.5 - crop.cy) * image!.height * s).clamp(-b.dy, b.dy);
  }

  WallpaperCrop get crop {
    final z = zoom.value.clamp(1.0, maxZoom), s = scaleAt(z), b = bounds(z);
    return WallpaperCrop(
      zoom: z,
      cx: .5 - dx.value.clamp(-b.dx, b.dx) / (image!.width * s),
      cy: .5 - dy.value.clamp(-b.dy, b.dy) / (image!.height * s),
    );
  }

  static double _rubber(double x, double d) =>
      (1 - 1 / (x.abs() * .55 / d + 1)) * d * x.sign;
  static double _soft(double v, double limit, double d) =>
      v.abs() <= limit ? v : v.sign * (limit + _rubber(v.abs() - limit, d));

  void spring(AnimationController c, double to, [double velocity = 0]) =>
      c.animateWith(SpringSimulation(_settle, c.value, to, velocity));

  /// 手势区坐标换成以屏幕中心为原点的屏幕点。
  Offset toScreen(Offset local) => (local - frameCenter) / kk;

  void showGrid() {
    gridOff?.cancel();
    setState(() {
      grid = true;
      touched = true;
    });
  }

  void hideGridSoon() {
    gridOff?.cancel();
    gridOff = Timer(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => grid = false);
    });
  }

  void onStart(ScaleStartDetails d) {
    if (image == null) return;
    for (final c in [zoom, dx, dy]) {
      c.stop();
    }
    z0 = zoom.value;
    x0 = dx.value;
    y0 = dy.value;
    f0 = focal = toScreen(d.localFocalPoint);
    showGrid();
  }

  void onUpdate(ScaleUpdateDetails d) {
    if (image == null) return;
    focal = toScreen(d.localFocalPoint);
    final raw = z0 * d.scale;
    final z = raw < 1
        ? 1 - _rubber(1 - raw, .35)
        : raw > maxZoom
        ? maxZoom + _rubber(raw - maxZoom, 1)
        : raw;
    final f = z / z0;
    final rx = focal.dx - (f0.dx - x0) * f, ry = focal.dy - (f0.dy - y0) * f;
    final b = bounds(z);
    final out = rx.abs() > b.dx || ry.abs() > b.dy || raw < 1 || raw > maxZoom;
    if (out != outside) {
      outside = out;
      if (out) HapticFeedback.selectionClick();
    }
    zoom.value = z;
    dx.value = _soft(rx, b.dx, 120);
    dy.value = _soft(ry, b.dy, 120);
  }

  void onEnd(ScaleEndDetails d) {
    if (image == null) return;
    outside = false;
    var v = d.velocity.pixelsPerSecond / kk;
    final z = zoom.value, zt = z.clamp(1.0, maxZoom);
    var fx = dx.value, fy = dy.value;
    if (zt != z) {
      // 缩过头弹回时以手指中点为准，画面不会滑走。
      final f = zt / z;
      fx = focal.dx - (focal.dx - fx) * f;
      fy = focal.dy - (focal.dy - fy) * f;
      v = Offset.zero;
    }
    final b = bounds(zt);
    spring(zoom, zt);
    // 顺着甩的方向多滑一段，碰到边就停在边上。
    spring(
      dx,
      (fx + v.dx * .16).clamp(-b.dx, b.dx),
      v.dx.clamp(-3000, 3000) * (dx.value.abs() > b.dx ? .3 : 1),
    );
    spring(
      dy,
      (fy + v.dy * .16).clamp(-b.dy, b.dy),
      v.dy.clamp(-3000, 3000) * (dy.value.abs() > b.dy ? .3 : 1),
    );
    hideGridSoon();
  }

  /// 双击：放大到 2.2 倍对准点的位置；已经放大了就回到铺满。
  void onDoubleTap() {
    final at = tapAt;
    if (image == null || at == null) return;
    final p = toScreen(at);
    final zt = zoom.value < 1.6 ? 2.2 : 1.0,
        f = zt / zoom.value,
        b = bounds(zt);
    spring(zoom, zt);
    spring(dx, zt == 1 ? 0 : (p.dx - (p.dx - dx.value) * f).clamp(-b.dx, b.dx));
    spring(dy, zt == 1 ? 0 : (p.dy - (p.dy - dy.value) * f).clamp(-b.dy, b.dy));
    HapticFeedback.lightImpact();
    showGrid();
    hideGridSoon();
  }

  void reset() {
    spring(zoom, 1);
    spring(dx, 0);
    spring(dy, 0);
    HapticFeedback.selectionClick();
    showGrid();
    hideGridSoon();
  }

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: LayoutBuilder(
          builder: (context, box) {
            const bar = 52.0, bottom = 76.0;
            final area = Rect.fromLTRB(
              0,
              padding.top + bar,
              box.maxWidth,
              box.maxHeight - padding.bottom - bottom,
            );
            final aspect = screen.width / screen.height;
            final fh = math.min(area.height - 20, (area.width - 48) / aspect);
            final frame = Rect.fromCenter(
              center: area.center,
              width: fh * aspect,
              height: fh,
            );
            kk = frame.width / screen.width;
            frameCenter = frame.center - area.topLeft;
            return Stack(
              children: [
                if (image != null)
                  AnimatedBuilder(
                    animation: Listenable.merge([zoom, dx, dy]),
                    builder: (context, _) => picture(area, frame),
                  ),
                Positioned.fromRect(
                  rect: area,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onScaleStart: onStart,
                    onScaleUpdate: onUpdate,
                    onScaleEnd: onEnd,
                    onDoubleTapDown: (d) => tapAt = d.localPosition,
                    onDoubleTap: onDoubleTap,
                  ),
                ),
                // 框线、角标和三分线
                Positioned.fromRect(
                  rect: frame,
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _FramePainter(),
                      child: AnimatedOpacity(
                        opacity: grid ? 1 : 0,
                        duration: Duration(milliseconds: grid ? 120 : 320),
                        child: CustomPaint(
                          painter: _GridPainter(),
                          size: frame.size,
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: frame.top + 12,
                  child: IgnorePointer(
                    child: AnimatedBuilder(
                      animation: zoom,
                      builder: (context, _) => AnimatedOpacity(
                        opacity: grid && zoom.value > 1.04 ? 1 : 0,
                        duration: const Duration(milliseconds: 180),
                        child: Center(
                          child: _Pill(
                            '${zoom.value.toStringAsFixed(1)}×',
                            color: _yellow,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: frame.bottom - 44,
                  child: IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: touched || image == null ? 0 : 1,
                      duration: const Duration(milliseconds: 260),
                      child: const Center(child: _Pill('拖动调整位置 · 双指缩放 · 双击放大')),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: padding.top,
                  height: bar,
                  child: topBar(context),
                ),
                if (widget.previews.isNotEmpty)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: area.bottom + 14,
                    child: Center(child: modes()),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// 照片本体：框外调暗的一圈，框里亮的一块叠遮罩和界面。
  Widget picture(Rect area, Rect frame) {
    final s = scaleAt(zoom.value) * kk;
    final size = Size(image!.width * s, image!.height * s);
    // 照片在框里的位置。
    final inFrame = Offset(
      (frame.width - size.width) / 2 + dx.value * kk,
      (frame.height - size.height) / 2 + dy.value * kk,
    );
    Widget photo() {
      Widget child = Image(
        image: provider,
        fit: BoxFit.fill,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
      );
      if (widget.blur > 0) {
        final sigma = widget.blur * 20 * kk;
        child = ImageFiltered(
          imageFilter: ui.ImageFilter.blur(
            sigmaX: sigma,
            sigmaY: sigma,
            tileMode: TileMode.clamp,
          ),
          child: child,
        );
      }
      return child;
    }

    final preview = widget.previews[mode];
    return Stack(
      children: [
        Positioned.fromRect(
          rect: area,
          child: ClipRect(
            child: Opacity(
              opacity: .32,
              child: Stack(
                children: [
                  Positioned(
                    left: frame.left - area.left + inFrame.dx,
                    top: frame.top - area.top + inFrame.dy,
                    width: size.width,
                    height: size.height,
                    child: photo(),
                  ),
                ],
              ),
            ),
          ),
        ),
        Positioned.fromRect(
          rect: frame,
          child: ClipRect(
            child: Stack(
              children: [
                Positioned(
                  left: inFrame.dx,
                  top: inFrame.dy,
                  width: size.width,
                  height: size.height,
                  child: photo(),
                ),
                Positioned.fill(
                  child: ColoredBox(
                    color: widget.veil.withValues(alpha: widget.mask),
                  ),
                ),
                Positioned.fill(
                  child: IgnorePointer(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      child: preview == null
                          ? const SizedBox.expand()
                          : FittedBox(
                              key: ValueKey(mode),
                              fit: BoxFit.fill,
                              child: SizedBox.fromSize(
                                size: screen,
                                child: MediaQuery(
                                  data: MediaQuery.of(
                                    context,
                                  ).copyWith(size: screen),
                                  child: Material(
                                    type: MaterialType.transparency,
                                    child: preview(context),
                                  ),
                                ),
                              ),
                            ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget topBar(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([zoom, dx, dy]),
      builder: (context, _) {
        final changed = image != null && !crop.isDefault;
        return Stack(
          alignment: Alignment.center,
          children: [
            Positioned(
              left: 4,
              child: TextButton(
                key: const ValueKey('guga-photo-cancel'),
                onPressed: () => Navigator.of(context).pop(),
                style: TextButton.styleFrom(foregroundColor: Colors.white),
                child: const Text('取消', style: TextStyle(fontSize: 17)),
              ),
            ),
            AnimatedScale(
              scale: changed ? 1 : .6,
              duration: const Duration(milliseconds: 320),
              curve: changed ? Curves.easeOutBack : Curves.easeIn,
              child: AnimatedOpacity(
                opacity: changed ? 1 : 0,
                duration: const Duration(milliseconds: 200),
                child: IgnorePointer(
                  ignoring: !changed,
                  child: GestureDetector(
                    onTap: reset,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: _yellow.withValues(alpha: .16),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Text(
                        '复原',
                        style: TextStyle(
                          color: _yellow,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              right: 4,
              child: TextButton(
                key: const ValueKey('guga-photo-done'),
                onPressed: image == null
                    ? null
                    : () {
                        HapticFeedback.lightImpact();
                        Navigator.of(context).pop(crop);
                      },
                style: TextButton.styleFrom(foregroundColor: _yellow),
                child: const Text(
                  '完成',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// 框里叠什么：课表、今天页，或者只看照片。
  Widget modes() {
    final names = [...widget.previews.keys, _plain];
    const w = 64.0;
    final i = names.indexOf(mode);
    return Container(
      width: w * names.length + 4,
      height: 32,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Stack(
        children: [
          AnimatedPositioned(
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutBack,
            left: i * w,
            top: 0,
            bottom: 0,
            width: w,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: .26),
                borderRadius: BorderRadius.circular(14),
              ),
            ),
          ),
          Row(
            children: [
              for (final name in names)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (name == mode) return;
                    HapticFeedback.selectionClick();
                    setState(() => mode = name);
                  },
                  child: SizedBox(
                    width: w,
                    child: Center(
                      child: AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 200),
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: name == mode
                              ? Colors.white
                              : Colors.white.withValues(alpha: .6),
                        ),
                        child: Text(name),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill(this.text, {this.color});
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: .55),
      borderRadius: BorderRadius.circular(14),
    ),
    child: Text(
      text,
      style: TextStyle(
        color: color ?? Colors.white.withValues(alpha: .9),
        fontSize: 12.5,
        fontWeight: color == null ? FontWeight.w500 : FontWeight.w700,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    ),
  );
}

/// 取景框：细边加四个粗角。
class _FramePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect.inflate(.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = Colors.white.withValues(alpha: .85),
    );
    final corner = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = Colors.white;
    const l = 20.0, o = 1.5;
    final r = rect.inflate(o);
    for (final (p, sx, sy) in [
      (r.topLeft, 1.0, 1.0),
      (r.topRight, -1.0, 1.0),
      (r.bottomLeft, 1.0, -1.0),
      (r.bottomRight, -1.0, -1.0),
    ]) {
      canvas.drawPath(
        Path()
          ..moveTo(p.dx, p.dy + l * sy)
          ..lineTo(p.dx, p.dy)
          ..lineTo(p.dx + l * sx, p.dy),
        corner,
      );
    }
  }

  @override
  bool shouldRepaint(_FramePainter old) => false;
}

/// 拖动时出现的三分线。
class _GridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..strokeWidth = .7
      ..color = Colors.white.withValues(alpha: .7);
    for (final t in [1 / 3, 2 / 3]) {
      canvas.drawLine(
        Offset(size.width * t, 0),
        Offset(size.width * t, size.height),
        line,
      );
      canvas.drawLine(
        Offset(0, size.height * t),
        Offset(size.width, size.height * t),
        line,
      );
    }
  }

  @override
  bool shouldRepaint(_GridPainter old) => false;
}
