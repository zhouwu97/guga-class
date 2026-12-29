part of 'assistant.dart';

class _TurnQuestion {
  _TurnQuestion(_PageTurn owner, this.callId, this.request)
    : sessionId = owner.target.id,
      runId = owner.turn.run.runId,
      draft = QuestionDraft(request);
  final String sessionId, runId, callId;
  final AskRequest request;
  final QuestionDraft draft;
  final expires = DateTime.now().add(QuestionCard.lifetime);
  final result = Completer<AskResult>();

  void finish(AskResult value) {
    if (result.isCompleted || !identical(value.request, request)) return;
    result.complete(
      DateTime.now().isBefore(expires) ? value : request.end(AskStatus.expired),
    );
  }

  void expire() => finish(request.end(AskStatus.expired));
}

/// 回答过程中的一次确认，内容由这一轮自己保管，切换对话不会丢。
class _TurnAsk {
  _TurnAsk.changes(
    this.items,
    this.revision,
    this.webInContext,
    this.attachment,
    bool external,
  ) : plan = null,
      chosen = items.where((c) => !external || !c.deleting).toSet();
  _TurnAsk.plan(StudyPlan this.plan, this.attachment)
    : items = const [],
      webInContext = false,
      chosen = const {},
      revision = 0;
  final List<AiChange> items;
  final Set<AiChange> chosen;
  final bool webInContext, attachment;
  final int revision;
  final StudyPlan? plan;
  final _answer = Completer<Object?>();
  void answer(Object? value) {
    if (!_answer.isCompleted) _answer.complete(value);
  }
}

extension _TurnActions on _AssistantState {
  void parse(
    Data m,
    int revision,
    TurnAccess decision, {
    bool expired = false,
    List<AiChange>? verified,
  }) {
    if (m['externalTool'] == true ||
        m['webSources'] != null ||
        m['story'] == true) {
      return;
    }
    final raw = changePayload(m['content']);
    if (raw == null) {
      if (RegExp(r'```json\s*\{\s*"(courses|exams)"').hasMatch(m['content'])) {
        m['error'] = '变更代码不完整，请重新生成';
      }
      return;
    }
    try {
      // 仅外部粘贴在此解析，内置回答复用交付前校验过的对象。
      final items = verified ?? parseAiReply(raw, term);
      if (items.isEmpty ||
          !items.every(
            (c) => capabilityPolicy.allowsChange(c, decision.changeKinds),
          )) {
        m['error'] = '变更超出本轮权限范围，未生成课表变更。';
        return;
      }
      m['status'] = pendingOperationStatus;
      if (expired) return;
      pending[m] = items;
      final external =
          verified == null ||
          m['webInContext'] == true ||
          m['externalContent'] == true;
      checked[m] = items.where((c) => !external || !c.deleting).toSet();
      stamps[m] = revision;
    } on FormatException catch (e) {
      m['error'] = e.message;
    }
  }

  Future<void> apply(Data m) async {
    final items = checked[m];
    if (!mounted ||
        !widget.active ||
        busy ||
        incognito ||
        !pending.containsKey(m) ||
        items == null ||
        items.isEmpty ||
        stamps[m] != store.revision ||
        term.id != termId) {
      return;
    }
    if (!items.every(
      (c) =>
          pending[m]!.contains(c) &&
          capabilityPolicy.allowsKind(ChangeKind.of(c)),
    )) {
      return notice('课表变更权限已变化，请重新提出请求');
    }
    final before = term;
    setState(() => saving = true);
    try {
      await store.change(
        (b) {
          for (final c in items) {
            c.applyTo(b.active);
          }
        },
        expected: stamps[m],
        canCommit: () =>
            mounted &&
            widget.active &&
            !incognito &&
            term.id == termId &&
            pending.containsKey(m) &&
            items.every((c) => capabilityPolicy.allowsKind(ChangeKind.of(c))),
      );
      undo = (message: m, before: before, revision: store.revision);
      m['status'] = '已应用 ${items.length} 项';
      m['applied'] = [
        for (final (title, detail, tag) in items.map(
          (c) => describeChange(c, before),
        ))
          '${tag ?? '新增'} · $title  $detail',
      ];
      pending.remove(m);
      if (!incognito && !await _persistSession(session)) _pauseQueue();
    } catch (_) {
      notice('未保存，课表可能已变化或调整有冲突');
    } finally {
      if (mounted) {
        setState(() => saving = false);
        unawaited(_sendNext());
      }
    }
  }

  static const _askLifetime = Duration(minutes: 5);

  bool _canAnswer(_PageTurn owner, _TurnQuestion q) =>
      mounted &&
      widget.active &&
      identical(owner, _foreground) &&
      identical(session, owner.target) &&
      session.id == q.sessionId &&
      owner.turn.run.runId == q.runId &&
      owner.question?.callId == q.callId &&
      identical(owner.question, q) &&
      !q.result.isCompleted &&
      owner.turn.active() &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  Future<AskResult> _askUser(
    _PageTurn owner,
    String id,
    AskRequest request,
  ) async {
    final turn = owner.turn;
    final q = _TurnQuestion(owner, id, request);
    owner.question = q;
    // 卡片属于本轮，切走不影响等待。仅提交动作需要原会话在前台。
    if (!turn.active()) {
      owner.question = null;
      return request.end(AskStatus.unavailable);
    }
    // 没有现场调用就不能再提交，进程重启只显示只读卡。
    owner.target.recordQuestion(q.runId, request.end(AskStatus.expired));
    unawaited(_saveInterrupted(owner));
    turn.reply.stage('等你回答');
    if (identical(owner, _foreground)) {
      setState(() => _pausedFollow = false);
      bottom(force: true);
    }
    final timer = Timer(QuestionCard.lifetime, q.expire);
    unawaited(turn.run.budget.whenCancelled.then((_) => q.expire()));
    try {
      final result = await q.result.future;
      if (turn.active() && identical(owner.question, q)) {
        owner.target.recordQuestion(q.runId, result);
        unawaited(_saveInterrupted(owner));
      }
      return result;
    } finally {
      timer.cancel();
      if (identical(owner.question, q)) owner.question = null;
      if (mounted && identical(owner, _foreground)) setState(() {});
    }
  }

  /// 在回答中等用户点头。没回应、已停止都返回 null，不算同意。
  Future<Object?> _askInTurn(_PageTurn owner, _TurnAsk ask) async {
    final run = owner.turn.run;
    owner.ask.value = ask;
    if (mounted) setState(() {});
    run.requestApproval('action');
    owner.turn.reply.stage('等你确认');
    if (identical(owner, _foreground)) {
      HapticFeedback.mediumImpact();
      _pausedFollow = false;
      bottom(force: true);
    }
    final timer = Timer(_askLifetime, () => ask.answer(null));
    unawaited(run.budget.whenCancelled.then((_) => ask.answer(null)));
    try {
      final value = await run.budget.hold(() => ask._answer.future);
      run.resolveApproval('action', value != null && value != false);
      return owner.turn.active() ? value : null;
    } finally {
      timer.cancel();
      owner.ask.value = null;
      if (mounted) setState(() {});
    }
  }

  AgentActions _actionsFor(
    _PageTurn owner,
    LocalTerm Function() read,
    bool Function() external,
    bool attachment,
  ) {
    final initial = read();
    bool eligible() =>
        !owner.temporary && owner.turn.active() && term.id == initial.id;
    bool current() =>
        eligible() &&
        !incognito &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        identical(owner, _foreground);
    return AgentActions(
      read: read,
      confirmChanges: (items) async {
        ChangeReceipt none(ActionReply reply) =>
            (reply: reply, applied: const [], term: read());
        if (!eligible() ||
            !items.every(
              (c) => capabilityPolicy.allowsKind(ChangeKind.of(c)),
            )) {
          return none(ActionReply.unanswered);
        }
        final ask = _TurnAsk.changes(
          items,
          store.revision,
          owner.turn.sources.hasWeb,
          attachment,
          owner.turn.sources.hasWeb || external(),
        );
        try {
          final answer = await _askInTurn(owner, ask);
          if (answer == false) return none(ActionReply.declined);
          if (answer != true) return none(ActionReply.unanswered);
          final applied = [
            for (final item in items)
              if (ask.chosen.contains(item) &&
                  capabilityPolicy.allowsKind(ChangeKind.of(item)))
                item,
          ];
          if (applied.isEmpty) return none(ActionReply.declined);
          if (!current()) return none(ActionReply.failed);
          final before = read();
          await store.change(
            (b) {
              for (final item in applied) {
                item.applyTo(b.active);
              }
            },
            expected: ask.revision,
            canCommit: () =>
                current() &&
                applied.every(
                  (c) => capabilityPolicy.allowsKind(ChangeKind.of(c)),
                ),
          );
          owner
            ..before ??= before
            ..revision = store.revision
            ..written.addAll([
              for (final (title, detail, tag) in applied.map(
                (c) => describeChange(c, before),
              ))
                '${tag ?? '新增'} · $title  $detail',
            ]);
          owner.turn.committedChanges = owner.written.length;
          owner.turn.committedDetails
            ..clear()
            ..addAll(owner.written)
            ..addAll(owner.saved);
          return (reply: ActionReply.applied, applied: applied, term: read());
        } catch (error, stack) {
          ErrorLog.instance.report(
            ErrorKind.ai,
            error,
            stack,
            title: '改课表没成功',
            message: '确认后没能写入课表',
          );
          return none(ActionReply.failed);
        }
      },
      plans: studyPlans == null ? null : () => studyPlans!.plansFor(initial.id),
      confirmPlan: studyPlans == null
          ? null
          : (plan) async {
              bool authorized() =>
                  current() && capabilityPolicy.allowsTool('find_free_time');
              if (!eligible() ||
                  !capabilityPolicy.allowsTool('find_free_time')) {
                return (reply: ActionReply.failed, plan: null);
              }
              final old = studyPlans!.byId(plan.id);
              final confirmation = PlanConfirmation(
                workspace: store,
                initial: plan,
                allowSave: true,
                current: authorized,
              );
              final answer = await _askInTurn(
                owner,
                _TurnAsk.plan(plan, attachment),
              );
              if (answer == false) {
                return (reply: ActionReply.declined, plan: null);
              }
              if (answer is! StudyPlan) {
                return (reply: ActionReply.unanswered, plan: null);
              }
              try {
                if (old != null) {
                  // 改已有的计划。等待期间在侧栏改过就作废，不覆盖用户刚做的事。
                  final latest = studyPlans!.byId(plan.id);
                  if (!current() ||
                      latest == null ||
                      latest.updatedAt != old.updatedAt) {
                    return (reply: ActionReply.failed, plan: null);
                  }
                  final next = answer.copyWith(revisionSummary: '和咕嘎对话时调整');
                  await studyPlans!.replaceConfirmed(
                    old,
                    next,
                    canCommit: () =>
                        confirmation.active &&
                        detectStudyPlanConflicts(next, read()).isEmpty,
                  );
                  owner.saved.add('复习计划「${next.title}」已改好，在侧栏可以查看。');
                  owner.turn.committedDetails.add(owner.saved.last);
                  owner.turn.committedPlans = owner.saved.length;
                  return (reply: ActionReply.applied, plan: next);
                }
                await confirmation.confirm(answer, studyPlans!);
                owner.saved.add('复习计划「${plan.title}」已保存，在侧栏可以查看。');
                owner.turn.committedDetails.add(owner.saved.last);
                owner.turn.committedPlans = owner.saved.length;
                return (
                  reply: ActionReply.applied,
                  plan: studyPlans!.byId(plan.id) ?? answer,
                );
              } catch (error, stack) {
                ErrorLog.instance.report(
                  ErrorKind.ai,
                  error,
                  stack,
                  title: '排计划没成功',
                  message: '确认后没能保存复习计划',
                );
                return (reply: ActionReply.failed, plan: null);
              }
            },
    );
  }

  /// 把本轮已经写入的修改记到这条回答上，可以一次撤销。
  void _recordWrites(_PageTurn owner, Data? message) {
    final before = owner.before;
    if (before == null || message == null) return;
    owner.before = null;
    if (pending.containsKey(message)) return;
    message
      ..['status'] = '已应用 ${owner.written.length} 项'
      ..['applied'] = [...owner.written];
    if (store.revision == owner.revision && term.id == before.id) {
      undo = (message: message, before: before, revision: owner.revision);
    }
  }

  Future<void> ignore(Data m) async {
    setState(() {
      pending.remove(m);
      m['status'] = '已忽略';
    });
    if (incognito || await _persistSession(session)) {
      unawaited(_sendNext());
    } else if (mounted) {
      _pauseQueue();
    }
  }

  Future<void> revert() async {
    final last = undo;
    if (last == null || busy || term.id != termId) return;
    setState(() => saving = true);
    try {
      await store.change((b) {
        b.tables[b.tables.indexOf(b.active)] = last.before;
      }, expected: last.revision);
      last.message['status'] = '已撤销';
      undo = null;
      await persist();
    } catch (_) {
      notice('课表已变化，无法撤销');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }
}
