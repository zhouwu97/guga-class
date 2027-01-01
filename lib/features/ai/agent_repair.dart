part of 'agent.dart';

bool _hasToolQuiz(String text) =>
    (text.contains('```') || text.contains('~~~')) &&
    replyBlocks(
      text,
    ).any((b) => b.language.replaceAll('_', '-') == 'guga-study');

// 工具前的题块已留在展示前缀，只能在最终汇总时参与核对，不能跟随工具历史回传。
void _omitToolExercises(Completion answer) {
  final filtered = _studyContext(answer.text, keepTrace: true);
  if (filtered != answer.text || _hasToolQuiz(answer.reasoning)) {
    answer.text = filtered;
    answer.reasoning = '';
  }
}

Future<String> _finishExercises(
  String lastPart,
  Completion answer, {
  required AgentContext context,
  required String Function(String)? includeStudyPrefix,
  required AgentRun? run,
  required void Function(Completion) update,
  required _AgentSources sources,
  required bool Function() current,
  required bool Function() canRequest,
  required Future<Completion> Function(List<Data>) send,
}) async {
  Future<Completion?> request(List<Data> tail) async {
    if (!canRequest()) return null;
    sources.checkSources();
    run?.mainPending = false;
    Completion? result;
    try {
      result = await send(tail);
    } on Exception {
      if (sources.invalidated || !current()) rethrow;
    }
    if (!current()) {
      throw const AiEndpointException('已停止', kind: AiErrorKind.interrupted);
    }
    sources.checkSources();
    return result;
  }

  var body = aiBuiltinEnabled && includeStudyPrefix != null
      ? includeStudyPrefix(lastPart)
      : lastPart;
  final combined = body != lastPart;
  final finished =
      answer.finished &&
      (answer.finishReason == null || answer.finishReason == 'stop') &&
      answer.calls.isEmpty;
  if (finished) {
    var invalid = _invalidExercises(body);
    final fixed = StringBuffer();
    var offset = 0;
    for (final block in invalid) {
      if (block.incomplete) continue;
      final source = StudyCourse.repairTail(block.source);
      if (source == null) continue;
      fixed
        ..write(body.substring(offset, block.sourceStart))
        ..write(source);
      offset = block.sourceStart + block.source.length;
    }
    if (offset > 0) {
      body = (fixed..write(body.substring(offset))).toString();
      // 前一块的长度可能改变，剩余补发必须按修复后的正文定位。
      invalid = _invalidExercises(body);
    }
    if (invalid.isNotEmpty && canRequest()) {
      // 等待其余题块补发时停止，已修好的题也应按新正文交付。
      if (offset > 0) update(Completion()..text = body);
      final replacement = await request([
        {
          'role': 'assistant',
          'content': invalid
              .map((b) => body.substring(b.start, b.end))
              .join('\n'),
        },
        hostInstruction(
          '刚才的练习未能通过解析。按原任务、题意和顺序仅重新输出上述 ${invalid.length} 个 '
          'guga-study 代码块。每块是独立的严格 JSON 对象，核对数组和对象是否完整闭合、'
          '选项互异、正确下标和解析相符。不要添加其他正文或调用工具。',
        ),
      ]);
      if (replacement != null) {
        body = _replaceExercises(body, invalid, replacement) ?? body;
      }
    }
  }
  if (!aiBuiltinEnabled) return body;
  final blocks = exerciseBlocks(body).toList();
  if (blocks.isEmpty) return body;
  // 末题块失效时，交付文本只剩提示语，不能让前一组练习把组间讲解一并折叠。
  final invalidLast = replyBlocks(
    body.substring(blocks.last.block.end),
  ).any((b) => b.language.replaceAll('_', '-') == 'guga-study');
  run?.studyTailRemoved = invalidLast;
  _Delivery delivery = (
    text: body,
    checks: List<bool>.filled(blocks.length, false),
    lengths: const {},
    removedLast: false,
  );
  void snapshot(_Delivery safe) {
    if (delivery.text == body && safe.text != body) {
      run?.discardStudyReasoning();
    }
    delivery = safe;
    run?.studyTailRemoved = invalidLast || safe.removedLast;
    run?.studySnapshot = (text: safe.text, checks: safe.checks);
  }

  if (finished && canRequest()) {
    _isolateStudyTools(context, combined: combined);
    snapshot(delivery);
    run?.studyStep();
    update(Completion()..text = body);
    await _checkExercises(body, blocks, request: request, snapshot: snapshot);
    run?.studyStep(completed: !delivery.checks.contains(false));
  }
  var shift = 0;
  for (final (:block, course: _) in blocks) {
    final original = block.end - block.start;
    final length = delivery.lengths[block] ?? original;
    run?.alignStudySteps(block.start + shift, length);
    shift += length - original;
  }
  answer.studyCheck = delivery.checks;
  return delivery.text;
}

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
