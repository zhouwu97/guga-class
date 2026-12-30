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
      Expando<Map<int, ({String source, TraceRead result})>>();

  Widget _traceReader(int i, String source, int index) {
    final message = session.messages[i];
    if (!_canStudy(message)) return const Text('推演暂不可用，请重试。');
    final cache = _traces[message] ??= {};
    if (cache[index]?.source != source) {
      cache[index] = (source: source, result: TraceLesson.read(source));
    }
    final (:lesson, :error) = cache[index]!.result;
    if (lesson == null) return Text(error!);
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
    final fileNames =
        (previous?['fileNames'] as List?)?.whereType<String>().join('、') ?? '';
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

  // 就是普通聊天草稿。用户可直接改写、删除，或先发消息再补材料。
  Future<void> reviewInChat() async {
    if (!mounted || term.id != termId || !widget.active || !aiBuiltinEnabled) {
      return;
    }
    if (external) {
      await settings();
      if (!mounted || external || !widget.active || term.id != termId) return;
    }
    if (input.text.isEmpty && _editingQueue == null) {
      const text = '我想复习';
      input.value = const TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    }
    beginTyping();
  }

  // 仅从原卡片主动引用的题干、成绩需要限制后续轮次的历史。
  void _quoteStudy(String text) {
    if (!mounted || term.id != termId || !widget.active || external) return;
    if (busy || _preparing || _editingQueue != null) {
      notice('请先完成当前操作');
      return;
    }
    if (input.text.isNotEmpty || _shown.isNotEmpty) {
      notice('请先处理输入框里的草稿或附件，再回来继续');
      return;
    }
    _draftSkill = null;
    _studyQuote = text;
    input.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    beginTyping();
  }

  Future<void> practiceRecords() async {
    final target = session;
    final items = _courses().toList();
    if (items.isEmpty) return;
    final result = await Navigator.push(
      context,
      aiRoute<String>(
        context,
        (_) => StudyRecords(items, temporary: incognito),
      ),
    );
    if (!mounted || !identical(target, session) || term.id != termId) return;
    if (result != null) _quoteStudy(result);
  }

  Widget _studyReader(int i, String source, int index) {
    final item = _studyItem(i, source, index);
    if (item == null) return const Text('练习暂不可用，请让助手重新生成。');
    final message = session.messages[i];
    void draft(String text) {
      if (_messageCanAct(message, i) &&
          item.canAsk &&
          i >= session.accessFrom) {
        _quoteStudy(text);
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
