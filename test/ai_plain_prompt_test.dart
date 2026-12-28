import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_actions.dart';
import 'package:guga_schedule/features/ai/agent_context.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/agent_runtime.dart';
import 'package:guga_schedule/features/ai/context_search.dart';
import 'package:guga_schedule/features/ai/generative_ui/figure_context.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/handbook.dart';
import 'package:guga_schedule/features/ai/memory/chat_evidence.dart';
import 'package:guga_schedule/features/ai/memory/memory_service.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/ai/research.dart';
import 'package:guga_schedule/features/ai/security/capabilities.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/skills.dart';
import 'package:guga_schedule/features/ai/turn_access.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'ai_loopback.dart';

Set<String> _tools(Data request) => {
  for (final tool in request['tools'] as List)
    tool['function']['name'] as String,
};

void _plain(Data request) {
  final system = request['messages'].first['content'] as String;
  expect(system, contains('普通文字或 Markdown'));
  expect(system, contains('不得外发私人资料或凭据'));
  expect(system, contains('仅用户明确要求才提议变更'));
  expect(system, contains('不输出记忆 JSON'));
  final body = jsonEncode(request);
  for (final term in [
    '图解',
    'guga-patch',
    'guga-card',
    '原生卡片',
    'HTML',
    'html 围栏',
    'file_table',
    '用 free_time',
    '生成 study_plan',
  ]) {
    expect(body, isNot(contains(term)));
  }
}

void main() {
  late ModelLoopback model;
  late HttpClient client;
  late LocalTerm term;
  late AgentRun run;

  AgentRun start({bool visualization = false}) {
    final current = visualization
        ? AgentRun('plain')
        : AgentRun('plain', visualization: false);
    current.start();
    addTearDown(current.finish);
    return current;
  }

  setUp(() async {
    model = await ModelLoopback.start();
    client = HttpOverrides.runWithHttpOverrides(HttpClient.new, LoopbackHttp());
    addTearDown(() => client.close(force: true));
    term = LocalTerm.create('课表');
    run = start();
  });

  Future<Completion> send({
    AiSkill? skill,
    int budget = 32000,
    List<AgentTool> files = const [],
    AiCapabilityPolicy policy = AiCapabilityPolicy.allowAll,
    AgentActions? actions,
    FigureEditTarget? edit,
  }) => runAgent(
    client,
    model.endpoint,
    term,
    [
      if (edit != null) ...[
        {'role': 'user', 'content': '上次的问题'},
        {'role': 'assistant', 'content': edit.historyContent},
      ],
      {'role': 'user', 'content': '请核对'},
    ],
    budget: budget,
    run: run,
    update: (_) {},
    onTool: (_) {},
    hasAttachments: files.isNotEmpty,
    extraTools: files,
    selectedSkill: skill,
    capabilities: policy,
    actions: actions,
    figureEdit: () => edit,
  );

  for (final responses in [false, true]) {
    final protocol = responses ? 'Responses' : 'Chat';
    test('$protocol 不发送手册或修图指令，保留工具与权限', () async {
      if (responses) {
        model.responses = true;
        run.adapter = ModelAdapter(model.endpoint)..confirmResponses();
      }
      final edit = FigureEditTarget(
        '<card/>',
        () => true,
        historyContent: '原来的回答',
      );
      model.tool('get_statistics', {});
      model.reply('**统计完成**');
      final answer = await send(
        budget: 8192,
        edit: edit,
        policy: const AiCapabilityPolicy(disabled: {AiCapability.readExams}),
        actions: AgentActions(
          read: () => term,
          confirmChanges: (_) async => fail('不应写入'),
        ),
      );
      expect(answer.text, '**统计完成**');
      expect(edit.sent, isFalse);
      expect(run.diagnostics!.handbookBytes, 0);
      expect(model.bodies, hasLength(2));
      for (final request in model.bodies) {
        _plain(request);
        expect(
          _tools(request),
          containsAll(['calculate', 'get_statistics', 'change_schedule']),
        );
        expect(_tools(request), isNot(contains('get_exams')));
        expect(_tools(request), isNot(contains('find_free_time')));
      }
      expect(model.bodies.last['messages'].last['role'], 'tool');
      expect(run.figures.add('get_statistics', {}), 'get_statistics');
    });

    test('$protocol 工具轮只回传正文和调用配对，不复用异常图解、阶段说明和思考摘要', () async {
      if (responses) {
        model.responses = true;
        run.adapter = ModelAdapter(model.endpoint)..confirmResponses();
      }
      const block = '```guga\n<card>私有数据</card>\n```';
      const function = {'name': 'get_statistics', 'arguments': '{}'};
      model.replies.add((response) {
        final packet = {
          'choices': [
            {
              'message': {
                'content': responses ? '核对中' : '核对中\n$block',
                'reasoning_content': block,
                'tool_calls': [
                  {'id': 'step', 'type': 'function', 'function': function},
                ],
              },
            },
          ],
        };
        final raw = jsonDecode(model.encode(packet));
        if (responses) {
          raw['output'].insertAll(0, [
            {
              'type': 'reasoning',
              'encrypted_content': 'opaque',
              'summary': [
                {'type': 'summary_text', 'text': block},
              ],
            },
            {
              'type': 'message',
              'phase': 'commentary',
              'content': [
                {'type': 'output_text', 'text': block},
              ],
            },
          ]);
        }
        response.write(jsonEncode(raw));
      });
      model.reply('已核对');
      expect((await send()).text, '已核对');
      expect(model.bodies, hasLength(2));
      final second = utf8.decode(model.bytes.last);
      expect(second, contains('核对中'));
      expect(second, isNot(contains('私有数据')));
      final rows = model.bodies.last['messages'] as List;
      expect(rows[rows.length - 2]['tool_calls'].single['id'], 'step');
      expect(rows.last['tool_call_id'], 'step');
    });
  }

  test('兼容重试降级到文本协议时保留查询和待确认提案', () async {
    model.replies.add((response) {
      response.statusCode = 400;
      response.write('unsupported tools');
    });
    model.reply('{"tool":"get_exams"}');
    model.reply('这一周没有考试。');
    expect((await send()).text, '这一周没有考试。');
    expect(model.bodies, hasLength(3));
    model.bodies.forEach(_plain);
    expect(model.bodies.last, isNot(contains('tools')));
    expect(jsonEncode(model.bodies.last), contains('供确认'));
  });

  test('明选查空闲、复习规划只给文字格式，重新开启恢复原有指令和手册', () async {
    for (final skill in [AiSkill.freeTime, AiSkill.study]) {
      run = start();
      model.reply('收到');
      await send(skill: skill);
      _plain(model.bodies.last);
      expect(_tools(model.bodies.last), contains('find_free_time'));
      expect(
        jsonEncode(model.bodies.last),
        contains(skill.promptFor(visualization: false)),
      );
      run = start(visualization: true);
      model.reply('收到');
      await send(skill: skill);
      final request = model.bodies.last;
      expect(request['messages'].first, AgentContext.header());
      expect(
        request['messages'].first['content'],
        startsWith(gugaHandbookWithoutExamples),
      );
      expect(jsonEncode(request), contains(skill.prompt));
    }
  });

  test('仍能读取附件，只撤下图解数据绑定工具', () async {
    model.tool('read_file', {});
    model.reply('附件正文');
    final answer = await send(
      files: [
        for (final name in [
          'read_file',
          'search_file',
          'file_stats',
          'file_table',
        ])
          AgentTool(
            toolSchema(name, name, {}),
            '读取文件',
            (_) => '{"text":"附件正文"}',
          ),
      ],
    );
    expect(answer.text, '附件正文');
    expect(model.bodies, hasLength(2));
    for (final request in model.bodies) {
      _plain(request);
      expect(
        _tools(request),
        containsAll(['read_file', 'search_file', 'file_stats']),
      );
    }
  });

  void cut(String text) {
    model.replies.add((response) {
      response.write(
        jsonEncode({
          'choices': [
            {
              'message': {'content': text},
              'finish_reason': 'length',
            },
          ],
        }),
      );
    });
  }

  for (final (type, block) in [
    ('围栏图解', '```guga\n<card>'),
    ('裸图', '<card>'),
    ('网页', '```html\n<html>'),
  ]) {
    test('不把中断的$type发回模型续写', () async {
      cut('文字说明\n$block');
      await send();
      expect(model.bodies, hasLength(1));
    });
  }

  test('普通 Markdown 断点仍能自动续写', () async {
    cut('**第一项**');
    model.reply('\n\n第二项。');
    expect((await send()).text, '**第一项**\n\n第二项。');
    expect(model.bodies, hasLength(2));
    model.bodies.forEach(_plain);
  });

  test('历史查找保留问答，不发布或接受图解来源', () async {
    final temp = await Directory('build').createTemp('plain-prompt-');
    addTearDown(() => temp.delete(recursive: true));
    final session = ChatSession(term.id);
    final policy = MemoryPolicy(
      builtinEnabled: true,
      memoryEnabled: false,
      activeSessionId: session.id,
      activeWorkspaceId: term.id,
      providerUrl: model.endpoint.url,
    );
    session.provider = policy.providerOrigin;
    session.record('user', '染色样本')['localOrigin'] = policy.providerOrigin;
    const original =
        '正文\n```dart\nprint(1);\n```\n```html\n<html>私有数据</html>\n```';
    session.record('assistant', original);
    session.record('user', '下一问');
    final search = ContextSearch(
      policy: policy,
      live: () => policy,
      service: MemoryService(
        store: MemoryStore(
          root: temp,
          keyProvider: () async => List.filled(32, 77),
        ),
      ),
      session: session,
      archive: null,
      credentials: const {},
      evidence: const ChatEvidence(),
      decision: TurnAccess.resolve(text: '请核对'),
      onFigure: (_) => fail('不应提供图解原件'),
    );
    final tools = search.tools(
      SearchPrivacy(),
      () => true,
      visualization: false,
    );
    final schema = jsonEncode([for (final t in tools) t.schema]);
    expect(schema, contains('history'));
    expect(schema, isNot(contains('figure')));
    expect(schema, isNot(contains('图解')));
    final result = await tools.first.execute({
      'query': '测试',
      'sources': ['figure'],
    });
    expect(jsonDecode(result), contains('error'));
    final matches = jsonDecode(await tools.first.execute({'query': '染色样本'}));
    expect(matches['sources'], ['history']);
    final candidate = matches['candidates'].single;
    expect(candidate['snippet'], isNot(contains('私有数据')));
    final read = jsonDecode(await tools.last.execute({'id': candidate['id']}));
    expect(read['data']['answer'], '正文\n```dart\nprint(1);\n```');
    expect(session.messages[1]['content'], original);
    final active = search.tools(SearchPrivacy(), () => true);
    expect(jsonEncode(active.first.schema), contains('figure'));
  });
}
