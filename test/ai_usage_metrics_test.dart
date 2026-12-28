import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/decision_diagnostics.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/memory/periodic_review.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/session.dart';

import 'ai_loopback.dart';

void main() {
  test('DecisionDiagnostics 未上报用量时省略 token 字段，不写 0', () {
    final diag = DecisionDiagnostics()
      ..summaryPreparedCount = 2
      ..summaryUsedCount = 1
      ..summaryUnusedRequests = 1
      ..summaryUnusedUnknownRequests = 1;
    final snap = diag.snapshot;
    expect(snap['summaryPreparedCount'], 2);
    expect(snap['summaryUsedCount'], 1);
    expect(snap['summaryUnusedRequests'], 1);
    expect(snap['summaryUnusedUnknownRequests'], 1);
    expect(snap, isNot(contains('summaryUnusedTokens')));
    expect(snap, isNot(contains('summaryUnusedInputTokens')));
    expect(snap, isNot(contains('summaryUnusedOutputTokens')));

    diag
      ..summaryUnusedTokens = 320
      ..summaryUnusedInputTokens = 250
      ..summaryUnusedOutputTokens = 70;
    final reported = diag.snapshot;
    expect(reported['summaryUnusedTokens'], 320);
    expect(reported['summaryUnusedInputTokens'], 250);
    expect(reported['summaryUnusedOutputTokens'], 70);
  });

  group('PeriodicMemoryReviewer 用量统计', () {
    late Directory dir;
    late MemoryStore store;
    late ProviderConsentStore consents;
    late ModelLoopback model;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('guga_usage_metrics_');
      addTearDown(() => dir.delete(recursive: true));
      store = MemoryStore(
        root: dir,
        keyProvider: () async => List<int>.filled(32, 7),
      );
      consents = ProviderConsentStore();
      model = await ModelLoopback.start();
    });

    MemoryPolicy buildPolicy(ChatSession session) {
      consents.record(model.endpoint.url, ProviderConsentDecision.allowAlways);
      return MemoryPolicy(
        builtinEnabled: true,
        incognito: false,
        memoryEnabled: true,
        autoMemory: true,
        referenceChats: true,
        credentials: const {},
        periodicReviewTurns: 1,
        providerUrl: model.endpoint.url,
        consents: consents,
        activeWorkspaceId: session.term,
        activeSessionId: session.id,
      );
    }

    ChatSession buildSession(AiEndpoint e) {
      final origin = normalizeApiOrigin(e.url);
      final s = ChatSession('term-1')..provider = origin;
      final q = s.record('user', '我平时喜欢早晨慢跑');
      q['sentAt'] = DateTime.utc(2026, 12, 20, 8).millisecondsSinceEpoch;
      q['reviewOrigin'] = origin;
      s.record('assistant', '好的。');
      return s;
    }

    Future<PeriodicReviewResult> runOnce(Map<String, dynamic> body) async {
      model.replies.add((r) {
        r.headers.contentType = ContentType.json;
        r.write(jsonEncode(body));
      });
      final session = buildSession(model.endpoint);
      final policy = buildPolicy(session);
      final reviewer = PeriodicMemoryReviewer(store: store);
      return HttpOverrides.runWithHttpOverrides(
        () => reviewer.runIfDue(
          session: session,
          endpoint: model.endpoint,
          policy: policy,
          currentPolicy: () => policy,
          now: DateTime.utc(2026, 12, 20, 9),
        ),
        LoopbackHttp(),
      );
    }

    test('拆分用量时记录输入、输出与总量，未知请求数为 0', () async {
      final result = await runOnce({
        'choices': [
          {
            'message': {'content': '[]'},
          },
        ],
        'usage': {
          'prompt_tokens': 120,
          'completion_tokens': 30,
          'total_tokens': 150,
        },
      });
      expect(result.executed, isTrue);
      expect(result.usage['inputTokens'], 120);
      expect(result.usage['outputTokens'], 30);
      expect(result.reportedTokens, 150);
      expect(result.unknownRequests, 0);
    });

    test('仅有 total_tokens 时仍记录总量且不标未知', () async {
      final result = await runOnce({
        'choices': [
          {
            'message': {'content': '[]'},
          },
        ],
        'usage': {'total_tokens': 88},
      });
      expect(result.executed, isTrue);
      expect(result.reportedTokens, 88);
      expect(result.usage['inputTokens'], isNull);
      expect(result.usage['outputTokens'], isNull);
      expect(result.unknownRequests, 0);
    });

    test('接口未返回用量时记为未知（null 且 unknownRequests=1），不记 0', () async {
      final result = await runOnce({
        'choices': [
          {
            'message': {'content': '[]'},
          },
        ],
      });
      expect(result.executed, isTrue);
      expect(result.reportedTokens, isNull);
      expect(result.usage['reportedTokens'], isNull);
      expect(result.usage['inputTokens'], isNull);
      expect(result.usage['outputTokens'], isNull);
      expect(result.unknownRequests, 1);
    });
  });
}
