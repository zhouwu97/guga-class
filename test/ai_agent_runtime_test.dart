import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:ag_ui/ag_ui.dart' as ag;
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/agent_context.dart';
import 'package:guga_schedule/features/ai/notice_review.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/agent_reply.dart';
import 'package:guga_schedule/features/ai/agent_runtime.dart';
import 'package:guga_schedule/features/ai/memory/memory_service.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/turn_decision.dart';
import 'package:guga_schedule/features/ai/calculation_tools.dart';
import 'package:guga_schedule/features/ai/generative_ui/inline_steps.dart';
import 'package:guga_schedule/features/ai/generative_ui/figure_context.dart';
import 'package:guga_schedule/features/ai/generative_ui/lookup_anchor.dart';
import 'package:guga_schedule/features/ai/generative_ui/replay_decoder.dart';
import 'package:guga_schedule/features/ai/generative_ui/replay_validation.dart';
import 'package:guga_schedule/features/ai/generative_ui/parser.dart';
import 'package:guga_schedule/features/ai/public_page.dart';
import 'package:guga_schedule/features/ai/research.dart';
import 'package:guga_schedule/features/ai/security/capabilities.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/skills.dart';
import 'package:guga_schedule/features/ai/web_search.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';
import 'package:timetable/timetable.dart' show Course, CourseSource;

import 'fixtures/ai_layers.dart';

// 只有旧会话样本使用这种简写，计算工具本身只返回原始参数与步骤。
Data _savedLookup(LookupAnchor anchor) => {
  'kind': 'lookup',
  'title': anchor.method == 'binary' ? '二分查找' : '顺序查找',
  ...anchor.parameters,
};

class _Http extends HttpOverrides {}

Data _call(String name, Data args, {String? id}) => {
  'id': id ?? name,
  'type': 'function',
  'function': {'name': name, 'arguments': jsonEncode(args)},
};

class _Search implements SearchProvider {
  @override
  final host = 'search.example.org';
  final queries = <String>[];
  WebSearchResult? result;
  bool empty = false;

  @override
  Future<WebSearchResult> search(
    String query, {
    required void Function(String) onStage,
    required bool Function() active,
  }) async {
    queries.add(query);
    final source = SearchSource(
      '通知',
      Uri.parse('https://docs.example.org/notice'),
    );
    return result ?? WebSearchResult('公开摘要', empty ? [] : [source, source]);
  }
}

AgentResearch _research(
  AgentRun run,
  _Search provider, {
  WebSearchMode mode = WebSearchMode.auto,
  bool Function()? active,
  Future<bool> Function()? approve,
  Future<String> Function(SearchSource)? page,
}) => AgentResearch(
  mode: mode,
  provider: provider,
  allowRecipient: approve,
  readPage: page ?? (_) => fail('不应读取网页'),
  active: active ?? () => true,
  onStage: run.stage,
  run: run,
);

/// 回环接口走完整流式接入，测试无需密钥或外网。
Future<List<Data>> _chat(
  AgentRun run,
  List<Data> answers, {
  LocalTerm? localTerm,
  AgentResearch? research,
  AiCapabilityPolicy capabilities = AiCapabilityPolicy.allowAll,
  bool teaching = false,
  bool rejectStreamOptions = false,
  List<AgentTool> extraTools = const [],
  bool attachment = false,
  void Function()? contextApproval,
  void Function(Completion)? onUpdate,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final client = HttpOverrides.runWithHttpOverrides(HttpClient.new, _Http());
  final requests = <Data>[];
  server.listen((req) async {
    requests.add(jsonDecode(await utf8.decoder.bind(req).join()));
    if (rejectStreamOptions && requests.length == 1) {
      req.response.statusCode = 400;
      req.response.write('stream_options unsupported');
    } else if (requests.length > answers.length) {
      req.response.statusCode = 500;
    } else {
      final answer = answers[requests.length - 1];
      req.response.headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
      req.response.write(
        'data: ${jsonEncode({
          'choices': [
            {'delta': answer},
          ],
        })}\n\ndata: [DONE]\n\n',
      );
    }
    await req.response.close();
  });
  try {
    final term = localTerm ?? LocalTerm.create('本机数据');
    final url = 'http://127.0.0.1:${server.port}';
    final question = contextApproval != null
        ? '参考我的背景'
        : teaching
        ? '别查我的课表，解释这一步'
        : '按我的课表做备赛计划';
    await runAgent(
      client,
      (url: url, key: 'local', model: 'test', effort: null),
      term,
      [
        {'role': 'user', 'content': '只留在模型上下文的旧问题'},
        {'role': 'assistant', 'content': '旧消息'},
        {'role': 'user', 'content': question},
      ],
      extraTools: extraTools,
      hasAttachments: attachment,
      decision: contextApproval == null
          ? null
          : TurnDecision.resolve(
              text: question,
              skill: AiSkill.free,
              scene: const ConversationScene(),
            ),
      userText: contextApproval == null ? '' : question,
      sessionId: 's',
      memoryService: contextApproval == null
          ? null
          : MemoryService(store: MemoryStore()),
      memoryPolicy: contextApproval == null
          ? null
          : MemoryPolicy(
              builtinEnabled: true,
              activeWorkspaceId: term.id,
              activeSessionId: 's',
              providerUrl: url,
            ),
      approveContext: contextApproval == null
          ? null
          : (_) async {
              contextApproval();
              return true;
            },
      selectedSkill: teaching ? AiSkill.free : AiSkill.study,
      budget: 32000,
      memorySection: '隐私偏好',
      capabilities: capabilities,
      run: run,
      research: research,
      onTool: (_) {},
      update: onUpdate ?? (_) {},
    );
    return requests;
  } finally {
    client.close(force: true);
    await server.close(force: true);
    research?.close();
  }
}

void main() {
  group('工具次数', () {
    const message = '这个工具本轮次数已用完，这次没有执行，请用已有结果回答';
    test('同批读取五次仅退回第五次，后续工具和正文照常交付', () async {
      final run = AgentRun('read')..start();
      addTearDown(run.finish);
      var reads = 0;
      final answer = await AgentRuntime(
        tools: [
          AgentTool(
            toolSchema('read_context', '读取', {}),
            '读取',
            (args) => jsonEncode({'read': ++reads}),
          ),
          AgentTool(toolSchema('probe', '核对', {}), '核对', (_) => '{"ok":true}'),
        ],
        run: run,
        maxSteps: 2,
        active: () => true,
        onTool: (_) {},
        onStage: (_) {},
        validate: (_, _) {},
        model: (history, _, round) async {
          if (round == 0) {
            return Completion()
              ..calls.addAll({
                for (var i = 0; i < 5; i++)
                  i: _call('read_context', {}, id: 'read${i + 1}'),
                5: _call('probe', {}),
              });
          }
          expect(
            {
              for (final row in history.where((r) => r['role'] == 'tool'))
                row['tool_call_id']: jsonDecode(row['content']),
            },
            {
              for (var i = 1; i <= 4; i++) 'read$i': {'read': i},
              'read5': {'error': message},
              'probe': {'ok': true},
            },
          );
          return Completion()..text = '已核对四份资料';
        },
      ).execute([]);
      expect(answer.text, '已核对四份资料');
      expect(reads, 4);
      expect(run.budget.counts['toolAttempts'], 5);
      expect(run.state.processSteps[4].reason, '次数已用完');
    });

    for (final (name, usage) in <(String, Data)>[
      ('mcp_remote', {'mcpRequests': 9}),
      ('web_search', {'searchRequests': 3}),
      ('fetch_url', {'pageRequests': 2}),
    ]) {
      test('$name 已用完时不派发、不计次', () async {
        final budget = AgentBudget.restore({
          'tools': {},
          ...usage,
        }, const TaskLimits());
        final before = budget.counts;
        final run = AgentRun('limit', budget: budget)..start();
        run.checkpoint = ({required unsafe}) async => fail('不得建立派发断点');
        run.suspendCheckpoint = () async => fail('不得开始外发');
        addTearDown(run.finish);
        final answer = await AgentRuntime(
          tools: [
            AgentTool(toolSchema(name, '测试', {}), '测试', (_) => fail('不得执行')),
          ],
          run: run,
          maxSteps: 2,
          active: () => true,
          onTool: (_) => fail('不得登记成功'),
          onStage: (_) {},
          validate: (_, _) {},
          model: (history, _, round) async {
            if (round == 0) return Completion()..calls[0] = _call(name, {});
            expect(history.last['content'], toolError(message));
            return Completion()..text = '依据已有资料回答';
          },
        ).execute([]);
        expect(answer.text, '依据已有资料回答');
        expect(budget.counts, before);
        expect(run.state.processSteps.single.reason, '次数已用完');
        expect(run.state.processSteps.single.status.name, 'skipped');
      });
    }
  });

  group('M2B S7', () {
    const secret = '远端回传数据';
    const read = 'mcp_first_read',
        other = 'mcp_other_read',
        write = 'mcp_first_write';
    late AgentRun run;
    late _Search provider;
    late List<String> sent;
    setUp(() {
      run = AgentRun('local')..start();
      sent = [];
      provider = _Search();
    });
    tearDown(() => run.finish());
    Data batch(List<Data> calls) => {'tool_calls': calls};
    final end = {'content': '完成'};
    final calc = _call('calculate', {
      'expr': {
        'op': 'mul',
        'args': [6, 7],
      },
    });
    final context = _call('request_context', {
      'source': 'courses',
      'basis': '我的背景',
    });
    final remote = _call(read, {});
    final search = _call('web_search', {'query': secret});
    Future<List<Data>> send(
      List<Data> answers, {
      LocalTerm? term,
      Data properties = const {
        'q': {'type': 'string'},
      },
      bool attachment = false,
      void Function()? approve,
      bool web = true,
    }) {
      return _chat(
        run,
        answers,
        localTerm: term,
        research: web ? _research(run, provider) : null,
        extraTools: [
          for (final name in [read, other, write])
            AgentTool(
              toolSchema(
                name,
                name,
                properties,
                optional: properties.keys.toSet(),
              ),
              name,
              (args) {
                sent.add('$name ${jsonEncode(args)}');
                return jsonEncode({'untrustedExternalData': secret});
              },
              remoteReadOnly: name != write,
            ),
          if (attachment)
            AgentTool(
              toolSchema('read_file', '读取', {}),
              '附件',
              (_) => '{"page":1}',
            ),
        ],
        attachment: attachment,
        contextApproval: approve,
      );
    }

    Matcher denied(String reason) => throwsA(
      isA<AiEndpointException>().having(
        (e) => e.message,
        '原因',
        contains(reason),
      ),
    );
    Set<String> names(Data req) => {
      for (final t in req['tools'] as List? ?? [])
        t['function']['name'] as String,
    };
    for (final mode in ['remote', 'web', 'context']) {
      test('C1-16 $mode 权限收紧只重建权限段并记录隔离原因', () async {
        final action = switch (mode) {
          'remote' => remote,
          'web' => _call('web_search', {'query': '公开公告'}),
          _ => context,
        };
        final got = await send([
          batch([action]),
          batch([calc]),
          end,
        ], approve: () {});
        final initial = got.first['messages'] as List;
        final after = got[1]['messages'] as List;
        final before = conversationRows(initial).skip(1);
        expect(conversationRows(after).skip(1).take(before.length), before);
        final header = '${AgentContext.header()['content']}\n';
        for (final rows in [initial, after]) {
          expect(rows.first['content'], startsWith(header));
          expect(rows.first['content'], isNot(contains('隐私偏好')));
          expect(turnInstructions(rows), isNot(contains(researchPrompt)));
        }
        expect(initial.first['content'], contains(researchPrompt));
        expect(after.first['content'].contains(researchPrompt), mode == 'web');
        expect(turnInstructions(after), isNot(turnInstructions(initial)));
        expect(got.last['messages'].first, after.first);
        expect(turnInstructions(got.last['messages']), turnInstructions(after));
        expect(names(got[1]), isNot(contains(read)));
        expect(names(got[1]), isNot(contains('request_context')));
        if (mode != 'web') expect(names(got[1]), isNot(contains('web_search')));
        if (mode != 'context') {
          expect(turnInstructions(after), contains('禁止输出 HTML'));
          expect(combinedInstructions(after), isNot(contains('课程用 {')));
          expect(combinedInstructions(after), isNot(contains('考试用 {')));
          expect(
            combinedInstructions(after),
            isNot(contains('网页生成完整自包含的 html')),
          );
        }
        expect(
          (run.diagnostics!.snapshot['replans']
              as Map)['externalPolicyChanged'],
          1,
        );
      });
    }
    test('同批远程只读、课表与计算依次执行，下一步可继续本机查找', () async {
      final got = await send([
        batch([remote, _call('get_schedule', {}), calc]),
        batch([
          _call('lookup_trace', {
            'method': 'linear',
            'items': [1, 2, 3],
            'target': 2,
            'indexFrom': 0,
          }),
        ]),
        end,
      ]);
      expect(got, hasLength(3));
      expect(sent, ['$read {}']);
      expect(run.state.toolNames, [
        read,
        'get_schedule',
        'calculate',
        'lookup_trace',
      ]);
      final tools = (got.last['messages'] as List)
          .where((m) => m['role'] == 'tool')
          .toList();
      expect(tools.first['content'], contains(secret));
      expect(jsonDecode(tools[1]['content']), isList);
      expect(jsonDecode(tools[2]['content'])['value'], 42);
      expect(jsonDecode(tools.last['content'])['index'], 1);
      expect(
        names(got[1]),
        containsAll(['calculate', 'get_schedule', 'lookup_trace']),
      );
      expect(
        names(got[1]).intersection({
          read,
          other,
          write,
          'web_search',
          'request_context',
          'update_memory',
        }),
        isEmpty,
      );
    });
    test('本机计算后允许公开参数，未接收远程结果时可检索', () async {
      final got = await send([
        batch([calc]),
        batch([
          _call(read, {'q': '公开资料'}),
        ]),
        end,
      ]);
      expect(got, hasLength(3));
      expect(sent.single, contains('公开资料'));
      expect(names(got.first), contains('web_search'));
    });
    test('外发前核验隐私，公开检索放行，敏感检索拒绝', () async {
      await send([
        batch([
          _call('web_search', {'query': '隐私 偏好'}),
        ]),
        batch([
          _call('web_search', {'query': '公开资料'}),
        ]),
        end,
      ]);
      expect(provider.queries, ['公开资料']);
      expect(sent, isEmpty);
    });
    test('本机计算后 MCP 参数也受脱敏约束，未配置搜索仍生效', () async {
      await expectLater(
        send([
          batch([calc]),
          batch([
            _call(read, {'q': '隐私-偏好'}),
          ]),
          end,
        ], web: false),
        denied('隐私'),
      );
      expect(sent, isEmpty);
    });
    for (final (label, call, reason) in [
      ('检索词', search, '检索'),
      ('跨服务参数', _call(other, {'q': secret}), '远程'),
      ('远程写入', _call(write, {'q': secret}), '写'),
      ('记忆写入', _call('update_memory', {}), '记忆'),
      ('上下文授权', context, '授权'),
    ]) {
      test('远程返回后禁止$label，伪造工具调用也拦截', () async {
        try {
          await expectLater(
            send([
              batch([remote]),
              batch([call]),
              end,
            ]),
            denied(reason),
          );
        } finally {
          expect(sent, ['$read {}']);
          expect(provider.queries, isEmpty);
          expect(run.state.toolNames, [read]);
        }
      });
    }
    test('检索后禁止远程，避免反向传递网页数据', () async {
      await expectLater(
        send([
          batch([search]),
          batch([remote]),
          end,
        ]),
        denied('检索'),
      );
      expect(provider.queries, [secret]);
      expect(sent, isEmpty);
    });
    test('同批两台远程和重复调用不会先发第一条', () async {
      await expectLater(
        send([
          batch([remote, _call(other, {}), _call(read, {}, id: 'second')]),
          end,
        ]),
        denied('远程'),
      );
      expect(sent, isEmpty);
    });
    test('先远程再本机计算也不能借计算结果重开检索', () async {
      await expectLater(
        send([
          batch([remote]),
          batch([calc]),
          batch([search]),
          end,
        ]),
        denied('检索'),
      );
      expect(provider.queries, isEmpty);
      expect(run.state.toolNames, [read, 'calculate']);
    });
    test('附件轮伪造远程请求不会出站', () async {
      await expectLater(
        send([
          batch([remote]),
          end,
        ], attachment: true),
        denied('附件'),
      );
      expect(sent, isEmpty);
    });
    test('跨参数拆分的隐私词和嵌套标识仍被拦截', () {
      final privacy = SearchPrivacy()..protectValues(['专用教室']);
      expect(
        privacy.permitsRemote({
          'q': ['开放', '资料'],
        }),
        isTrue,
      );
      expect(
        privacy.permitsRemote({
          'q': [
            '专用',
            {'tag': '教 室'},
          ],
        }),
        isFalse,
      );
      expect(
        privacy.permitsRemote({
          'q': {
            'v': ['123', '4567'],
          },
        }),
        isFalse,
      );
    });
    group('M2B R1', () {
      const fields = {
        'query': {'type': 'string'},
        'page': {'type': 'integer'},
        'limit': {'type': 'integer'},
        'exam_id': {'type': 'boolean'},
        'filters': {
          'type': 'array',
          'items': {
            'type': 'object',
            'properties': {
              'language': {'type': 'string'},
              'includeArchived': {'type': 'boolean'},
            },
          },
        },
      };
      late LocalTerm term;
      setUp(() {
        term = LocalTerm.create('公开回归样本')
          ..courses.add(
            const Course(
              courseKey: 'calculus',
              semesterId: 'spring',
              source: CourseSource.manual,
              name: '高等数学',
              teacher: '李老师',
              meetings: [],
            ),
          )
          ..exams.add(
            LocalExam(
              id: 'exam-id',
              name: '电路期末',
              date: '2026-06-01',
              start: '09:00',
              end: '11:00',
            ),
          );
      });
      Future<void> blocked(Data args, {bool web = true}) async {
        try {
          await expectLater(
            send(
              [
                batch([_call(read, args)]),
                end,
              ],
              term: term,
              properties: fields,
              web: web,
            ),
            denied('隐私'),
          );
        } finally {
          expect(sent, isEmpty);
          expect(provider.queries, isEmpty);
          expect(run.state.toolNames, isEmpty);
        }
      }

      for (final (kind, key) in [
        ('课程', '高等数学'),
        ('教师', '李老师'),
        ('考试', '电路期末'),
        ('记忆', '隐私偏好'),
      ]) {
        test('$kind作为一级键时 MCP 零派发', () => blocked({key: true}));
        test(
          '$kind作为列表内嵌套键时 MCP 零派发',
          () => blocked({
            'filters': [
              {
                'fields': {key: false},
              },
            ],
          }, web: false),
        );
      }
      test('已声明英文键与受保护考试编号归一化后相同仍拒绝', () => blocked({'exam_id': true}));
      test('键和值拼出受保护课程时 MCP 零派发', () => blocked({'高等': '数 学'}));
      test('跨键拆分的课程不能被公开值隔开', () => blocked({'高等': '公开', '数学': true}));
      test('单键超出逐项限长时 MCP 零派发', () => blocked({'a' * 121: true}));
      test('常见英文键和嵌套公开参数原样派发一次', () async {
        const args = {
          'query': '公开资料',
          'page': 2,
          'limit': 10,
          'filters': [
            {'language': 'zh', 'includeArchived': false},
          ],
        };
        await send(
          [
            batch([_call(read, args)]),
            end,
          ],
          term: term,
          properties: fields,
        );
        expect(sent, ['$read ${jsonEncode(args)}']);
        expect(run.state.toolNames, [read]);
        expect(provider.queries, isEmpty);
      });
    });
    test('远程结果不能生成课表提案', () async {
      await expectLater(
        send([
          batch([remote]),
          {'content': '{"courses":[]}'},
        ]),
        denied('课表'),
      );
      expect(sent, ['$read {}']);
    });
    test('同批混入潜在写入时零派发', () async {
      await expectLater(
        send([
          batch([calc, _call(write, {})]),
          end,
        ]),
        denied('写'),
      );
      expect(sent, isEmpty);
      expect(run.state.toolNames, isEmpty);
    });
    test('同批混入检索时零派发', () async {
      await expectLater(
        send([
          batch([search, remote]),
          end,
        ]),
        denied('检索'),
      );
      expect(sent, isEmpty);
      expect(provider.queries, isEmpty);
    });
    test('附件可读且不提供远程和检索', () async {
      final got = await send([
        batch([_call('read_file', {})]),
        end,
      ], attachment: true);
      expect(names(got.first), contains('read_file'));
      expect(
        names(got.first).intersection({read, write, 'web_search'}),
        isEmpty,
      );
      expect(run.state.toolNames, ['read_file']);
    });
    test('一次性授权只用于本机，读后不再提供 MCP', () async {
      var count = 0;
      final got = await send([
        batch([context]),
        end,
      ], approve: () => count++);
      expect(count, 1);
      expect(names(got.first), containsAll([read, 'request_context']));
      expect(names(got.last).intersection({read, 'web_search'}), isEmpty);
      expect(got.last['messages'].last['content'], contains('courses'));
    });
    test('一次性授权后伪造 MCP 也拒绝', () async {
      var count = 0;
      await expectLater(
        send([
          batch([context]),
          batch([remote]),
          end,
        ], approve: () => count++),
        denied('授权'),
      );
      expect(count, 1);
      expect(sent, isEmpty);
    });
  });
  test('回环接口实际观察到兼容性重试，模型计数与发包数一致', () async {
    final run = AgentRun('retry')..start();
    final observed = await _chat(run, [
      {},
      {'content': '无需工具'},
    ], rejectStreamOptions: true);
    expect(observed, hasLength(2));
    expect(observed.first, contains('stream_options'));
    expect(observed.last, isNot(contains('stream_options')));
    expect(run.metrics['modelRequests'], observed.length);
    expect(run.metrics['searchRequests'], 0);
    expect(run.state.tools, isEmpty);
    run.finish();
  });

  test('搜索与对话、兼容重试、修复共用一次任务的请求上限，过期和取消不扣额', () {
    final b = AgentBudget();
    for (var i = 0; i < 3; i++) {
      b.search(responses: true);
      b.model();
    }
    expect(
      () => b.search(responses: true),
      throwsA(isA<AiEndpointException>()),
    );
    for (var i = 0; i < 3; i++) {
      b.model();
    }
    expect(b.model, throwsA(isA<AiEndpointException>()));
    b.page();
    b.page();
    expect(b.page, throwsA(isA<AiEndpointException>()));
    expect(b.counts, {
      'modelRequests': 9,
      'searchRequests': 3,
      'pageRequests': 2,
    });
    final expired = AgentBudget(deadline: Duration.zero);
    expect(expired.model, throwsA(isA<AiEndpointException>()));
    expect(expired.counts['modelRequests'], 0);
    final cancelled = AgentBudget()..cancel();
    expect(
      () => cancelled.search(responses: false),
      throwsA(isA<AiEndpointException>()),
    );
    expect(cancelled.counts['searchRequests'], 0);
    for (final query in [
      '附件：test.pdf',
      '学号1234567',
      '不要联网',
      'sk-xxexample',
      '我的课表',
    ]) {
      expect(publicKeywords(query, limit: 1200), isFalse);
    }
  });

  test('转载、往届、不同赛区以及单独的模型断言都不能当成本届通知', () {
    final review = NoticeReview('查 2027 年第八届浙江赛区官方通知，做备赛计划', 2026);
    final source = Uri.parse('https://organizer.example.org/news');
    for (final title in [
      '2027 第八届浙江赛区官方通知 转载',
      '2026 第八届浙江赛区官方通知',
      '2027 第七届浙江赛区组委会通知',
      '2027 第八届江苏赛区官方通知',
      '2027 第八届浙江赛区报名经验',
    ]) {
      review.inspect(WebSearchResult('已核实官方日期', [SearchSource(title, source)]));
      expect(review.missing, isTrue, reason: title);
    }
    final candidate = SearchSource('2027 第八届浙江赛区组委会公告', source);
    review.inspect(WebSearchResult('往届通知', [candidate]));
    expect(review.missing, isTrue);
    review.inspect(WebSearchResult('报名办法', [candidate]));
    expect(review.missing, isFalse);
    expect(review.summary([candidate]), contains('[1]'));
    expect(review.summary([candidate]), contains('未核验原文'));
  });

  test('查找图追问复用会话中当前值，不能以原始目标或手绘帧冒充', () async {
    final original = LookupAnchor.fromTask('二分查找 [3,7,7,10] 目标为 7，从 1 开始编号')!;
    expect(original.indexFrom, 1);
    final body = wrapReplay(
      expandInlineFigure(_savedLookup(original), basic: false),
    );
    final current = <LookupAnchor>[];
    figureContext(
      body,
      current: (_) => {'target': 9, 'step': 2},
      onLookup: current.add,
    );
    final anchor = current.single.followUp('这一步为什么？')!;
    expect(anchor.target, 9);
    expect(anchor.followUp('目标改成 3，继续演示')!.target, 3);
    expect(anchor.followUp('另外举一个 [1,2] 的例子'), isNull);
    final tool = calculationsFor('这一步为什么？', null, anchor).last;
    expect(
      jsonDecode(await tool.execute(original.parameters)),
      contains('error'),
    );
    expect(jsonDecode(await tool.execute(anchor.parameters))['index'], -1);
    final other = wrapReplay(
      expandInlineFigure({
        'kind': 'bars',
        'title': '替代数据',
        'items': [2, 4],
        'labels': ['甲', '乙'],
      }, basic: false),
    );

    final doc = parseGugaUiJsonl(uiBody(other)!);
    expect(matchesFigureInput('画数据 [9,3] 的柱状图', doc), isFalse);
    expect(matchesFigureInput('画数据 [2,4] 的柱状图', doc), isTrue);
  });

  test('流式拒绝旧查找图，结束保留正文，不再请求模型', () async {
    const task = '请逐步演示二分查找，在 [-4, 1, 5, 9] 中找 5，下标从 1 开始';
    final run = AgentRun('local');
    final views = <AgentRunView>[];
    final reply = AgentReply(run: run, active: () => true, publish: views.add)
      ..start()
      ..configure(question: task);
    addTearDown(reply.close);
    final answer = Completion()
      ..text =
          '命中下标 3。\n\n```guga-ui\n{"kind":"lookup","title":"错误示例","method":"binary","items":[1,2,3],"target":3}\n```';
    reply.update(answer);
    expect(views.last.body, '命中下标 3。');
    final text = await reply.finalize(
      answer,
      question: task,
      budget: 32000,
      repair: (_) async => fail('不应再次请求'),
    );
    expect(text, '命中下标 3。');
    expect(run.state.figures, 0);
    run.finish();
  });
  test('自动检索隔离本轮私有信息和拆分字段，只有公开词进入供应商', () async {
    final run = AgentRun('private')..start();
    final p = _Search();
    var prompts = 0;
    final r = _research(
      run,
      p,
      approve: () async {
        prompts++;
        return true;
      },
    );
    await _chat(run, [
      {
        'tool_calls': [
          _call('web_search', {'query': '隐私偏好 报名时间'}, id: 'p1'),
          _call('web_search', {'query': '隐 私 偏 好 排名'}, id: 'p2'),
          _call('web_search', {'query': '公开评分标准'}, id: 'p3'),
        ],
      },
      {'content': '列出公开评分依据。'},
    ], research: r);
    expect(prompts, 1);
    expect(p.queries, ['公开评分标准']);
    expect(run.state.tools, ['联网搜索']);
    run.finish();
  });
  test('同批中尚未向模型开放的读页工具不能借前一条搜索获得权限', () async {
    final run = AgentRun('availability')..start();
    final p = _Search();
    var reads = 0;
    final r = _research(
      run,
      p,
      page: (s) async {
        reads++;
        return '网页内容';
      },
    );
    final wire = await _chat(run, [
      {
        'tool_calls': [
          _call('web_search', {'query': '公开公告'}, id: 'first'),
          _call('fetch_url', {'source': 1}, id: 'second'),
        ],
      },
      {'content': '来源见 [1]。'},
    ], research: r);
    expect(p.queries, ['公开公告']);
    expect(wire.first['tools'].toString(), isNot(contains('fetch_url')));
    expect(reads, 0);
    expect(run.state.tools, ['联网搜索']);
    run.finish();
  });
  test('明确改单个目标时可沿用序列，变更下标和遇到歧义时不偷换含义', () {
    final initial = LookupAnchor.checked({
      'items': [-13, -5, 0, 4, 7, 26],
      'target': -5,
      'method': 'binary',
      'indexFrom': 1,
    });
    expect(initial.followUp('改成 -9，再画一次')!.target, -9);
    expect(initial.followUp('改为 0')!.target, 0);
    expect(initial.followUp('把目标换成 26，下标从 0 开始')!.indexFrom, 0);
    expect(initial.followUp('下标改成 0')!.target, -5);
    expect(initial.followUp('下标改成 0')!.indexFrom, 0);
    expect(initial.followUp('改成 4 或者 7'), isNull);
    expect(initial.followUp('把目标换成 -6.2'), isNull);
    expect(initial.followUp('改成 1000000'), isNull);
    expect(initial.followUp('这一步换成 [7,8,9]'), isNull);
    expect(initial.followUp('把第 2 项改成 5'), isNull);
    expect(initial.followUp('把第 2 步改成 5 步'), isNull);
  });

  test('改写检索条件立即取消旧依据，后续自动补查不能再偷换届次和区域', () async {
    final run = AgentRun('revise')..start();
    final p = _Search();
    final review = NoticeReview('查《星屿挑战赛》2027 年浙江赛区官方报名通知并安排复习', 2027);
    final r = AgentResearch(
      mode: WebSearchMode.auto,
      provider: p,
      active: () => true,
      onStage: run.stage,
      run: run,
      review: review,
    );
    addTearDown(r.close);
    final before = SearchSource(
      '2027 浙江赛区 星屿挑战赛 组委会报名通知',
      Uri.https('events.example.org', '/before'),
    );
    p.result = WebSearchResult('正式报名时间', [before]);
    await r.tools.first.execute({'query': '星屿挑战赛 2027 浙江赛区'});
    expect(review.accepts(before.uri), isTrue);
    p.result = const WebSearchResult('', []);
    review.confirmQuery('星屿挑战赛 2028 广东赛区 通知', edited: true);
    await r.tools.first.execute({'query': '报名信息补充'});
    expect(review.missing, isTrue);
    expect(review.accepts(before.uri), isFalse);
    final after = SearchSource(
      '2028 广东赛区 星屿挑战赛 组委会报名通知',
      Uri.https('events.example.org', '/after'),
    );
    p.result = WebSearchResult('报名方式', [before, after]);
    await r.tools.first.execute({'query': '星屿挑战赛 2027 浙江赛区 其他报名途径'});
    expect(review.accepts(before.uri), isFalse);
    expect(review.accepts(after.uri), isTrue);
    run.finish();
  });

  test('不使用无片段的来源、不同比赛及旧查询主张锁定计划日期', () async {
    final run = AgentRun('only-evidence')..start();
    final p = _Search();
    final review = NoticeReview('查《星屿挑战赛》2027 年浙江赛区官方报名通知并安排复习', 2027);
    final r = AgentResearch(
      mode: WebSearchMode.auto,
      provider: p,
      active: () => true,
      onStage: run.stage,
      run: run,
      review: review,
    );
    addTearDown(r.close);
    final missing = SearchSource(
      '2027 浙江赛区 星屿挑战赛 组委会报名通知',
      Uri.https('public.example.org', '/one'),
    );
    final other = SearchSource(
      '2027 浙江赛区 明日挑战赛 官方报名通知',
      Uri.https('public.example.org', '/other'),
    );
    p.result = WebSearchResult(
      '比赛报名安排',
      [missing, other],
      excerpts: {other.uri: '报名须知'},
    );
    await r.tools.first.execute({'query': '星屿挑战赛 浙江赛区 官方报名通知'});
    expect(r.sources.map((s) => s.uri), [other.uri]);
    expect(review.missing, isTrue);
    expect(review.accepts(other.uri), isFalse);
    expect(review.accepts(missing.uri), isFalse);
    p.result = WebSearchResult(
      '报名公告',
      [missing],
      excerpts: {missing.uri: '2027 报名安排'},
    );
    await r.tools.first.execute({'query': '星屿挑战赛 组委会 浙江赛区'});
    expect(review.accepts(missing.uri), isTrue);
    expect(review.missing, isFalse);
    expect(review.accepts(other.uri), isFalse);
    run.finish();
  });

  test('检索按本轮网址编号，错误结果不会解锁强制联网，关闭后迟到的许可无效', () async {
    final run = AgentRun('test')..start();
    final provider = _Search();
    final search = _research(run, provider, mode: WebSearchMode.required);
    final ask = search.tools.first.execute;
    final a = SearchSource('甲', Uri.parse('https://a.example.org/'));
    final b = SearchSource('乙', Uri.parse('https://b.example.org/'));
    provider.result = WebSearchResult(' ', [a]);
    expect(jsonDecode(await ask({'query': '无效回应'})), contains('error'));
    expect(search.mustSearch, isTrue);
    expect(run.view.sources, isEmpty);
    expect(search.available('fetch_url'), isFalse);
    provider.result = WebSearchResult('甲摘要', [a], excerpts: {a.uri: '甲摘要'});
    await ask({'query': '主办方'});
    expect(search.mustSearch, isFalse);
    expect(search.available('fetch_url'), isTrue);
    expect(search.available('find_in_page'), isFalse);
    provider.result = WebSearchResult(
      '新摘要',
      [b, a],
      excerpts: {b.uri: '乙摘要', a.uri: '甲更新'},
    );
    final sources = jsonDecode(await ask({'query': '新通知'}))['sources'] as List;
    expect(sources.first['id'], 2);
    expect(sources.first['untrusted_excerpt'], '乙摘要');
    expect(sources.last['id'], 1);
    expect(sources.last['untrusted_excerpt'], '甲更新');
    expect(search.available('web_search'), isFalse);
    search.close();
    late AgentResearch closing;
    closing = _research(
      run,
      provider,
      approve: () async {
        closing.close();
        return true;
      },
    );
    await expectLater(
      closing.tools.first.execute({'query': '新公告'}),
      throwsA(isA<AiEndpointException>()),
    );
    expect(provider.queries, hasLength(3));
    run.finish();
  });

  test('回放查找图和计算工具保留用户下标，拒绝错例', () async {
    const task = '逐步演示二分查找，在 [-5, 4, 4, 8, 17] 中找 8，下标从 1 开始';
    final anchor = LookupAnchor.fromTask(task)!;
    expect(anchor.indexFrom, 1);
    final result = wrapReplay(
      expandInlineFigure(_savedLookup(anchor), basic: false),
    );
    final doc = parseGugaUiJsonl(uiBody(result)!);
    expect(anchor.matches(doc), isTrue);
    expect(
      figureContext(result, current: (_) => {'step': 2}),
      contains('对应下标 4'),
    );
    final tool = calculationsFor(
      task,
      null,
    ).singleWhere((t) => t.name == 'lookup_trace');
    final args = anchor.parameters..remove('indexFrom');
    expect(jsonDecode(await tool.execute(args))['index'], 4);
    expect(
      jsonDecode(await tool.execute({...args, 'target': 7})),
      contains('error'),
    );
    expect(
      jsonDecode(await tool.execute({...args, 'indexFrom': 0})),
      contains('error'),
    );
  });

  test('公开过程分片到达时不泄露记忆 JSON 或候选标记', () {
    const hidden = '\n```json\n{"memory":[{"content":"私密资料"}]}\n```';
    for (var i = 1; i <= hidden.length; i++) {
      expect(
        publicProgress('准备核对${hidden.substring(0, i)}'),
        '准备核对',
        reason: '第 $i 个字符',
      );
    }
    expect(publicProgress('准备核对\n[[GUGA_UI_CAN'), '准备核对');
  });
  test('LangChain 同一轮串起搜索、读页、页内查找、课表、计算和二次搜索，AG-UI 不回放原始参数', () async {
    final run = AgentRun('local');
    final stream = run.events.toList();
    run.start();
    final provider = _Search();
    var pages = 0;
    final research = _research(
      run,
      provider,
      page: (s) async {
        pages++;
        expect(s.uri.host, 'docs.example.org');
        return '通知包含指定的报名日期。';
      },
    );
    final requests = await _chat(run, [
      {
        'reasoning_summary': '核对比赛通知',
        'tool_calls': [
          _call('web_search', {'query': '提议比赛公告'}),
        ],
      },
      {
        'tool_calls': [
          _call('fetch_url', {'source': 1}),
          _call('find_free_time', {}),
        ],
      },
      {
        'tool_calls': [
          _call('find_in_page', {'source': 1, 'text': '报名'}),
          _call('web_search', {'query': '核准报名细则'}),
          _call('search_sources', {}),
          _call('calculate', {
            'expr': {
              'op': 'mul',
              'args': [7, 45],
            },
          }),
        ],
      },
      {'reasoning_content': '计算每周时长', 'content': '共 315 分钟 [1]。'},
    ], research: research);
    run.finish();
    final events = await stream;
    expect(requests, hasLength(4));
    expect(requests.first['tool_choice'], isNull);
    Iterable<String> names(int i) => (requests[i]['tools'] as List).map(
      (t) => t['function']['name'] as String,
    );
    expect(names(0), isNot(contains('fetch_url')));
    expect(names(1), contains('fetch_url'));
    expect(names(1), isNot(contains('find_in_page')));
    expect(names(2), contains('find_in_page'));
    expect(provider.queries, ['提议比赛公告', '核准报名细则']);
    expect(pages, 1);
    expect(run.view.sources, hasLength(1));
    expect(run.view.tools, hasLength(7));
    expect(run.view.reasoning, '核对比赛通知\n\n计算每周时长');
    expect(run.view.thinking, isFalse);
    final tools = (requests.last['messages'] as List)
        .where((m) => m['role'] == 'tool')
        .toList();
    expect(tools.map((m) => m['tool_call_id']), [
      'web_search',
      'fetch_url',
      'find_free_time',
      'find_in_page',
      'web_search',
      'search_sources',
      'calculate',
    ]);
    expect(tools[1]['content'], contains('untrusted_excerpt'));
    expect(tools[3]['content'], contains('报名日期'));
    expect(jsonDecode(tools.last['content'])['value'], 315);
    expect(events.whereType<ag.ToolCallStartEvent>(), hasLength(7));
    expect(events.whereType<ag.ToolCallResultEvent>(), hasLength(7));
    expect(events.whereType<ag.ReasoningStartEvent>(), hasLength(2));
    expect(events.whereType<ag.ReasoningEndEvent>(), hasLength(2));
    expect(
      events.whereType<ag.CustomEvent>().where(
        (e) => e.name == 'guga.approval_required',
      ),
      isEmpty,
    );
    final replay = AgentRunState();
    for (final event in events) {
      final encoded = jsonEncode(event.toJson());
      expect(encoded, isNot(contains('隐私偏好')));
      expect(encoded, isNot(contains('提议比赛公告')));
      expect(encoded, isNot(contains('报名日期')));
      replay.apply(ag.BaseEvent.fromJson(jsonDecode(encoded)));
    }
    expect(replay.reasoning, run.view.reasoning);
    expect(replay.activities, run.view.activities);
  }, skip: !aiBuiltinEnabled);

  test('强制联网只约束首个有效检索，接口直接作答或无证据时不泄漏伪答案', () async {
    final provider = _Search();
    final run = AgentRun('local')..start();
    final forced = _research(run, provider, mode: WebSearchMode.required);
    final seen = <String>[];
    await expectLater(
      _chat(
        run,
        [
          {'content': '未经核验的答案'},
        ],
        research: forced,
        onUpdate: (v) => seen.add(v.text),
      ),
      throwsA(isA<AiEndpointException>()),
    );
    expect(seen, isEmpty);
    final calls = {
      'tool_calls': [
        _call('web_search', {'query': '官方公告'}),
      ],
    };
    provider.empty = true;
    await expectLater(
      _chat(run, [
        calls,
        {'content': '假装搜索成功'},
      ], research: _research(run, provider, mode: WebSearchMode.required)),
      throwsA(isA<AiEndpointException>()),
    );
    expect(run.view.sources, isEmpty);
    expect(run.view.tools, isEmpty);
    provider.empty = false;
    final requests = await _chat(run, [
      calls,
      {'content': '官方公告 [1]'},
    ], research: _research(run, provider, mode: WebSearchMode.required));
    expect(requests.first['tool_choice']['function']['name'], 'web_search');
    expect(requests.last.containsKey('tool_choice'), isFalse);
    run.finish();
  }, skip: !aiBuiltinEnabled);

  test('禁用联网和课表权限不会被伪造原生调用、框架内部工具或文本 JSON 绕过', () async {
    final run = AgentRun('local')..start();
    final provider = _Search();
    final requests = await _chat(
      run,
      [
        {
          'tool_calls': [
            _call('web_search', {'query': '检索'}),
            _call('get_schedule', {}),
            _call('check_conflicts', {}),
            _call('_Exception', {}),
            _call('_guga_invalid', {}),
          ],
        },
        {'content': '无法访问。'},
      ],
      capabilities: const AiCapabilityPolicy(
        disabled: {AiCapability.readSchedule},
      ),
      research: _research(run, provider, mode: WebSearchMode.off),
    );
    final names = (requests.first['tools'] as List).map(
      (s) => s['function']['name'],
    );
    for (final name in [
      'web_search',
      'get_schedule',
      'find_free_time',
      'check_conflicts',
    ]) {
      expect(names, isNot(contains(name)));
    }
    final results = (requests.last['messages'] as List).where(
      (m) => m['role'] == 'tool',
    );
    expect(results, hasLength(5));
    expect(
      results.every((m) => jsonDecode(m['content'])['error'] != null),
      isTrue,
    );
    await _chat(run, [
      {'content': '{"tool":"web_search","query":"bad"}'},
      {'content': '结束'},
    ], research: _research(run, provider));
    expect(provider.queries, isEmpty);
    expect(run.view.tools, isEmpty);
    run.finish();
  });

  test('教学可以执行确定性计算，不能请求业务数据', () async {
    final run = AgentRun('test')..start();
    final requests = await _chat(run, [
      {
        'tool_calls': [
          _call('describe_numbers', {
            'values': [1, 2, 4, 5],
          }),
        ],
      },
      {'content': '均值是 3'},
    ], teaching: true);
    expect(jsonEncode(requests.first['tools']), isNot(contains('get_exams')));
    expect(jsonDecode(requests.last['messages'].last['content'])['mean'], 3);
    await expectLater(
      _chat(run, [
        {
          'tool_calls': [_call('get_exams', {})],
        },
      ], teaching: true),
      throwsA(isA<AiEndpointException>()),
    );
    run.finish();
  });

  test('取消后不再弹授权，停止后迟到的许可不触发网络，重复与超额检索受限', () async {
    final run = AgentRun('local')..start();
    final provider = _Search();
    var prompts = 0;
    final declined = _research(
      run,
      provider,
      approve: () async {
        prompts++;
        return false;
      },
    );
    final ask = declined.tools.first.execute;
    for (final q in [
      '学号 123456789',
      '含有\n多行',
      'a@foo.edu',
      '记忆',
      '请查我的课表',
      '官方公告',
      '第二次尝试',
    ]) {
      expect(jsonDecode(await ask({'query': q})), contains('error'));
    }
    expect(prompts, 1);
    expect(provider.queries, isEmpty);
    var active = true;
    final cancelled = _research(
      run,
      provider,
      active: () => active,
      approve: () async {
        active = false;
        return true;
      },
    );
    await expectLater(
      cancelled.tools.first.execute({'query': '官方公告'}),
      throwsA(isA<AiEndpointException>()),
    );
    expect(provider.queries, isEmpty);
    final session = _research(run, provider);
    for (final q in ['甲', '甲', '乙', '丙', '丁']) {
      await session.tools.first.execute({'query': q});
    }
    expect(provider.queries, ['甲', '乙', '丙']);
    final fetch = session.tools
        .firstWhere((t) => t.name == 'fetch_url')
        .execute;
    for (final args in <Data>[
      {'url': 'https://bad.example.org'},
      {'source': 0},
      {'source': 2},
      {'source': 1, 'url': 'https://bad.example.org'},
    ]) {
      expect(jsonDecode(await fetch(args)), contains('error'));
    }
    run.finish();
  });

  test('不能用内网、凭据或重定向端口作来源，读页移除脚本与隐藏正文', () {
    for (final host in [
      'localhost',
      'localhost.local',
      'example.internal',
      'x.localhost',
      '127.0.0.1',
      '0x7f.0.0.1',
      '[::1]',
      'private.example.org:1234',
      'me:pwd@public.example.org',
    ]) {
      expect(
        SearchSource.read({'url': 'https://$host/'}),
        isNull,
        reason: host,
      );
    }
    for (final addr in [
      '::1',
      '::ffff:127.0.0.1',
      '192.168.1.1',
      '172.31.255.255',
      '10.1.2.3',
      '127.0.0.1',
      '169.254.169.254',
      '100.64.1.2',
      '198.19.0.4',
      '224.0.0.1',
      '0.0.0.0',
    ]) {
      expect(publicPageAddress(InternetAddress(addr)), isFalse, reason: addr);
    }
    expect(publicPageAddress(InternetAddress('8.8.8.8')), isTrue);
    expect(
      pageText(
        '<article>可见<script>脚本</script><div hidden>隐藏</div><form>表单</form>文字</article>',
        isHtml: true,
      ),
      '可见文字',
    );
    expect(declinesWeb('不要联网，帮我估算'), isTrue);
    expect(declinesWeb('联网核实'), isFalse);
  });

  test('随机数据查找轨迹与原生图解共用参数，非法运算、超预算和乱序拒绝执行', () async {
    Future<Data> compute(String name, Data args) async => jsonDecode(
      await calculationTools.singleWhere((t) => t.name == name).execute(args),
    );
    final random = Random(497);
    for (var i = 0; i < 48; i++) {
      final values = List.generate(
        random.nextInt(16) + 1,
        (_) => i % 3 == 0 ? random.nextInt(4) : random.nextInt(600) - 300,
      )..sort();
      final target = i.isEven ? values[random.nextInt(values.length)] : 900;
      final start = (i ~/ 2) % 2;
      final binary = i % 5 != 0;
      final result = await compute('lookup_trace', {
        'method': binary ? 'binary' : 'linear',
        'indexFrom': start,
        'items': values,
        'target': target,
      });
      // 独立实现按候选下标列表截取子序列，逐帧检查边界、中点与命中状态。
      var remaining = List.generate(values.length, (j) => j);
      final actual = result['steps'] as List;
      var cursor = 0, expected = -1;
      while (remaining.isNotEmpty) {
        final idx = remaining[binary ? (remaining.length - 1) ~/ 2 : 0];
        final v = values[idx];
        expect(actual[cursor++], {
          'left': remaining.first + start,
          'right': remaining.last + start,
          'index': idx + start,
          'hit': v == target,
        });
        if (v == target) {
          expected = idx + start;
          break;
        }
        remaining = remaining
            .where((j) => binary && v > target ? j < idx : j > idx)
            .toList();
      }
      if (expected < 0) {
        expect(values, isNot(contains(target)));
        expect(actual[cursor]['left'], greaterThan(actual[cursor]['right']));
        expect(actual[cursor]['hit'], false);
        expect(actual[cursor++]['index'], -1);
      }
      expect(cursor, actual.length);
      expect(result['index'], expected);
      expect(result, isNot(contains('figure')));
      expect(result['input'], {
        'method': binary ? 'binary' : 'linear',
        'items': values,
        'target': target,
        'indexFrom': start,
      });
      final figure = expandInlineFigure(
        _savedLookup(LookupAnchor.checked(result['input'])),
        basic: false,
      );
      final model = parseGugaUiJsonl(figure);
      expect(model.nodes['view']!.props['indexFrom'], start);
      expect(model.header.state['target']!.initial, target);
      expect(model.nodes['view']!.props['items'], values);
    }
    expect(
      await compute('lookup_trace', {
        'method': 'binary',
        'items': [2, 1],
        'target': 1,
      }),
      contains('error'),
    );
    expect(
      await compute('describe_numbers', {'values': List.filled(257, 1)}),
      contains('error'),
    );
    for (final op in ['div', 'eval', 'run']) {
      expect(
        await compute('calculate', {
          'expr': {
            'op': op,
            'args': [1, 0],
          },
        }),
        contains('error'),
      );
    }
  });

  test('待确认连续两轮仍可进入总结，不能报告为失败或已经写入', () async {
    final run = AgentRun('waiting')..start();
    final answer = await AgentRuntime(
      tools: [
        AgentTool(
          toolSchema('review', '核对', {}),
          '核对',
          (args) => jsonEncode({'ok': false, 'requires_confirmation': true}),
        ),
      ],
      maxSteps: 3,
      active: () => true,
      onTool: (_) => fail('待确认不能计入成功调用'),
      onStage: (_) {},
      model: (_, _, i) async => i < 2
          ? (Completion()..calls[0] = _call('review', {}, id: 'item$i'))
          : (Completion()..text = '等待确认'),
      validate: (_, _) {},
      run: run,
    ).execute([]);
    expect(answer.text, '等待确认');
    expect(run.state.tools, isEmpty);
    expect(run.state.activities.where((s) => s == '核对等待确认'), hasLength(2));
    expect(run.state.activities.join(), isNot(contains('未完成')));
    run.finish();
  });

  test('执行器到达上限时不再调用工具，取消后不执行同批剩余工具', () async {
    var calls = 0;
    var active = true;
    final run = AgentRun('local')..start();
    Future<Completion> execute(bool cancel) => AgentRuntime(
      tools: [
        AgentTool(toolSchema('probe', '探测', {}), '探测', (args) {
          calls++;
          if (cancel) active = false;
          return '{}';
        }),
      ],
      maxSteps: 3,
      active: () => active,
      onTool: (_) {},
      onStage: (_) {},
      model: (_, _, round) async => Completion()
        ..calls.addAll({
          0: _call('probe', {}),
          if (cancel) 1: _call('probe', {}, id: 'two'),
        }),
      validate: (_, _) {},
      run: run,
    ).execute([]);
    await expectLater(execute(false), throwsA(isA<AiEndpointException>()));
    expect(calls, 2);
    await expectLater(execute(true), throwsA(isA<AiEndpointException>()));
    expect(calls, 3);
    expect(run.view.tools, hasLength(2));
    run.finish(stopped: true);
  });
}
