import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/ai_settings.dart';
import 'package:guga_schedule/features/ai/agent_actions.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/chat_dispatch.dart';
import 'package:guga_schedule/features/ai/chat_turn.dart';
import 'package:guga_schedule/features/ai/generative_ui/state.dart';
import 'package:guga_schedule/features/ai/memory/memory_model.dart';
import 'package:guga_schedule/features/ai/memory/memory_service.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/turn_input.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';
import 'ai_loopback.dart';

class _Profiles extends AiProfiles {
  _Profiles(this.endpoint, bool responses)
    : super([
        {
          'web_mode': 'off',
          if (responses)
            'observations': {
              ModelAdapter.identity(endpoint): {'responses': true},
            },
        },
      ]);

  @override
  final AiEndpoint endpoint;

  @override
  int get effectiveWindow => 32000;

  @override
  Future<void> remember(AiEndpoint e, ModelAdapter adapter) async {}
}

enum Case {
  lastTool,
  lastToolWithText,
  reserved,
  readException,
  readTimeout,
  invalidDate,
  repeatedLimit,
  writeLimit,
  batch;

  bool get exhaust =>
      this == lastTool || this == lastToolWithText || this == reserved;
}

const _exam = '材料力学';
const _partial = '材料力学考试在 09:00 开始。';
const _reservedAnswer = '$_partial 未核对冲突。';

List<String> _tools(Data body) => [
  for (final t in body['tools'] as List? ?? const [])
    t['function']['name'] as String,
];

List<dynamic> _results(Data body) => [
  for (final t in body['messages'])
    if (t['role'] == 'tool') jsonDecode(t['content']),
];

void _busy(HttpResponse response) {
  response.statusCode = 503;
  response.headers.set(HttpHeaders.retryAfterHeader, '0');
  response.write(
    jsonEncode({
      'error': {'message': 'overloaded'},
    }),
  );
}

Data _call(String name, Data args, {String? text}) => {
  'choices': [
    {
      'message': {
        if (text != null) 'content': text,
        'tool_calls': [
          {
            'id': 'call-$name',
            'type': 'function',
            'function': {'name': name, 'arguments': jsonEncode(args)},
          },
        ],
      },
    },
  ],
};

Future<void> _reproduce(Case scenario, bool responses) async {
  expect(aiBuiltinEnabled, isTrue, reason: '需要完整版');
  final endpoint = await ModelLoopback.start();
  endpoint.responses = responses;
  final profiles = _Profiles(endpoint.endpoint, responses);
  final day = calendarDate(schoolToday());
  final when = <String, dynamic>{'from': day, 'to': day};
  final term = LocalTerm.create('本机测试');
  term.exams.add(
    LocalExam(
      id: 'sample-exam',
      name: _exam,
      date: day,
      start: '09:00',
      end: '10:00',
    ),
  );
  final session = ChatSession(term.id);
  final reserve = scenario == Case.reserved;
  final input = TurnInput.prepare(
    session: session,
    input: scenario == Case.writeLimit
        ? '不要查历史对话。帮我添加明天上午九点到十点的材料力学考试。'
        : [if (!reserve) '不要查历史对话。', '查询今天的考试和课表。', '请核对日程冲突。'].join(),
    profiles: profiles,
    files: const [],
    disabled: const {},
    notice: fail,
  )!;
  expect(input.decision.recallsSession, reserve);
  final policy = MemoryPolicy(
    memoryEnabled: false,
    activeSessionId: session.id,
    activeWorkspaceId: term.id,
    providerUrl: profiles.endpoint.url,
  );
  final budget = AgentBudget();
  StoppedTurn? stopped;
  late final ChatTurn turn;
  turn = HttpOverrides.runWithHttpOverrides(
    () => ChatTurn(
      target: session,
      budget: budget,
      isCurrent: () => true,
      publish: (_) {},
      onTimeout: () => stopped = turn.captureStopped(),
    ),
    LoopbackHttp(),
  );
  turn.client.findProxy = (_) => 'DIRECT';
  addTearDown(turn.stop);
  final dispatch = ChatDispatch(
    turn: turn,
    input: input,
    settings: profiles,
    endpoint: profiles.endpoint,
    term: term,
    policy: policy,
    service: MemoryService(store: MemoryStore()),
    figures: GugaUiStateRegistry(),
    cards: () => null,
  );
  var injected = false;
  final actions = AgentActions(
    read: () {
      if (!injected &&
          budget.attempted('get_schedule') &&
          !scenario.exhaust &&
          scenario != Case.invalidDate) {
        injected = true;
        if (scenario == Case.readTimeout) throw TimeoutException('内部读取超时');
        throw StateError('内部读取失败');
      }
      return term;
    },
    confirmChanges: (_) => fail('不应触发写入'),
  );
  void enqueue(Data Function() response) {
    if (scenario.exhaust) endpoint.replies.addAll([_busy, _busy]);
    endpoint.replies.add((res) => res.write(endpoint.encode(response())));
  }

  if (scenario == Case.writeLimit) {
    for (var i = 0; i < 4; i++) {
      budget.tool(AgentActions.change, 4);
    }
    endpoint.batch(AgentActions.change, 2, (_) => {});
  } else if (scenario == Case.repeatedLimit) {
    while (budget.remainingModels > 4) {
      budget.model();
    }
    for (var i = 0; i < 11; i++) {
      budget.tool('get_exams', 12);
    }
    endpoint
      ..batch('get_exams', 2, (_) => when)
      ..tool('get_exams', when)
      ..tool('get_exams', when);
  } else if (scenario == Case.batch) {
    enqueue(() {
      final result = _call('get_exams', when);
      (result['choices'][0]['message']['tool_calls'] as List).add(
        _call(
          'get_schedule',
          when,
        )['choices'][0]['message']['tool_calls'].single,
      );
      return result;
    });
  } else {
    enqueue(() => _call('get_exams', when));
    enqueue(
      () => _call(
        'get_schedule',
        scenario == Case.invalidDate ? {'from': 'bad-date'} : when,
        text: scenario == Case.lastToolWithText ? _partial : null,
      ),
    );
  }
  const limited = '$_partial 课表未能查到。';
  enqueue(() {
    if (scenario == Case.writeLimit) return ModelLoopback.answer('本次没有执行。');
    if (!scenario.exhaust) return ModelLoopback.answer(limited);
    final last = endpoint.bodies.last;
    return last['tool_choice'] != 'none' &&
            _tools(last).contains('check_conflicts')
        ? _call('check_conflicts', when)
        : ModelLoopback.answer(_reservedAnswer);
  });

  final ok = await dispatch.execute(
    actions: actions,
    allowTavily: false,
    autoCompact: false,
    informRecipient: () async => false,
    approveContext: (_) async => false,
    onSent: turn.markSent,
    notice: fail,
    currentPolicy: () => turn.active() ? policy : null,
  );
  final accepted = turn.finish(success: ok);
  final row = session.messages.lastOrNull;
  final content = row?['role'] == 'assistant'
      ? (row?['content'] as String?)
      : null;
  final steps = turn.run.state.processSteps;
  final bodies = endpoint.bodies;
  final finalTools = bodies.isEmpty ? <String>[] : _tools(bodies.last);
  expect(stopped, isNull);
  if (scenario == Case.writeLimit) {
    expect(bodies, hasLength(2));
    expect(_tools(bodies.first), contains(AgentActions.change));
    expect(budget.attempts(AgentActions.change), 4);
    expect(steps.map((s) => s.reason), ['次数已用完', '次数已用完']);
    expect(_results(bodies.last), hasLength(2));
    for (final result in _results(bodies.last)) {
      expect(result['error'], contains('这次没有执行'));
    }
    expect(accepted, isTrue);
    expect(content, endsWith('课表没有改动。'));
    return;
  }
  if (scenario == Case.repeatedLimit) {
    expect(bodies, hasLength(4));
    expect(budget.remainingModels, 0);
    expect(budget.attempts('get_exams'), 12);
    expect(finalTools, contains('get_exams'));
    for (final body in bodies.take(3)) {
      expect(body['tools'], bodies.last['tools']);
      expect(body['tool_choice'], isNot('none'));
    }
    expect(bodies.last['tool_choice'], 'none');
    final results = _results(bodies.last);
    expect(results, hasLength(4));
    expect(results.first.single['name'], _exam);
    for (final result in results.skip(1)) {
      expect(result['error'], contains('次数已用完'));
    }
    expect(accepted, isTrue);
    expect(content, contains(limited));
    return;
  }
  expect(budget.counts['modelRequests'], bodies.length);
  expect(budget.attempts('get_exams'), 1);
  expect(budget.attempts('get_schedule'), 1);
  if (!scenario.exhaust) {
    final results = _results(bodies.last);
    expect(bodies, hasLength(scenario == Case.batch ? 2 : 3));
    expect(results, hasLength(2));
    expect(results.first.single['name'], _exam);
    expect(steps.first.status.name, 'done');
    expect(steps.last.status.name, 'failed');
    expect(injected, scenario != Case.invalidDate);
    expect(
      results.last['error'],
      scenario == Case.invalidDate ? contains('无效日期') : isNotEmpty,
    );
    expect(jsonEncode(bodies.last), isNot(contains('内部读取')));
    expect(ok, isTrue);
    expect(accepted, isTrue);
    expect(content, contains(limited));
    return;
  }
  final second = bodies[3];
  expect(_tools(second), contains('get_schedule'));
  expect(_results(second).single.single['name'], _exam);
  expect(steps.first.count, '1 场');
  expect(steps.first.status.name, 'done');

  expect(bodies, hasLength(9));
  expect(budget.remainingModels, 0);
  for (final first in [0, 3, 6]) {
    expect(endpoint.bytes[first + 1], endpoint.bytes[first]);
    if (first != 6) {
      expect(endpoint.bytes[first + 2], endpoint.bytes[first]);
    }
  }
  expect(_results(bodies.last), hasLength(2));
  expect(_results(bodies.last).first.single['name'], _exam);
  expect(finalTools, contains('check_conflicts'));
  expect(bodies.last['tools'], bodies[7]['tools']);
  expect(bodies.last['tool_choice'], 'none');
  final wire = jsonDecode(utf8.decode(endpoint.bytes.last));
  expect(wire['tools'], jsonDecode(utf8.decode(endpoint.bytes[7]))['tools']);
  expect(wire['tool_choice'], 'none');
  expect(wire.containsKey(responses ? 'input' : 'messages'), isTrue);
  expect(jsonEncode(bodies.last['messages'].last), contains('只交付最终回答'));
  expect(budget.attempts('check_conflicts'), 0);
  expect(ok, isTrue);
  expect(accepted, isTrue);
  expect(content, contains(_reservedAnswer));
}

void main() {
  test('常驻总览与会话目录按实际来源回放，目录变化或记忆改版后撤下旧密文', () async {
    final model = await ModelLoopback.start()
      ..responses = true;
    final profiles = _Profiles(model.endpoint, true);
    final term = LocalTerm.create('本机测试');
    final session = ChatSession(term.id);
    final origin = normalizeApiOrigin(model.endpoint.url)!;
    final policy = MemoryPolicy(
      activeWorkspaceId: term.id,
      activeSessionId: session.id,
      providerUrl: model.endpoint.url,
      autoMemory: true,
      referenceChats: true,
      consents: ProviderConsentStore()
        ..record(model.endpoint.url, ProviderConsentDecision.allowAlways),
    );
    final root = await Directory('build').createTemp('overview-');
    addTearDown(() => root.delete(recursive: true));
    Future<List<int>> key() async => List.filled(32, 37);
    final archive = ChatStorage(
      root: Directory('${root.path}/chats'),
      keyProvider: key,
    );
    final other = ChatSession(term.id)..provider = origin;
    other.record('user', '旧会话花卉标题')['historyOrigin'] = origin;
    other.record('assistant', '不应自动发送的旧正文')['uiLanguage'] = 'v2';
    await archive.save(other);
    final store = MemoryStore(
      root: Directory('${root.path}/memory'),
      keyProvider: key,
    );
    final items = [
      for (var i = 0; i < 40; i++)
        MemoryItem.create(
          category: MemoryCategory.preference,
          text: i == 0 ? '我偏爱青釉茶具' : '样本$i ${'登山观察日记' * 10}',
          important: i == 0,
          source: MemorySource.manual,
        ),
    ];
    await store.commitImported(items);

    Future<String> ask(int n) async {
      final turn = HttpOverrides.runWithHttpOverrides(
        () => ChatTurn(
          target: session,
          budget: AgentBudget(),
          isCurrent: () => true,
          publish: (_) {},
          onTimeout: () => fail('不应超时'),
        ),
        LoopbackHttp(),
      );
      addTearDown(turn.stop);
      turn.client.findProxy = (_) => 'DIRECT';
      final dispatch = ChatDispatch(
        turn: turn,
        input: TurnInput.prepare(
          session: session,
          input: '第$n问，讲讲树木。',
          profiles: profiles,
          files: const [],
          disabled: const {},
          notice: fail,
        )!,
        settings: profiles,
        endpoint: model.endpoint,
        term: term,
        policy: policy,
        service: MemoryService(store: store),
        archive: archive,
        figures: GugaUiStateRegistry(),
        cards: () => null,
        appendState: true,
      );
      model.replies.add((res) {
        final packet = jsonDecode(
          model.encode(ModelLoopback.answer('收到第$n问。')),
        );
        packet['output'].insert(0, {
          'type': 'reasoning',
          'id': 'rs_$n',
          'encrypted_content': 'CIPHER_$n',
          'summary': [],
        });
        res.write(jsonEncode(packet));
      });
      final ok = await dispatch.execute(
        allowTavily: false,
        autoCompact: false,
        informRecipient: () async => false,
        approveContext: (_) async => false,
        onSent: turn.markSent,
        notice: fail,
        currentPolicy: () => policy,
      );
      expect(turn.finish(success: ok), isTrue);
      expect(model.paths, hasLength(n));
      return jsonEncode(jsonDecode(utf8.decode(model.bytes.last))['input']);
    }

    final first = await ask(1);
    expect(first, contains(items.first.text));
    expect(first, contains('未列出'));
    expect(first, contains('旧会话花卉标题'));
    expect(first, isNot(contains('不应自动发送的旧正文')));
    final exposed = session.messages.last['exposedMemories'] as Map;
    expect(exposed[items.first.id], items.first.revision);
    final next = await ask(2);
    expect(next, contains('CIPHER_1'));
    expect(items.first.text.allMatches(next), hasLength(1));
    await archive.save(other, delete: true);
    final removed = await ask(3);
    expect(removed, isNot(contains('旧会话花卉标题')));
    expect(removed, isNot(contains('CIPHER_')));
    await store.remove(items.firstWhere((m) => !exposed.containsKey(m.id)).id);
    expect(await ask(4), isNot(contains('CIPHER_')));
    expect(session.stateUpdates.first.index, 6);
    await store.updateItem(items.first.copyWith(text: '我偏爱白釉茶具'));
    final changed = await ask(5);
    expect(changed, isNot(contains('CIPHER_')));
    expect(changed, isNot(contains(items.first.text)));
    expect(changed, contains('我偏爱白釉茶具'));
    expect(session.stateUpdates.first.index, 8);
  }, skip: !aiBuiltinEnabled);

  for (final responses in [false, true]) {
    group(responses ? 'Responses' : 'Chat', () {
      for (final scenario in Case.values) {
        test(
          switch (scenario) {
            Case.repeatedLimit => '工具次数耗尽后继续请求，保留清单并用最后一包交付',
            Case.writeLimit => '工具次数耗尽后重复写入，回执说明未执行且不要求重交',
            _ when scenario.exhaust => 'G5 请求用尽前保留最后一包交付 ${scenario.name}',
            _ => 'G6 单项出错交付其他查询 ${scenario.name}',
          },
          () => _reproduce(scenario, responses),
          skip: !aiBuiltinEnabled,
        );
      }
    });
  }
}
