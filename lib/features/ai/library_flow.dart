part of 'assistant.dart';

/// 资料库与对话的衔接：入口、选用、发送后保存、接口授权和回答来源。
extension _LibraryFlow on _AssistantState {
  /// 输入框里可以存进资料库的文档。从资料库选来的不再重复保存。
  List<ChatAttachment> get _savable => library == null || incognito || external
      ? const []
      : [
          for (final i in _shown)
            if (!i.stored && i.data?.textDocument != null) i.data!,
        ];

  Future<void> libraryManager() async {
    final store = library;
    if (store == null) return;
    _periodicReviewer?.cancel();
    final home = ModalRoute.of(context);
    await Navigator.push<void>(
      context,
      aiRoute(
        context,
        (_) => AiLibraryPage(
          store: store,
          workspaceId: termId,
          workspaceNames: {
            for (final t in this.store.book.tables) t.id: t.name,
          },
          origin: normalizeApiOrigin(endpoint?.url),
          onUse: endpoint == null
              ? null
              : (file) {
                  Navigator.of(context).popUntil((r) => r == home);
                  _useInNewChat(file);
                },
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _useInNewChat(LibraryFile file) async {
    final draft = input.text.isNotEmpty || _items.isNotEmpty;
    if (session.messages.isNotEmpty || busy) {
      final before = session;
      switchSession(ChatSession(termId), keepDraft: draft);
      if (identical(session, before)) return;
    }
    await _attachStored([file]);
    if (mounted) beginTyping();
  }

  Future<void> _attachStored(List<LibraryFile> files) async {
    final current = _attachmentTarget();
    for (final file in files) {
      try {
        final text = await library!.open(file);
        if (!current() || !_canAddAttachment()) return;
        setState(
          () => _items.add(
            ComposerItem.ready(
              (
                name: file.name,
                image: null,
                mime: null,
                content: text.document,
                view: null,
              ),
              key: const Uuid().v4(),
              stored: true,
            ),
          ),
        );
      } on LibraryException catch (e) {
        if (current()) notice(e.message);
      }
    }
  }

  /// 「＋」菜单里的「资料库」。还没有文件时直接进资料库页添加。
  Future<void> pickFromLibrary() async {
    final store = library;
    if (store == null) return;
    final current = _attachmentTarget();
    await store.load();
    if (!current()) return;
    final files = [
      for (final f in store.files)
        if (f.workspaceId == null || f.workspaceId == termId) f,
    ];
    if (store.failed || files.isEmpty) return libraryManager();
    final room = _remainingAttachments;
    final chosen = <LibraryFile>[];
    final done = await frosted<bool>((ctx, update) {
      final primary = Theme.of(ctx).colorScheme.primary;
      final ios = IosColors.of(ctx);
      return [
        Row(
          children: [
            IosTextButton('取消', onPressed: () => Navigator.pop(ctx)),
            const Expanded(
              child: Text(
                '从资料库选择',
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
              ),
            ),
            IosTextButton(
              chosen.isEmpty ? '添加' : '添加 ${chosen.length} 个',
              onPressed: chosen.isEmpty ? null : () => Navigator.pop(ctx, true),
            ),
          ],
        ),
        IosGroup(
          footer: '选中的文件会整份带进这一轮，适合总结全文或逐页讲解。平时提问不用选，咕嘎会自己查。',
          children: [
            for (final f in files)
              Semantics(
                selected: chosen.contains(f),
                child: IosRow(
                  key: ValueKey('library-pick-${f.id}'),
                  tile: LibraryBadge(f.extension),
                  title: f.name,
                  subtitle: [
                    f.size,
                    f.workspaceId == null ? '所有课表' : libraryDate(f.updated),
                  ].join(' · '),
                  chevron: false,
                  trailing: Padding(
                    padding: const EdgeInsets.only(left: 10),
                    child: Icon(
                      chosen.contains(f)
                          ? Icons.check_circle_rounded
                          : Icons.circle_outlined,
                      size: 24,
                      color: chosen.contains(f) ? primary : ios.chevron,
                    ),
                  ),
                  onTap: () => update(() {
                    if (!chosen.remove(f) && chosen.length < room) {
                      chosen.add(f);
                    }
                  }),
                ),
              ),
          ],
        ),
      ];
    });
    if (done == true && current()) await _attachStored(chosen);
  }

  /// 附件条下面的「存入资料库」。
  Widget _saveRow(IosColors ios) => Padding(
    padding: const EdgeInsets.fromLTRB(18, 0, 14, 0),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('存入资料库', style: TextStyle(fontSize: 15)),
              Text(
                _savable.any((f) => f.pageCount > 0 || f.wholePdf != null)
                    ? '只保存文档文字，不保存 PDF 页图'
                    : '以后直接问，不用再选文件',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, color: ios.secondary),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        IosSwitch(
          key: const ValueKey('library-save'),
          value: _saveFiles,
          onChanged: (v) => setState(() => _saveFiles = v),
        ),
      ],
    ),
  );

  /// 发送成功后保存。不打断对话，同名文件自动编号，内容相同的跳过。
  Future<void> _keepFiles(List<ChatAttachment> sent) async {
    final store = library;
    if (store == null || sent.isEmpty) return;
    var added = 0;
    try {
      for (final file in sent) {
        final document = file.textDocument!.textOnly;
        if (await store.duplicate(document) != null) continue;
        await store.add(file.name, document, workspaceId: termId);
        added++;
      }
      if (mounted) notice(added == 0 ? '这份文件已在资料库' : '已存入资料库');
    } on LibraryException catch (e) {
      if (mounted) notice(e.message);
    } catch (_) {
      if (mounted) notice('未能存入资料库');
    }
  }

  /// 打开回答引用的那一页。文件换过版本时位置已经对不上，从头显示。
  Future<void> _openSource(Map ref) async {
    final store = library;
    if (store == null) return;
    await store.load();
    if (!mounted) return;
    final file = store.byId(ref['id']);
    if (file == null) return notice('这个文件已不在资料库');
    final same = file.version == ref['version'];
    if (!same) notice('文件已替换为新版本，从头显示');
    await Navigator.push<void>(
      context,
      aiRoute(
        context,
        (_) => LibraryContentPage(
          store: store,
          file: file,
          at: same && ref['at'] is int ? ref['at'] as int : null,
        ),
      ),
    );
  }

  Widget? _librarySources(Data m) {
    final refs = [
      if (m['libraryRefs'] case final List refs)
        for (final r in refs)
          if (r is Map && r['name'] is String && r['location'] is String) r,
    ];
    if (library == null || refs.isEmpty) return null;
    final ios = IosColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final r in refs)
            AiPressable(
              key: ValueKey('library-source-${r['id']}-${r['at']}'),
              radius: 9,
              onTap: () => _openSource(r),
              child: Semantics(
                button: true,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 32),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: ios.fill,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          r['name'] as String,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, color: ink),
                        ),
                      ),
                      Text(
                        ' · ${r['location']}',
                        maxLines: 1,
                        style: TextStyle(fontSize: 13, color: ios.secondary),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
