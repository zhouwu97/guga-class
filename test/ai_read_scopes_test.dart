import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/security/capabilities.dart';
import 'package:guga_schedule/features/ai/skills.dart';
import 'package:guga_schedule/features/ai/turn_decision.dart';

TurnDecision decide(
  String text, {
  Set<AiSkill> disabled = const {},
  bool attachment = false,
}) => TurnDecision.resolve(
  text: text,
  scene: const ConversationScene(),
  contextualInput: attachment,
  disabled: disabled,
);

void main() {
  const policy = AiCapabilityPolicy.allowAll;
  test('普通复合提问保持开放，点名统计按只读范围执行', () {
    final turn = decide('分别统计本周课时、考试和空档，特别关注考试时间。');
    expect(turn.skill, AiSkill.free);
    expect(turn.explicitSkill, isNull);
    expect(turn.readTools, AiSkill.free.allowed);
    for (final name in ['find_free_time', 'get_statistics', 'get_exams']) {
      expect(turn.allowsQuery(name, policy), true);
    }
    expect(turn.allowsQuery('get_schedule', policy), true);
    final explicit = decide('/课时统计 分别统计本周课时、考试和空档');
    expect(explicit.readTools, {'get_statistics'});
    expect(explicit.changeKinds, isEmpty);
    expect(
      turn.allowsQuery(
        'find_free_time',
        const AiCapabilityPolicy(disabled: {AiCapability.readExams}),
      ),
      false,
    );
    expect(
      turn.allowsQuery(
        'find_free_time',
        const AiCapabilityPolicy(disabled: {AiCapability.readSchedule}),
      ),
      false,
    );
  });

  test('手选技能和附件不扩大查询，禁用工作流不撤销独立查询权限', () {
    const text = '统计课时和空闲';
    expect(decide(text, attachment: true).readTools, isEmpty);
    final turn = decide('/课时统计 $text');
    expect(turn.readTools, {'get_statistics'});
    expect(turn.allowsQuery('find_free_time', policy), false);
    final disabled = decide(text, disabled: {AiSkill.freeTime});
    expect(disabled.guidance, isNot(contains(AiSkill.freeTime)));
    expect(disabled.allowsQuery('find_free_time', policy), isTrue);
  });
}
