import 'package:flutter/material.dart';

import '../../ui.dart';
import 'chat_queue.dart';
import 'glass.dart';

/// 输入框上方的待发区。组件只保存本次编辑，消息归属、草稿合并和发送由宿主核对。
class QueueComposer extends StatefulWidget {
  const QueueComposer({
    super.key,
    required this.items,
    required this.paused,
    required this.onEdit,
    required this.onWithdraw,
    required this.onSendNow,
    required this.onResume,
    this.onEditingChanged,
    this.waitingForCard = false,
  });

  final List<QueuedMessage> items;
  final bool paused, waitingForCard;

  /// 保存成功返回 null。校验失败时保留未保存的草稿并显示提示。
  final String? Function(QueuedMessage item, String text) onEdit;
  final ValueChanged<QueuedMessage> onWithdraw, onSendNow;
  final VoidCallback onResume;
  final void Function(QueuedMessage item, bool editing)? onEditingChanged;

  @override
  State<QueueComposer> createState() => _QueueComposerState();
}

class _QueueComposerState extends State<QueueComposer> {
  QueuedMessage? _open, _editing;
  String _draft = '';
  String? _error;

  bool _matches(QueuedMessage a, QueuedMessage? b) =>
      b != null &&
      a.owner == b.owner &&
      a.id == b.id &&
      a.revision == b.revision;
  bool _current(QueuedMessage item) =>
      widget.items.any((e) => _matches(e, item));

  @override
  void didUpdateWidget(QueueComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final open = _open;
    if (open != null && !_current(open)) _open = null;
    final editing = _editing;
    if (editing != null && !_current(editing)) {
      _clear();
      _notifyRemoved(oldWidget, editing);
    }
  }

  // 切换会话、已发出或被移除时，通知原宿主释放该修订的编辑占用。
  void _notifyRemoved(QueueComposer owner, QueuedMessage item) {
    final callback = owner.onEditingChanged;
    if (callback == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => callback(item, false));
  }

  @override
  void dispose() {
    if (_editing case final item?) _notifyRemoved(widget, item);
    super.dispose();
  }

  void _clear() {
    _draft = '';
    _error = null;
    _editing = null;
  }

  void _edit(QueuedMessage item) {
    if (!_current(item) || _editing != null) return;
    setState(() {
      _open = item;
      _editing = item;
      _draft = item.text;
    });
    widget.onEditingChanged?.call(item, true);
  }

  void _finish(QueuedMessage item, {required bool save}) {
    if (!_matches(item, _editing) || !_current(item)) return;
    if (save) {
      final error = _draft.trim().isEmpty
          ? '请输入内容'
          : widget.onEdit(item, _draft);
      if (error != null) {
        setState(() => _error = error);
        return;
      }
    }
    setState(_clear);
    widget.onEditingChanged?.call(item, false);
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (items.isEmpty) return const SizedBox.shrink();
    final ios = IosColors.of(context);
    final uncertain = items.any((e) => e.state == QueueState.uncertain);
    final busy = items.any((e) => e.state == QueueState.sending);
    final one = items.length == 1;
    final resume = widget.paused && !uncertain && !busy && _editing == null;
    final heading = widget.paused
        ? '已暂停'
        : widget.waitingForCard
        ? '等你先处理上面的卡片'
        : one
        ? '回复后发送'
        : '回复后依次发送';
    final full = items.length == ChatQueue.capacity;
    final rows = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, item) in items.indexed)
          KeyedSubtree(
            key: ValueKey((item.owner, item.id)),
            child: _row(
              item,
              i,
              one: one,
              canSend: !busy && !uncertain && !widget.paused,
            ),
          ),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        // 留出标题、底部操作和至少一条消息。被键盘挤窄时，把操作移到标题右侧。
        final line = MediaQuery.textScalerOf(context).scale(13.5) * 1.45;
        final compact =
            box.maxHeight < 120 + line * (widget.waitingForCard ? 2 : 1);
        final topAction = resume && (one || compact);
        return Material(
          type: MaterialType.transparency,
          child: Container(
            decoration: BoxDecoration(
              color: ios.cell,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: ios.separator, width: .5),
            ),
            padding: compact
                ? const EdgeInsets.symmetric(horizontal: 14, vertical: 3)
                : const EdgeInsets.fromLTRB(14, 12, 14, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    if (widget.paused || widget.waitingForCard)
                      AiIcon(AiIcons.clock, size: 16, color: ios.secondary)
                    else
                      Icon(
                        Icons.format_list_bulleted_rounded,
                        size: 16,
                        color: ios.secondary,
                      ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        heading,
                        maxLines: box.maxHeight < line * 2 + 44 ? 1 : 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurface,
                          fontSize: 13.5,
                          height: 1.45,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (topAction)
                      _action('继续排队', widget.onResume)
                    else
                      Text(
                        compact && full ? '已排满' : '${items.length} 条',
                        style: TextStyle(fontSize: 12, color: ios.secondary),
                      ),
                  ],
                ),
                if (!compact) const SizedBox(height: 6),
                Flexible(
                  child: SingleChildScrollView(
                    primary: false,
                    child: MediaQuery.disableAnimationsOf(context)
                        ? rows
                        : AnimatedSize(
                            duration: const Duration(milliseconds: 150),
                            curve: Curves.easeOut,
                            alignment: Alignment.topCenter,
                            child: rows,
                          ),
                  ),
                ),
                if (!compact && (full || resume && !one))
                  _footer(ios, full: full, resume: resume && !one),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _row(
    QueuedMessage item,
    int i, {
    required bool one,
    required bool canSend,
  }) {
    final ios = IosColors.of(context);
    final open = one || _matches(item, _open);
    final pending = item.state == QueueState.pending;
    final editing = _matches(item, _editing);
    final allowOpen = !one && pending && _editing == null;
    final line = Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          if (!one) ...[
            SizedBox(
              width: 20,
              child: Text(
                '${i + 1}',
                style: TextStyle(fontSize: 12, color: ios.secondary),
              ),
            ),
          ],
          Expanded(
            child: Text(
              item.text,
              style: TextStyle(
                fontSize: 14.5,
                height: 1.45,
                fontWeight: open && !one ? FontWeight.w600 : FontWeight.w400,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
          if (!one && pending) ...[
            const SizedBox(width: 8),
            AnimatedRotation(
              turns: open ? .5 : 0,
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 150),
              child: Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 18,
                color: ios.secondary,
              ),
            ),
          ],
        ],
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _divider(ios),
        if (allowOpen)
          Semantics(
            expanded: open,
            child: AiPressable(
              scale: 1,
              radius: 8,
              onTap: () => setState(() => _open = open ? null : item),
              child: line,
            ),
          )
        else
          line,
        if (item.state == QueueState.sending)
          _note('正在发送', ios)
        else if (item.state == QueueState.uncertain) ...[
          _note('可能已发送，请先查看对话', ios),
          Align(
            alignment: Alignment.centerRight,
            child: _action('取回草稿', () => widget.onWithdraw(item)),
          ),
        ] else if (editing)
          Padding(
            padding: EdgeInsets.only(left: one ? 0 : 20, bottom: 6),
            child: _editor(item, ios),
          )
        else if (open) ...[
          if (one) _divider(ios),
          Padding(
            padding: EdgeInsets.only(left: one ? 0 : 20),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 4,
              children: [
                _action('修改', () => _edit(item), pencil: true),
                _action('撤回', () => widget.onWithdraw(item)),
                if (canSend) _action('立即发送', () => widget.onSendNow(item)),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _divider(IosColors ios) =>
      Divider(color: ios.separator, height: 1, thickness: .5);

  Widget _note(String label, IosColors ios) =>
      Text(label, style: TextStyle(fontSize: 13.5, color: ios.secondary));

  Widget _footer(IosColors ios, {required bool full, required bool resume}) =>
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _divider(ios),
          Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: _note(full ? '已排满' : '还没发送', ios),
                ),
              ),
              if (resume) _action('继续排队', widget.onResume),
            ],
          ),
        ],
      );

  Widget _action(String label, VoidCallback onTap, {bool pencil = false}) {
    final color = Theme.of(context).colorScheme.primary;
    return AiPressable(
      onTap: onTap,
      scale: .98,
      radius: 10,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (pencil) ...[
              AiIcon(AiIcons.pencil, size: 15, color: color),
              const SizedBox(width: 4),
            ],
            Flexible(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13.5,
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _editor(QueuedMessage item, IosColors ios) {
    final ink = Theme.of(context).colorScheme.onSurface;
    Widget button(String text, bool save) => AiPressable(
      scale: .98,
      onTap: () => _finish(item, save: save),
      child: Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 8),
        constraints: const BoxConstraints(minHeight: 44),
        decoration: BoxDecoration(
          color: save ? ink : ios.fill,
          borderRadius: BorderRadius.circular(99),
        ),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14.5,
            fontWeight: FontWeight.w600,
            color: save ? Theme.of(context).colorScheme.surface : ink,
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextFormField(
          key: ValueKey(item.revision),
          initialValue: _draft,
          autofocus: true,
          minLines: 1,
          maxLines: 4,
          onChanged: (value) {
            _draft = value;
            if (_error != null) setState(() => _error = null);
          },
          style: TextStyle(fontSize: 15, color: ink, height: 1.55),
          decoration: InputDecoration(
            hintText: '修改消息',
            filled: true,
            fillColor: ios.fill,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide.none,
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 10,
            ),
          ),
        ),
        if (_error case final message?) _note(message, ios),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(flex: 2, child: button('取消', false)),
            const SizedBox(width: 8),
            Expanded(flex: 4, child: button('保存修改', true)),
          ],
        ),
      ],
    );
  }
}
