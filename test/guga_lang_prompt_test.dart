import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent_reply.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/handbook.dart';
import 'package:guga_schedule/features/ai/memory/memory_service.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/memory/memory_tools.dart';
import 'package:guga_schedule/features/ai/security/capabilities.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/research.dart';
import 'package:guga_schedule/features/ai/web_search.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/turn_access.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'fixtures/ai_layers.dart';

const questions = ['你好', '一年有几个月？', '二维数组', '只要文字，解释一下坐标系', '我明天有哪些课？'];

class _Local extends HttpOverrides {}

class _Search implements SearchProvider {
  @override
  String get host => 'localhost';
  @override
  Future<WebSearchResult> search(
    String query, {
    required void Function(String) onStage,
    required bool Function() active,
  }) => fail('禁止实际检索');
}

Future<Data> capture(
  String q, {
  int budget = 64000,
  AiCapabilityPolicy caps = AiCapabilityPolicy.allowAll,
  bool services = false,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final client = HttpOverrides.runWithHttpOverrides(HttpClient.new, _Local());
  final requests = <Data>[];
  final endpoint = (
    url: 'http://127.0.0.1:${server.port}',
    model: 'local',
    key: 'local',
    effort: null,
  );
  final policy = MemoryPolicy(
    activeSessionId: 's',
    activeWorkspaceId: 'id',
    providerUrl: endpoint.url,
    capabilities: caps,
    consents: ProviderConsentStore()
      ..record(endpoint.url, ProviderConsentDecision.allowOnce),
  );
  final run = AgentRun('s')..start();
  final research = services
      ? AgentResearch(
          mode: WebSearchMode.auto,
          provider: _Search(),
          active: () => true,
          onStage: run.stage,
          run: run,
        )
      : null;
  server.listen((req) async {
    requests.add(jsonDecode(await utf8.decoder.bind(req).join()));
    req.response.headers.contentType = ContentType(
      'text',
      'event-stream',
      charset: 'utf-8',
    );
    req.response.write(
      'data: {"choices":[{"delta":{"content":"ok"}}]}\n\ndata: [DONE]\n\n',
    );
    await req.response.close();
  });
  try {
    final decision = TurnAccess.resolve(text: q);
    await runAgent(
      client,
      endpoint,
      LocalTerm('w', 'id', 'name', 'term', DateTime.utc(2026, 1, 5)),
      [
        {'role': 'user', 'content': q},
      ],
      update: (_) {},
      onTool: (_) {},
      budget: budget,
      decision: decision,
      capabilities: caps,
      research: research,
      run: run,
      sessionId: 's',
      memoryService: services ? MemoryService(store: MemoryStore()) : null,
      memoryPolicy: services ? policy : null,
      userText: q,
    );
    return requests.single;
  } finally {
    research?.close();
    run.finish();
    client.close(force: true);
    await server.close(force: true);
  }
}

String system(Data r) => r['messages'][0]['content'];
Set<String> names(Data r) => {
  for (final tool in r['tools'] as List) tool['function']['name'] as String,
};

void main() {
  test('窗口足够时说明相同，超限不截短语法或组件表', () async {
    final full = await capture('你好', services: true);
    final medium = await capture('你好', budget: 24000, services: true);
    String? core;
    for (final q in questions) {
      final small = await capture(q, budget: 8192, services: true);
      core ??= system(small);
      expect(system(small), startsWith(gugaHandbookCore));
      expect(system(small), core);
      expect(names(small), names(full));
    }
    final long = await capture('课程安排' * 375, budget: 10000, services: true);
    expect(system(long), core);
    expect(names(long), names(full));
    expect(system(full), system(medium));
    expect(system(full), contains(gugaHandbookWithoutExamples));
    for (final prefix in [system(full), core!]) {
      for (final part in ['plot', 'marks', '固定坐标范围', '带着学']) {
        expect(prefix, contains(part));
      }
      expect(prefix, isNot(contains('仅在用户要求时练习')));
    }
    expect(system(full), contains('比较或趋势用 chart'));
    expect(system(full), contains('多张图文用 carousel'));
    expect(system(full), contains('data={get_statistics.课时}'));
    expect(system(full), contains('表格和网页数据沿用应用保留的原名'));
    expect(system(full), contains('课表数据须本轮重查'));
    expect(system(full), contains('src={fetch_url.images[0].url}'));
    final fence = RegExp(r'```guga\n([\s\S]*?)\n```');
    expect(fence.hasMatch(system(full)), isFalse);
    expect(fence.hasMatch(core), isFalse);
    final examples = fence
        .allMatches(gugaHandbook.split('## 结构示例').first)
        .map((m) => GugaParser().parse(m[1]!).evaluate())
        .toList();
    expect(examples, hasLength(2));
    expect(
      examples.first.allNodes.map((n) => n.type),
      containsAll(['chart', 'segmented', 'metric']),
    );
    expect(
      examples.last.allNodes.map((n) => n.type),
      containsAll(['tiles', 'stepper', 'metric']),
    );
    expect(system(full), contains('长期记忆由应用在聊天后自动整理，不要声称已经存好。'));
    expect(names(medium), names(full));
  });
  test('v2 五类输入共用完整前缀和回答策略，工具仅按授权开放', () async {
    String? common;
    for (final q in questions) {
      final r = await capture(q, services: true);
      final s = system(r);
      expect(
        s,
        startsWith('$gugaHandbookWithoutExamples\n$gugaAnswerStrategy\n'),
      );
      expect(s, isNot(contains('用户本轮要求只用文字')));
      expect(s, isNot(contains('guga-ui')));
      expect(jsonEncode(r['tools']), isNot(contains('guga-ui')));
      expect(s, isNot(contains('```svg')));
      common ??= s;
      expect(s, common);
      expect(names(r), {
        'get_schedule',
        'get_exams',
        'check_conflicts',
        'find_free_time',
        'get_statistics',
        'web_search',
        'search_sources',
        'fetch_url',
        'find_in_page',
        'calculate',
        'describe_numbers',
        'lookup_trace',
        if (aiBuiltinEnabled) ...memoryToolNames.keys,
      });
    }
    final agenda = await capture('/查询日程 今天的课和考试');
    expect(names(agenda), containsAll(['get_schedule', 'get_exams']));
    expect(
      names(
        agenda,
      ).intersection({'check_conflicts', 'get_statistics', 'find_free_time'}),
      isEmpty,
    );
    expect(turnInstructions(agenda['messages']), contains('只读任务'));
    expect(system(agenda), isNot(contains('课程用 {')));
    if (aiBuiltinEnabled) {
      File('build/v2-system-prompt.md').writeAsStringSync(common!);
      stdout.writeln(
        '系统提示 ${common.runes.length} 字符，估算 ${estimateTokens(common)} token',
      );
    }
  });
  test('v2 权限拒绝禁止相应复合工具和读取，个人数据拒绝仍有效', () async {
    const caps = AiCapabilityPolicy(
      disabled: {
        AiCapability.readSchedule,
        AiCapability.readMemory,
        AiCapability.writeMemory,
      },
    );
    final r = await capture('我的课表', services: true, caps: caps);
    expect(names(r), {
      'get_exams',
      'web_search',
      'search_sources',
      'fetch_url',
      'find_in_page',
      'calculate',
      'describe_numbers',
      'lookup_trace',
    });
    expect(combinedInstructions(r['messages']), isNot(contains('第一周周一是')));
  });
  test('v2 记忆工具新增也先确认，确认前本机数据不变', () async {
    final dir = Directory('build').createTempSync('lang-confirm-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = MemoryStore(
      root: dir,
      keyProvider: () async => List.filled(32, 7),
    );
    final service = MemoryService(store: store);
    const policy = MemoryPolicy(
      builtinEnabled: true,
      activeWorkspaceId: 'w',
      activeSessionId: 's',
    );
    final pending = <PendingMemoryConfirmation>[];
    final reply = await executeMemoryTool(
      service: service,
      policy: policy,
      name: 'update_memory',
      rawArgs: {
        'operations': [
          {
            'op': 'add',
            'category': 'preference',
            'text': '喜欢深色界面',
            'evidence': '喜欢深色界面',
          },
        ],
      },
      userText: '记住，喜欢深色界面',
      sessionId: 's',
      onPendingConfirmation: pending.add,
    );
    expect(jsonDecode(reply)['requires_confirmation'], isTrue);
    expect(await store.load(), isEmpty);
    expect((await service.confirm(pending.single, policy: policy)).ok, isTrue);
    expect((await store.load()).single.text, '喜欢深色界面');
  });
  test('手册组件与登记属性一致，兼容标签保留解析，五个示例可运行', () {
    expect(gugaComponentUses.keys.toSet(), gugaComponentNames);
    expect(gugaComponentNames.difference(handbookProperties.keys.toSet()), {
      'diagram',
      'vector',
      'geometry',
      'function_plot',
      'lookup',
      'graph',
      'line_chart',
      'donut_chart',
    });
    final rows = gugaHandbook
        .split('\n')
        .where((line) => line.contains(' | '))
        .skip(2);
    expect(rows, hasLength(handbookProperties.length));
    for (final entry in handbookProperties.entries) {
      final parts = rows
          .singleWhere((r) => r.startsWith('${entry.key} | '))
          .split(' | ');
      final names = parts[1]
          .split(' ')
          .where((s) => s != '—')
          .expand((s) => (gugaAttributeGroups[s] ?? s).split(' '))
          .toSet();
      expect(names, entry.value);
      expect(gugaComponentProperties[entry.key]!, containsAll(names));
      expect(parts[2], gugaComponentUses[entry.key]);
    }
    stdout.writeln(
      '手册 ${gugaHandbook.runes.length} 字符，估算 ${estimateTokens(gugaHandbook)} token',
    );
    final blocks = RegExp(r'```guga\n([\s\S]*?)\n```').allMatches(gugaHandbook);
    expect(blocks, hasLength(5));
    for (final (i, m) in blocks.indexed) {
      final result = GugaParser().parse(m[1]!).evaluate();
      final controls = result.allNodes.where((n) => n.boundState != null);
      expect(controls.length, i < 3 ? 1 : 0);
      expect(controls.every(result.drivesOutput), isTrue);
    }
  });
  test('v2 直接交付原始围栏，不复核字数、不补图、剥离内部记忆协议', () async {
    final run = AgentRun('s')..start();
    addTearDown(run.finish);
    final reply = AgentReply(run: run, active: () => true, publish: (_) {})
      ..configure(question: '一步步演示');
    addTearDown(reply.close);
    const body = '原文\n```guga\n<box>原位</box>\n```\n结束';
    final answer = Completion()..text = '$body\n```json\n{"memory":[]}\n```';
    reply.update(answer);
    expect(reply.visible, contains(body));
    final result = await reply.finalize(
      answer,
      question: '一步步演示',
      budget: 64000,
      repair: (_) => fail('不应补图'),
    );
    expect(result, body);
  });
}
