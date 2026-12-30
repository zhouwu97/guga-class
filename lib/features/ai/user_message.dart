import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ios.dart';
import 'files/photo_drawer.dart' show ImageViewer;
import 'glass.dart';
import 'turn_input.dart' show ChatImageRef;

class UserMessage extends StatefulWidget {
  const UserMessage({
    super.key,
    required this.text,
    required this.sentAt,
    required this.onEdit,
    this.pdfScope,
    this.onResend,
    this.images = const [],
    this.loadImage,
  });

  final String text;
  final String? pdfScope;
  final int? sentAt;
  final VoidCallback? onEdit;
  final VoidCallback? onResend;

  /// 随消息发出的图片，按发送顺序。
  final List<ChatImageRef> images;
  final Future<Uint8List?> Function(String id)? loadImage;

  @override
  State<UserMessage> createState() => _UserMessageState();
}

class _UserMessageState extends State<UserMessage> {
  Timer? _copied;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    _copied?.cancel();
    setState(() {
      _copied = Timer(const Duration(milliseconds: 1500), () {
        setState(() => _copied = null);
      });
    });
  }

  @override
  void dispose() {
    _copied?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final time = widget.sentAt;
    final color = ios.dark ? ios.secondary : const Color(0xff73767b);
    // 选择范围只用于确认这次发送的内容，不参与正文选择和复制。
    final text = SelectableText(
      widget.text,
      style: const TextStyle(fontSize: 16, height: 1.45),
    );
    final action = IconButton.styleFrom(
      foregroundColor: color,
      disabledForegroundColor: color.withValues(alpha: .4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
      fixedSize: const Size.square(36),
      minimumSize: const Size.square(36),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (widget.images.isNotEmpty && widget.loadImage != null) ...[
          SentImages(images: widget.images, load: widget.loadImage!),
          if (widget.text.isNotEmpty) const SizedBox(height: 6),
        ],
        if (widget.text.isNotEmpty || widget.images.isEmpty)
          Container(
            margin: const EdgeInsets.only(left: 48),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
            decoration: BoxDecoration(
              color: ios.dark
                  ? const Color(0xff2c2d30)
                  : const Color(0xfff2f2f2),
              borderRadius: BorderRadius.circular(23),
            ),
            // 早期的纯图片记录可能只有 hasImages，没有能回读的图片编号。
            child: widget.text.isEmpty
                ? Text('图片不可用', style: TextStyle(color: color, fontSize: 14))
                : widget.pdfScope == null
                ? text
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      text,
                      const SizedBox(height: 5),
                      SelectionContainer.disabled(
                        child: Text(
                          widget.pdfScope!,
                          style: TextStyle(
                            color: ios.secondary,
                            fontSize: 13,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        TooltipTheme(
          data: TooltipThemeData(
            preferBelow: false,
            verticalOffset: 18,
            decoration: const ShapeDecoration(
              color: Color(0xff1d1e20),
              shape: StadiumBorder(),
            ),
            textStyle: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: Colors.white,
              fontSize: 13,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (time != null) ...[
                Text(
                  MaterialLocalizations.of(context).formatTimeOfDay(
                    TimeOfDay.fromDateTime(
                      DateTime.fromMillisecondsSinceEpoch(time),
                    ),
                    alwaysUse24HourFormat: true,
                  ),
                  style: TextStyle(fontSize: 12, color: color),
                ),
                const SizedBox(width: 6),
              ],
              if (widget.text.isNotEmpty)
                IconButton(
                  tooltip: _copied == null ? '复制消息' : '已复制',
                  style: action,
                  onPressed: _copy,
                  icon: _copied == null
                      ? const AiIcon(AiIcons.copy, size: 17)
                      : const Icon(Icons.check_rounded, size: 18),
                ),
              IconButton(
                tooltip: '重新发送',
                style: action,
                onPressed: widget.onResend,
                icon: const AiIcon(AiIcons.retry, size: 17),
              ),
              IconButton(
                tooltip: '编辑消息',
                style: action,
                onPressed: widget.onEdit,
                icon: const AiIcon(AiIcons.pencil, size: 17),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 已发图片：一张保持比例（最大 200×240），两张两列 104，三张以上三列 80。
class SentImages extends StatelessWidget {
  const SentImages({super.key, required this.images, required this.load});
  final List<ChatImageRef> images;
  final Future<Uint8List?> Function(String id) load;

  void _open(BuildContext context, int index) => ImageViewer.show(
    context,
    images: [for (final i in images) load(i.id)],
    start: index,
  );

  @override
  Widget build(BuildContext context) {
    if (images.length == 1) {
      final i = images.single;
      final ratio = i.width / i.height;
      var w = 200.0, h = 200 / ratio;
      if (h > 240) {
        h = 240;
        w = (240 * ratio).clamp(72.0, 200.0);
      }
      h = h.clamp(72.0, 240.0);
      return _SentTile(
        ref: i,
        size: Size(w, h),
        radius: 18,
        load: load,
        label: '图片',
        onTap: () => _open(context, 0),
      );
    }
    final side = images.length == 2 ? 104.0 : 80.0;
    final columns = images.length == 2 || images.length == 4 ? 2 : 3;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: columns * side + (columns - 1) * 4),
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final (n, i) in images.indexed)
            _SentTile(
              ref: i,
              size: Size.square(side),
              radius: 14,
              load: load,
              label: '第 ${n + 1} 张图片，共 ${images.length} 张',
              onTap: () => _open(context, n),
            ),
        ],
      ),
    );
  }
}

class _SentTile extends StatefulWidget {
  const _SentTile({
    required this.ref,
    required this.size,
    required this.radius,
    required this.load,
    required this.label,
    required this.onTap,
  });
  final ChatImageRef ref;
  final Size size;
  final double radius;
  final Future<Uint8List?> Function(String id) load;
  final String label;
  final VoidCallback onTap;

  @override
  State<_SentTile> createState() => _SentTileState();
}

class _SentTileState extends State<_SentTile> {
  late Future<Uint8List?> _bytes = widget.load(widget.ref.id);

  @override
  void didUpdateWidget(_SentTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ref.id != widget.ref.id) _bytes = widget.load(widget.ref.id);
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Semantics(
      button: true,
      image: true,
      label: widget.label,
      child: GestureDetector(
        onTap: widget.onTap,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(widget.radius),
          child: SizedBox.fromSize(
            size: widget.size,
            child: FutureBuilder<Uint8List?>(
              future: _bytes,
              builder: (context, snap) {
                if (snap.data case final bytes?) {
                  return Image.memory(
                    bytes,
                    fit: BoxFit.cover,
                    cacheWidth: (widget.size.width * dpr).round(),
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) => _missing(ios),
                  );
                }
                if (snap.connectionState == ConnectionState.done) {
                  return _missing(ios);
                }
                return ColoredBox(color: ios.fill);
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _missing(IosColors ios) => ColoredBox(
    color: ios.fill,
    child: Center(
      child: Icon(
        Icons.image_not_supported_outlined,
        size: 22,
        color: ios.secondary,
      ),
    ),
  );
}

Future<String?> editMessageDialog(
  BuildContext context, {
  required String original,
  required bool temporary,
  required bool hasImages,
  int images = 0,
  int missingImages = 0,
  bool inPlace = false,
}) {
  var text = original;
  return showDialog<String>(
    context: context,
    builder: (context) {
      final ios = IosColors.of(context);
      final ink = Theme.of(context).colorScheme.onSurface;
      return Dialog(
        backgroundColor: ios.cell,
        insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(18),
            child: StatefulBuilder(
              builder: (context, update) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    '编辑消息',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    initialValue: original,
                    autofocus: true,
                    minLines: 2,
                    maxLines: 6,
                    onChanged: (value) => update(() => text = value.trim()),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: ios.fill,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    [
                      if (images > 0 && missingImages > 0)
                        '有 $missingImages 张原图已不在本机，剩余 $images 张图片会随消息一起重发。'
                      else if (images > 0)
                        '$images 张图片会随消息一起重发。'
                      else if (hasImages)
                        '原图已不在本机，仅发送文字。',
                      if (inPlace) '修改后将重新发送这条消息。' else '重新发送会替换这条消息及后续对话。',
                    ].join(),
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.45,
                      color: ios.secondary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        style: TextButton.styleFrom(foregroundColor: ink),
                        child: const Text('取消'),
                      ),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          textStyle: Theme.of(context).textTheme.labelLarge,
                          backgroundColor: ink,
                          foregroundColor: ios.cell,
                          shape: const StadiumBorder(),
                        ),
                        onPressed:
                            (text.isEmpty && images == 0) || text == original
                            ? null
                            : () => Navigator.pop(context, text),
                        child: const Text('重新发送'),
                      ),
                    ],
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
