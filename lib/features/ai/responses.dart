import 'dart:convert';

import 'package:cryptography/dart.dart';

import '../../ai_endpoint.dart';
import 'completion.dart';
import 'model_adapter.dart';
import 'responses_replay.dart';
import 'session.dart' show Data, estimateTokens;

/// 一轮内按请求前缀核验原生输出。跨轮只读取已通过来源检查的投影。
class ResponseWire {
  ResponseWire(this.endpoint, this.adapter, {this.conversation = false})
    : responses =
          ModelAdapter.officialHost(Uri.parse(endpoint.url.trim()).host) ||
          adapter.usesResponses &&
              adapter.id == ModelAdapter.identity(endpoint);

  final AiEndpoint endpoint;
  final ModelAdapter adapter;
  final bool conversation;
  bool responses;
  bool _trial = false;
  bool get trial => _trial;
  bool _discarded = false;
  bool _sentEncrypted = false;

  Uri get uri {
    final chat = chatCompletionsUri(endpoint.url);
    return responses ? responsesUri(chat) : chat;
  }

  static Uri responsesUri(Uri chat) {
    final path = chat.path.replaceFirst(RegExp(r'/chat/completions$'), '');
    final base = path.endsWith('/responses')
        ? path.substring(0, path.length - 10)
        : path;
    return chat.replace(
      path:
          '${base.isEmpty && ModelAdapter.officialHost(chat.host) ? "/v1" : base}/responses',
    );
  }

  bool get _summary => conversation && adapter.offers('responseSummary');
  Map<String, dynamic> get effort => responses
      ? {
          if (adapter.offers('responseEffort') &&
              selectedEffort(endpoint) != null)
            'reasoning_effort': selectedEffort(endpoint),
        }
      : adapter.effort;

  void accepted(Data fields) {
    if (!responses) {
      adapter.accepted(fields);
    } else if (_trial) {
      adapter.confirmResponses();
      _trial = false;
    }
  }

  bool retry(int status, String body, {bool tools = false}) {
    if (status != 400 && status != 422 && !(responses && status == 403)) {
      return false;
    }
    Object? data;
    try {
      data = jsonDecode(body);
    } on FormatException {
      return false;
    }
    if (responses) {
      final issue = ResponsesRefusal.parse(data);
      if (status == 403 && issue != ResponsesRefusal.summary) return false;
      return retryRefusal(issue);
    }
    if (!tools || data is! Map) return false;
    final error = data['error'];
    if (error is! Map ||
        error['type'] != 'invalid_request_error' ||
        error['param'] != 'reasoning_effort' ||
        error['message'] is! String) {
      return false;
    }
    final message = (error['message'] as String).toLowerCase();
    if (!message.contains('function tools') ||
        !message.contains('conflict') ||
        !message.contains('reasoning_effort') ||
        !message.contains('/responses')) {
      return false;
    }
    responses = _trial = true;
    adapter.activity?.call('接口提示工具和思考强度冲突，尝试同一地址的 Responses');
    return true;
  }

  bool retryRefusal(ResponsesRefusal? issue) {
    if (!responses) return false;
    if (issue == ResponsesRefusal.ciphertext && _sentEncrypted && !_discarded) {
      ResponsesReplay.reject(_sentReplays);
      discardReasoning();
      adapter.activity?.call('接口无法验证加密思考，去掉后重试');
      return true;
    }
    if (issue == ResponsesRefusal.summary && _summary) {
      adapter.rejectResponseSummary();
      return true;
    }
    if (issue == ResponsesRefusal.effort && effort.isNotEmpty && !_trial) {
      adapter.rejectResponseEffort();
      return true;
    }
    return false;
  }

  ({Completion answer, List<Data> output, int tokens})? _finalOutput;
  final _steps = <int, ({String prefix, List<Data> output, int tokens})>{};
  int _extra = 0;
  int get extraTokens => _extra;

  void discardReasoning() {
    _discarded = true;
    for (final step in _steps.values) {
      step.output.removeWhere((item) => item['type'] == 'reasoning');
    }
    _extra = 0;
  }

  String _digest(List rows) => base64Encode(
    const DartSha256().hashSync(utf8.encode(jsonEncode(rows))).bytes,
  );

  /// 只复用已发送的原前缀且工具调用逐字相同的步骤。删改、缩窗时整批释放。
  void remember(String authorized, List<Data> output, [Completion? answer]) {
    final rows = jsonDecode(authorized)['messages'] as List;
    final items = <Data>[];
    final calls = <Data>[];
    final text = StringBuffer();
    for (final item in output) {
      switch (item['type']) {
        case 'reasoning':
          final ciphertext = item['encrypted_content'];
          if (_discarded || ciphertext is! String || ciphertext.isEmpty) {
            continue;
          }
          items.add({
            'type': 'reasoning',
            if (item['id'] is String) 'id': item['id'],
            'summary': [
              for (final part in item['summary'] ?? const [])
                if (part case {
                  'type': 'summary_text',
                  'text': final String value,
                })
                  {'type': 'summary_text', 'text': value},
            ],
            'encrypted_content': ciphertext,
          });
        case 'message':
          final value = (item['content'] as List)
              .whereType<Map>()
              .where((p) => p['type'] == 'output_text')
              .map((p) => p['text'])
              .whereType<String>()
              .join();
          if (item['phase'] != 'commentary') text.write(value);
          if (value.isNotEmpty) {
            items.add({
              'type': 'message',
              'role': 'assistant',
              'content': value,
              if (item['phase'] is String) 'phase': item['phase'],
            });
          }
        case 'function_call':
          final call = {
            'id': item['call_id'],
            'type': 'function',
            'function': {
              'name': item['name'],
              'arguments': item['arguments'] ?? '',
            },
          };
          calls.add(call);
          items.add(ResponsesReplay.call(call));
      }
    }
    final ciphers = ResponseCiphers.values(items);
    final tokens = ciphers.isEmpty
        ? 0
        : answer?.reasoningTokens ?? ResponseCiphers.estimate(ciphers);
    if (calls.isEmpty) {
      if (answer != null &&
          !_discarded &&
          answer.text == text.toString() &&
          (_steps.isNotEmpty || items.any((i) => i['type'] == 'reasoning'))) {
        _finalOutput = (answer: answer, output: items, tokens: tokens);
      }
      return;
    }
    final assistant = {
      'role': 'assistant',
      'content': text.toString(),
      'tool_calls': calls,
    };
    final progress = items
        .where((item) => item['phase'] == 'commentary')
        .toList();
    final extra = progress.isEmpty ? 0 : estimateTokens(jsonEncode(progress));
    if (_extra + tokens + extra > 65536) {
      items.removeWhere((item) => item['type'] == 'reasoning');
    } else {
      _extra += tokens;
    }
    _extra += extra;
    _steps[rows.length] = (
      prefix: _digest([...rows, assistant]),
      output: items,
      tokens: tokens,
    );
  }

  /// 执行器已剔除失败、越权及非只读步骤。这里只给核对一致的轨迹补上布局。
  void archive(Completion answer) {
    if (!responses) return;
    final history = answer.toolHistory;
    answer.toolHistory = const [];
    final last = _finalOutput;
    if (last == null || !identical(answer, last.answer)) return;
    final steps = _steps.values.iterator;
    final ciphers = ResponseCiphers();
    for (final row in history) {
      if (row['role'] != 'assistant') continue;
      if (row['tool_calls'] is! List || !steps.moveNext()) {
        return;
      }
      final items = steps.current.output;
      final ref = ciphers.add(
        ResponseCiphers.values(items),
        steps.current.tokens,
      );
      final layout = ResponsesReplay.pack(items, ref);
      final restored = ResponsesReplay.unpack(
        layout,
        row['content'],
        row['tool_calls'],
        encrypted: ciphers.blocks,
      );
      final expected = ref == null
          ? items.where((i) => i['type'] != 'reasoning').toList()
          : items;
      if (jsonEncode(restored) != jsonEncode(expected)) {
        return;
      }
      row['reasoning_content'] = layout;
    }
    if (steps.moveNext()) return;
    final ref = ciphers.add(ResponseCiphers.values(last.output), last.tokens);
    if (history.isEmpty && ref == null) return;
    ResponsesReplay.stage(
      answer,
      ResponsesReplay.pack(last.output, ref),
      history,
      ciphers.blocks,
    );
  }

  final _sentReplays = <Data>{};
  List<Data> _input(List rows) {
    for (final step in _steps.entries) {
      if (rows.length <= step.key ||
          _digest(rows.sublist(0, step.key + 1)) != step.value.prefix) {
        _steps.clear();
        _extra = 0;
        break;
      }
    }
    _sentReplays.clear();
    final input = <Data>[];
    for (final (i, row) in rows.indexed) {
      if (_steps[i] case final step?) {
        input.addAll(step.output);
        continue;
      }
      final role = row['role'];
      final content = row['content'];
      final layout = row['reasoning_content'];
      final replay = ResponsesReplay.source(adapter, layout);
      if (role == 'assistant' &&
          layout is String &&
          content is String &&
          replay != null) {
        final items = ResponsesReplay.unpack(
          layout,
          content,
          row['tool_calls'] ?? const [],
          encrypted: replay['encrypted'],
        );
        if (items != null) {
          if (_discarded) {
            items.removeWhere((i) => i['type'] == 'reasoning');
          } else {
            _sentReplays.add(replay);
          }
          input.addAll(items);
          continue;
        }
      }
      if (role == 'tool') {
        input.add({
          'type': 'function_call_output',
          'call_id': row['tool_call_id'],
          'output': content,
        });
        continue;
      }
      if (row['tool_calls'] == null ||
          content is String && content.isNotEmpty) {
        input.add({
          'type': 'message',
          'role': role == 'system' ? 'developer' : role,
          'content': content is List
              ? [for (final part in content) _part(part)]
              : content,
        });
      }
      for (final call in row['tool_calls'] ?? const []) {
        input.add(ResponsesReplay.call(call));
      }
    }
    _sentEncrypted = input.any((item) => item['type'] == 'reasoning');
    return input;
  }

  static Data _part(Map part) => switch (part['type']) {
    'text' => {'type': 'input_text', 'text': part['text']},
    'image_url' => {
      'type': 'input_image',
      'image_url': part['image_url']['url'],
      if (part['image_url']['detail'] != null)
        'detail': part['image_url']['detail'],
    },
    'file' => {
      'type': 'input_file',
      for (final k in ['file_id', 'filename', 'file_data'])
        if (part['file'][k] != null) k: part['file'][k],
    },
    _ => throw const FormatException('不支持的附件类型'),
  };

  /// 只编码已经通过隐私检查的同一份快照。Chat 字节原样传递。
  String encode(String authorized) {
    if (!responses) return authorized;
    final body = jsonDecode(authorized) as Data;
    final tools = body['tools'] as List?;
    final choice = body['tool_choice'];
    final level = body['reasoning_effort'];
    return jsonEncode({
      'model': body['model'],
      'store': false,
      'stream': body['stream'] == true,
      if (conversation) 'include': ['reasoning.encrypted_content'],
      if (level != null || _summary)
        'reasoning': {
          if (level != null) 'effort': level,
          if (_summary) 'summary': 'auto',
        },
      if (body['max_tokens'] != null) 'max_output_tokens': body['max_tokens'],
      'input': _input(body['messages']),
      if (tools != null && tools.isNotEmpty) ...{
        'tools': [
          for (final tool in tools)
            {'type': 'function', 'strict': false, ...tool['function'] as Map},
        ],
        'parallel_tool_calls': true,
        if (choice != null)
          'tool_choice': choice is Map
              ? {'type': 'function', 'name': choice['function']['name']}
              : choice,
      },
    });
  }
}
