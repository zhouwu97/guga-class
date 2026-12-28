part of 'lang_view.dart';

// 清单、文字卡不需要放大或存图，只有真正画了东西的图解才显示工具。
const _drawn = {
  'svg',
  'chart',
  'image',
  'carousel',
  'input',
  'date',
  'timer',
  'plot',
  'plane',
  'tiles',
  'network',
  'sequence',
  'bar_chart',
  'line_chart',
  'donut_chart',
  'function_plot',
  'geometry',
  'vector',
  'graph',
  'matrix',
  'diagram',
};

Widget _toolbar(
  BuildContext context, {
  required VoidCallback onExpand,
  required VoidCallback onShare,
}) {
  Widget tool(IconData icon, String label, VoidCallback tap) => Semantics(
    button: true,
    label: label,
    onTap: tap,
    excludeSemantics: true,
    child: Tooltip(
      message: label,
      child: IosPressable(
        pressedScale: .88,
        onTap: tap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 11, 15),
          child: Icon(icon, size: 17, color: IosColors.of(context).secondary),
        ),
      ),
    ),
  );
  return Row(
    mainAxisAlignment: MainAxisAlignment.end,
    children: [
      tool(Icons.ios_share_rounded, '保存或分享图解', onShare),
      tool(Icons.open_in_full_rounded, '全屏查看图解', onExpand),
    ],
  );
}

final _sharing = <GlobalKey>{};

// 只在点工具时读取当前挂载的组件，隐藏的分支不参与全屏和分享。
void _visitFigure(
  BuildContext root,
  void Function(State<StatefulWidget>) visit,
) {
  void check(Element e) {
    if (e is StatefulElement) visit(e.state);
    e.visitChildren(check);
  }

  root.visitChildElements(check);
}

/// 按卡片底色加留白导出，深色模式下存出的图也能单独看清。
Future<void> _shareFigure(BuildContext context, GlobalKey key) async {
  final shot = key.currentContext;
  if (shot == null || _sharing.contains(key)) return;
  final target = shot.findRenderObject();
  final page = context.findRenderObject();
  if (target is! RenderRepaintBoundary || page is! RenderBox) return;
  // 只在点分享时检查本次导出的子树。收到字节后还需要等首帧解码。
  var loading = false;
  _visitFigure(shot, (state) {
    if (state is _FigureImageState && state._loading) loading = true;
  });
  if (loading) {
    showDockToast(context, '图片正在加载，请稍后再分享');
    return;
  }
  final origin = page.localToGlobal(Offset.zero) & page.size;
  final fill = IosColors.of(context).cell;
  ui.Image? source, result;
  ui.Picture? picture;
  _sharing.add(key);
  try {
    // 长图同时保有原图、拼底图和编码缓冲区，限制总像素与单边尺寸。
    final size = target.size;
    if (size.isEmpty) throw StateError('empty');
    // 每个方向按最多多出 1 像素计，预留两条边和一个角。
    const budget = 8000000 - 2 * 8192 - 1;
    final scale = math.min(
      3.0,
      math.min(
        8191 / (size.longestSide + 32),
        math.sqrt(budget / ((size.width + 32) * (size.height + 32))),
      ),
    );
    // toImage 向上取整，留白取整后再合成，避免超限和透明边。
    final pad = (16.0 * scale).floorToDouble();
    source = await target.toImage(pixelRatio: scale);
    final width = source.width + 2 * pad, height = source.height + 2 * pad;
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..drawRect(Rect.fromLTWH(0, 0, width, height), Paint()..color = fill)
      ..drawImage(source, Offset(pad, pad), Paint());
    picture = recorder.endRecording();
    result = await picture.toImage(width.ceil(), height.ceil());
    final data = await result.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('empty');
    if (!context.mounted) return;
    await Share.shareXFiles(
      [
        XFile.fromData(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          mimeType: 'image/png',
        ),
      ],
      fileNameOverrides: ['咕嘎图解.png'],
      sharePositionOrigin: origin,
    );
  } on Object {
    if (context.mounted) showDockToast(context, '图片没有生成，请再试一次');
  } finally {
    _sharing.remove(key);
    source?.dispose();
    picture?.dispose();
    result?.dispose();
  }
}

typedef _TimerReading = ({Duration left, DateTime? end});

/// 全屏页仍是可操作的图解。未放大时照常滚动，放大后改为拖动画面，
/// 横过来看时坐标图能用上整块屏幕的长边。
class _FigurePage extends StatefulWidget {
  const _FigurePage(
    this.child, {
    this.charts = const {},
    this.timers = const {},
  });
  final Widget child;
  final Map<String, _ChartReading> charts;
  final Map<String, _TimerReading> timers;
  @override
  State<_FigurePage> createState() => _FigurePageState();
}

class _FigurePageState extends State<_FigurePage> {
  late final charts = Map.of(widget.charts);
  late final timers = Map.of(widget.timers);
  final _view = TransformationController();
  final _shot = GlobalKey();
  bool zoomed = false, turned = false;

  @override
  void initState() {
    super.initState();
    _view.addListener(() {
      final next = _view.value.getMaxScaleOnAxis() > 1.01;
      if (next != zoomed) setState(() => zoomed = next);
    });
  }

  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    Widget tool(IconData icon, String tip, VoidCallback tap) => IconButton(
      tooltip: tip,
      onPressed: tap,
      icon: Icon(icon, size: 21),
      color: Theme.of(context).colorScheme.onSurface,
    );
    final body = LayoutBuilder(
      builder: (context, box) => InteractiveViewer(
        transformationController: _view,
        maxScale: 5,
        panEnabled: zoomed,
        child: SingleChildScrollView(
          physics: zoomed ? const NeverScrollableScrollPhysics() : null,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: box.maxHeight),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: RepaintBoundary(key: _shot, child: widget.child),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return Scaffold(
      backgroundColor: ios.cell,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Row(
                children: [
                  tool(Icons.close_rounded, '关闭', () => Navigator.pop(context)),
                  const Spacer(),
                  tool(
                    Icons.screen_rotation_rounded,
                    turned ? '竖着看' : '横着看',
                    () => setState(() {
                      turned = !turned;
                      _view.value = Matrix4.identity();
                    }),
                  ),
                  tool(
                    Icons.ios_share_rounded,
                    '保存或分享图解',
                    () => _shareFigure(context, _shot),
                  ),
                ],
              ),
            ),
            Expanded(
              child: RotatedBox(quarterTurns: turned ? 1 : 0, child: body),
            ),
          ],
        ),
      ),
    );
  }
}
