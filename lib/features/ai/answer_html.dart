part of 'answer.dart';

/// [measure] 让页面报告自己的内容高度，供嵌在回答里时贴合内容。
/// 只通过外层标题传一个整数，不向页面开放任何接口。
String previewDocument(String html, {bool measure = false}) {
  const policy =
      """<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; base-uri 'none'; form-action 'none'; connect-src 'none'; object-src 'none'">""";
  final doc = const HtmlEscape().convert(
    '$policy<style>:root{color-scheme:light dark}body{font:16px system-ui;overflow-wrap:anywhere}</style>${measure ? _reportHeight : ''}$html',
  );
  return """<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; frame-src 'self' about:; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data: blob:; font-src data:; base-uri 'none'; form-action 'none'"><style>body{margin:0}iframe{border:0;width:100%;height:100dvh;position:fixed;inset:0;height:100%}</style><iframe sandbox="allow-scripts" srcdoc="$doc"></iframe>${measure ? _relayHeight : ''}""";
}

// 在页面脚本执行前交出测高端口，普通的 window.postMessage 不能冒充测量结果。
const _reportHeight = '''<script>(()=>{
  const {port1,port2}=new MessageChannel();
  const send=port1.postMessage.bind(port1);
  parent.postMessage("guga-measure","*",[port2]);
  const report=()=>{
    const b=document.body;
    if(!b)return;
    const bottom=b.getBoundingClientRect().bottom;
    const margin=parseFloat(getComputedStyle(b).marginBottom)||0;
    send(Math.ceil(bottom+margin));
  };
  addEventListener("DOMContentLoaded",()=>{
    if(typeof ResizeObserver!=="undefined"&&document.body){
      new ResizeObserver(report).observe(document.body);
    }
    report();
  },{once:true});
  addEventListener("load",report);
})()</script>''';

const _relayHeight = '''<script>(()=>{
  const frame=document.querySelector("iframe");
  let next, pending;
  const resize=({data:h})=>{
    if(!Number.isSafeInteger(h)||h<=0)return;
    next=Math.max(160,Math.min(520,h));
    if(!pending)pending=setTimeout(()=>{
      pending=null;
      const title="guga-height:"+next;
      if(document.title!==title)document.title=title;
    },80);
  };
  function connect(e){
    if(e.source!==frame.contentWindow||e.data!=="guga-measure"||e.ports.length!==1)return;
    removeEventListener("message",connect);
    e.ports[0].onmessage=resize;
  }
  addEventListener("message",connect);
})()</script>''';

/// HTML 里的标题：先找 <title>，再找第一个 <h1>。
String htmlTitle(String html) {
  for (final tag in ['title', 'h1']) {
    final m = RegExp(
      '<$tag[^>]*>([\\s\\S]*?)</$tag>',
      caseSensitive: false,
    ).firstMatch(html);
    final text = m?[1]?.replaceAll(RegExp(r'<[^>]+>'), '').trim();
    if (text != null && text.isNotEmpty) return text;
  }
  return '生成的页面';
}

/// 回复里所有 HTML 页面（整段 HTML 或 ```html 代码块）。
List<String> htmlPages(String text) => [
  if (RegExp(
    r'^\s*<(?:!doctype html|html)',
    caseSensitive: false,
  ).hasMatch(text))
    text
  else
    for (final m in fences.allMatches(text))
      if (m[1]!.trim().toLowerCase() == 'html') m[2]!,
];

/// HTML 全屏预览：从底部弹出，分段切换预览和源码，右上角导出。离线沙盒里运行，不联网、不读文件。
Future<void> showHtmlPreview(BuildContext context, String source) =>
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      clipBehavior: Clip.antiAlias,
      sheetAnimationStyle: iosSheetAnimation,
      backgroundColor: IosColors.of(context).page,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _HtmlSheet(source),
    );

class _HtmlSheet extends StatefulWidget {
  const _HtmlSheet(this.source);
  final String source;
  @override
  State<_HtmlSheet> createState() => _HtmlSheetState();
}

class _HtmlSheetState extends State<_HtmlSheet> {
  int mode = 0;
  late final document = previewDocument(widget.source);

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final preview = Platform.isAndroid
        ? AndroidView(
            viewType: 'guga/html_preview',
            creationParams: document,
            creationParamsCodec: const StandardMessageCodec(),
          )
        : Platform.isIOS
        ? UiKitView(
            viewType: 'guga/html_preview',
            creationParams: document,
            creationParamsCodec: const StandardMessageCodec(),
          )
        : Center(child: Text(htmlTitle(widget.source)));
    return FractionallySizedBox(
      heightFactor: 1,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
            child: Row(
              children: [
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
                Expanded(
                  child: Center(
                    child: CupertinoSlidingSegmentedControl<int>(
                      groupValue: mode,
                      onValueChanged: (v) => setState(() => mode = v ?? 0),
                      children: const {
                        0: Padding(
                          padding: EdgeInsets.symmetric(horizontal: 18),
                          child: Text('预览'),
                        ),
                        1: Padding(
                          padding: EdgeInsets.symmetric(horizontal: 18),
                          child: Text('源码'),
                        ),
                      },
                    ),
                  ),
                ),
                Builder(
                  builder: (ctx) => IconButton(
                    tooltip: '导出 HTML 源文件',
                    icon: const Icon(Icons.ios_share_rounded),
                    onPressed: () {
                      final box = ctx.findRenderObject() as RenderBox;
                      Share.shareXFiles(
                        [
                          XFile.fromData(
                            utf8.encode(widget.source),
                            mimeType: 'text/html',
                          ),
                        ],
                        fileNameOverrides: ['guga.html'],
                        sharePositionOrigin:
                            box.localToGlobal(Offset.zero) & box.size,
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 12),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: ios.cell,
                borderRadius: BorderRadius.circular(18),
              ),
              child: IndexedStack(
                index: mode,
                children: [
                  preview,
                  SingleChildScrollView(
                    padding: const EdgeInsets.all(14),
                    child: SelectableText(
                      widget.source,
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 13,
                        height: 1.45,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              10,
              16,
              10 + MediaQuery.paddingOf(context).bottom,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.lock_outline_rounded,
                  size: 14,
                  color: ios.secondary,
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    '离线沙盒运行 · 不联网、不读取文件',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 直接在回答里运行的网页。沙盒与全屏预览相同，高度跟随内容，
/// 过高时只露出上半部分，其余到全屏里看。竖向滑动仍归聊天列表。
class HtmlInline extends StatefulWidget {
  const HtmlInline(this.html, {super.key});
  final String html;
  static const minHeight = 160.0, maxHeight = 520.0;

  @override
  State<HtmlInline> createState() => _HtmlInlineState();
}

class _HtmlInlineState extends State<HtmlInline> {
  double height = 320;
  MethodChannel? _channel;
  Timer? _idle;
  int _updates = 0;
  late final _document = previewDocument(widget.html, measure: true);
  ScrollNotificationObserverState? _observer;
  ScrollPosition? _position;
  bool _visible = false, _scheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 同一条消息里的网页在一个 Column 里。相邻网页报高也会改变可见范围。
    _observer?.removeListener(_onScroll);
    _position?.removeListener(_checkViewport);
    _observer = ScrollNotificationObserver.maybeOf(context);
    _observer?.addListener(_onScroll);
    _position = _observer == null
        ? Scrollable.maybeOf(context)?.position
        : null;
    _position?.addListener(_checkViewport);
    _checkViewport();
  }

  void _onScroll(ScrollNotification event) {
    if (event.metrics.axis == Axis.vertical) _checkViewport();
  }

  void _checkViewport() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.endOfFrame.then((_) {
      _scheduled = false;
      if (!mounted) return;
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return;
      final viewport = RenderAbstractViewport.maybeOf(box);
      // 已打开的网页在视口边缘留一点余地，来回小幅滚动时不重置页面。
      final margin = _visible ? HtmlInline.minHeight : 0.0;
      final visible =
          viewport == null ||
          viewport.paintBounds
              .inflate(margin)
              .overlaps(
                box.localToGlobal(Offset.zero, ancestor: viewport) & box.size,
              );
      if (visible == _visible) return;
      if (!visible) _disconnect();
      setState(() => _visible = visible);
    });
  }

  void _disconnect() {
    _idle?.cancel();
    _updates = 0;
    _channel?.setMethodCallHandler(null);
    _channel = null;
  }

  void _created(int id) {
    if (!mounted || !_visible) return;
    _disconnect();
    _channel = MethodChannel('guga/html_preview/$id')
      ..setMethodCallHandler((call) async {
        final value = call.arguments;
        if (!mounted ||
            call.method != 'height' ||
            value is! int ||
            value <= 0) {
          return;
        }
        final next = value.toDouble().clamp(
          HtmlInline.minHeight,
          HtmlInline.maxHeight,
        );
        if ((next - height).abs() <= 1) return;
        // 页面可能按视口高度布局。连续反馈时固定较高一帧，稳定后再响应交互。
        _idle?.cancel();
        _idle = Timer(const Duration(milliseconds: 600), () => _updates = 0);
        if (++_updates > 3 && next < height) return;
        setState(() => height = next);
      });
  }

  @override
  void dispose() {
    _observer?.removeListener(_onScroll);
    _position?.removeListener(_checkViewport);
    _disconnect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return SizedBox(height: height, width: double.infinity);
    // 横向手势交给网页，页内滑杆才能拖动。
    final gestures = {
      const Factory<OneSequenceGestureRecognizer>(
        HorizontalDragGestureRecognizer.new,
      ),
    };
    return SizedBox(
      height: height,
      child: Platform.isAndroid
          ? AndroidView(
              viewType: 'guga/html_preview',
              creationParams: _document,
              creationParamsCodec: const StandardMessageCodec(),
              gestureRecognizers: gestures,
              onPlatformViewCreated: _created,
            )
          : UiKitView(
              viewType: 'guga/html_preview',
              creationParams: _document,
              creationParamsCodec: const StandardMessageCodec(),
              gestureRecognizers: gestures,
              onPlatformViewCreated: _created,
            ),
    );
  }
}

/// HTML 交付卡：「生成了 1 个页面」，页面标题，点「打开预览」全屏查看。
class PageCard extends StatelessWidget {
  const PageCard(this.html, {super.key, this.streaming = false});
  final String html;
  final bool streaming;
  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: ios.cell,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: ios.separator, width: .6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
            child: Text(
              streaming ? '正在生成页面…' : '生成了 1 个页面',
              style: TextStyle(fontSize: 12.5, color: ios.secondary),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 8, 6),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFF9500).withValues(alpha: .14),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: const Icon(
                    Icons.web_rounded,
                    size: 20,
                    color: Color(0xFFFF9500),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        htmlTitle(html),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        'HTML · ${(utf8.encode(html).length / 1024).toStringAsFixed(1)} KB',
                        style: TextStyle(fontSize: 12.5, color: ios.secondary),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '复制源码',
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: html));
                    showDockToast(context, '已复制源码');
                  },
                  icon: Icon(
                    Icons.copy_rounded,
                    size: 18,
                    color: ios.secondary,
                  ),
                ),
              ],
            ),
          ),
          if (!streaming && (Platform.isAndroid || Platform.isIOS))
            HtmlInline(html, key: ValueKey(html)),
          Divider(height: .6, thickness: .6, color: ios.separator),
          IosPressable(
            onTap: streaming ? null : () => showHtmlPreview(context, html),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              child: Row(
                children: [
                  Text(
                    '打开预览',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: streaming ? ios.secondary : scheme.primary,
                    ),
                  ),
                  const Spacer(),
                  Icon(Icons.chevron_right_rounded, color: ios.chevron),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
