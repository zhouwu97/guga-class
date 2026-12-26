import 'package:guga_schedule/features/ai/memory/memory_evidence.dart';
import 'package:guga_schedule/features/ai/memory/memory_filter.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/memory/memory_model.dart';
import 'package:guga_schedule/features/ai/memory/memory_protocol.dart';
import 'package:guga_schedule/features/ai/memory/memory_service.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/memory/periodic_review.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/session.dart';

const _endpoint = (
  url: 'https://model.example/v1',
  model: 'model',
  key: '',
  effort: null,
);
const _old = '我喜欢先听音频再做笔记';
const _fresh = '我习惯用纸质词典学习';

String _proposal(
  List<String> facts, {
  String category = 'preference',
  int message = 0,
}) => jsonEncode([
  for (final text in facts)
    {
      'op': 'add',
      'evidence': [
        {'message': message, 'quote': text},
      ],
      'text': text,
      'category': category,
      'scope': 'workspace',
      'targets': <int>[],
      'important': false,
      'expires': null,
    },
]);

void main() {
  final t0 = DateTime.utc(2026, 1, 9),
      t1 = DateTime.utc(2026, 2, 10),
      t2 = DateTime.utc(2026, 8, 1);
  late Directory dir;
  late MemoryStore store;
  MemoryStore reopen() =>
      MemoryStore(root: dir, keyProvider: () async => List.filled(32, 37));
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('guga-retention');
    addTearDown(() => dir.delete(recursive: true));
    store = reopen();
  });

  MemoryPolicy policy(ChatSession session) => MemoryPolicy(
    builtinEnabled: true,
    autoMemory: true,
    periodicReviewTurns: 1,
    providerUrl: _endpoint.url,
    activeSessionId: session.id,
    activeWorkspaceId: session.term,
    consents: ProviderConsentStore()
      ..record(_endpoint.url, ProviderConsentDecision.allowAlways),
  );

  void say(ChatSession s, String value, DateTime when) {
    s.record('user', value)
      ..['reviewOrigin'] = 'https://model.example'
      ..['sentAt'] = when.millisecondsSinceEpoch;
    s.record('assistant', '已收到');
  }

  Future<PeriodicReviewResult> review(
    ChatSession s,
    Future<String> Function(String) answer,
  ) =>
      PeriodicMemoryReviewer(
        store: store,
        askModel: (_, _, prompt) => answer(prompt),
      ).runIfDue(
        session: s,
        endpoint: _endpoint,
        policy: policy(s),
        currentPolicy: () => policy(s),
        now: t2,
      );

  Future<MemoryItem> create() async => (await store.upsert(
    MemoryDraft(
      category: MemoryCategory.preference,
      text: _old,
      source: MemorySource.auto,
      evidence: MemoryEvidence(
        sessionId: 'first',
        quote: _old,
        timestamp: t0.millisecondsSinceEpoch,
      ),
    ),
    sessionId: 'first',
    now: t0,
  )).saved!;

  test('删除标记过期与设备重启后，旧会话不会以改写或不同作用域重建记忆，仍可收录新证据', () async {
    final item = await create();
    await store.removeBySession('first', now: t1);
    store = reopen();
    final state = await store.loadDetailed(now: t2);
    expect(state.tombstones, isEmpty);
    expect(state.reviewAfter, t1.millisecondsSinceEpoch);
    expect(
      await store.undoChange(
        itemId: item.id,
        expectedRevision: item.revision,
        previous: item,
      ),
      isFalse,
    );
    final session = ChatSession('another');
    say(session, _old, t0);
    say(session, _fresh, t2);
    String? request;
    final result = await review(session, (prompt) async {
      request = prompt;
      return _proposal(['喜欢先听音频再做笔记', _fresh, _fresh], message: 2);
    });
    expect(request, isNot(contains(_old)));
    expect(request, contains(_fresh));
    expect(result.savedCount, 1);
    final saved = (await store.load()).single;
    expect(saved.evidence?.timestamp, t2.millisecondsSinceEpoch);
    expect(saved.evidence?.messageId, 'm2');
    expect(saved.evidence?.sessionId, session.id);
    expect(saved.evidence?.quote, _fresh);
    expect(saved.revision, 1);
    expect(saved.history, isEmpty);
    expect(
      (await reopen().loadDetailed()).reviewAfter,
      t1.millisecondsSinceEpoch,
    );
  });

  test('整理请求期间清空，迟到结果和旧预览都不能落盘，后续整理跳过旧话', () async {
    final s = ChatSession('same');
    say(s, _old, t0);
    final service = MemoryService(store: store);
    final delayed = await service.applyToolOperations(
      policy: policy(s),
      operations: [
        {'op': 'add', 'category': 'preference', 'text': _old, 'evidence': _old},
      ],
      userText: _old,
      external: true,
      now: t1,
    );
    expect(delayed.requiresConfirmation, isTrue);
    final reviewResult = await review(s, (_) async {
      await store.clearAll(now: t1);
      return _proposal([_old]);
    });
    expect(reviewResult.savedCount, 0);
    expect(
      (await service.confirm(
        delayed.pendingConfirmation!,
        policy: policy(s),
        now: t1,
      )).ok,
      isFalse,
    );
    store = reopen();
    final other = ChatSession('other');
    say(other, _old, t0);
    var sent = 0;
    await review(other, (_) async {
      sent++;
      return _proposal([_old]);
    });
    expect(sent, 0);
    expect(await store.load(), isEmpty);
    expect(await (await store.snapshotFile()).exists(), isFalse);
  });

  test('按真实时间处理互相冲突的作息，过时的跨会话证据不能回滚纠正', () async {
    const before = '我工作日早上七点起床';
    const after = '我工作日早上八点起床';
    final s = ChatSession('t');
    say(s, before, t0);
    say(s, after, t1);
    final result = await review(
      s,
      (_) async => _proposal([after], category: 'routine', message: 2),
    );
    expect(result.savedCount, 1);
    final latest = (await store.load()).single;
    expect(latest.text, after);
    expect(latest.evidence?.timestamp, t1.millisecondsSinceEpoch);
    final updated = await store.updateItem(
      latest.copyWith(text: '工作日六点起床'),
      now: t2,
    );
    expect(updated.evidence?.quote, isNull);
    final other = ChatSession('t');
    say(other, after, t1);
    expect(
      (await review(
        other,
        (_) async => _proposal([after], category: 'routine'),
      )).savedCount,
      0,
    );
    expect((await store.load()).single.text, updated.text);
  });

  test('原句携带私人凭据时不收录，原话在请求中被编辑后也不能写入', () async {
    final s = ChatSession('t');
    const sensitive = '$_old，学号为123456789';
    expect(containsSensitiveMemory(sensitive), isTrue);
    say(s, sensitive, t0);
    say(s, _fresh, t1);
    String? sent;
    final res = await review(s, (prompt) async {
      sent = prompt;
      s.messages[2]['content'] = '撤回';
      return _proposal([_fresh], message: 2);
    });
    expect(sent, contains(_fresh));
    expect(sent, isNot(contains('123456789')));
    expect(res.executed, isFalse);
    expect(s.reviewedMessages, 0);
    expect(await store.load(), isEmpty);
  });

  test('同次说出的不同条件各自保留，不以共有词语重建错误事实', () async {
    final s = ChatSession('t');
    const a = '工作日早上我习惯在吃早餐之前起床', b = '周末早上我习惯在吃早餐之前起床';
    say(s, '$a。$b。', t0);
    final result = await review(
      s,
      (_) async => _proposal([a, b], category: 'routine'),
    );
    expect(result.savedCount, 2);
    expect(
      (await store.load()).map((item) => item.evidence?.quote),
      unorderedEquals([a, b]),
    );
    expect(
      alignedQuote('I prefer reading to hiking', 'I prefer hiking to reading.'),
      isNull,
    );
    expect(
      alignedQuote('I prefer hiking to reading.', 'I prefer hiking to reading'),
      isNotNull,
    );
    expect(alignedQuote('My friend prefers tea.', 'I prefer tea'), isNull);
    expect(alignedQuote('我喜欢在图书馆学习', '我的朋友喜欢在图书馆学习。'), isNull);
    expect(alignedQuote('我喜欢量子力学', '我喜欢量子力矩。'), isNull);
    expect(declinesMemoryStorage("Don't store this. I prefer tea."), isTrue);
  });

  test('撤销自动新增也清理快照，旧证据不可复活，新确认允许重新记住', () async {
    final added = await create();
    expect(
      await store.undoChange(
        itemId: added.id,
        expectedRevision: added.revision,
        now: t1,
      ),
      isTrue,
    );
    expect(await (await store.snapshotFile()).exists(), isFalse);
    final stale = await store.upsert(
      MemoryDraft(
        category: MemoryCategory.preference,
        text: '喜欢先听音频再做笔记',
        source: MemorySource.auto,
        evidence: MemoryEvidence(
          sessionId: 'elsewhere',
          quote: '喜欢先听音频再做笔记',
          timestamp: t0.millisecondsSinceEpoch,
        ),
      ),
      now: t2,
    );
    expect(stale.blockedByTombstone, isTrue);
    final manual = await store.upsert(
      const MemoryDraft(
        category: MemoryCategory.preference,
        text: _old,
        source: MemorySource.explicit,
      ),
      now: t2,
    );
    expect(manual.saved?.text, _old);
  });
}
