part of 'lang_view.dart';

/// 图片、轮播、输入、日期和计时。状态只在本图内流动，不自动发给模型。
const _lifeControls = {'input', 'date', 'timer'};

Widget? _life(
  GugaNode n,
  List<Widget> children,
  ValueChanged<Object?> change, {
  required Set<String> images,
  required Future<Uint8List> Function(String url)? loadImage,
}) => switch (n.type) {
  'image' => _FigureImage(
    src: images.contains(n.str('src')) && loadImage != null ? n.str('src') : '',
    alt: n.str('alt'),
    ratio: n.number('ratio', 2.2).clamp(.4, 3),
    load: loadImage,
  ),
  'carousel' => _carousel(n, children),
  'input' => _FigureInput(n, change),
  'date' => _FigureDate(n, change),
  'timer' => _FigureTimer(n),
  _ => null,
};

Widget _carousel(GugaNode n, List<Widget> children) => LayoutBuilder(
  builder: (context, box) {
    if (children.isEmpty) return const SizedBox.shrink();
    final gap = n.number('gap', 10).clamp(0.0, 40.0);
    final room = box.maxWidth.isFinite ? box.maxWidth : 320.0;
    // 默认露出下一张的边，提示可以横向滑动。
    final width =
        n
            .dim('itemWidth', room)
            ?.clamp(math.min(80.0, room), room)
            .toDouble() ??
        (children.length == 1 ? room : room * .74);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      // 先按固定宽度排出最高一项，再把卡片撑到同高，图片保留自己的比例。
      child: Table(
        defaultColumnWidth: FixedColumnWidth(width + gap),
        columnWidths: {children.length - 1: FixedColumnWidth(width)},
        children: [
          TableRow(
            children: [
              for (final (i, child) in children.indexed)
                TableCell(
                  key: child.key,
                  verticalAlignment: n.children[i].type == 'card'
                      ? TableCellVerticalAlignment.intrinsicHeight
                      : TableCellVerticalAlignment.top,
                  child: Padding(
                    padding: EdgeInsets.only(
                      right: i == children.length - 1 ? 0 : gap,
                    ),
                    child: child,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  },
);

TextStyle _fieldLabel(BuildContext context) => TextStyle(
  fontSize: 13,
  height: 1.4,
  color: IosColors.of(context).secondary,
);

// 只按可用宽度换行，保持每个输入框的父节点和顺序，避免改字号时丢光标或末尾小数点。
Widget _numberFields(GugaNode n, List<Widget> fields, double gap) {
  final requested = n.type == 'grid'
      ? n.number('columns', 2).toInt().clamp(1, 24)
      : fields.length;
  final unit = n.children
      .map((v) => v.str('unit').runes.length)
      .reduce(math.max);
  return LayoutBuilder(
    builder: (context, bounds) {
      final scale = MediaQuery.textScalerOf(context);
      // 两侧内边距、约八位数字和单位。
      final minWidth =
          26 + scale.scale(15.5) * 4.5 + math.min(88, scale.scale(13) * unit);
      final available = bounds.hasBoundedWidth
          ? bounds.maxWidth
          : (minWidth + gap) * requested - gap;
      final columns = ((available + gap) / (minWidth + gap)).floor().clamp(
        1,
        requested,
      );
      final width = (available - gap * (columns - 1)) / columns;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        crossAxisAlignment: WrapCrossAlignment.end,
        children: [
          for (final field in fields)
            SizedBox(key: field.key, width: width, child: field),
        ],
      );
    },
  );
}

class _FigureInput extends StatefulWidget {
  const _FigureInput(this.node, this.change);
  final GugaNode node;
  final ValueChanged<Object?> change;
  @override
  State<_FigureInput> createState() => _FigureInputState();
}

class _FigureInputState extends State<_FigureInput> {
  late String _committed = _shown(widget.node);
  late final _text = TextEditingController(text: _committed)
    ..addListener(_edit);
  bool get _numeric => widget.node.str('type') == 'number';

  // 首次点击预填数字即可替换。之后点按应能移动光标，组字时也不改选区。
  bool _initialNumber = true;

  void _selectInitialNumber() {
    if (!_initialNumber || !_text.value.composing.isCollapsed) return;
    _initialNumber = false;
    _text.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _text.text.length,
    );
  }

  // 组字时不要让表达式改写拼音。提交时可能只清除了 composing，
  // 文本没有变化，TextField.onChanged 收不到这一次通知。
  void _edit() {
    if (!_text.value.composing.isCollapsed || _committed == _text.text) return;
    _initialNumber = false;
    _committed = _text.text;
    widget.change(_parse(_committed));
  }

  static String _shown(GugaNode n) {
    final v = n.props['value'];
    // 可编辑数值必须能原样解析回去，不能先按读数的显示精度取整。
    if (v is num && n.str('type') == 'number') return _short(v);
    return v is num
        ? gugaDisplay(v, digits: 6)
        : v is String
        ? v
        : '';
  }

  Object? _parse(String raw) {
    if (!_numeric) return raw;
    final v = num.tryParse(raw.trim());
    return v != null && v.isFinite ? v : null;
  }

  @override
  void didUpdateWidget(_FigureInput old) {
    super.didUpdateWidget(old);
    // 正在键入的内容（如 “3.”）与状态等值时不回写，避免打断输入。
    if (_text.value.composing.isCollapsed &&
        !_sameValue(_parse(_text.text), widget.node.props['value']) &&
        !_sameValue(old.node.props['value'], widget.node.props['value'])) {
      _committed = _shown(widget.node);
      _text.text = _committed;
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.node, ios = IosColors.of(context);
    final label = n.str('label');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: 5,
      children: [
        if (label.isNotEmpty) Text(label, style: _fieldLabel(context)),
        TextField(
          controller: _text,
          // 数值输入时给后续参数和联动读数留出键盘上方的空间。
          scrollPadding: _numeric
              ? EdgeInsets.fromLTRB(
                  20,
                  22 + MediaQuery.textScalerOf(context).scale(20),
                  20,
                  96 + 6 * MediaQuery.textScalerOf(context).scale(15),
                )
              : const EdgeInsets.all(20),
          onTap: _numeric && n.events.containsKey('onChange')
              ? _selectInitialNumber
              : null,
          maxLength: 200,
          maxLengthEnforcement:
              MaxLengthEnforcement.truncateAfterCompositionEnds,
          readOnly: !n.events.containsKey('onChange'),
          enableSuggestions: false,
          autocorrect: false,
          keyboardType: _numeric
              ? const TextInputType.numberWithOptions(
                  decimal: true,
                  signed: true,
                )
              : TextInputType.text,
          onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
          style: const TextStyle(fontSize: 15.5),
          decoration: InputDecoration(
            isDense: true,
            counterText: '',
            hintText: n.str('placeholder', _numeric ? '输入数字' : '输入内容'),
            hintStyle: TextStyle(color: ios.secondary),
            suffix: n.str('unit').isEmpty
                ? null
                : ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 88),
                    child: Text(
                      n.str('unit'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _fieldLabel(context),
                    ),
                  ),
            filled: true,
            fillColor: ios.fill,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 13,
              vertical: 11,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ],
    );
  }
}

class _FigureDate extends StatelessWidget {
  const _FigureDate(this.node, this.change);
  final GugaNode node;
  final ValueChanged<Object?> change;

  static String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final value = gugaDate(node.props['value']);
    final min = gugaDate(node.props['min']), max = gugaDate(node.props['max']);
    const week = ['一', '二', '三', '四', '五', '六', '日'];
    return IosPressable(
      pressedScale: .985,
      onTap: !node.events.containsKey('onChange')
          ? null
          : () async {
              FocusManager.instance.primaryFocus?.unfocus();
              final now = DateTime.now();
              var picked = await showIosDatePicker(
                context,
                initial: value ?? now,
                title: node.str('label', '选择日期'),
              );
              if (picked == null || !context.mounted) return;
              picked = DateTime.utc(picked.year, picked.month, picked.day);
              if (min != null && picked.isBefore(min)) picked = min;
              if (max != null && picked.isAfter(max)) picked = max;
              change(_iso(picked));
            },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
        decoration: BoxDecoration(
          color: ios.fill,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Text(node.str('label', '日期'), style: const TextStyle(fontSize: 15)),
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: [
                Flexible(
                  child: Text(
                    value == null
                        ? '选择日期'
                        : '${value.year}年${value.month}月${value.day}日 周${week[value.weekday - 1]}',
                    style: TextStyle(
                      fontSize: 15,
                      color: value == null ? ios.secondary : null,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                _icon('calendar', ios.secondary, 17),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _FigureTimer extends StatefulWidget {
  const _FigureTimer(this.node);
  final GugaNode node;
  @override
  State<_FigureTimer> createState() => _FigureTimerState();
}

class _FigureTimerState extends State<_FigureTimer>
    with WidgetsBindingObserver, AutomaticKeepAliveClientMixin {
  Timer? _tick;
  DateTime? _end;
  bool _copiedRun = false;
  late Duration left = total;
  String get path => widget.node.path;
  _TimerReading get readingState => (left: left, end: _end);
  bool get running => _end != null;
  @override
  // 暂停或在屏外到点也保留读数，复位后再允许列表回收。
  bool get wantKeepAlive => running || left != total;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final saved = context
        .findAncestorStateOfType<_FigurePageState>()
        ?.timers
        .remove(widget.node.path);
    if (saved != null) {
      left = saved.left;
      _end = saved.end;
      if (running) {
        // 原图仍按原截止时刻提醒，副本到点不重复震动。
        _copiedRun = true;
        _schedule();
      }
      updateKeepAlive();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!running) return;
    if (state == AppLifecycleState.resumed) {
      _update();
      if (running && _tick == null) _schedule();
    } else {
      _tick?.cancel();
      _tick = null;
    }
  }

  Duration get total {
    final n = widget.node;
    final seconds = n.number('minutes') * 60 + n.number('seconds');
    return Duration(seconds: seconds.round().clamp(1, 24 * 3600));
  }

  @override
  void didUpdateWidget(_FigureTimer old) {
    super.didUpdateWidget(old);
    final n = widget.node, o = old.node;
    if (n.str('label') != o.str('label') ||
        n.number('minutes') != o.number('minutes') ||
        n.number('seconds') != o.number('seconds')) {
      left = total;
      _stop();
    }
  }

  void _stop() {
    _tick?.cancel();
    _tick = null;
    _end = null;
    updateKeepAlive();
  }

  // 按截止时刻计算，切到后台再回来仍准确。
  void _schedule() {
    final start = left;
    const interval = Duration(milliseconds: 250);
    _tick = Timer.periodic(interval, (t) => _update(start - interval * t.tick));
  }

  Duration _remaining() {
    final rest = _end!.difference(DateTime.now());
    return rest.isNegative
        ? Duration.zero
        : rest > left
        ? left
        : rest;
  }

  void _update([Duration? elapsedRemaining]) {
    var rest = _remaining();
    // 设备系统时钟回拨时仍按计时器已经走过的时长递减。
    if (elapsedRemaining != null && elapsedRemaining < rest) {
      rest = elapsedRemaining;
    }
    setState(() {
      left = rest.isNegative ? Duration.zero : rest;
      if (left == Duration.zero) _stop();
    });
    if (!running && !_copiedRun) HapticFeedback.heavyImpact();
  }

  void _toggle() {
    HapticFeedback.selectionClick();
    setState(() {
      if (running) {
        left = _remaining();
        return _stop();
      }
      if (left == Duration.zero) left = total;
      _copiedRun = false;
      _end = DateTime.now().add(left);
      updateKeepAlive();
      _schedule();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final ios = IosColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    final done = left == Duration.zero;
    final seconds = (left.inMilliseconds / 1000).ceil();
    String two(int v) => '$v'.padLeft(2, '0');
    final clock = seconds >= 3600
        ? '${seconds ~/ 3600}:${two(seconds ~/ 60 % 60)}:${two(seconds % 60)}'
        : '${two(seconds ~/ 60)}:${two(seconds % 60)}';
    Widget round(IconData icon, String label, VoidCallback? tap, bool main) =>
        Semantics(
          button: true,
          label: label,
          enabled: tap != null,
          onTap: tap,
          excludeSemantics: true,
          child: IosPressable(
            pressedScale: .9,
            onTap: tap,
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: main ? ink : ios.fill,
              ),
              child: Icon(
                icon,
                size: 22,
                color: main
                    ? (ios.dark ? ios.page : Colors.white)
                    : tap == null
                    ? ios.chevron
                    : ink,
              ),
            ),
          ),
        );
    final ring = SizedBox.square(
      dimension: 58,
      child: CircularProgressIndicator(
        value: left.inMilliseconds / total.inMilliseconds,
        strokeWidth: 5,
        strokeCap: StrokeCap.round,
        backgroundColor: ios.fill,
        color: _chartColor(context, 0),
      ),
    );
    final reading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            clock,
            style: const TextStyle(
              fontSize: 26,
              height: 1.15,
              fontWeight: FontWeight.w700,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
        Semantics(
          liveRegion: done,
          child: Text(
            done ? '时间到' : widget.node.str('label', running ? '进行中' : '计时'),
            style: done
                ? _fieldLabel(
                    context,
                  ).copyWith(color: ink, fontWeight: FontWeight.w600)
                : _fieldLabel(context),
          ),
        ),
      ],
    );
    final controls = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 12,
      children: [
        round(
          Icons.replay_rounded,
          '重新计时',
          left == total && !running
              ? null
              : () => setState(() {
                  left = total;
                  _stop();
                }),
          false,
        ),
        round(
          running ? Icons.pause_rounded : Icons.play_arrow_rounded,
          running ? '暂停' : '开始计时',
          _toggle,
          true,
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final compact =
            box.maxWidth <
            195 +
                MediaQuery.textScalerOf(
                  context,
                ).scale(seconds >= 3600 ? 108 : 72);
        if (compact) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 10,
            children: [
              Row(
                spacing: 12,
                children: [
                  if (box.maxWidth >= 150) ring,
                  Expanded(child: reading),
                ],
              ),
              FittedBox(fit: BoxFit.scaleDown, child: controls),
            ],
          );
        }
        return Row(
          spacing: 14,
          children: [
            ring,
            Expanded(child: reading),
            controls,
          ],
        );
      },
    );
  }
}

/// 仅在当前聊天页复用已显示的缩略图。临时对话的 session 为 null。
class FigureThumbnailScope extends StatefulWidget {
  const FigureThumbnailScope({
    super.key,
    required this.session,
    required this.active,
    this.approved,
    required this.child,
  });

  final String? session;
  final bool active;

  /// 滚出屏幕的旧图是否仍有授权。屏幕内的图还须通过各自消息的地址检查。
  final bool Function(String url)? approved;
  final Widget child;

  @override
  State<FigureThumbnailScope> createState() => _FigureThumbnailScopeState();
}

class _FigureThumbnailScopeState extends State<FigureThumbnailScope> {
  late _Thumbnails? _cache = _create();

  _Thumbnails? _create() => widget.active && widget.session != null
      ? _Thumbnails(widget.approved)
      : null;

  @override
  void didUpdateWidget(FigureThumbnailScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.session != oldWidget.session ||
        widget.active != oldWidget.active) {
      _cache?.close();
      _cache = _create();
    } else {
      _cache?.prune(widget.approved);
    }
  }

  @override
  void dispose() {
    _cache?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _ThumbnailAccess(
    cache: _cache,
    active: widget.active,
    child: widget.child,
  );
}

class _ThumbnailAccess extends InheritedWidget {
  const _ThumbnailAccess({
    required this.cache,
    required this.active,
    required super.child,
  });

  final _Thumbnails? cache;
  final bool active;

  @override
  bool updateShouldNotify(_ThumbnailAccess old) =>
      old.cache != cache || old.active != active;
}

class _Thumbnail extends ResizeImage {
  _Thumbnail(Uint8List bytes)
    : super(
        MemoryImage(bytes),
        width: 1080,
        height: 1620,
        policy: ResizeImagePolicy.fit,
      );

  Uint8List get bytes => (imageProvider as MemoryImage).bytes;
}

/// 只保留已滚出且成功解码的预览键。像素仍由 Flutter 的 ImageCache 管理，
/// 内存紧张时系统可提前逐出。原图仅在用户放大时解码，不在这里保留。
class _Thumbnails {
  _Thumbnails(this._approved);
  bool Function(String)? _approved;
  final _saved = <String, ({_Thumbnail image, int pixels})>{};
  final _previews = Expando<_Thumbnail>();

  // 在同一会话显示多次时共用一次解码。用字节视图区分全屏副本的缓存键，
  // 不复制内容，也不阻止下载缓存淘汰后释放原字节。
  _Thumbnail preview(Uint8List bytes) =>
      _previews[bytes] ??= _Thumbnail(Uint8List.sublistView(bytes));

  void prune(bool Function(String)? approved) {
    _approved = approved;
    for (final url in _saved.keys.toList()) {
      if (approved?.call(url) != true) _drop(url);
    }
  }

  void close() => prune(null);

  void _drop(String url) {
    unawaited(_saved.remove(url)!.image.evict());
  }

  // 保留到下次滚出或淘汰，同一屏的重复图片也能在首帧取到。
  _Thumbnail? lookup(String url) =>
      _approved?.call(url) == true ? _saved[url]?.image : null;

  void forget(String url, _Thumbnail image) {
    if (_saved[url]?.image == image) _saved.remove(url);
  }

  bool save(String url, _Thumbnail image, int pixels) {
    if (pixels == 0 || _approved?.call(url) != true) return false;
    final old = _saved.remove(url);
    if (old != null && old.image != image) unawaited(old.image.evict());
    _saved[url] = (image: image, pixels: pixels);
    var total = 0, bytes = 0;
    for (final entry in _saved.values) {
      total += entry.pixels;
      bytes += entry.image.bytes.length;
    }
    // 解码帧约 8 MB。限制预览键关联的压缩字节，避免额外延长大图寿命。
    while (_saved.length > 4 || total > 2000000 || bytes > 4 * 1024 * 1024) {
      final oldest = _saved.entries.first;
      total -= oldest.value.pixels;
      bytes -= oldest.value.image.bytes.length;
      _drop(oldest.key);
    }
    return true;
  }
}

class _FigureImage extends StatefulWidget {
  const _FigureImage({
    required this.src,
    required this.alt,
    required this.ratio,
    required this.load,
  });

  /// 空串表示地址不是本轮由应用取得的，只显示说明文字。
  final String src, alt;
  final double ratio;
  final Future<Uint8List> Function(String url)? load;
  @override
  State<_FigureImage> createState() => _FigureImageState();
}

class _FigureImageState extends State<_FigureImage> {
  Future<Uint8List>? _bytes;
  _Thumbnail? _preview;
  bool _loading = false;
  int _pixels = 0;
  (_Thumbnails?, String)? _request;

  void _forget({bool leaving = false}) {
    final preview = _preview;
    if (preview == null) return;
    _preview = null;
    final (cache, url) = _request!;
    if (!leaving || cache?.save(url, preview, _pixels) != true) {
      cache?.forget(url, preview);
      unawaited(preview.evict());
    }
    _pixels = 0;
  }

  void _start(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<_ThumbnailAccess>();
    final cache = scope?.cache;
    final url = scope?.active == false ? '' : widget.src;
    if (_request == (cache, url)) return;
    _forget();
    _request = (cache, url);
    _loading = url.isNotEmpty;
    if (_loading) _preview = cache?.lookup(url);
    _bytes = !_loading || _preview != null
        ? null
        : Future.sync(() => widget.load!(url));
  }

  @override
  void dispose() {
    _forget(leaving: true);
    super.dispose();
  }

  Widget _empty(BuildContext context, {bool loading = false}) => Center(
    child: loading
        ? const SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Icon(
            Icons.image_not_supported_outlined,
            size: 24,
            color: IosColors.of(context).secondary,
          ),
  );

  Future<void> _zoom(Uint8List bytes) async {
    final original = MemoryImage(bytes);
    final alt = widget.alt;
    try {
      await Navigator.of(context, rootNavigator: true).push(
        PageRouteBuilder<void>(
          opaque: false,
          barrierColor: Colors.black,
          pageBuilder: (context, a, b) => FadeTransition(
            opacity: a,
            child: GestureDetector(
              onTap: () => Navigator.pop(context),
              child: InteractiveViewer(
                maxScale: 5,
                child: Center(
                  child: Image(
                    image: original,
                    semanticLabel: alt,
                    errorBuilder: (context, _, _) => _empty(context),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    } finally {
      await original.evict();
    }
  }

  @override
  Widget build(BuildContext context) {
    _start(context);
    final ios = IosColors.of(context);
    final host = Uri.tryParse(widget.src)?.host ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: 5,
      children: [
        AspectRatio(
          aspectRatio: widget.ratio,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: ColoredBox(
              color: ios.fill,
              child: FutureBuilder<Uint8List>(
                key: ValueKey(_request),
                future: _bytes,
                initialData: _preview?.bytes,
                builder: (context, state) {
                  final bytes = state.data;
                  if (bytes == null) {
                    _loading = _bytes != null && !state.hasError;
                    return _empty(context, loading: _loading);
                  }
                  return GestureDetector(
                    onTap: () => _zoom(bytes),
                    child: Image(
                      image: _preview ??=
                          _request!.$1?.preview(bytes) ?? _Thumbnail(bytes),
                      fit: BoxFit.cover,
                      width: double.infinity,
                      height: double.infinity,
                      excludeFromSemantics: true,
                      frameBuilder: (context, child, frame, _) {
                        _loading = frame == null;
                        if (_loading) return _empty(context, loading: true);
                        if (child case RawImage(image: final image?)) {
                          _pixels = image.width * image.height;
                        }
                        return Semantics(
                          container: true,
                          image: true,
                          label: widget.alt,
                          child: child,
                        );
                      },
                      errorBuilder: (context, _, _) {
                        _loading = false;
                        return _empty(context);
                      },
                    ),
                  );
                },
              ),
            ),
          ),
        ),
        if (widget.alt.isNotEmpty || host.isNotEmpty)
          Text(
            [widget.alt, host].where((s) => s.isNotEmpty).join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, height: 1.4, color: ios.secondary),
          ),
      ],
    );
  }
}
