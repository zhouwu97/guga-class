import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/ai_settings.dart';
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/assistant.dart';
import 'package:guga_schedule/features/ai/components/card_state.dart';
import 'package:guga_schedule/features/ai/components/renderer.dart';
import 'package:guga_schedule/features/ai/generative_ui/renderer.dart';
import 'package:guga_schedule/features/ai/generative_ui/replay.dart';
import 'package:guga_schedule/features/ai/generative_ui/state.dart';
import 'package:guga_schedule/features/ai/generative_ui/svg_view.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/security/capabilities.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/turn_input.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'fixtures/m4_archive.dart';

// 只挂起第一次目录查询，后续读写仍走真实偏好队列和文件替换。
class _DelayedPrefs extends ChatStorage {
  _DelayedPrefs({required super.root});
  final writing = Completer<void>();
  final release = Completer<Directory>();

  @override
  Future<Directory> directory() {
    if (writing.isCompleted) return super.directory();
    writing.complete();
    return release.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory support;
  ChatStorage chats() => ChatStorage(
    root: Directory('${support.path}/ai_sessions'),
    keyProvider: () async => archiveKey,
  );
  MemoryStore memories() => MemoryStore(
    root: Directory('${support.path}/ai_memory'),
    keyProvider: () async => archiveKey,
  );
  setUp(() {
    support = Directory.systemTemp.createTempSync('m4-public-');
    FlutterSecureStorage.setMockInitialValues({});
  });
  tearDown(() => support.deleteSync(recursive: true));

  for (final changed in [false, true]) {
    final event = changed ? '替换前会话已变化' : '只撤回本轮回复';
    test('保存撤回结果与排队读取使用同一顺序 · $event', () async {
      final disk = chats();
      final chat = ChatSession('term')
        ..record('user', '问题')
        ..record('assistant', '先前的快照');
      await disk.save(chat);
      chat.messages.last['content'] = '待核对的正文';
      var checks = 0;
      final write = disk.saveWithSanitizer(
        chat,
        cancelBeforeCommit: () => ++checks == 1 || changed,
        replacementOnCancel: () {
          final copy = ChatSession.read(jsonDecode(jsonEncode(chat.toJson())));
          copy.messages.last['content'] = '已撤回';
          return copy;
        },
      );
      final queued = disk.list('term');
      await write;
      expect(checks, 2);
      final expected = changed ? '先前的快照' : '已撤回';
      expect((await queued).single.messages.last['content'], expected);
      expect(
        (await chats().list('term')).single.messages.last['content'],
        expected,
      );
    });
  }

  test('撤回内容不能取自其他会话', () async {
    final disk = chats();
    final chat = ChatSession('term')..record('user', '旧问题');
    await disk.save(chat);
    await expectLater(
      disk.saveWithSanitizer(
        chat,
        cancelBeforeCommit: () => true,
        replacementOnCancel: () => ChatSession('term')..record('user', '别的问题'),
      ),
      throwsStateError,
    );
    final reopened = (await chats().list('term')).single;
    expect(reopened.id, chat.id);
    expect(reopened.messages.single['content'], '旧问题');
  });

  test('B2 旧档没有状态，坏记录、跨档、改删、重置和压缩均整体失效', () async {
    final s = ChatSession('term');
    final route = StateUpdate.digest(['local', 'route']);
    final scope = StateUpdate.digest(['same scope']);
    final memory = ChatSession('m').id;
    for (var i = 0; i < 2; i++) {
      final index = s.messages.length;
      s.record('user', '问题$i');
      s.record('assistant', '回答$i');
      s.stateUpdates = [
        ...s.stateUpdates,
        StateUpdate.capture(
          s,
          index: index,
          route: route,
          scope: scope,
          calendar: '第$i周',
          related: i == 0 ? {memory: 1} : const {},
          rendered: '私密资料$i',
        ),
      ];
    }
    final json = s.toJson();
    expect(jsonEncode(json['stateUpdates']), isNot(contains('私密资料')));
    expect(jsonEncode(json['stateUpdates']), isNot(contains('问题0')));
    expect(jsonEncode(json['stateUpdates']), contains(memory));
    await chats().save(s);
    final saved = (await chats().list('term')).single;
    expect(saved.toJson()['stateUpdates'], s.toJson()['stateUpdates']);
    expect(saved.stateUpdates.map((u) => u.index), [0, 2]);
    expect(saved.stateUpdates.first.related, {memory: 1});
    final point = ChatCheckpoint(saved);
    saved.stateUpdates = const [];
    point.rollback();
    expect(saved.stateUpdates, hasLength(2));
    for (final damage in <void Function(Data)>[
      (a) => a.remove('stateUpdates'),
      (a) => a['stateUpdates'] = 'broken',
      (a) => a['id'] = ChatSession('term').id,
      (a) => a['term'] = 'other',
      (a) => a['stateUpdates'][1]['v'] = 99,
      (a) => a['stateUpdates'][1]['index'] = 0,
      (a) => a['stateUpdates'][0]['related'][memory] = 2,
      (a) => a['stateUpdates'].removeAt(0),
      (a) => a['messages'][0]['content'] = '另一个问题',
      (a) => a['messages'][2]['sentAt']++,
      (a) => a['messages'].removeRange(0, 2),
    ]) {
      final data = jsonDecode(jsonEncode(json)) as Data;
      damage(data);
      final copy = ChatSession.read(data);
      expect(copy.stateUpdates, isEmpty);
      expect(copy.toJson(), isNot(contains('stateUpdates')));
      expect(copy.messages, isNotEmpty);
    }
    final replaced = saved.forkBefore(2, inPlace: true);
    expect(replaced.stateUpdates.single.index, 0);
    expect(replaced.stateUpdates.single.related, {memory: 1});
    expect(replaced.stateUpdates.single.matches(replaced), isTrue);
    expect(saved.forkBefore(1, inPlace: true).stateUpdates, isEmpty);
    expect(saved.forkBefore(2).stateUpdates, isEmpty);
    saved.compact(2, '摘要');
    expect(saved.stateUpdates, isEmpty);
    saved.discardSummary();
    expect(saved.stateUpdates, isEmpty);
    s.reset();
    expect(s.toJson(), isNot(contains('stateUpdates')));
  });

  testWidgets('M4 S2 旧加密会话迁移、23 张 JSONL 图、SVG 和业务卡回放再存取', (t) async {
    final expected = earlyChat();
    final rows = expected['messages'] as List;
    final disk = File('${chats().root!.path}/$archiveId.json');
    void verify(ChatSession chat) {
      expect(chat.messages, hasLength(52));
      for (final (i, message) in chat.messages.indexed) {
        expect(message, rows[i], reason: '消息 $i');
      }
      expect(
        chat.toJson()
          ..remove('messages')
          ..remove('updated'),
        Map.of(expected)
          ..['accessFrom'] = expected['boundary']
          ..['compactedTo'] = expected['boundary']
          ..remove('messages')
          ..remove('updated'),
      );
    }

    final chat = (await t.runAsync(() async {
      await writeArchive(disk, expected, chat: true);
      final origin = (await chats().list('term-01')).single;
      verify(origin);
      await ChatStorage.initializeMemoryDefaults(support);
      final report = await chats().migrateLegacySessions(
        stripInternalProtocol: aiBuiltinEnabled ? visibleReply : null,
      );
      expect([report.scanned, report.migrated, report.failed], [1, 1, 0]);
      rows[1]['memories'].single.remove('text');
      final result = (await chats().list('term-01')).single;
      verify(result);
      expect(result.updated, archiveDate);
      return result;
    }))!;
    final encrypted = disk.readAsBytesSync();
    final term = LocalTerm('ws', chat.term, '教学', '秋季', DateTime(2026));
    final cards = CardStateStore.ephemeral();
    addTearDown(cards.dispose);
    final registry = GugaUiStateRegistry();
    for (final (i, m) in chat.messages.indexed) {
      if (m['role'] != 'assistant' || i == 1) continue;
      expect(isReadOnlyReplay(m), isTrue);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SizedBox(
                width: 320,
                child: Answer(
                  m['content'],
                  key: ValueKey(i),
                  uiLanguage: savedUiLanguage(m['uiLanguage']),
                  uiBuilder: (raw, index, streaming, fallback) => replayFigure(
                    body: raw,
                    scope: '$archiveId/$i/$index',
                    term: term,
                    capabilities: AiCapabilityPolicy.allowAll,
                    registry: registry,
                    cards: cards,
                    fallback: fallback,
                    draft: null,
                  ),
                  cardBuilder: (raw, fallback) => GugaCardRenderer(
                    raw: raw,
                    term: term,
                    state: cards,
                    fallback: fallback,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      if (i == 51) {
        expect(find.text('出门清单'), findsOneWidget);
        expect(find.text('带水杯'), findsOneWidget);
      } else if (i == 49) {
        expect(find.byType(SvgDiagramCard), findsOneWidget);
      } else {
        expect(find.byType(GugaUiRenderer), findsOneWidget);
        expect(find.textContaining('图解暂时无法显示'), findsNothing);
      }
    }
    expect(disk.readAsBytesSync(), orderedEquals(encrypted));
    verify(chat);
    await t.runAsync(() async {
      await chats().saveWithSanitizer(
        chat,
        stripInternalProtocol: aiBuiltinEnabled ? visibleReply : null,
      );
      final json = jsonDecode(await disk.readAsString()) as Map;
      expect(
        json.keys,
        unorderedEquals(['v', 'enc', 'id', 'nonce', 'ct', 'mac']),
      );
      expect(json['enc'], 'aes-256-gcm');
      expect(json['v'], 2);
      expect(disk.readAsBytesSync(), isNot(orderedEquals(encrypted)));
      final reopened = (await chats().list('term-01')).single;
      verify(reopened);
      expect(reopened.updated, chat.updated);
      expect((await chats().migrateLegacySessions()).migrated, 0);
    });
  });

  test('M4 S2 加密 v1 记忆、墓碑、遗忘边界升级为 v2 后逐节点一致', () async {
    final clock = DateTime.fromMillisecondsSinceEpoch(archiveDate + 10000);
    final file = await memories().file();
    await writeArchive(file, earlyMemory);
    Future<MemoryLoadResult> check() async {
      final record = await memories().loadDetailed(now: clock);
      expect(record.status, MemoryStoreStatus.ok);
      expect(record.items.single.toJson(), {
        ...oldPreference,
        'schemaVersion': 2,
        'type': 'user',
        'path': 'user/preferences',
        'scope': 'global',
        'confidence': 1.0,
        'revision': 1,
      });
      expect(record.tombstones.single.toJson(), oldTombstone);
      expect(record.reviewAfter, archiveDate);
      return record;
    }

    final loaded = await check();
    await memories().commitImported(loaded.items, now: clock);
    final data = jsonDecode(await file.readAsString());
    expect(data['v'], 2);
    expect(data['enc'], 'aes-256-gcm');
    expect(data.keys, unorderedEquals(['v', 'enc', 'nonce', 'ct', 'mac']));
    await check();
  });

  test('M4 S3 慢写入时只有同一实例的偏好读取会等待引导标记落盘', () async {
    const before = {'pet': 'off', 'auto_memory': true};
    const after = {...before, 'memory_guide_seen': true};
    await chats().savePrefs(before);
    final storage = _DelayedPrefs(root: chats().root!);
    final write = storage.savePrefs(after);
    await storage.writing.future;
    final queued = storage.prefs();
    try {
      expect(await chats().prefs(), before);
    } finally {
      storage.release.complete(storage.root!);
      await write;
    }
    expect(await queued, after);
    expect(await chats().prefs(), after);
  });

  for (final setting in [true, false, null]) {
    if (aiBuiltinEnabled) {
      testWidgets('M4 S3 对话页读取旧 autoMemory=$setting，引导落盘不改原值', (t) async {
        final storage = chats();
        final prefs = {
          'pet': 'off',
          if (setting != null) 'auto_memory': setting,
        };
        await t.runAsync(() async {
          await storage.savePrefs(prefs);
          await ChatStorage.initializeMemoryDefaults(support);
        });
        final store = WorkspaceStore(File('${support.path}/workspace.json'))
          ..book = Workbook.initial();
        addTearDown(store.dispose);
        await t.pumpWidget(
          MaterialApp(
            home: AssistantPage(
              store,
              storage: storage,
              memoryStore: memories(),
              cardStateStore: CardStateStore.ephemeral(),
            ),
          ),
        );
        final guide = find.textContaining(
          setting == true ? '自动记忆已开启' : '自动记忆已关闭',
        );
        for (var n = 0; n < 60 && guide.evaluate().isEmpty; n++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await t.pump(const Duration(milliseconds: 20));
        }
        expect(guide, findsOneWidget);
        await t.pumpWidget(const SizedBox());
        // 页面异步保存引导状态。先等它自己的偏好队列，期间让文件 I/O
        // 和组件测试的微任务都能推进，再用独立实例验证真实落盘内容。
        var drained = false;
        final queued = storage.prefs().whenComplete(() => drained = true);
        // 推进初次挂载的 200 毫秒计时器，不以这个时长判断是否写完。
        await t.pump(const Duration(milliseconds: 200));
        while (!drained) {
          await t.pump();
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
        }
        expect(await queued, {...prefs, 'memory_guide_seen': true});
        expect(await t.runAsync(chats().prefs), {
          ...prefs,
          'memory_guide_seen': true,
        });
      });
    }
    test('M4 S3 升级保留 autoMemory=$setting、授权、接口、模型与窗口', () async {
      const first = {
        'url': 'https://example.invalid/gw/v1',
        'key': 'fake-public',
        'model': 'sample',
        'effort': 'high',
        'limit': 48000,
        'customLimit': true,
        'taskLimits': {
          'sample': {'window': 40000},
        },
        'web_mode': 'off',
      };
      const second = {
        'url': 'https://other.invalid/v1',
        'key': 'second',
        'model': 'old',
        'limit': 32000,
        'customLimit': true,
      };
      FlutterSecureStorage.setMockInitialValues({
        'ai.profiles': jsonEncode([first, second]),
      });
      final prefs = {
        if (setting != null) 'auto_memory': setting,
        'memory_enabled': false,
        'periodic_review_turns': 8,
        'pet': 'off',
        'provider_consents': {
          'chatMemory': {'https://example.invalid': 'deny'},
        },
      };
      await chats().savePrefs(prefs);
      for (var i = 0; i < 2; i++) {
        await ChatStorage.initializeMemoryDefaults(support);
        final restored = await chats().prefs();
        expect(restored, prefs);
        expect(restored['auto_memory'] == true, setting == true);
        final profiles = await AiProfiles.load();
        expect(profiles.endpoint, (
          url: first['url'],
          model: first['model'],
          effort: 'high',
          key: first['key'],
        ));
        expect(Map.of(profiles.active)..remove('observations'), first);
        expect(profiles.items.last, second);
        expect(profiles.limit, 48000);
        expect(profiles.effectiveWindow, 40000);
        await profiles.persist();
        await chats().savePrefs(restored);
      }
    });
  }
  test('M4 S3 早期分键接口加载、迁移到 profiles 并重开', () async {
    FlutterSecureStorage.setMockInitialValues({
      'ai.url': 'https://old.invalid/v1',
      'ai.model': 'earlier',
      'ai.effort': 'medium',
      'ai.key': 'public-example',
    });
    final old = await AiProfiles.load();
    expect(old.endpoint, (
      url: 'https://old.invalid/v1',
      model: 'earlier',
      effort: 'medium',
      key: 'public-example',
    ));
    await old.persist();
    expect((await AiProfiles.load()).endpoint, old.endpoint);
  });
}
