import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/ai_settings.dart';
import 'package:guga_schedule/edition.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/chat_dispatch.dart';
import 'package:guga_schedule/features/ai/chat_turn.dart';
import 'package:guga_schedule/features/ai/files/document.dart';
import 'package:guga_schedule/features/ai/generative_ui/state.dart';
import 'package:guga_schedule/features/ai/memory/memory_service.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/turn_input.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'ai_loopback.dart';

// 使用正式配置和派发流程。只把接收端换成本机回环，不存储接口画像。
class _Profiles extends AiProfiles {
  _Profiles(
    this.endpoint, {
    int? limit,
    int? verified,
    int? feedback,
    int? input,
  }) : super([
         {
           'web_mode': 'off',
           'model': endpoint.model,
           if (limit != null) ...{'limit': limit, 'customLimit': true},
           'taskLimits': {
             endpoint.model: {
               if (verified != null) 'window': verified,
               if (input != null) 'input': input,
             },
           },
           if (feedback != null)
             'observations': {
               ModelAdapter.identity(endpoint): {'feedbackWindow': feedback},
             },
         },
       ]);
  @override
  final AiEndpoint endpoint;
  @override
  Future<void> remember(AiEndpoint e, ModelAdapter adapter) async {}
}

void main() {
  test('未核实的设置同时说明普通窗口和整份 PDF 允许的首包窗口，低反馈不被放大', () {
    final summary = AiProfiles.windowSummary(258000, 0);
    expect(summary, contains('普通对话'));
    expect(summary, contains('整份 PDF'));
    expect(summary, contains('优先尝试 258K'));
    expect(
      AiProfiles.windowSummary(258000, 0, feedback: 64000),
      contains('优先尝试 64K'),
    );
    expect(
      AiProfiles.windowSummary(258000, 0, feedback: 8192),
      isNot(contains('优先尝试 258K')),
    );
    expect(
      AiProfiles.windowSummary(258000, 32000),
      isNot(contains('优先尝试 258K')),
    );
  });
  if (!fullEdition) return;
  late ModelLoopback model;
  final rendered = <int>[];
  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    rendered.clear();
    model = await ModelLoopback.start();
  });

  Future<void> send(
    _Profiles settings, {
    bool history = false,
    int requests = 9,
  }) async {
    final term = LocalTerm.create('本地');
    final chat = ChatSession(term.id);
    if (history) {
      for (var i = 0; i < 4; i++) {
        chat.record('user', '问题 $i');
        chat.record('assistant', '说明 $i');
      }
    }
    final source =
        SelectedDocument.restore({
          'unit': '页',
          'parts': [
            for (var i = 1; i <= 47; i++) [i, '首行-$i\n${'资料' * 300}\n末行-$i'],
          ],
        }).withPageReader((n) async {
          rendered.add(n);
          return Uint8List.fromList([255, 216, n, 255, 217]);
        });
    final input = TurnInput.prepare(
      session: chat,
      input: '按资料讲解',
      profiles: settings,
      files: [
        (name: '讲义.pdf', content: source, image: null, mime: null, view: null),
      ],
      disabled: const {},
      notice: fail,
    )!..approveFullPdfText();
    final policy = MemoryPolicy(
      memoryEnabled: false,
      activeSessionId: chat.id,
      activeWorkspaceId: term.id,
      providerUrl: settings.endpoint.url,
    );
    final budget = AgentBudget(
      policy: settings.taskLimits,
      requestLimit: requests,
    );
    final turn = HttpOverrides.runWithHttpOverrides(
      () => ChatTurn(
        target: chat,
        budget: budget,
        isCurrent: () => true,
        publish: (_) {},
        onTimeout: () => fail('不应超时'),
      ),
      LoopbackHttp(),
    );
    turn.client.findProxy = (_) => 'DIRECT';
    addTearDown(turn.stop);
    final dispatch = ChatDispatch(
      turn: turn,
      input: input,
      settings: settings,
      endpoint: settings.endpoint,
      term: term,
      policy: policy,
      service: MemoryService(store: MemoryStore()),
      figures: GugaUiStateRegistry(),
      cards: () => null,
    );
    final ok = await dispatch.execute(
      allowTavily: false,
      autoCompact: history,
      previousUsage: history ? 28000 : null,
      informRecipient: () async => false,
      approveContext: (_) async => false,
      onSent: turn.markSent,
      notice: fail,
      currentPolicy: () => turn.active() ? policy : null,
    );
    expect(turn.finish(success: ok), isTrue);
    expect(budget.counts['modelRequests'], model.bytes.length);
    expect(jsonEncode(chat.messages), isNot(contains('末行-47')));
    expect(jsonEncode(chat.messages), isNot(contains('data:image/jpeg')));
    expect(rendered, List.generate(47, (i) => i + 1));
  }

  void answerBatches() {
    for (var i = 0; i < 6; i++) {
      model.replies.add((r) {
        final parts = model.bodies.last['messages'].last['content'];
        if (parts is! List) {
          r.write(model.encode(ModelLoopback.answer('非图文请求')));
          return;
        }
        final rows =
            jsonDecode((parts.first['text'] as String).split('\n').last)
                as List;
        r.write(
          model.encode(
            ModelLoopback.answer(
              jsonEncode({
                'pages': [
                  for (final row in rows)
                    {
                      'file': row['file'],
                      'page': row['page'],
                      'note': '摘记',
                      'imageRead': true,
                    },
                ],
              }),
            ),
          ),
        );
      });
    }
    model.reply('参考摘记作答');
  }

  for (final history in [false, true]) {
    test('整份 PDF 正式派发 · 默认 258K 直发，无需填写任务窗口，自动压缩 $history', () async {
      final settings = _Profiles(model.endpoint);
      expect(settings.limit, 258000);
      expect(settings.effectiveWindow, 32000);
      model.reply('参考原图作答');
      await send(settings, history: history);
      final parts = model.bodies.single['messages'].last['content'] as List;
      final prompt = jsonEncode(model.bodies.single['messages']);
      for (final guidance in ['默认逐题即时判分', '模拟考试', '交卷后']) {
        expect(prompt.contains(guidance), isTrue, reason: guidance);
      }
      expect(parts.length, 48);
      final rows =
          jsonDecode((parts.first['text'] as String).split('\n').last) as List;
      expect(rows.length, 47);
      for (final (i, row) in rows.indexed) {
        expect(row['page'], i + 1);
        expect(row['text'], endsWith('末行-${i + 1}'));
        expect(
          base64Decode(
            (parts[i + 1]['image_url']['url'] as String).split(',').last,
          )[2],
          i + 1,
        );
      }
      expect(settings.effectiveWindow, 32000);
    });
  }
  for (final source in ['配置', '已核对', '服务端反馈']) {
    test('整份 PDF 正式派发 · 服从$source 的低上限', () async {
      final settings = _Profiles(
        model.endpoint,
        limit: source == '配置' ? 32000 : null,
        verified: source == '已核对' ? 32000 : null,
        feedback: source == '服务端反馈' ? 32000 : null,
      );
      answerBatches();
      await send(settings);
      expect(model.bytes.length, 7);
      expect(model.bodies.first['tools'] ?? [], isEmpty);
    });
  }
  for (final status in [400, 413]) {
    test('整份 PDF 正式派发 · 直发遇 $status 未给窗口数值时切分批且拒绝也计次', () async {
      model.replies.add((r) {
        r.statusCode = status;
        r.write(
          status == 413
              ? 'request too large'
              : '{"error":{"code":"context_length_exceeded"}}',
        );
      });
      answerBatches();
      await send(_Profiles(model.endpoint), requests: 8);
      final packets = model.bodies;
      expect(packets.length, 8);
      expect((packets.first['messages'].last['content'] as List).length, 48);
      expect(packets.last['tool_choice'], 'none');
    });
  }
  test('整份 PDF 正式派发 · 默认大窗仍受用户输入额度约束', () async {
    await expectLater(
      send(_Profiles(model.endpoint, input: 32000)),
      throwsA(isA<AiEndpointException>()),
    );
    expect(model.bytes, isEmpty);
  });
}
