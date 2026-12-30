part of 'assistant.dart';

/// 底栏和 AI 输入卡共用一段收展动画，反向时从当前位置继续。
class AiDock extends ChangeNotifier {
  bool typing = false;
  Animation<double> expansion = kAlwaysDismissedAnimation;

  /// 立绘小咕嘎在场：输入框常驻在 AI 页里，底栏只放四个标签。
  final standing = ValueNotifier(false);
  static const gap = GugaDock.height + 8;
  // 在胶囊的原位交接内容，等两份文字不再重叠才开始改变轮廓。
  static const handoff = Interval(0, .16);

  /// 侧栏打开程度（0–1）：整页被推到右边并压暗。
  final push = ValueNotifier(0.0);

  /// 弹层打开程度（0–1）：整页缩到 0.97。
  final sink = ValueNotifier(0.0);

  @override
  void dispose() {
    push.dispose();
    sink.dispose();
    standing.dispose();
    super.dispose();
  }

  Future<void> Function()? _settings;
  Future<void> openSettings() async => _settings?.call();

  Widget Function(BuildContext)? _bar;
  Widget bar(BuildContext context) =>
      _bar?.call(context) ?? const SizedBox.shrink();
  void refresh() => notifyListeners();
}

/// 质感 v2：侧栏把真实页面推开（右移、左侧圆角 40、压暗 12%），
/// 弹层把页面缩到 0.97、圆角 40。数值照 ai-texture-v2 稿。
class AiBackdrop extends StatelessWidget {
  const AiBackdrop({
    super.key,
    this.dock,
    this.push,
    this.sink,
    this.paper,
    required this.child,
  }) : assert(dock != null || (push != null && sink != null));
  final AiDock? dock;
  final ValueNotifier<double>? push, sink;

  /// 侧栏底色；不给时按当前主题取。
  final Color? paper;
  final Widget child;

  static double drawerWidth(BuildContext context) =>
      math.min(320.0, MediaQuery.sizeOf(context).width * .8);

  @override
  Widget build(BuildContext context) {
    final p = push ?? dock!.push, s = sink ?? dock!.sink;
    final ios = IosColors.of(context);
    final paper = this.paper ?? (ios.dark ? ios.page : Colors.white);
    return ListenableBuilder(
      listenable: Listenable.merge([p, s]),
      child: child,
      builder: (context, child) {
        final pv = p.value, sv = s.value;
        final r = BorderRadius.horizontal(
          left: Radius.circular(40 * math.max(pv, sv)),
          right: Radius.circular(40 * sv),
        );
        // 结构始终不变（只改参数），推开、收回时页面状态不会重建。
        return ColoredBox(
          // 侧栏圆角外延续侧栏底色；黑色衬底只用于底部弹层缩页。
          color: sv > 0
              ? Colors.black
              : pv > 0
              ? paper
              : Colors.transparent,
          child: Transform.translate(
            offset: Offset(drawerWidth(context) * pv, 0),
            child: Transform.scale(
              scale: 1 - .03 * sv,
              child: ClipRRect(
                borderRadius: r,
                clipBehavior: pv == 0 && sv == 0 ? Clip.none : Clip.antiAlias,
                child: Stack(
                  fit: StackFit.passthrough,
                  children: [
                    child!,
                    Positioned.fill(
                      child: IgnorePointer(
                        child: ColoredBox(
                          color: Colors.black.withValues(alpha: .12 * pv),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
