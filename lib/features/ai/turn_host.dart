part of 'assistant.dart';

/// 页面只保留当前轮和一个在其他会话继续的轮次。切换时整体交接。
class _PageTurn {
  _PageTurn(
    this.turn,
    this.consents,
    this.temporary,
    this.finished,
    this.queued,
  );
  final Completer<void> finished;
  // 回答失败仍可重试，保存失败则不能自动发送下一轮。
  bool persisted = false;
  Object? waitingAction;
  final bool queued;
  bool get keepRow =>
      queued ||
      target.hasQueuedMessages ||
      target.questionOf(turn.run.runId) != null;
  final bool temporary;
  final ChatTurn turn;
  final ProviderConsentStore consents;
  TaskRecovery? recovery;
  ChatSession get target => turn.target;

  /// 正在等用户确认的修改。切走再回来时确认卡还在。
  final ask = ValueNotifier<_TurnAsk?>(null);
  _TurnQuestion? question;

  /// 本轮第一次写入前的课表和已写入的内容，整轮可以一次撤销。
  LocalTerm? before;
  int revision = 0;
  final written = <String>[];

  /// 存进别处的结果。回答没能收尾时要告诉用户。
  final saved = <String>[];
}

extension _TurnHost on _AssistantState {
  Future<void> _runRequest(
    AgentBudget budget,
    TurnInput prepared,
    VoidCallback onSuccess,
    Completer<void> finished,
    QueuedMessage? queued,
    FigureOrigin? figureOrigin,
  ) async {
    final directReply = figureOrigin != null;
    if (term.id != termId) return notice('课表已切换，请重新进入助手');
    final readTerm = AgentRun.termReader(term, () => term);
    final target = prepared.session;
    final decision = prepared.decision;
    final webQuery = prepared.webQuery;
    final compress = prepared.compress;
    var epoch = _memoryEpoch;
    if (queued == null) FocusManager.instance.primaryFocus?.unfocus();
    final revision = store.revision;
    final e = endpoint;
    if (e == null) {
      if (compress || prepared.edited || directReply) return;
      session.provider = null;
      session.record(
        'assistant',
        aiBuiltinEnabled ? visibleReply(prepared.text) : prepared.text,
      );
      parse(session.messages.last, revision, decision);
      setState(() {
        _stopped = null;
        input.clear();
        _clearAttachments();
        _menu = null;
      });
      bottom(force: true);
      await persist();
      return;
    }
    if (!aiBuiltinEnabled) return;
    final temporary = incognito;
    final requestSettings = profiles;
    final originalInput = input.text;
    final originalFiles = [...files];
    bool stillHere() =>
        mounted &&
        widget.active &&
        epoch == _memoryEpoch &&
        term.id == termId &&
        identical(requestSettings, profiles) &&
        (directReply
            ? !session.hasQueuedMessages
            : queued == null
            ? originalInput == input.text && listEquals(originalFiles, files)
            : _canDispatch &&
                  !_queue.paused &&
                  _queue.items.contains(queued)) &&
        store.revision == revision &&
        endpoint == e;
    bool active() => budget.active && stillHere();
    if (prepared.hasReadablePdf) {
      final scope = await _choosePdfScope(
        prepared,
        Uri.parse(e.url).authority,
        budget,
      );
      if (scope == null || !active()) return;
      if (scope == _PdfScope.full) prepared.approveFullPdfText();
    } else if (prepared.attachments.isNotEmpty) {
      if (prepared.attachments.any((f) => f.wholePdf != null)) {
        return notice('当前无法发送整份图文，请重新选择附件');
      }
      final images = prepared.attachments.where((f) => f.image != null).length;
      final hasFiles = images < prepared.attachments.length;
      final pages = prepared.attachments.fold(0, (n, f) => n + f.pageCount);
      final contents = [
        if (images > 0) '$images 张图片',
        if (pages > 0)
          '$pages 张所选 PDF 页图\n${_selectedPdfPages(prepared.attachments)}',
        if (hasFiles)
          prepared.attachments.any((f) => f.textDocument != null)
              ? '文件名及回答所需的文档片段'
              : '文件名',
      ].join('、');
      final approved = await confirm(
        '发送本轮附件？',
        '将向 ${Uri.parse(e.url).authority} 发送 $contents。'
            '${pages > 0 ? '不发送 PDF 原件，页图不存入聊天或资料库。' : ''}'
            '${hasFiles ? '文件仅本轮可读，回答中的引文可能保存在会话里。' : ''}',
      );
      if (!approved || !active()) return;
    }
    final normalizedOrigin = normalizeApiOrigin(e.url);
    if (webQuery == null &&
        target.provider != normalizedOrigin &&
        target.hasContext) {
      if (!await confirm(
            '更换服务商',
            '历史对话和摘要将发送到 ${Uri.parse(e.url).host}。也可以先清空上下文。',
          ) ||
          !active()) {
        return;
      }
      providerConsents.clearOnce();
    }
    if (!identical(target, session)) {
      if (!active()) return;
      switchSession(
        target,
        temporary: incognito,
        keepDraft: true,
        keepBudget: true,
      );
      epoch = _memoryEpoch;
    }
    // 独立的服务商长期记忆发送授权（与历史对话切换授权分开处理）
    if (!compress &&
        webQuery == null &&
        !prepared.hasAttachments &&
        decision.memory &&
        (!temporary || target.temporaryPersonalization) &&
        memoryEnabled &&
        capabilityPolicy.allows(AiCapability.readMemory)) {
      final firstUse = !memoryReviewSeen;
      if (firstUse) {
        if (!mounted || !active()) return;
        final both = autoMemory && referenceChats;
        _dismissMemoryGuide();
        final choice = await showMemoryPrivacy(
          context,
          host: Uri.parse(e.url).host,
          bothEnabled: both,
        );
        if (choice == null || !active()) return;
        setState(() {
          memoryReviewSeen = true;
          memoryGuideSeen = true;
          if (choice == ProviderConsentDecision.allowAlways ||
              choice == ProviderConsentDecision.deny) {
            autoMemory = choice == ProviderConsentDecision.allowAlways;
            referenceChats = autoMemory;
          }
          if (choice != ProviderConsentDecision.unset) {
            // 升级前持久化的允许不能在单次许可消费后再次生效。
            if (choice == ProviderConsentDecision.allowOnce) {
              providerConsents.record(e.url, ProviderConsentDecision.unset);
            }
            providerConsents.record(e.url, choice);
          }
        });
        await savePrefs();
        if (!active()) return;
        if (!temporary) unawaited(_recoverReviews());
      }
      final prePolicy = _buildMemoryPolicy(providerUrl: e.url);
      if (!firstUse &&
          prePolicy
              .evaluate(MemoryOperation.autoRecall)
              .requiresProviderConsent) {
        final loadedMemories = await memory!.load();
        if (!active()) return;
        final hasVisible = loadedMemories.any(
          (m) => prePolicy.canAccessScope(
            scope: m.scope.name,
            itemWorkspaceId: m.workspaceId,
            itemSessionId: m.sessionId,
          ),
        );
        if (hasVisible || autoMemory || referenceChats) {
          final decision = await askMemoryProviderConsent(
            Uri.parse(e.url).host,
          );
          if (!active()) return;
          providerConsents.record(e.url, decision);
          if (decision == ProviderConsentDecision.allowAlways ||
              decision == ProviderConsentDecision.deny) {
            await savePrefs();
          }
        }
      }
    }
    // 资料库按接口单独授权，与长期记忆分开。没有可查的文件时不打扰。
    if (library case final files?
        when !compress &&
            webQuery == null &&
            !prepared.contextual &&
            !incognito &&
            decision.memory &&
            normalizedOrigin != null) {
      await files.load();
      if (!mounted || !active()) return;
      if (files.allows(normalizedOrigin) == null &&
          files.candidates(termId).isNotEmpty) {
        final allowed = await askLibraryConsent(
          context,
          Uri.parse(e.url).authority,
        );
        if (!active()) return;
        if (allowed != null) {
          try {
            await files.setAllowed(normalizedOrigin, allowed);
          } catch (_) {
            notice('未能保存资料库授权，本轮不查找文件');
          }
        }
      }
    }
    if (!mounted || !active()) return;

    var ok = false;
    late final ChatTurn turn;
    late final _PageTurn owner;
    bool visible() =>
        mounted &&
        widget.active &&
        identical(_foreground, owner) &&
        identical(session, target);
    bool valid() =>
        mounted &&
        widget.active &&
        term.id == termId &&
        term.id == target.term &&
        (incognito == temporary ||
            (!temporary && identical(_background, owner))) &&
        endpoint == e &&
        (turn.sent || stillHere()) &&
        (visible() || identical(_background, owner));
    void inform(String text) {
      if (visible()) notice(text);
    }

    bool foreground() =>
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    Future<bool> approve(Future<bool> Function() ask) async {
      if (!visible() || !turn.active()) return false;
      final visit = _memoryEpoch;
      return await ask() &&
          visit == _memoryEpoch &&
          foreground() &&
          visible() &&
          turn.active();
    }

    turn = ChatTurn(
      target: target,
      budget: budget,
      visualization: visualization,
      isCurrent: valid,
      onTimeout: () {
        if (turn.sent) turn.keepInterrupted = true;
        if (!visible() || turn.run.timeStop) return;
        // 受保护的回复统一从中断快照恢复，避免停止气泡重放未展示的尾段。
        if (turn.sent &&
            (owner.keepRow || turn.protectedReply || !turn.canResumeReply)) {
          return;
        }
        final kept = turn.captureStopped();
        if (kept != null) setState(() => _stopped = kept);
        if (_stopped == null) {
          notice(budget.stopReason ?? budget.timeoutMessage);
        }
      },
      publish: (view) {
        if (!visible() || !turn.active()) return;
        live.value = view;
        if ((view.body.isNotEmpty ||
                view.thinking ||
                view.reasoning.isNotEmpty ||
                view.activities.isNotEmpty) &&
            !_pausedFollow) {
          if (turn.reply.hasFigureAnchor && !_preferBottom) {
            _followFigure();
          } else {
            bottom();
          }
        }
      },
    );
    // 固定本轮的服务商授权，不能借用另一个对话稍后取得的「本次允许」。
    final consents = ProviderConsentStore()
      ..record(e.url, providerConsents.decisionFor(e.url));
    owner = _PageTurn(turn, consents, temporary, finished, queued != null);
    if (webQuery == null) {
      final media = MediaQuery.of(context);
      turn.reply.renderCheck = GugaRenderProbe(
        view: View.of(context),
        onPlotWarning: turn.run.activity,
        width: math.max(1, (context.size?.width ?? media.size.width) - 36),
        theme: Theme.of(context),
        media: media,
        term: decision.localFigures ? term : null,
        capabilities: capabilityPolicy,
      ).check;
    }
    setState(() {
      _foreground = owner;
      _runOpen = null;
      _stopped = null;
      _menu = null;
      cheering = false;
      _petHidden = null;
    });
    _petCalm?.cancel();
    _spoken = 0;
    livePet?.face = PetFace.calm;
    turn.run.currentTerm = readTerm;
    target.pendingTask = null;
    if (budget.policy.recovery &&
        !incognito &&
        !compress &&
        webQuery == null &&
        !prepared.contextual &&
        prepared.retry == null &&
        prepared.question.isNotEmpty &&
        !TurnInput.containsCredential(profiles, prepared.question)) {
      owner.recovery = TaskRecovery(storage, turn, e, prepared.question, term)
        ..install();
    }
    // 关闭长期记忆时仍可向同一接口预写本会话摘要。「本次允许」由调度时核对。
    bool canPrecompute() => !memoryEnabled || memoryReviewSeen;
    final summaries = canPrecompute() ? _summaries : null;
    if (summaries == null) _summaries.cancel();
    final dispatch = ChatDispatch(
      precompute: summaries,
      figureOrigin: figureOrigin,
      turn: turn,
      input: prepared,
      settings: requestSettings,
      endpoint: e,
      term: term,
      policy: _buildMemoryPolicy(providerUrl: e.url, owner: owner),
      service: memoryService!,
      archive: storage,
      library: library,
      figures: activeUiRegistry,
      cards: () => cardState,
      companion: livePet != null,
    );
    try {
      final done = await dispatch.execute(
        allowTavily: widget.allowTavily,
        autoCompact: autoCompact,
        previousUsage: usage,
        autoCompactThreshold: autoCompactThreshold,
        informRecipient: () => approve(() => showTavilyNotice(context)),
        readPage: widget.readPage,
        approveMcp: (request) => approve(() => askMcp(context, request)),
        // ignore: invalid_use_of_visible_for_testing_member
        actions: aiBuiltinEnabled && AgentActions.enabled
            ? _actionsFor(
                owner,
                readTerm,
                () =>
                    prepared.contextual || dispatch.answer?.usedLibrary == true,
                decision.userAttachment,
              )
            : null,
        askUser: (id, request) => _askUser(owner, id, request),
        approveContext: (access) => approve(
          () =>
              confirm(access.title, access.description(Uri.parse(e.url).host)),
        ),
        onSent: () {
          turn.markSent();
          if (temporary) target.choiceLocked = true;
          if (queued != null) {
            if (!_queue.sent(queued, target.messages.last)) {
              budget.cancel();
              throw const AiEndpointException(
                '待发消息已变化',
                kind: AiErrorKind.unauthorized,
              );
            }
            turn.keepInterrupted = true;
            unawaited(_saveInterrupted(owner));
            setState(() {
              _figureOffset = null;
              _pausedFollow = false;
            });
            bottom(force: true);
            return;
          }
          _keepImages(prepared.attachments);
          final keep = _saveFiles
              ? [
                  for (final f in _savable)
                    if (prepared.attachments.contains(f)) f,
                ]
              : const <ChatAttachment>[];
          unawaited(_keepFiles(keep));
          setState(() {
            if (!directReply) _saveFiles = false;
            _figureOffset = null;
            _pausedFollow = false;
            _preferBottom = false;
            _manualScrollDir = 0;
            if (!directReply &&
                !prepared.keepDraft &&
                (webQuery == null || input.text.trim() == webQuery)) {
              input.clear();
              if (webQuery == null && !prepared.fromCard) {
                _clearAttachments();
                _photosOpen = false;
              }
            }
          });
          bottom(force: true);
        },
        notice: inform,
        currentPolicy: () => valid() ? _buildMemoryPolicy(owner: owner) : null,
        foregroundPolicy: () =>
            valid() &&
                (turn.reply.historyCurrent == null || visible()) &&
                WidgetsBinding.instance.lifecycleState ==
                    AppLifecycleState.resumed
            ? _buildMemoryPolicy(owner: owner)
            : null,
      );
      if (!done || !turn.active()) return;
      if (visible() && dispatch.compressed) usage = null;
      final answer = dispatch.answer;
      final message = dispatch.message;
      if (!visible() && message != null) {
        parse(
          message,
          revision,
          decision,
          expired: true,
          verified: answer?.changes ?? const [],
        );
        if (answer?.proposed.isNotEmpty == true) {
          message['status'] = pendingOperationStatus;
        }
      } else if (answer != null && message != null) {
        _chatTitles.addAll(answer.chatTitles);
        if (!temporary) _memoryById.addAll(answer.cache);
        if (answer.saved.isNotEmpty) _restoreNotices();
        for (final action in answer.proposed) {
          _queueConfirmation(message, action);
        }
        // 本轮的页图和文字不会进入下一次追问，按实际历史估算剩余空间。
        usage = prepared.pdfReading == null ? answer.usage : null;
        parse(
          message,
          owner.before == null ? revision : owner.revision,
          decision,
          verified: answer.changes,
        );
      }
      if (turn.reply.companion && message != null) {
        final from = Spoken.startIn(message['content'], turn.reply.saying);
        if (from > 0) message['saidFrom'] = from;
      }
      _recordWrites(owner, message);
      ok = true;
    } catch (error, stack) {
      dispatch.fail(error, inform, stack);
      final last = target.messages.lastOrNull;
      if (last?['role'] == 'assistant' && last?['failed'] == true) {
        if (owner.saved.isNotEmpty) {
          last!['content'] = [last['content'], ...owner.saved].join('\n\n');
        }
        _recordWrites(owner, last);
      }
    } finally {
      if (owner.before != null && mounted) {
        // 用户中途停止，回答没有留下，但确认过的修改是真的。
        notice('已确认的 ${owner.written.length} 项修改已写入课表');
      }
      final background = identical(_background, owner);
      final interrupted =
          (background || visible()) &&
              !turn.active() &&
              (turn.keepInterrupted ||
                  turn.sent && turn.run.timeStop && valid())
          ? turn.interruptedCopy()
          : null;
      // 释放轮次归属前核对，失效的目标不能作为恢复点重新挂回。
      final resumable = interrupted != null && turn.canResumeReply;
      if (interrupted != null && resumable && turn.run.timeStop) {
        final row = interrupted.messages.last;
        row['limitStop'] = turn.run.limitStop(readTerm());
        // 有正文时卡片已说明停在哪里。一个字都没写时，保留超时原因。
        if ('${row['content']}'.trim().isNotEmpty) row.remove('error');
      }
      final limited =
          dispatch.message?['limitStop'] != null ||
          interrupted?.messages.last['limitStop'] != null;
      final accepted = turn.finish(success: ok);
      if (accepted && ok && temporary && !limited) onSuccess();
      if (accepted && !ok || limited) {
        target.queueFor(incognito: temporary).pause();
      }
      final answer = dispatch.answer;
      if ((background || !accepted || !ok) && answer != null) {
        _confirmations.reject(dispatch.message, answer.proposed);
      }
      if (background) _background = null;
      if (mounted && identical(turn, _turn)) {
        final last = target.messages.lastOrNull;
        // 只给这一页刚交付的文档图留下引用入口，读档和中断恢复不会生成它。
        final prior = _lastPdfLesson;
        // 只衔接本页刚交付的同一份资料。切换会话、接收方、附件或撤销后即失效。
        final source =
            prepared.pdfReading != null &&
                prepared.attachments.length == 1 &&
                prepared.attachments.single.wholePdf != null &&
                prepared.attachments.single.pageCount == 0 &&
                (prepared.study == null ||
                    prepared.study == StudyIntent.material) &&
                target.messages.length >= 2
            ? target.messages[target.messages.length - 2]
            : prepared.pdfFollowUp &&
                  prior != null &&
                  prior.epoch == epoch &&
                  identical(prior.recipient.target, requestSettings) &&
                  identical(prior.chat.target, target) &&
                  target.messages.length >= 4 &&
                  identical(
                    target.messages[target.messages.length - 3],
                    prior.answer.target,
                  )
            ? prior.source.target
            : null;
        // 已确认发送的原件和本次回答是两份不同的授权。失败、限额或不能引用的
        // 回答不进入下一问；它们也不撤销仍在同一会话中的原件。
        _lastPdfLesson =
            accepted &&
                turn.sent &&
                epoch == _memoryEpoch &&
                identical(target, session) &&
                identical(requestSettings, profiles) &&
                endpoint == e &&
                !temporary &&
                !background &&
                !prepared.edited &&
                source != null &&
                prepared.selected.isEmpty &&
                !turn.run.usedUserSkill &&
                last?['role'] == 'assistant'
            ? (
                epoch: epoch,
                run: turn.run.runId,
                chat: WeakReference(target),
                answer: WeakReference(last!),
                source: WeakReference(source),
                document: prepared.pdfFollowUp
                    ? prior!.document
                    : prepared.attachments.single.wholePdf!,
                canQuoteAnswer:
                    ok &&
                    !limited &&
                    !turn.sources.hasMemoryInputs &&
                    (prepared.pdfFollowUp
                        ? turn.sources.isolatedLesson
                        : turn.sources.allowsToolReplay) &&
                    !turn.sources.replayedWorkspace,
                previous: _pdfPrevious(prepared, source, last),
                recipient: WeakReference(requestSettings),
              )
            : null;
        _lastDocumentFigure =
            accepted &&
                ok &&
                !limited &&
                !temporary &&
                !prepared.edited &&
                prepared.attachments.isNotEmpty &&
                prepared.attachments.every(
                  (f) =>
                      f.textDocument != null &&
                      f.pageCount == 0 &&
                      f.fullPdfPageCount == 0,
                ) &&
                prepared.selected.isEmpty &&
                !turn.run.usedUserSkill &&
                prepared.study == null &&
                !turn.sources.hasMemoryInputs &&
                last?['privateFigures'] == true
            ? (run: turn.run.runId, epoch: epoch)
            : null;
        if (accepted && _runOpen != null && last?['role'] == 'assistant') {
          _processOpen[last!] = _runOpen;
        }
        _faceAfter(failed: accepted && !ok);
        setState(() {
          _foreground = null;
          cheering = accepted && ok;
        });
        if (accepted && ok) {
          cheer?.cancel();
          cheer = Timer(const Duration(milliseconds: 2600), () {
            if (mounted) setState(() => cheering = false);
          });
        }
        if (!_pausedFollow) {
          if (turn.reply.hasFigureAnchor && !_preferBottom) {
            _followFigure();
          } else {
            bottom();
          }
        }
      }
      Future<bool> saveResult(ChatSession result) async {
        if (identical(_activeBudget, budget)) _savingTurn = owner;
        final hidden =
            background ||
            !foreground() ||
            ModalRoute.isCurrentOf(context) == false;
        owner.persisted = await _saveTurnResult(
          turn,
          result,
          hidden ? e : null,
          () => dispatch.answer?.memoryInputsCurrent != false,
        );
        return owner.persisted;
      }

      if (interrupted != null) {
        interrupted.pendingTask = resumable && !limited
            ? owner.recovery?.pending
            : null;
        if (limited ||
            background ||
            owner.keepRow ||
            turn.run.budget.stopReason != null) {
          target
            ..messages = interrupted.messages
            ..provider = interrupted.provider
            ..title = interrupted.title
            ..pendingTask = interrupted.pendingTask;
        }
        if (!temporary) await saveResult(interrupted);
      } else if (accepted &&
          !temporary &&
          (dispatch.sent || (compress && ok))) {
        if (!ok && turn.keepInterrupted && owner.recovery?.pending != null) {
          target.pendingTask = owner.recovery?.pending;
          target.messages.last['runId'] = turn.run.runId;
        }
        final visit = _memoryEpoch;
        final message = dispatch.message;
        final reviewDue =
            ok &&
            message != null &&
            dispatch.answer?.canReview == true &&
            periodicReviewer?.shouldTrigger(target, dispatch.policy) == true;
        if (reviewDue) {
          final previous = target.reviewJob;
          target.reviewJob = {
            'route': ModelAdapter.identity(e),
            'answer': target.messages.indexOf(message),
            if (previous?['after'] != null) 'after': previous!['after'],
            if (previous?['failures'] != null)
              'failures': previous!['failures'],
          };
        }
        final saved = await saveResult(target);
        if (saved && ok && !limited) onSuccess();
        bool reviewing() =>
            mounted &&
            widget.active &&
            !background &&
            _background == null &&
            visit == _memoryEpoch &&
            term.id == termId &&
            endpoint == e &&
            identical(requestSettings, profiles) &&
            identical(session, target) &&
            !busy &&
            !incognito;
        Future<void>? precompute;
        if (ok &&
            !limited &&
            saved &&
            message != null &&
            summaries != null &&
            autoCompact &&
            reviewing() &&
            (WidgetsBinding.instance.lifecycleState ==
                    AppLifecycleState.resumed ||
                WidgetsBinding.instance.lifecycleState ==
                    AppLifecycleState.inactive)) {
          final threshold = autoCompactThreshold;
          precompute = summaries.schedule(
            dispatch,
            // 切标签、系统失焦和只读浏览设置都不改变摘要授权。
            // 以实时接口、窗口和权限核对，不依赖页面访问次数或配置对象身份。
            currentPolicy: () =>
                mounted &&
                    canPrecompute() &&
                    autoCompact &&
                    threshold == autoCompactThreshold &&
                    turn.run.visualization == visualization &&
                    !incognito &&
                    identical(session, target) &&
                    profiles.effectiveWindow ==
                        requestSettings.effectiveWindow &&
                    endpoint == e &&
                    term.id == termId
                ? _buildMemoryPolicy()
                : null,
            account: (remaining) {
              final runMetrics = message['runMetrics'] as Map;
              runMetrics.addAll(remaining.counts);
              runMetrics.addAll(summaries.metricsFor(dispatch));
              // 新一轮已有暂存提问时，计量随新一轮正常保存，不能提前写出草稿。
              if (!busy && !_preparing) unawaited(persist());
            },
          );
        }
        if (reviewDue && saved && mounted) {
          _queueReview(
            target,
            adapter: turn.run.modelFor(e),
            afterSummary: precompute,
          );
          if (background ||
              !widget.active ||
              WidgetsBinding.instance.lifecycleState !=
                  AppLifecycleState.resumed) {
            _periodicReviewer?.flush();
          }
        } else if (precompute != null) {
          unawaited(precompute);
        }
      } else if (!accepted &&
          !turn.keepInterrupted &&
          identical(_activeBudget, budget)) {
        try {
          await owner.recovery?.discard();
        } catch (_) {
          if (mounted) notice('未能清除本次恢复点');
        }
      }
    }
  }
}
