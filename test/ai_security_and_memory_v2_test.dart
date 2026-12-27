import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/components/card_state.dart';
import 'package:guga_schedule/features/ai/memory/memory_filter.dart';
import 'package:guga_schedule/features/ai/memory/memory_model.dart';
import 'package:guga_schedule/features/ai/memory/memory_protocol.dart';
import 'package:guga_schedule/features/ai/memory/memory_recall.dart';
import 'package:guga_schedule/features/ai/memory/memory_service.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/memory/memory_tools.dart';
import 'package:guga_schedule/features/ai/memory/periodic_review.dart';
import 'package:guga_schedule/features/ai/security/capabilities.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/skills.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

class _LocalHttp extends HttpOverrides {}

final _testKey = List<int>.generate(32, (i) => (i * 7 + 3) & 0xff);
final _wrongKey = List<int>.generate(32, (i) => (i * 11 + 5) & 0xff);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('阶段一：安全与可靠性加固', () {
    test('旧版会话迁移：剥离内部记忆协议与引用明文并加密存储', () async {
      final dir = await Directory.systemTemp.createTemp('guga-sec-sess-');
      addTearDown(() => dir.delete(recursive: true));

      final legacy = ChatSession('term-1')
        ..title = '旧版明文会话'
        ..messages = [
          {'role': 'user', 'content': '记住我喜欢晚上复习'},
          {
            'role': 'assistant',
            'content':
                '好的，已记下。\n```json\n{"memory":[{"category":"routine","text":"喜欢晚上复习"}]}\n```',
            'memories': [
              {'id': 'mem-1', 'category': '作息习惯', 'text': '绝不能明文落盘的旧记忆'},
            ],
          },
        ];
      // 模拟旧版明文直接写盘
      final legacyFile = File('${dir.path}/${legacy.id}.json');
      await legacyFile.writeAsString(jsonEncode(legacy.toJson()));
      expect(await legacyFile.readAsString(), contains('绝不能明文落盘的旧记忆'));

      final storage = ChatStorage(root: dir, keyProvider: () async => _testKey);
      final report = await storage.migrateLegacySessions(
        stripInternalProtocol: withoutMemoryPayload,
      );
      expect(report.scanned, 1);
      expect(report.migrated, 1);
      expect(report.failed, 0);

      // 磁盘文件已加密，不再含任何明文
      final encryptedRaw = await legacyFile.readAsString();
      expect(encryptedRaw, contains('aes-256-gcm'));
      expect(encryptedRaw, isNot(contains('绝不能明文落盘的旧记忆')));
      expect(encryptedRaw, isNot(contains('memory_candidates')));
      expect(encryptedRaw, isNot(contains('喜欢晚上复习')));

      // 解密重读后，回复中的内部协议已剥离，记忆引用仅保留 ID 与非敏感元信息
      final loaded = (await storage.list('term-1')).single;
      final assistantMsg = loaded.messages[1];
      expect(assistantMsg['content'], '好的，已记下。');
      final refs = assistantMsg['memories'] as List;
      expect(refs.single['id'], 'mem-1');
      expect(refs.single['category'], '作息习惯');
      expect((refs.single as Map).containsKey('text'), isFalse);
    });

    test('流式输出阶段隐藏已完成及未闭合的内部记忆协议块', () {
      const partialStream =
          '好的，已了解你的偏好。\n```json\n{"memory_candidates":[{"category":"preference","text":"喜欢简短';
      expect(stripStreamingMemoryProtocol(partialStream), '好的，已了解你的偏好。');

      // 正常课表变更块不被误隐藏
      const scheduleStream = '为你准备了调课：\n```json\n{"courses":[{"name":"高数"';
      expect(stripStreamingMemoryProtocol(scheduleStream), scheduleStream);
    });

    test('MemoryStore 损坏/密钥错/认证失败/高版本不覆盖原文件并支持加密快照恢复', () async {
      final dir = await Directory.systemTemp.createTemp('guga-sec-mem-');
      addTearDown(() => dir.delete(recursive: true));

      final store = MemoryStore(root: dir, keyProvider: () async => _testKey);
      await store.upsert(
        const MemoryDraft(
          category: MemoryCategory.profile,
          text: '计算机专业大三学生',
          source: MemorySource.manual,
        ),
      );
      // 第二次写入会生成上一版本的加密恢复快照 memories.bak.json
      await store.upsert(
        const MemoryDraft(
          category: MemoryCategory.preference,
          text: '回答尽量简短',
          source: MemorySource.manual,
        ),
      );
      expect(await (await store.snapshotFile()).exists(), isTrue);

      // 1. AES-GCM 认证失败（换错密钥）
      final wrongKeyStore = MemoryStore(
        root: dir,
        keyProvider: () async => _wrongKey,
      );
      final authRes = await wrongKeyStore.loadDetailed();
      expect(authRes.status, MemoryStoreStatus.authFailed);
      expect(authRes.readOnlyProtected, isTrue);
      await expectLater(
        wrongKeyStore.upsert(
          const MemoryDraft(
            category: MemoryCategory.goal,
            text: '不应覆盖损坏库',
            source: MemorySource.manual,
          ),
        ),
        throwsA(isA<MemoryStoreException>()),
      );

      // 2. 不支持的高版本
      final mainFile = await store.file();
      final originalBytes = await mainFile.readAsString();
      await mainFile.writeAsString(jsonEncode({'v': 99, 'enc': 'aes-256-gcm'}));
      final verRes = await store.loadDetailed();
      expect(verRes.status, MemoryStoreStatus.unsupportedVersion);
      expect(verRes.readOnlyProtected, isTrue);

      // 3. 结构损坏：不覆盖原文件，可从加密恢复快照恢复
      await mainFile.writeAsString('{broken json!!!');
      final corruptRes = await store.loadDetailed();
      expect(corruptRes.status, MemoryStoreStatus.corrupted);
      expect(corruptRes.readOnlyProtected, isTrue);
      expect(corruptRes.hasRecoverySnapshot, isTrue);
      await expectLater(
        store.upsert(
          const MemoryDraft(
            category: MemoryCategory.goal,
            text: '只读态拒绝写入',
            source: MemorySource.manual,
          ),
        ),
        throwsA(isA<MemoryStoreException>()),
      );

      final recovered = await store.recoverFromSnapshot();
      expect(recovered.readOnlyProtected, isFalse);
      expect(recovered.items.any((m) => m.text == '计算机专业大三学生'), isTrue);

      // 4. 恢复原内容后验证显式删除同步清理快照，避免已删记忆残留在 .bak
      await mainFile.writeAsString(originalBytes);
      final loaded = await store.load();
      expect(loaded.length, 2);
      final target = loaded.firstWhere((m) => m.text == '回答尽量简短');
      await store.remove(target.id);
      final snapAfterDelete = await store.snapshotFile();
      if (await snapAfterDelete.exists()) {
        // 用同一密钥验证恢复快照里绝不含已删记忆
        final snapStore = MemoryStore(
          root: dir,
          keyProvider: () async => _testKey,
        );
        final snapRecovered = await snapStore.recoverFromSnapshot();
        expect(snapRecovered.items.any((m) => m.id == target.id), isFalse);
      }
    });

    test('MemoryPolicy 与 ProviderConsentStore 统一校验授权、作用域与临时对话', () {
      final consents = ProviderConsentStore();
      const urlA = 'https://api.example.com:443/v1/chat/completions';
      const urlB = 'https://other.example.org/v1';

      expect(normalizeApiOrigin(urlA), 'https://api.example.com');

      final pNeed = MemoryPolicy(
        builtinEnabled: true,
        providerUrl: urlA,
        consents: consents,
        activeWorkspaceId: 'ws-1',
        activeSessionId: 's-1',
      );
      expect(
        pNeed.evaluate(MemoryOperation.autoRecall).outcome,
        MemoryPolicyOutcome.needsProviderConsent,
      );

      // 本次允许 -> 允许；clearOnce 后需重新询问
      consents.record(urlA, ProviderConsentDecision.allowOnce);
      expect(pNeed.evaluate(MemoryOperation.autoRecall).isAllowed, isTrue);
      consents.clearOnce();
      expect(
        pNeed.evaluate(MemoryOperation.autoRecall).requiresProviderConsent,
        isTrue,
      );

      // 始终允许 A 不影响 B，且不影响独立 Embedding 通道
      consents.record(urlA, ProviderConsentDecision.allowAlways);
      expect(pNeed.evaluate(MemoryOperation.autoRecall).isAllowed, isTrue);
      final pOther = MemoryPolicy(
        builtinEnabled: true,
        providerUrl: urlB,
        embeddingUrl: urlA,
        consents: consents,
      );
      expect(
        pOther.evaluate(MemoryOperation.autoRecall).requiresProviderConsent,
        isTrue,
      );
      expect(
        pOther.evaluateEmbedding().requiresProviderConsent,
        isTrue,
        reason: 'Embedding 服务商必须单独取得授权，不得复用 Chat 授权',
      );

      // 临时对话全拦截
      final pIncog = MemoryPolicy(
        builtinEnabled: true,
        incognito: true,
        providerUrl: urlA,
        consents: consents,
      );
      expect(pIncog.evaluate(MemoryOperation.autoRecall).isDenied, isTrue);
      expect(pIncog.evaluate(MemoryOperation.explicitWrite).isDenied, isTrue);
      expect(pIncog.evaluate(MemoryOperation.autoWrite).isDenied, isTrue);
      expect(pIncog.evaluate(MemoryOperation.periodicReview).isDenied, isTrue);

      final personal = MemoryPolicy(
        builtinEnabled: true,
        incognito: true,
        temporaryPersonalization: true,
        autoMemory: true,
        referenceChats: true,
        providerUrl: urlA,
        consents: consents,
      );
      expect(personal.canReferenceChats, isTrue);
      expect(personal.canSearchLibrary, isFalse);
      expect(personal.evaluate(MemoryOperation.autoRecall).isAllowed, isTrue);
      for (final op in [
        MemoryOperation.autoWrite,
        MemoryOperation.explicitWrite,
        MemoryOperation.periodicReview,
        MemoryOperation.toolUpdate,
        MemoryOperation.toolForget,
      ]) {
        expect(personal.evaluate(op).isDenied, isTrue);
      }
      // 作用域严格隔离
      expect(
        pNeed.canAccessScope(scope: 'workspace', itemWorkspaceId: 'ws-1'),
        isTrue,
      );
      expect(
        pNeed.canAccessScope(scope: 'workspace', itemWorkspaceId: 'ws-2'),
        isFalse,
      );
    });

    test('能力权限与技能解耦：自由对话不能绕过已禁用的能力', () async {
      final term = LocalTerm.create('能力测试')..start = DateTime(2026, 12, 14);
      const restricted = AiCapabilityPolicy(
        disabled: {AiCapability.readSchedule, AiCapability.proposeChanges},
      );
      final log = <String>[];
      final res = jsonDecode(
        executeQuery(
          term,
          AiSkill.free,
          'get_schedule',
          {},
          log.add,
          capabilities: restricted,
        ),
      );
      expect(res['error'], contains('能力权限'));
      expect(log, isEmpty);

      // runAgent 在自由对话下也拒绝被禁用的变更提案
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final client = HttpOverrides.runWithHttpOverrides(
        HttpClient.new,
        _LocalHttp(),
      );
      addTearDown(() async {
        client.close(force: true);
        await server.close(force: true);
      });
      server.listen((req) async {
        await req.drain<void>();
        req.response.write(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'content':
                      '```json\n{"courses":[{"name":"高数","date":"2026-12-14","start_section":1,"end_section":2}]}\n```',
                },
              },
            ],
          }),
        );
        await req.response.close();
      });

      await expectLater(
        runAgent(
          client,
          (
            url: 'http://127.0.0.1:${server.port}',
            key: 'k',
            model: 'm',
            effort: null,
          ),
          term,
          [
            {'role': 'user', 'content': '帮我加一节高数'},
          ],
          selectedSkill: AiSkill.free,
          capabilities: restricted,
          update: (_) {},
          onTool: (_) {},
          budget: 32000,
        ),
        throwsA(isA<AiEndpointException>()),
      );
    });

    test('强化协议解析：拒绝未知操作和非法类别、局部降级不崩溃', () {
      const reply = '''正常回复。
```json
{"memory":[
  {"category":"unknown_cat","text":"应被拒"},
  {"op":"delete_db","category":"preference","text":"非法操作应被拒"},
  {"category":"preference","text":"合法的简洁风格偏好"}
]}
```''';
      final parsed = parseMemoryPayloadsDetailed(reply, allowAuto: true);
      expect(parsed.manual.length, 1);
      expect(parsed.manual.single.text, '合法的简洁风格偏好');
      expect(parsed.droppedCount, 2);
    });

    test('CardStateStore 按作用域隔离且临时对话纯内存不落盘', () async {
      final dir = await Directory.systemTemp.createTemp('guga-card-iso-');
      addTearDown(() => dir.delete(recursive: true));

      final store = CardStateStore(root: dir);
      await store.toggleScoped(
        'checklist:same',
        '1',
        workspaceId: 'w1',
        sessionId: 's1',
        messageId: 'm1',
      );
      expect(
        store.isCheckedScoped(
          'checklist:same',
          '1',
          workspaceId: 'w1',
          sessionId: 's1',
          messageId: 'm1',
        ),
        isTrue,
      );
      expect(
        store.isCheckedScoped(
          'checklist:same',
          '1',
          workspaceId: 'w1',
          sessionId: 's2',
          messageId: 'm1',
        ),
        isFalse,
      );

      final ephem = CardStateStore.ephemeral();
      await ephem.toggleScoped('checklist:same', '1', sessionId: 'incog');
      expect(
        ephem.isCheckedScoped('checklist:same', '1', sessionId: 'incog'),
        isTrue,
      );
      ephem.clearEphemeral();
      expect(
        ephem.isCheckedScoped('checklist:same', '1', sessionId: 'incog'),
        isFalse,
      );
    });
  });

  group('阶段二：Memory Engine 2.0 完整生命周期', () {
    test('工作日与周末作息同时保存，纠正时按限定条件精准更新，锁定记忆不被覆盖', () {
      final t0 = DateTime(2026, 12, 13, 8);
      final t1 = DateTime(2026, 12, 14, 8);

      var items = <MemoryItem>[];
      final r1 = consolidateMemory(
        items,
        const MemoryDraft(
          category: MemoryCategory.routine,
          text: '工作日早上 7 点起床',
          source: MemorySource.manual,
        ),
        now: t0,
      );
      final r2 = consolidateMemory(
        r1.items,
        const MemoryDraft(
          category: MemoryCategory.routine,
          text: '周末早上 10 点起床',
          source: MemorySource.manual,
        ),
        now: t0,
      );
      // 工作日与周末必须同时存在！
      expect(r2.items.length, 2);
      expect(r2.items.any((m) => m.text.contains('工作日')), isTrue);
      expect(r2.items.any((m) => m.text.contains('周末')), isTrue);

      // 明确纠正工作日作息：只替换工作日，保留周末
      final r3 = consolidateMemory(
        r2.items,
        MemoryDraft(
          replaces: r1.saved!.id,
          category: MemoryCategory.routine,
          text: '我现在改成早上 8 点起床',
          source: MemorySource.manual,
        ),
        now: t1,
      );
      expect(r3.updatedExisting, isTrue);
      expect(r3.items.length, 2);
      expect(r3.items.any((m) => m.text == '周末早上 10 点起床'), isTrue);
      expect(r3.items.any((m) => m.text == '我现在改成早上 8 点起床'), isTrue);

      // 锁定后禁止自动覆盖
      final lockedItems = [
        for (final m in r3.items)
          m.text.contains('周末') ? m.copyWith(locked: true) : m,
      ];
      final rLocked = consolidateMemory(
        lockedItems,
        MemoryDraft(
          replaces: r2.saved!.id,
          evidence: MemoryEvidence(
            quote: '周末早上 9 点起床',
            timestamp: t1.millisecondsSinceEpoch,
          ),
          category: MemoryCategory.routine,
          text: '周末早上 9 点起床',
          source: MemorySource.auto,
        ),
        now: t1,
      );
      expect(rLocked.rejected, isTrue);
      expect(rLocked.blockedByLock, isTrue);
      expect(rLocked.items.any((m) => m.text == '周末早上 10 点起床'), isTrue);
    });

    test('自动记忆质量过滤：拒绝引用内容、第三方信息、假设场景与推测', () {
      final rejected = [
        '假设我每天学习十小时',
        '我室友每天早上六点起床',
        '小说里主角喜欢喝咖啡',
        '推测用户可能喜欢高数',
      ];
      for (final text in rejected) {
        final res = consolidateMemory(
          const [],
          MemoryDraft(
            category: MemoryCategory.preference,
            text: text,
            source: MemorySource.auto,
          ),
        );
        expect(res.rejected, isTrue, reason: '自动记忆应拒绝：$text');
      }

      final ok = consolidateMemory(
        const [],
        const MemoryDraft(
          category: MemoryCategory.preference,
          text: '喜欢先刷历年真题再对照教材查漏补缺',
          source: MemorySource.auto,
          evidence: MemoryEvidence(quote: '喜欢先刷历年真题再对照教材查漏补缺', timestamp: 1),
          confidence: 0.9,
        ),
      );
      expect(ok.rejected, isFalse);
      expect(ok.saved, isNotNull);
    });

    test('按类别总览：跨课表隔离、换题保持、版本未变不重复注入', () {
      final now = DateTime(2026, 12, 13, 12);
      final items = [
        MemoryItem.create(
          category: MemoryCategory.preference,
          type: MemoryType.user,
          text: '回答保持简洁，优先使用列表',
          source: MemorySource.manual,
          scope: MemoryScope.global,
          now: now,
        ),
        MemoryItem.create(
          category: MemoryCategory.topic,
          type: MemoryType.context,
          path: 'study/english/cet4',
          text: '四级听力正在刷 2024 年真题',
          source: MemorySource.manual,
          scope: MemoryScope.workspace,
          workspaceId: 'ws-a',
          now: now,
        ),
        MemoryItem.create(
          category: MemoryCategory.topic,
          type: MemoryType.context,
          path: 'study/math/calculus',
          text: '高数多元微积分错题整理到第三章',
          source: MemorySource.manual,
          scope: MemoryScope.workspace,
          workspaceId: 'ws-b',
          now: now,
        ),
      ];

      // 在 ws-a 查英语：召回 global 用户记忆 + ws-a 英语情景，绝不泄漏 ws-b 高数记忆
      final rA = recallMemoriesHierarchical(
        items,
        skill: AiSkill.study,
        query: '四级听力怎么复习',
        workspaceId: 'ws-a',
        now: now,
      );
      expect(rA.userMemories.length, 2);
      expect(
        rA.userMemories.map((m) => m.path),
        contains('study/english/cet4'),
      );
      expect(rA.all.any((m) => m.workspaceId == 'ws-b'), isFalse);

      // 换题仍只有同工作区可见条目。
      final rUnrelated = recallMemoriesHierarchical(
        items,
        skill: AiSkill.study,
        query: '食堂几点关门',
        workspaceId: 'ws-a',
        now: now,
      );
      expect(rUnrelated.contextMemories, isEmpty);
      expect(rUnrelated.all, rA.all);

      // 已注入且 revision 未变化的记忆不重复注入
      final injected = {for (final m in rA.all) m.id: m.revision};
      final rSecond = recallMemoriesHierarchical(
        items,
        skill: AiSkill.study,
        query: '四级听力怎么复习',
        workspaceId: 'ws-a',
        alreadyInjectedRevisions: injected,
        now: now,
      );
      expect(rSecond.all, isEmpty);
    });

    test('删除后不从旧对话周期审查自动复活，撤销检查 revision，原生记忆工具遵守策略', () async {
      final dir = await Directory.systemTemp.createTemp('guga-v2-life-');
      addTearDown(() => dir.delete(recursive: true));

      final store = MemoryStore(root: dir, keyProvider: () async => _testKey);
      final service = MemoryService(store: store);
      final consents = ProviderConsentStore()
        ..record(
          'https://api.example.com',
          ProviderConsentDecision.allowAlways,
        );

      // 1. 新增并显式删除，产生无明文 tombstone
      final added = await store.upsert(
        const MemoryDraft(
          category: MemoryCategory.preference,
          text: '喜欢用番茄钟学习',
          source: MemorySource.manual,
        ),
      );
      final id = added.saved!.id;
      final spoken = DateTime.now().millisecondsSinceEpoch;
      await store.remove(id);
      expect(await store.load(), isEmpty);

      // 周期审查若从旧对话再次提出同一条，必须被 tombstone 阻止复活
      final session = ChatSession('ws-1')
        ..messages = [
          for (var i = 0; i < 5; i++) ...[
            {
              'role': 'user',
              'reviewOrigin': 'https://api.example.com',
              'sentAt': spoken,
              'content': '第 $i 轮。我喜欢用番茄钟学习',
            },
            {'role': 'assistant', 'content': '好的'},
          ],
        ];
      final reviewer = PeriodicMemoryReviewer(
        store: store,
        askModel: (_, _, _) async =>
            '[{"op":"add","evidence":[{"message":0,"quote":"喜欢用番茄钟学习"}],"category":"preference","scope":"workspace","text":"喜欢用番茄钟学习","important":false,"expires":null,"targets":[]}]',
      );
      final reviewPolicy = MemoryPolicy(
        builtinEnabled: true,
        autoMemory: true,
        periodicReviewTurns: 5,
        providerUrl: 'https://api.example.com/v1',
        consents: consents,
        activeWorkspaceId: 'ws-1',
        activeSessionId: session.id,
      );
      final reviewRes = await reviewer.runIfDue(
        session: session,
        endpoint: (
          url: 'https://api.example.com/v1',
          model: 'm',
          key: 'k',
          effort: null,
        ),
        policy: reviewPolicy,
        currentPolicy: () => reviewPolicy,
      );
      expect(reviewRes.executed, isTrue);
      expect(reviewRes.savedCount, 0);
      expect(await store.load(), isEmpty);

      // 2. 自动记忆关闭时，模型工具不能擅自写入
      final policyAutoOff = MemoryPolicy(
        builtinEnabled: true,
        autoMemory: false,
        providerUrl: 'https://api.example.com/v1',
        consents: consents,
        activeWorkspaceId: 'ws-1',
      );
      final toolOut = jsonDecode(
        await executeMemoryTool(
          service: service,
          policy: policyAutoOff,
          name: 'update_memory',
          rawArgs: jsonEncode({
            'operations': [
              {'op': 'add', 'category': 'preference', 'text': '悄悄写入的偏好'},
            ],
          }),
        ),
      );
      expect(toolOut['error'], contains('evidence'));
      expect(await store.load(), isEmpty);

      // 3. 明确用户请求允许通过工具写入、检索、路径查看与带 revision 校验的撤销
      late PendingMemoryConfirmation pending;
      final toolAdd = jsonDecode(
        await executeMemoryTool(
          service: service,
          policy: policyAutoOff,
          name: 'update_memory',
          userText: '年底冲刺六级 600 分',
          onPendingConfirmation: (p) => pending = p,
          rawArgs: jsonEncode({
            'operations': [
              {
                'op': 'add',
                'category': 'goal',
                'path': 'study/english/cet6',
                'text': '年底冲刺六级 600 分',
                'evidence': '年底冲刺六级 600 分',
              },
            ],
          }),
        ),
      );
      expect(toolAdd['ok'], isFalse);
      expect(toolAdd['requires_confirmation'], isTrue);
      expect(await store.load(), isEmpty);
      expect(
        (await service.confirm(pending, policy: policyAutoOff)).ok,
        isTrue,
      );

      final paths = jsonDecode(
        await executeMemoryTool(
          service: service,
          policy: policyAutoOff,
          name: 'list_memory_paths',
          rawArgs: '{}',
        ),
      );
      expect(paths['paths']['study/english/cet6'], 1);

      final savedItem = (await store.load()).single;
      final edited = await store.updateItem(
        savedItem.copyWith(text: '年底冲刺六级 620 分'),
      );
      // 用旧 revision 撤销必须失败（防止覆盖新编辑）
      expect(
        await store.undoChange(
          itemId: savedItem.id,
          expectedRevision: savedItem.revision,
          previous: null,
        ),
        isFalse,
      );
      // 用当前 revision 撤销成功
      expect(
        await store.undoChange(
          itemId: edited.id,
          expectedRevision: edited.revision,
          previous: savedItem,
        ),
        isTrue,
      );
      expect((await store.load()).single.text, '年底冲刺六级 600 分');
    });
  });
}
