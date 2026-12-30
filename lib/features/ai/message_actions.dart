part of 'assistant.dart';

extension _MessageActions on _AssistantState {
  bool _messageCanAct(Data message, int index) =>
      mounted &&
      aiBuiltinEnabled &&
      widget.active &&
      term.id == termId &&
      identical(session.messages.elementAtOrNull(index), message) &&
      message['role'] == 'assistant' &&
      message['failed'] != true &&
      message['externalTool'] != true &&
      message['insufficientEvidence'] != true;

  Future<bool> _previewPlan(
    Data message,
    int index,
    String key,
    StudyPlan Function(String origin) create, {
    bool previewOnly = false,
  }) async {
    final epoch = _memoryEpoch;
    bool current() =>
        _messageCanAct(message, index) &&
        epoch == _memoryEpoch &&
        !busy &&
        !_preparing &&
        capabilityPolicy.allowsTool('check_conflicts');
    if (_previewing || !current()) return false;
    final origin = PlanConfirmation.origin(message, session.id, index, key);
    final confirmation = PlanConfirmation(
      workspace: store,
      initial: create(origin),
      allowSave: !previewOnly && !incognito,
      current: current,
    );
    _previewing = true;
    try {
      final plan = await showModalBottomSheet<StudyPlan>(
        context: context,
        backgroundColor: Colors.transparent,
        useSafeArea: true,
        isScrollControlled: true,
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.86,
          maxWidth: 600,
        ),
        builder: (_) => StudyPlanPreview(
          plan: confirmation.initial,
          workspace: confirmation.workspace,
          revision: confirmation.revision,
          allowSave: confirmation.allowSave,
          previewOnly: previewOnly,
          validFor: PlanConfirmation.lifetime,
        ),
      );
      if (plan == null || !current() || incognito || studyPlans == null) {
        return false;
      }
      await confirmation.confirm(plan, studyPlans!);
      if (current()) notice('已保存到复习计划，可在侧栏查看');
      return true;
    } on PlanAlreadySaved {
      if (current()) notice('这份计划已保存在侧栏');
    } on StateError {
      if (current()) notice('课表或会话已变化，请重新预览计划');
    } catch (_) {
      if (current()) notice('保存计划失败，请稍后重试');
    } finally {
      _previewing = false;
    }
    return false;
  }

  GugaCardActions _cardActions(Data message, int index) => GugaCardActions(
    onOpenExam: (exam) async {
      if (widget.onOpenExam != null) {
        widget.onOpenExam!(exam);
        return;
      }
      final names = <String>{
        for (final b in term.blocks)
          if (b.name.trim().isNotEmpty) b.name.trim(),
      }.toList()..sort();
      await showExamSheet(
        context,
        exam: exam,
        courseNames: names,
        onSave: (saved) async {
          await store.change((b) => b.active.saveExam(saved));
        },
        onDelete: (id) async {
          await store.change((b) => b.active.removeExam(id));
        },
      );
    },
    onOpenSchedule: (date) {
      final parsed = DateTime.tryParse(date);
      if (widget.onOpenSchedule != null) {
        widget.onOpenSchedule!(parsed);
      } else {
        Navigator.maybePop(context);
      }
    },
    planButton: '预览与调整',
    onSaveStudyPlan: (spec) => _previewPlan(
      message,
      index,
      spec.cardKey,
      (origin) => draftStudyPlan(
        spec,
        termId,
        origin: origin,
        sourceUrls: planSourceUrls(message),
      ),
    ),
    onReplanStudyPlan: (spec) {
      input.text = '请重新安排「${spec.title}」，避开现有课程冲突并调整时间段。';
      beginTyping();
    },
  );

  bool _draftFromReplay(
    Data message,
    int index,
    String question, {
    ({int index, String source})? figure,
  }) {
    if (!_messageCanAct(message, index) ||
        busy ||
        _requestBlocked ||
        external ||
        session.hasQueuedMessages ||
        message['agentSearch'] == true ||
        message['webQuery'] == true) {
      return false;
    }
    // request 同步领取保存后的操作或占用本轮预算，重复点击不会再次发送。
    unawaited(
      request(
        followUp: (
          question: question,
          origin: (message: message, index: index, figure: figure),
        ),
      ),
    );
    return true;
  }
}
