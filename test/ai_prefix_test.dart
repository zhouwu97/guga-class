import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/agent_context.dart';
import 'package:guga_schedule/features/ai/decision_diagnostics.dart';
import 'package:guga_schedule/features/ai/session.dart';

void main() {
  final session = Object();

  DecisionDiagnostics send({
    Object? key,
    String provider = 'private-provider',
    String host = 'local.test',
    String header = 'private-system',
    String layer = 'private-data',
    int start = 0,
    int boundary = 0,
    String tool = 'private-tool',
    List<String> history = const ['private-row'],
  }) {
    final d = DecisionDiagnostics()..bind(key ?? session, start, boundary);
    void write(String text) => d.prefix(
      provider: provider,
      host: host,
      messages: [
        {'role': 'system', 'content': header},
        for (final s in history) {'role': 'user', 'content': s},
        {'role': 'user', 'content': text},
        {'role': 'user', 'content': 'private-question'},
      ],
      tools: [
        {'name': tool},
      ],
      trailing: 2,
      replayed: 2,
    );
    write(layer);
    write('同轮工具请求');
    expect(jsonEncode(d.snapshot), isNot(contains('private-')));
    expect(jsonEncode(d.snapshot), isNot(contains(host)));
    expect(d.snapshot['replayedToolCalls'], 2);
    return d;
  }

  test('仅对比同一会话每轮首包，区分历史追加、动态说明和失效原因', () {
    expect(send().prefixChange, 'cold');
    expect(send(key: Object()).prefixChange, 'cold');
    final more = send(history: ['private-row', 'private-answer']);
    expect(more.prefixChange, 'append');
    expect(more.sharedHistoryRows, 1);
    expect(send().prefixChange, 'history');
    expect(send(layer: '另一天').prefixChange, 'dynamic');
    expect(send(tool: 'new').prefixChange, 'tools');
    expect(send(header: 'other').prefixChange, 'system');
    expect(send(boundary: 2).prefixChange, 'compaction');
    expect(send(start: 2).prefixChange, 'reset');
    expect(send(provider: 'changed').prefixChange, 'provider');
  });

  test('仅按实际聊天端点标记可用策略，中转不由模型名推断命中', () {
    for (final host in ['api.openai.com', 'api.deepseek.com']) {
      expect(send(host: host).cachePolicy, 'implicit');
    }
    expect(send(host: 'api.anthropic.com').cachePolicy, 'unsupported');
    expect(send(host: 'api.deepseek.com.proxy.test').cachePolicy, 'unverified');
    expect(send().snapshot, isNot(contains('cacheHitRequests')));
  });

  test('动态说明和目录不覆盖当前提问，同轮更新不会重写历史或常驻说明', () {
    final c = AgentContext('这周呢', 2, null);
    final messages = <Data>[
      {'role': 'user', 'content': '上周呢'},
      {'role': 'assistant', 'content': '上周的结果'},
      {'role': 'user', 'content': '这周呢'},
    ];
    c.assemble(messages, layer: '周一', directory: '文件目录');
    final first = c.outgoing;
    expect(first[3]['content'], '${AgentContext.layerPrefix}周一');
    expect(c.questionIndex, 5);
    expect(first.last, messages.last);
    expect(first.first['content'], isNot(contains('文件目录')));
    c.freeze(jsonEncode({'messages': first}));
    c.assemble(messages, layer: '周二');
    final next = c.outgoing;
    expect(
      jsonEncode(first.take(3).toList()),
      jsonEncode(next.take(3).toList()),
    );
    expect(next[3]['content'], '${AgentContext.layerPrefix}周二');
    expect(next.skip(4), first.skip(4));
  });
}
