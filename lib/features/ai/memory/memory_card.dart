import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../../ios.dart';
import 'memory_model.dart';

class SavedMemoryNotice {
  SavedMemoryNotice({
    required this.item,
    this.previous,
    this.merged = const [],
    this.updatedExisting = false,
  });

  MemoryItem item;
  final MemoryItem? previous;
  final List<MemoryItem> merged;
  final bool updatedExisting;
  bool undone = false;
}

/// 只显示实际保存在这条记忆下的引文，手工改写后不再沿用旧引文。
class MemoryQuotes extends StatelessWidget {
  const MemoryQuotes(this.item, {super.key});
  final MemoryItem item;
  @override
  Widget build(BuildContext context) {
    final proofs = item.evidence?.parts
        .where((p) => p.quote?.isNotEmpty == true)
        .toList();
    if (proofs == null || proofs.isEmpty) return const SizedBox.shrink();
    final ios = IosColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '原话依据',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: ios.secondary,
            ),
          ),
          for (final proof in proofs) ...[
            const SizedBox(height: 6),
            if (proof.timestamp case final int ts
                when ts > 0 && ts <= 8640000000000000)
              Text(
                DateTime.fromMillisecondsSinceEpoch(
                  ts,
                ).toString().substring(0, 16),
                style: TextStyle(fontSize: 12, color: ios.secondary),
              ),
            Text(
              proof.quote!,
              style: const TextStyle(
                fontSize: 14,
                height: 1.4,
                fontWeight: FontWeight.normal,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 当前回答保存或更新记忆后的内联卡。
class MemorySavedCard extends StatelessWidget {
  const MemorySavedCard({
    super.key,
    required this.notice,
    required this.onEdit,
    required this.onUndo,
  });

  final SavedMemoryNotice notice;
  final VoidCallback onEdit;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final green = dark ? const Color(0xff34c759) : const Color(0xff1f8f3f);

    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.fromLTRB(13, 10, 10, 10),
      decoration: BoxDecoration(
        color: dark ? ios.cell : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: ios.separator, width: .6),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            notice.undone ? Icons.undo_rounded : Icons.bookmark_added_outlined,
            size: 18,
            color: notice.undone ? ios.secondary : green,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: notice.undone
                  ? null
                  : () => showIosDialog<void>(
                      context: context,
                      builder: (ctx) => CupertinoAlertDialog(
                        title: const Text('记忆详情'),
                        content: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(notice.item.text),
                            MemoryQuotes(notice.item),
                          ],
                        ),
                        actions: [
                          CupertinoDialogAction(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('关闭'),
                          ),
                          CupertinoDialogAction(
                            onPressed: () {
                              Navigator.pop(ctx);
                              onEdit();
                            },
                            child: const Text('编辑'),
                          ),
                        ],
                      ),
                    ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    notice.undone
                        ? '已撤销记忆'
                        : '${notice.updatedExisting ? '已更新' : '已记住'} · ${notice.item.text}',
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.35,
                      color: notice.undone ? ios.secondary : null,
                    ),
                  ),
                  if (!notice.undone)
                    Text(
                      notice.item.category.title,
                      style: TextStyle(fontSize: 11.5, color: ios.secondary),
                    ),
                ],
              ),
            ),
          ),
          if (!notice.undone) ...[
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: accent,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: onEdit,
              child: const Text('编辑', style: TextStyle(fontSize: 13.5)),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: ios.secondary,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: onUndo,
              child: const Text('撤销', style: TextStyle(fontSize: 13.5)),
            ),
          ],
        ],
      ),
    );
  }
}
