import 'security/capabilities.dart';
import 'skills.dart';

/// 仅记录显式技能和消息来源。旧场景下界只用于回读存档。
class TurnAccess {
  const TurnAccess._(
    this.legacyStart,
    this.explicitSkill,
    this.contextualInput,
    this.userAttachment,
    this.noTools,
  );
  final int? legacyStart;
  final AiSkill? explicitSkill;
  final bool contextualInput, userAttachment, noTools;
  AiSkill get skill => explicitSkill ?? AiSkill.free;
  bool get schedule => !noTools && (!contextualInput || userAttachment);
  bool get memory => !noTools && !contextualInput;
  Set<String> get readTools => schedule ? skill.scope.tools : const {};
  Set<ChangeKind> get changeKinds => schedule ? skill.scope.changes : const {};
  Set<ChangeKind> proposalKinds({required bool imported}) =>
      imported ? const {} : changeKinds;
  bool allowsQuery(String name, AiCapabilityPolicy capabilities) =>
      readTools.contains(name) && capabilities.allowsTool(name);
  bool get localFigures =>
      readTools.containsAll({'get_schedule', 'get_exams', 'find_free_time'});

  factory TurnAccess.resolve({
    required String text,
    AiSkill? skill,
    int? legacyStart,
    bool contextualInput = false,
    bool userAttachment = false,
    Set<AiSkill> disabled = const {},
  }) {
    final command = AiSkill.command(text);
    final selected = skill == null || skill == AiSkill.free
        ? command ?? skill
        : skill;
    final blocked = [
      skill,
      command,
    ].whereType<AiSkill>().any((s) => s.toggleable && disabled.contains(s));
    return TurnAccess._(
      legacyStart,
      selected,
      contextualInput,
      contextualInput && userAttachment,
      blocked,
    );
  }
}
