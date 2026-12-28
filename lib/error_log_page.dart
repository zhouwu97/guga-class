import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart'
    show CupertinoAlertDialog, CupertinoDialogAction;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'app_info.dart';
import 'error_log.dart';
import 'features/ai/glass.dart' show AiGlass;
import 'glass/glass_bar.dart';
import 'glass/scene.dart';
import 'glass_dock.dart' show GugaDock, showDockToast;
import 'ios.dart';
import 'platform/watch_sync.dart' show watchCall;

String _two(int n) => '$n'.padLeft(2, '0');
String _minute(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';
String _second(DateTime t) => '${_minute(t)}:${_two(t.second)}';

/// 今天、昨天，更早的写日期，跨年再加年份。
String _day(DateTime t) {
  final now = DateTime.now();
  final past = DateTime.utc(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime.utc(t.year, t.month, t.day)).inDays;
  return switch (past) {
    0 => '今天',
    1 => '昨天',
    _ => '${t.year == now.year ? '' : '${t.year}年'}${t.month}月${t.day}日',
  };
}

int _total(Iterable<ErrorEntry> entries) =>
    entries.fold(0, (n, e) => n + e.count);

/// 一类错误的图标和颜色；没有错误时用绿色的对勾。
class _Look {
  const _Look(this.asset, this.icon, this.light, this.deep);
  final String asset;
  final IconData icon;
  final Color light, deep;

  static const ok = _Look(
    'ok',
    Icons.check_rounded,
    Color(0xFF6FE0B0),
    Color(0xFF12936A),
  );

  static _Look of(ErrorKind kind) => switch (kind) {
    ErrorKind.ai => const _Look(
      'ai',
      Icons.auto_awesome_rounded,
      Color(0xFF9B7BFF),
      Color(0xFF5B45E0),
    ),
    ErrorKind.app => const _Look(
      'app',
      Icons.bug_report_rounded,
      Color(0xFFFFB061),
      Color(0xFFEE6C1F),
    ),
    ErrorKind.watch => const _Look(
      'watch',
      Icons.watch_rounded,
      Color(0xFF4FD39A),
      Color(0xFF12936A),
    ),
    ErrorKind.update => const _Look(
      'update',
      Icons.download_rounded,
      Color(0xFF6CB6FF),
      Color(0xFF2067E8),
    ),
  };

  /// 文字用的颜色，深浅底上都看得清。
  Color ink(bool dark) => dark ? light : deep;
}

/// 这一页自己的底色和文字色，照设计稿 output/design/error-log/error-log-v3.svg。
class _Tone {
  const _Tone(this.dark);
  final bool dark;
  static _Tone of(BuildContext context) =>
      _Tone(Theme.of(context).brightness == Brightness.dark);

  Color get page => dark ? const Color(0xFF0E1014) : const Color(0xFFF4F6FD);
  Color get ink => dark ? const Color(0xFFF2F3F6) : const Color(0xFF17181C);
  Color get sub => dark ? const Color(0xFFA9ADB9) : const Color(0xFF5E6270);
  Color get faint => dark ? const Color(0xFF8A8F9D) : const Color(0xFF6F7382);
  Color get line => dark ? const Color(0x1AFFFFFF) : const Color(0x1F3C3C43);
  Color get card => dark ? const Color(0x94272B34) : const Color(0xA8FFFFFF);
  Color get edge => dark ? const Color(0x1AFFFFFF) : const Color(0xE6FFFFFF);
}

/// 半透明卡片：底色、亮边，加一层只落在外侧的影子。影子要是透过卡片，会把底色压灰。
class _Card extends Decoration {
  const _Card(
    this.tone, {
    required this.radius,
    this.color,
    this.edge,
    this.lift = 1,
  });
  final _Tone tone;
  final double radius, lift;
  final Color? color, edge;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) => _CardPainter(this);

  @override
  bool operator ==(Object other) =>
      other is _Card &&
      other.tone.dark == tone.dark &&
      other.radius == radius &&
      other.color == color &&
      other.edge == edge &&
      other.lift == lift;

  @override
  int get hashCode => Object.hash(tone.dark, radius, color, edge, lift);
}

class _CardPainter extends BoxPainter {
  _CardPainter(this.card);
  final _Card card;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final rect = offset & configuration.size!;
    final shape = RRect.fromRectAndRadius(rect, Radius.circular(card.radius));
    canvas
      ..save()
      ..clipPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(rect.inflate(48))
          ..addRRect(shape),
      )
      ..drawRRect(
        shape.shift(const Offset(0, 10)),
        Paint()
          ..color = const Color(
            0xFF0B1437,
          ).withValues(alpha: (card.tone.dark ? .5 : .12) * card.lift)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14),
      )
      ..restore();
    if (card.color case final color?) {
      canvas.drawRRect(shape, Paint()..color = color);
    }
    if (card.edge case final edge?) {
      canvas.drawRRect(
        shape.deflate(.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..color = edge,
      );
    }
  }
}

/// 开发者模式里的「错误日志」：最近一次放大，其余按时间线排，底栏按类别筛选，点开看详情。
class ErrorLogPage extends StatefulWidget {
  const ErrorLogPage({super.key});

  @override
  State<ErrorLogPage> createState() => _ErrorLogPageState();
}

class _ErrorLogPageState extends State<ErrorLogPage> {
  final log = ErrorLog.instance;
  final scroll = ScrollController();
  ErrorKind? kind;

  @override
  void initState() {
    super.initState();
    // 安卓在后台同步手表，失败先由原生记着，读一次状态就补进日志。
    unawaited(watchCall<Object>('watchState').then((_) {}, onError: (_) {}));
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void _filter(int i) {
    final next = i == 0 ? null : ErrorKind.values[i - 1];
    if (next == kind) return;
    if (scroll.hasClients) scroll.jumpTo(0);
    setState(() => kind = next);
  }

  Future<void> _menu(double top, double right) async {
    final action = await showIosOverlay<String>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭菜单',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 220),
      transitionBuilder: (_, a, _, child) => ScaleTransition(
        scale: Tween(
          begin: .8,
          end: 1.0,
        ).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
        alignment: Alignment.topRight,
        child: child,
      ),
      pageBuilder: (context, a, _) => Align(
        alignment: Alignment.topRight,
        child: Padding(
          padding: EdgeInsets.only(top: top, right: right),
          child: _Menu(reveal: a),
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'copy') {
      await _copy(log.entries);
      if (mounted) showDockToast(context, '已复制 ${log.entries.length} 条');
    } else if (action == 'clear' &&
        await _ask(context, '清空错误日志', '所有类别的记录都会删除，不能恢复。', '清空')) {
      log.clear();
      if (mounted) setState(() => kind = null);
    }
  }

  void _open(ErrorEntry entry) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    elevation: 0,
    backgroundColor: Colors.transparent,
    barrierColor: const Color(0xFF0B1437).withValues(alpha: .14),
    sheetAnimationStyle: iosSheetAnimation,
    builder: (_) => _Detail(entry),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: log,
    builder: (context, _) {
      final tone = _Tone.of(context), view = MediaQuery.viewPaddingOf(context);
      final entries = [
        for (final e in log.entries)
          if (kind == null || e.kind == kind) e,
      ];
      final latest = entries.firstOrNull;
      final look = latest == null ? _Look.ok : _Look.of(latest.kind);
      // 宽屏时内容居中，不拉成一整条。
      final side = math.max(16.0, (MediaQuery.sizeOf(context).width - 620) / 2);
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: tone.dark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
        child: Scaffold(
          backgroundColor: tone.page,
          body: LiquidGlassScene(
            background: Stack(
              fit: StackFit.expand,
              children: [
                _Aurora(look.light),
                if (latest == null)
                  _Empty(kind)
                else
                  _entries(entries, side, view),
              ],
            ),
            overlay: Stack(
              fit: StackFit.expand,
              children: [
                if (latest != null) _topBar(view.top, look.light),
                Positioned(
                  top: view.top + 8,
                  left: side,
                  child: _RoundButton(
                    Icons.arrow_back_ios_new_rounded,
                    '返回',
                    20,
                    () => Navigator.maybePop(context),
                  ),
                ),
                if (log.entries.isNotEmpty) ...[
                  Positioned(
                    top: view.top + 8,
                    right: side,
                    child: _RoundButton(
                      Icons.more_horiz_rounded,
                      '更多',
                      24,
                      () => _menu(view.top + 8, side),
                    ),
                  ),
                  if (latest != null) _bottomFade(tone, view.bottom),
                  Positioned(
                    left: side,
                    right: side,
                    bottom: view.bottom + 12,
                    height: GugaDock.height,
                    child: _dock(entries),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _entries(List<ErrorEntry> entries, double side, EdgeInsets view) {
    final latest = entries.first;
    final days = <String, List<ErrorEntry>>{};
    for (final e in entries.skip(1)) {
      (days[_day(e.at)] ??= []).add(e);
    }
    final today = _total(entries.where((e) => _day(e.at) == '今天'));
    return CustomScrollView(
      controller: scroll,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(side, view.top + 74, side, 0),
          sliver: SliverToBoxAdapter(
            child: _Latest(
              latest,
              caption: today == 0 ? '今天没有新错误' : '今天 $today 次没成功',
              onTap: () => _open(latest),
            ),
          ),
        ),
        for (final MapEntry(key: day, value: items) in days.entries) ...[
          SliverPadding(
            padding: EdgeInsets.fromLTRB(side + 8, 24, side + 8, 10),
            sliver: SliverToBoxAdapter(
              child: _DayTitle(
                day,
                '${day == _day(latest.at) ? '还有 ' : ''}${_total(items)} 次',
              ),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: side),
            sliver: _timeline(items),
          ),
        ],
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            side + 8,
            20,
            side + 8,
            view.bottom + 12 + GugaDock.height + 28,
          ),
          sliver: SliverToBoxAdapter(
            child: Text(
              '只存在本机，不会自动上传，最多留最近 ${ErrorLog.limit} 条。',
              style: TextStyle(fontSize: 13, color: _Tone.of(context).faint),
            ),
          ),
        ),
      ],
    );
  }

  Widget _timeline(List<ErrorEntry> items) {
    final tone = _Tone.of(context);
    return DecoratedSliver(
      decoration: _Card(
        tone,
        radius: 28,
        color: tone.card,
        edge: tone.edge,
        lift: .5,
      ),
      sliver: SliverPadding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        sliver: SliverList.builder(
          itemCount: items.length,
          itemBuilder: (_, i) => _Row(
            items[i],
            first: i == 0,
            last: i == items.length - 1,
            onTap: () => _open(items[i]),
          ),
        ),
      ),
    );
  }

  /// 内容滚到顶部时先变模糊、再化进底色里，没有一条硬边；大标题滚走后换成小标题。
  Widget _topBar(double inset, Color accent) => Positioned(
    top: 0,
    left: 0,
    right: 0,
    height: inset + 78,
    child: IgnorePointer(
      child: ListenableBuilder(
        listenable: scroll,
        builder: (context, _) {
          final offset = scroll.hasClients ? scroll.offset : 0.0;
          final t = (offset / 48).clamp(0.0, 1.0);
          final title = ((offset - 76) / 36).clamp(0.0, 1.0);
          if (t == 0) return const SizedBox.shrink();
          return Stack(
            fit: StackFit.expand,
            children: [
              for (final (cut, sigma) in const [(0.0, 3.0), (22.0, 9.0)])
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  bottom: cut,
                  child: ClipRect(
                    child: BackdropFilter(
                      filter: ui.ImageFilter.blur(
                        sigmaX: sigma * t,
                        sigmaY: sigma * t,
                      ),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              Opacity(
                opacity: t,
                child: ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (rect) => const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0, .5, 1],
                    colors: [
                      Color(0xF0000000),
                      Color(0xB8000000),
                      Color(0x00000000),
                    ],
                  ).createShader(rect),
                  child: ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.topCenter,
                      maxHeight: MediaQuery.sizeOf(context).height,
                      child: _Aurora(accent),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: inset + 8,
                left: 72,
                right: 72,
                height: 44,
                child: Center(
                  child: Opacity(
                    opacity: title,
                    child: Text(
                      '错误日志',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: _Tone.of(context).ink,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );

  Widget _bottomFade(_Tone tone, double inset) => Positioned(
    left: 0,
    right: 0,
    bottom: 0,
    height: inset + 116,
    child: IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              tone.page.withValues(alpha: 0),
              tone.page.withValues(alpha: .97),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _dock(List<ErrorEntry> entries) => Row(
    children: [
      Expanded(
        child: Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 340),
            child: GlassBar(
              selected: kind == null ? 0 : kind!.index + 1,
              iconSize: 23,
              onTap: _filter,
              items: [
                const GlassItem(
                  Icons.apps_rounded,
                  '全部',
                  key: ValueKey('guga-log-all'),
                ),
                for (final k in ErrorKind.values)
                  GlassItem(
                    _Look.of(k).icon,
                    k.label,
                    key: ValueKey('guga-log-${k.name}'),
                  ),
              ],
            ),
          ),
        ),
      ),
      if (entries.isNotEmpty) ...[
        const SizedBox(width: 10),
        SizedBox(
          width: GugaDock.height,
          child: Builder(
            builder: (context) => GlassBar(
              alwaysAccent: true,
              iconSize: 25,
              onTap: (_) => unawaited(_share(context, entries)),
              items: const [
                GlassItem(
                  Icons.ios_share_rounded,
                  '',
                  key: ValueKey('guga-log-share'),
                  semanticLabel: '分享',
                ),
              ],
            ),
          ),
        ),
      ],
    ],
  );
}

String _full(ErrorEntry e) => [
  '${e.at.year}-${_two(e.at.month)}-${_two(e.at.day)} ${_second(e.at)}'
      ' · ${e.kind.label}${e.count > 1 ? ' · 共 ${e.count} 次' : ''}'
      '${e.version.isEmpty || e.version == ErrorLog.version ? '' : ' · ${e.version}'}',
  '${e.title}：${e.message}',
  if (e.detail.isNotEmpty) e.detail,
].join('\n');

/// 发给开发者时要有版本和系统，否则看不出是哪一版的问题。
String _report(List<ErrorEntry> entries) => [
  '$appName ${ErrorLog.version}'
      ' · ${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
  for (final e in entries) _full(e),
].join('\n\n');

Future<void> _copy(List<ErrorEntry> entries) =>
    Clipboard.setData(ClipboardData(text: _report(entries)));

Future<bool> _ask(
  BuildContext context,
  String title,
  String message,
  String action,
) async =>
    await showIosDialog<bool>(
      context: context,
      builder: (context) => CupertinoAlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          CupertinoDialogAction(
            isDestructiveAction: action == '清空',
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

/// [context] 是分享按钮的位置，iPad 的分享面板从那里弹出。
Future<void> _share(BuildContext context, List<ErrorEntry> entries) async {
  final ok = await _ask(
    context,
    '分享错误日志',
    '不含密钥、聊天内容和图片，但改课表失败的原因里可能有课程名、考试名或计划内容。',
    '分享',
  );
  if (!ok || !context.mounted) return;
  final now = DateTime.now();
  final box = context.findRenderObject()! as RenderBox;
  await Share.shareXFiles(
    [XFile.fromData(utf8.encode(_report(entries)), mimeType: 'text/plain')],
    fileNameOverrides: [
      'guga-log-${now.year}${_two(now.month)}${_two(now.day)}.txt',
    ],
    sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
  );
}

/// 固定不动的彩色底：几团很柔的光，右上那团跟着最近一次错误的类别变色。
class _Aurora extends StatelessWidget {
  const _Aurora(this.accent);
  final Color accent;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<Color?>(
    tween: ColorTween(end: accent),
    duration: const Duration(milliseconds: 420),
    curve: Curves.easeOut,
    builder: (context, color, _) => RepaintBoundary(
      child: CustomPaint(
        painter: _AuroraPainter(color ?? accent, _Tone.of(context)),
        child: const SizedBox.expand(),
      ),
    ),
  );
}

class _AuroraPainter extends CustomPainter {
  const _AuroraPainter(this.accent, this.tone);
  final Color accent;
  final _Tone tone;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = tone.page);
    final strength = tone.dark ? .34 : .26;
    for (final (x, y, r, color) in [
      (.82, .18, 130.0, accent),
      (.23, .07, 110.0, const Color(0xFF6CB6FF)),
      (.15, .50, 120.0, const Color(0xFF8FD6FF)),
      (.90, .66, 140.0, const Color(0xFFB79CFF)),
      (.31, .95, 130.0, const Color(0xFF7FB4FF)),
      (.85, .98, 90.0, const Color(0xFFFFB48A)),
    ]) {
      final center = Offset(size.width * x, size.height * y);
      final reach = r * 1.9;
      canvas.drawCircle(
        center,
        reach,
        Paint()
          ..shader = ui.Gradient.radial(
            center,
            reach,
            [
              for (final a in const [1.0, .82, .46, .16, 0.0])
                color.withValues(alpha: a * strength),
            ],
            const [0, .25, .5, .75, 1],
          ),
      );
    }
  }

  @override
  bool shouldRepaint(_AuroraPainter old) =>
      old.accent != accent || old.tone.dark != tone.dark;
}

class _RoundButton extends StatelessWidget {
  const _RoundButton(this.icon, this.label, this.size, this.onTap);
  final IconData icon;
  final String label;
  final double size;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 44,
    child: GlassBar(
      iconSize: size,
      onTap: (_) => onTap(),
      items: [
        GlassItem(
          icon,
          '',
          key: ValueKey('guga-log-$label'),
          semanticLabel: label,
        ),
      ],
    ),
  );
}

/// GPT 画的玻璃图标，下面垫一层同色柔影。
class _Badge extends StatelessWidget {
  const _Badge(this.look, this.size);
  final _Look look;
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _BadgeShadow(look.deep),
    child: Image.asset(
      'assets/error_log/${look.asset}.webp',
      width: size,
      height: size,
      filterQuality: FilterQuality.medium,
      excludeFromSemantics: true,
    ),
  );
}

class _BadgeShadow extends CustomPainter {
  const _BadgeShadow(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawOval(
    Rect.fromCenter(
      center: Offset(size.width / 2, size.height * .94),
      width: size.width * .68,
      height: size.height * .22,
    ),
    Paint()
      ..color = color.withValues(alpha: .34)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, size.width * .09),
  );

  @override
  bool shouldRepaint(_BadgeShadow old) => old.color != color;
}

/// 大标题和最近一次错误。图标上半截立在卡片外面，下半截沉到毛玻璃后面。
class _Latest extends StatelessWidget {
  const _Latest(this.entry, {required this.caption, required this.onTap});
  final ErrorEntry entry;
  final String caption;
  final VoidCallback onTap;

  static const _radius = 30.0, _badge = 124.0;

  /// 图标露在卡片上方的高度。
  static const _above = 92.0;

  @override
  Widget build(BuildContext context) {
    final tone = _Tone.of(context), look = _Look.of(entry.kind);
    final color = look.ink(tone.dark);
    final badge = Transform.rotate(angle: .1, child: _Badge(look, _badge));
    final day = _day(entry.at);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 8, right: _badge),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                caption,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
              const SizedBox(height: 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '错误日志',
                  style: TextStyle(
                    fontSize: 34,
                    height: 1.25,
                    fontWeight: FontWeight.w700,
                    letterSpacing: .5,
                    color: tone.ink,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 30),
        Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              right: -60,
              top: -104,
              child: _Glow(look.light.withValues(alpha: tone.dark ? .55 : .38)),
            ),
            Positioned(
              right: 4,
              top: -_above,
              child: ClipRect(clipper: const _Above(_above), child: badge),
            ),
            DecoratedBox(
              decoration: _Card(tone, radius: _radius),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(_radius),
                child: Stack(
                  children: [
                    // 玻璃后面的图标是模糊的一份；底色本身很柔，不用再取样模糊。
                    Positioned(
                      right: 4,
                      top: -_above,
                      child: ImageFiltered(
                        imageFilter: ui.ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                        child: badge,
                      ),
                    ),
                    Positioned.fill(
                      child: ColoredBox(
                        color: tone.dark
                            ? const Color(0x6B23272F)
                            : const Color(0x75FFFFFF),
                      ),
                    ),
                    Positioned.fill(
                      child: CustomPaint(painter: _Rim(_radius, tone.dark)),
                    ),
                    _Press(onTap: onTap, child: _text(tone, color, day)),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _text(_Tone tone, Color color, String day) => Padding(
    padding: const EdgeInsets.fromLTRB(18, 20, 18, 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _Tag(
              '最近一次 · ${day == '今天' ? '' : '$day '}${_minute(entry.at)}',
              color,
            ),
            if (entry.count > 1) _Tag('${entry.count} 次', color),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          entry.title,
          style: TextStyle(
            fontSize: 25,
            height: 1.25,
            fontWeight: FontWeight.w700,
            color: tone.ink,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          entry.message,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 15, height: 1.46, color: tone.sub),
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '查看详情',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
            Icon(Icons.chevron_right_rounded, size: 20, color: color),
          ],
        ),
      ],
    ),
  );
}

/// 只留卡片上沿以上的部分，两侧和顶部不裁，旋转后的边角才完整。
class _Above extends CustomClipper<Rect> {
  const _Above(this.height);
  final double height;
  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(-20, -20, size.width + 20, height + .5);
  @override
  bool shouldReclip(_Above old) => old.height != height;
}

class _Glow extends StatelessWidget {
  const _Glow(this.color);
  final Color color;
  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Container(
      width: 300,
      height: 300,
      decoration: BoxDecoration(
        gradient: RadialGradient(
          colors: [
            for (final a in const [1.0, .7, .25, 0.0])
              color.withValues(alpha: color.a * a),
          ],
          stops: const [0, .35, .7, 1],
        ),
      ),
    ),
  );
}

/// 玻璃边缘：左上迎光最亮，中段几乎没有，右下再亮起一点。
class _Rim extends CustomPainter {
  const _Rim(this.radius, this.dark);
  final double radius;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect.deflate(.6), Radius.circular(radius - .6)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          stops: const [0, .45, 1],
          colors: [
            for (final a in dark ? const [.42, .08, .16] : const [.95, .3, .6])
              Colors.white.withValues(alpha: a),
          ],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_Rim old) => old.radius != radius || old.dark != dark;
}

class _Tag extends StatelessWidget {
  const _Tag(this.text, this.color);
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: ShapeDecoration(
      color: color.withValues(alpha: .14),
      shape: const StadiumBorder(),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3.5),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          height: 1.35,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    ),
  );
}

class _DayTitle extends StatelessWidget {
  const _DayTitle(this.day, this.count);
  final String day, count;

  @override
  Widget build(BuildContext context) {
    final tone = _Tone.of(context);
    return Text.rich(
      TextSpan(
        text: day,
        style: TextStyle(
          fontSize: 21,
          fontWeight: FontWeight.w700,
          color: tone.ink,
        ),
        children: [
          TextSpan(
            text: '  $count',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w400,
              color: tone.faint,
            ),
          ),
        ],
      ),
    );
  }
}

/// 按下时轻轻压暗，松手淡出。
class _Press extends StatefulWidget {
  const _Press({required this.onTap, required this.child});
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_Press> createState() => _PressState();
}

class _PressState extends State<_Press> {
  bool down = false;
  void set(bool value) => setState(() => down = value);

  @override
  Widget build(BuildContext context) {
    final dark = _Tone.of(context).dark;
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => set(true),
        onTapUp: (_) => set(false),
        onTapCancel: () => set(false),
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: Duration(milliseconds: down ? 60 : 260),
          color: (dark ? Colors.white : const Color(0xFF0B1437)).withValues(
            alpha: down ? .06 : 0,
          ),
          width: double.infinity,
          child: widget.child,
        ),
      ),
    );
  }
}

/// 时间线上的一条：左边时间，中间彩色圆点，右边标题和原因。
class _Row extends StatelessWidget {
  const _Row(
    this.entry, {
    required this.first,
    required this.last,
    required this.onTap,
  });
  final ErrorEntry entry;
  final bool first, last;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tone = _Tone.of(context), look = _Look.of(entry.kind);
    const corner = Radius.circular(24);
    return ClipRRect(
      borderRadius: BorderRadius.vertical(
        top: first ? corner : Radius.zero,
        bottom: last ? corner : Radius.zero,
      ),
      child: _Press(
        onTap: onTap,
        child: CustomPaint(
          painter: _Dot(look, tone, first: first, last: last),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 15, 14, 11),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 44,
                  height: 22,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _minute(entry.at),
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: tone.ink,
                        fontFeatures: const [ui.FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 36),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.title,
                        style: TextStyle(
                          fontSize: 16.5,
                          height: 1.35,
                          fontWeight: FontWeight.w600,
                          color: tone.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        entry.message,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.4,
                          color: tone.sub,
                        ),
                      ),
                    ],
                  ),
                ),
                if (entry.count > 1) ...[
                  const SizedBox(width: 8),
                  _Tag('${entry.count} 次', look.ink(tone.dark)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Dot extends CustomPainter {
  const _Dot(this.look, this.tone, {required this.first, required this.last});
  final _Look look;
  final _Tone tone;
  final bool first, last;

  static const _x = 75.0, _y = 26.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (!(first && last)) {
      canvas.drawLine(
        Offset(_x, first ? _y : 0),
        Offset(_x, last ? _y : size.height),
        Paint()
          ..color = tone.line
          ..strokeWidth = 2,
      );
    }
    if (!last) {
      canvas.drawLine(
        Offset(96, size.height),
        Offset(size.width - 16, size.height),
        Paint()
          ..color = tone.line
          ..strokeWidth = .5,
      );
    }
    const center = Offset(_x, _y);
    canvas
      ..drawCircle(
        center,
        10,
        Paint()..color = look.deep.withValues(alpha: .15),
      )
      ..drawCircle(
        center,
        5.5,
        Paint()
          ..shader = ui.Gradient.linear(
            center - const Offset(4, 5.5),
            center + const Offset(4, 5.5),
            [look.light, look.deep],
          ),
      );
  }

  @override
  bool shouldRepaint(_Dot old) =>
      old.look != look ||
      old.tone.dark != tone.dark ||
      old.first != first ||
      old.last != last;
}

class _Menu extends StatelessWidget {
  const _Menu({required this.reveal});
  final Animation<double> reveal;

  @override
  Widget build(BuildContext context) {
    final tone = _Tone.of(context);
    Widget item(String value, String label, IconData icon, Color color) =>
        _Press(
          onTap: () => Navigator.pop(context, value),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            child: Row(
              children: [
                Icon(icon, size: 21, color: color),
                const SizedBox(width: 13),
                Flexible(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 16.5,
                      height: 1.4,
                      fontWeight: FontWeight.w500,
                      color: color,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
    return SizedBox(
      width: 184,
      child: AiGlass(
        menu: true,
        radius: 28,
        reveal: reveal,
        child: CustomPaint(
          foregroundPainter: _Rim(28, tone.dark),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                item('copy', '复制全部', Icons.copy_rounded, tone.ink),
                Divider(
                  height: .5,
                  thickness: .5,
                  indent: 20,
                  endIndent: 20,
                  color: tone.line,
                ),
                item(
                  'clear',
                  '清空日志',
                  Icons.delete_outline_rounded,
                  tone.dark ? const Color(0xFFFF7378) : const Color(0xFFD9363E),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 详情：从底部升起的毛玻璃面板，往下拖收起。
class _Detail extends StatefulWidget {
  const _Detail(this.entry);
  final ErrorEntry entry;

  @override
  State<_Detail> createState() => _DetailState();
}

class _DetailState extends State<_Detail> {
  Timer? _copied;

  @override
  void dispose() {
    _copied?.cancel();
    super.dispose();
  }

  Future<void> _copyOne() async {
    await _copy([widget.entry]);
    if (!mounted) return;
    _copied?.cancel();
    setState(
      () => _copied = Timer(const Duration(milliseconds: 1600), () {
        setState(() => _copied = null);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tone = _Tone.of(context), e = widget.entry, look = _Look.of(e.kind);
    final bottom = MediaQuery.viewPaddingOf(context).bottom;
    const radius = 40.0;
    final day = _day(e.at);
    return Align(
      alignment: Alignment.bottomCenter,
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 620,
          maxHeight: MediaQuery.sizeOf(context).height * .86,
        ),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: DecoratedBox(
            decoration: _Card(tone, radius: radius, lift: 1.4),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(radius),
              child: BackdropFilter(
                filter: AiGlass.filter(48, 1.6),
                child: ColoredBox(
                  color: tone.dark
                      ? const Color(0xB3202329)
                      : const Color(0xB8FFFFFF),
                  child: CustomPaint(
                    foregroundPainter: _Rim(radius, tone.dark),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Container(
                            width: 36,
                            height: 5,
                            margin: const EdgeInsets.only(top: 9),
                            decoration: BoxDecoration(
                              color: tone.ink.withValues(alpha: .2),
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        ),
                        Flexible(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(16, 18, 16, 20),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    const SizedBox(width: 7),
                                    _Badge(look, 68),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            e.title,
                                            style: TextStyle(
                                              fontSize: 22,
                                              height: 1.3,
                                              fontWeight: FontWeight.w700,
                                              color: tone.ink,
                                            ),
                                          ),
                                          Text(
                                            '$day ${_minute(e.at)} · 出现 ${e.count} 次',
                                            style: TextStyle(
                                              fontSize: 14,
                                              height: 1.5,
                                              color: tone.sub,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    10,
                                    18,
                                    10,
                                    18,
                                  ),
                                  child: SelectableText(
                                    e.message,
                                    style: TextStyle(
                                      fontSize: 18,
                                      height: 1.5,
                                      fontWeight: FontWeight.w500,
                                      color: tone.ink,
                                    ),
                                  ),
                                ),
                                _facts(tone, e),
                                if (e.detail.isNotEmpty) ...[
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      10,
                                      20,
                                      10,
                                      8,
                                    ),
                                    child: Text(
                                      '给开发者看的',
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: tone.sub,
                                      ),
                                    ),
                                  ),
                                  _inset(
                                    tone,
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 18,
                                        vertical: 16,
                                      ),
                                      child: SelectableText(
                                        e.detail,
                                        style: TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 13,
                                          height: 1.55,
                                          color: tone.sub,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                        Padding(
                          padding: EdgeInsets.fromLTRB(
                            16,
                            0,
                            16,
                            math.max(16, bottom),
                          ),
                          child: _buttons(tone),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _facts(_Tone tone, ErrorEntry e) => _inset(
    tone,
    Column(
      children: [
        for (final (i, (name, value)) in [
          ('类别', e.kind.label),
          ('时间', '${e.at.month}月${e.at.day}日 ${_second(e.at)}'),
          if (e.version.isNotEmpty) ('版本', e.version),
        ].indexed) ...[
          if (i > 0)
            Divider(
              height: .5,
              thickness: .5,
              indent: 18,
              endIndent: 18,
              color: tone.line,
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            child: Row(
              children: [
                Text(name, style: TextStyle(fontSize: 15.5, color: tone.sub)),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    value,
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w500,
                      color: tone.ink,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    ),
  );

  Widget _inset(_Tone tone, Widget child) => DecoratedBox(
    decoration: BoxDecoration(
      color: tone.dark ? const Color(0x12FFFFFF) : const Color(0x85FFFFFF),
      borderRadius: BorderRadius.circular(22),
      border: Border.all(
        color: tone.dark ? const Color(0x14FFFFFF) : const Color(0xCCFFFFFF),
      ),
    ),
    child: child,
  );

  Widget _buttons(_Tone tone) {
    final scheme = Theme.of(context).colorScheme;
    Widget button(
      String label,
      IconData icon,
      Color fill,
      Color ink,
      void Function(BuildContext) onTap,
    ) => Expanded(
      child: Builder(
        builder: (context) => IosPressable(
          pressedScale: .96,
          onTap: () => onTap(context),
          child: Container(
            height: 54,
            alignment: Alignment.center,
            decoration: ShapeDecoration(
              color: fill,
              shape: StadiumBorder(
                side: BorderSide(
                  color: Colors.white.withValues(alpha: tone.dark ? .12 : .5),
                ),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 20, color: ink),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: ink,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final done = _copied != null;
    return Row(
      children: [
        button(
          done ? '已复制' : '复制',
          done ? Icons.check_rounded : Icons.copy_rounded,
          scheme.primary,
          scheme.onPrimary,
          (_) => unawaited(_copyOne()),
        ),
        const SizedBox(width: 12),
        button(
          '分享',
          Icons.ios_share_rounded,
          tone.dark ? const Color(0x1FFFFFFF) : const Color(0xBDFFFFFF),
          tone.ink,
          (context) => unawaited(_share(context, [widget.entry])),
        ),
      ],
    );
  }
}

/// 没有记录：一块圆玻璃托着对勾。筛选后没有的，写明是哪一类。
class _Empty extends StatelessWidget {
  const _Empty(this.kind);
  final ErrorKind? kind;

  @override
  Widget build(BuildContext context) {
    final tone = _Tone.of(context);
    return Align(
      alignment: const Alignment(0, -.12),
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 100),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DecoratedBox(
              decoration: _Card(tone, radius: 80),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.white.withValues(alpha: tone.dark ? .10 : .75),
                      _Look.ok.light.withValues(alpha: tone.dark ? .30 : .55),
                    ],
                  ),
                ),
                child: CustomPaint(
                  foregroundPainter: _Rim(80, tone.dark),
                  child: const SizedBox.square(
                    dimension: 160,
                    child: Center(child: _Badge(_Look.ok, 104)),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 32),
            Text(
              '没有错误记录',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 26,
                fontWeight: FontWeight.w700,
                color: tone.ink,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              kind == null ? '出错时会自动记在这里，只存在这台手机上。' : '「${kind!.label}」类没有错误。',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14.5, height: 1.5, color: tone.sub),
            ),
          ],
        ),
      ),
    );
  }
}
