part of 'assistant.dart';

// 只有按标题另开话题才有可延续的标题行。成绩引用也要复查来源，但只用一次。
class _StudyTopic {
  const _StudyTopic(this.valid, {this.line, this.questionSource});
  final bool Function() valid;
  final String? line;
  // 用户可能先询问提示，再回到同一条消息里的原题继续作答。
  final Data? questionSource;
}

extension _StudyHost on _AssistantState {
  StudyShelf get _studies =>
      incognito ? (_temporaryStudies ??= StudyShelf()) : _studyShelf;

  bool _canStudy(Data message, {bool interruptedQuiz = false}) =>
      message['role'] == 'assistant' &&
      message['visualization'] != false &&
      message['externalTool'] != true &&
      message['insufficientEvidence'] != true &&
      (message['interrupted'] == true
          ? interruptedQuiz
          : message['failed'] != true && message['stopped'] != true);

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

  bool _canAskStudy(Data message, int i) =>
      !external &&
      i >= session.accessFrom &&
      message['agentSearch'] != true &&
      message['webQuery'] != true &&
      message['webSources'] == null &&
      message['inheritedWebSources'] == null &&
      message['libraryRefs'] == null &&
      message['inheritedLibraryRefs'] == null;

  ({VoidCallback? open})? _studyPage(Data message, int i, int file, int page) {
    final pages = message['studyPages'];
    if (pages is! List ||
        !pages.any((p) => p is List && listEquals(p, [file, page]))) {
      return null;
    }
    // 预览按钮只持有消息身份，点按和渲染后再取当前授权。历史题卡不能借用新附件的同号页。
    SelectedDocument? current() {
      final lesson = _lastPdfLesson;
      final root = lesson?.source.target;
      if (lesson == null ||
          root == null ||
          file != 1 ||
          page < 1 ||
          page > lesson.document.length ||
          !_messageCanAct(message, i) ||
          incognito ||
          lesson.epoch != _memoryEpoch ||
          !identical(lesson.chat.target, session) ||
          !identical(lesson.recipient.target, profiles) ||
          endpoint == null ||
          session.provider != normalizeApiOrigin(endpoint!.url)) {
        return null;
      }
      final start = session.messages.indexWhere(
        (m) => identical(m, root),
        session.accessFrom,
      );
      final end = session.messages.indexWhere(
        (m) => identical(m, lesson.answer.target),
        i,
      );
      if (start < 0 || start >= i || end < i) return null;
      return lesson.document;
    }

    if (current() == null) return (open: null);
    return (
      open: () {
        if (mounted) unawaited(previewPdfSource(context, page, current));
      },
    );
  }

  StudyItem? _studyItem(int i, String source, int index) {
    final message = session.messages[i];
    if (!_canStudy(message, interruptedQuiz: true)) return null;
    final book = _studies.book(message, source, index, () {
      if (mounted &&
          termId == term.id &&
          identical(session.messages.elementAtOrNull(i), message)) {
        unawaited(persist());
      }
    });
    if (book == null) return null;
    book.pageSource = (file, page) => _studyPage(message, i, file, page);
    book.pageLabel = (file, page) => studyPageLabel(message, file, page);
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
      canAsk: message['interrupted'] != true && _canAskStudy(message, i),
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

  // 默认单次引用，只有用户在标题上确认另开话题，才允许后续沿用。
  void _quoteStudy(String text, StudyBook book, {required _StudyTopic topic}) {
    if (!mounted || term.id != termId || !widget.active || external) return;
    if (!topic.valid()) return;
    if (busy || _preparing || _editingQueue != null) {
      notice('请先完成当前操作');
      return;
    }
    if (input.text.isNotEmpty || _shown.isNotEmpty) {
      notice('请先处理输入框里的草稿或附件，再回来继续');
      return;
    }
    _draftSkill = null;
    // 引用数据来自原卡，允许用户只留题干或成绩、改掉周围的提问。
    Iterable<String> quotedText(String value) sync* {
      final encoded = jsonEncode(value);
      if (text.contains(encoded)) {
        yield encoded.substring(1, encoded.length - 1);
      }
    }

    final questions = book.chapters.expand((c) => c.lesson.questions);
    _studyQuote = StudyQuote(
      text,
      [
        for (final chapter in book.chapters)
          if (chapter.finished) chapter.result,
        for (final q in questions) ...[
          if (q.question.runes.length > 1) ...quotedText(q.question),
          jsonEncode(q.answers),
        ],
      ],
      [
        ...quotedText(book.course.title),
        for (final chapter in book.chapters)
          ...quotedText(chapter.lesson.title),
        for (final q in questions)
          if (q.question.runes.length == 1) ...quotedText(q.question),
      ],
      topic.questionSource == null
          ? null
          : questions
                .map((q) => jsonEncode([q.question, q.answers]))
                .where(text.contains)
                .singleOrNull,
    );
    _studyTopic = topic;
    input.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    beginTyping();
  }

  Future<void> practiceRecords() async {
    final target = session;
    final epoch = _memoryEpoch;
    final recipient = endpoint;
    final items = _courses().toList();
    if (items.isEmpty) return;
    final result = await Navigator.push(
      context,
      aiRoute<({StudyBook book, String text})>(
        context,
        (_) => StudyRecords(items, temporary: incognito),
      ),
    );
    if (result == null) return;
    bool valid() =>
        mounted &&
        identical(target, session) &&
        term.id == termId &&
        epoch == _memoryEpoch &&
        recipient == endpoint &&
        _courses().any(
          (item) => item.canAsk && identical(item.book, result.book),
        );
    _quoteStudy(result.text, result.book, topic: _StudyTopic(valid));
  }

  Widget _studyReader(int i, String source, int index) {
    final item = _studyItem(i, source, index);
    if (item == null) return const Text('练习暂不可用，请让助手重新生成。');
    final message = session.messages[i];
    final names = i > 0 ? session.messages[i - 1]['fileNames'] : null;
    bool canQuote(String title) =>
        !TurnInput.containsCredential(profiles, title) &&
        !(names is List &&
            names.whereType<String>().any(
              (name) => title.toLowerCase().contains(name.toLowerCase()),
            ));
    final epoch = _memoryEpoch;
    final recipient = endpoint;
    final content = message['content'];
    bool available() =>
        epoch == _memoryEpoch &&
        recipient == endpoint &&
        _messageCanAct(message, i) &&
        _canStudy(message) &&
        message['content'] == content &&
        _canAskStudy(message, i);
    void draft(String text) {
      _quoteStudy(
        text,
        item.book,
        topic: _StudyTopic(available, questionSource: message),
      );
    }

    void startTopic(String title) {
      bool valid() => available() && canQuote(title);
      if (!valid()) return;
      final line = jsonEncode(title);
      _quoteStudy(
        '用以下标题开始新话题，请带我学。\n$line\n',
        item.book,
        topic: _StudyTopic(valid, line: line),
      );
    }

    void continueLesson() {
      final chapter = item.book.chapters.last;
      bool valid() =>
          available() && chapter.finished && canQuote(chapter.lesson.title);
      if (!valid()) return;
      _quoteStudy(
        chapter.nextLessonDraft,
        item.book,
        topic: _StudyTopic(valid),
      );
    }

    final active = available();
    return StudyReader(
      item,
      inline: true,
      bottomInset: _dockOverlap,
      draft: item.canAsk ? draft : null,
      canQuoteTitle: canQuote,
      startTopic: active ? startTopic : null,
      continueLesson: active ? continueLesson : null,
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
