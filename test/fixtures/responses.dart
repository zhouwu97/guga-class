import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/session.dart';

/// HTTP 假服务把同一剧本发成两种真实协议。只转换合成样本，不使用生产编解码器。
Data responseFixture(Data packet) {
  final choice = packet['choices']?.first;
  final value = choice?['message'] ?? choice?['delta'];
  final usage = packet['usage'];
  return {
    'status': 'completed',
    if (packet['model'] != null) 'model': packet['model'],
    'output': [
      if (value?['content'] case final String text)
        {
          'type': 'message',
          'role': 'assistant',
          'phase': 'final_answer',
          'content': [
            {'type': 'output_text', 'text': text},
          ],
        },
      for (final c in value?['tool_calls'] ?? const [])
        {'type': 'function_call', 'call_id': c['id'], ...c['function'] as Map},
    ],
    if (usage != null)
      'usage': {
        'input_tokens': usage['prompt_tokens'],
        'output_tokens': usage['completion_tokens'],
        if (usage['total_tokens'] != null)
          'total_tokens': usage['total_tokens'],
      },
  };
}

List<int> responseChunk(List<int> bytes) {
  final raw = utf8.decode(bytes).trim();
  final streaming = raw.startsWith('data:');
  final data = streaming ? raw.substring(5).trim() : raw;
  if (!streaming) {
    if (!data.startsWith('{')) return bytes;
    final packet = jsonDecode(data);
    return packet['choices'] == null
        ? bytes
        : utf8.encode(jsonEncode(responseFixture(packet)));
  }
  final events = <Data>[];
  void end(bool limited, {Data? usage, bool filtered = false}) => events.add({
    'type': limited ? 'response.incomplete' : 'response.completed',
    'response': {
      'status': limited ? 'incomplete' : 'completed',
      if (usage != null)
        'usage': {
          'input_tokens': usage['prompt_tokens'],
          'output_tokens': usage['completion_tokens'],
          if (usage['total_tokens'] != null)
            'total_tokens': usage['total_tokens'],
        },
      if (limited)
        'incomplete_details': {
          'reason': filtered ? 'content_filter' : 'max_output_tokens',
        },
    },
  });
  if (data == '[DONE]') {
    end(false);
  } else {
    final event = jsonDecode(data);
    if (event['choices'] == null) return bytes;
    final choice = event['choices'].first;
    final delta = choice['delta'];
    final rawSummary =
        delta?['reasoning_summary'] ??
        delta?['reasoning'] ??
        delta?['reasoning_content'];
    final summary = rawSummary is List
        ? rawSummary.map((p) => p['text']).join()
        : rawSummary;
    if (summary is String) {
      events.add({
        'type': 'response.reasoning_summary_text.delta',
        'output_index': 0,
        'delta': summary,
      });
    }
    if (delta?['content'] case final String text) {
      events.add({
        'type': 'response.output_text.delta',
        'output_index': 1,
        'delta': text,
      });
    }
    for (final call in delta?['tool_calls'] ?? const []) {
      if (call['id'] == null) {
        events.add({
          'type': 'response.function_call_arguments.delta',
          'output_index': 2 + (call['index'] as int? ?? 0),
          'delta': call['function']['arguments'],
        });
        continue;
      }
      events.add({
        'type': 'response.output_item.done',
        'output_index': 2 + (call['index'] as int? ?? 0),
        'item': {
          'type': 'function_call',
          'call_id': call['id'],
          ...call['function'] as Map,
        },
      });
    }
    if (choice['finish_reason'] != null) {
      final filtered = choice['finish_reason'] == 'content_filter';
      end(
        filtered || choice['finish_reason'] == 'length',
        usage: event['usage'],
        filtered: filtered,
      );
    }
  }
  return utf8.encode(
    events.map((event) => 'data: ${jsonEncode(event)}\n\n').join(),
  );
}

/// 提取请求里的逻辑行供两种协议共用业务断言，原始字节留给前缀和泄漏测试。
Data logicalRequest(Data body) {
  if (body['input'] is! List) return body;
  expectSync(body['store'], false);
  for (final key in [
    'messages',
    'stream_options',
    'previous_response_id',
    'reasoning_effort',
    'max_tokens',
  ]) {
    expectSync(body.containsKey(key), false);
  }
  final rows = <Data>[];
  for (final item in body['input']) {
    switch (item['type']) {
      case 'message':
        final content = item['content'];
        rows.add({
          'role': item['role'] == 'developer' ? 'system' : item['role'],
          'content': content is List
              ? [
                  for (final p in content)
                    switch (p['type']) {
                      'input_text' => {'type': 'text', 'text': p['text']},
                      'input_image' => {
                        'type': 'image_url',
                        'image_url': {'url': p['image_url']},
                      },
                      _ => p,
                    },
                ]
              : content,
        });
      case 'function_call':
        if (rows.last['role'] != 'assistant') {
          rows.add({'role': 'assistant', 'content': ''});
        }
        (rows.last['tool_calls'] ??= <Data>[]).add({
          'id': item['call_id'],
          'type': 'function',
          'function': {'name': item['name'], 'arguments': item['arguments']},
        });
      case 'function_call_output':
        rows.add({
          'role': 'tool',
          'tool_call_id': item['call_id'],
          'content': item['output'],
        });
      case 'reasoning':
        break;
      default:
        fail('无法识别请求项');
    }
  }
  final choice = body['tool_choice'];
  return {
    'model': body['model'],
    if (body['stream'] == true) 'stream': true,
    'messages': rows,
    if (body['max_output_tokens'] != null)
      'max_tokens': body['max_output_tokens'],
    if (body['reasoning']?['effort'] != null)
      'reasoning_effort': body['reasoning']['effort'],
    if (body['tools'] != null)
      'tools': [
        for (final t in body['tools'])
          {
            'type': 'function',
            'function': Data.of(t)
              ..remove('type')
              ..remove('strict'),
          },
      ],
    if (choice != null)
      'tool_choice': choice is Map
          ? {
              'type': 'function',
              'function': {'name': choice['name']},
            }
          : choice,
  };
}
