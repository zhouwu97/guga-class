part of 'agent.dart';

// 复用最终渲染的围栏和课程解析器，普通代码里的示例不会触发补发。
List<ReplyBlock> _invalidExercises(String body) => [
  for (final b in replyBlocks(body))
    if (b.language.replaceAll('_', '-') == 'guga-study' &&
        (b.incomplete || StudyCourse.parse(b.source) == null))
      b,
];

String? _replaceExercises(
  String body,
  List<ReplyBlock> invalid,
  Completion answer,
) {
  if (!answer.finished ||
      answer.finishReason != null && answer.finishReason != 'stop' ||
      answer.calls.isNotEmpty ||
      !_usableDraft(answer)) {
    return null;
  }
  final text = stripHostMarker(answer.text);
  final chunks = replyBlocks(text).toList();
  if (chunks.length != invalid.length) return null;
  var offset = 0;
  for (final chunk in chunks) {
    if (text.substring(offset, chunk.start).trim().isNotEmpty ||
        chunk.incomplete ||
        chunk.language.replaceAll('_', '-') != 'guga-study' ||
        StudyCourse.parse(chunk.source) == null) {
      return null;
    }
    offset = chunk.end;
  }
  if (text.substring(offset).trim().isNotEmpty) return null;
  final out = StringBuffer();
  offset = 0;
  for (final (index, b) in invalid.indexed) {
    final fixed = chunks[index];
    out
      ..write(body.substring(offset, b.start))
      ..write(text.substring(fixed.start, fixed.end));
    offset = b.end;
  }
  return (out..write(body.substring(offset))).toString();
}

/// 单独请求，不携带原对话、工具、记忆或附件。
Future<String> repairUiCompletion(
  HttpClient client,
  AiEndpoint endpoint,
  String prompt,
  bool Function() active, {
  required RepairPrivacy privacy,
  AgentBudget? budget,
  bool singleRequest = false,
  int maxTokens = 4096,
}) async {
  final adapter = privacy.adapter ?? ModelAdapter(endpoint);
  final wire = ResponseWire(endpoint, adapter);
  final limits = budget ?? AgentBudget();
  return limits.withinDeadline(() async {
    var retry = false;
    while (true) {
      if (!active()) return '';
      limits.check(model: true);
      final effort = wire.effort;
      Map<String, dynamic> fields(int output) => {
        ...effort,
        'max_tokens': output,
        'messages': [
          {'role': 'user', 'content': prompt},
        ],
      };
      final wanted = serializeStreamingRequest(endpoint, fields(maxTokens));
      final input = estimateTokens(wanted) + 32;
      final allocated = limits.allocation(input, maxTokens);
      final payload = allocated == maxTokens
          ? wanted
          : serializeStreamingRequest(endpoint, fields(allocated));
      if (!privacy.permits(payload, endpoint, allocated, retry: retry)) {
        throw const RepairDenied();
      }
      final exchange = ModelExchange(client, limits);
      final request = await exchange.connect(endpoint, uri: wire.uri);
      if (!active()) {
        request.abort();
        return '';
      }
      try {
        if (!privacy.permits(payload, endpoint, allocated, retry: retry)) {
          throw const RepairDenied();
        }
        limits.model(
          input: input,
          output: allocated,
          repair: !retry,
          compatibility: retry,
        );
      } catch (_) {
        request.abort();
        rethrow;
      }
      writeSerializedRequest(request, endpoint, wire.encode(payload));
      adapter.sent(effort, responses: wire.responses);
      final result = await exchange.receive<String?>(request, (response) async {
        if (!active()) return '';
        if (response.statusCode != 200) {
          final error = await response.transform(utf8.decoder).join();
          if (limits.observeUsage && active()) {
            limits.observe(TokenUsage.fromErrorBody(error));
          }
          if (wire.responses) {
            return active() &&
                    wire.retry(response.statusCode, error) &&
                    !singleRequest
                ? null
                : '';
          }
          if (active() &&
              adapter.rejectEffort(
                response.statusCode,
                error,
                retry: !singleRequest,
              ) &&
              !singleRequest) {
            return null;
          }
          return '';
        }
        final answer = await readCompletion(
          response,
          (_) {},
          responses: wire.responses,
          progress: exchange.progress,
          active: () => limits.active && active(),
          observeUsage: limits.observeUsage,
          onReport: limits.observe,
        );
        if (!active()) return '';
        wire.accepted(fields(allocated));
        _meter(limits, answer);
        return answer.calls.isEmpty ? answer.text : '';
      });
      if (result != null) return result;
      retry = true;
    }
  });
}
