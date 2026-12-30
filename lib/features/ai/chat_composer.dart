part of 'assistant.dart';

enum _ComposerMenu { attachments, effort }

extension _ChatComposer on _AssistantState {
  /// 发送：有字时颜色渐变、从 0.82 弹到 1；回复中变成停止。
  Widget sendButton({double size = 36}) => ListenableBuilder(
    listenable: input,
    builder: (context, _) {
      // 底栏里用 App 主题、输入卡里用 AI 主题，颜色都从所在位置取。
      final ios = IosColors.of(context);
      final ink = Theme.of(context).colorScheme.onSurface;
      final paper = ios.dark ? ios.page : Colors.white;
      final running =
          _turn != null ||
          _queue.items.any((m) => m.state == QueueState.sending);
      final empty = input.text.trim().isEmpty && _shown.isEmpty;
      final waiting = !running && !empty && _attachmentsPending;
      final live = running || (!empty && !waiting);
      final still = MediaQuery.disableAnimationsOf(context);
      final button = AiPressable(
        tooltip: running
            ? '停止'
            : external
            ? '预览回复'
            : '发送',
        onTap: running
            ? stop
            : saving || empty
            ? null
            : waiting
            ? () => notice(
                _shown.any((i) => i.state == AttachmentState.failed)
                    ? '有图片读取失败，点缩略图重试或移除后再发送'
                    : '图片还在处理，马上就好',
              )
            : () => request(),
        child: TweenAnimationBuilder<double>(
          key: ValueKey(live),
          tween: Tween(begin: live && !still ? .82 : 1, end: 1),
          duration: const Duration(milliseconds: 350),
          curve: const Cubic(.3, 1.6, .5, 1),
          builder: (context, k, child) =>
              Transform.scale(scale: k, child: child),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: live ? ink : ios.fill,
            ),
            child: Center(
              child: AiIcon(
                running ? AiIcons.stop : AiIcons.up,
                size: 20,
                width: 2,
                color: live ? paper : ios.secondary,
              ),
            ),
          ),
        ),
      );
      if (_turn == null || input.text.trim().isEmpty) return button;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AiPressable(
            onTap: _enqueue,
            radius: 16,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Text(
                '排队',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          button,
        ],
      );
    },
  );

  Future<void> saveEffort(String value) async {
    final profile = profiles.active;
    if (profile['effort'] == value) return;
    _summaries.cancel();
    _abortBackground();
    final previous = profile['effort'];
    setState(() => profile['effort'] = value);
    try {
      await profiles.persist();
    } catch (_) {
      if (mounted && profile['effort'] == value) {
        setState(() => profile['effort'] = previous);
        notice('思考强度未能保存，请重试');
      }
    }
  }

  /// 两个入口共用输入框上方的位置，切换菜单时保留键盘和草稿。
  Widget composerMenu({required bool withComposer}) {
    final attaching = _menu == _ComposerMenu.attachments;
    final e = endpoint;
    if (!attaching && e == null) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(
        left: attaching && !withComposer ? GugaDock.height + 8 : 0,
        bottom: withComposer ? 8 : 0,
      ),
      child: Align(
        alignment: attaching ? Alignment.centerLeft : Alignment.centerRight,
        child: TextFieldTapRegion(
          child: TapRegion(
            groupId: _menuRegion,
            onTapOutside: (_) => closeMenu(),
            child: SizedBox(
              width: attaching ? (external ? 208 : 248) : 296,
              child: attaching
                  ? attachmentMenu()
                  : EffortCard(
                      e!,
                      onChanged: saveEffort,
                      onConfig: () {
                        closeMenu();
                        chooseModel();
                      },
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget effortChip(BuildContext context) {
    final ink = Theme.of(context).colorScheme.onSurface;
    final e = endpoint!;
    final effort = selectedEffort(e);
    return TapRegion(
      groupId: _menuRegion,
      child: Tooltip(
        message: '模型与思考强度',
        child: AiPressable(
          key: const ValueKey('guga-ai-effort'),
          scale: .96,
          onTap: busy
              ? null
              : () {
                  if (effortOptions(e).isEmpty) {
                    closeMenu();
                    chooseModel();
                    return;
                  }
                  toggleMenu(_ComposerMenu.effort);
                },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    shortModel(e.model),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: ink,
                    ),
                  ),
                ),
                if (effort != null)
                  Text(
                    ' ${effortLabels[effort]}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: effortColor(context, effort),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget attachments() => ComposerAttachments(
    items: _items,
    onRemove: _removeItem,
    onOpen: _openItem,
    onRetry: _process,
    onReorder: _reorderItems,
  );

  BoxDecoration _cardDecoration(IosColors ios, double radius) => BoxDecoration(
    color: paper,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: ios.separator, width: .6),
    boxShadow: const [
      BoxShadow(color: Color(0x100F2545), blurRadius: 20, offset: Offset(0, 4)),
    ],
  );

  Widget _inputField({Key? key, required int maxLines, required String hint}) =>
      TextField(
        key: key,
        controller: input,
        focusNode: focus,
        autofocus: widget.autofocus,
        textInputAction: _turn != null ? TextInputAction.send : null,
        onSubmitted: _turn != null ? (_) => _enqueue() : null,
        minLines: 1,
        maxLines: maxLines,
        onTap: () {
          closeMenu();
          _yieldPhotos();
        },
        onTapOutside: (_) {
          if (!menuOpen && !_photosOpen) endTyping();
        },
        // 输入法里的剪贴板图片、表情图直接作为图片附件。
        contentInsertionConfiguration: aiBuiltinEnabled && !external
            ? ContentInsertionConfiguration(
                allowedMimeTypes: const [
                  'image/png',
                  'image/jpeg',
                  'image/webp',
                  'image/gif',
                ],
                onContentInserted: (content) {
                  final data = content.data;
                  if (data == null || data.isEmpty) {
                    notice('无法读取这张图片');
                  } else if (_canAddAttachment()) {
                    _importImages(raw: data);
                  }
                },
              )
            : null,
        contextMenuBuilder: aiBuiltinEnabled && !external
            ? (context, editable) => _PasteImageToolbar(
                editable: editable,
                onPasteImage: () {
                  editable.hideToolbar();
                  _pasteImage();
                },
              )
            : null,
        style: TextStyle(fontSize: 16, color: ink),
        decoration: InputDecoration.collapsed(
          hintText: hint,
          hintStyle: TextStyle(color: IosColors.of(context).secondary),
        ),
      );

  /// 打字时（或单独打开时）的输入卡。
  Widget composer({required bool small}) {
    final ios = IosColors.of(context);
    return RepaintBoundary(
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_items.isNotEmpty) attachments(),
            if (_savable.isNotEmpty) _saveRow(ios),
            // 文字从底栏加号旁边移到卡片左上角，保持排版宽度，避免逐帧折行。
            AnimatedBuilder(
              animation: _expansion,
              builder: (_, child) {
                final folded = 1 - _expansion.value;
                return Transform.translate(
                  offset: Offset((AiDock.gap + 30) * folded, 6 * folded),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 14, 18, 0),
                    child: child,
                  ),
                );
              },
              child: _inputField(
                maxLines: small ? 2 : 5,
                hint: external
                    ? '粘贴 AI 回复…'
                    : _items.isNotEmpty
                    ? '补充问题（选填）'
                    : session.messages.isNotEmpty
                    ? '继续提问…'
                    : '问问题，或添加材料…',
              ),
            ),
            FadeTransition(
              opacity: docked ? _toolsOpacity : kAlwaysCompleteAnimation,
              child: _composerTools(ios, small: small),
            ),
          ],
        ),
      ),
    );
  }

  Widget _composerTools(IosColors ios, {required bool small}) => Padding(
    padding: EdgeInsets.fromLTRB(10, small ? 6 : 13, 10, 10),
    child: Row(
      children: [
        TapRegion(
          groupId: _menuRegion,
          child: AiPressable(
            tooltip: '添加附件',
            onTap: busy ? null : attach,
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: ios.fill,
                shape: BoxShape.circle,
              ),
              child: Center(
                child: AnimatedRotation(
                  turns: _photosOpen ? .125 : 0,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutBack,
                  child: AiIcon(AiIcons.plus, size: 21, color: ink),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 6),
        if (_shown.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 2),
            child: Text(
              '$_usedAttachments/$_attachmentLimit',
              style: TextStyle(
                fontSize: 12.5,
                color: ios.secondary,
                fontFeatures: const [ui.FontFeature.tabularFigures()],
              ),
            ),
          ),
        if (endpoint != null)
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: effortChip(context),
            ),
          )
        else ...[
          const Spacer(),
          IconButton(
            tooltip: '粘贴',
            onPressed: () async {
              final data = await Clipboard.getData('text/plain');
              if (mounted) input.text = data?.text ?? '';
            },
            icon: Icon(Icons.content_paste_rounded, size: 20, color: ink),
          ),
        ],
        const SizedBox(width: 4),
        sendButton(),
      ],
    ),
  );

  Widget _dockedComposer(
    IosColors ios,
    double inset,
    double keyboard,
    double bottom,
    Widget content,
  ) {
    final width = MediaQuery.sizeOf(context).width - 2 * inset;
    return AnimatedBuilder(
      animation: _composerMotion,
      child: content,
      builder: (_, child) {
        final t = _shape.value;
        final folded = AiDock.gap * (1 - t);
        final y = math.max(keyboard + 8, bottom + 8 - folded);
        final decoration = _cardDecoration(ios, 32 - 8 * t);
        // 右边缘不动。用实际内容高度和底栏高度插值，附件和多行草稿同样适用。
        final body = Padding(
          padding: EdgeInsets.only(bottom: GugaDock.height * (1 - t)),
          child: Align(
            heightFactor: t,
            alignment: Alignment.topRight,
            child: OverflowBox(
              fit: OverflowBoxFit.deferToChild,
              minWidth: width,
              maxWidth: width,
              alignment: Alignment.topRight,
              child: child,
            ),
          ),
        );
        return Padding(
          padding: EdgeInsets.fromLTRB(inset + folded, 0, inset, y),
          child: TextFieldTapRegion(
            key: const ValueKey('guga-composer-region'),
            child: GestureDetector(
              onTap: typing ? null : beginTyping,
              behavior: HitTestBehavior.opaque,
              child: IgnorePointer(
                ignoring: !typing,
                child: Opacity(
                  opacity: AiDock.handoff.transform(_composerMotion.value),
                  child: DecoratedBox(
                    decoration: decoration,
                    child: ClipRRect(
                      borderRadius: decoration.borderRadius!,
                      clipBehavior: t == 1 ? Clip.none : Clip.antiAlias,
                      child: body,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 长按输入框的菜单：剪贴板里有图片时多一项「粘贴图片」。
class _PasteImageToolbar extends StatefulWidget {
  const _PasteImageToolbar({
    required this.editable,
    required this.onPasteImage,
  });
  final EditableTextState editable;
  final VoidCallback onPasteImage;

  @override
  State<_PasteImageToolbar> createState() => _PasteImageToolbarState();
}

class _PasteImageToolbarState extends State<_PasteImageToolbar> {
  bool _image = false;

  @override
  void initState() {
    super.initState();
    ImageImport.clipboardHasImage().then((v) {
      if (mounted && v) setState(() => _image = true);
    });
  }

  @override
  Widget build(BuildContext context) =>
      AdaptiveTextSelectionToolbar.buttonItems(
        anchors: widget.editable.contextMenuAnchors,
        buttonItems: [
          ...widget.editable.contextMenuButtonItems,
          if (_image)
            ContextMenuButtonItem(
              label: '粘贴图片',
              onPressed: widget.onPasteImage,
            ),
        ],
      );
}
