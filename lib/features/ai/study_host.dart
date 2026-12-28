part of 'assistant.dart';

extension _StudyHost on _AssistantState {
  StudyShelf get _studies =>
      incognito ? (_temporaryStudies ??= StudyShelf()) : _studyShelf;

  bool _canStudy(Data message) =>
      message['role'] == 'assistant' &&
      message['visualization'] != false &&
      message['failed'] != true &&
      message['externalTool'] != true &&
      message['insufficientEvidence'] != true &&
      message['stopped'] != true &&
      message['interrupted'] != true;

  static final _traces =
      Expando<Map<int, ({String source, TraceLesson? lesson})>>();

  Widget _traceReader(int i, String source, int index) {
    final message = session.messages[i];
    if (!_canStudy(message)) return const Text('推演暂不可用，请重试。');
    final cache = _traces[message] ??= {};
    if (cache[index]?.source != source) {
      cache[index] = (source: source, lesson: TraceLesson.parse(source));
    }
    final lesson = cache[index]!.lesson;
    if (lesson == null) return const Text('推演数据不完整，请重试。');
    return TraceView(
      key: ObjectKey(lesson),
      lesson: lesson,
      bottomInset: _dockOverlap,
    );
  }

  StudyItem? _studyItem(int i, String source, int index) {
    final message = session.messages[i];
    if (!_canStudy(message)) return null;
    final book = _studies.book(message, source, index, () {
      if (mounted &&
          termId == term.id &&
          identical(session.messages.elementAtOrNull(i), message)) {
        unawaited(persist());
      }
    });
    if (book == null) return null;
    final previous = i > 0 ? session.messages[i - 1] : null;
    final fileNames = previous?['hasFiles'] == true
        ? RegExp(r'^\[([^\]\r\n]{1,160})\]$', multiLine: true)
              .allMatches(previous!['content'] as String)
              .map((match) => match[1]!)
              .join('、')
        : '';
    final web = message['agentSearch'] == true || message['webQuery'] == true;
    final origin = [
      '第 ${i ~/ 2 + 1} 轮',
      if (fileNames.isNotEmpty)
        fileNames
      else if (previous?['hasAttachments'] == true)
        '含附件'
      else if (message['libraryRefs'] != null)
        '资料库'
      else if (web)
        '联网回答'
      else
        '对话生成',
    ].join(' · ');
    return (
      book: book,
      origin: origin,
      canAsk:
          !external &&
          !web &&
          i >= session.accessFrom &&
          message['libraryRefs'] == null &&
          message['inheritedLibraryRefs'] == null,
    );
  }

  Iterable<StudyItem> _courses() sync* {
    for (var i = session.messages.length - 1; i >= 0; i--) {
      final m = session.messages[i];
      if (m['role'] != 'assistant' || m['content'] is! String) continue;
      final text = m['content'] as String;
      if (!text.toLowerCase().contains('study')) continue;
      var index = 0;
      for (final b in replyBlocks(_displayReply(i, m, text))) {
        if (b.incomplete || b.language.replaceAll('_', '-') != 'guga-study') {
          continue;
        }
        final item = _studyItem(i, b.source, index++);
        if (item != null) yield item;
      }
    }
  }

  // 草稿走原输入框和附件授权流程，不把本地答题记录自动拼进模型请求。
  void _studyDraft(
    String text, {
    bool attachFiles = false,
    bool followUp = false,
  }) {
    if (!mounted || term.id != termId || !widget.active || external) return;
    if (busy || _preparing || _editingQueue != null) {
      notice('请先完成当前操作');
      return;
    }
    if (input.text.trim().isNotEmpty || (followUp && _shown.isNotEmpty)) {
      notice('请先处理输入框里的草稿或附件，再回来继续');
      return;
    }
    _draftSkill = null;
    _pendingStudy = followUp ? StudyIntent.quote : StudyIntent.start;
    input.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    beginTyping();
    if (attachFiles) attach();
  }

  Future<void> studyHub() async {
    final target = session;
    final shelf = _studies;
    final temporary = incognito;
    final result = await Navigator.push(
      context,
      aiRoute<Object>(
        context,
        (_) => StudyHub(
          configured: !external,
          visualization: visualization,
          attached: _shown.isNotEmpty,
          temporary: temporary,
          items: _courses().toList(),
          sample: () async => (
            book: await shelf.demo(
              workspace: termId,
              temporary: temporary,
              directory: storage.directory,
              failed: () => notice('示例进度保存失败，请检查可用空间'),
            ),
            origin: '本机自编 · 离线示例',
            canAsk: !external,
          ),
        ),
      ),
    );
    if (!mounted || !identical(target, session) || term.id != termId) return;
    switch (result) {
      case StudyAction.settings:
        await settings();
      case (StudyAction.attach, String topic):
        _studyDraft(
          '只用本次附件${topic.isEmpty ? "" : "中的「$topic」内容"}生成互动复习课程，分课讲解、举例并附随堂测试。请先读取材料并标明位置。没有附件或找不到依据时先问我，不沿用旧材料。',
          attachFiles: true,
        );
      case String draft:
        _studyDraft(draft);
      case (StudyIntent.quote, String draft):
        _studyDraft(draft, followUp: true);
    }
  }

  Widget _studyReader(int i, String source, int index) {
    final item = _studyItem(i, source, index);
    if (item == null) return const Text('练习暂不可用，请让助手重新生成。');
    final message = session.messages[i];
    void draft(String text) {
      if (_messageCanAct(message, i) &&
          item.canAsk &&
          i >= session.accessFrom) {
        _studyDraft(text, followUp: true);
      }
    }

    return StudyReader(
      item,
      inline: true,
      bottomInset: _dockOverlap,
      draft: item.canAsk ? draft : null,
      outline: () async {
        final result = await Navigator.push(
          context,
          aiRoute<String>(
            context,
            (_) => StudyOutline(item, temporary: incognito),
          ),
        );
        if (result != null) draft(result);
      },
    );
  }
}
