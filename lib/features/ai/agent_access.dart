part of 'agent.dart';

({String question, TurnAccess access, AiSkill skill}) _resolveTurn({
  required Object? content,
  required String userText,
  required bool hasAttachments,
  required TurnAccess? decision,
  required AiSkill? selectedSkill,
  required Set<AiSkill> disabledSkills,
}) {
  final question = userText.isNotEmpty || decision != null || hasAttachments
      ? userText
      : content is String
      ? content
      : '';
  final access =
      decision ??
      TurnAccess.resolve(
        text: question,
        skill: selectedSkill,

        contextualInput: hasAttachments,
        disabled: disabledSkills,
      );
  if (disabledSkills.isNotEmpty) {
    for (final candidate in [
      selectedSkill,
      access.explicitSkill,
      AiSkill.command(question),
    ].whereType<AiSkill>()) {
      if (candidate.toggleable && disabledSkills.contains(candidate)) {
        throw AiEndpointException(
          '「${candidate.title}」技能已禁用，请先启用或直接提问',
          kind: AiErrorKind.forbidden,
        );
      }
    }
  }
  if (decision != null && hasAttachments && !decision.contextualInput) {
    throw const AiEndpointException(
      '附件与本轮授权不一致',
      kind: AiErrorKind.unauthorized,
    );
  }
  final skill = selectedSkill == null || selectedSkill == AiSkill.free
      ? access.skill
      : selectedSkill;
  return (question: question, access: access, skill: skill);
}

/// 单段、合并正文和最终展示内容共用同一解析和逐项校验。混合提案整组拒绝。
List<AiChange> validatedChanges(
  String text,
  LocalTerm term,
  Set<ChangeKind> kinds,
  AiCapabilityPolicy policy, {
  required bool external,
}) {
  final raw = changePayload(text);
  if (raw == null) return const [];
  if (external) {
    throw const AiEndpointException(
      '联网回答不能生成课表变更，请单独提出变更请求',
      kind: AiErrorKind.forbidden,
    );
  }
  try {
    final items = parseAiReply(raw, term);
    if (!items.every((change) => policy.allowsChange(change, kinds))) {
      throw const AiEndpointException(
        '变更超出本轮权限范围，未生成课表变更。',
        kind: AiErrorKind.forbidden,
      );
    }
    return List.unmodifiable(items);
  } on FormatException catch (e) {
    throw AiEndpointException(e.message, kind: AiErrorKind.forbidden);
  }
}
