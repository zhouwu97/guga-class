import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../ai_theme.dart';
import '../../../ui.dart';
import '../glass.dart';
import 'photo_library.dart';

part 'photo_tile.dart';
part 'photo_preview.dart';

/// 选图抽屉向输入框报告的一次选中或取消。
/// [from] 是格子在屏幕上的位置，供输入框做飞入动画；拖动多选时为 null。
typedef PhotoToggle =
    bool Function(PhotoItem item, Uint8List? thumb, Rect? from);

/// 缩略图缓存，抽屉和预览共用。只放 200px 左右的小图，按最近使用淘汰。
class PhotoThumbs {
  PhotoThumbs(this.library, {this.capacity = 360});
  final PhotoLibrary library;
  final int capacity;
  final _cache = <String, Future<Uint8List?>>{};
  final _ready = <String, Uint8List>{};

  Future<Uint8List?> of(PhotoItem item, {int size = 220}) {
    final key = '${item.id}@$size';
    final hit = _cache.remove(key);
    if (hit != null) return _cache[key] = hit;
    final load = library.thumbnail(item, size).then<Uint8List?>((bytes) {
      if (bytes != null && _cache.containsKey(key)) _ready[key] = bytes;
      return bytes;
    }, onError: (Object _) => null);
    _cache[key] = load;
    while (_cache.length > capacity) {
      _ready.remove(_cache.keys.first);
      _cache.remove(_cache.keys.first);
    }
    return load;
  }

  /// 已经解码好的小图，没有时返回 null，不触发加载。
  Uint8List? peek(PhotoItem item) => _ready['${item.id}@220'];
}

/// 键盘位置的选图抽屉。上拖或在网格里继续上滚展开成全屏，下拖收回，拖到底关闭。
class PhotoDrawer extends StatefulWidget {
  const PhotoDrawer({
    super.key,
    required this.library,
    required this.thumbs,
    required this.controller,
    required this.half,
    required this.instant,
    required this.selected,
    required this.remaining,
    required this.original,
    required this.onOriginal,
    required this.onToggle,
    required this.onClose,
    required this.onDone,
    required this.onCamera,
    required this.onSystemPicker,
  });

  final PhotoLibrary library;
  final PhotoThumbs thumbs;
  final DraggableScrollableController controller;

  /// 键盘高度占抽屉可用高度的比例。
  final double half;

  /// 键盘还在时直接到位，由键盘收下去露出抽屉；否则从底部升起。
  final bool instant;
  final List<String> selected;
  final int remaining;
  final bool original;
  final ValueChanged<bool> onOriginal;
  final PhotoToggle onToggle;
  final VoidCallback onClose, onDone, onCamera, onSystemPicker;

  @override
  State<PhotoDrawer> createState() => PhotoDrawerState();
}

class PhotoDrawerState extends State<PhotoDrawer> {
  static const _pageSize = 80;
  static const _header = 52.0;

  PhotoAccess? _access;
  bool _askedOnce = false;
  List<PhotoAlbum> _albums = const [];
  PhotoAlbum? _album;
  final _items = <PhotoItem>[];
  int _page = 0;
  bool _loading = false, _end = false, _albumsOpen = false;
  double _extent = 0;
  bool _opening = true;
  String? _burst;
  int _burstTick = 0;
  final _gridKey = GlobalKey();
  late final selection = ValueNotifier<List<String>>(widget.selected);

  /// 本地的选择顺序。一次拖动事件里会连续切换多格，不能等父级重建再读。
  late List<String> _picked = List.of(widget.selected);
  int get _remaining =>
      widget.remaining - (_picked.length - widget.selected.length);

  // 拖动多选
  _Sweep? _sweep;
  Timer? _autoScroll;
  ScrollController? _scroll;

  List<String> get _visibleSelection {
    final pending = _sweep?.removals;
    if (pending == null || pending.isEmpty) return _picked;
    return _picked.where((id) => !pending.containsKey(id)).toList();
  }

  bool get full => _extent > widget.half + .03;
  bool get _calm => MediaQuery.disableAnimationsOf(context);

  @override
  void initState() {
    super.initState();
    _extent = widget.instant ? widget.half : 0;
    widget.controller.addListener(_onExtent);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      if (!widget.instant && widget.controller.isAttached) {
        await widget.controller.animateTo(
          widget.half,
          duration: Duration(milliseconds: _calm ? 1 : 300),
          curve: Curves.easeOutCubic,
        );
      }
      _opening = false;
    });
    _start();
  }

  @override
  void didUpdateWidget(PhotoDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onExtent);
      widget.controller.addListener(_onExtent);
    }
    _picked = List.of(widget.selected);
    // 预览页听这个通知；在构建期间改值会让预览页在同一帧里重建，挪到帧后。
    if (!listEquals(selection.value, widget.selected)) {
      final next = widget.selected;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) selection.value = next;
      });
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onExtent);
    widget.library.unwatch();
    _autoScroll?.cancel();
    selection.dispose();
    super.dispose();
  }

  void _onExtent() {
    if (!widget.controller.isAttached) return;
    final e = widget.controller.size;
    final wasFull = full;
    _extent = e;
    if (wasFull != full && mounted) setState(() => _albumsOpen = false);
    if (!_opening && e < .02) widget.onClose();
  }

  Future<void> _start() async {
    PhotoAccess access;
    try {
      access = await widget.library.access(request: !_askedOnce);
    } catch (_) {
      access = PhotoAccess.denied;
    }
    _askedOnce = true;
    if (!mounted) return;
    setState(() => _access = access);
    if (access == PhotoAccess.denied) return;
    widget.library.watch(_reload);
    await _loadAlbums();
  }

  Future<void> _loadAlbums() async {
    try {
      final albums = await widget.library.albums();
      if (!mounted) return;
      setState(() {
        _albums = albums;
        _album =
            albums.where((a) => a.id == _album?.id).firstOrNull ??
            albums.firstOrNull;
      });
      await _reset();
    } catch (_) {
      if (mounted) setState(() => _albums = const []);
    }
  }

  void _reload() {
    if (mounted) _loadAlbums();
  }

  Future<void> _reset() async {
    _sweepEnd();
    _items.clear();
    _page = 0;
    _end = false;
    await _more();
  }

  Future<void> _more() async {
    final album = _album;
    if (_loading || _end || album == null) return;
    _loading = true;
    try {
      final next = await widget.library.page(album, _page, _pageSize);
      if (!mounted || album != _album) return;
      setState(() {
        _items.addAll(next);
        _page++;
        _end = next.length < _pageSize;
      });
    } catch (_) {
      _end = true;
    } finally {
      _loading = false;
    }
  }

  Future<void> collapseOrClose() async {
    if (!widget.controller.isAttached) return widget.onClose();
    if (full) {
      await widget.controller.animateTo(
        widget.half,
        duration: Duration(milliseconds: _calm ? 1 : 260),
        curve: Curves.easeOutCubic,
      );
    } else {
      await close();
    }
  }

  Future<void> close() async {
    if (widget.controller.isAttached && !_calm) {
      _opening = true;
      await widget.controller.animateTo(
        0,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeInCubic,
      );
    }
    widget.onClose();
  }

  void _expand() {
    if (!widget.controller.isAttached) return;
    widget.controller.animateTo(
      1,
      duration: Duration(milliseconds: _calm ? 1 : 280),
      curve: Curves.easeOutCubic,
    );
  }

  // ───────────── 选中 ─────────────

  bool _toggle(PhotoItem item, {Rect? from, bool sweep = false}) {
    final was = _picked.contains(item.id);
    if (!was && _remaining <= 0) {
      if (!sweep || _sweep?.warned != true) {
        HapticFeedback.heavyImpact();
        _sweep?.warned = true;
        showDockToast(context, '最多添加 10 个附件，请先移除一个');
      }
      return false;
    }
    final ok = widget.onToggle(
      item,
      widget.thumbs.peek(item),
      sweep || _calm ? null : from,
    );
    if (!ok) return false;
    was ? _picked.remove(item.id) : _picked.add(item.id);
    HapticFeedback.selectionClick();
    if (!was && !sweep && !_calm) {
      setState(() {
        _burst = item.id;
        _burstTick++;
      });
    }
    return true;
  }

  int? _indexAt(Offset global) {
    final box = _gridKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return null;
    final result = BoxHitTestResult();
    box.hitTest(result, position: box.globalToLocal(global));
    for (final entry in result.path) {
      final target = entry.target;
      if (target is RenderMetaData && target.metaData is _TileTag) {
        return (target.metaData as _TileTag).index;
      }
    }
    return null;
  }

  void _sweepStart(DragStartDetails d) {
    final index = _indexAt(d.globalPosition);
    if (index == null || index >= _items.length) return;
    final id = _items[index].id;
    _sweep = _Sweep(
      anchor: index,
      add: !_picked.contains(id),
      base: _picked.toSet(),
      point: d.globalPosition,
    );
    _sweepTo(index);
  }

  void _sweepUpdate(DragUpdateDetails d) {
    final s = _sweep;
    if (s == null) return;
    s.point = d.globalPosition;
    final index = _indexAt(d.globalPosition);
    if (index != null && index < _items.length) _sweepTo(index);
    _edgeScroll();
  }

  void _sweepEnd([DragEndDetails? end]) {
    _autoScroll?.cancel();
    _autoScroll = null;
    final s = _sweep;
    if (s == null) return;
    // 反选先在网格预览，抬手才移除。拖回时保留附件顺序，也无需重新压缩。
    if (end != null) {
      for (final item in s.removals.values) {
        if (_picked.contains(item.id)) _toggle(item, sweep: true);
      }
    }
    setState(() => _sweep = null);
  }

  /// 起点格决定这次是选还是取消；拖回来时离开范围的格子恢复原状。
  void _sweepTo(int current) {
    final s = _sweep!;
    if (s.current == current) return;
    final first = s.current == null;
    final previous = s.current ?? s.anchor;
    s.current = current;
    final lo = math.min(s.anchor, current), hi = math.max(s.anchor, current);
    // 只处理进出选区的照片，避免每滑过一格就扫描整个相册。
    final retained = previous.clamp(lo, hi);
    final restoreStep = previous < retained ? 1 : -1;
    for (var i = previous; i != retained; i += restoreStep) {
      final item = _items[i];
      if (!s.add) {
        s.removals.remove(item.id);
      } else if (!s.base.contains(item.id) && _picked.contains(item.id)) {
        _toggle(item, sweep: true);
      }
    }
    final step = current >= s.anchor ? 1 : -1;
    final start = first ? s.anchor : retained + step;
    for (var i = start; i != current + step; i += step) {
      final item = _items[i];
      if (s.add) {
        if (!_picked.contains(item.id)) _toggle(item, sweep: true);
      } else if (s.base.contains(item.id)) {
        s.removals[item.id] = item;
      }
    }
    setState(() {});
  }

  void _edgeScroll() {
    final s = _sweep, box = _gridKey.currentContext?.findRenderObject();
    if (s == null || box is! RenderBox) return;
    final top = box.localToGlobal(Offset.zero).dy + _header;
    final bottom = box.localToGlobal(Offset(0, box.size.height)).dy;
    const edge = 48.0;
    // 边缘的照片也能整排横扫。只有往边缘纵向拖动才展开或滚动，
    // 否则网格会在手指下换行，反选时只剩起点被取消。
    final dy = s.point.dy - s.startY;
    double v = 0;
    if (dy < -kTouchSlop && s.point.dy < top + edge) {
      v = -(top + edge - s.point.dy) / 3;
    }
    if (dy > kTouchSlop && s.point.dy > bottom - edge) {
      v = (s.point.dy - (bottom - edge)) / 3;
    }
    if (v == 0) {
      _autoScroll?.cancel();
      _autoScroll = null;
      s.speed = 0;
      return;
    }
    if (v > 0 && !full && s.speed <= 0) _expand();
    s.speed = v;
    _autoScroll ??= Timer.periodic(const Duration(milliseconds: 16), (_) {
      final c = _scroll, sweep = _sweep;
      if (c == null || !c.hasClients || sweep == null) return;
      final p = c.position;
      final next = (p.pixels + sweep.speed).clamp(
        p.minScrollExtent,
        p.maxScrollExtent,
      );
      if (next == p.pixels) return;
      p.jumpTo(next);
      final index = _indexAt(sweep.point);
      if (index != null && index < _items.length) _sweepTo(index);
    });
  }

  // ───────────── 预览 ─────────────

  Future<void> preview(int index) async {
    if (index < 0 || index >= _items.length) return;
    final done = await Navigator.of(context).push<bool>(
      PageRouteBuilder(
        opaque: true,
        transitionDuration: Duration(milliseconds: _calm ? 1 : 200),
        reverseTransitionDuration: Duration(milliseconds: _calm ? 1 : 160),
        pageBuilder: (route, _, _) => aiThemed(
          context,
          (_) => PhotoPreview(
            items: List.of(_items),
            start: index,
            thumbs: widget.thumbs,
            selection: selection,
            onToggle: (item) => _toggle(item, sweep: true),
          ),
        )(route),
        transitionsBuilder: (_, a, _, child) =>
            FadeTransition(opacity: a, child: child),
      ),
    );
    if (done == true && mounted) widget.onDone();
  }

  // ───────────── 界面 ─────────────

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final bg = ios.dark ? const Color(0xff1b1d21) : const Color(0xfff4f4f6);
    return DraggableScrollableSheet(
      controller: widget.controller,
      initialChildSize: widget.instant ? widget.half : 0,
      minChildSize: 0,
      maxChildSize: 1,
      snap: true,
      snapSizes: [widget.half],
      snapAnimationDuration: const Duration(milliseconds: 240),
      builder: (context, scroll) {
        _scroll = scroll;
        return Material(
          color: bg,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(full ? 18 : 22),
            ),
            side: BorderSide(color: ios.separator, width: .5),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              NotificationListener<ScrollUpdateNotification>(
                onNotification: (n) {
                  if (n.metrics.extentAfter < 900) _more();
                  return false;
                },
                child: RawGestureDetector(
                  key: _gridKey,
                  gestures: {
                    HorizontalDragGestureRecognizer:
                        GestureRecognizerFactoryWithHandlers<
                          HorizontalDragGestureRecognizer
                        >(HorizontalDragGestureRecognizer.new, (r) {
                          r
                            ..dragStartBehavior = DragStartBehavior.down
                            ..onStart = _sweepStart
                            ..onUpdate = _sweepUpdate
                            ..onEnd = _sweepEnd
                            ..onCancel = _sweepEnd;
                        }),
                  },
                  child: Listener(
                    // 已识别的横拖收到系统取消事件时也会触发 onEnd，先撤销预览。
                    onPointerCancel: (_) => _sweepEnd(),
                    child: CustomScrollView(
                      controller: scroll,
                      slivers: [
                        SliverPersistentHeader(
                          pinned: true,
                          delegate: _HeaderDelegate(
                            height: _header,
                            child: _headerRow(ios, bg),
                          ),
                        ),
                        ..._body(ios),
                      ],
                    ),
                  ),
                ),
              ),
              if (_albumsOpen)
                Positioned(
                  top: _header,
                  left: 10,
                  width: 240,
                  child: TapRegion(
                    onTapOutside: (_) => setState(() => _albumsOpen = false),
                    child: AiMenuPanel<PhotoAlbum>(
                      entries: [
                        for (final a in _albums)
                          AiMenuEntry(
                            a,
                            a.name,
                            a.id == _album?.id
                                ? Icons.check_rounded
                                : Icons.photo_library_outlined,
                            trailing: '${a.count}',
                          ),
                      ],
                      onSelected: (a) {
                        setState(() {
                          _albumsOpen = false;
                          _album = a;
                        });
                        _reset();
                      },
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _headerRow(IosColors ios, Color bg) {
    final ink = Theme.of(context).colorScheme.onSurface;
    final count = _visibleSelection.length;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => full ? collapseOrClose() : _expand(),
      child: ColoredBox(
        color: bg,
        child: Column(
          children: [
            const SizedBox(height: 7),
            AnimatedOpacity(
              opacity: full ? 0 : 1,
              duration: const Duration(milliseconds: 150),
              child: Container(
                width: 36,
                height: 5,
                decoration: BoxDecoration(
                  color: ios.secondary.withValues(alpha: .35),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 10, 2),
                child: Row(
                  children: [
                    if (full) ...[
                      _roundButton(
                        ios,
                        Icons.keyboard_arrow_down_rounded,
                        '收起',
                        collapseOrClose,
                      ),
                      const SizedBox(width: 8),
                    ],
                    if (_access != PhotoAccess.denied && _album != null)
                      AiPressable(
                        tooltip: '切换相册',
                        onTap: () => setState(() => _albumsOpen = !_albumsOpen),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 6,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 150,
                                ),
                                child: Text(
                                  _album!.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w600,
                                    color: ink,
                                  ),
                                ),
                              ),
                              Icon(
                                Icons.keyboard_arrow_down_rounded,
                                size: 18,
                                color: ios.secondary,
                              ),
                            ],
                          ),
                        ),
                      ),
                    const Spacer(),
                    _OriginalSwitch(
                      value: widget.original,
                      onChanged: widget.onOriginal,
                    ),
                    if (full) ...[
                      const SizedBox(width: 8),
                      AiPressable(
                        tooltip: '完成',
                        onTap: widget.onDone,
                        child: Container(
                          height: 32,
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: ink,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Text(
                            count > 0 ? '完成 $count' : '完成',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: ios.dark ? Colors.black : Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _roundButton(
    IosColors ios,
    IconData icon,
    String tip,
    VoidCallback onTap,
  ) => AiPressable(
    tooltip: tip,
    onTap: onTap,
    child: Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(color: ios.fill, shape: BoxShape.circle),
      child: Icon(
        icon,
        size: 20,
        color: Theme.of(context).colorScheme.onSurface,
      ),
    ),
  );

  List<Widget> _body(IosColors ios) {
    final visible = _visibleSelection;
    final access = _access;
    if (access == null) {
      return const [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(child: CupertinoActivityIndicator()),
        ),
      ];
    }
    if (access == PhotoAccess.denied) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: _PermissionPanel(
            asked: _askedOnce,
            onAllow: () async {
              final again = await widget.library.access();
              if (again == PhotoAccess.denied) {
                await widget.library.openSettings();
              }
              if (mounted) _start();
            },
            onSystemPicker: widget.onSystemPicker,
          ),
        ),
      ];
    }
    final ink = Theme.of(context).colorScheme.onSurface;
    final full = _remaining <= 0;
    return [
      if (access == PhotoAccess.limited)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
            child: Material(
              color: ios.fill,
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () async {
                  await widget.library.manageLimited();
                  if (mounted) _loadAlbums();
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '你只允许咕嘎访问部分照片',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: ios.secondary,
                          ),
                        ),
                      ),
                      Text(
                        '管理',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: ink,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      SliverPadding(
        padding: EdgeInsets.fromLTRB(
          2,
          0,
          2,
          MediaQuery.paddingOf(context).bottom + 24,
        ),
        sliver: SliverGrid(
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 4,
            mainAxisSpacing: 2,
            crossAxisSpacing: 2,
          ),
          delegate: SliverChildBuilderDelegate(childCount: _items.length + 1, (
            context,
            i,
          ) {
            if (i == 0) return _CameraTile(onTap: widget.onCamera);
            final index = i - 1;
            final item = _items[index];
            final order = visible.indexOf(item.id);
            final s = _sweep;
            return MetaData(
              metaData: _TileTag(index),
              behavior: HitTestBehavior.opaque,
              child: PhotoTile(
                key: ValueKey(item.id),
                item: item,
                thumbs: widget.thumbs,
                order: order,
                dim: order < 0 && full,
                sweeping:
                    s != null &&
                    s.current != null &&
                    index >= math.min(s.anchor, s.current!) &&
                    index <= math.max(s.anchor, s.current!),
                burst: _burst == item.id ? _burstTick : null,
                calm: _calm,
                onTap: (rect) => _toggle(item, from: rect),
                onPreview: () => preview(index),
              ),
            );
          }),
        ),
      ),
      if (_items.isEmpty && _end)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 24),
            child: Center(
              child: Text(
                '相册里还没有照片',
                style: TextStyle(color: ios.secondary, fontSize: 13.5),
              ),
            ),
          ),
        ),
    ];
  }
}

class _Sweep {
  _Sweep({
    required this.anchor,
    required this.add,
    required this.base,
    required this.point,
  }) : startY = point.dy;
  final int anchor;
  final bool add;
  final Set<String> base;
  final removals = <String, PhotoItem>{};
  final double startY;
  Offset point;
  int? current;
  double speed = 0;
  bool warned = false;
}

class _TileTag {
  const _TileTag(this.index);
  final int index;
}

class _HeaderDelegate extends SliverPersistentHeaderDelegate {
  _HeaderDelegate({required this.height, required this.child});
  final double height;
  final Widget child;

  @override
  double get minExtent => height;
  @override
  double get maxExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlaps) =>
      child;

  @override
  bool shouldRebuild(_HeaderDelegate old) => true;
}

class _OriginalSwitch extends StatelessWidget {
  const _OriginalSwitch({required this.value, required this.onChanged});
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    return Semantics(
      toggled: value,
      label: '原图',
      child: AiPressable(
        tooltip: value ? '发送原图（长边 4096）' : '发送压缩图',
        onTap: () {
          HapticFeedback.selectionClick();
          onChanged(!value);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: value ? ink : Colors.transparent,
                  border: Border.all(
                    color: value ? ink : ios.secondary,
                    width: 1.4,
                  ),
                ),
                child: value
                    ? Icon(
                        Icons.check_rounded,
                        size: 13,
                        color: ios.dark ? Colors.black : Colors.white,
                      )
                    : null,
              ),
              const SizedBox(width: 6),
              Text(
                '原图',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: ink,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CameraTile extends StatelessWidget {
  const _CameraTile({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    return Semantics(
      button: true,
      label: '拍照',
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            color: ios.fill,
            borderRadius: BorderRadius.circular(3),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.photo_camera_outlined,
                size: 26,
                color: Theme.of(context).colorScheme.onSurface,
              ),
              const SizedBox(height: 2),
              Text('拍照', style: TextStyle(fontSize: 11, color: ios.secondary)),
            ],
          ),
        ),
      ),
    );
  }
}

class _PermissionPanel extends StatelessWidget {
  const _PermissionPanel({
    required this.asked,
    required this.onAllow,
    required this.onSystemPicker,
  });
  final bool asked;
  final VoidCallback onAllow, onSystemPicker;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.fromLTRB(36, 0, 36, 24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            '允许咕嘎读取照片',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: ink,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '只在你挑选时读取，选中的图片才会发给当前 AI 接口。',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: ios.secondary),
          ),
          const SizedBox(height: 14),
          AiPressable(
            onTap: onAllow,
            child: Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: ink,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                asked ? '去设置开启' : '允许访问照片',
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: ios.dark ? Colors.black : Colors.white,
                ),
              ),
            ),
          ),
          TextButton(
            onPressed: onSystemPicker,
            child: Text(
              '改用系统选择器',
              style: TextStyle(fontSize: 13.5, color: ios.secondary),
            ),
          ),
        ],
      ),
    );
  }
}
