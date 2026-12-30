import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../ios.dart';
import '../turn_input.dart' show ChatAttachment, ChatAttachmentPages;
import 'document.dart' show SelectedDocument;
import 'photo_library.dart';

enum AttachmentState { working, ready, failed }

/// 输入框里的一项附件。相册图选中即排进来，后台压缩完成后才算就绪。
/// 粘贴和分享进来的图由原生端按 [source] 编号或 [raw] 字节读取，同样可重试、可切原图。
class ComposerItem {
  ComposerItem({
    required this.key,
    this.photo,
    this.source,
    this.raw,
    this.thumb,
    this.data,
    this.state = AttachmentState.ready,
  }) : stored = false,
       pdf = null;

  ComposerItem.ready(
    ChatAttachment value, {
    required this.key,
    this.stored = false,
    this.pdf,
  }) : photo = null,
       source = null,
       raw = null,
       thumb = value.image,
       data = value,
       state = AttachmentState.ready;

  final String key;
  final PhotoItem? photo;
  final String? source;
  final Uint8List? raw;

  /// 从资料库选来的文件。
  final bool stored;

  /// 仅草稿持有，随时可从手选页或仅文字切回整份图文。
  final ({Uint8List original, SelectedDocument whole})? pdf;
  Uint8List? thumb;
  ChatAttachment? data;
  AttachmentState state;

  /// 每次重新处理加一，迟到的旧结果不会覆盖新结果。
  int generation = 0;
  bool leaving = false, flying = false;
  final anchor = GlobalKey();

  bool get image =>
      photo != null || source != null || raw != null || data?.image != null;

  /// 由本机重新编码出来的图：失败可重试，切换原图时重新处理。
  bool get encoded => photo != null || source != null || raw != null;
  bool get ready => state == AttachmentState.ready && data != null;
}

/// 输入框顶部的附件条：长按拖动调整顺序，点 × 移除，点图片查看。
class ComposerAttachments extends StatelessWidget {
  const ComposerAttachments({
    super.key,
    required this.items,
    required this.onRemove,
    required this.onOpen,
    required this.onRetry,
    required this.onReorder,
  });

  final List<ComposerItem> items;
  final ValueChanged<ComposerItem> onRemove, onOpen, onRetry;
  final void Function(int from, int to) onReorder;

  @override
  Widget build(BuildContext context) {
    final calm = MediaQuery.disableAnimationsOf(context);
    return SizedBox(
      height: 82,
      child: ReorderableListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
        buildDefaultDragHandles: false,
        itemCount: items.length,
        onReorderStart: (_) => HapticFeedback.mediumImpact(),
        onReorder: (from, to) {
          if (to > from) to -= 1;
          onReorder(from, to);
        },
        proxyDecorator: (child, _, animation) => AnimatedBuilder(
          animation: animation,
          builder: (_, child) {
            final t = Curves.easeOut.transform(animation.value);
            return Transform.scale(
              scale: 1 + .08 * t,
              child: Material(
                type: MaterialType.transparency,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(15),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: .22 * t),
                        blurRadius: 18,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: child,
                ),
              ),
            );
          },
          child: child,
        ),
        itemBuilder: (context, i) {
          final item = items[i];
          return ReorderableDelayedDragStartListener(
            key: ValueKey(item.key),
            index: i,
            enabled: !item.leaving,
            child: _Entry(
              item: item,
              calm: calm,
              onRemove: () => onRemove(item),
              onOpen: () => onOpen(item),
              onRetry: () => onRetry(item),
            ),
          );
        },
      ),
    );
  }
}

class _Entry extends StatelessWidget {
  const _Entry({
    required this.item,
    required this.calm,
    required this.onRemove,
    required this.onOpen,
    required this.onRetry,
  });

  final ComposerItem item;
  final bool calm;
  final VoidCallback onRemove, onOpen, onRetry;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    final failed = item.state == AttachmentState.failed;
    final working = item.state == AttachmentState.working;
    final Widget body = item.image
        ? _thumb(ios, failed, working)
        : _document(ios, ink);
    final entry = Padding(
      padding: const EdgeInsets.only(top: 10, right: 10, bottom: 8),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Semantics(
            button: true,
            label: failed
                ? '读取失败，点按重试'
                : working
                ? '正在处理'
                : item.image
                ? '查看图片'
                : item.pdf != null
                ? '调整 PDF 发送范围，${item.data?.name}'
                : item.data?.name,
            child: GestureDetector(
              onTap: failed
                  ? onRetry
                  : (item.image || item.pdf != null ? onOpen : null),
              child: Opacity(
                key: item.anchor,
                opacity: item.flying ? 0 : 1,
                child: body,
              ),
            ),
          ),
          Positioned(
            top: -7,
            right: -7,
            child: Semantics(
              button: true,
              label: '移除',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onRemove,
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: ink,
                      shape: BoxShape.circle,
                      border: Border.all(color: ios.cell, width: 2),
                    ),
                    child: Icon(
                      Icons.close_rounded,
                      size: 12,
                      color: ios.dark ? Colors.black : Colors.white,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    if (calm) return Opacity(opacity: item.leaving ? 0 : 1, child: entry);
    // 进来时从 0.5 弹到 1，移除时缩小淡出。
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: .5, end: item.leaving ? .5 : 1),
      duration: Duration(milliseconds: item.leaving ? 160 : 240),
      curve: item.leaving ? Curves.easeIn : Curves.easeOutBack,
      builder: (_, s, child) => Opacity(
        opacity: ((s - .5) * 2).clamp(0, 1),
        child: Transform.scale(scale: s, child: child),
      ),
      child: entry,
    );
  }

  Widget _thumb(IosColors ios, bool failed, bool working) {
    final bytes = item.thumb;
    return Container(
      width: 64,
      height: 64,
      decoration: BoxDecoration(
        color: ios.fill,
        borderRadius: BorderRadius.circular(15),
        border: failed
            ? Border.all(color: const Color(0xffff3b30), width: 2)
            : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (bytes != null)
            Image.memory(
              bytes,
              fit: BoxFit.cover,
              cacheWidth: 192,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          if (working || failed)
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              color: failed ? const Color(0x8CFF3B30) : const Color(0x61000000),
              alignment: Alignment.center,
              child: failed
                  ? const Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.refresh_rounded,
                          size: 18,
                          color: Colors.white,
                        ),
                        Text(
                          '重试',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            height: 1.2,
                          ),
                        ),
                      ],
                    )
                  : const CupertinoActivityIndicator(
                      color: Colors.white,
                      radius: 9,
                    ),
            ),
        ],
      ),
    );
  }

  Widget _document(IosColors ios, Color ink) {
    final name = item.data?.name ?? '';
    final pages = item.data?.pageCount ?? 0;
    final whole = item.data?.fullPdfPageCount ?? 0;
    final dot = name.lastIndexOf('.');
    final kind = dot > 0 ? name.substring(dot + 1).toUpperCase() : '文件';
    return Container(
      height: 64,
      constraints: const BoxConstraints(maxWidth: 190),
      padding: const EdgeInsets.fromLTRB(10, 0, 14, 0),
      decoration: BoxDecoration(
        color: ios.fill,
        borderRadius: BorderRadius.circular(15),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: const Color(0xff3a7bea),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(
              Icons.description_outlined,
              size: 20,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 9),
          Flexible(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: ink,
                  ),
                ),
                Text(
                  whole > 0
                      ? '整份图文 · 全 $whole 页'
                      : pages > 0
                      ? '$kind · $pages 张页图'
                      : item.pdf != null
                      ? '仅文字'
                      : kind,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: ios.secondary),
                ),
              ],
            ),
          ),
          if (item.pdf != null) ...[
            const SizedBox(width: 4),
            Icon(Icons.expand_more_rounded, size: 16, color: ios.secondary),
          ],
        ],
      ),
    );
  }
}
