import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../../ui.dart';
import '../ai_theme.dart';
import '../glass.dart' show AiPressable;
import 'document.dart';
import 'pdf_preview.dart';

// 不进入全局图片缓存，页面退出时由调用者立即释放。
Future<ui.Image> _decodePage(Uint8List jpeg) async {
  final codec = await ui.instantiateImageCodec(jpeg);
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

/// 只回看授权范围内的一页，不能从预览进入选页器或重新授权文件。
Future<void> previewPdfSource(
  BuildContext context,
  int page,
  SelectedDocument? Function() current,
) async {
  if (current() == null) return;
  ui.Image? image;
  var closed = false;
  Future<void> load() async {
    try {
      final bytes = await current()?.pageReader?.call(page);
      if (closed || bytes == null || current() == null) return;
      final frame = await _decodePage(bytes);
      if (closed || current() == null) {
        frame.dispose();
        return;
      }
      image = frame;
    } catch (_) {
      // 渲染失败只提示用户，不显示可能带有材料内容的系统错误。
    }
  }

  final loading = load();
  final route = aiRoute<void>(
    context,
    (_) => IosGroupedPage(
      title: '第 $page 页',
      body: FutureBuilder<void>(
        future: loading,
        builder: (_, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CupertinoActivityIndicator());
          }
          if (image == null || current() == null) {
            return const Center(child: Text('页图预览失败'));
          }
          return InteractiveViewer(
            maxScale: 6,
            child: SizedBox.expand(
              child: RawImage(image: image, fit: BoxFit.contain),
            ),
          );
        },
      ),
    ),
  );
  final watch = Timer.periodic(const Duration(milliseconds: 200), (_) {
    if (route.isActive && current() == null) {
      route.navigator?.removeRoute(route);
    }
  });
  try {
    await Navigator.of(context).push(route);
    await route.completed;
  } finally {
    closed = true;
    watch.cancel();
    image?.dispose();
  }
}

/// 从草稿调整范围。取消时保留原选择，页码始终按原件第 1 页起算。
Future<PdfPageSelection?> pickPdfPages(
  BuildContext context, {
  required Uint8List original,
  required SelectedDocument document,
  required bool Function() active,
  required int limit,
}) async {
  if (!active()) return null;
  final result = await Navigator.of(context).push(
    aiRoute<PdfPageSelection>(
      context,
      (_) => _Picker(original, document, active, limit),
    ),
  );
  return active() ? result : null;
}

class _Picker extends StatefulWidget {
  const _Picker(this.original, this.document, this.active, this.limit);

  final Uint8List original;
  final SelectedDocument document;
  final bool Function() active;
  final int limit;

  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  static const _batch = 9;
  static const _few = 80;
  final _input = TextEditingController();
  late final _chosen = widget.document.pageImages.keys.toSet();
  final _target = GlobalKey();
  late final _lengths = {
    for (var i = 0; i < widget.document.length; i++)
      widget.document[i].source: widget.document[i].text.trim().runes.length,
  };
  late final _hasText = _lengths.values.any((n) => n > 0);
  late final _short = _lengths.keys.where((p) => _lengths[p]! < _few).toList();
  late final _all = _lengths.keys.toList();
  late final Timer _watch;
  late final ModalRoute<Object?> _route;
  bool _filter = false, _loading = false, _saving = false;
  int _start = 0, _request = 0;
  int? _jumpTo, _zoom;
  String? _notice;
  List<ui.Image>? _images;
  ui.Image? _detail;

  bool get _active => mounted && _route.isActive && widget.active();
  List<int> get _pages => _filter ? _short : _all;
  List<int> get _visible => _pages.skip(_start).take(_batch).toList();

  @override
  void initState() {
    super.initState();
    _watch = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (_route.isActive && !widget.active()) {
        _route.navigator?.removeRoute(_route);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_request == 0) {
      _route = ModalRoute.of(context)!;
      _request++;
      _load();
    }
  }

  void _release() {
    for (final image in _images ?? const <ui.Image>[]) {
      image.dispose();
    }
    _images = null;
  }

  @override
  void dispose() {
    _watch.cancel();
    _input.dispose();
    _detail?.dispose();
    _release();
    super.dispose();
  }

  // 一次只进一个系统渲染请求。连续跳页只取最新目标，旧请求完成后直接释放。
  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    while (_active) {
      final ticket = _request;
      final pages = _visible;
      final page = _zoom;
      if (page == null && _images != null) break;
      List<Uint8List>? bytes;
      if (page != null) {
        final image = await renderPdfPreview(widget.original, page);
        if (image != null) bytes = [image];
      } else {
        bytes = await renderPdfPreviews(widget.original, pages);
      }
      if (!_active || ticket != _request) continue;
      final frames = <ui.Image>[];
      try {
        // RawImage 只在当前画面持有已解码页，不把 PDF 内容放入全局图片缓存。
        for (final jpeg in bytes ?? const <Uint8List>[]) {
          if (!_active || ticket != _request) break;
          frames.add(await _decodePage(jpeg));
        }
      } catch (_) {
        bytes = null;
      }
      if (bytes != null && _active && ticket == _request) {
        if (page == null) {
          _images = frames;
        } else {
          _detail = frames.single;
        }
      } else {
        for (final image in frames) {
          image.dispose();
        }
      }
      if (!_active || ticket != _request) continue;
      break;
    }
    if (!_active) return;
    setState(() => _loading = false);
    if (_jumpTo == null) return;
    final ticket = _request;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _target.currentContext;
      if (_active && ticket == _request && target != null) {
        Scrollable.ensureVisible(target, alignment: .25);
      }
    });
  }

  void _show({int start = 0, bool? filter, int? jump, int? zoom}) {
    if (_saving || !_active) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _request++;
      // 放大时保留当前一屏。返回不重复读文件，切组才释放这批缩略图。
      if (zoom == null && _zoom == null) _release();
      _detail?.dispose();
      _detail = null;
      _input.clear();
      _notice = null;
      _filter = filter ?? _filter;
      _start = start;
      _jumpTo = jump;
      _zoom = zoom;
    });
    _load();
  }

  void _jump() {
    final page = int.tryParse(_input.text.trim());
    final index = page == null ? -1 : _all.indexOf(page);
    if (index < 0) {
      setState(() => _notice = '请输入 1 到 ${_all.length} 的页码');
      return;
    }
    _show(start: index ~/ _batch * _batch, filter: false, jump: page);
  }

  void _toggle(int page) {
    if (!_active || _saving) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _notice = null;
      if (_chosen.remove(page)) return;
      if (widget.limit == 0) {
        _notice = '手选页图需要附件名额，请先移除其他附件';
      } else if (_chosen.length < widget.limit) {
        _chosen.add(page);
      } else {
        _notice = '最多可选 ${widget.limit} 张，请先取消一页';
      }
    });
  }

  void _chooseWhole() {
    if (!_active || !_route.isCurrent || _saving) return;
    Navigator.pop(context, const PdfPageSelection.all());
  }

  Future<void> _confirm() async {
    if (_saving || !_active) return;
    if (_chosen.isEmpty) {
      if (_hasText) Navigator.pop(context, const PdfPageSelection.manual({}));
      return;
    }
    if (_loading) return;
    setState(() {
      _saving = true;
      _notice = null;
    });
    final result = <int, Uint8List>{};
    var size = 0;
    for (final page in _chosen.toList()..sort()) {
      final jpeg = await renderPdfPreview(widget.original, page);
      if (!_active) return;
      if (jpeg == null || (size += jpeg.length) > 4 * 1024 * 1024) {
        setState(() {
          _saving = false;
          _notice = jpeg == null
              ? '第 $page 页生成失败，请重试或取消该页'
              : '页图合计超过 4 MB，请减少页数';
        });
        return;
      }
      result[page] = jpeg;
    }
    // 渲染期间若有别的页面盖上来，不替用户关闭那个页面或继续导入。
    if (_route.isCurrent) {
      _route.navigator?.pop(PdfPageSelection.manual(result));
    } else {
      _route.navigator?.removeRoute(_route);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final color = Theme.of(context).colorScheme;
    final zoom = _zoom;
    final selected = _chosen.length;
    final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
    final allLabel = '整份图文 · 全 ${_all.length} 页';
    final wholeFirst = selected == 0 && zoom == null;
    final disabled =
        _saving || (zoom != null ? _detail == null : selected > 0 && _loading);
    void back() => _show(start: _start, jump: zoom);
    final label = zoom != null
        ? '${_chosen.contains(zoom) ? "取消选择" : "选择"}第 $zoom 页'
        : _saving
        ? '正在生成页图…'
        : selected > 0
        ? '加入 $selected 张页图'
        : allLabel;
    return PopScope<PdfPageSelection>(
      canPop: zoom == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && zoom != null) back();
      },
      child: IosGroupedPage(
        title: zoom == null ? '选择 PDF 页图' : '第 $zoom 页',
        showBack: zoom != null,
        onBack: back,
        actions: [IosTextButton('取消', onPressed: () => Navigator.pop(context))],
        maxWidth: 720,
        body: LayoutBuilder(
          builder: (context, bounds) {
            final compact = bounds.maxHeight < 310;
            final hint =
                _notice ??
                (zoom != null
                    ? '双指缩放查看细节'
                    : _filter
                    ? '每页少于 $_few 字 · 页图仅本轮使用'
                    : widget.limit == 0
                    ? '附件已满，不能单独添加页图'
                    : _hasText
                    ? '默认附全文和所有页图。也可只选 ${widget.limit} 张以内的页图。'
                    : '没有文字层 · 可手选 ${widget.limit} 张或发送整份图文');
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Column(
                children: [
                  if (zoom == null) ...[
                    _search(ios, color),
                    if (!compact || !typing) _pager(),
                  ],
                  Expanded(
                    child: typing && _notice != null && compact
                        ? SingleChildScrollView(
                            child: Text(
                              hint,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: color.error),
                            ),
                          )
                        : _content(ios, color),
                  ),
                  if (!compact || _notice != null && !typing)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Semantics(
                        liveRegion: _notice != null,
                        child: Text(
                          hint,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: _notice == null
                                ? ios.secondary
                                : color.error,
                          ),
                        ),
                      ),
                    ),
                  if (!typing && zoom == null && (_hasText || selected > 0))
                    IosTextButton(
                      wholeFirst ? '只用文字' : allLabel,
                      onPressed: _saving
                          ? null
                          : wholeFirst
                          ? _confirm
                          : _chooseWhole,
                    ),
                  if (!typing || !compact)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: AiPressable(
                        onTap: disabled
                            ? null
                            : wholeFirst
                            ? _chooseWhole
                            : zoom == null
                            ? _confirm
                            : () => _toggle(zoom),
                        scale: .97,
                        child: Container(
                          alignment: Alignment.center,
                          constraints: const BoxConstraints(minHeight: 48),
                          padding: const EdgeInsets.symmetric(vertical: 9),
                          decoration: BoxDecoration(
                            color: color.onSurface,
                            borderRadius: BorderRadius.circular(24),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (_saving) ...[
                                CupertinoActivityIndicator(
                                  color: color.surface,
                                ),
                                const SizedBox(width: 8),
                              ],
                              Flexible(
                                child: Text(
                                  label,
                                  style: TextStyle(
                                    color: color.surface,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _search(IosColors ios, ColorScheme color) => Row(
    children: [
      Expanded(
        child: CupertinoTextField(
          controller: _input,
          enabled: !_saving,
          placeholder: '页码',
          placeholderStyle: TextStyle(color: ios.secondary),
          style: TextStyle(color: color.onSurface, fontSize: 16),
          decoration: BoxDecoration(
            color: ios.cell,
            borderRadius: BorderRadius.circular(13),
          ),
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.go,
          onSubmitted: (_) => _jump(),
          onTapOutside: (_) => FocusScope.of(context).unfocus(),
        ),
      ),
      IosTextButton('跳转', onPressed: _saving ? null : _jump),
      Semantics(
        selected: _filter,
        child: AiPressable(
          onTap: _saving || _short.isEmpty
              ? null
              : () => _show(filter: !_filter),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: _filter ? color.primary : ios.cell,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                Icon(
                  _filter ? Icons.check_rounded : Icons.filter_list_rounded,
                  size: 18,
                  color: _filter ? color.onPrimary : color.onSurface,
                ),
                const SizedBox(width: 4),
                Text(
                  '少字页',
                  style: TextStyle(
                    fontSize: 14,
                    color: _filter ? color.onPrimary : color.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ],
  );

  Widget _pager() {
    final end = _start + _visible.length;
    return Row(
      children: [
        _icon(
          '上一组',
          Icons.chevron_left_rounded,
          _start == 0 || _saving ? null : () => _show(start: _start - _batch),
        ),
        Expanded(
          child: Text(
            '${_start + 1}–$end / ${_pages.length}',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 14),
          ),
        ),
        _icon(
          '下一组',
          Icons.chevron_right_rounded,
          end >= _pages.length || _saving ? null : () => _show(start: end),
        ),
      ],
    );
  }

  Widget _icon(String label, IconData icon, VoidCallback? action) =>
      AiPressable(
        tooltip: label,
        onTap: action,
        child: SizedBox.square(dimension: 44, child: Icon(icon, size: 22)),
      );

  Widget _content(IosColors ios, ColorScheme color) {
    if (_loading) return const Center(child: CupertinoActivityIndicator());
    final images = _images;
    if (images == null || _zoom != null && _detail == null) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('页图预览失败'),
              IosTextButton(
                '重试',
                onPressed: () => _show(start: _start, zoom: _zoom),
              ),
            ],
          ),
        ),
      );
    }
    if (_zoom != null) {
      return InteractiveViewer(
        maxScale: 6,
        child: SizedBox.expand(
          child: RawImage(image: _detail, fit: BoxFit.contain),
        ),
      );
    }
    final pages = _visible;
    return LayoutBuilder(
      builder: (context, box) {
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final count = (box.maxWidth / (116 * scale)).floor().clamp(2, 5);
        final width = (box.maxWidth - 10 * (count - 1)) / count;
        return SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final (index, page) in pages.indexed)
                SizedBox(
                  key: _jumpTo == page ? _target : ValueKey(page),
                  width: width,
                  child: _tile(ios, color, page, images[index]),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _tile(IosColors ios, ColorScheme color, int page, ui.Image image) {
    final checked = _chosen.contains(page);
    final count = _lengths[page]!;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: ios.cell,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(
          color: checked ? color.primary : ios.separator,
          width: checked ? 2 : .5,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
        child: Column(
          children: [
            Semantics(
              checked: checked,
              child: AiPressable(
                radius: 10,
                scale: .97,
                onTap: _saving ? null : () => _toggle(page),
                child: Column(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: AspectRatio(
                        aspectRatio: .8,
                        child: RawImage(image: image, fit: BoxFit.contain),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          checked
                              ? Icons.check_circle_rounded
                              : Icons.circle_outlined,
                          size: 20,
                          color: checked ? color.primary : ios.secondary,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              '第 $page 页',
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      count == 0 ? '无文字' : '$count 字',
                      style: TextStyle(fontSize: 12, color: ios.secondary),
                    ),
                  ),
                ),
                _icon(
                  '放大第 $page 页',
                  Icons.zoom_in_rounded,
                  _saving ? null : () => _show(start: _start, zoom: page),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
