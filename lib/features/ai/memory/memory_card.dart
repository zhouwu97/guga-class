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
