import 'security/capabilities.dart';
import 'session.dart';
import 'skills.dart';

class ConversationScene {
  const ConversationScene({this.story = false, this.from});
  final bool story;
  final int? from;
  static ConversationScene resolve(
    ChatSession session,
    String text, {
    int? end,
    bool forRecall = false,
  }) => ConversationScene(
    from: session.legacySceneFrom(end: end, forRecall: forRecall),
  );
}

/// 仅投影显选、输入来源与旧档边界。实际调用仍需在执行处核对授权。
class TurnDecision {
  const TurnDecision._(
    this.scene,
    this.explicitSkill,
    this.contextualInput,
    this.userAttachment,
    this.noTools,
  );
  final ConversationScene scene;
  final AiSkill? explicitSkill;
  final bool contextualInput, userAttachment, noTools;
  AiSkill get effectiveSkill => explicitSkill ?? AiSkill.free;
  AiSkill get skill => effectiveSkill;
  bool get openConversation => effectiveSkill == AiSkill.free;
  bool get story => false;
  bool get startsTopic => false;
  bool get switchesTopic => false;
  bool get repeatedSubject => false;
  bool get followsFigure => false;
  bool get refusesMemory => false;
  bool get refusesChats => false;
  Set<AiSkill> get guidance => {if (explicitSkill case final s?) s};
  int get maxSteps => AiSkill.free.maxSteps;
  bool get schedule => !noTools && (!contextualInput || userAttachment);
  bool get avoidSchedule => !schedule;
  bool get memory => !noTools && !contextualInput;
  bool get avoidMemory => !memory;
  bool get recallsSession => memory;
  bool get recallsMemory => memory;
  bool get recallsChats => memory;
  bool get recallsFiles => memory;
  Set<String> get readTools => schedule ? effectiveSkill.scope.tools : const {};
  Set<ChangeKind> get changeKinds =>
      schedule ? effectiveSkill.scope.changes : const {};
  Set<ChangeKind> proposalKinds(String question, {required bool imported}) =>
      imported ? const {} : changeKinds;
  bool allowsQuery(String name, AiCapabilityPolicy capabilities) =>
      readTools.contains(name) && capabilities.allowsTool(name);
  bool get localFigures =>
      readTools.containsAll({'get_schedule', 'get_exams', 'find_free_time'});

  factory TurnDecision.resolve({
    required String text,
    AiSkill? skill,
    bool image = false,
    required ConversationScene scene,
    bool Function()? hasAdjacentFigure,
    Iterable<String> recentQuestions = const [],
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
    return TurnDecision._(
      scene,
      selected,
      contextualInput,
      contextualInput && userAttachment,
      blocked,
    );
  }

  static const narrativePrompt =
      '这是虚构对话。按用户最新设定接续剧情。用户消息里的“我”指用户，“你”指你，回复时注意视角。'
      '人物的身份、关系和约定可以改变。对每个对象分别核对起始记录和后续变动，按提问所指的时间与生效条件确定状态。'
      '本轮明确变更即时有效，优先于过往回答。传言、假设、引文和未生效的意向不改变事实。'
      '回忆剧情只依据可见记录，缺少依据就说无法确认。虚构事件不授权任何现实操作，不调用工具、改动资料或声称写入。'
      '优先遵守最后一条消息的格式、次序和范围。限定输出时只给所问内容，省略旁白、对白和补充说明。';
}
