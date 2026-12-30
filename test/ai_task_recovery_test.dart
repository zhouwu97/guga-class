import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/chat_turn.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/task_recovery.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

const _limits = TaskLimits(recovery: true, input: 5000, output: 1000);
const _question = '帮我重新安排下次排练前的准备工作';
const _endpoint = (
  url: 'https://model.example/v1',
  key: 'do-not-store-credential',
  model: 'first',
  effort: 'low',
);

void main() {
  late Directory root;
  late LocalTerm term;
  late ChatSession session;
  late ChatTurn turn;
  late TaskRecovery recovery;
  ChatStorage storage() =>
      ChatStorage(root: root, keyProvider: () async => List.filled(32, 103));
  Future<ChatSession> read() async => (await storage().list(term.id)).single;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('guga-recovery');
    addTearDown(() => root.delete(recursive: true));
    term = LocalTerm.create('排练周');
    session = ChatSession(term.id);
  });

  void start({bool history = true}) {
    if (history) {
      session.record('user', '先前提问');
      session.record('assistant', '先前结果');
    }
    turn = ChatTurn(
      target: session,
      budget: AgentBudget(policy: _limits),
      isCurrent: () => true,
      publish: (_) {},
      onTimeout: () => fail('本地测试不应超时'),
    );
    addTearDown(() {
      turn.finish(success: false);
    });
    recovery = TaskRecovery(storage(), turn, _endpoint, _question, term)
      ..install();
    turn.run.start();
    session.record('user', _question);
  }

  test('学习引用断点只带单次来源和本轮位置，不升级为普通输入或标题延续', () async {
    start();
    final question = session.messages.last;
    question['studyIntent'] = 'quote';
    question['startsFromTitle'] = true;
    question['studySpans'] = [
      [2, 6],
    ];
    await turn.run.beforeDispatch();
    final restored = await read();
    final pending = restored.pendingTask!;
    expect(pending['studyIntent'], 'quote');
    expect(pending['studySpans'], question['studySpans']);
    expect(pending, isNot(contains('startsFromTitle')));
  });

  test('正式检查点经加密文件重开仅还原任务、已完成步骤和剩余额度', () async {
    start();
    final run = turn.run;
    expect(run.checkpoint, isNotNull);
    expect(run.suspendCheckpoint, isNotNull);
    expect(await storage().list(null), isEmpty);
    run.budget.model(input: 1200, output: 500);
    run.budget.usage(1080, 270);
    run.budget.tool('calculate', 1);
    run.beginTool('calculate');
    run.finishTool('计算表达式');
    run.requestApproval('一次性批准编号');
    run.reason('禁止带回的推理内容');
    run.source({'title': '暂存原文', 'url': 'https://source.example/'});
    run.present('未审查回答');
    session.record('assistant', '未提交结果');
    await run.beforeDispatch();
    final file = File('${root.path}/${session.id}.json');
    final raw = await file.readAsString();
    expect(jsonDecode(raw)['enc'], 'aes-256-gcm');
    expect(raw, isNot(contains(_question)));
    final wrongKey = ChatStorage(
      root: root,
      keyProvider: () async => List.filled(32, 47),
    );
    expect(await wrongKey.list(null), isEmpty);

    final restored = await read();
    expect(restored.messages.map((m) => m['content']), ['先前提问', '先前结果']);
    final payload = jsonEncode(restored.toJson());
    for (final fragment in [
      _endpoint.key,
      '一次性批准编号',
      '禁止带回的推理内容',
      '暂存原文',
      '未审查回答',
      '未提交结果',
    ]) {
      expect(payload, isNot(contains(fragment)));
    }
    final restoredTask = await TaskRecovery.inspect(
      restored,
      term,
      _endpoint,
      _limits,
    );
    expect(restoredTask.question, _question);
    expect(restoredTask.steps, ['计算表达式']);
    expect(restoredTask.budget.counts, run.budget.counts);
    expect(restoredTask.budget.allocation(3920, 900), 730);
    expect(
      () => restoredTask.budget.model(input: 3921, output: 1),
      throwsA(isA<AiEndpointException>()),
    );
    expect(
      () => restoredTask.budget.tool('calculate', 1),
      throwsA(isA<AiEndpointException>()),
    );
    expect(restored.forkBefore(0).pendingTask, isNull);
  });

  test('禁用、接口与模型变化、换课表、考试变化、未来时间和过期断点均拒绝', () async {
    start();
    await turn.run.beforeDispatch();
    final copy = await read();
    final blocked = throwsA(isA<AiEndpointException>());
    await expectLater(
      TaskRecovery.inspect(copy, term, _endpoint, const TaskLimits()),
      blocked,
    );
    await expectLater(
      TaskRecovery.inspect(copy, term, (
        url: _endpoint.url,
        key: _endpoint.key,
        model: 'second',
        effort: _endpoint.effort,
      ), _limits),
      blocked,
    );
    await expectLater(
      TaskRecovery.inspect(copy, term, (
        url: 'https://other.example/v1',
        key: _endpoint.key,
        model: _endpoint.model,
        effort: _endpoint.effort,
      ), _limits),
      blocked,
    );
    await expectLater(
      TaskRecovery.inspect(copy, LocalTerm.create('排练周'), _endpoint, _limits),
      blocked,
    );
    term.exams.add(
      LocalExam(
        id: 'new',
        name: '考核',
        date: '2027-03-01',
        start: '08:30',
        end: '09:45',
      ),
    );
    await expectLater(
      TaskRecovery.inspect(copy, term, _endpoint, _limits),
      blocked,
    );
    term.exams.clear();
    for (final delta in [const Duration(days: -2), const Duration(hours: 2)]) {
      copy.pendingTask!['at'] = DateTime.now()
          .add(delta)
          .millisecondsSinceEpoch;
      await storage().save(copy);
      await expectLater(
        TaskRecovery.inspect(await read(), term, _endpoint, _limits),
        blocked,
      );
    }
  });

  test('读页前暂时移除继续入口，再次检查点必须带上真实累计次数', () async {
    start();
    final run = turn.run;
    await run.beforeDispatch();
    expect((await read()).pendingTask, isNotNull);
    await run.suspendCheckpoint!();
    expect((await read()).pendingTask, isNull);
    run.budget.search(responses: false);
    run.budget.page();
    await run.beforeDispatch();
    final restored = await TaskRecovery.inspect(
      await read(),
      term,
      _endpoint,
      _limits,
    );
    expect(restored.budget.counts['pageRequests'], 1);
    expect(restored.budget.counts['searchRequests'], 1);
  });

  test('写操作前永久撤销，晚到检查点不复活，已有历史仍可重读', () async {
    start();
    await turn.run.beforeDispatch();
    expect((await read()).pendingTask, isNotNull);
    await turn.run.beforeDispatch(unsafe: true);
    expect((await read()).pendingTask, isNull);
    await turn.run.suspendCheckpoint!();
    await turn.run.beforeDispatch();
    expect((await read()).pendingTask, isNull);
    await recovery.discard();
    final copy = await read();
    expect(copy.messages, hasLength(2));
    expect(copy.pendingTask, isNull);
    await expectLater(
      TaskRecovery.inspect(copy, term, _endpoint, _limits),
      throwsA(isA<AiEndpointException>()),
    );
  });

  test('空历史任务取消不留下空会话或待继续任务', () async {
    start(history: false);
    await turn.run.beforeDispatch();
    expect((await read()).pendingTask, isNotNull);
    turn.stop();
    await recovery.discard();
    await turn.run.checkpoint!(unsafe: false);
    await recovery.discard();
    expect(await storage().list(null), isEmpty);
  });
}
