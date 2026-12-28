import 'dart:async';
import 'dart:io';

import '../../ai_endpoint.dart';
import 'agent_budget.dart';
import 'completion.dart' show IncompleteCompletion;

/// 空闲计时或整轮截止打断了正文。服务端主动断流仍走原有的截断处理。
class DraftTimeout extends IncompleteCompletion {
  const DraftTimeout();
}

/// 从发出请求等到首个有效输出，包含等待响应头。推理、摘要、正文和工具增量都算进度。
class ModelExchange {
  ModelExchange(this.client, this.budget, {this.onWait, this.hasDraft});
  final bool Function()? hasDraft;
  final void Function(String)? onWait;
  static const connectLimit = Duration(seconds: 15);
  static const firstLimit = Duration(seconds: 150);
  // 空闲时限不延长整轮截止时间，仍以两者先到者为准。
  static const idleLimit = Duration(minutes: 5);

  final HttpClient client;
  final AgentBudget budget;
  Timer? _timer;
  MultiStreamController<List<int>>? _stream;
  bool _bodyStarted = false;
  bool get bodyStarted => _bodyStarted;
  void startBody() {
    if (_bodyStarted) return;
    _bodyStarted = true;
    _resetIdle();
  }

  /// 按每一包原始字节续期，半行心跳也算进度。临近截止时给续写留一半时间。
  void _resetIdle() {
    if (!_bodyStarted || !budget.active) return;
    _timer?.cancel();
    final remaining = budget.remaining;
    if (remaining < const Duration(seconds: 1)) return;
    const limit = Duration(seconds: 60);
    final idle = remaining ~/ 2;
    _timer = Timer(idle < limit ? idle : limit, () {
      if (!budget.active) return;
      if (hasDraft?.call() != true) {
        // 只有工具片段、卡片等未核实协议时，沿用停止快照，不进入正式交付。
        budget.cancel(reason: '输出中途停滞，模型流式空闲超时，已停止后续请求');
        client.close(force: true);
        return;
      }
      _stream?.addError(const DraftTimeout());
    });
  }

  Stream<List<int>> _watchBytes(Stream<List<int>> bytes) =>
      Stream.multi((sink) {
        _stream = sink;
        budget.interruptDraft = () {
          if (sink.isClosed || !hasDraft!()) return false;
          _timer?.cancel();
          sink.addError(const DraftTimeout());
          return true;
        };
        final upstream = bytes.listen(
          (chunk) {
            if (chunk.isNotEmpty) _resetIdle();
            sink.addSync(chunk);
          },
          onError: sink.addErrorSync,
          onDone: sink.closeSync,
        );
        sink
          ..onPause = upstream.pause
          ..onResume = upstream.resume
          ..onCancel = () {
            _stream = null;
            return upstream.cancel();
          };
      });

  // 补写还在连线、写检查点或等响应头时，到期直接退回首稿。
  Future<T> _wait<T>(Future<T> work) {
    if (hasDraft?.call() != true) return budget.wait(work);
    final stopped = Completer<T>();
    budget.interruptDraft = () {
      stopped.completeError(const IncompleteCompletion());
      return true;
    };
    return budget.wait(Future.any([work, stopped.future])).whenComplete(() {
      budget.interruptDraft = null;
    });
  }

  static const _backoff = [Duration(seconds: 1), Duration(seconds: 3)];
  int _retries = 0;

  /// 缺失或无效才用本地退避。若服务端要求等得更久，结束本轮并告知等待时间。
  Duration? _retryAfter(HttpClientResponse? response, Exception error) {
    if (response == null) return null;
    // 至少为下一次连接保留完整时限，收发仍共享任务总时限。
    const limit = Duration(seconds: 30);
    bool fits(Duration delay) =>
        delay == Duration.zero ||
        _retries < _backoff.length &&
            delay <= limit &&
            budget.remaining >= delay + connectLimit;
    final int? seconds;
    try {
      final value = response.headers
          .value(HttpHeaders.retryAfterHeader)
          ?.trim();
      if (value == null || value.isEmpty) return null;
      if (value.codeUnits.every((c) => c >= 48 && c <= 57)) {
        // 先判断整秒上限再构造 Duration，避免大数转微秒时溢出。
        seconds = int.tryParse(value);
        if (seconds != null && seconds <= limit.inSeconds) {
          final delay = Duration(seconds: seconds);
          if (fits(delay)) return delay;
        }
      } else {
        final delay = HttpDate.parse(value).difference(DateTime.now().toUtc());
        if (delay.isNegative) return Duration.zero;
        if (fits(delay)) return delay;
        seconds = (delay.inMicroseconds / Duration.microsecondsPerSecond)
            .ceil();
      }
    } on HttpException {
      return null;
    }
    final status = response.statusCode;
    final busy = error is AiEndpointException && error.busy;
    final reason = switch (status) {
      504 => '上游服务响应超时',
      _ when busy => '模型服务繁忙',
      200 => '模型服务中断了回答',
      _ => '模型服务暂时不可用（$status）',
    };
    // 纯十进制数字解析失败说明已超过整数范围，也不能提前重发。
    final hint = seconds == null || seconds > 365 * Duration.secondsPerDay
        ? '接口要求等待超过一年，请检查服务状态'
        : '请在约 ${_waitTime(seconds)}后重试';
    throw AiEndpointException(
      '$reason，$hint',
      statusCode: status,
      busy: busy,
      kind: status == 429 || status >= 500 || status == 200 || busy
          ? AiErrorKind.interrupted
          : AiErrorKind.rejected,
    );
  }

  static String _waitTime(int seconds) {
    if (seconds < 60) return '$seconds 秒';
    if (seconds < 3600) return '${(seconds / 60).ceil()} 分钟';
    if (seconds < 86400) return '${(seconds / 3600).ceil()} 小时';
    return '${(seconds / 86400).ceil()} 天';
  }

  /// 兼容降级可重建信封，但共享这次模型调用的两次传输重试额度。
  /// [connected] 表示本轮已经连通过，此后建立连接失败多半是网络抖动，也可以重试。
  /// 接收阶段允许服务错误、首字节前断连及工具增量中断。本地检查和写入失败直接上抛。
  Future<T?> send<T>(
    AiEndpoint endpoint, {
    Uri? uri,
    required FutureOr<void> Function(HttpClientRequest, bool retry) write,
    required Future<T> Function(int status, Stream<List<int>> bytes) read,
    required bool Function() canRetry,
    bool Function()? hasPendingToolCall,
    bool Function()? replanRetry,
    bool connected = false,
  }) async {
    var retry = false;
    while (true) {
      final HttpClientRequest request;
      try {
        request = await connect(endpoint, uri: uri);
      } on IOException {
        // 还没有发出任何内容，重连不会重复计费或重复执行。
        if (!connected ||
            _retries >= _backoff.length ||
            !budget.active ||
            !canRetry()) {
          rethrow;
        }
        await _pause(_backoff[_retries++]);
        if (!canRetry()) {
          throw const AiEndpointException('已停止', kind: AiErrorKind.interrupted);
        }
        continue;
      }
      try {
        if (hasDraft?.call() == true) {
          await _wait(Future.sync(() => write(request, retry)));
        } else {
          await write(request, retry);
        }
      } catch (_) {
        request.abort();
        rethrow;
      }
      HttpClientResponse? response;
      var received = false;
      try {
        return await receive(request, (res) {
          response = res;
          final bytes = res.map((chunk) {
            if (chunk.isNotEmpty) received = true;
            return chunk;
          });
          final watch =
              hasDraft != null && (res.statusCode == 200 || hasDraft!());
          return read(res.statusCode, watch ? _watchBytes(bytes) : bytes);
        });
      } on Exception catch (error) {
        final status = response?.statusCode;
        final disconnected = error is SocketException || error is HttpException;
        final transient = switch (status) {
          401 || 402 || 403 || 404 || 429 => false,
          500 || 502 || 503 || 504 || 529 => true,
          200
              when hasPendingToolCall?.call() == true &&
                  (disconnected || error is IncompleteCompletion) =>
            true,
          // 部分网关直接结束空响应，客户端不会抛出连接异常。
          200 when !received && error is AiEndpointException => true,
          _ when error is AiEndpointException => error.busy,
          null || 200 => !received && disconnected,
          _ => false,
        };
        if (!transient || !budget.active || !canRetry()) rethrow;
        final requested = _retryAfter(response, error);
        if (_retries >= _backoff.length) rethrow;
        budget.check(model: true);
        final delay = requested ?? _backoff[_retries];
        _retries++;
        await _pause(delay, server: requested != null);
        if (!canRetry()) {
          throw const AiEndpointException('已停止', kind: AiErrorKind.interrupted);
        }
        // 剩最后一次请求时，调用方可在同一重试额度内重建只交付答案的信封。
        if (replanRetry?.call() == true) return null;
        retry = true;
      }
    }
  }

  Future<void> _pause(Duration delay, {bool server = false}) async {
    Timer? countdown;
    final seconds = (delay.inMilliseconds / 1000).ceil();
    if (onWait != null && seconds > 0) {
      void show(int remaining) {
        if (budget.active && remaining > 0) {
          onWait!(
            server
                ? '模型服务要求稍候，约 $remaining 秒后重试'
                : '模型服务暂时不可用，约 $remaining 秒后重试',
          );
        }
      }

      show(seconds);
      countdown = Timer.periodic(
        const Duration(seconds: 1),
        (timer) => show(seconds - timer.tick),
      );
    }
    final ready = Completer<void>();
    final timer = Timer(delay, ready.complete);
    try {
      await budget.wait(ready.future);
    } finally {
      timer.cancel();
      countdown?.cancel();
    }
    budget.check(model: true);
    onWait?.call('正在重新连接');
  }

  void _arm(Duration limit, String timeout) {
    _timer?.cancel();
    _timer = Timer(limit, () {
      if (!budget.active) return;
      if (hasDraft?.call() == true) {
        budget.expire();
      } else {
        budget.cancel(reason: '$timeout（${limit.inSeconds} 秒），已停止后续请求');
      }
      client.close(force: true);
    });
  }

  Future<HttpClientRequest> connect(AiEndpoint e, {Uri? uri}) async {
    budget.check(model: true);
    _arm(connectLimit, '模型连接超时');
    try {
      final req = await _wait(client.postUrl(uri ?? chatCompletionsUri(e.url)));
      budget.check();
      return req;
    } on SocketException catch (error) {
      if (hasDraft?.call() != true &&
          error.message.toLowerCase().contains('timed out')) {
        budget.cancel(reason: '模型连接超时，已停止后续请求');
        throw AiEndpointException(
          budget.stopReason!,
          kind: AiErrorKind.interrupted,
        );
      }
      rethrow;
    } finally {
      _timer?.cancel();
    }
  }

  Future<T> receive<T>(
    HttpClientRequest request,
    Future<T> Function(HttpClientResponse) read,
  ) async {
    budget.check();
    _arm(firstLimit, '未收到任何输出，模型首字超时');
    try {
      final response = await _wait(request.close());
      budget.check();
      return await budget.wait(read(response));
    } finally {
      _timer?.cancel();
      budget.interruptDraft = null;
      if (_stream case final stream? when !stream.isClosed) {
        stream.addError(
          const AiEndpointException('已停止', kind: AiErrorKind.interrupted),
        );
      }
    }
  }

  void progress() {
    budget.check();
    if (!_bodyStarted) _arm(idleLimit, '输出中途停滞，模型流式空闲超时');
  }
}
