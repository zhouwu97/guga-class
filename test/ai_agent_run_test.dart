import 'dart:convert';

import 'package:ag_ui/ag_ui.dart' as ag;
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart' show aiBuiltinEnabled;
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/limit_stop.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

void main() {
  test('限额读取和摘要只跟随本轮课表的更新', () {
    final initial = LocalTerm.create('原课表');
    var active = initial;
    final run = AgentRun('term')
      ..currentTerm = AgentRun.termReader(initial, () => active)
      ..limitReason = 'models';
    final updated = LocalTerm.read(initial.toJson())
      ..start = DateTime(2030, 3, 4);
    active = updated;
    expect(run.currentTerm!(), same(updated));
    expect(
      run.limitStop(run.currentTerm!())!['schedule'],
      LimitStop.fingerprint(updated),
    );
    active = LocalTerm.create('其他课表');
    expect(run.currentTerm!(), same(initial));
    run.mainPending = true;
    run.budget.expire();
    final stop = run.limitStop(run.currentTerm!())!;
    expect(stop['reason'], 'time');
    expect(stop['schedule'], LimitStop.fingerprint(initial));
    run.finish();
  }, skip: !aiBuiltinEnabled);
  test('S6 累计流跨分片闭合两张 guga 图只各记一次，代码示例和业务卡不计', () async {
    final run = AgentRun('metrics')..start();
    final events = run.events.toList();
    const first = '```guga\n<box>甲</box>\n```';
    const second = '```guga\r\n<text>乙</text>\r\n```';
    const body =
        '正文\n````text\n$first\n````\n$first\n```guga-card\n{}\n```\n$second\n结尾';
    for (var i = 1; i <= body.length; i++) {
      run.present(body.substring(0, i));
    }
    run.present(body);
    run.finish();
    expect(run.state.body, body);
    expect(run.metrics['figures'], 2);
    expect(run.metrics['firstFigureMs'], isNonNegative);
    final replay = AgentRunState();
    final all = await events;
    for (final event in all) {
      replay.apply(
        ag.BaseEvent.fromJson(jsonDecode(jsonEncode(event.toJson()))),
      );
    }
    expect(replay.body, body);
    expect(replay.figures, 2);
    expect(
      all
          .whereType<ag.CustomEvent>()
          .where((e) => e.name == 'guga.figure')
          .map((e) => e.value),
      [first, second],
    );
  });
  test('AG-UI 事件经过 SDK 编解码后可独立还原正文、图解顺序、来源与工具记录', () async {
    final run = AgentRun('local');
    final events = run.events.toList();
    run.start();
    run.stage('正在查询');
    run.beginTool('get_schedule');
    run.finishTool('查看课表');
    run.stage('正在回复');
    const raw = '先看数据。\n\n```guga\n<text>借阅</text>\n```\n\n甲比乙少三本。';
    for (var i = 1; i <= raw.length; i++) {
      run.present(raw.substring(0, i));
    }
    run.source({'url': 'https://example.org/article', 'title': '示例'});
    run.finish();
    run.finish(failed: true);
    run.present('迟到的旧分片');
    final items = await events;
    expect(items.first, isA<ag.RunStartedEvent>());
    expect(items.last, isA<ag.RunFinishedEvent>());
    expect(items.whereType<ag.RunFinishedEvent>(), hasLength(1));
    final blocks = items.whereType<ag.CustomEvent>().where(
      (e) => e.name == 'guga.figure',
    );
    expect(blocks, hasLength(1));
    expect(items.whereType<ag.TextMessageStartEvent>(), hasLength(2));
    expect(items.whereType<ag.TextMessageEndEvent>(), hasLength(2));
    final deltas = items
        .whereType<ag.TextMessageContentEvent>()
        .map((e) => e.delta)
        .join();
    expect(deltas, isNot(contains('```guga')));
    expect(deltas, contains('先看数据'));
    expect(deltas, contains('少三本'));
    final replay = AgentRunState();
    for (final event in items) {
      replay.apply(
        ag.BaseEvent.fromJson(jsonDecode(jsonEncode(event.toJson()))),
      );
    }
    expect(replay.body, raw);
    expect(replay.body, run.view.body);
    expect(replay.ended, isTrue);
    expect(replay.tools, ['查看课表']);
    expect(replay.figures, 1);
    expect(replay.sources.single['title'], '示例');
    expect(run.metrics['figures'], 1);
    expect(run.metrics['firstTextMs'], greaterThanOrEqualTo(0));
    expect(jsonEncode(run.metrics), isNot(contains('借阅')));
  });

  test('中途重置、停止和迟到片段隔离，不把工具的未成功尝试写成成功', () async {
    final run = AgentRun('temporary');
    final events = run.events.toList();
    run.start();
    run.present('旧内容');
    run.beginTool('get_exams');
    run.finishTool();
    run.present('');
    run.present('保留的部分');
    run.finish(stopped: true);
    run.stage('迟到事件');
    run.finishTool('不存在的结果');
    final list = await events;
    expect((list.last as ag.RunErrorEvent).code, 'cancelled');
    expect(
      list.whereType<ag.StepStartedEvent>().length,
      list.whereType<ag.StepFinishedEvent>().length,
    );
    expect(run.state.body, '保留的部分');
    expect(run.state.tools, isEmpty);
    expect(
      list.whereType<ag.ToolCallEndEvent>().single.toolCallId,
      list.whereType<ag.ToolCallStartEvent>().single.toolCallId,
    );
    expect(list.whereType<ag.ToolCallResultEvent>(), isEmpty);
    expect(list.whereType<ag.RunFinishedEvent>(), isEmpty);
  });

  test('独立运行，上一轮的分片、错误与来源不会落到下一轮', () async {
    final previous = AgentRun('same')..start();
    final current = AgentRun('same')..start();
    expect(previous.runId, isNot(current.runId));
    previous.source({'title': '上一轮'});
    previous.finish(failed: true);
    previous.present('旧响应');
    current.present('新内容');
    current.finish();
    expect(current.view.body, '新内容');
    expect(current.view.sources, isEmpty);
    expect(previous.view.body, isEmpty);
  });
}
