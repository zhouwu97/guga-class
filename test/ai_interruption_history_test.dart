import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/ai_settings.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/chat_dispatch.dart';
import 'package:guga_schedule/features/ai/chat_turn.dart';
import 'package:guga_schedule/features/ai/completion.dart'
    show IncompleteCompletion, completionProblem;
import 'package:guga_schedule/features/ai/generative_ui/state.dart';
import 'package:guga_schedule/features/ai/memory/memory_service.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/ai/security/capabilities.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/turn_input.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'ai_loopback.dart';
import 'fixtures/ai_clock.dart';
import 'fixtures/ai_layers.dart';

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

enum _Kind {
  timeout(true, true),
  requestLimit(true, true),
  server5xx(true, true),
  streamDisconnect(true, true),
  empty5xx(true, false),
  empty401(false, false),
  unauthorized(false, true),
  status401(false, true),
  forbiddenProposal(false, true);

  const _Kind(this.kept, this.withPartial);
  final bool kept;
  final bool withPartial;
}

const _question = '请先说明今天的安排。';
const _partial = '第一段可见正文。';
const _proposal =
    '$_partial\n```json\n{"courses":[{"op":"add","name":"越权课","weekday":1,"weeks":[1],"start_section":1,"end_section":2}]}\n```';

Data _toolWithText(String name, Data args, String text) => {
  'choices': [
    {
      'message': {
        'content': text,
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

void _httpError(HttpResponse res, int status) {
  res.statusCode = status;
  if (status >= 500) {
    res.headers.set(HttpHeaders.retryAfterHeader, '0');
  }
  res.write(
    jsonEncode({
      'error': {'message': 'err-$status'},
    }),
  );
}

Future<void> _runScenario(_Kind scenario, bool responses) async {
  expect(aiBuiltinEnabled, isTrue, reason: '需要完整版');
  final endpoint = await ModelLoopback.start();
  endpoint.responses = responses;

  final profiles = _Profiles(endpoint.endpoint, responses);
  final day = calendarDate(schoolToday());
  final term = LocalTerm.create('中断历史测试');
  final session = ChatSession(term.id);
  final capabilities = scenario == _Kind.forbiddenProposal
      ? const AiCapabilityPolicy(disabled: {AiCapability.proposeChanges})
      : AiCapabilityPolicy.allowAll;
  var policy = MemoryPolicy(
    memoryEnabled: false,
    capabilities: capabilities,
    activeSessionId: session.id,
    activeWorkspaceId: term.id,
    providerUrl: profiles.endpoint.url,
  );

  final firstInput = TurnInput.prepare(
    session: session,
    input: _question,
    profiles: profiles,
    files: const [],
    disabled: const {},
    notice: fail,
  )!;

  final budget = AgentBudget(
    requestLimit: switch (scenario) {
      _Kind.requestLimit => 2,
      _Kind.streamDisconnect => 1,
      _ => AgentBudget.maxModels,
    },
  );
  var sessionRef = session;
  ChatSession? timedOutCopy;
  late final ChatTurn turn;
  turn = HttpOverrides.runWithHttpOverrides(
    () => ChatTurn(
      target: session,
      budget: budget,
      isCurrent: () => true,
      publish: (_) {},
      onTimeout: () {
        if (turn.sent) {
          turn.keepInterrupted = true;
          timedOutCopy = turn.interruptedCopy(reason: budget.stopReason);
        }
      },
    ),
    LoopbackHttp(),
  );
  turn.client.findProxy = (_) => 'DIRECT';
  addTearDown(turn.stop);

  final dispatch = ChatDispatch(
    turn: turn,
    input: firstInput,
    settings: profiles,
    endpoint: profiles.endpoint,
    term: term,
    policy: policy,
    service: MemoryService(store: MemoryStore()),
    figures: GugaUiStateRegistry(),
    cards: () => null,
  );

  if (scenario == _Kind.forbiddenProposal) {
    endpoint.replies.add(
      (res) => res.write(endpoint.encode(ModelLoopback.answer(_proposal))),
    );
  } else if (scenario == _Kind.streamDisconnect) {
    // 正文后带未闭合业务卡，使 usable(draft) 为 false，让真实的 IncompleteCompletion 直达 ChatDispatch.fail。
    const broken = '$_partial\n```guga-card\n{"type":"free_time"';
    void sendPartialSse(HttpResponse res) {
      res.statusCode = 200;
      res.headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
      if (responses) {
        res.add(
          utf8.encode(
            'data: ${jsonEncode({'type': 'response.output_text.delta', 'delta': broken})}\n\n',
          ),
        );
      } else {
        res.add(
          utf8.encode(
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': broken},
                },
              ],
            })}\n\n',
          ),
        );
      }
      // 故意不写 [DONE] 或 response.completed，直接关闭流以走真实 readCompletion 断线路径。
    }

    endpoint.replies.add(sendPartialSse);
  } else if (scenario == _Kind.empty5xx) {
    endpoint.replies.addAll([
      (res) => _httpError(res, 500),
      (res) => _httpError(res, 500),
      (res) => _httpError(res, 500),
    ]);
  } else if (scenario == _Kind.empty401) {
    endpoint.replies.add((res) => _httpError(res, 401));
  } else {
    endpoint.replies.add((res) {
      if (scenario == _Kind.requestLimit) {
        // 消耗剩余请求额度，使后续轮次在 budget.check(model: true) 抛出请求次数已达上限。
        budget.model(input: 1, output: 1);
      }
      res.write(
        endpoint.encode(
          _toolWithText('get_schedule', {'from': day, 'to': day}, _partial),
        ),
      );
    });
    if (scenario == _Kind.server5xx) {
      endpoint.replies.addAll([
        (res) => _httpError(res, 500),
        (res) => _httpError(res, 500),
        (res) => _httpError(res, 500),
      ]);
    } else if (scenario == _Kind.status401) {
      endpoint.replies.add((res) => _httpError(res, 401));
    } else if (scenario == _Kind.timeout) {
      endpoint.replies.add((res) {
        budget.expire();
        res.write(endpoint.encode(ModelLoopback.answer('迟到正文')));
      });
    } else if (scenario == _Kind.unauthorized) {
      endpoint.replies.add((res) {
        policy = MemoryPolicy(
          memoryEnabled: false,
          incognito: true,
          capabilities: capabilities,
          activeSessionId: session.id,
          activeWorkspaceId: term.id,
          providerUrl: profiles.endpoint.url,
        );
        res.write(endpoint.encode(ModelLoopback.answer('越权后正文')));
      });
    }
  }

  var ok = false;
  Object? thrown;
  try {
    ok = await dispatch.execute(
      allowTavily: false,
      autoCompact: false,
      informRecipient: () async => false,
      approveContext: (_) async => false,
      onSent: turn.markSent,
      notice: (_) {},
      currentPolicy: () => turn.active() ? policy : null,
    );
  } catch (error) {
    thrown = error;
    dispatch.fail(error, (_) {});
  } finally {
    turn.finish(success: ok);
  }
  expect(ok, isFalse);
  expect(
    thrown,
    isA<AiEndpointException>().having((e) => e.kind, 'kind', switch (scenario) {
      _Kind.timeout ||
      _Kind.requestLimit ||
      _Kind.server5xx ||
      _Kind.streamDisconnect ||
      _Kind.empty5xx => AiErrorKind.interrupted,
      _Kind.unauthorized => AiErrorKind.unauthorized,
      _Kind.status401 || _Kind.empty401 => AiErrorKind.rejected,
      _Kind.forbiddenProposal => AiErrorKind.forbidden,
    }),
  );
  if (scenario == _Kind.streamDisconnect) {
    expect(thrown, isA<IncompleteCompletion>());
  }
  if (timedOutCopy != null) sessionRef = timedOutCopy!;

  // 恢复政策后发送下一轮，核对哪些中断原因进入历史。
  final nextPolicy = MemoryPolicy(
    memoryEnabled: false,
    capabilities: capabilities,
    activeSessionId: sessionRef.id,
    activeWorkspaceId: term.id,
    providerUrl: profiles.endpoint.url,
  );
  final nextInput = TurnInput.prepare(
    session: sessionRef,
    input: '继续写',
    profiles: profiles,
    files: const [],
    disabled: const {},
    notice: fail,
  )!;
  late final ChatTurn nextTurn;
  nextTurn = HttpOverrides.runWithHttpOverrides(
    () => ChatTurn(
      target: sessionRef,
      budget: AgentBudget(),
      isCurrent: () => true,
      publish: (_) {},
      onTimeout: () {},
    ),
    LoopbackHttp(),
  );
  nextTurn.client.findProxy = (_) => 'DIRECT';
  addTearDown(nextTurn.stop);

  final nextDispatch = ChatDispatch(
    turn: nextTurn,
    input: nextInput,
    settings: profiles,
    endpoint: profiles.endpoint,
    term: term,
    policy: nextPolicy,
    service: MemoryService(store: MemoryStore()),
    figures: GugaUiStateRegistry(),
    cards: () => null,
  );
  endpoint.replies.add(
    (res) => res.write(endpoint.encode(ModelLoopback.answer('已继续。'))),
  );
  final before = endpoint.bodies.length;
  final nextOk = await nextDispatch.execute(
    allowTavily: false,
    autoCompact: false,
    informRecipient: () async => false,
    approveContext: (_) async => false,
    onSent: nextTurn.markSent,
    notice: fail,
    currentPolicy: () => nextTurn.active() ? nextPolicy : null,
  );
  expect(nextOk, isTrue);
  nextTurn.finish(success: true);
  expect(endpoint.bodies.length, before + 1);

  final sent = endpoint.bodies.last['messages'] as List;
  final rows = conversationRows(sent);
  if (scenario.kept) {
    expect(rows.map((m) => m['role']), ['system', 'user', 'assistant', 'user']);
    expect(clockBody(rows[1]['content']), _question);
    expect(rows[2]['content'], switch (scenario) {
      _Kind.streamDisconnect => '$_partial\n\n〔应用说明：这一轮中断，内容未写完〕',
      _ when scenario.withPartial => '$_partial\n〔应用说明：这一轮中断，内容未写完〕',
      _ => '〔应用说明：这一轮中断，内容未写完〕',
    });
    expect(rows[2]['content'], isNot(contains('guga-card')));
    expect(clockBody(rows[3]['content']), '继续写');
  } else {
    expect(rows.map((m) => m['role']), ['system', 'user']);
    expect(jsonEncode(sent), isNot(contains(_partial)));
    if (!scenario.withPartial) {
      expect(jsonEncode(sent), isNot(contains(_question)));
    }
    expect(clockBody(rows[1]['content']), '继续写');
  }
}

void main() {
  test('HTTP 200 结构化鉴权与内容拒绝不误归为常规中断', () {
    expect(const IncompleteCompletion().kind, AiErrorKind.interrupted);
    expect(
      completionProblem(200, '{"error":{"type":"authentication_error"}}').kind,
      AiErrorKind.rejected,
    );
    expect(
      completionProblem(
        200,
        '{"error":{"code":"content_policy_violation"}}',
      ).kind,
      AiErrorKind.rejected,
    );
    expect(
      completionProblem(200, '{"error":{"type":"server_error"}}').kind,
      AiErrorKind.interrupted,
    );
    expect(
      completionProblem(429, '{"error":{"code":"insufficient_quota"}}').kind,
      AiErrorKind.rejected,
    );
    expect(
      completionProblem(429, '{"error":{"type":"rate_limit_error"}}').kind,
      AiErrorKind.interrupted,
    );
  });

  for (final responses in [false, true]) {
    group(responses ? 'Responses' : 'Chat', () {
      for (final scenario in _Kind.values) {
        test(
          '中断历史按原因区分 ${scenario.name}',
          () => _runScenario(scenario, responses),
          skip: !aiBuiltinEnabled,
        );
      }
    });
  }
}
