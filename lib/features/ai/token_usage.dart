import 'dart:convert';

const observeTokenUsage = bool.fromEnvironment(
  'GUGA_OBSERVE_USAGE',
  defaultValue: true,
);

/// 单次响应的累计值。只保存数字和异常状态，不保留上游的原始对象。
class TokenUsage {
  const TokenUsage({
    this.input,
    this.output,
    this.read,
    this.write,
    this.total,
    this.reasoning,
    this.ambiguous = false,
  });

  final int? input, output, read, write, total, reasoning;
  final bool ambiguous;
  bool get complete => input != null && output != null;
  bool get abnormal =>
      ambiguous ||
      (read ?? 0) < 0 ||
      (write ?? 0) < 0 ||
      input != null && (read ?? 0) > input! - (write ?? 0);

  Map<String, int> get counts => {
    'reportedRequests': 1,
    if (input != null) 'reportedInputTokens': input!,
    if (output != null) 'reportedOutputTokens': output!,
    if (read != null) 'cacheReadTokens': read!,
    if (write != null) 'cacheWriteTokens': write!,
    if (reasoning != null) 'reasoningTokens': reasoning!,
    if (abnormal)
      'cacheAnomalies': 1
    else if (read == null)
      'cacheUnknownRequests': 1
    else if (read == 0)
      'cacheZeroRequests': 1
    else
      'cacheHitRequests': 1,
    if (!abnormal && input != null && read != null) ...{
      'cacheComparableRequests': 1,
      'cacheComparableInputTokens': input!,
      'cacheComparableReadTokens': read!,
    },
  };

  static Map<String, int> summarize(Iterable<Map<String, int>> requests) {
    final sums = {
      'usageRequests': 0,
      'reportedRequests': 0,
      'cacheComparableRequests': 0,
      'cacheHitRequests': 0,
      'cacheZeroRequests': 0,
      'cacheUnknownRequests': 0,
      'cacheAnomalies': 0,
    };
    void add(String key, int value) => sums[key] = (sums[key] ?? 0) + value;
    for (final row in requests) {
      add('usageRequests', 1);
      row.forEach(add);
      if (row['cacheUnknownRequests'] == 1) {
        final input = row['reportedInputTokens'];
        final estimate = row['estimatedInputTokens'];
        if (input == null && estimate != null) {
          add('cacheEstimatedUnknownInputTokens', estimate);
        }
        if (input != null || estimate != null) {
          add('cacheUnknownInputTokens', (input ?? estimate)!);
        }
      }
    }
    return sums;
  }

  static TokenUsage? fromErrorBody(String body) {
    if (!body.contains('"usage"')) return null;
    try {
      final data = jsonDecode(body);
      return data is Map ? parse(data['usage']) : null;
    } on FormatException {
      return null;
    }
  }

  static TokenUsage? parse(Object? raw) {
    if (raw is! Map) return null;
    int? tokens(Object? n) => n is int && n >= 0 ? n : null;
    final chat =
        raw.containsKey('prompt_tokens') ||
        raw.containsKey('completion_tokens') ||
        raw.containsKey('prompt_tokens_details');
    final creation = raw.containsKey('cache_creation_input_tokens');
    final separateCache =
        creation || raw.containsKey('cache_read_input_tokens');
    final splitInput = tokens(raw['input_tokens']);
    final promptInput = tokens(raw['prompt_tokens']);
    final ambiguous =
        promptInput != null &&
            splitInput != null &&
            promptInput != splitInput ||
        separateCache &&
            (chat ||
                raw.containsKey('input_tokens_details') ||
                raw.containsKey('cached_tokens') ||
                raw.containsKey('prompt_cache_hit_tokens') ||
                raw.containsKey('cache_write_tokens'));
    final details =
        raw[chat ? 'prompt_tokens_details' : 'input_tokens_details'];
    final read = separateCache
        ? tokens(raw['cache_read_input_tokens'])
        : details is Map && details.containsKey('cached_tokens')
        ? tokens(details['cached_tokens'])
        : raw.containsKey('cached_tokens')
        ? tokens(raw['cached_tokens'])
        : tokens(raw['prompt_cache_hit_tokens']);
    final write =
        tokens(raw['cache_creation_input_tokens']) ??
        tokens(raw['cache_write_tokens']) ??
        (details is Map ? tokens(details['cache_write_tokens']) : null);
    var input = chat ? promptInput : splitInput;
    final output = tokens(raw[chat ? 'completion_tokens' : 'output_tokens']);
    final total = tokens(raw['total_tokens']);
    final outputDetails =
        raw[chat ? 'completion_tokens_details' : 'output_tokens_details'];
    // 只有分列上报的输入才需要加上读取和创建量。
    if (input != null && separateCache && !ambiguous) {
      if (read != null) input += read;
      if (write != null) input += write;
    }
    if (input == null &&
        output == null &&
        read == null &&
        write == null &&
        total == null) {
      return null;
    }
    return TokenUsage(
      input: input,
      output: output,
      read: read,
      write: write,
      total: total,
      reasoning: outputDetails is Map
          ? tokens(outputDetails['reasoning_tokens'])
          : null,
      ambiguous: ambiguous,
    );
  }
}
