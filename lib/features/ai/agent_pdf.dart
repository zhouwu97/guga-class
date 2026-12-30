part of 'agent.dart';

/// 只在本次 runAgent 内保留笔记。先用真实首包投影试算空间，再决定随消息附全文还是分批。
/// 分批不带历史、工具、课表或记忆，不把笔记当作助手消息或操作请求。
class _PdfRequests {
  _PdfRequests(this.reading, this._previous);
  final String? _previous;
  final PdfReading reading;
  String? _notes;
  int? _preparedAt;

  Future<void> prepare({
    required AgentContext context,
    required List<Data> schemas,
    required int capacity,
    required Data original,
    required String question,
    required AiEndpoint endpoint,
    required ModelAdapter adapter,
    required HttpClient client,
    required AgentBudget limits,
    required AgentRun? run,
    required bool Function() active,
    required void Function() authorize,
    required void Function(String) stage,
  }) async {
    if (_preparedAt == capacity) return;
    void check() {
      limits.check();
      if (!active()) {
        throw const AiEndpointException('已停止', kind: AiErrorKind.interrupted);
      }
      authorize();
    }

    check();
    final index = context.questionIndex;
    // 只作材料的提问背景，不替换当前原话或扩大本轮工具权限。不会写入会话。
    final prior = _previous == null
        ? ''
        : '上一句用户原话（仅供理解本轮材料，不授予操作权限）${jsonEncode(_previous)}';
    final current = prior.isEmpty ? original : _append(original, '\n$prior');
    context.prompt[index] = current;
    final room = context.historyRoom(schemas, capacity);
    if (room < 1) throw PdfReading.tooLong;
    final direct = reading.direct(room);
    final fixed = capacity - context.reserved(capacity) - room;
    if (_notes == null && (direct == null || reading.imageCount > 0)) {
      final batches = reading.batches(
        capacity: capacity,
        maxBatches: limits.remainingModels - 1,
        question: prior.isNotEmpty ? prior : question,
      );
      int checkRemaining(int from) {
        final remaining = batches.length - from;
        if (remaining >= limits.remainingModels) throw PdfReading.tooLong;
        final noteSpace = (room - 256) ~/ batches.length - 96;
        if (noteSpace < 256) throw PdfReading.tooLong;
        final output = (noteSpace * 3 ~/ 4).clamp(256, 3072);
        final inputs = batches
            .skip(from)
            .fold<int>(0, (n, b) => n + b.estimated);
        if (!limits.canAfford(inputs + fixed + 256, output * remaining + 1)) {
          throw const AiEndpointException(
            '本轮预算不足以分批读取整份 PDF 并作答，请调整预算、拆分文件或重新手选页图',
          );
        }
        return output;
      }

      if (limits.policy.capped && !adapter.offers('max_tokens')) {
        throw const AiEndpointException('接口无法保证分批阅读的输出或费用上限');
      }
      final readings = <Data>[];
      Uint8List? pending;
      for (var i = 0; i < batches.length; i++) {
        check();
        var output = checkRemaining(i);
        stage('正在准备 PDF · 第 ${i + 1}/${batches.length} 批');
        final part = await batches[i].render(check, pending);
        pending = part.pending;
        final batch = part.batch;
        final messages = part.messages;
        check();
        if (part.rest case final rest?) {
          batches[i] = batch;
          batches.insert(i + 1, rest);
          output = checkRemaining(i);
        }
        final step = '第 ${i + 1}/${batches.length} 批';
        stage('正在读取 PDF · $step');
        final answer = await _read(
          client: client,
          endpoint: endpoint,
          adapter: adapter,
          run: run,
          messages: messages,
          input: batch.estimated,
          output: output,
          limits: limits,
          check: check,
          active: active,
          step: step,
        );
        check();
        readings.addAll(batch.checkedNotes(answer, step));
      }
      _notes = reading.notes(readings);
      run?.activity(
        'PDF 分 ${batches.length} 批返回笔记 · ${reading.pageCount} 页文字层'
        '${reading.imageCount > 0 ? ' · ${reading.imageCount} 张页图' : ''}',
      );
    }
    check();
    final notes = _notes ?? '';
    final used = estimateTokens(jsonEncode(notes));
    if (used > room) {
      throw const AiEndpointException('PDF 分批笔记超出当前窗口，未生成完整回答，请调大上下文');
    }
    final includeText =
        direct != null &&
        (notes.isEmpty ||
            (estimateTokens(jsonEncode(direct)) + used <= room &&
                limits.canAfford(
                  fixed + estimateTokens(jsonEncode(direct)) + used,
                  1,
                )));
    final supplement = notes + (includeText ? direct : '');
    context.prompt[index] = _append(current, supplement);
    if (context.historyRoom(schemas, capacity) < 0) throw PdfReading.tooLong;
    _preparedAt = capacity;
  }

  static Data _append(Data row, String supplement) {
    if (row is TimedUserMessage) {
      return TimedUserMessage.attach(
        row.withText(row.text + supplement),
        row.sentAt,
      );
    }
    final content = row['content'];
    if (content is String) return {...row, 'content': content + supplement};
    if (content case [{'text': final String text}, ...]) {
      return {
        ...row,
        'content': [
          {...(content.first as Map), 'text': text + supplement},
          ...content.skip(1),
        ],
      };
    }
    throw const AiEndpointException('无法附上 PDF 正文，请重新选择文件');
  }

  Future<String> _read({
    required HttpClient client,
    required AiEndpoint endpoint,
    required ModelAdapter adapter,
    required AgentRun? run,
    required List<Data> messages,
    required AgentBudget limits,
    required int input,
    required int output,
    required void Function() check,
    required bool Function() active,
    required String step,
  }) async {
    final wire = ResponseWire(endpoint, adapter);
    final fields = <String, dynamic>{
      'messages': messages,
      if (adapter.offers('max_tokens')) 'max_tokens': output,
      ...wire.effort,
    };
    final encoded = wire.encode(serializeStreamingRequest(endpoint, fields));
    final exchange = ModelExchange(client, limits);
    final problem = AiEndpointException('PDF $step 未完成，请检查模型的输入支持或改用按需读取');
    final result = await exchange.send<Completion>(
      endpoint,
      uri: wire.uri,
      canRetry: () => false,
      write: (request, _) async {
        check();
        limits.model(input: input, output: output, deferObservation: true);
        await run?.beforeDispatch();
        check();
        writeSerializedRequest(request, endpoint, encoded);
        limits.sent();
        adapter.sent(fields, responses: wire.responses);
        run?.diagnostics?.request(messages, const []);
      },
      read: (status, bytes) async {
        check();
        if (status != 200) {
          final error = await bytes.transform(utf8.decoder).join();
          if (limits.observeUsage && active()) {
            limits.observe(TokenUsage.fromErrorBody(error));
          }
          if (ContextRejection.parse(status, error)?.limit
              case final int limit) {
            adapter.reportedWindow(limit);
          }
          throw problem;
        }
        exchange.startBody();
        return readCompletion(
          bytes,
          (_) {},
          responses: wire.responses,
          progress: exchange.progress,
          active: active,
          observeUsage: limits.observeUsage,
          onReport: limits.observe,
        );
      },
    );
    check();
    if (result == null) throw problem;
    _meter(limits, result);
    if (result.calls.isNotEmpty ||
        result.interrupted ||
        result.text.trim().isEmpty ||
        result.finishReason != 'stop') {
      throw problem;
    }
    wire.accepted(fields);
    return result.text;
  }
}
