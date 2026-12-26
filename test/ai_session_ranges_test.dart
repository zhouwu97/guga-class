import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/chat_turn.dart';
import 'package:guga_schedule/features/ai/history_lookup.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/memory/periodic_review.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/task_recovery.dart';
import 'package:guga_schedule/features/ai/turn_input.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'fixtures/ai_c1_reader.dart' as c1;
import 'fixtures/m4_archive.dart';

const _origin = 'https://example.org';
const _endpoint = (url: '$_origin/v1', key: '', model: 'test', effort: null);
const _limits = TaskLimits(recovery: true);

void pair(ChatSession s, String text) {
  s.record('user', '练习记录 $text')
    ..['historyOrigin'] = _origin
    ..['reviewOrigin'] = _origin;
  s.record('assistant', '收到');
}

void bounds(ChatSession s, int a, int c) {
  expect([s.accessFrom, s.compactedTo, s.historyFrom], [a, c, c]);
  final data = s.toJson();
  expect(
    [data['accessFrom'], data['compactedTo'], data['boundary']],
    [a, c, c],
  );
}

void main() {
  late Directory root;
  late ChatStorage storage;
  late LocalTerm term;
  late ChatSession s;
  ChatStorage open() =>
      ChatStorage(root: root, keyProvider: () async => archiveKey);
  File file(String id) => File('${root.path}/$id.json');
  setUp(() async {
    root = await Directory('build').createTemp('ranges-');
    addTearDown(() => root.delete(recursive: true));
    storage = open();
    term = LocalTerm.create('测试学期');
    s = ChatSession(term.id);
  });
  ChatTurn start() {
    final turn = ChatTurn(
      target: s,
      budget: AgentBudget(policy: _limits),
      isCurrent: () => true,
      publish: (_) {},
      onTimeout: () => fail('超时'),
    );
    addTearDown(() => turn.finish(success: false));
    return turn;
  }

  Data legacy() => {
    'id': archiveId,
    'term': term.id,
    'messages': [
      {'role': 'user', 'content': '重置前'},
      {'role': 'assistant', 'content': '不可见'},
      {'role': 'user', 'content': '保留'},
      {'role': 'assistant', 'content': '回答'},
    ],
    'boundary': 2,
    'summary': '摘要',
    'storySummary': true,
    'provider': _origin,
  };
  Future<void> write(Data data, bool encrypted) async {
    if (encrypted) {
      await writeArchive(file(archiveId), data, chat: true);
    } else {
      await file(archiveId).writeAsString(jsonEncode(data));
    }
  }

  for (final encrypted in [false, true]) {
    test('T01 T02 旧文件有摘要也不能推断重置位置，惰性迁移 encrypted=$encrypted', () async {
      final data = legacy();
      await write(data, encrypted);
      final before = await file(archiveId).readAsBytes();
      final loaded = (await storage.list(null)).single;
      expect(await file(archiveId).readAsBytes(), before);
      bounds(loaded, 2, 2);
      expect(loaded.storySummary, isTrue);
      expect(loaded.summary, contains('摘要'));
      expect(jsonEncode(loaded.context), contains('摘要'));
      expect(jsonEncode(loaded.context), isNot(contains('重置前')));
      expect(loaded.inHistory(0), isFalse);
      await storage.save(loaded);
      bounds((await open().list(null)).single, 2, 2);
      bounds(ChatSession.read(data..remove('boundary')), 0, 0);
      bounds(ChatSession.read(data..['boundary'] = 0), 0, 0);
    });
    test('T04 异常边界保留本地消息，关闭全部历史且不自动覆写 encrypted=$encrypted', () async {
      for (final fields in <Data>[
        {'accessFrom': 0, 'boundary': 2},
        {'compactedTo': 2, 'boundary': 2},
        {'accessFrom': 0, 'compactedTo': 2},
        {'accessFrom': 1, 'compactedTo': 2, 'boundary': 1},
        {'accessFrom': 3, 'compactedTo': 2, 'boundary': 2},
        {'accessFrom': -1, 'compactedTo': 2, 'boundary': 2},
        {'accessFrom': 0, 'compactedTo': 7, 'boundary': 7},
        {'accessFrom': '0', 'compactedTo': 2, 'boundary': 2},
        {'accessFrom': null, 'compactedTo': 2, 'boundary': 2},
        {'accessFrom': 0, 'compactedTo': 2.0, 'boundary': 2},
        {'boundary': -1},
        {'boundary': null},
        {'boundary': 1.5},
        {'boundary': '2'},
      ]) {
        final data = {
          ...(legacy()..remove('boundary')),
          ...fields,
          'pendingTask': {'text': '不可恢复'},
        };
        await write(data, encrypted);
        final before = await file(archiveId).readAsBytes();
        final count = storage.invalidBoundaryReads;
        final loaded = (await storage.list(null)).single;
        expect(storage.invalidBoundaryReads, count + 1);
        expect(loaded.messages, legacy()['messages']);
        expect(loaded.context, isEmpty, reason: '$fields');
        expect(loaded.storySummary, isFalse);
        expect(loaded.pendingTask, isNull);
        bounds(loaded, 4, 4);
        await storage.migrateLegacySessions(stripInternalProtocol: (_) => '');
        expect(await file(archiveId).readAsBytes(), before);
        pair(loaded, '新问题');
        await storage.save(loaded);
        final saved = (await open().list(null)).single;
        bounds(saved, 4, 4);
        expect(saved.context, hasLength(2));
        final old = await c1.Archive(archiveKey).read(file(archiveId));
        expect(old.context, saved.context);
        expect(old.boundary, 4);
      }
    });
  }

  test('T03 T05 T06 新写 C1 真读、回查和重写，再升级只收紧', () async {
    pair(s, '重置前');
    s.reset();
    pair(s, '压缩前');
    s.compact(4, '有效摘要');
    pair(s, '可见');
    s.reviewedMessages = 0;
    await storage.save(s);
    final c1Store = c1.Archive(archiveKey);
    final old = await c1Store.read(file(s.id));
    expect(old.boundary, 4);
    expect(old.messages, hasLength(6));
    expect(old.context, hasLength(3));
    expect(old.contextFrom(0), hasLength(2));
    expect(jsonEncode(old.contextFrom(0)), isNot(contains('压缩前')));
    final text = jsonEncode(old.context);
    expect(text, contains('有效摘要'));
    expect(text, contains('可见'));
    expect(text, isNot(contains('重置前')));
    expect(text, isNot(contains('压缩前')));
    expect(c1.TurnHistory.recall(old, '练习记录', sceneStart: null), ['练习记录 可见']);
    expect(c1.reviewStart(old), 4);
    bounds((await open().list(null)).single, 2, 4);
    old.title = '旧版保存';
    await c1Store.save(file(s.id), old);
    final upgraded = (await open().list(null)).single;
    bounds(upgraded, 4, 4);
    expect(upgraded.title, '旧版保存');
    expect(upgraded.context, old.context);
  });

  test('T07 T08 T09 重置、重复压缩、再重置，原文、图像和回查始终受限', () async {
    pair(s, '第一次');
    s.compact(2, '已过期');
    s.reset();
    pair(s, '第二次');
    s.compact(4, '第二次摘要');
    pair(s, '第三次');
    s.compact(6, '第三次摘要');
    s.provider = _origin;
    s.messages[4].addAll({
      'hasImages': true,
      'images': [
        {'id': '旧图', 'w': 1, 'h': 1},
      ],
    });
    await storage.save(s);
    s = (await open().list(null)).single;
    bounds(s, 2, 6);
    expect(carriedImages(s, _origin), isEmpty);
    expect(s.context.single['content'], contains('第三次摘要'));
    expect(s.contextFrom(0), isEmpty);
    for (final index in [-1, 0, 1, 2, 4, 5, 6]) {
      expect(s.inHistory(index), isFalse);
    }
    pair(s, '可见');
    s.record('user', '继续');
    expect(lookupHistory(s, '练习记录 可见', sceneStart: 0)['priorUserStatements'], [
      '练习记录 可见',
    ]);
    expect(lookupHistory(s, '练习记录 第二次', sceneStart: 0)['priorUserStatements'], [
      '练习记录 第二次',
    ]);
    // 多词项打分下，其余可读记录也含“练习记录”，可能给出目录；重置区原文始终不可得。
    final reset = lookupHistory(s, '练习记录 第一次', sceneStart: 0);
    expect(jsonEncode(reset), isNot(contains('第一次')));
    expect(reset, isNot(contains('priorUserStatements')));
    expect(lookupHistory(s, '第一次', sceneStart: 0)['status'], '未找到');
    s.reset();
    bounds(s, 9, 9);
    expect(s.reviewedMessages, 9);
    expect(s.context, isEmpty);
    expect(s.provider, isNull);
  });

  test('T10 两种分支分别截断访问和压缩范围，切入摘要不恢复原文', () {
    pair(s, '不可见');
    s.reset();
    pair(s, '旧一');
    pair(s, '旧二');
    s.compact(6, '旧摘要', story: true);
    pair(s, '保留');
    s.provider = _origin;
    s.pendingTask = {'text': '任务'};
    for (final inPlace in [false, true]) {
      for (final k in [0, 1, 2, 4, 6, 8]) {
        final fork = s.forkBefore(k, inPlace: inPlace);
        expect(fork.id == s.id, inPlace);
        expect(fork.pendingTask, isNull);
        expect(fork.reviewedMessages, k);
        expect(fork.summary, k < 6 ? '' : '旧摘要');
        expect(fork.storySummary, k >= 6);
        expect(fork.provider, k < 6 ? null : _origin);
        expect(fork.contextFrom(0), hasLength(k > 6 ? k - 6 : 0));
        bounds(fork, k.clamp(0, 2), k.clamp(0, 6));
      }
    }
  });

  test('旧剧情在本会话从开场接续，退出后隔离，两者均不供整理和回查', () {
    final policy = MemoryPolicy(
      builtinEnabled: true,
      providerUrl: _endpoint.url,
      activeWorkspaceId: term.id,
      activeSessionId: s.id,
    );
    pair(s, '场景之前');
    pair(s, '营地开场');
    s.messages[2]['scene'] = 'enter';
    s.messages[3]['story'] = true;
    pair(s, '营地续篇');
    s.messages[4]['scene'] = 'story';
    s.messages[5]['story'] = true;
    for (final exited in [false, true]) {
      if (exited) {
        pair(s, '退出之后');
        s.messages[6]['scene'] = 'exit';
      }
      final old = ChatSession.read(s.toJson());
      final sent = jsonEncode(old.context);
      expect(sent, isNot(contains('场景之前')));
      expect(sent, exited ? isNot(contains('营地')) : contains('营地开场'));
      if (exited) expect(sent, contains('退出之后'));
      for (final i in [2, 4]) {
        expect(old.canRecallPair(i), isFalse);
        expect(
          PeriodicMemoryReviewer.original(old.messages[i], policy),
          isNull,
        );
        expect(old.legacySceneFrom(forRecall: true), greaterThan(i));
      }
    }
  });

  test('T12 周期整理按三个下限取材，等待时重置不得写回', () async {
    final policy = MemoryPolicy(
      builtinEnabled: true,
      providerUrl: _endpoint.url,
      activeWorkspaceId: term.id,
      activeSessionId: s.id,
      consents: ProviderConsentStore()
        ..record(_endpoint.url, ProviderConsentDecision.allowAlways),
      autoMemory: true,
      periodicReviewTurns: 5,
    );
    final store = MemoryStore(
      root: Directory('${root.path}/memory'),
      keyProvider: () async => archiveKey,
    );
    pair(s, '重置前');
    s.reset();
    pair(s, '压缩前');
    s.compact(4, '摘要');
    for (var i = 0; i < 5; i++) {
      pair(s, '第 $i 次');
    }
    var calls = 0;
    late String material;
    final reviewer = PeriodicMemoryReviewer(
      store: store,
      askModel: (_, _, prompt) async {
        calls++;
        material = prompt;
        s.reset();
        return '[]';
      },
    );
    for (final r in [0, 2, 4, 6, 99]) {
      s.reviewedMessages = r;
      expect(reviewer.shouldTrigger(s, policy), r < s.messages.length);
    }
    s.reviewedMessages = 0;
    final result = await reviewer.runIfDue(
      session: s,
      endpoint: _endpoint,
      policy: policy,
      currentPolicy: () => policy,
    );
    expect(calls, 1);
    expect(material, isNot(contains('重置前')));
    expect(material, isNot(contains('压缩前')));
    expect(material, contains('第 4 次'));
    expect(result.executed, isFalse);
    expect(s.reviewedMessages, 14);
    expect(await store.load(), isEmpty);
  });

  Future<Data> saveGoal(String question) async {
    final turn = start();
    final recovery = TaskRecovery(storage, turn, _endpoint, question, term)
      ..install();
    turn.run.start();
    s.record('user', question);
    turn.run.budget.model();
    await turn.run.beforeDispatch();
    turn.stop();
    turn.finish(success: false);
    return recovery.pending!;
  }

  test('T13 新格式重置再压缩后，纯目标和剩余预算可恢复', () async {
    pair(s, '重置前');
    s.reset();
    pair(s, '压缩前');
    s.compact(4, '有效摘要');
    pair(s, '可见');
    final task = await saveGoal('恢复问题');
    final saved = (await open().list(null)).single;
    bounds(saved, 2, 4);
    expect(saved.messages, s.messages);
    expect(saved.pendingTask, task);
    expect(saved.hasInterruptedTask, isFalse);
    final result = await TaskRecovery.inspect(saved, term, _endpoint, _limits);
    expect(result.question, '恢复问题');
    expect(result.budget.counts['modelRequests'], 1);
    expect(saved.forkBefore(6, inPlace: true).pendingTask, isNull);
    saved.reset();
    await storage.save(saved);
    expect((await open().list(null)).single.pendingTask, isNull);
  });

  test('T13 旧格式零边界保留纯目标，非零边界只接受可见的同一次中断', () async {
    s = ChatSession.read(legacy()..['boundary'] = 0);
    final task = await saveGoal('恢复问题');
    Future<ChatSession> loadOld(
      int boundary, {
      String? run,
      String text = '恢复问题',
    }) async {
      final data = legacy()
        ..['boundary'] = boundary
        ..['pendingTask'] = task;
      if (run != null) {
        data['messages'] = [
          ...data['messages'] as List,
          {'role': 'user', 'content': text, 'failed': true},
          {'role': 'assistant', 'content': '中断', 'failed': true, 'runId': run},
        ];
      }
      await write(data, true);
      return (await open().list(null)).single;
    }

    final zero = await loadOld(0);
    expect(
      (await TaskRecovery.inspect(zero, term, _endpoint, _limits)).question,
      '恢复问题',
    );
    final run = task['run'] as String;
    for (final rejected in [
      await loadOld(2),
      await loadOld(2, run: '错误运行'),
      await loadOld(2, run: run, text: '其他问题'),
      await loadOld(6, run: run),
    ]) {
      expect(rejected.pendingTask, isNull);
      expect(rejected.toJson(), isNot(contains('pendingTask')));
      await expectLater(
        TaskRecovery.inspect(rejected, term, _endpoint, _limits),
        throwsA(isA<AiEndpointException>()),
      );
    }
    final matched = await loadOld(2, run: run);
    expect(matched.hasInterruptedTask, isTrue);
    expect(
      (await TaskRecovery.inspect(matched, term, _endpoint, _limits)).question,
      '恢复问题',
    );
  });

  test('T13 新写纯目标经 C1 重写后按旧档拒绝，再保存只恢复新目标', () async {
    pair(s, '已压缩');
    s.compact(2, '摘要');
    final first = await saveGoal('首次任务');
    final oldStore = c1.Archive(archiveKey);
    final old = await oldStore.read(file(s.id));
    expect(old.boundary, 2);
    expect(old.pendingTask, first);
    old.title = '旧版重写';
    await oldStore.save(file(s.id), old);
    expect((await oldStore.read(file(s.id))).pendingTask, first);
    s = (await open().list(null)).single;
    bounds(s, 2, 2);
    expect(s.title, '旧版重写');
    expect(s.pendingTask, isNull);
    expect(await storage.newestEncrypted().toList(), isEmpty);
    await storage.save(s);
    s = (await open().list(null)).single;
    expect(s.pendingTask, isNull);
    final second = await saveGoal('新任务');
    final saved = (await open().list(null)).single;
    expect(saved.pendingTask, second);
    expect(
      (await TaskRecovery.inspect(saved, term, _endpoint, _limits)).question,
      '新任务',
    );
  });

  test('T13 拒绝旧恢复点时不能把原本排除的档案变成聊天证据', () async {
    await write({
      ...legacy(),
      'pendingTask': {'text': '不可恢复'},
    }, true);
    final loaded = (await storage.list(null)).single;
    expect(loaded.pendingTask, isNull);
    expect(loaded.toJson(), isNot(contains('pendingTask')));
    expect(await storage.newestEncrypted().toList(), isEmpty);
  });

  test('T15 重置立即生效，保存失败后同一存储也不从旧文件重取历史', () async {
    pair(s, '重置前');
    await storage.save(s);
    final source = (await storage.list(null)).single;
    final before = storage.historyRevision;
    source.reset();
    expect(storage.historyRevision, greaterThan(before));
    expect(await storage.newestEncrypted().toList(), isEmpty);
    // 占住原子写入的临时文件名，让本轮写入确定失败。
    final blocker = await Directory('${file(s.id).path}.tmp').create();
    await expectLater(
      storage.save(source),
      throwsA(isA<FileSystemException>()),
    );
    expect((await storage.list(null)).single.context, isEmpty);
    expect(await storage.newestEncrypted().toList(), isEmpty);
    await blocker.delete();
    pair(source, '重置后');
    await storage.save(source);
    final current = (await storage.newestEncrypted().toList()).single;
    bounds(current, 2, 2);
    expect(jsonEncode(current.context), contains('重置后'));
    expect(jsonEncode(current.context), isNot(contains('重置前')));
  });

  test('T14 回滚与副本保留双边界，重置使旧轮失效且不得回滚重置', () {
    pair(s, '清除');
    s.reset();
    pair(s, '压缩');
    s.compact(4, '摘要');
    pair(s, '提交');
    final turn = start();
    s.compact(6, '临时');
    s.record('user', '在途');
    turn.markSent();
    bounds(turn.committedCopy(), 2, 4);
    bounds(turn.interruptedCopy()!, 2, 4);
    turn.stop();
    turn.finish(success: false);
    bounds(s, 2, 4);
    final stale = start();
    s.record('user', '旧问题');
    stale.markSent();
    s.reset();
    expect(stale.active(), isFalse);
    expect(stale.interruptedCopy(), isNull);
    expect(stale.finish(success: true), isFalse);
    expect(s.context, isEmpty);
    bounds(s, 7, 7);
  });
}
