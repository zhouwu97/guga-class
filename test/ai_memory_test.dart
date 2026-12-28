import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/assistant.dart';
import 'package:guga_schedule/features/ai/memory/memory_filter.dart';
import 'package:guga_schedule/features/ai/memory/memory_model.dart';
import 'package:guga_schedule/features/ai/memory/memory_page.dart';
import 'package:guga_schedule/features/ai/memory/memory_protocol.dart';
import 'package:guga_schedule/features/ai/memory/memory_recall.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/skills.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'fixtures/ai_layers.dart';

class _LocalHttp extends HttpOverrides {}

class _BeforeConsent extends HttpOverrides {
  int clients = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    clients++;
    throw StateError('说明和授权完成前不应打开网络连接');
  }
}

class _RecordingChat extends ChatStorage {
  final List<ChatSession> saved = [];
  final List<ChatSession> sessions = [];
  final Map<String, dynamic> storedPrefs = {};

  @override
  Future<void> save(ChatSession s, {bool delete = false}) async {
    if (!delete) saved.add(s);
  }

  @override
  Future<List<ChatSession>> list(String? term) async => [
    for (final s in sessions)
      if (term == null || s.term == term) s,
  ];

  @override
  Future<Data> prefs() async => Map<String, dynamic>.from(storedPrefs);

  @override
  Future<void> savePrefs(Data value) async {
    storedPrefs
      ..clear()
      ..addAll(value);
  }
}

class _MemoryStore extends WorkspaceStore {
  _MemoryStore() : super(File('unused')) {
    book = Workbook.initial();
  }
}

class _InMemoryMemories extends MemoryStore {
  final List<MemoryItem> items = [];

  @override
  Future<List<MemoryItem>> load({DateTime? now}) async =>
      List<MemoryItem>.from(items);

  @override
  Future<MemoryConsolidationResult> upsert(
    MemoryDraft draft, {
    String? sessionId,
    DateTime? now,
  }) async {
    final res = consolidateMemory(items, draft, sessionId: sessionId, now: now);
    if (!res.rejected) {
      items
        ..clear()
        ..addAll(res.items);
    }
    return res;
  }

  @override
  Future<void> update(MemoryItem item, {DateTime? now}) async {
    final idx = items.indexWhere((e) => e.id == item.id);
    if (idx >= 0) {
      items[idx] = item;
    } else {
      items.add(item);
    }
  }

  @override
  Future<void> remove(String id, {DateTime? now}) async {
    items.removeWhere((e) => e.id == id);
  }

  @override
  Future<void> restore(MemoryItem item, {DateTime? now}) async {
    await update(item, now: now);
  }
}

final _testKey = List<int>.generate(32, (i) => i + 1);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('禁存过滤拦截密码、API Key、学号、身份证号、手机号和具体住址', () {
    final blocked = [
      '教务密码是 abc123456',
      '我的 password: mySecret99',
      '我的 API key 是 sk-1234567890abcdef',
      'token: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9',
      '学号 2023123456',
      '身份证号 11010120020518123X',
      '联系手机号 13812345678',
      '家庭住址：北京市海淀区中关村大街1号院3栋201室',
      '宿舍号 东区5号楼302',
    ];
    for (final text in blocked) {
      expect(containsForbiddenMemory(text), isTrue, reason: '应拦截：$text');
    }
    final allowed = [
      '计算机专业大三学生，准备考研',
      '不喜欢早上八点前安排复习，下午两点到五点效率最高',
      '回答尽量简短，优先用列表',
      '本周五前交高数作业',
    ];
    for (final text in allowed) {
      expect(containsForbiddenMemory(text), isFalse, reason: '不应误杀：$text');
    }
  });

  test('去重、矛盾更新与过期临时任务失效', () {
    final t0 = DateTime(2026, 12, 13, 10);
    final t1 = DateTime(2026, 12, 14, 10);
    final tExpired = DateTime(2026, 12, 25, 10);

    // 1. 新增 & 去重合并
    var items = <MemoryItem>[];
    final r1 = consolidateMemory(
      items,
      const MemoryDraft(
        category: MemoryCategory.preference,
        text: '复习时喜欢先做真题再看课本',
        source: MemorySource.manual,
      ),
      now: t0,
    );
    items = r1.items;
    expect(items.length, 1);

    final rDup = consolidateMemory(
      items,
      const MemoryDraft(
        category: MemoryCategory.preference,
        text: '复习时喜欢先做真题再看课本。',
        source: MemorySource.auto,
      ),
      now: t1,
    );
    expect(rDup.rejected, isTrue);
    expect(rDup.items.single.revision, r1.saved!.revision);
    expect(rDup.items.length, 1);

    // 2. 矛盾更新（起床时间主题冲突）
    final rWake1 = consolidateMemory(
      rDup.items,
      const MemoryDraft(
        category: MemoryCategory.routine,
        text: '平时早上 7 点起床',
        source: MemorySource.manual,
      ),
      now: t0,
    );
    final rWake2 = consolidateMemory(
      rWake1.items,
      MemoryDraft(
        replaces: rWake1.saved!.id,
        category: MemoryCategory.routine,
        text: '现在改成早上 8 点半起床',
        source: MemorySource.manual,
      ),
      now: t1,
    );
    expect(rWake2.updatedExisting, isTrue);
    expect(rWake2.previous?.text, '平时早上 7 点起床');
    expect(rWake2.saved?.text, '现在改成早上 8 点半起床');
    expect(
      rWake2.items.where((m) => m.category == MemoryCategory.routine).length,
      1,
    );

    // 3. 过期临时任务自动失效
    final rTask = consolidateMemory(
      rWake2.items,
      const MemoryDraft(
        category: MemoryCategory.task,
        text: '周三前提交实验报告',
        source: MemorySource.manual,
        days: 3,
      ),
      now: t0,
    );
    expect(
      rTask.items.where((m) => m.category == MemoryCategory.task).length,
      1,
    );
    final afterExpire = consolidateMemory(
      rTask.items,
      const MemoryDraft(
        category: MemoryCategory.goal,
        text: '本学期绩点冲 3.8',
        source: MemorySource.manual,
      ),
      now: tExpired,
    );
    expect(
      afterExpire.items.where((m) => m.category == MemoryCategory.task),
      isEmpty,
    );
  });

  test('召回条数上限 8 条、Token 上限 500 且按技能类别筛选', () {
    final now = DateTime(2026, 12, 13, 12);
    final items = <MemoryItem>[
      for (var i = 0; i < 12; i++)
        MemoryItem.create(
          category: MemoryCategory.preference,
          text: '学习偏好条目 $i：复习高数和线代时希望按天列出清单并留出午休时间',
          source: MemorySource.manual,
          now: now.subtract(Duration(hours: i)),
          pinned: i == 11,
        ),
      MemoryItem.create(
        category: MemoryCategory.profile,
        text: '计算机科学与技术大三学生',
        source: MemorySource.manual,
        now: now,
      ),
      MemoryItem.create(
        category: MemoryCategory.task,
        text: '已经过期的任务',
        source: MemorySource.manual,
        now: now.subtract(const Duration(days: 10)),
        expires: now.subtract(const Duration(days: 1)).millisecondsSinceEpoch,
      ),
    ];

    final recalled = recallMemories(
      items,
      skill: AiSkill.free,
      query: '帮我安排高数复习',
      now: now,
    );
    expect(recalled.length, lessThanOrEqualTo(8));
    expect(
      estimateTokens(formatMemorySection(recalled)),
      lessThanOrEqualTo(500),
    );
    // 置顶项优先被召回
    expect(recalled.first.pinned, isTrue);
    // 过期任务绝不被召回
    expect(recalled.any((m) => m.text == '已经过期的任务'), isFalse);

    // freeTime 技能只召回 routine/preference/task，不召回 profile
    final freeTimeRecalled = recallMemories(
      items,
      skill: AiSkill.freeTime,
      query: '明天有空吗',
      now: now,
    );
    expect(
      freeTimeRecalled.every(
        (m) => memoryCategoriesFor(AiSkill.freeTime).contains(m.category),
      ),
      isTrue,
    );
    expect(
      freeTimeRecalled.any((m) => m.category == MemoryCategory.profile),
      isFalse,
    );
  });

  test('加密持久化不落明文且可重读，协议解析区分手动与自动并保留课表 JSON', () async {
    final dir = await Directory.systemTemp.createTemp('guga-mem-');
    addTearDown(() => dir.delete(recursive: true));
    final store = MemoryStore(root: dir, keyProvider: () async => _testKey);

    await store.upsert(
      const MemoryDraft(
        category: MemoryCategory.goal,
        text: '今年准备冲刺六级高分',
        source: MemorySource.manual,
      ),
    );
    final rawFile = await (await store.file()).readAsString();
    expect(rawFile, contains('aes-256-gcm'));
    expect(rawFile, isNot(contains('六级')));

    final loaded = await store.load();
    expect(loaded.single.text, '今年准备冲刺六级高分');

    const reply = '''好的，已帮你记下。
```json
{"memory":[{"category":"routine","text":"晚上 11 点后不安排学习"}]}
```
```json
{"memory_candidates":[{"category":"preference","text":"偏爱简洁回复"}]}
```
```json
{"courses":[{"name":"高数","date":"2026-12-14","start_section":1,"end_section":2}]}
```''';
    final off = parseMemoryPayloads(reply, allowAuto: false);
    expect(off.manual.length, 1);
    expect(off.auto, isEmpty);
    final on = parseMemoryPayloads(reply, allowAuto: true);
    expect(on.manual.length, 1);
    expect(on.auto.length, 1);

    final visible = withoutMemoryPayload(reply);
    expect(visible, contains('好的，已帮你记下'));
    expect(visible, isNot(contains('memory_candidates')));
    expect(visible, isNot(contains('"memory"')));
    expect(visible, contains('"courses"'));
  });

  for (final (dark, reads) in [(false, 0), (true, 3)]) {
    testWidgets('整理详情 窄屏大字显示独立正文、每段依据和管理入口 深色=$dark', (t) async {
      t.view.physicalSize = const Size(320, 720);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      const summary = '我做化学实验前习惯先列要点';
      const q1 = '涉及酸碱滴定时，请先列要点。';
      final q2 = '化学实验的准备细节，${'先检查用品。' * 21}';
      final item = MemoryItem.create(
        category: MemoryCategory.preference,
        text: summary,
        important: true,
        source: MemorySource.periodic,
        evidence: MemoryEvidence(
          messageId: 'm6',
          quote: q1,
          timestamp: 1798200100000,
          additional: [
            MemoryEvidence(
              messageId: 'm2',
              quote: q2,
              timestamp: 1798200000000,
            ),
          ],
        ),
      ).copyWith(useCount: reads);
      final store = _InMemoryMemories()..items.add(item);
      await t.pumpWidget(
        MaterialApp(
          theme: dark ? ThemeData.dark() : ThemeData.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: MemoryPage(
            store: store,
            autoMemory: true,
            onAutoMemoryChanged: (_) {},
            referenceChats: true,
            onReferenceChatsChanged: (_) {},
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(ValueKey('memory-row-${item.id}')));
      await t.pumpAndSettle();
      expect(find.text(summary), findsWidgets);
      expect(find.text('原话依据'), findsOneWidget);
      expect(find.text(q1), findsOneWidget);
      expect(find.text(q2), findsOneWidget);
      await t.ensureVisible(find.text(q2));
      await t.pumpAndSettle();
      final more = find.text('更多选项');
      await t.ensureVisible(more);
      await t.pumpAndSettle();
      await t.tap(more);
      await t.pumpAndSettle();
      final metadata = '来源：${item.source.label} · 修订 v${item.revision}';
      final usage = find.text(
        reads == 0 ? metadata : '$metadata · AI 查阅过 $reads 次',
      );
      expect(usage, findsOneWidget);
      expect(find.textContaining('工具读取'), findsNothing);
      await t.ensureVisible(usage);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('memory-options')));
      await t.pumpAndSettle();
      expect(find.text('周期对话整理'), findsNothing);
      expect(find.text('自动记忆'), findsOneWidget);
      expect(find.text('参考聊天记录'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
  testWidgets('记忆新增只需正文，展开后收起仍可保存，关闭编辑不留悬挂焦点', (tester) async {
    final store = _InMemoryMemories();
    await tester.pumpWidget(
      MaterialApp(
        home: MemoryPage(
          store: store,
          autoMemory: false,
          onAutoMemoryChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('新建记忆'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    await tester.enterText(find.byType(TextField), '我希望先看图解再看公式');
    await tester.tap(find.text('更多选项'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.tap(find.text('更多选项'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pumpAndSettle();
    expect(find.text('我希望先看图解再看公式'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('我希望先看图解再看公式'));
    await tester.pumpAndSettle();
    expect(find.text('编辑记忆'), findsOneWidget);
    await tester.tapAt(const Offset(15, 10));
    await tester.pumpAndSettle();
    expect(find.text('编辑记忆'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('记忆管理页分组展示、新建与自动记忆开关', (tester) async {
    final memStore = _InMemoryMemories();
    await memStore.upsert(
      const MemoryDraft(
        category: MemoryCategory.routine,
        text: '中午 12:30 到 13:30 午休',
        source: MemorySource.manual,
      ),
    );
    var auto = false;
    await tester.pumpWidget(
      MaterialApp(
        home: MemoryPage(
          store: memStore,
          autoMemory: auto,
          onAutoMemoryChanged: (v) => auto = v,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('作息习惯（1）'), findsOneWidget);
    expect(find.text('中午 12:30 到 13:30 午休'), findsOneWidget);

    expect(find.byKey(const ValueKey('memory-auto-switch')), findsNothing);
    expect(find.text('数据迁移与导出'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('memory-options')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('memory-auto-switch')));
    await tester.pumpAndSettle();
    expect(auto, isTrue);
  });

  testWidgets('记忆空状态在窄屏深色大字下仍可新建', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.dark),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.4)),
          child: child!,
        ),
        home: MemoryPage(
          store: _InMemoryMemories(),
          memoryEnabled: false,
          autoMemory: false,
          onAutoMemoryChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('记忆已关闭，仍可手动管理。'), findsOneWidget);
    await tester.tap(find.text('添加记忆'));
    await tester.pumpAndSettle();
    expect(find.text('新建记忆'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('记忆无匹配时可同时清除搜索和筛选', (tester) async {
    final store = _InMemoryMemories();
    await store.upsert(
      const MemoryDraft(
        category: MemoryCategory.preference,
        text: '喜欢先看例子',
        source: MemorySource.manual,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: MemoryPage(
          store: store,
          autoMemory: false,
          onAutoMemoryChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('筛选记忆'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自动'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(CupertinoSearchTextField), '不存在');
    await tester.pumpAndSettle();
    expect(find.text('没有找到匹配的记忆'), findsOneWidget);

    await tester.tap(find.text('显示全部'));
    await tester.pumpAndSettle();
    expect(find.text('喜欢先看例子'), findsOneWidget);
    expect(find.text('没有找到匹配的记忆'), findsNothing);
    expect(find.text('自动'), findsNothing);
    expect(
      tester
          .widget<CupertinoSearchTextField>(
            find.byType(CupertinoSearchTextField),
          )
          .controller!
          .text,
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  if (!aiBuiltinEnabled) {
    testWidgets('应用商店版不展示记忆入口与临时对话入口', (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final chat = _RecordingChat();
      final store = _MemoryStore();
      await tester.pumpWidget(
        MaterialApp(home: AssistantPage(store, storage: chat)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      expect(find.text('临时对话'), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('guga-ai-sidebar')));
      await tester.pumpAndSettle();
      expect(find.text('记忆'), findsNothing);
    });
  }

  if (aiBuiltinEnabled) {
    for (final host in ['example.org', 'eu.api.openai.com']) {
      testWidgets('首次说明和接口授权完成前零请求 $host', (t) async {
        final network = _BeforeConsent();
        final previous = HttpOverrides.current;
        HttpOverrides.global = network;
        addTearDown(() => HttpOverrides.global = previous);
        FlutterSecureStorage.setMockInitialValues({
          'ai.profiles': jsonEncode([
            {'url': 'https://$host/v1', 'key': 'local', 'model': 'test'},
          ]),
        });
        final chat = _RecordingChat();
        chat.storedPrefs.addAll({
          'pet': 'off',
          'memory_guide_seen': true,
          'auto_memory': true,
          'reference_chats': true,
          'periodic_review_turns': 1,
        });
        await t.pumpWidget(
          MaterialApp(
            home: AssistantPage(
              _MemoryStore(),
              storage: chat,
              memoryStore: _InMemoryMemories(),
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.enterText(find.byType(TextField).first, '讲讲树木的年轮');
        await t.pump();
        await t.tap(find.byTooltip('发送'));
        await t.pumpAndSettle();
        expect(find.text('记忆与隐私'), findsOneWidget);
        expect(network.clients, 0);
        expect(find.text('始终允许'), findsOneWidget);
        expect(find.text('仅本次'), findsOneWidget);
        expect(network.clients, 0);
        await t.pumpWidget(const SizedBox());
      });
    }

    test('runAgent 按需注入召回记忆段与协议，临时对话传空串则不注入', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final client = HttpOverrides.runWithHttpOverrides(
        HttpClient.new,
        _LocalHttp(),
      );
      addTearDown(() async {
        client.close(force: true);
        await server.close(force: true);
      });
      final requests = <Data>[];
      server.listen((req) async {
        requests.add(jsonDecode(await utf8.decoder.bind(req).join()));
        req.response.write(
          jsonEncode({
            'choices': [
              {
                'message': {'content': '收到'},
              },
            ],
          }),
        );
        await req.response.close();
      });

      final term = LocalTerm.create('测试');
      final recalled = [
        MemoryItem.create(
          category: MemoryCategory.routine,
          text: '每天晚上 10 点后不安排新任务',
          source: MemorySource.manual,
        ),
      ];
      await runAgent(
        client,
        (
          url: 'http://127.0.0.1:${server.port}',
          key: 'local',
          model: 'local',
          effort: null,
        ),
        term,
        [
          {'role': 'user', 'content': '帮我安排学习'},
        ],
        memorySection: formatMemorySection(recalled),
        update: (_) {},
        onTool: (_) {},
        budget: 32000,
      );
      final first = requests.first['messages'] as List;
      expect(turnInstructions(first), contains('用户的长期偏好'));
      expect(turnInstructions(first), contains('每天晚上 10 点后不安排新任务'));
      expect(first.first['content'], isNot(contains('每天晚上 10 点后不安排新任务')));
      expect(jsonEncode(first), isNot(contains('memory_candidates')));

      // 临时对话：memorySection 与 memoryProtocol 均为空
      await runAgent(
        client,
        (
          url: 'http://127.0.0.1:${server.port}',
          key: 'local',
          model: 'local',
          effort: null,
        ),
        term,
        [
          {'role': 'user', 'content': '临时问一下'},
        ],
        update: (_) {},
        onTool: (_) {},
        budget: 32000,
      );
      final last = requests.last['messages'] as List;
      expect(last.first, first.first);
      expect(jsonEncode(last), isNot(contains('用户的长期偏好')));
      expect(jsonEncode(last), isNot(contains('每天晚上 10 点后不安排新任务')));
      expect(jsonEncode(last), isNot(contains('记忆规则')));
    });

    testWidgets('完整版：侧栏记忆入口、引用记忆展开与临时对话不落盘', (tester) async {
      final memStore = _InMemoryMemories();
      await memStore.upsert(
        const MemoryDraft(
          category: MemoryCategory.routine,
          text: '每天晚上 10 点后不安排新任务',
          source: MemorySource.manual,
        ),
      );
      FlutterSecureStorage.setMockInitialValues({
        'ai.profiles': jsonEncode([
          {'key': 'local', 'url': 'https://example.org', 'model': 'gpt-6'},
        ]),
      });

      final chat = _RecordingChat();
      final store = _MemoryStore();
      await tester.pumpWidget(
        MaterialApp(
          home: AssistantPage(store, storage: chat, memoryStore: memStore),
        ),
      );
      await tester.pumpAndSettle();

      // 1. 验证侧栏有「记忆」入口
      await tester.tap(find.byKey(const ValueKey('guga-ai-sidebar')));
      await tester.pumpAndSettle();
      expect(find.text('记忆'), findsOneWidget);
      await tester.tap(find.text('记忆'));
      await tester.pumpAndSettle();
      expect(find.text('每天晚上 10 点后不安排新任务'), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      // 2. 验证历史消息里的「引用了 1 条记忆」展开展示
      final saved = ChatSession(store.book.active.id)
        ..title = '带记忆回复'
        ..messages = [
          {'role': 'user', 'content': '帮我安排今晚复习'},
          {
            'role': 'assistant',
            'content': '已按你的作息安排在 22:00 前完成。',
            'skill': 'study',
            'memories': [
              {'id': (await memStore.load()).single.id, 'category': '作息习惯'},
            ],
          },
        ];
      chat.sessions.add(saved);
      await tester.tap(find.byKey(const ValueKey('guga-ai-sidebar')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('带记忆回复'));
      await tester.pumpAndSettle();
      expect(find.text('已完成 · 引用了 1 条记忆'), findsOneWidget);
      await tester.tap(find.text('已完成 · 引用了 1 条记忆'));
      await tester.pumpAndSettle();
      expect(find.text('记忆 · [作息习惯] 每天晚上 10 点后不安排新任务'), findsOneWidget);

      // 3. 进入临时对话：标题栏显示「临时对话」，外部模拟发送也不落盘
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      expect(find.text('临时对话'), findsOneWidget);
      await tester.tap(find.text('临时对话'));
      await tester.pumpAndSettle();
      expect(find.text('临时对话'), findsNWidgets(2));
      expect(find.text('个性化：开'), findsOneWidget);
      expect(chat.saved, isEmpty);
    });
  }
}
