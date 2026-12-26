part of 'completion.dart';

Completion readResponseObject(Object? data) {
  final result = Completion();
  _ResponsesStream(result).add(data);
  if (!result.finished) throw const IncompleteCompletion();
  return result;
}

/// 故障只携带本地分类。服务端可能在 message 中回显输入、密文或鉴权信息。
class ResponsesFailure extends AiEndpointException {
  ResponsesFailure(AiEndpointException problem, this.context, this.refusal)
    : super(
        problem.message,
        statusCode: problem.statusCode,
        busy: problem.busy,
        modelMissing: problem.modelMissing,
        kind: problem.kind,
      );

  /// 两种错误帧只信任结构化类型和编号。回显正文既不能成为重试依据，也不进提示。
  factory ResponsesFailure.from(Map envelope) {
    final error = envelope['error'] is Map
        ? envelope['error'] as Map
        : envelope;
    final ids = {
      for (final field in ['code', 'type'])
        if (error[field] case final String id) id.toLowerCase(),
    };
    bool matches(Set<String> values) => ids.any(values.contains);
    ResponsesFailure stop(String message, {bool missing = false}) =>
        ResponsesFailure(
          AiEndpointException(message, statusCode: 200, modelMissing: missing),
          null,
          null,
        );
    if (matches(const {
      'insufficient_quota',
      'credit_balance_exhausted',
      'usage_not_included',
      'api_key_spend_limit_exceeded',
      'project_spend_limit_exceeded',
      'organization_spend_limit_exceeded',
      'billing_hard_limit_reached',
      'budget_reached',
    })) {
      return stop('接口额度不足或已达到消费上限，请检查账户和预算');
    }
    if (matches(const {
      'authentication_error',
      'invalid_api_key',
      'invalid_authentication',
      'unauthorized',
      'permission_denied',
      'permission_error',
      'forbidden',
      'account_deactivated',
      'strong_session_required',
      'access_program_not_enabled',
      'inference_hook_denied',
    })) {
      return stop('接口拒绝访问，请检查 API Key 和模型权限');
    }
    if (matches(const {'model_not_found', 'not_found_error'})) {
      return stop('未找到接口或模型，请检查地址和模型名称', missing: true);
    }
    if (matches(const {
      'misalignment_policy_violation',
      'content_policy_violation',
      'content_filter',
      'cyber_policy',
      'bio_policy',
      'invalid_prompt',
    })) {
      return stop('服务拒绝了请求内容，请调整问题后重试');
    }
    final context = ContextRejection.parse(400, jsonEncode({'error': error}));
    final issue = ResponsesRefusal.parse(envelope);
    if (context != null || issue != null) {
      return ResponsesFailure(
        const AiEndpointException('接口拒绝了本次请求，请检查请求内容和模型设置', statusCode: 200),
        context,
        issue,
      );
    }
    if (matches(const {
      'invalid_request_error',
      'bad_request',
      'invalid_request',
      'invalid_value',
      'invalid_access_program',
      'unsupported_access_program',
      'unsupported_parameter',
      'missing_required_parameter',
      'invalid_parameter',
      'invalid_type',
      'unsupported_value',
    })) {
      return stop('请求内容或格式无效，请检查模型和请求设置');
    }
    final limited = matches(const {
      'rate_limit_exceeded',
      'slow_down',
      'rate_limit_error',
    });
    return ResponsesFailure(
      AiEndpointException(
        limited ? '请求过于频繁，请稍后再试' : '模型服务中断了回答，请重试',
        statusCode: 200,
        busy: true,
        kind: AiErrorKind.interrupted,
      ),
      null,
      null,
    );
  }

  final ContextRejection? context;
  final ResponsesRefusal? refusal;
}

enum ResponsesRefusal {
  summary,
  ciphertext,
  effort;

  static ResponsesRefusal? parse(Object? data) {
    if (data is! Map) return null;
    final error = data['error'] ?? data;
    if (error is! Map) return null;
    final param = error['param'];
    final code = error['code'];
    final detail = error['message'].toString().toLowerCase();
    if (code == 'invalid_encrypted_content' ||
        code == 'encrypted_content_invalid' ||
        param is String && param.endsWith('encrypted_content') ||
        detail.contains('encrypted content') &&
            (detail.contains('verif') || detail.contains('decrypt'))) {
      return ciphertext;
    }
    if (param == 'reasoning.summary' ||
        param == 'reasoning_summary' ||
        detail.contains('reasoning summar') ||
        detail.contains('reasoning.summary')) {
      return summary;
    }
    if (param == 'reasoning.effort' ||
        param == 'reasoning' ||
        detail.contains('reasoning.effort') && rejectsParameter(detail)) {
      return effort;
    }
    return null;
  }
}

/// output_index 是响应项的位置，call_id 才是工具结果要用的编号。
/// delta、item.done 和最终快照是同一份输出的不同视图，快照不能再追加一遍。
class _ResponsesStream {
  _ResponsesStream(this.result);
  final Completion result;
  final _items = <int, Data>{};
  final _ids = <String, int>{};
  int progress = 0;

  void _item(int index, Data item) {
    if (item['id'] case final String id) _ids[id] = index;
    _items[index] = item;
  }

  void _fragment(
    int index,
    Data event,
    String kind,
    String field,
    String partType,
  ) {
    final item = _items.putIfAbsent(index, () => {'type': kind});
    final key = field == 'summary' ? 'summary_index' : 'content_index';
    final position = event[key] ?? 0;
    final parts = (item[field] ??= <dynamic>[]) as List;
    if (position is! int || position < 0 || position > parts.length) {
      throw const FormatException('回复片段序号异常');
    }
    final valueKey = partType == 'refusal' ? 'refusal' : 'text';
    if (position == parts.length) parts.add({'type': partType, valueKey: ''});
    final part = parts[position] as Map;
    if (event['delta'] case final String delta) {
      part[valueKey] = (part[valueKey] ?? '') + delta;
    } else if (event[valueKey] case final String text) {
      part[valueKey] = text;
    }
  }

  void add(Object? raw) {
    if (raw is! Data) throw const FormatException('无效的回复');
    final type = raw['type'];
    final plain = type == null || type == 'response';
    final response = plain ? raw : raw['response'];
    final status = response is Map ? response['status'] : null;
    if (response is Map) {
      final usage = response['usage'];
      result.add({'model': response['model'], 'usage': usage});
      if (usage case {
        'input_tokens': final int i,
        'output_tokens': final int o,
      } when i >= 0 && o >= 0) {
        result.chatInputTokens = i;
        result.chatOutputTokens = o;
        result.contextUsage ??= i + o;
      }
    }
    if (type == 'error' ||
        type == 'response.failed' ||
        status == 'failed' ||
        response is Map && response['error'] != null) {
      throw ResponsesFailure.from(response is Map ? response : raw);
    }
    final incomplete = type == 'response.incomplete' || status == 'incomplete';
    final terminal = type == 'response.completed' || incomplete || plain;
    final index = raw['output_index'] ?? _ids[raw['item_id']] ?? 0;
    if (index is! int || index < 0) throw const FormatException('回复序号异常');
    switch (type) {
      case 'response.output_item.added' || 'response.output_item.done':
        if (raw['item'] case final Data item) _item(index, item);
      case 'response.output_text.delta' || 'response.output_text.done':
        _fragment(index, raw, 'message', 'content', 'output_text');
      case 'response.refusal.delta' || 'response.refusal.done':
        _fragment(index, raw, 'message', 'content', 'refusal');
      case 'response.reasoning_summary_part.done':
        if (raw['part'] case {
          'type': 'summary_text',
          'text': final String value,
        }) {
          _fragment(
            index,
            {...raw, 'text': value},
            'reasoning',
            'summary',
            'summary_text',
          );
        }
      case 'response.reasoning_summary_text.delta' ||
          'response.reasoning_summary_text.done':
        _fragment(index, raw, 'reasoning', 'summary', 'summary_text');
      case 'response.function_call_arguments.delta' ||
          'response.function_call_arguments.done':
        final item = _items.putIfAbsent(index, () => {'type': 'function_call'});
        item['arguments'] =
            raw['arguments'] ??
            '${item['arguments'] ?? ''}${raw['delta'] ?? ''}';
      default:
        if (!terminal) return;
    }
    var refused = false;
    if (terminal) {
      if (response is! Map ||
          status != null && status != 'completed' && !incomplete) {
        throw const IncompleteCompletion();
      }
      if (response['output'] case final List output when output.isNotEmpty) {
        _items.clear();
        for (final (i, item) in output.indexed) {
          if (item is Data) _item(i, item);
        }
      }
      if (incomplete) {
        final reason = response['incomplete_details']?['reason'];
        if (reason == 'content_filter') {
          // 保留此前已公开的文字，不再请求续写或执行被截住的调用。
          refused = true;
        } else if (reason == 'max_output_tokens' || reason == 'max_tokens') {
          result.finishReason = 'length';
        } else {
          throw completionProblem(200, const {});
        }
      }
    }
    final delta = raw['delta'];
    if (delta is String) progress += delta.length;
    final text = StringBuffer(), summary = <String>[], updates = <String>[];
    String? lastComment;
    result.calls.clear();
    for (final i in _items.keys.toList()..sort()) {
      final item = _items[i]!;
      switch (item['type']) {
        case 'message':
          final message = StringBuffer();
          for (final part in (item['content'] as List? ?? const [])) {
            if (part case {'type': 'refusal', 'refusal': final String value}) {
              if (value.trim().isNotEmpty) {
                refused = true;
                message.write(value);
              }
            }
            if (part case {'type': 'output_text', 'text': final String value}) {
              message.write(value);
            }
          }
          if (item['phase'] == 'commentary') {
            final comment = message.toString();
            if (comment.trim().isNotEmpty) {
              updates.add(comment);
              lastComment = comment;
            }
          } else {
            text.write(message);
          }
        case 'reasoning':
          for (final part in (item['summary'] as List? ?? const [])) {
            if (part case {
              'type': 'summary_text',
              'text': final String value,
            }) {
              summary.add(value);
              updates.add(value);
            }
          }
        case 'function_call':
          final id = item['call_id'],
              name = item['name'],
              args = item['arguments'] ?? '';
          if (terminal &&
              !incomplete &&
              (id is! String ||
                  id.isEmpty ||
                  name is! String ||
                  name.isEmpty ||
                  args is! String ||
                  item['status'] == 'incomplete')) {
            throw const IncompleteCompletion();
          }
          result.calls[i] = {
            'id': id,
            'type': 'function',
            'function': {'name': name ?? '', 'arguments': args},
          };
      }
    }
    if (refused) {
      result.calls.clear();
      result.finishReason = 'refusal';
      if (terminal && text.toString().trim().isEmpty) {
        throw const AiEndpointException('服务拒绝了请求内容，请调整问题后重试');
      }
    }
    result.text = text.toString();
    result.summary = summary.join('\n');
    result.progressText = updates.join('\n');
    if (terminal &&
        !incomplete &&
        result.calls.isEmpty &&
        result.text.trim().isEmpty &&
        lastComment != null) {
      result.text = lastComment;
    }
    if (terminal) {
      result.finished = true;
      result.finishReason ??= result.calls.isEmpty ? 'stop' : 'tool_calls';
    }
  }

  List<Data> get output => [
    for (final i in _items.keys.toList()..sort()) _items[i]!,
  ];
}
