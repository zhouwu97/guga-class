import 'dart:convert';

import 'package:flutter/material.dart';

import '../../workspaces/workspace.dart';
import '../security/capabilities.dart';
import 'card_model.dart';
import 'card_state.dart';
import 'cards.dart';

/// 附在完整版系统提示中的原生卡片协议，指导模型输出 ```guga-card 代码块。
const String gugaCardProtocolPrompt =
    '原生卡片用 ```guga-card 围栏，JSON 为 {"type":"类型","data":{...}}。'
    '空档筛选（availability）仅限本轮 find_free_time 成功后用 {"type":"free_time","data":{"sections":["summary","chart","filters"],"view":"auto"}}。'
    '可选 min_minutes、period(all/morning/afternoon/evening)，保留 filters，日期和时段由本机提供，不写操作或地址。'
    '安排复习日程时先查考试和空档，优先给 study_plan 供调整，用户确认后才保存。各类型的 data：'
    'study_plan {"id":"","title":"","items":[{"id":"1","date":"YYYY-MM-DD","start":"14:00","end":"16:00","subject":"","task":""}]}；'
    'exam_countdown {title,from,to}，schedule {title,date}，checklist {id,title,items:[{id,text,note}]}，chart {title,style:bar或donut,from,to}。'
    '日期用 YYYY-MM-DD，冲突与课时由本机核算。变更提案另用 json 围栏。';

/// 解析并分发渲染 `guga-card` 代码块；解析失败时调用 [fallback] 退回 Markdown 原样显示。
class GugaCardRenderer extends StatelessWidget {
  const GugaCardRenderer({
    super.key,
    required this.raw,
    required this.term,
    required this.state,
    this.actions = const GugaCardActions(),
    required this.fallback,
    this.streaming = false,
    this.allowFreeTime = true,
    this.capabilities = AiCapabilityPolicy.allowAll,
    this.runId,
    this.workspaceId,
    this.sessionId,
    this.messageId,
  });

  final String raw;
  final LocalTerm term;
  final CardStateStore state;
  final GugaCardActions actions;
  final WidgetBuilder fallback;
  final bool streaming;
  final bool allowFreeTime;
  final AiCapabilityPolicy capabilities;
  final String? runId;
  final String? workspaceId;
  final String? sessionId;
  final String? messageId;

  @override
  Widget build(BuildContext context) {
    // 旧卡片在解析期间就会查本机数据（含当日考试和计划冲突），先判权限。
    if (capabilities.disabled.isNotEmpty) {
      final Object? json;
      try {
        json = jsonDecode(raw);
      } on FormatException {
        return fallback(context);
      }
      final type = json is Map ? GugaCardType.fromWire(json['type']) : null;
      final both =
          type == GugaCardType.freeTime ||
          type == GugaCardType.studyPlan ||
          type == GugaCardType.schedule;
      if ((both || type == GugaCardType.chart) &&
          !capabilities.allows(AiCapability.readSchedule)) {
        return const Card(
          child: Padding(padding: EdgeInsets.all(12), child: Text('未授权读取课表')),
        );
      }
      if ((both || type == GugaCardType.examCountdown) &&
          !capabilities.allows(AiCapability.readExams)) {
        return const Card(
          child: Padding(padding: EdgeInsets.all(12), child: Text('未授权读取考试')),
        );
      }
    }
    final spec = parseGugaCard(
      raw,
      term,
      allowFreeTime:
          allowFreeTime && capabilities.allows(AiCapability.findFreeTime),
    );
    if (spec == null) return fallback(context);
    if (streaming && spec is! FreeTimeCardSpec) return const Text('正在整理卡片…');
    final scope = scopedCardStateKey(
      cardKey: spec.cardKey,
      workspaceId: workspaceId,
      sessionId: sessionId,
      messageId: runId ?? messageId,
    );
    return switch (spec) {
      FreeTimeCardSpec s => FreeTimeCard(
        s,
        key: ValueKey(scope),
        initial: state.filtersFor(scope),
        onChange: (value) => state.rememberFilters(scope, value),
        actions: streaming ? const GugaCardActions() : actions,
      ),
      ExamCountdownCardSpec s => ExamCountdownCard(s, actions: actions),
      ScheduleCardSpec s => ScheduleCard(s, actions: actions),
      StudyPlanCardSpec s => StudyPlanCard(
        s,
        state: state,
        actions: actions,
        workspaceId: workspaceId,
        sessionId: sessionId,
        messageId: messageId,
      ),
      ChecklistCardSpec s => ChecklistCard(
        s,
        state: state,
        workspaceId: workspaceId,
        sessionId: sessionId,
        messageId: messageId,
      ),
      ChartCardSpec s => ChartCard(s),
    };
  }
}
