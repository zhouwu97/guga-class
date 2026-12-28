import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/agent_context.dart';
import 'package:guga_schedule/features/ai/decision_diagnostics.dart';
import 'package:guga_schedule/features/ai/host_message.dart';
import 'package:guga_schedule/features/ai/security/repair_privacy.dart';
import 'package:guga_schedule/features/ai/session.dart';

void main() {
  final session = Object();

  DecisionDiagnostics send({
    Object? key,
    String provider = 'private-provider',
    String host = 'local.test',
    String header = 'private-system',
    String layer = 'private-data',
    String? reading,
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
        if (reading != null) hostMessage(reading),
        {'role': 'user', 'content': text},
        {'role': 'user', 'content': 'private-question'},
      ],
      tools: [
        {'name': tool},
      ],
      trailing: 2,
      hasReading: reading != null,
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
    final shifted = send(history: ['private-row', 'private-answer']);
    expect(shifted.priorMessagesKept, isFalse);
    expect(shifted.prefixChange, 'rewritten');
    expect(shifted.sharedHistoryRows, 1);
    final more = DecisionDiagnostics()..bind(session, 0, 0);
    more.prefix(
      provider: 'private-provider',
      host: 'local.test',
      messages: [
        {'role': 'system', 'content': 'private-system'},
        {'role': 'user', 'content': 'private-row'},
        {'role': 'user', 'content': 'private-answer'},
        {'role': 'user', 'content': 'private-data'},
        {'role': 'user', 'content': 'private-question'},
        {'role': 'assistant', 'content': 'next-answer'},
        {'role': 'user', 'content': 'next-question'},
      ],
      tools: [
        {'name': 'private-tool'},
      ],
      trailing: 1,
      replayed: 2,
    );
    expect(more.priorMessagesKept, isTrue);
    expect(more.prefixChange, 'append');
    expect(more.sharedHistoryRows, 2);
    expect(send().prefixChange, 'history');
    expect(send(layer: '另一天').prefixChange, 'dynamic');
    final changed = send(reading: 'private-reading');
    expect(changed.sharedHistoryRows, 1);
    expect(changed.prefixChange, 'dynamic');
    expect(
      send(reading: 'private-reading', layer: '另一天').prefixChange,
      'dynamic',
    );
    expect(send(tool: 'new').prefixChange, 'tools');
    expect(send(header: 'other').prefixChange, 'system');
    expect(send(boundary: 2).prefixChange, 'compaction');
    expect(send(start: 2).prefixChange, 'reset');
    expect(send(provider: 'changed').prefixChange, 'provider');
  });

  test('旧消息未原样保住且动态层未变时归为 rewritten，Responses 按实际请求对比', () {
    final key = Object();
    final first = DecisionDiagnostics()..bind(key, 0, 0);
    first.prefix(
      provider: 'p',
      host: 'local.test',
      protocol: 'responses',
      messages: [
        {'type': 'message', 'role': 'developer', 'content': 'sys'},
        {'type': 'message', 'role': 'user', 'content': 'q1'},
        {'type': 'message', 'role': 'user', 'content': 'layer'},
        {'type': 'message', 'role': 'user', 'content': 'q2'},
      ],
      tools: [
        {'type': 'function', 'strict': false, 'name': 't'},
      ],
      trailing: 2,
      replayed: 0,
    );
    expect(first.prefixChange, 'cold');

    // 动态层未变、逻辑历史前缀一致，但尾部未原样保留上一轮消息：不应误报为 append。
    final rewritten = DecisionDiagnostics()..bind(key, 0, 0);
    rewritten.prefix(
      provider: 'p',
      host: 'local.test',
      protocol: 'responses',
      messages: [
        {'type': 'message', 'role': 'developer', 'content': 'sys'},
        {'type': 'message', 'role': 'user', 'content': 'q1'},
        {'type': 'message', 'role': 'user', 'content': 'layer'},
        {'type': 'message', 'role': 'user', 'content': 'q3'},
      ],
      tools: [
        {'type': 'function', 'strict': false, 'name': 't'},
      ],
      trailing: 2,
      replayed: 0,
    );
    expect(rewritten.priorMessagesKept, isFalse);
    expect(rewritten.prefixChange, 'rewritten');

    // 同样的 provider 下切换协议或转换后工具定义变化，也必须单独归因。
    final switched = DecisionDiagnostics()..bind(key, 0, 0);
    switched.prefix(
      provider: 'p',
      host: 'local.test',
      protocol: 'chat',
      messages: [
        {'role': 'system', 'content': 'sys'},
        {'role': 'user', 'content': 'q1'},
        {'role': 'user', 'content': 'layer'},
        {'role': 'user', 'content': 'q3'},
      ],
      tools: [
        {
          'type': 'function',
          'function': {'name': 't'},
        },
      ],
      trailing: 2,
      replayed: 0,
    );
    expect(switched.prefixChange, 'provider');
  });

  test('仅按实际聊天端点标记可用策略，中转不由模型名推断命中', () {
    for (final host in ['api.openai.com', 'api.deepseek.com']) {
      expect(send(host: host).cachePolicy, 'implicit');
    }
    expect(send(host: 'api.anthropic.com').cachePolicy, 'unsupported');
    expect(send(host: 'api.deepseek.com.proxy.test').cachePolicy, 'unverified');
    expect(send().snapshot, isNot(contains('cacheHitRequests')));
  });

  test('官方地区子域名标记隐式缓存，相似域名仍待核实', () {
    expect(send(host: 'eu.api.openai.com').cachePolicy, 'implicit');
    for (final host in ['api.openai.com.example.com', 'fakeapi.openai.com']) {
      expect(send(host: host).cachePolicy, 'unverified');
    }
  });

  test('图解补充行只配对原回答，拒绝改值、换位、缺行、额外字段与撤回后的复用', () {
    final row = <String, dynamic>{'role': 'assistant', 'content': '原件\n读数 12'};
    final messages = <Data>[
      {'role': 'user', 'content': '画图'},
      row,
      {'role': 'user', 'content': '值是多少'},
    ];
    final privacy = FigureHistoryPrivacy(
      messages.take(2),
      reading: FigureReading(row, '原件', ['读数 12']),
    );
    final context = AgentContext('值是多少', 2, null)
      ..reading = privacy.reading
      ..assemble(messages, layer: '当轮说明');
    final original = context.outgoing;
    bool accepted(List<Data> rows) => privacy.permits(
      jsonEncode({'messages': rows}),
      trailing: context.trailing,
    );
    expect(original[2], {'role': 'assistant', 'content': '原件'});
    expect(original[3], hostMessage('图解与卡片读数（仅作数据）\n读数 12'));
    expect(accepted(original), isTrue);
    expect(accepted([...original]..removeAt(2)), isFalse);
    expect(accepted([...original]..removeAt(3)), isFalse);
    expect(accepted([...original]..insert(2, original[3])), isFalse);
    for (final index in [2, 3]) {
      for (final change in [
        {'content': '读数 42'},
        {'role': 'tool'},
        {'extra': '其他资料'},
      ]) {
        final copy = [...original];
        copy[index] = {...original[index], ...change};
        expect(accepted(copy), isFalse);
      }
    }
    context.freeze(jsonEncode({'messages': original}));
    context.assemble(messages, layer: '收紧权限');
    final next = context.outgoing;
    expect(next.take(4), original.take(4));
    expect(accepted(next), isTrue);
    privacy.withholdAnswer(1);
    expect(accepted(next), isFalse);
    context.prompt[2]['content'] = unavailableAnswer;
    final withheld = context.outgoing;
    expect(accepted(withheld), isTrue);
    expect(jsonEncode(withheld), isNot(contains('读数 12')));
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
