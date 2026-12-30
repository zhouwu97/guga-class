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
  }) async {
    if (!budget.active) return null;
    final navigator = Navigator.of(context, rootNavigator: true);
    final theme = Theme.of(context);
    Widget themed(BuildContext _) => IosTheme(
      data: theme,
      child: Builder(builder: builder),
    );
    final route = CupertinoDialogRoute<T>(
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
              '放不下时才分批，可能产生额外费用。可随时停止。';
    return _pdfConsent<_PdfScope>(
      budget,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('发送本轮附件？'),
        content: Text(
          whole.length == 1 && files.length == 1
              ? '${whole.single}\n\n'
                    '将文件名、正文和页图发给 $recipient。放不下时才分批，可能产生额外费用。'
                    '不发送原件，页图不存入会话。\n\n'
                    '${incognito ? '临时会话仅本轮可用。' : '在本次对话中可接续讲解、按需回看原页。切换对话或接口后清除。'}'
              : '将向 $recipient 发送$shared。'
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
}
