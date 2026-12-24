import 'dart:async';
import 'dart:math' as math;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:timetable/timetable.dart';

import 'accent.dart';
import 'color_picker.dart';
import 'features/workspaces/workspace.dart';
import 'ios.dart';
import 'oklch.dart';
import 'photo_editor.dart';
import 'photo_picker.dart';
import 'wallpaper_tint.dart';

const _todayCanvas = Color(0xfff5f7fc);

/// 课表纯色背景；「默认」跟随主题。深色模式下纯色不生效。
const scheduleBackgrounds = {
  '米白': Color(0xFFFEFDF9),
  '薄荷': Color(0xFFE6F1E9),
  '浅蓝': Color(0xFFE9F1FC),
  '樱粉': Color(0xFFFBEDEF),
  '暮紫': Color(0xFFEFEBFA),
};

/// 背景图放在 App 私有目录，课表里只记文件名。
Directory backgroundDir(WorkspaceStore store) =>
    Directory('${store.file.parent.path}/backgrounds');

/// 背景模糊拉满（1）时的高斯模糊强度，逻辑像素。
const blurSigma = 20.0;

/// 取色前（老版本选的图）没有平均色时的遮罩。
const defaultMask = .35;

/// 课表外观里的背景图相关字段；图丢了时一起清掉，回到默认背景。
const _wallpaperKeys = [
  'image',
  'background',
  'palette',
  'average',
  'mask',
  'darkMask',
  'imageSource',
  'crop',
  'blur',
];

/// 课表记着背景图、文件却不在了：卸载重装后从备份或存档恢复时，备份里只有文件名，
/// 图片本身留在旧的私有目录里已被系统删掉。这时回到默认背景，免得满屏只剩壁纸平均色叠遮罩的一片灰。
Future<void> dropLostWallpapers(WorkspaceStore store) async {
  final dir = backgroundDir(store).path;
  final lost = <String>{};
  for (final t in store.book.tables) {
    if (t.appearance['image'] case final String name
        when !await File('$dir/$name').exists()) {
      lost.add(t.id);
    }
  }
  if (lost.isEmpty) return;
  await store.change((b) {
    for (final t in b.tables) {
      if (!lost.contains(t.id)) continue;
      // 检查期间又换了图就不动。
      final name = t.appearance['image'];
      if (name is String && File('$dir/$name').existsSync()) continue;
      for (final k in _wallpaperKeys) {
        t.appearance.remove(k);
      }
    }
  });
}

/// 当前课表的背景图补两件老版本没做的事：比屏幕大很多的原图换成缩小图
/// （原地覆盖，课表和存档里记的文件名不变），还没取过色的补算一次。
Future<void> ensureWallpaperTint(WorkspaceStore store) async {
  await dropLostWallpapers(store);
  final a = store.book.active.appearance, image = a['image'];
  if (image is! String) return;
  final file = File('${backgroundDir(store).path}/$image');
  if (await shrinkWallpaper(file) case final small?) {
    final temp = File('${file.path}.tmp');
    await temp.writeAsBytes(small, flush: true);
    await temp.rename(file.path);
    // 同一路径的旧解码结果还在缓存里，清掉让课表和今天页读新文件。
    await FileImage(file).evict();
  }
  if (a['average'] != null) return;
  final tint = await extractWallpaper(file);
  await store.change((b) {
    // 取色期间换了课表或图片就不写，免得把旧图的颜色记到新图上。
    if (b.active.appearance['image'] != image) return;
    b.active.appearance
      ..['palette'] = tint.palette
      ..['average'] = tint.average;
  });
}

/// 课表文字的渲染方式：固定字色、同色深字，或跟随壁纸逐块挑对比度高的。
({Color? color, bool tinted, Color Function(Color, double)? readable})
scheduleText(LocalTerm term, Brightness brightness) {
  final stored = term.appearance['text'];
  final tone = TextTone.of(stored), hex = parseHexColor(stored);
  final tint = followsWallpaper(term, brightness, 'text');
  return (
    color: hex ?? tone.color,
    tinted: hex == null && tone == TextTone.tinted,
    readable: tint == null
        ? null
        : (card, opacity) =>
              readableText(card, opacity, tint.backdrop, tintedTextColor(card)),
  );
}

/// 文字颜色或课程块颜色（[key] 为 `text` / `color`）没手动选、或选了「跟随壁纸」时返回取色结果。
WallpaperTint? followsWallpaper(
  LocalTerm term,
  Brightness brightness,
  String key,
) {
  final stored = term.appearance[key];
  if (stored != null && stored != wallpaperChoice) return null;
  return WallpaperTint.of(term, brightness);
}

/// 「跟随壁纸」存进课表外观的值，文字颜色和课程块颜色共用。
const wallpaperChoice = 'auto';

/// 课程块统一用的单色：新版存 `#RRGGBB`，旧版存颜色名；按课程配色（含跟随壁纸）时为空。
Color? courseColorSetting(Map<String, Object?> appearance) {
  final v = appearance['color'];
  return parseHexColor(v) ??
      ScheduleColorOption.fromStorage(v is String ? v : null).color;
}

/// 跟随壁纸时整套课程配色（周视图、单日视图、详情弹层一致），否则为空用默认配色。
List<Color>? wallpaperCoursePalette(LocalTerm? term, Brightness brightness) {
  if (term == null) return null;
  return followsWallpaper(
    term,
    brightness,
    'color',
  )?.harmonize(gugaCoursePalette);
}

/// 课表页背后的底：图片（叠一层遮罩）或纯色。
class ScheduleBackdrop extends StatelessWidget {
  const ScheduleBackdrop({
    super.key,
    required this.store,
    required this.term,
    required this.child,
    this.mask,
    this.blur,
  });
  final WorkspaceStore store;
  final LocalTerm term;
  final Widget child;

  /// 拖动遮罩、模糊滑块时的临时值。
  final double? mask, blur;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final kind = term.appearance['background'],
        image = term.appearance['image'];
    final base = Theme.of(context).scaffoldBackgroundColor;
    // 深色模式下纯色背景不生效（固定深色底），图片背景盖黑色遮罩照常显示。
    if (kind != '图片' || image is! String) {
      return ColoredBox(color: scheduleCanvas(context, term), child: child);
    }
    final tint = WallpaperTint.of(term, Theme.of(context).brightness);
    final veil = mask ?? tint?.mask ?? (dark ? defaultDarkMask : defaultMask);
    final veilColor = dark ? Colors.black : Colors.white;
    final soften = blur ?? (term.appearance['blur'] as num?)?.toDouble() ?? 0;
    Widget picture = Image.file(
      File('${backgroundDir(store).path}/$image'),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      color: veilColor.withValues(alpha: veil),
      colorBlendMode: BlendMode.srcATop,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
      frameBuilder: (context, child, frame, sync) => sync
          ? child
          : AnimatedOpacity(
              opacity: frame == null ? 0 : 1,
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              child: child,
            ),
    );
    if (soften > 0) {
      // 边缘按最近的像素延伸，四周不会糊出一圈暗边。
      picture = ImageFiltered(
        imageFilter: ui.ImageFilter.blur(
          sigmaX: soften * blurSigma,
          sigmaY: soften * blurSigma,
          tileMode: TileMode.clamp,
        ),
        child: picture,
      );
    }
    // 图解码出来之前先垫壁纸平均色叠遮罩，图再淡入，出现时只是从同色调的底上浮出细节。
    return ColoredBox(
      color: tint == null ? base : Color.lerp(tint.average, veilColor, veil)!,
      child: Stack(
        children: [
          // 单独一层，课表滚动时背景（含模糊）不跟着重画。
          Positioned.fill(child: RepaintBoundary(child: picture)),
          child,
        ],
      ),
    );
  }
}

/// 课表页看起来的底色：纯色背景或「默认」（浅色和今天页同一个浅蓝灰），
/// 图片背景取壁纸平均色叠遮罩。底栏切换时垫在两页之间过渡用。
Color scheduleCanvas(BuildContext context, LocalTerm term) {
  final theme = Theme.of(context);
  final a = term.appearance, base = theme.scaffoldBackgroundColor;
  if (theme.brightness == Brightness.dark) {
    return a['background'] == '图片' && a['image'] is String
        ? WallpaperTint.of(term, theme.brightness)?.backdrop ?? base
        : base;
  }
  if (a['background'] == '图片' && a['image'] is String) {
    return WallpaperTint.of(term, theme.brightness)?.backdrop ?? base;
  }
  return scheduleBackgrounds[a['background']] ?? _todayCanvas;
}

/// 今天页的底色：浅色跟随课表外观，深色无图时用分组页深灰底；
/// 图片背景取壁纸平均色叠上遮罩后的颜色（和课表页同一层遮罩），页面文字按它挑深字还是白字。
({Color color, bool wallpaper}) todayPageTone(
  BuildContext context,
  LocalTerm term,
) {
  final theme = Theme.of(context);
  final dark = theme.brightness == Brightness.dark;
  final a = term.appearance, base = theme.scaffoldBackgroundColor;
  if (a['background'] == '图片' && a['image'] is String) {
    final tint = WallpaperTint.of(term, theme.brightness);
    return (color: tint?.backdrop ?? base, wallpaper: true);
  }
  if (dark) return (color: IosColors.of(context).page, wallpaper: false);
  return (
    color: scheduleBackgrounds[a['background']] ?? _todayCanvas,
    wallpaper: false,
  );
}

/// 今天页默认浅蓝灰，手选背景和课表页共用；深色无图时用分组页深灰底。
/// 遮罩只有「课表外观」里一个滑块，两页一起变。
class TodayBackdrop extends StatelessWidget {
  const TodayBackdrop({
    super.key,
    required this.store,
    required this.term,
    required this.child,
  });
  final WorkspaceStore store;
  final LocalTerm term;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final a = term.appearance;
    if (Theme.of(context).brightness == Brightness.dark &&
        !(a['background'] == '图片' && a['image'] is String)) {
      return ColoredBox(color: IosColors.of(context).page, child: child);
    }
    if (a['background'] == null) {
      return ColoredBox(color: _todayCanvas, child: child);
    }
    return ScheduleBackdrop(store: store, term: term, child: child);
  }
}

/// 「课表外观」：上方是缩小的真实课表，背景、颜色、字号、行高的改动都实时反映。
class AppearancePage extends StatefulWidget {
  const AppearancePage({
    super.key,
    required this.store,
    required this.timetable,
    required this.guard,
    this.today,
  });
  final WorkspaceStore store;

  /// 今天页本体（不含背景），取景编辑里叠在照片上看效果。
  final WidgetBuilder? today;

  /// 课表页提供的课表本体（不含背景），opacity / textOpacity 为拖动中的透明度。
  /// 给了 rows 时只截一段节次、不带标题栏，颜色行里的小预览用。
  final Widget Function(
    PageController controller,
    double? opacity, {
    double? textOpacity,
    int? rows,
  })
  timetable;
  final Future<void> Function(Future<void> Function()) guard;

  @override
  State<AppearancePage> createState() => _AppearancePageState();
}

class _AppearancePageState extends State<AppearancePage> {
  WorkspaceStore get store => widget.store;
  LocalTerm get term => store.book.active;
  double? mask, opacity, textOpacity, blur;

  /// 原地展开的颜色行：`color` 课程块、`text` 文字，同一时间只开一个。
  String? open;

  /// 选了「自定义」的行；拖色条途中颜色可能正好等于某个预设，仍算自定义。
  final customOpen = <String>{};

  /// 自定义颜色的（色相, 明度）草稿，拖动时先改它，隔一会儿才写进课表。
  final drafts = <String, (double, double)>{};
  Timer? commit;

  late final pages = PageController(
    initialPage: () {
      final start = term.start, today = schoolToday();
      final days = DateTime.utc(
        today.year,
        today.month,
        today.day,
      ).difference(DateTime.utc(start.year, start.month, start.day)).inDays;
      return (days ~/ 7).clamp(0, term.weeks - 1);
    }(),
  );

  /// 颜色行小预览各自的翻页控制器；收起展开时两行可能同时在树上。
  final inlinePages = <String, PageController>{};

  @override
  void dispose() {
    commit?.cancel();
    pages.dispose();
    for (final c in inlinePages.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> edit(void Function(Json) change) =>
      widget.guard(() => store.change((b) => change(b.active.appearance)));

  /// 其他课表（含存档）还用着这张图（作为背景或取景原图）时不删文件。
  void dropImage(String? name) {
    if (name == null ||
        store.book.tables.any(
          (t) =>
              t.appearance['image'] == name ||
              t.appearance['imageSource'] == name,
        )) {
      return;
    }
    File('${backgroundDir(store).path}/$name').delete().ignore();
  }

  /// 打开取景编辑，框里叠着课表和今天页，遮罩和模糊按当前设置。
  Future<WallpaperCrop?> frame(File source, WallpaperCrop initial) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tint = WallpaperTint.of(term, Theme.of(context).brightness);
    final controller = PageController(initialPage: pages.initialPage);
    final today = widget.today;
    return openPhotoEditor(
      context,
      source: source,
      initial: initial,
      mask: tint?.mask ?? (dark ? defaultDarkMask : defaultMask),
      blur: (term.appearance['blur'] as num?)?.toDouble() ?? 0,
      veil: dark ? Colors.black : Colors.white,
      previews: {
        '课表': (_) => SafeArea(child: widget.timetable(controller, null)),
        '今天': ?today == null
            ? null
            : (context) => SafeArea(bottom: false, child: today(context)),
      },
    ).whenComplete(controller.dispose);
  }

  /// 按取景把原图裁成一屏写进背景目录，顺带取色。
  Future<(String, ({List<int> palette, int average}))> bake(
    File source,
    WallpaperCrop crop,
  ) async {
    final dir = await backgroundDir(store).create(recursive: true);
    final name = '${localId()}.png';
    final file = await File(
      '${dir.path}/$name',
    ).writeAsBytes(await bakeWallpaper(source, crop), flush: true);
    return (name, await extractWallpaper(file));
  }

  Future<void> pickImage() async {
    final path = await pickPhoto();
    if (path == null || !mounted) return;
    final dir = await backgroundDir(store).create(recursive: true);
    // 原图留 2.5 倍屏幕的余量给取景放大用。
    final small = await shrinkWallpaper(File(path), factor: 2.5);
    final dot = path.lastIndexOf('.');
    final sourceName =
        '${localId()}${small != null ? '.png' : (dot < 0 ? '' : path.substring(dot))}';
    final source = small != null
        ? await File('${dir.path}/$sourceName').writeAsBytes(small, flush: true)
        : await File(path).copy('${dir.path}/$sourceName');
    if (!mounted) return;
    final crop = await frame(source, const WallpaperCrop());
    if (crop == null || !mounted) {
      source.delete().ignore();
      return;
    }
    final (name, tint) = await bake(source, crop);
    final a = term.appearance;
    final old = a['image'] as String?, oldSource = a['imageSource'] as String?;
    // 换图后遮罩和文字颜色回到跟随新图，旧图下手选的字色在新图上不一定读得清；
    // 课程块颜色、模糊是审美选择，保留。
    await edit((a) {
      a['image'] = name;
      a['imageSource'] = sourceName;
      a['crop'] = crop.toJson();
      a['background'] = '图片';
      a['palette'] = tint.palette;
      a['average'] = tint.average;
      a.remove('mask');
      a.remove('darkMask');
      a.remove('text');
    });
    dropImage(old);
    dropImage(oldSource);
  }

  /// 重新取景：老版本选的图没留原图，就拿当前背景图当原图。
  Future<void> adjustImage() async {
    final a = term.appearance;
    final old = a['image'] as String?;
    if (old == null) return;
    final sourceName = a['imageSource'] as String? ?? old;
    var source = File('${backgroundDir(store).path}/$sourceName');
    if (!await source.exists()) {
      source = File('${backgroundDir(store).path}/$old');
    }
    if (!mounted) return;
    final before = WallpaperCrop.of(a['crop']);
    final crop = await frame(source, before);
    if (crop == null || !mounted) return;
    final (name, tint) = await bake(source, crop);
    await edit((a) {
      a['image'] = name;
      a['imageSource'] = source.uri.pathSegments.last;
      a['crop'] = crop.toJson();
      a['palette'] = tint.palette;
      a['average'] = tint.average;
    });
    dropImage(old);
  }

  Future<void> removeImage() async {
    final a = term.appearance;
    final old = a['image'] as String?, oldSource = a['imageSource'] as String?;
    await edit((a) {
      for (final k in _wallpaperKeys) {
        a.remove(k);
      }
    });
    dropImage(old);
    dropImage(oldSource);
  }

  static const _blockChroma = .12, _textChroma = .1;

  /// 课程块常用色：OKLCH 同一明度上按色相铺开的 11 色，加 4 个中性色。
  static final _blockPresets = <Swatch>[
    for (var i = 0; i < 11; i++)
      () {
        final c = fromOklch(.8, .1, (15 + i * 33) % 360.0);
        return Swatch(value: hexColor(c), name: '色板 ${i + 1}', color: c);
      }(),
    for (final (c, name) in const [
      (Color(0xFFFFFFFF), '白色'),
      (Color(0xFFDDD5CA), '暖灰'),
      (Color(0xFF8E98A8), '石板灰'),
      (Color(0xFF2E3746), '墨色'),
    ])
      Swatch(value: hexColor(c), name: name, color: c),
  ];

  /// 文字常用色：浅色系压深色块，深色系压浅色块。
  static final _textPresets = <Swatch>[
    for (final (c, name) in const [
      (Color(0xFFFFFFFF), '白色'),
      (Color(0xFF1F2937), '墨色'),
      (Color(0xFFFFF1CC), '奶黄'),
      (Color(0xFFD6E8FF), '浅蓝'),
      (Color(0xFFD3F5E3), '薄荷'),
      (Color(0xFFECE3FF), '浅紫'),
      (Color(0xFFFFE0E8), '樱粉'),
      (Color(0xFFFFE6CC), '杏色'),
      (Color(0xFF1E3A5F), '藏青'),
      (Color(0xFF1F4D3A), '墨绿'),
      (Color(0xFF4A2547), '梅色'),
      (Color(0xFF4A3426), '可可'),
      (Color(0xFF334155), '石板'),
      (Color(0xFF5B1F1F), '酒红'),
      (Color(0xFF000000), '黑色'),
    ])
      Swatch(value: hexColor(c), name: name, color: c),
  ];

  /// 课程块实际压着的底色：壁纸平均色叠遮罩，或纯色背景。
  Color backdropColor(WallpaperTint? tint) =>
      tint?.backdrop ??
      scheduleBackgrounds[term.appearance['background']] ??
      (Theme.of(context).brightness == Brightness.dark
          ? Theme.of(context).scaffoldBackgroundColor
          : _todayCanvas);

  /// 摘要和对比度检查用的前 5 门课的块色。
  List<Color> sampleBlocks() {
    final fixed = courseColorSetting(term.appearance);
    if (fixed != null) return List.filled(5, fixed);
    final follows = followsWallpaper(term, Brightness.light, 'color');
    return (follows?.harmonize(gugaCoursePalette) ?? gugaCoursePalette)
        .take(5)
        .toList();
  }

  /// 按当前文字设置，第 [card] 块上的字色。
  Color textOn(
    Color card,
    double opacity,
    Color backdrop, {
    double inkOpacity = 1,
  }) {
    final stored = term.appearance['text'];
    final Color base;
    if (followsWallpaper(term, Brightness.light, 'text') != null) {
      base = readableText(card, opacity, backdrop, tintedTextColor(card));
    } else if (stored == 'tinted') {
      base = tintedTextColor(card);
    } else {
      base = parseHexColor(stored) ?? TextTone.of(stored).color ?? Colors.white;
    }
    return base.withValues(alpha: base.a * inkOpacity);
  }

  /// 当前存的单色（课程块或文字）；跟随壁纸、按课程配色、同色深字时为空。
  Color? storedColor(String key) {
    if (followsWallpaper(term, Brightness.light, key) != null) return null;
    final stored = term.appearance[key];
    if (key == 'color') return courseColorSetting(term.appearance);
    if (stored == 'tinted') return null;
    return parseHexColor(stored) ?? TextTone.of(stored).color ?? Colors.white;
  }

  String selectedValue(String key, List<Swatch> all) {
    if (customOpen.contains(key)) return 'custom';
    if (followsWallpaper(term, Brightness.light, key) != null) {
      return wallpaperChoice;
    }
    final fixed = storedColor(key);
    if (fixed == null) return key == 'color' ? 'theme' : 'tinted';
    return all
            .where((o) => !o.custom && o.color?.toARGB32() == fixed.toARGB32())
            .firstOrNull
            ?.value ??
        'custom';
  }

  /// 自定义色：有草稿用草稿，否则从已存的单色反推。
  (double, double) draft(String key) {
    if (drafts[key] case final d?) return d;
    final fixed = storedColor(key);
    if (fixed == null) return key == 'color' ? (250.0, .8) : (250.0, .3);
    final o = toOklch(fixed);
    return (o.h, o.l.clamp(HueLightStrips.minLight, HueLightStrips.maxLight));
  }

  Color draftColor(String key) {
    final (h, l) = draft(key);
    return fromOklch(l, key == 'color' ? _blockChroma : _textChroma, h);
  }

  void choose(String key, Swatch s) {
    commit?.cancel();
    commit = null;
    setState(() {
      if (s.custom) {
        customOpen.add(key);
      } else {
        customOpen.remove(key);
      }
    });
    final value = s.custom ? hexColor(draftColor(key)) : s.value;
    edit((a) => a[key] = value);
  }

  /// 拖色条：界面立刻跟手，课表每 120ms 存一次，松手再存最后一下。
  void dragCustom(String key, double hue, double light) {
    setState(() => drafts[key] = (hue, light));
    commit ??= Timer(const Duration(milliseconds: 120), () {
      commit = null;
      if (mounted) edit((a) => a[key] = hexColor(draftColor(key)));
    });
  }

  void endCustom(String key) {
    commit?.cancel();
    commit = null;
    edit((a) => a[key] = hexColor(draftColor(key)));
  }

  /// 展开区里的小预览：缩小的真课表，同一张壁纸和遮罩，只截本周课最集中的
  /// 几节（课表页那边挑），节次栏、星期表头和课程块跟课表页一模一样。
  /// 这张课表还没有课时退回示例课程排的三天。
  Widget inlinePreview(BuildContext context, String key, double width) {
    if (term.blocks.isEmpty) return samplePreview(context, width);
    final screen = MediaQuery.sizeOf(context).width;
    final scale = width / screen;
    final slot =
        (term.appearance['height'] as num?)?.toDouble() ?? defaultSlotHeight;
    final header = weekHeaderHeight(context);
    // 一般截 4 节，行高调得很大时少截几节，预览不超过约 330 逻辑像素高。
    final rows = ((330 / scale - header) / slot).floor().clamp(2, 4);
    final height = header + rows * slot;
    final controller = inlinePages.putIfAbsent(
      key,
      () => PageController(initialPage: pages.initialPage),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: width,
        height: height * scale,
        child: FittedBox(
          fit: BoxFit.fitWidth,
          alignment: Alignment.topCenter,
          clipBehavior: Clip.hardEdge,
          child: SizedBox(
            width: screen,
            height: height,
            child: IgnorePointer(
              child: MediaQuery.removePadding(
                context: context,
                removeTop: true,
                removeBottom: true,
                child: ScheduleBackdrop(
                  store: store,
                  term: term,
                  mask: mask,
                  blur: blur,
                  child: widget.timetable(
                    controller,
                    opacity,
                    textOpacity: textOpacity,
                    rows: rows,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 没有课时的小预览：用示例课程排出三天，块色、字色和透明度都按当前设置。
  Widget samplePreview(BuildContext context, double width) {
    final tint = WallpaperTint.of(term, Brightness.light);
    final backdrop = backdropColor(tint);
    final blockOpacity =
        opacity ?? (term.appearance['opacity'] as num?)?.toDouble() ?? .55;
    final inkOpacity =
        textOpacity ??
        (term.appearance['textOpacity'] as num?)?.toDouble() ??
        1;
    final colors = sampleBlocks();
    final names = <String>[];
    final rooms = <String>[];
    for (final c in term.courses) {
      if (names.length == 5) break;
      if (c.name.trim().isEmpty || names.contains(c.name)) continue;
      names.add(c.name);
      rooms.add(
        c.meetings
            .map((m) => m.room?.trim() ?? '')
            .firstWhere((r) => r.isNotEmpty, orElse: () => ''),
      );
    }
    const fallback = ['高等数学', '大学英语', '线性代数', '大学物理', '程序设计'];
    while (names.length < 5) {
      names.add(fallback[names.length]);
      rooms.add('');
    }
    // 三天、每天的课：(列, 起始行, 占几行)，行高 1 = 一节课。
    const layout = [
      (0, 0, 2),
      (0, 2.3, 2),
      (1, .6, 2),
      (2, 0, 1.6),
      (2, 1.9, 2),
    ];
    const height = 150.0, top = 24.0, gap = 6.0, row = 28.0;
    final col = (width - gap * 4) / 3;
    final days = ['周一', '周二', '周三'];
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: width,
        height: height,
        child: MediaQuery.removePadding(
          context: context,
          removeTop: true,
          removeBottom: true,
          child: ScheduleBackdrop(
            store: store,
            term: term,
            mask: mask,
            blur: blur,
            child: Stack(
              children: [
                for (var d = 0; d < 3; d++)
                  Positioned(
                    left: gap + d * (col + gap),
                    top: 5,
                    width: col,
                    child: Text(
                      days[d],
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: .75),
                      ),
                    ),
                  ),
                for (var i = 0; i < 5; i++)
                  () {
                    final (d, y, h) = layout[i];
                    final card = colors[i % colors.length];
                    final fg = textOn(
                      card,
                      blockOpacity,
                      backdrop,
                      inkOpacity: inkOpacity,
                    );
                    return AnimatedPositioned(
                      duration: const Duration(milliseconds: 260),
                      curve: Curves.easeOutCubic,
                      left: gap + d * (col + gap),
                      top: top + y * row,
                      width: col,
                      height: h * row,
                      child: TweenAnimationBuilder<Color?>(
                        tween: ColorTween(
                          end: card.withValues(alpha: blockOpacity),
                        ),
                        duration: const Duration(milliseconds: 260),
                        curve: Curves.easeOutCubic,
                        builder: (context, bg, _) => DecoratedBox(
                          decoration: BoxDecoration(
                            color: bg,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(6, 5, 6, 4),
                            child: AnimatedDefaultTextStyle(
                              duration: const Duration(milliseconds: 260),
                              style: TextStyle(
                                color: fg,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                height: 1.2,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    names[i],
                                    maxLines: h >= 2 ? 2 : 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  if (rooms[i].isNotEmpty && h >= 1.9)
                                    Text(
                                      rooms[i],
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  }(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 一行颜色的展开内容：小预览、色块，选了自定义时再长出色相和明暗两条。
  Widget colorPanel(
    BuildContext context, {
    required String key,
    required List<Swatch> lead,
    required List<Swatch> presets,
    Set<String> warn = const {},
  }) {
    final custom = Swatch(
      value: 'custom',
      name: '自定义颜色',
      custom: true,
      color: customOpen.contains(key) || drafts.containsKey(key)
          ? draftColor(key)
          : null,
    );
    final all = [...lead, ...presets, custom];
    final selected = selectedValue(key, all);
    final (hue, light) = draft(key);
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth - 28;
        return Padding(
          padding: const EdgeInsets.fromLTRB(14, 2, 14, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              inlinePreview(context, key, width),
              const SizedBox(height: 16),
              SwatchGrid(
                lead: lead,
                presets: [...presets, custom],
                selected: selected,
                warn: warn,
                onPick: (s) => choose(key, s),
              ),
              SpringReveal(
                open: selected == 'custom',
                child: Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: HueLightStrips(
                    hue: hue,
                    light: light,
                    chroma: key == 'color' ? _blockChroma : _textChroma,
                    onChanged: (h, l) => dragCustom(key, h, l),
                    onEnd: () => endCustom(key),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  void toggle(String key) => setState(() => open = open == key ? null : key);

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context), scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final a = term.appearance;
        double value(String key, double fallback) =>
            (a[key] as num?)?.toDouble() ?? fallback;
        final image = a['image'] as String?;
        final tint = WallpaperTint.of(term, Theme.of(context).brightness);
        final selected = a['background'] == '图片' && image != null
            ? '图片'
            : scheduleBackgrounds.containsKey(a['background'])
            ? a['background'] as String
            : '默认';
        final blocks = sampleBlocks();
        final backdrop = backdropColor(tint);
        final blockOpacity = opacity ?? value('opacity', .55);
        final inkOpacity = textOpacity ?? value('textOpacity', 1);
        Color blend(Color c) =>
            Color.alphaBlend(c.withValues(alpha: blockOpacity), backdrop);
        final size = MediaQuery.sizeOf(context);
        final width = size.width - 32;
        return Scaffold(
          backgroundColor: ios.page,
          appBar: const IosSettingsBar('课表外观', actions: []),
          body: ListView(
            padding: EdgeInsets.only(
              bottom: MediaQuery.paddingOf(context).bottom + 24,
            ),
            children: [
              const IosHeader('实时预览'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: SizedBox(
                    width: width,
                    height: width * .95,
                    // 按整屏尺寸排版后整体缩小、只露上半部分，背景图取景和课表页一致。
                    child: FittedBox(
                      fit: BoxFit.fitWidth,
                      alignment: Alignment.topCenter,
                      clipBehavior: Clip.hardEdge,
                      child: SizedBox(
                        width: size.width,
                        height: size.height,
                        child: IgnorePointer(
                          child: MediaQuery.removePadding(
                            context: context,
                            removeTop: true,
                            removeBottom: true,
                            child: ScheduleBackdrop(
                              store: store,
                              term: term,
                              mask: mask,
                              blur: blur,
                              child: widget.timetable(
                                pages,
                                opacity,
                                textOpacity: textOpacity,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              IosGroup(
                header: '背景',
                footer: image == null
                    ? dark
                          ? '深色模式下纯色背景不生效，图片会压暗后显示。'
                          : '图片会复制到咕嘎自己的目录，不依赖相册里的原图。'
                    : '遮罩和模糊同时作用于今天页和课表。课程块和文字默认跟随壁纸取色，也可以在下面手动指定。',
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 14, 6, 12),
                    child: Row(
                      children: [
                        _Choice(
                          label: '图片',
                          selected: selected == '图片',
                          onTap: image == null
                              ? () => widget.guard(pickImage)
                              : () => edit((a) => a['background'] = '图片'),
                          child: image == null
                              ? Icon(
                                  Icons.add_photo_alternate_rounded,
                                  color: ios.secondary,
                                  size: 20,
                                )
                              : Image.file(
                                  File('${backgroundDir(store).path}/$image'),
                                  fit: BoxFit.cover,
                                  cacheWidth: 120,
                                  errorBuilder: (_, _, _) =>
                                      const SizedBox.shrink(),
                                ),
                        ),
                        _Choice(
                          label: '默认',
                          selected: selected == '默认',
                          color: Theme.of(context).brightness == Brightness.dark
                              ? Theme.of(context).scaffoldBackgroundColor
                              : _todayCanvas,
                          onTap: () => edit((a) => a.remove('background')),
                        ),
                        for (final e in scheduleBackgrounds.entries)
                          _Choice(
                            label: e.key,
                            selected: selected == e.key,
                            color: e.value,
                            onTap: () => edit((a) => a['background'] = e.key),
                          ),
                      ],
                    ),
                  ),
                  ...[
                    IosRow(
                      icon: Icons.photo_rounded,
                      tint: const Color(0xFF30C15B),
                      title: image == null ? '从相册选择图片' : '更换图片',
                      chevron: true,
                      onTap: () => widget.guard(pickImage),
                    ),
                    if (image != null)
                      IosRow(
                        key: const ValueKey('guga-wallpaper-adjust'),
                        icon: Icons.crop_rounded,
                        tint: const Color(0xFFFF9F0A),
                        title: '调整位置',
                        value: () {
                          final crop = WallpaperCrop.of(a['crop']);
                          return crop.zoom > 1.01
                              ? '放大 ${crop.zoom.toStringAsFixed(1)}×'
                              : '铺满';
                        }(),
                        chevron: true,
                        onTap: () => widget.guard(adjustImage),
                      ),
                    if (tint != null)
                      IosRow(
                        key: const ValueKey('guga-wallpaper-palette'),
                        title: '壁纸取色',
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final c in tint.swatches)
                              Padding(
                                padding: const EdgeInsets.only(left: 6),
                                child: _Dot(color: c, size: 20),
                              ),
                          ],
                        ),
                      ),
                    if (image != null) ...[
                      IosSliderRow(
                        title: '图片遮罩',
                        value:
                            tint?.mask ??
                            value(
                              dark ? 'darkMask' : 'mask',
                              dark ? defaultDarkMask : defaultMask,
                            ),
                        min: 0,
                        max: .8,
                        divisions: 16,
                        label: (v) => '${(v * 100).round()}%',
                        onChanged: (v) => setState(() => mask = v),
                        onChangeEnd: (v) async {
                          await edit((a) => a[dark ? 'darkMask' : 'mask'] = v);
                          if (mounted) setState(() => mask = null);
                        },
                      ),
                      IosSliderRow(
                        key: const ValueKey('guga-wallpaper-blur'),
                        title: '背景模糊',
                        value: value('blur', 0),
                        min: 0,
                        max: 1,
                        divisions: 20,
                        label: (v) => v == 0 ? '关' : '${(v * 100).round()}',
                        onChanged: (v) => setState(() => blur = v),
                        onChangeEnd: (v) async {
                          await edit((a) {
                            if (v == 0) {
                              a.remove('blur');
                            } else {
                              a['blur'] = v;
                            }
                          });
                          if (mounted) setState(() => blur = null);
                        },
                      ),
                      IosRow(
                        title: '移除图片',
                        titleColor: scheme.error,
                        chevron: false,
                        onTap: removeImage,
                      ),
                    ],
                  ],
                ],
              ),
              IosGroup(
                header: '课程块',
                children: [
                  ExpandingRow(
                    key: const ValueKey('guga-appearance-color'),
                    title: '课程块颜色',
                    expanded: open == 'color',
                    onToggle: () => toggle('color'),
                    summary: _BlockDots(blocks),
                    child: colorPanel(
                      context,
                      key: 'color',
                      lead: [
                        if (tint != null)
                          Swatch(
                            value: wallpaperChoice,
                            name: '自动，跟随壁纸',
                            auto: true,
                            colors: tint
                                .harmonize(gugaCoursePalette)
                                .take(6)
                                .toList(),
                          ),
                        Swatch(
                          value: 'theme',
                          name: '默认多彩',
                          colors: gugaCoursePalette.take(6).toList(),
                        ),
                        if (tint != null)
                          for (final (i, c) in tint.swatches.indexed)
                            () {
                              final o = toOklch(c);
                              final color = fromOklch(
                                .8,
                                math.min(o.c, .11),
                                o.h,
                              );
                              return Swatch(
                                value: hexColor(color),
                                name: '取自壁纸 ${i + 1}',
                                color: color,
                              );
                            }(),
                      ],
                      presets: _blockPresets,
                    ),
                  ),
                  IosSliderRow(
                    title: '课程块透明度',
                    value: value('opacity', .55),
                    min: .1,
                    max: 1,
                    divisions: 18,
                    label: (v) => '${(v * 100).round()}%',
                    onChanged: (v) => setState(() => opacity = v),
                    onChangeEnd: (v) async {
                      await edit((a) => a['opacity'] = v);
                      if (mounted) setState(() => opacity = null);
                    },
                  ),
                  IosSliderRow(
                    title: '每节课高度',
                    value: value('height', defaultSlotHeight),
                    min: 55,
                    max: 120,
                    divisions: 65,
                    label: (v) => '${v.round()}',
                    onChangeEnd: (v) => edit((a) => a['height'] = v),
                  ),
                ],
              ),
              IosGroup(
                header: '文字',
                children: [
                  ExpandingRow(
                    key: const ValueKey('guga-appearance-text'),
                    title: '文字颜色',
                    expanded: open == 'text',
                    onToggle: () => toggle('text'),
                    summary: _TextChips(
                      cards: [for (final c in blocks.take(3)) blend(c)],
                      inks: [
                        for (final c in blocks.take(3))
                          textOn(
                            c,
                            blockOpacity,
                            backdrop,
                            inkOpacity: inkOpacity,
                          ),
                      ],
                    ),
                    child: colorPanel(
                      context,
                      key: 'text',
                      lead: [
                        if (tint != null)
                          Swatch(
                            value: wallpaperChoice,
                            name: '自动，每块挑最清楚的',
                            auto: true,
                            colors: [
                              for (final c in blocks)
                                readableText(
                                  c,
                                  blockOpacity,
                                  backdrop,
                                  tintedTextColor(c),
                                ),
                            ],
                          ),
                        Swatch(
                          value: 'tinted',
                          name: '同色深字',
                          colors: [for (final c in blocks) tintedTextColor(c)],
                        ),
                        if (tint != null)
                          for (final (i, c)
                              in tint.swatches.take(2).indexed) ...[
                            () {
                              final h = toOklch(c).h;
                              final color = fromOklch(.95, .035, h);
                              return Swatch(
                                value: hexColor(color),
                                name: '壁纸浅色 ${i + 1}',
                                color: color,
                              );
                            }(),
                            () {
                              final o = toOklch(c);
                              final color = fromOklch(
                                .3,
                                math.min(.08, o.c),
                                o.h,
                              );
                              return Swatch(
                                value: hexColor(color),
                                name: '壁纸深色 ${i + 1}',
                                color: color,
                              );
                            }(),
                          ],
                      ],
                      presets: _textPresets,
                    ),
                  ),
                  IosSliderRow(
                    title: '文字透明度',
                    value: value('textOpacity', 1),
                    min: .2,
                    max: 1,
                    divisions: 16,
                    label: (v) => '${(v * 100).round()}%',
                    onChanged: (v) => setState(() => textOpacity = v),
                    onChangeEnd: (v) async {
                      await edit((a) => a['textOpacity'] = v);
                      if (mounted) setState(() => textOpacity = null);
                    },
                  ),
                  IosSliderRow(
                    title: '课表字体大小',
                    value: value('font', 1),
                    min: .8,
                    max: 1.5,
                    divisions: 14,
                    label: (v) => '${(v * 100).round()}%',
                    onChangeEnd: (v) => edit((a) => a['font'] = v),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              IosGroup(
                children: [
                  IosRow(
                    title: '恢复显示默认值',
                    titleColor: scheme.primary,
                    chevron: false,
                    // 只还原颜色、字号和尺寸，背景图和取色结果保留。
                    onTap: () => edit((a) {
                      for (final k in const [
                        'font',
                        'height',
                        'text',
                        'textOpacity',
                        'color',
                        'opacity',
                        'mask',
                      ]) {
                        a.remove(k);
                      }
                    }),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 课表文字颜色。深色彩字压在各色课程块上会打架，彩色只留浅色系；
/// 旧版存的橙 / 蓝 / 绿 / 紫换成对应的浅色，「深色」即深灰。
/// [auto] 跟随壁纸，没有壁纸时按白色显示；没选过时有壁纸就跟随，没有就是白色。
enum TextTone {
  white('白色', '白色', null),
  auto('跟随壁纸（自动）', '跟随壁纸', null),
  tinted('同色深字', '同色深字', null),
  dark('深灰', '深灰', Color(0xFF1F2937)),
  cream('奶黄', '奶黄', Color(0xFFFFF1CC)),
  sky('浅蓝', '浅蓝', Color(0xFFD6E8FF)),
  mint('薄荷', '薄荷', Color(0xFFD3F5E3)),
  lilac('浅紫', '浅紫', Color(0xFFECE3FF));

  const TextTone(this.label, this.short, this.color);
  final String label, short;

  /// 固定字色；白色交给课表默认，同色深字和跟随壁纸由课表按每门课计算。
  final Color? color;

  static TextTone of(Object? stored) => switch (stored) {
    'orange' => cream,
    'blue' => sky,
    'green' => mint,
    'purple' => lilac,
    final String name =>
      values.where((t) => t.name == name).firstOrNull ?? white,
    _ => white,
  };

  Widget get dot => this == tinted
      ? const _Dot(
          gradient: SweepGradient(
            colors: [
              Color(0xFF1C3A6B),
              Color(0xFF6B3F00),
              Color(0xFF0B5A2A),
              Color(0xFF5A1E3B),
              Color(0xFF1C3A6B),
            ],
          ),
        )
      : _Dot(color: color ?? Colors.white);
}

/// 选项前的小圆点。
class _Dot extends StatelessWidget {
  const _Dot({this.color, this.gradient, this.size = 18});
  final Color? color;
  final Gradient? gradient;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: color,
      gradient: gradient,
      border: Border.all(color: const Color(0x26000000)),
    ),
  );
}

/// 课程块颜色行的摘要：前几门课的块色叠成一排小圆点。
class _BlockDots extends StatelessWidget {
  const _BlockDots(this.colors);
  final List<Color> colors;

  @override
  Widget build(BuildContext context) {
    final cell = IosColors.of(context).cell;
    return SizedBox(
      width: 14 + (colors.length - 1) * 10,
      height: 14,
      child: Stack(
        children: [
          for (final (i, c) in colors.indexed)
            Positioned(
              left: i * 10,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 240),
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: c,
                  border: Border.all(color: cell, width: 1.5),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 文字颜色行的摘要：几个小块，块色上写一个「A」。
class _TextChips extends StatelessWidget {
  const _TextChips({required this.cards, required this.inks});
  final List<Color> cards, inks;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (var i = 0; i < cards.length; i++)
        AnimatedContainer(
          duration: const Duration(milliseconds: 240),
          margin: const EdgeInsets.only(left: 3),
          width: 20,
          height: 16,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: cards[i],
            borderRadius: BorderRadius.circular(5),
          ),
          child: Text(
            'A',
            style: TextStyle(
              fontSize: 10.5,
              height: 1,
              fontWeight: FontWeight.w800,
              color: inks[i],
            ),
          ),
        ),
    ],
  );
}

/// 一个圆形选项：纯色或图片缩略图，选中时外圈描主色。
class _Choice extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.selected,
    required this.onTap,
    this.color,
    this.child,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color? color;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context),
        primary = Theme.of(context).colorScheme.primary;
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: IosPressable(
          pressedScale: .9,
          onTap: onTap,
          child: Column(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOut,
                width: 44,
                height: 44,
                padding: const EdgeInsets.all(2.5),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected ? primary : Colors.transparent,
                    width: 2,
                  ),
                ),
                child: Container(
                  clipBehavior: Clip.antiAlias,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: color ?? ios.page,
                    border: Border.all(color: ios.separator, width: .5),
                  ),
                  child: child == null ? null : SizedBox.expand(child: child),
                ),
              ),
              const SizedBox(height: 6),
              ExcludeSemantics(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.w600 : null,
                    color: selected ? primary : ios.secondary,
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
