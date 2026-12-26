import 'package:guga_schedule/features/ai/memory/memory_evidence.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/context_search.dart';
import 'package:guga_schedule/features/ai/memory/chat_evidence.dart';
import 'package:guga_schedule/features/ai/generative_ui/parser.dart';
import 'package:guga_schedule/features/ai/generative_ui/examples.dart';

import 'package:guga_schedule/features/ai/turn_decision.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';
import 'package:guga_schedule/features/ai/memory/memory_model.dart';
import 'package:guga_schedule/features/ai/memory/memory_filter.dart';
import 'package:guga_schedule/features/ai/memory/memory_protocol.dart';
import 'package:guga_schedule/features/ai/memory/memory_recall.dart';
import 'package:guga_schedule/features/ai/memory/memory_service.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/memory/memory_tools.dart';
import 'package:guga_schedule/features/ai/memory/periodic_review.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/skills.dart';

const endpoint = (
  url: 'https://example.org/v1',
  key: 'test',
  model: 'test',
  effort: null,
);
const fact = '我喜欢用番茄钟学习';
const reply =
    '{"memory_candidates":[{"category":"preference","scope":"workspace","text":"我喜欢用番茄钟学习","confidence":0.9},{"category":"goal","text":"我想去国外读研"}]}';

class _Loopback extends HttpOverrides {}

TurnDecision decide(String text) =>
    TurnDecision.resolve(text: text, scene: const ConversationScene());

Data _finding(String text, int message) => {
  'op': 'add',
  'category': 'preference',
  'scope': 'workspace',
  'text': text,
  'evidence': [
    {'message': message, 'quote': text},
  ],
  'important': false,
  'expires': null,
  'targets': <int>[],
};

void main() {
  late MemoryStore store;
  late ChatSession session;
  late ProviderConsentStore consents;
  MemoryPolicy policy({
    bool incognito = false,
    bool auto = true,
    String workspace = 'A',
    String? sid,
    bool enabled = true,
    String? provider,
  }) => MemoryPolicy(
    builtinEnabled: true,
    memoryEnabled: enabled,
    autoMemory: auto,
    incognito: incognito,
    periodicReviewTurns: 5,
    providerUrl: provider ?? endpoint.url,
    activeSessionId: sid ?? session.id,
    activeWorkspaceId: workspace,
    consents: consents,
  );
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('memory-review-');
    addTearDown(() => dir.delete(recursive: true));
    store = MemoryStore(root: dir, keyProvider: () async => List.filled(32, 4));
    consents = ProviderConsentStore()
      ..record(endpoint.url, ProviderConsentDecision.allowAlways);
    session = ChatSession('A')
      ..messages = [
        {'role': 'user', 'content': '未授权旧消息'},
        for (int i = 0; i < 5; i++) ...[
          {
            'role': 'user',
            'reviewOrigin': 'https://example.org',
            'sentAt': DateTime.now().millisecondsSinceEpoch,
            'content': '第 $i 次。$fact。',
          },
          {'role': 'assistant', 'content': '模型推测'},
        ],
      ];
  });
  Future<MemoryItem> add(
    String text, {
    String workspace = 'A',
    String? sid,
  }) async => (await store.upsert(
    MemoryDraft(
      category: MemoryCategory.preference,
      text: text,
      source: MemorySource.manual,
      scope: sid == null ? MemoryScope.workspace : MemoryScope.session,
      workspaceId: sid == null ? workspace : null,
    ),
    sessionId: sid ?? session.id,
  )).saved!;

  Future<MemoryMutationOutcome> review(
    String user,
    List<String> texts, {
    List<MemoryItem> targets = const [],
    String? quote,
    DateTime? spoken,
    DateTime? saved,
    String? sid,
    MemoryCategory category = MemoryCategory.preference,
  }) async {
    final now = saved ?? DateTime.now();
    return MemoryService(store: store).applyReview(
      snapshot: await store.loadDetailed(now: now),
      policy: policy(sid: sid),
      sources: [
        (index: 2, sentAt: (spoken ?? now).millisecondsSinceEpoch, text: user),
      ],
      targets: targets,
      current: () => true,
      now: now,
      operations: [
        for (final value in texts)
          {
            ..._finding(value, 2),
            'category': category.name,
            if (targets.isNotEmpty) ...{
              'op': 'update',
              'targets': [0],
              'scope': targets.first.scope.name,
            },
            'evidence': [
              {'message': 2, 'quote': quote ?? user},
            ],
          },
      ],
    );
  }

  test('客观校验 独立讲解偏好不因提到课表或家人被当成实时记录', () {
    const text = '为家人讲解课表安排时我习惯使用凸点标识';
    final item = MemoryItem.create(
      category: MemoryCategory.preference,
      text: text,
      source: MemorySource.periodic,
    );
    expect(usableMemory(item), isTrue);
    expect(
      usableMemory(item.copyWith(category: MemoryCategory.event)),
      isFalse,
    );
    expect(usableMemory(item.copyWith(category: MemoryCategory.task)), isFalse);
    expect(usableMemory(item.copyWith(text: '密码是123456')), isFalse);
  });

  test('客观校验 两项独立手写偏好不从正文推断同一替换对象', () {
    final original = consolidateMemory(
      [],
      const MemoryDraft(
        category: MemoryCategory.preference,
        text: '在家时我通常早上八点起床',
        source: MemorySource.manual,
      ),
    ).saved!;
    expect(original.semanticKey, isNull);
    final items = consolidateMemory(
      [original],
      const MemoryDraft(
        category: MemoryCategory.preference,
        text: '住校时我通常早上六点起床',
        source: MemorySource.manual,
      ),
    ).items;
    expect(items, hasLength(2));
  });

  test('记忆范围 工具新增和后台整理都按类别决定缺省范围，显式限定不扩大', () async {
    final service = MemoryService(store: store);
    const personal = '我花生过敏';
    const local = '我在学概率论';
    const limited = '这学期我偏好晨读';
    final tool = await service.applyToolOperations(
      policy: policy(),
      userText: '请记住$personal。$local。$limited。',
      operations: [
        for (final (category, text) in [
          ('profile', personal),
          ('topic', local),
          ('preference', limited),
        ])
          {
            'op': 'add',
            'category': category,
            'text': text,
            'evidence': text,
            if (text == limited) 'scope': 'workspace',
          },
      ],
    );
    expect(tool.savedCount, 3);
    final now = DateTime.now();
    const facts = ['我每晚十点休息', '我在做校园地图项目', '我希望通过法语考试', '我喜欢结对练习'];
    final result = await service.applyReview(
      snapshot: await store.loadDetailed(),
      sources: [
        for (final (i, text) in facts.indexed)
          (index: i, sentAt: now.millisecondsSinceEpoch, text: text),
      ],
      targets: [],
      operations: [
        for (final (i, category) in [
          'routine',
          'project',
          'goal',
          'preference',
        ].indexed)
          _finding(facts[i], i)
            ..['category'] = category
            ..remove('scope'),
      ],
      policy: policy(),
      current: () => true,
      now: now,
    );
    expect(result.savedCount, facts.length);
    final items = await store.load();
    expect(items, hasLength(7));
    for (final item in items) {
      final global = [
        personal,
        facts[0],
        facts[2],
        facts[3],
      ].contains(item.text);
      expect(item.scope, global ? MemoryScope.global : MemoryScope.workspace);
      final other = await service.getById(
        policy: policy(workspace: 'B'),
        id: item.id,
      );
      expect(other?.text, global ? item.text : null, reason: item.text);
    }
  });

  test('记忆类别 工具只列可写类别，目标支持到期日和天数，旧任务事件仍可本机读删', () async {
    final service = MemoryService(store: store);
    final fn = memoryToolsFor(
      policy(),
    ).singleWhere((t) => t['function']['name'] == 'update_memory')['function'];
    final props =
        fn['parameters']['properties']['operations']['items']['properties'];
    expect(props['category']['enum'], [
      'profile',
      'preference',
      'routine',
      'goal',
      'topic',
      'project',
    ]);
    expect(
      fn['description'],
      allOf(
        contains('goal'),
        contains('days'),
        contains('expires'),
        contains('本学期'),
        contains('本对话'),
      ),
    );
    expect(props['expires']['type'], 'string');
    final now = DateTime(2026, 12, 26, 15);
    const fact = '我想在年底前读完这本书';
    Future<MemoryMutationOutcome> goal(Data extra) =>
        service.applyToolOperations(
          policy: policy(),
          userText: fact,
          now: now,
          operations: [
            {
              'op': 'add',
              'category': 'goal',
              'text': fact,
              'evidence': fact,
              ...extra,
            },
          ],
        );
    for (final args in [
      {'expires': '2026-12-25'},
      {'expires': '2026-12-32'},
      {'expires': '2026-12-31', 'days': 1},
    ]) {
      expect((await goal(args)).ok, isFalse);
    }
    final item = (await goal({'expires': '2026-12-31'})).saved.single.item;
    expect(item.expires, DateTime(2027).millisecondsSinceEpoch);
    final updated = await goal({
      'op': 'replace',
      'id': item.id,
      'days': 3,
      'text': '我打算在年底前把书读完',
    });
    expect(
      updated.saved.single.item.expires,
      now.add(const Duration(days: 3)).millisecondsSinceEpoch,
    );
    for (final category in [MemoryCategory.task, MemoryCategory.event]) {
      final old = (await store.upsert(
        MemoryDraft(
          category: category,
          text: '旧${category.title}',
          source: MemorySource.manual,
        ),
        now: now,
      )).saved!;
      expect((await store.getById(old.id, now: now))?.text, old.text);
      expect(
        await service.getById(policy: policy(), id: old.id, now: now),
        isNull,
      );
      final deletion = await service.forget(
        policy: policy(),
        id: old.id,
        now: now,
      );
      expect(
        (await service.confirm(
          deletion.pendingConfirmation!,
          policy: policy(),
          now: now,
        )).ok,
        isTrue,
      );
      expect(await store.getById(old.id, now: now), isNull);
    }
  });

  test('记忆退回 工具按原因指导修正，不泄露原文，用户提示保持不变', () async {
    final service = MemoryService(store: store);
    final now = DateTime.now();
    const op = {
      'op': 'add',
      'category': 'profile',
      'text': fact,
      'evidence': fact,
    };
    Future<void> rejected(List<Data> ops, String reason) async {
      final ui = await service.applyToolOperations(
        policy: policy(),
        operations: ops,
        userText: fact,
        spokenAt: now,
        now: now,
      );
      expect(ui.message, '操作无效、已过期或超出记忆权限');
      expect(ui.pendingConfirmation, isNull);
      final Data reply = jsonDecode(
        await executeMemoryTool(
          service: service,
          policy: policy(),
          name: 'update_memory',
          rawArgs: {'operations': ops},
          userText: fact,
          spokenAt: now,
          now: now,
        ),
      );
      expect(reply['error'], contains(reason));
      expect(reply['error'], isNot(contains(fact)));
      expect(reply['error'], isNot(contains('13800000000')));
    }

    await rejected([
      {...op, 'text': '号码 13800000000'},
    ], '敏感');
    await rejected([
      {...op, 'scope': 'other'},
    ], '范围');
    await rejected([
      {'op': 'remove', 'id': 'missing'},
    ], '编号');
    await rejected(List.filled(17, op), '16');
    await rejected([
      {...op, 'category': 'event'},
    ], 'goal');
    final item = await add(fact);
    await store.remove(item.id, now: now);
    await rejected([op], '删除');
    expect(await store.load(), isEmpty);
  });

  test('工具原话 无标点、中英文和相对日期允许正文独立，缺证据能补', () async {
    final service = MemoryService(store: store);
    final day = DateTime(2026, 6, 20);
    for (final (question, quote, text) in [
      ('请记住我花生过敏', '我花生过敏', '我花生过敏'),
      ('帮我记一下我周三没空', '我周三没空', '周三没有空余时间。'),
      (
        'Please remember I prefer diagrams',
        'I prefer diagrams',
        'I prefer diagrams.',
      ),
      ('帮我记下明天开始读书', '明天开始读书', '从2026年6月21日开始读书。'),
    ]) {
      final op = {'op': 'add', 'category': 'preference', 'text': text};
      Future<Data> call() async => jsonDecode(
        await executeMemoryTool(
          service: service,
          policy: policy(),
          name: 'update_memory',
          rawArgs: {
            'operations': [op],
          },
          userText: question,
          spokenAt: day,
          now: day,
        ),
      );
      expect((await call())['error'], contains('evidence'));
      op['evidence'] = '并不存在';
      expect((await call())['error'], contains('evidence'));
      op['evidence'] = quote;
      expect((await call())['ok'], isTrue);
      final item = (await store.load()).singleWhere((m) => m.text == text);
      expect(item.evidence!.quote, quote);
      expect(item.evidence!.timestamp, day.millisecondsSinceEpoch);
    }
    expect(await store.load(), hasLength(4));
  });

  test('工具原话 有外部资料、关闭自动记忆或超过三条仍要确认', () async {
    final service = MemoryService(store: store);
    for (final (external, auto, count) in [
      (true, true, 1),
      (false, false, 1),
      (false, true, 4),
    ]) {
      final result = await service.applyToolOperations(
        policy: policy(auto: auto),
        external: external,

        operations: [
          for (var i = 0; i < count; i++)
            {
              'op': 'add',
              'category': 'preference',
              'text': '偏好第$i项',
              'evidence': '第$i项',
            },
        ],
        userText: '第0项、第1项、第2项、第3项',
      );
      expect(result.requiresConfirmation, isTrue);
      expect(await store.load(), isEmpty);
      result.pendingConfirmation!.reject();
    }
  });

  test('常驻总览 大量近期记录保留旧重要条目，整条限额并列出溢出目录', () {
    final clock = DateTime.now();
    final all = [
      for (var i = 0; i < 180; i++)
        MemoryItem.create(
          category: i.isEven
              ? MemoryCategory.profile
              : MemoryCategory.preference,
          text: '编号$i 记录${'复习材料' * 10}',
          source: MemorySource.periodic,
          now: clock.subtract(Duration(days: i)),
          important: i == 179,
          pinned: i == 178,
        ),
    ];
    final result = recallMemoriesHierarchical(
      all,
      skill: AiSkill.free,
      query: '聊聊',
      maxTokens: 1000,
    );
    expect(result.section, contains(all.last.text));
    expect(result.section, contains(all[178].text));
    expect(result.section, contains(all[0].text));
    expect(result.all.length, greaterThan(6));
    expect(result.overflow, isTrue);
    expect(result.section, contains('list_memory_paths'));
    for (final c in [MemoryCategory.profile, MemoryCategory.preference]) {
      expect(
        result.section,
        contains(
          '${c.title} ${90 - result.all.where((m) => m.category == c).length}',
        ),
      );
    }
    expect(estimateTokens(result.section), lessThanOrEqualTo(1000));
    expect(estimateTokens(result.section), greaterThan(800));
  });

  test('补审原话 各类本机操作均不排除用户证据，拦下待确认和未完成回合', () async {
    session.messages.clear();
    for (final name in [
      'get_schedule',
      'get_exams',
      'find_free_time',
      'calculate',
      'change_schedule',
      'save_study_plan',
    ]) {
      session.record('user', '本人首选$name')['reviewOrigin'] =
          'https://example.org';
      session.record('assistant', '保密结果$name')['toolNames'] = [name];
    }
    for (final flag in ['pendingMemory', 'failed', 'stopped']) {
      session.record('user', '未交付问题$flag')['reviewOrigin'] =
          'https://example.org';
      session.record('assistant', '保密结果$flag')[flag] = true;
    }
    for (final fields in [
      {'status': pendingOperationStatus},
      {'error': '旧版失败记录'},
    ]) {
      session.record('user', '未交付问题${fields.keys.single}')['reviewOrigin'] =
          'https://example.org';
      session.record('assistant', '保密结果').addAll(fields);
    }
    late String sent;
    final result =
        await PeriodicMemoryReviewer(
          store: store,
          askModel: (_, _, prompt) async {
            sent = prompt;
            return '[]';
          },
        ).runIfDue(
          session: session,
          endpoint: endpoint,
          policy: policy(),
          currentPolicy: () => policy(),
        );
    expect(result.executed, isTrue);
    expect('本人首选'.allMatches(sent), hasLength(6));
    expect(sent, isNot(contains('保密结果')));
    expect(sent, isNot(contains('未交付问题')));
  });
  test('补审队列 独立请求和时间上限，费用仍受本轮剩余限额约束', () {
    const user = TaskLimits(cost: 0.01, inputPrice: 1, outputPrice: 2);
    expect(
      PeriodicMemoryReviewer.smallBudget(user, spentMicros: 10000),
      isNull,
    );
    final limits = PeriodicMemoryReviewer.smallBudget(user, spentMicros: 9000)!;
    expect(limits.remainingModels, 1);
    expect(limits.deadline, const Duration(seconds: 60));
    expect(limits.allocation(200, 4096), 400);
    limits.model(input: 200, output: 400);
    expect(limits.remainingModels, 0);
    expect(
      () => limits.model(input: 1, output: 1),
      throwsA(isA<AiEndpointException>()),
    );
    limits.cancel();
  });
  test('补审队列 不读取旧轮数开关，有一条合格发言就触发', () {
    session.messages.removeRange(3, session.messages.length);
    for (final n in [0, 5, 20]) {
      final p = MemoryPolicy(
        builtinEnabled: true,
        autoMemory: true,
        periodicReviewTurns: n,
        providerUrl: endpoint.url,
        activeSessionId: session.id,
        activeWorkspaceId: 'A',
        consents: consents,
      );
      expect(
        PeriodicMemoryReviewer(store: store).shouldTrigger(session, p),
        isTrue,
        reason: '$n',
      );
    }
  });

  test('补审 旧值可改回，整理撤销配对不视为用户删除', () async {
    session.messages.clear();
    final clock = DateTime(2026, 1, 1);
    for (var i = 0; i < 3; i++) {
      final text = i == 1 ? '我每天七点起床' : '我每天八点起床';
      final now = clock.add(Duration(days: i));
      final index = session.messages.length;
      for (var n = 0; n < 5; n++) {
        session.record('user', n == 0 ? text : '下一题')
          ..['reviewOrigin'] = 'https://example.org'
          ..['sentAt'] = now.millisecondsSinceEpoch;
        session.record('assistant', '好');
      }
      final result =
          await PeriodicMemoryReviewer(
            store: store,
            askModel: (_, _, _) async => jsonEncode([
              {
                ..._finding(text, index),
                if (i > 0) ...{
                  'op': 'update',
                  'targets': [0],
                },
              },
            ]),
          ).runIfDue(
            session: session,
            endpoint: endpoint,
            policy: policy(),
            currentPolicy: () => policy(),
            now: now,
          );
      expect(result.savedCount, 1);
      final state = await store.loadDetailed(now: now);
      expect(state.items.single.text, text);
      expect(state.items.single.revision, i + 1);
      expect(state.tombstones.every((t) => t.review), isTrue);
    }
  });
  test('补审 删除前和同一时刻的证据不得复活，之后重说才可记', () async {
    final item = await add(fact);
    final removed = DateTime.now().add(const Duration(seconds: 2));
    await store.remove(item.id, now: removed);
    session.messages[3]['sentAt'] = removed.millisecondsSinceEpoch;
    session.messages[5]['sentAt'] = removed.millisecondsSinceEpoch + 1;
    late String sent;
    final result =
        await PeriodicMemoryReviewer(
          store: store,
          askModel: (_, _, material) async {
            sent = material;
            return jsonEncode([
              for (final index in [1, 3, 5]) _finding(fact, index),
            ]);
          },
        ).runIfDue(
          session: session,
          endpoint: endpoint,
          policy: policy(),
          currentPolicy: () => policy(),
          now: removed.add(const Duration(days: 1)),
        );
    expect(sent, isNot(contains('第 0 次')));
    expect(sent, isNot(contains('第 1 次')));
    expect(result.changes.single.item.evidence!.messageId, 'm5');
  });
  test('补审 外部资料轮只交本人输入，网页、附件和这些回答不能作上下文或证据', () async {
    for (final (i, flag) in [
      'webQuery',
      'externalTool',
      'hasImages',
      'hasAttachments',
    ].indexed) {
      final q = session.messages[1 + 2 * i], a = session.messages[2 + 2 * i];
      final typed = '我的习惯是第${i + 1}种';
      q.addAll({
        flag: true,
        'content': typed + (i == 3 ? '\n[文件]私密附文' : ''),
        'reviewTextLength': typed.length,
      });
      a.addAll({
        'content': '私密回答$i',
        if (i == 0)
          'webSources': [
            {'title': '私密网页'},
          ],
        if (i == 1) 'externalTool': true,
        if (i > 1) 'excludeFromReview': true,
      });
    }
    late String sent;
    final result =
        await PeriodicMemoryReviewer(
          store: store,
          askModel: (_, _, material) async {
            sent = material;
            return jsonEncode([
              for (var i = 0; i < 4; i++)
                _finding('我的习惯是第${i + 1}种', 1 + 2 * i),
              _finding('私密附文', 7),
              _finding('私密回答1', 4),
            ]);
          },
        ).runIfDue(
          session: session,
          endpoint: endpoint,
          policy: policy(),
          currentPolicy: () => policy(),
        );
    expect(result.savedCount, 4);
    expect(sent, isNot(contains('私密')));
  });
  test('补审 只接受唯一数组或单独围栏包裹的数组', () async {
    for (final (body, ok) in [
      ('[] []', false),
      ('~~~json\n[]\n~~~\n[]', false),
      ('说明 []', false),
      ('  ```json\r\n [] \r\n```  ', true),
      ('\n```\n[]\n```', true),
    ]) {
      session.reviewedMessages = 0;
      final result =
          await PeriodicMemoryReviewer(
            store: store,
            askModel: (_, _, _) async => body,
          ).runIfDue(
            session: session,
            endpoint: endpoint,
            policy: policy(),
            currentPolicy: () => policy(),
          );
      expect(result.executed, ok, reason: body);
    }
  });
  for (final truncated in [false, true]) {
    test('补审 低强度独立上限，截断不可入库 $truncated', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final bodies = <Data>[];
      server.listen((req) async {
        bodies.add(jsonDecode(await utf8.decoder.bind(req).join()));
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode({
            'choices': [
              {
                'finish_reason': truncated ? 'length' : 'stop',
                'message': {
                  'content': jsonEncode([_finding(fact, 1)]),
                },
              },
            ],
            'usage': {'prompt_tokens': 385, 'completion_tokens': 147},
          }),
        );
        await req.response.close();
      });
      final url = 'http://127.0.0.1:${server.port}';
      final ep = (url: url, key: '', model: 'test', effort: 'high');
      consents.record(url, ProviderConsentDecision.allowAlways);
      final p = policy(provider: url);
      for (final m in session.messages.where(
        (m) => m.containsKey('reviewOrigin'),
      )) {
        m['reviewOrigin'] = p.providerOrigin;
      }
      final result = await HttpOverrides.runWithHttpOverrides(
        () => PeriodicMemoryReviewer(store: store).runIfDue(
          session: session,
          endpoint: ep,
          adapter: ModelAdapter(ep),
          policy: p,
          currentPolicy: () => p,
        ),
        _Loopback(),
      );
      expect(result.executed, !truncated);
      expect(bodies.single['reasoning_effort'], 'low');
      expect(bodies.single['max_tokens'], greaterThan(1024));
      expect(result.usage['outputTokens'], 147);
      expect(session.reviewedMessages, truncated ? 0 : session.messages.length);
      expect(await store.load(), hasLength(truncated ? 0 : 1));
    });
  }
  test('整理反例 编号、引文、助手、工具与条件逐项核验，有效条目仍可提交', () async {
    session.messages.clear();
    const said = '画受力图时我希望标方向。';
    const question = '平时我喜欢分步练习。';
    const hint = '是指用箭头吗？';
    const toolText = '空档结果仅作本轮参考';
    void pair(String input, String answer) {
      session.record('user', input)['reviewOrigin'] = 'https://example.org';
      session.record('assistant', answer);
    }

    pair(said, hint);
    pair(question, toolText);
    session.messages.last['toolNames'] = ['find_free_time'];
    pair('知道了', '收到。');
    Data proposed(String text, int index, String quote) =>
        _finding(text, index)
          ..['evidence'] = [
            {'message': index, 'quote': quote},
          ];
    final reviewer = PeriodicMemoryReviewer(
      store: store,
      askModel: (_, _, prompt) async {
        expect(prompt, contains(hint));
        expect(prompt, isNot(contains(toolText)));
        return jsonEncode([
          proposed('编号不存在', 90, said),
          proposed('原文不符', 0, question),
          proposed('助手编号', 1, hint),
          proposed('助手话冒充本人', 2, hint),
          proposed('工具编号', 3, toolText),
          proposed('工具内容冒充本人', 4, toolText),
          proposed('证据内无条件', 0, '我希望标方向')..['condition'] = '画受力图',
          proposed('平时喜欢分步练习。', 2, question),
        ]);
      },
    );
    final result = await reviewer.runIfDue(
      session: session,
      endpoint: endpoint,
      policy: policy(),
      currentPolicy: () => policy(),
    );
    expect(result.executed, isTrue);
    expect(result.addedCount, 1);
    expect(result.skippedCount, 7);
    final only = (await store.load()).single;
    expect(only.text, '平时喜欢分步练习。');
    expect(only.evidence!.messageId, 'm2');
    expect(only.evidence!.quote, question);
  });

  test('后台整理按消息编号取原文，语义交给模型，证据和隐私由本机核验', () async {
    const good = '如果需要我辨识图表，请不要只靠红绿区分';
    const protected = [
      '银行卡 4111 1111 1111 1111',
      '学号 77889955',
      '我有密码 abcdefgh',
      '号码 13800000000',
      '住址：广东省广州市天河区花园路三号',
    ];
    session.messages.clear();
    void pair(String text, [Data flags = const {}]) {
      session.record('user', text)
        ..['reviewOrigin'] = 'https://example.org'
        ..addAll(flags);
      session.record('assistant', '只能当回复');
    }

    pair('画图时，$good。');
    pair('我想换个学习环境');
    for (final s in protected) {
      pair(s);
    }
    for (final flag in [
      'fromCard',
      'hasImages',
      'hasAttachments',
      'forwarded',
      'story',
      'excludeFromReview',
    ]) {
      pair('不许转发$flag', {flag: true});
    }
    late String material;
    final review =
        await PeriodicMemoryReviewer(
          store: store,
          askModel: (_, _, prompt) async {
            material = prompt;
            return jsonEncode([
              _finding('我想换个学习环境', 0),
              _finding('只能当回复', 1),
              _finding('需要我只靠红绿区分', 0),
              _finding('没有出处', 200),
              _finding('我想换个学习环境', 2)..remove('evidence'),
              _finding('我想换个学习环境', 2)..['expires'] = '2001-01-01',
              _finding('我想换个学习环境', 2)..['category'] = 'task',
              _finding(good, 0)..['important'] = true,
            ]);
          },
        ).runIfDue(
          session: session,
          endpoint: endpoint,
          policy: policy(),
          currentPolicy: () => policy(),
        );
    expect(review.executed, isTrue);
    expect(material, contains(good));
    expect(material, contains('只能当回复'));
    for (final hidden in [...protected, '不许转发']) {
      expect(material, isNot(contains(hidden)));
    }
    final item = (await store.load()).single;
    expect(item.text, good);
    expect(item.toJson()['important'], true);
    expect(item.evidence?.quote, good);
    expect(item.evidence?.messageId, 'm0');
    expect(item.evidence?.timestamp, session.messages.first['sentAt']);
    expect(item.evidence?.sessionId, session.id);
    expect(session.reviewedMessages, session.messages.length);
  });

  test('后台整理只合并本包的同范围未锁条目，可撤销全部来源', () async {
    final earlier = DateTime.now().subtract(const Duration(days: 2));
    for (final (i, text) in ['我偏好草稿纸', '我习惯单页记笔记', '我习惯先看图'].indexed) {
      await store.updateItem(
        MemoryItem.create(
          category: MemoryCategory.preference,
          scope: MemoryScope.workspace,
          workspaceId: 'A',
          source: MemorySource.auto,
          text: text,
          locked: i == 2,
          now: earlier,
          evidence: MemoryEvidence(
            quote: text,
            sessionId: 'old',
            messageId: 'm$i',
            timestamp: earlier.millisecondsSinceEpoch,
          ),
        ),
        now: earlier,
      );
    }
    final before = await store.load();
    final result =
        await PeriodicMemoryReviewer(
          store: store,
          askModel: (_, _, prompt) async {
            final entries = jsonDecode(prompt.split('已有=').last) as List;
            int at(int i) =>
                entries.indexWhere((row) => row.contains(before[i].text));
            expect(at(2), greaterThanOrEqualTo(0));
            return jsonEncode([
              _finding(fact, 1)
                ..['op'] = 'update'
                ..['targets'] = [at(2)],
              _finding(fact, 1)
                ..['op'] = 'merge'
                ..['targets'] = [at(0), 15],
              _finding(fact, 1)
                ..['op'] = 'merge'
                ..['targets'] = [at(0), at(1)]
                ..['scope'] = 'global',
              _finding(fact, 1)
                ..['op'] = 'merge'
                ..['targets'] = [at(0), at(1)],
            ]);
          },
        ).runIfDue(
          session: session,
          endpoint: endpoint,
          policy: policy(),
          currentPolicy: () => policy(),
        );
    expect(result.savedCount, 1);
    final saved = result.changes.single;
    expect(saved.item.id, before.first.id);
    final rebuilt = await store.getById(saved.item.id);
    expect(
      jsonEncode(rebuilt!.evidence!.toJson()),
      contains(before.first.text),
    );
    expect(jsonEncode(rebuilt.evidence!.toJson()), contains(before[1].text));
    expect(saved.item.history.single.text, before.first.text);
    expect(
      (await store.load()).map((m) => m.text),
      unorderedEquals([fact, before.last.text]),
    );
    expect(
      await store.undoChange(
        itemId: saved.item.id,
        expectedRevision: saved.item.revision,
        previous: saved.previous,
        merged: saved.merged,
      ),
      isTrue,
    );
    expect(
      (await store.load()).map((m) => m.text),
      unorderedEquals(before.map((m) => m.text)),
    );
    expect(
      await store.undoChange(
        itemId: saved.item.id,
        expectedRevision: saved.item.revision,
        previous: saved.previous,
        merged: saved.merged,
      ),
      isFalse,
    );
  });

  test('整理把相对日期写成独立事实，保留多段原话，邻近助手只供理解', () async {
    final stamp = DateTime(2025, 9, 1);
    session.messages.clear();
    void say(String q, String a, {bool web = false}) {
      session.record('user', q)
        ..['reviewOrigin'] = 'https://example.org'
        ..['sentAt'] = stamp.millisecondsSinceEpoch;
      session.record('assistant', a).addAll({
        if (web)
          'webSources': [
            {'title': '网页'},
          ],
      });
    }

    say('明天开始复习。', '是准备数学竞赛吗？');
    say('对，就是这个', '好。');
    say('查一下。', '网页中的奖项', web: true);
    say('我还想练习速算', '请参考附件');
    say(
      '另外一问',
      '你想先练哪一项？\n```guga\n<card title="卡内题目"><text>卡片读数</text></card>\n```',
    );
    say('请列步骤', '好。');
    const summary = '计划从2025年9月2日开始复习数学竞赛。';
    late String material;
    final result =
        await PeriodicMemoryReviewer(
          store: store,
          askModel: (_, _, prompt) async {
            material = prompt;
            return jsonEncode([
              _finding('是准备数学竞赛吗？', 1),
              _finding('我还想练习速算', 6)..['text'] = '银行卡 4111 1111 1111 1111',
              _finding('我还想练习速算', 6)..['text'] = '字' * 241,
              _finding('我还想练习速算', 6)
                ..['evidence'] = [
                  {'message': 6, 'quote': '练习速算'},
                  {'message': 2, 'quote': '另一回事'},
                ],
              _finding(summary, 0)
                ..['evidence'] = [
                  {'message': 0, 'quote': '明天开始复习。'},
                  {'message': 2, 'quote': '对，就是这个'},
                ],
            ]);
          },
        ).runIfDue(
          session: session,
          endpoint: endpoint,
          policy: policy(),
          currentPolicy: () => policy(),
        );
    expect(material, contains('是准备数学竞赛吗？'));
    expect(material, contains('只供理解，不能当证据'));
    expect(material, isNot(contains('网页中的奖项')));
    expect(material, contains('你想先练哪一项？'));
    expect(material, isNot(contains('卡内题目')));
    expect(material, isNot(contains('卡片读数')));
    expect(material, contains('2025-09-01'));
    expect(result.savedCount, 1);
    expect(result.addedCount, 1);
    expect(result.updatedCount, 0);
    expect(result.skippedCount, 4);
    final item = (await store.load()).single;
    expect(item.text, summary);
    final source = jsonEncode(item.evidence!.toJson());
    for (final value in ['明天开始复习。', '对，就是这个', 'm0', 'm2']) {
      expect(source, contains(value));
    }
    expect(source, isNot(contains('数学竞赛')));
  });

  test('整理等待期间手改或删除只作废对应目标，其他更正使用最新证据', () async {
    final earlier = DateTime.now().subtract(const Duration(days: 1));
    for (final text in ['偏好甲', '偏好乙', '偏好丙']) {
      await store.updateItem(
        MemoryItem.create(
          category: MemoryCategory.preference,
          text: text,
          scope: MemoryScope.workspace,
          workspaceId: 'A',
          source: MemorySource.auto,
          now: earlier,
        ),
        now: earlier,
      );
    }
    final before = await store.load();
    for (var i = 0; i < 5; i++) {
      session.messages[1 + 2 * i]['sentAt'] = earlier
          .add(Duration(hours: i + 1))
          .millisecondsSinceEpoch;
    }
    final result =
        await PeriodicMemoryReviewer(
          store: store,
          askModel: (_, _, prompt) async {
            final entries = jsonDecode(prompt.split('已有=').last) as List;
            int at(int i) =>
                entries.indexWhere((row) => row.contains(before[i].text));
            await store.updateItem(before[0].copyWith(text: '用户写的甲'));
            await store.remove(before[1].id);
            return jsonEncode([
              for (final i in [0, 1, 2, 3])
                _finding('第 $i 次。$fact。', 1 + i * 2)
                  ..['text'] = '新说法$i'
                  ..['op'] = 'update'
                  ..['targets'] = [at(i == 3 ? 2 : i)],
            ]);
          },
        ).runIfDue(
          session: session,
          endpoint: endpoint,
          policy: policy(),
          currentPolicy: () => policy(),
        );
    expect(result.savedCount, 1);
    expect(result.changes.single.item.history.single.text, '偏好丙');
    expect(
      (await store.load()).map((m) => m.text),
      unorderedEquals(['用户写的甲', '新说法3']),
    );
  });

  test('后台整理遇到损坏回复保留进度，显式不变才推进', () async {
    for (final bad in ['{', '{}', '[{"op":"drop"}]', '正文']) {
      final review =
          await PeriodicMemoryReviewer(
            store: store,
            askModel: (_, _, _) async => bad,
          ).runIfDue(
            session: session,
            endpoint: endpoint,
            policy: policy(),
            currentPolicy: () => policy(),
          );
      expect(review.executed, isFalse);
      expect(session.reviewedMessages, 0);
    }
    var sent = 0;
    final reviewer = PeriodicMemoryReviewer(
      store: store,
      askModel: (_, _, _) async {
        sent++;
        return '[]';
      },
    );
    for (var i = 0; i < 2; i++) {
      final review = await reviewer.runIfDue(
        session: session,
        endpoint: endpoint,
        policy: policy(),
        currentPolicy: () => policy(),
      );
      expect(review.executed, i == 0);
    }
    expect(sent, 1);
    expect(session.reviewedMessages, session.messages.length);
  });

  test('周期整理只发送当前范围内相关信息，完整提示限额，拒绝无证据事实', () async {
    await add('番茄钟学习当前课表');
    await add('番茄钟学习外部课表', workspace: 'B');
    await add('番茄钟学习历史会话', sid: 'other');
    String? sent;
    final reviewer = PeriodicMemoryReviewer(
      store: store,
      maxPromptTokens: 420,
      askModel: (_, _, prompt) async {
        sent = prompt;
        return jsonEncode([_finding(fact, 1), _finding('我想去国外读研', 1)]);
      },
    );
    final result = await reviewer.runIfDue(
      session: session,
      endpoint: endpoint,
      policy: policy(),
      currentPolicy: () => policy(),
    );
    expect(result.executed, isTrue);
    expect(estimateTokens(sent!), lessThanOrEqualTo(420));
    expect(sent, contains('当前课表'));
    for (final hidden in ['外部课表', '历史会话', '模型推测', '未授权旧消息']) {
      expect(sent, isNot(contains(hidden)));
    }
    expect(result.savedCount, 1);
    expect(
      (await store.load()).where((e) => e.evidence?.quote == fact),
      hasLength(1),
    );
    expect(session.reviewedMessages, session.messages.length);
  });
  test('权限、课表、会话、接口变化及主动取消均丢弃在途结果', () async {
    for (final updated in [
      policy(incognito: true),
      policy(enabled: false),
      policy(workspace: 'B'),
      policy(sid: 'other'),
      policy(provider: 'https://other.org'),
      null,
    ]) {
      var live = policy();
      late PeriodicMemoryReviewer reviewer;
      reviewer = PeriodicMemoryReviewer(
        store: store,
        askModel: (_, _, _) async {
          if (updated == null) {
            reviewer.cancel();
          } else {
            live = updated;
          }
          return jsonEncode([_finding(fact, 1), _finding('我想去国外读研', 1)]);
        },
      );
      final result = await reviewer.runIfDue(
        session: session,
        endpoint: endpoint,
        policy: policy(),
        currentPolicy: () => live,
      );
      expect(result.executed, isFalse);
      expect(session.reviewedMessages, 0);
      expect(await store.load(), isEmpty);
    }
  });
  test('仅一次授权允许本轮读取，禁止额外整理，清除后重新询问', () {
    consents.revokeAll();
    consents.record(endpoint.url, ProviderConsentDecision.allowOnce);
    final p = policy();
    expect(p.evaluate(MemoryOperation.autoRecall).isAllowed, isTrue);
    expect(p.evaluate(MemoryOperation.periodicReview).isAllowed, isFalse);
    consents.clearOnce();
    expect(
      p.evaluate(MemoryOperation.activeSearch).requiresProviderConsent,
      isTrue,
    );
  });
  test('显式授权只覆盖用户本轮要求保存的事实，其他提案和替换目标没有写权限', () async {
    const q = '请记住，我习惯每周六早上练琴。';
    const valid = '我习惯每周六早上练琴';
    const wrong = '我习惯每周日晚上跑步';
    const old =
        '{"memory":[{"category":"routine","text":"我习惯每周六早上练琴","replaces":"我目前住在南山","value":"未授权附带数据"}]}';
    expect(withoutMemoryPayload(old), isEmpty);
    expect(await store.load(), isEmpty);
    final service = MemoryService(store: store);
    final add = {
      'op': 'add',
      'category': 'routine',
      'text': valid,
      'evidence': valid,
    };
    for (final op in [
      {...add, 'text': wrong, 'evidence': wrong},
      {...add, 'text': '每周六早上不练琴', 'evidence': '每周六早上不练琴'},
      {...add, 'days': 90, 'path': 'personal/extra'},
    ]) {
      final result = await service.applyToolOperations(
        policy: policy(),
        operations: [add, op],
        userText: q,
        sessionId: session.id,
      );
      expect(result.ok, isFalse);
      expect(result.pendingConfirmation, isNull);
      expect(await store.load(), isEmpty);
    }
    final granted = await service.applyToolOperations(
      policy: policy(),
      operations: [add],
      external: true,
      userText: q,
      sessionId: session.id,
    );
    expect(granted.requiresConfirmation, isTrue);
    expect(
      (await service.confirm(
        granted.pendingConfirmation!,
        policy: policy(),
      )).ok,
      isTrue,
    );
    expect((await store.load()).single.text, valid);
  });

  test('展示给用户的会话限定不能被模型扩成全局记忆', () async {
    const local = '只在这次对话里';
    const action = {
      'op': 'add',
      'category': 'preference',
      'scope': 'global',
      'text': fact,
    };
    const q = '请记住，$local，$fact。';
    expect(
      withoutMemoryPayload(
        jsonEncode({
          'memory': [action],
        }),
      ),
      isEmpty,
    );
    final result = await MemoryService(
      store: store,
    ).applyToolOperations(policy: policy(), operations: [action], userText: q);
    expect(result.pendingConfirmation, isNull);
    expect(result.message, contains('evidence'));
    expect(await store.load(), isEmpty);
  });

  test('自动记忆、手动协议和失败恢复使用本地证据', () {
    const manual = '{"memory":[{"category":"preference","text":"我喜欢用番茄钟学习"}]}';
    for (final input in ['你好', '别记住这个', '我想知道你记住了吗？', '他说请记住这个', '请记住$fact']) {
      expect(
        withoutMemoryPayload('$input\n$manual'),
        isNot(contains('{"memory"')),
      );
    }
    expect(
      parseMemoryPayloads(manual, allowAuto: false).manual.single.text,
      fact,
    );
    const partial = '已回答\n\x60\x60\x60json\n{"memory":[{"text":"私密';
    session.messages.add({
      'role': 'assistant',
      'failed': true,
      'content': partial,
      'reasoning': manual,
    });
    session.sanitize(stripInternalProtocol: withoutMemoryPayload);
    expect(session.messages.last['content'], '已回答');
    expect(session.messages.last['reasoning'], isEmpty);
    expect(stripStreamingMemoryProtocol(partial), '已回答');
  });
  test('确认变更仅生效一次，拒绝、超时、跨作用域及版本冲突均失败', () async {
    final a = await add('喜欢高等数学');
    final b = await add('英语阅读训练', workspace: 'B');
    final service = MemoryService(store: store);
    final bad = await service.applyToolOperations(
      policy: policy(),
      operations: [
        {
          'op': 'merge',
          'ids': [a.id, b.id],
          'text': '合并测试',
        },
      ],
    );
    expect(bad.ok, isFalse);
    expect(bad.pendingConfirmation, isNull);
    Future<PendingMemoryConfirmation> propose() async =>
        (await service.forget(policy: policy(), id: a.id)).pendingConfirmation!;
    final rejected = await propose()
      ..reject();
    expect((await service.confirm(rejected, policy: policy())).ok, isFalse);
    final expired = await propose();
    expect(
      (await service.confirm(
        expired,
        policy: policy(),
        now: expired.expires,
      )).ok,
      isFalse,
    );
    final stale = await propose();
    await store.updateItem(a.copyWith(text: '更喜欢微积分', locked: true));
    expect((await service.confirm(stale, policy: policy())).ok, isFalse);
    final allowed = await propose();
    expect((await service.confirm(allowed, policy: policy())).ok, isTrue);
    expect((await service.confirm(allowed, policy: policy())).ok, isFalse);
    expect((await store.load()).single.id, b.id);
  });
  test('工具共享结果预算，按会话隔离相同内容', () async {
    final item = await add(fact, sid: session.id);
    final other = await add(fact, sid: 'other');
    expect(other.id, isNot(item.id));
    final quota = MemoryToolBudget();
    final service = MemoryService(store: store);
    Future<Data> read(String id) async => jsonDecode(
      await executeMemoryTool(
        service: service,
        policy: policy(),
        name: 'get_memory',
        rawArgs: {'id': id},
        budget: quota,
      ),
    );
    expect((await read(other.id))['found'], isFalse);
    expect((await read(item.id))['found'], isTrue);
    for (int i = 0; i < 11; i++) {
      await read(item.id);
    }
    expect((await read(item.id))['error'], isNotNull);
  });
  test('60 轮合成评测覆盖提取、连续召回、偏好纠正、跨课表隔离与遗忘', () async {
    var positives = 0;
    for (int i = 0; i < 60; i++) {
      final text = [
        fact,
        '如果$fact',
        '我不喜欢用番茄钟学习',
        '他说$fact',
        '请问今天的安排？',
      ][i % 5];
      final input = '练习第 $i 轮。$text';
      // 每五轮的脚本中一条提议，其他四轮明确返回空数组。
      final proposed = i % 5 == 0 ? [fact] : <String>[];
      final result = await review(
        input,
        proposed,
        quote: fact,
        sid: 's0',
        spoken: DateTime(2025, 1, 1).add(Duration(minutes: i)),
      );
      positives += proposed.length;
      expect(result.savedCount, i == 0 ? 1 : 0);
      if (i == 0) expect(result.saved.single.item.evidence?.quote, fact);
      if (i == 20) {
        await store.upsert(
          MemoryDraft(
            category: MemoryCategory.preference,
            scope: MemoryScope.workspace,
            workspaceId: 'A',
            text: '我改用思维导图学习',
            replaces: (await store.load()).single.id,
            source: MemorySource.explicit,
          ),
          sessionId: 's2',
        );
      }
      if (i == 40) {
        final item = (await store.load()).single;
        await store.remove(item.id);
        final replay = await store.upsert(
          MemoryDraft(
            category: item.category,
            text: item.text,
            scope: item.scope,
            workspaceId: item.workspaceId,
            source: MemorySource.periodic,
            evidence: MemoryEvidence(quote: item.text, timestamp: 1),
          ),
        );
        expect(replay.blockedByTombstone, isTrue);
      }
      final recalled = recallMemoriesHierarchical(
        await store.load(),
        skill: AiSkill.free,
        query: '学习',
        workspaceId: i.isOdd ? 'B' : 'A',
        sessionId: 's${i ~/ 8}',
      ).all;
      if (i.isOdd || i >= 40) {
        expect(recalled, isEmpty);
      } else {
        expect(recalled.single.text, i < 20 ? fact : '我改用思维导图学习');
      }
    }
    expect(positives, 12);
  });

  if (aiBuiltinEnabled) {
    test('本机 HTTP 多轮 SSE 串联记忆工具、结构化组件和兼容 JSON 提案', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final client = HttpOverrides.runWithHttpOverrides(
        HttpClient.new,
        _Loopback(),
      );
      addTearDown(() async {
        client.close(force: true);
        await server.close(force: true);
      });
      final url = 'http://127.0.0.1:${server.port}';
      consents.record(url, ProviderConsentDecision.allowOnce);
      await add('番茄钟学习当前课表');
      await add('番茄钟学习别的课表', workspace: 'B');
      final requests = <Data>[];
      server.listen((req) async {
        requests.add(jsonDecode(await utf8.decoder.bind(req).join()));
        req.response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        void event(Data delta) {
          final body = jsonEncode({
            'choices': [
              {'delta': delta},
            ],
          });
          req.response.write('data: $body\n\n');
        }

        if (requests.length == 1) {
          event({
            'tool_calls': [
              {
                'index': 0,
                'id': 'one',
                'function': {
                  'name': 'search_context',
                  'arguments': '{"query":"番茄钟"}',
                },
              },
            ],
          });
        } else {
          for (final line in gugaUiExampleExamPriority.trim().split('\n')) {
            event({'content': '$line\n'});
          }
          event({'content': '\x60\x60\x60json\n$reply\n\x60\x60\x60'});
        }
        req.response.write('data: [DONE]\n\n');
        await req.response.close();
      });
      var output = '';
      final access = policy(provider: url);
      final service = MemoryService(store: store);
      await runAgent(
        client,
        (url: url, key: 'test', model: 'loopback', effort: null),
        LocalTerm('local', 'A', '模拟课表', '春季', schoolToday()),
        [
          {'role': 'user', 'content': fact},
        ],
        userText: fact,
        memoryPolicy: access,
        memoryService: service,
        contextSearch: ContextSearch(
          policy: access,
          live: () => access,
          service: service,
          session: session,
          archive: null,
          credentials: const {},
          evidence: const ChatEvidence(),
          decision: decide(''),
          onFigure: (_) => fail('未开放图解'),
        ),
        sessionId: session.id,
        update: (value) => output = value.text,
        onTool: (_) {},
        budget: 32000,
      );
      expect(requests, hasLength(2));
      final toolOutput = requests.last['messages'].last['content'] as String;
      expect(toolOutput, contains('当前课表'));
      expect(toolOutput, isNot(contains('别的课表')));
      expect(parseGugaUiJsonl(withoutMemoryPayload(output)).isComplete, isTrue);
      expect(
        parseMemoryPayloads(output, allowAuto: true).auto.first.text,
        fact,
      );
      expect((await store.load()).any((m) => m.text == fact), isFalse);
    });
  }

  test('模型负责归属，未提出写入时不从措辞或旧协议补记', () async {
    for (final input in ['同学说$fact。', '不要记，$fact。', '$fact吗？']) {
      expect((await review(input, [])).savedCount, 0);
    }
    expect(await store.load(), isEmpty);
    final result = await review('今天很忙。$fact！', ['喜欢用番茄钟学习'], quote: fact);
    expect(result.saved.single.item.evidence?.quote, fact);
  });

  test('独立的作息和考研目标使用同一原句的不同证据，捏造的时间不通过', () async {
    const line = '我每天晚上 11 点半前必须睡觉，准备明年考研计算机专业。';
    for (final wrong in [
      '每天 23:00 前入睡',
      '每天 23:30 后入睡',
      '准备明年考研金融专业',
      '准备 2027 年考研',
    ]) {
      expect((await review(line, [wrong], quote: wrong)).savedCount, 0);
    }
    final saved = await review(
      line,
      ['每天 23:30 前必须入睡'],
      quote: '我每天晚上 11 点半前必须睡觉',
      category: MemoryCategory.routine,
    );
    expect(saved.saved.single.item.evidence?.quote, '我每天晚上 11 点半前必须睡觉');
    expect(
      (await review(
        line,
        ['准备 2027 年考研计算机专业'],
        quote: '准备明年考研计算机专业',
        category: MemoryCategory.goal,
      )).savedCount,
      1,
    );
  });

  test('一条纠正提及两个旧偏好时只更新编号指定的刷题语言', () async {
    const a = '用户仅在做数据分析时使用 Python。', b = '用户平时刷算法题基本使用 C++。';
    final prior = (await review('我平时刷算法题用 C++，只有做数据分析时才用 Python。', [
      a,
      b,
    ])).saved;
    final target = prior.singleWhere((m) => m.item.text == b).item;
    final result = await review(
      '我刷算法题现在改用 Python 了，不再用 C++。',
      ['刷算法题改用 Python'],
      targets: [target],
    );
    expect(result.saved.single.item.id, target.id);
    expect(result.saved.single.item.history.single.text, b);
    final after = await store.load();
    expect(after, hasLength(2));
    expect(after.singleWhere((m) => m.id != target.id).text, a);
  });

  test('实网报告中的作息、相对日期与技术偏好纠正均须给出实际原话', () async {
    for (final (source, wrong) in [
      ('我是大三软件工程本科生，准备明年考研计算机专业', '我是大四软件工程本科生'),
      ('我每天晚上 11 点半前必须睡觉，平时晚自习一般去图书馆', '晚上 11 点半后睡觉'),
      ('我刷算法题不改用 Python。', '我刷算法题改用 Python'),
      ('我刷算法题不再用 Python。', '我刷算法题用 Python'),
      ('算法题改用 Python，不再使用 C++', '算法题改用 C++，不再使用 Python'),
    ]) {
      expect(alignedQuote(source, wrong), isNull);
      expect((await review(source, [wrong], quote: wrong)).savedCount, 0);
    }
    expect(await store.load(), isEmpty);
  });

  test('刷题语言的纠正只在同一主体、条件和作用域内生效', () {
    for (final text in [
      '刷题时我用 Google 搜索',
      '周末刷题，数据分析用 Python',
      '平时刷算法题用 Java',
    ]) {
      final saved = consolidateMemory(
        [],
        MemoryDraft(
          category: MemoryCategory.preference,
          text: text,
          source: MemorySource.manual,
        ),
      ).saved!;
      expect(saved.semanticKey, isNull);
      expect(saved.qualifier, isNull);
    }
    const update = MemoryDraft(
      category: MemoryCategory.preference,
      text: '算法题改用 Python',
      semanticKey: 'language',
      evidence: MemoryEvidence(quote: '算法题改用 Python', timestamp: 1),
      source: MemorySource.auto,
    );
    for (final entry in [
      MemoryItem.create(
        category: MemoryCategory.preference,
        text: '算法题改用 Python',
        subject: 'other',
        source: MemorySource.auto,
      ),
      MemoryItem.create(
        category: MemoryCategory.preference,
        text: '周末算法题改用 Python',
        source: MemorySource.auto,
      ),
      MemoryItem.create(
        category: MemoryCategory.preference,
        text: '算法题优先使用 C++',
        scope: MemoryScope.workspace,
        workspaceId: 'A',
        source: MemorySource.auto,
      ),
      MemoryItem.create(
        category: MemoryCategory.preference,
        text: '算法题优先使用 C++',
        source: MemorySource.manual,
      ),
    ]) {
      final result = consolidateMemory([entry], update);
      expect(
        result.items.singleWhere((e) => e.id == entry.id).text,
        entry.text,
      );
      expect(result.updatedExisting, isFalse);
    }
    final prior = MemoryItem.create(
      category: MemoryCategory.preference,
      text: '算法题优先使用 C++',
      source: MemorySource.auto,
    );
    expect(
      consolidateMemory(
        [prior],
        const MemoryDraft(
          category: MemoryCategory.preference,
          text: '算法题也会用 Python',
          evidence: MemoryEvidence(quote: '算法题也会用 Python', timestamp: 1),
          source: MemorySource.auto,
        ),
      ).items,
      hasLength(2),
    );
    final locked = MemoryItem.create(
      category: MemoryCategory.preference,
      text: prior.text,
      semanticKey: 'language',
      source: MemorySource.auto,
      locked: true,
    );
    expect(consolidateMemory([locked], update).blockedByLock, isTrue);
  });

  test('周期整理命中提示词预算时前向推进游标，不跳过未处理消息', () async {
    final longSession = ChatSession('A')
      ..messages = [
        for (int i = 0; i < 6; i++) ...[
          {
            'role': 'user',
            'reviewOrigin': 'https://example.org',
            'sentAt': DateTime.now().millisecondsSinceEpoch,
            'content': '第$i批偏长学习记录，包含足够字符用来触发周期整理提示词预算限制测试数据。$fact。',
          },
          {'role': 'assistant', 'content': '好的'},
        ],
      ];
    final batches = <String>[];
    final reviewer = PeriodicMemoryReviewer(
      store: store,
      maxPromptTokens: 280,
      askModel: (_, _, prompt) async {
        batches.add(prompt);
        return '[]';
      },
    );
    final first = await reviewer.runIfDue(
      session: longSession,
      endpoint: endpoint,
      policy: policy(sid: longSession.id),
      currentPolicy: () => policy(sid: longSession.id),
    );
    expect(first.executed, isTrue);
    expect(longSession.reviewedMessages, greaterThan(0));
    expect(longSession.reviewedMessages, lessThan(longSession.messages.length));
    expect(batches.first, contains('第0批'));
    expect(batches.first, isNot(contains('第5批')));

    // 放宽预算后继续整理剩余未审查区间，不会跳过中间消息
    final nextReviewer = PeriodicMemoryReviewer(
      store: store,
      maxPromptTokens: 2000,
      askModel: (_, _, prompt) async {
        batches.add(prompt);
        return '[]';
      },
    );
    final remainingPolicy = MemoryPolicy(
      builtinEnabled: true,
      memoryEnabled: true,
      autoMemory: true,
      incognito: false,
      periodicReviewTurns: 1,
      providerUrl: endpoint.url,
      activeSessionId: longSession.id,
      activeWorkspaceId: 'A',
      consents: consents,
    );
    final second = await nextReviewer.runIfDue(
      session: longSession,
      endpoint: endpoint,
      policy: remainingPolicy,
      currentPolicy: () => remainingPolicy,
    );
    expect(second.executed, isTrue);
    expect(batches.last, contains('第5批'));
    expect(longSession.reviewedMessages, longSession.messages.length);
  });

  test('空正文兜底严格反映真实保存、待确认与未保存结果', () {
    expect(
      emptyReplyFallback(
        savedCount: 1,
        pendingConfirmations: 0,
        hadMemoryPayload: true,
      ),
      '已保存 1 条记忆。',
    );
    expect(
      emptyReplyFallback(
        savedCount: 0,
        pendingConfirmations: 2,
        hadMemoryPayload: true,
      ),
      '请确认下方的记忆变更。',
    );
    expect(
      emptyReplyFallback(
        savedCount: 0,
        pendingConfirmations: 0,
        hadMemoryPayload: true,
      ),
      '这条信息没有保存到长期记忆。',
    );
    expect(
      emptyReplyFallback(
        savedCount: 0,
        pendingConfirmations: 0,
        hadMemoryPayload: false,
      ),
      '这次没有可显示的回复。',
    );
  });

  group('AI 3.0.3：自然对话多事实保守核验、原生工具回执与输出预算降级', () {
    test('多项事实共享证据，跨分句拼凑、否定反转与弱重合不能作引文', () async {
      const line = '我平时刷算法题基本都用 C++，Python 只有做数据分析的时候才用。';
      for (final bad in [
        '算法题优先使用 Python',
        '平时用 Java 写后端',
        '数据分析不使用 Python',
        '快排平均时间复杂度',
        '考研目标是计算机',
      ]) {
        expect((await review(line, [bad], quote: bad)).savedCount, 0);
      }
      final saved = await review(line, ['刷算法题时基本使用 C++', '仅在做数据分析时使用 Python']);
      expect(saved.saved, hasLength(2));
      for (final m in saved.saved) {
        expect(m.item.evidence?.quote, line);
      }
    });

    test('跨年整理用原始发送时间，保存时间独立计算', () async {
      final spoken = DateTime(2026, 12, 31, 23, 59),
          saved = DateTime(2027, 1, 1, 0, 1);
      const quote = '我准备明年考研计算机专业';
      final result = await review(
        '$quote。',
        ['准备 2027 年研究生入学考试计算机专业'],
        quote: quote,
        category: MemoryCategory.goal,
        spoken: spoken,
        saved: saved,
      );
      final item = result.saved.single.item;
      expect(item.evidence?.timestamp, spoken.millisecondsSinceEpoch);
      expect(item.evidence?.quote, quote);
      expect(item.created, saved.millisecondsSinceEpoch);
    });

    test('自然对话批量评测集：多事实提取、反例拒绝、偏好纠正与跨会话召回', () async {
      final service = MemoryService(store: store);
      const userLine = '我平时刷算法题基本都用 C++，Python 只有做数据分析的时候才用。';
      final result = await review(userLine, ['算法题优先使用 C++', '数据分析任务使用 Python']);
      expect(result.savedCount, 2);
      expect(
        emptyReplyFallback(
          savedCount: result.savedCount,
          pendingConfirmations: 0,
          hadMemoryPayload: false,
        ),
        '已保存 2 条记忆。',
      );
      final items = await store.load();
      expect(items, hasLength(2));
      for (final item in items) {
        expect(item.path, MemoryCategory.preference.defaultPath);
        expect(item.evidence?.quote, userLine);
      }
      final recalled = await service.search(
        policy: policy(sid: 'new-session-2'),
        query: '算法题 语言',
        limit: 4,
      );
      expect(recalled.any((e) => e.text.contains('C++')), isTrue);
      final previous = items.singleWhere((e) => e.text.contains('C++'));
      const correction = '我刷算法题现在改用 Python 了，不再用 C++。';
      expect(
        (await review(
          correction,
          ['算法题优先使用 Python'],
          targets: [previous],
          sid: 'new-session-2',
        )).saved.single.previous?.id,
        previous.id,
      );
      final reloaded = await store.load();
      expect(reloaded, hasLength(2));
      final changed = reloaded.singleWhere((e) => e.id == previous.id);
      expect(changed.text, '算法题优先使用 Python');
      expect(changed.evidence?.quote, correction);
      expect(changed.evidence?.sessionId, 'new-session-2');
      expect(changed.history.first.text, previous.text);
      expect(changed.revision, previous.revision + 1);
      expect(
        reloaded.singleWhere((e) => e.id != changed.id).text,
        '数据分析任务使用 Python',
      );
      final after = await service.search(
        policy: policy(sid: 'session-3'),
        query: '算法题 语言',
        limit: 4,
      );
      expect(after.any((e) => e.text.contains('C++')), isFalse);
      expect(
        after.any((e) => e.id == previous.id && e.text.contains('Python')),
        isTrue,
      );
    });

    if (aiBuiltinEnabled) {
      test('runAgent 交互请求携带 max_tokens 且服务端拒绝时自动降级重试', () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final client = HttpClient();
        addTearDown(() async {
          client.close(force: true);
          await server.close(force: true);
        });
        final seenMaxTokens = <Object?>[];
        server.listen((req) async {
          final body =
              jsonDecode(await utf8.decoder.bind(req).join())
                  as Map<String, dynamic>;
          seenMaxTokens.add(body['max_tokens']);
          if (seenMaxTokens.length == 1) {
            req.response.statusCode = 400;
            req.response.write(
              '{"error":{"message":"unsupported parameter max_tokens"}}',
            );
            await req.response.close();
            return;
          }
          req.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          req.response.write(
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': '收到'},
                },
              ],
            })}\n\n',
          );
          req.response.write('data: [DONE]\n\n');
          await req.response.close();
        });
        var replyText = '';
        await runAgent(
          client,
          (
            url: 'http://127.0.0.1:${server.port}/v1',
            key: 'test',
            model: 'loopback',
            effort: null,
          ),
          LocalTerm('local', 'A', '模拟课表', '春季', schoolToday()),
          [
            {'role': 'user', 'content': '做一个滑块演示'},
          ],
          userText: '做一个滑块演示',
          maxTokens: 4096,
          update: (c) => replyText = c.text,
          onTool: (_) {},
          budget: 32000,
        );
        expect(seenMaxTokens, [4096, null]);
        expect(replyText, '收到');
      });
    }
  });
}
