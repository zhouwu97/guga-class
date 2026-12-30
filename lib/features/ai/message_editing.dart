part of 'assistant.dart';

extension _MessageEditing on _AssistantState {
  bool _replacesStopped(StoppedTurn stopped) {
    final last = session.messages.lastOrNull;
    return session.messages.length >= session.historyFrom + 2 &&
        last?['interrupted'] == true &&
        last?['runId'] == stopped.runId;
  }

  MessageEdit _stoppedEdit(StoppedTurn stopped) {
    if (!_replacesStopped(stopped)) return stopped.edit;
    final index = session.messages.length - 2;
    return MessageEdit.fromMessage(
      session.forkBefore(index, inPlace: true),
      session.messages[index],
    );
  }

  Future<void> _restoreInput(Data source) async {
    if (source.containsKey('continues') || StudyQuote.sentExplanation(source)) {
      return;
    }
    if (source['role'] != 'user' || busy || _requestBlocked) return;
    if (input.text.isNotEmpty || _items.isNotEmpty) {
      return notice('请先处理输入框里的草稿');
    }
    final owner = _memoryEpoch;
    final refs = messageImages(source);
    final images = await _restoreImages(refs.take(_attachmentLimit).toList());
    if (!mounted ||
        !widget.active ||
        owner != _memoryEpoch ||
        busy ||
        _requestBlocked ||
        input.text.isNotEmpty ||
        _items.isNotEmpty) {
      return;
    }
    final text = originalInput(source);
    if (source['hasImages'] == true && images.isEmpty) {
      notice('原图已不在本机，请重新添加图片');
    } else if (images.length < refs.length) {
      notice('部分原图无法恢复，已添加 ${images.length} 张图片');
    }
    if (StudyQuote.restore(source, text) case final quote?) {
      final recipient = endpoint;
      final target = session;
      bool valid() =>
          mounted &&
          identical(session, target) &&
          owner == _memoryEpoch &&
          recipient == endpoint &&
          session.messages
              .skip(session.accessFrom)
              .any((m) => identical(m, source));
      _studyQuote = quote;
      _studyTopic = (line: null, valid: valid);
    }
    input.text = text;
    _restoredQuestion = source;
    _items.addAll(
      images.map((f) => ComposerItem.ready(f, key: const Uuid().v4())),
    );
    beginTyping();
  }

  Future<void> _rewriteMessage(int index, {required bool ask}) async {
    final owner = _memoryEpoch;
    // 读图也会等写队列。先核对本次保存，再读取原图和复制最新的待发队列。
    if (_savingTurn case final save?) {
      if (!await _waitForTurnSave(save)) return;
    }
    await Future.wait([_preferencesReady, _profilesReady]);
    if (!mounted ||
        !widget.active ||
        owner != _memoryEpoch ||
        saving ||
        (_requestBlocked && _turn == null) ||
        external ||
        index < 0 ||
        index >= session.messages.length) {
      return;
    }
    closeMenu();
    endTyping();
    final before = session;
    final source = before.messages[index];
    if (source.containsKey('continues')) return;
    final current = endpoint;
    final refs = messageImages(source);
    final images = await _restoreImages(refs);
    if (!mounted ||
        !widget.active ||
        owner != _memoryEpoch ||
        session != before) {
      return;
    }
    final original = originalInput(source);
    final String? text;
    if (ask) {
      text = await editMessageDialog(
        context,
        original: original,
        temporary: incognito,
        hasImages: source['hasImages'] == true,
        images: images.length,
        missingImages: refs.length - images.length,
      );
    } else {
      if (source['hasImages'] == true && images.isEmpty) {
        if (mergedAttachments(source) || original.trim().isEmpty) {
          return notice('原图已不在本机，请重新添加图片');
        }
        notice('原图已不在本机，仅重发文字');
      } else if (images.length < refs.length) {
        notice('部分原图已不在本机，将重发剩余 ${images.length} 张图片');
      }
      text = original;
    }
    if (!mounted ||
        !widget.active ||
        owner != _memoryEpoch ||
        text == null ||
        saving ||
        (_requestBlocked && _turn == null) ||
        session != before ||
        current != endpoint ||
        session.messages.elementAtOrNull(index) != source) {
      return;
    }
    final target = session.forkBefore(index, inPlace: true);
    final reply = session.messages.elementAtOrNull(index + 1);
    final edit = MessageEdit.fromMessage(
      target,
      source,
      text: text,
      // 旧版单次搜索没有独立标记。
      storedSearch:
          source['webQuery'] == true &&
          reply?['agentSearch'] != true &&
          reply?['webQuery'] != true &&
          reply?['webSources'] is List,
    ).withImages(images);
    if (edit.quotesStudy && index < before.accessFrom) {
      return notice('引用已失效，请重新提问');
    }
    if (_turn != null) _abortTurn(rebuild: true);
    await request(edit: edit);
  }

  Future<void> _resendStopped(StoppedTurn stopped) async {
    if (!mounted ||
        !widget.active ||
        saving ||
        _preparing ||
        external ||
        _stopped != stopped ||
        stopped.sessionId != session.id) {
      return;
    }
    final owner = _memoryEpoch;
    final images = await _restoreImages(stopped.images);
    if (!mounted ||
        !widget.active ||
        owner != _memoryEpoch ||
        _stopped != stopped) {
      return;
    }
    if (stopped.hasImages && images.isEmpty) {
      if (stopped.text.trim().isEmpty) return notice('原图已不在本机，请重新添加图片');
      notice('原图已不在本机，仅重发文字');
    } else if (images.length < stopped.images.length) {
      notice('部分原图已不在本机，将重发剩余 ${images.length} 张图片');
    }
    await request(edit: _stoppedEdit(stopped).withImages(images));
  }

  Future<void> _editStopped(StoppedTurn stopped) async {
    final owner = _memoryEpoch;
    if (_savingTurn case final save?) {
      if (!await _waitForTurnSave(save)) return;
    }
    await Future.wait([_preferencesReady, _profilesReady]);
    if (!mounted ||
        !widget.active ||
        owner != _memoryEpoch ||
        saving ||
        _preparing ||
        external ||
        _stopped != stopped ||
        stopped.sessionId != session.id) {
      return;
    }
    closeMenu();
    endTyping();
    final before = session;
    final current = endpoint;
    final images = await _restoreImages(stopped.images);
    if (!mounted ||
        !widget.active ||
        owner != _memoryEpoch ||
        _stopped != stopped) {
      return;
    }
    final text = await editMessageDialog(
      context,
      original: stopped.text,
      temporary: incognito,
      hasImages: stopped.hasImages,
      images: images.length,
      missingImages: stopped.images.length - images.length,
      inPlace: true,
    );
    if (!mounted ||
        !widget.active ||
        owner != _memoryEpoch ||
        text == null ||
        saving ||
        _preparing ||
        session != before ||
        current != endpoint ||
        _stopped != stopped) {
      return;
    }
    await request(
      edit: _stoppedEdit(stopped).withText(text).withImages(images),
    );
  }
}
