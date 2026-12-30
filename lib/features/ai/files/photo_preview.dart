part of 'photo_drawer.dart';

/// 选图时的全屏预览：左右滑切换，右上角勾选，底部是已选的图。
class PhotoPreview extends StatefulWidget {
  const PhotoPreview({
    super.key,
    required this.items,
    required this.start,
    required this.thumbs,
    required this.selection,
    required this.onToggle,
  });

  final List<PhotoItem> items;
  final int start;
  final PhotoThumbs thumbs;
  final ValueListenable<List<String>> selection;
  final bool Function(PhotoItem) onToggle;

  @override
  State<PhotoPreview> createState() => _PhotoPreviewState();
}

class _PhotoPreviewState extends State<PhotoPreview> {
  late final _pages = PageController(initialPage: widget.start);
  late int _index = widget.start;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.items[_index];
    final top = MediaQuery.paddingOf(context).top;
    final bottom = MediaQuery.paddingOf(context).bottom;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: ValueListenableBuilder<List<String>>(
          valueListenable: widget.selection,
          builder: (context, selected, _) {
            final order = selected.indexOf(item.id);
            final byId = {for (final i in widget.items) i.id: i};
            return Column(
              children: [
                SizedBox(height: top + 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    children: [
                      _darkButton(
                        Icons.arrow_back_ios_new_rounded,
                        '返回',
                        () => Navigator.pop(context, false),
                      ),
                      Expanded(
                        child: Text(
                          '${_index + 1} / ${widget.items.length}',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Semantics(
                        button: true,
                        selected: order >= 0,
                        label: order >= 0 ? '已选中第 ${order + 1} 张' : '选中',
                        child: GestureDetector(
                          onTap: () => widget.onToggle(item),
                          child: Container(
                            width: 40,
                            height: 40,
                            alignment: Alignment.center,
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 150),
                              width: 30,
                              height: 30,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: order >= 0
                                    ? Colors.white
                                    : Colors.transparent,
                                border: Border.all(
                                  color: Colors.white,
                                  width: 2,
                                ),
                              ),
                              child: Text(
                                order >= 0 ? '${order + 1}' : '',
                                style: const TextStyle(
                                  color: Colors.black,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: PageView.builder(
                    controller: _pages,
                    itemCount: widget.items.length,
                    onPageChanged: (i) => setState(() => _index = i),
                    itemBuilder: (_, i) => _ZoomImage(
                      future: widget.thumbs.of(widget.items[i], size: 1280),
                      placeholder: widget.thumbs.of(widget.items[i]),
                    ),
                  ),
                ),
                SizedBox(
                  height: 64,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    children: [
                      for (final id in selected)
                        if (byId[id] case final p?)
                          GestureDetector(
                            onTap: () =>
                                _pages.jumpToPage(widget.items.indexOf(p)),
                            child: Container(
                              width: 48,
                              height: 48,
                              margin: const EdgeInsets.fromLTRB(0, 8, 6, 8),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: p.id == item.id
                                      ? Colors.white
                                      : Colors.transparent,
                                  width: 2,
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: FutureBuilder<Uint8List?>(
                                future: widget.thumbs.of(p),
                                builder: (_, s) => s.data == null
                                    ? const ColoredBox(color: Color(0xff333333))
                                    : Image.memory(s.data!, fit: BoxFit.cover),
                              ),
                            ),
                          ),
                    ],
                  ),
                ),
                Padding(
                  padding: EdgeInsets.fromLTRB(16, 4, 16, bottom + 14),
                  child: Row(
                    children: [
                      const Text(
                        '左右滑动切换 · 双指缩放',
                        style: TextStyle(
                          color: Color(0x8CFFFFFF),
                          fontSize: 12.5,
                        ),
                      ),
                      const Spacer(),
                      GestureDetector(
                        onTap: () => Navigator.pop(context, true),
                        child: Container(
                          height: 40,
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            selected.isEmpty ? '完成' : '完成 ${selected.length}',
                            style: const TextStyle(
                              color: Colors.black,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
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

Widget _darkButton(IconData icon, String tip, VoidCallback onTap) => Tooltip(
  message: tip,
  child: GestureDetector(
    onTap: onTap,
    child: Container(
      width: 40,
      height: 40,
      decoration: const BoxDecoration(
        color: Color(0x24FFFFFF),
        shape: BoxShape.circle,
      ),
      child: Icon(icon, size: 18, color: Colors.white),
    ),
  ),
);

/// 可缩放的大图：先显示小图，大图到了再换上。双击放大到 2.5 倍，再双击还原。
class _ZoomImage extends StatefulWidget {
  const _ZoomImage({
    super.key,
    required this.future,
    this.placeholder,
    this.onZoom,
  });
  final Future<Uint8List?> future;
  final Future<Uint8List?>? placeholder;
  final ValueChanged<bool>? onZoom;

  @override
  State<_ZoomImage> createState() => _ZoomImageState();
}

class _ZoomImageState extends State<_ZoomImage> {
  final _t = TransformationController();
  Offset _tap = Offset.zero;
  bool _zoomed = false;

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  void _report() {
    final z = _t.value.getMaxScaleOnAxis() > 1.01;
    if (z == _zoomed) return;
    setState(() => _zoomed = z);
    widget.onZoom?.call(z);
  }

  void _toggle() {
    if (_zoomed) {
      _t.value = Matrix4.identity();
    } else {
      const s = 2.5;
      _t.value = Matrix4.identity()
        ..translateByDouble(-_tap.dx * (s - 1), -_tap.dy * (s - 1), 0, 1)
        ..scaleByDouble(s, s, 1, 1);
    }
    _report();
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    onDoubleTapDown: (d) => _tap = d.localPosition,
    onDoubleTap: _toggle,
    child: InteractiveViewer(
      transformationController: _t,
      minScale: 1,
      maxScale: 4,
      panEnabled: _zoomed,
      onInteractionEnd: (_) => _report(),
      child: Center(
        child: FutureBuilder<Uint8List?>(
          future: widget.future,
          builder: (_, big) {
            if (big.data case final bytes?) {
              return Image.memory(
                bytes,
                fit: BoxFit.contain,
                gaplessPlayback: true,
              );
            }
            if (big.connectionState == ConnectionState.done) {
              return const Text(
                '图片已不在本机',
                style: TextStyle(color: Color(0x8CFFFFFF)),
              );
            }
            return FutureBuilder<Uint8List?>(
              future: widget.placeholder,
              builder: (_, small) => small.data == null
                  ? const CupertinoActivityIndicator(color: Colors.white)
                  : Image.memory(small.data!, fit: BoxFit.contain),
            );
          },
        ),
      ),
    ),
  );
}

/// 查看已添加或已发送的图片：黑底全屏，左右滑切换，双击或双指放大，下滑关闭。
class ImageViewer extends StatefulWidget {
  const ImageViewer({
    super.key,
    required this.images,
    required this.start,
    this.onRemove,
  });

  final List<Future<Uint8List?>> images;
  final int start;

  /// 只在输入框里查看时提供，返回 false 表示已经移除完了。
  final void Function(int index)? onRemove;

  static Future<void> show(
    BuildContext context, {
    required List<Future<Uint8List?>> images,
    required int start,
    void Function(int index)? onRemove,
  }) => Navigator.of(context).push(
    PageRouteBuilder(
      opaque: false,
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 200),
      reverseTransitionDuration: const Duration(milliseconds: 160),
      pageBuilder: (_, _, _) =>
          ImageViewer(images: images, start: start, onRemove: onRemove),
      transitionsBuilder: (_, a, _, child) =>
          FadeTransition(opacity: a, child: child),
    ),
  );

  @override
  State<ImageViewer> createState() => _ImageViewerState();
}

class _ImageViewerState extends State<ImageViewer> {
  late final _pages = PageController(initialPage: widget.start);
  late final _images = List.of(widget.images);
  late int _index = widget.start;
  double _drag = 0;
  bool _zoomed = false;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final bottom = MediaQuery.paddingOf(context).bottom;
    final fade = (1 - _drag.abs() / 400).clamp(.3, 1.0);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Material(
        color: Colors.black.withValues(alpha: fade),
        child: Column(
          children: [
            SizedBox(height: top + 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                children: [
                  _darkButton(
                    Icons.close_rounded,
                    '关闭',
                    () => Navigator.pop(context),
                  ),
                  Expanded(
                    child: Text(
                      _images.length > 1
                          ? '${_index + 1} / ${_images.length}'
                          : '',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 40),
                ],
              ),
            ),
            Expanded(
              child: GestureDetector(
                onVerticalDragUpdate: _zoomed
                    ? null
                    : (d) => setState(() => _drag += d.delta.dy),
                onVerticalDragEnd: _zoomed
                    ? null
                    : (d) {
                        if (_drag.abs() > 120 ||
                            (d.primaryVelocity ?? 0).abs() > 900) {
                          Navigator.pop(context);
                        } else {
                          setState(() => _drag = 0);
                        }
                      },
                child: Transform.translate(
                  offset: Offset(0, _drag),
                  child: PageView.builder(
                    controller: _pages,
                    itemCount: _images.length,
                    physics: _zoomed
                        ? const NeverScrollableScrollPhysics()
                        : null,
                    onPageChanged: (i) => setState(() => _index = i),
                    itemBuilder: (_, i) => _ZoomImage(
                      key: ObjectKey(_images[i]),
                      future: _images[i],
                      onZoom: (z) => setState(() => _zoomed = z),
                    ),
                  ),
                ),
              ),
            ),
            if (_images.length > 1)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < _images.length; i++)
                      Container(
                        width: 6,
                        height: 6,
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: i == _index
                              ? Colors.white
                              : const Color(0x59FFFFFF),
                        ),
                      ),
                  ],
                ),
              ),
            Padding(
              padding: EdgeInsets.fromLTRB(16, 10, 16, bottom + 14),
              child: Row(
                children: [
                  const Text(
                    '双击放大 · 下滑关闭',
                    style: TextStyle(color: Color(0x8CFFFFFF), fontSize: 12.5),
                  ),
                  const Spacer(),
                  if (widget.onRemove != null)
                    GestureDetector(
                      onTap: () {
                        widget.onRemove!(_index);
                        if (_images.length <= 1) {
                          Navigator.pop(context);
                          return;
                        }
                        setState(() {
                          _images.removeAt(_index);
                          _index = _index.clamp(0, _images.length - 1);
                        });
                      },
                      child: Container(
                        height: 40,
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: const Color(0x33FF3B30),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: const Text(
                          '移除这张',
                          style: TextStyle(
                            color: Color(0xffff6961),
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
