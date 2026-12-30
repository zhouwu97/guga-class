part of '../assistant.dart';

enum _PdfScope { full, onDemand }

// 只对文档编序号，与 TurnInput 的气泡一致。两份附件即使同名也可辨认。
Iterable<(ChatAttachment, String)> _documentLabels(
  List<ChatAttachment> files,
) sync* {
  final docs = files.where((f) => f.content is SelectedDocument).toList();
  for (final (index, file) in docs.indexed) {
    final name = jsonEncode(file.name);
    yield (file, docs.length == 1 ? name : '文档 ${index + 1} · $name');
  }
}

String _selectedPdfPages(List<ChatAttachment> files) => [
  for (final (file, label) in _documentLabels(files))
    if (file.selectedPdfPages.isNotEmpty)
      '$label · 第 ${file.selectedPdfPages.join('、')} 页',
].join('\n');

extension _PdfConsent on _AssistantState {
  // 确认期间暂停本轮计时。切换会话、工作区或授权失效时，只撤下本次确认层。
  Future<T?> _pdfConsent<T>(
    AgentBudget budget, {
    required WidgetBuilder builder,
    bool sheet = false,
  }) async {
    if (!budget.active) return null;
    final navigator = Navigator.of(context, rootNavigator: true);
    final theme = Theme.of(context);
    Widget themed(BuildContext _) => IosTheme(
      data: theme,
      child: Builder(builder: builder),
    );
    final Route<T> route = sheet
        ? CupertinoModalPopupRoute<T>(
            barrierColor: CupertinoDynamicColor.resolve(
              kCupertinoModalBarrierColor,
              context,
            ),
            builder: themed,
          )
        : CupertinoDialogRoute<T>(
            context: context,
            barrierDismissible: false,
            builder: themed,
          );
    final pending = WeakReference(route);
    unawaited(
      budget.whenCancelled.then((_) {
        final popup = pending.target;
        if (popup != null && popup.isActive) {
          popup.navigator?.removeRoute(popup);
        }
      }),
    );
    return budget.hold(() => navigator.push(route));
  }

  Future<_PdfScope?> _choosePdfScope(
    TurnInput input,
    String recipient,
    AgentBudget budget,
  ) async {
    final files = input.attachments;
    final pages = files.fold(0, (n, f) => n + f.pageCount);
    final images = files.where((f) => f.image != null).length;
    final pageTotal = files.fold(0, (n, f) => n + f.fullPdfPageCount);
    final minimum = PdfReading.minimumRequests(pageTotal);
    if (pageTotal > 0 && minimum > budget.remainingModels) {
      notice(
        '整份图文至少需要 $minimum 次请求，本轮剩余 ${budget.remainingModels} 次。请拆分文件或重新手选页图',
      );
      return null;
    }
    final whole = [
      for (final (file, label) in _documentLabels(files))
        if (file.fullPdfPageCount > 0) '$label · 全 ${file.fullPdfPageCount} 页',
    ];
    final shared = [
      '文件名和目录',
      if (images > 0) '$images 张图片',
      if (pages > 0) '选中的 $pages 张 PDF 页图\n${_selectedPdfPages(files)}',
    ].join('、');
    final other = files.any(
      (f) => f.textDocument != null && f.textDocument!.unit != '页',
    );
    final scope = whole.isEmpty
        ? '全部正文包括本轮所有 PDF 可提取的文字层。长文可能分批发送，产生额外请求和费用。'
              '按需读取由模型选取片段，短文件也可能读完。'
        : '共 $pageTotal 张整页图\n${whole.join('\n')}\n\n'
              '发送所有 PDF 的完整文字层。'
              '${files.any((f) => f.wholePdf == null && f.textDocument?.unit == '页') ? '仅上列文件附全部页图，其他 PDF 仅附手选页图。' : ''}'
              '至少 $minimum 次请求，本轮最多 ${budget.remainingModels} 次。分批会产生额外请求和费用。'
              '本轮最多等待 ${PdfReading.wholeDeadline(pageTotal).inMinutes} 分钟，单次请求可能提前超时，可随时停止。';
    return _pdfConsent<_PdfScope>(
      budget,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('发送本轮附件？'),
        content: Text(
          '将向 $recipient 发送$shared。'
          '${pages > 0 || whole.isNotEmpty ? '不发送原件，页图不存入聊天或资料库。' : '不发送原件或页图。'}\n\n'
          '$scope${other ? '其他文档始终按需读取。' : ''}\n\n'
          '文件仅本轮可读，回答中的引文可能保存在会话里。',
        ),
        actions: [
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(ctx, _PdfScope.full),
            child: Text(whole.isEmpty ? '发送全部正文' : '发送整份图文'),
          ),
          if (whole.isEmpty)
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(ctx, _PdfScope.onDemand),
              child: const Text('按需读取'),
            ),
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }

  Future<String?> _choosePdfFollowUp(
    String excerpt,
    String recipient,
    AgentBudget budget,
  ) {
    return _pdfConsent<String>(
      budget,
      sheet: true,
      builder: (ctx) {
        final ios = IosColors.of(ctx);
        final ink = CupertinoColors.label.resolveFrom(ctx);
        return CupertinoActionSheet(
          title: Text(
            '这次追问带上讲解吗？',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: ink,
            ),
          ),
          message: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '下方文字仅这次发给 $recipient。\n不重发文件、图解或测验。',
                style: TextStyle(
                  fontSize: 14,
                  height: 1.35,
                  color: ios.secondary,
                ),
              ),
              const SizedBox(height: 12),
              _PdfFollowUpPreview(excerpt),
            ],
          ),
          actions: [
            for (final title in const ['带上讲解发送', '只发新问题'])
              CupertinoActionSheetAction(
                onPressed: () => Navigator.pop(ctx, title),
                child: Text(title),
              ),
          ],
          cancelButton: CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
        );
      },
    );
  }
}

class _PdfFollowUpPreview extends StatefulWidget {
  const _PdfFollowUpPreview(this.excerpt);

  final String excerpt;

  @override
  State<_PdfFollowUpPreview> createState() => _PdfFollowUpPreviewState();
}

class _PdfFollowUpPreviewState extends State<_PdfFollowUpPreview> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final limit = math.min(220.0, MediaQuery.sizeOf(context).height * .25);
    return Container(
      constraints: BoxConstraints(maxHeight: limit),
      decoration: BoxDecoration(
        color: IosColors.of(context).cell,
        borderRadius: BorderRadius.circular(12),
      ),
      clipBehavior: Clip.antiAlias,
      child: CupertinoScrollbar(
        controller: _scroll,
        thumbVisibility: true,
        child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.all(12),
          child: Text(
            widget.excerpt,
            textAlign: TextAlign.start,
            style: TextStyle(
              fontSize: 14,
              height: 1.5,
              color: CupertinoColors.label.resolveFrom(context),
            ),
          ),
        ),
      ),
    );
  }
}
